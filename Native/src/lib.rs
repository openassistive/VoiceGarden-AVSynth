mod google_clone;
mod provider_ssml;
#[cfg(feature = "desktop")]
mod qwen_model;

use rust_tts_wrapper::{
    cloning::{
        self, AudioClip, CloneHandle, CloneOutcome, ConsentRecording, VoiceCorpus, VoiceIdentity,
    },
    engine::{self, TtsEngine},
    factory,
    SherpaOnnxEngine,
};
#[cfg(feature = "desktop")]
use rust_tts_wrapper::{
    omnivoice_local_engine::{OmniVoiceLocalEngine, OmniVoiceLocalParams},
    pocket::{PocketConfig, PocketTtsEngine},
};

use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    cell::Cell,
    collections::HashMap,
    ffi::{c_char, c_void, CStr, CString},
    path::Path,
    sync::Arc,
};

/// The engine name Qwen3 is known by. The Qwen3 support itself is part of the
/// desktop engines, so the name stays even when the build leaves them out.
#[cfg(feature = "desktop")]
const QWEN_ENGINE: &str = "qwen3-local";
/// The engine name OmniVoice is known by.
#[cfg(feature = "desktop")]
const OMNIVOICE_ENGINE: &str = "omnivoice-local";

type Audio = extern "C" fn(*const u8, usize, u32, *mut c_void);
type Boundary = extern "C" fn(*const c_char, f32, f32, *mut c_void);
enum Engine {
    /// A factory engine, with whether it hands audio over while it works. Phonon
    /// needs its "streaming" credential for that.
    Speech {
        engine: Arc<dyn TtsEngine>,
        streams: bool,
    },
    Sherpa(Box<SherpaOnnxEngine>),
    GoogleClone(google_clone::GoogleClone),
}

impl Engine {
    fn speech(&self) -> Option<&dyn TtsEngine> {
        match self {
            Self::Speech { engine, .. } => Some(engine.as_ref()),
            Self::Sherpa(engine) => Some(engine.as_ref()),
            Self::GoogleClone(_) => None,
        }
    }
}

fn read<'a>(ptr: *const c_char) -> &'a str {
    if ptr.is_null() {
        return "";
    }
    // All string inputs are borrowed UTF-8 C strings from the Swift caller.
    unsafe { CStr::from_ptr(ptr) }.to_str().unwrap_or_default()
}

/// Whether a credential is switched on. The wrapper reads its switches as "true" or "1".
fn switched_on(fields: &HashMap<String, String>, key: &str) -> bool {
    fields
        .get(key)
        .is_some_and(|value| value.eq_ignore_ascii_case("true") || value == "1")
}

fn response(result: Result<Value, String>) -> *mut c_char {
    let payload = match result {
        Ok(value) => json!({ "value": value }),
        Err(message) => json!({ "error": message }),
    };
    CString::new(payload.to_string())
        .expect("JSON escapes NUL")
        .into_raw()
}

fn ffi_json(call: impl FnOnce() -> Result<Value, String>) -> *mut c_char {
    response(
        std::panic::catch_unwind(std::panic::AssertUnwindSafe(call))
            .unwrap_or_else(|_| Err("The speech runtime encountered an internal error.".into())),
    )
}

#[no_mangle]
extern "C" fn vg_provider_speech_plan(text: *const c_char) -> *mut c_char {
    ffi_json(|| {
        serde_json::to_value(provider_ssml::speech_plan(read(text))?).map_err(|e| e.to_string())
    })
}

#[no_mangle]
extern "C" fn vg_free_json(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(unsafe { CString::from_raw(ptr) });
    }
}

fn create(engine: &str, credentials: &str) -> Result<Arc<dyn TtsEngine>, String> {
    #[cfg(feature = "desktop")]
    let fields = factory::parse_credentials(credentials);
    #[cfg(feature = "desktop")]
    let field = |key: &str| fields.get(key).map(String::as_str).unwrap_or_default();
    match engine {
        // Pocket is advertised by the upstream setup schema but has no factory entry.
        #[cfg(feature = "desktop")]
        "pocket" => {
            let bundle = Path::new(field("bundleDir"));
            let reference = Path::new(field("reference"));
            if field("bundleDir").is_empty() || PocketConfig::from_dir(bundle).is_none() {
                return Err("Choose an extracted Pocket TTS model bundle.".into());
            }
            let engine = PocketTtsEngine::new(bundle, reference);
            engine
                .set_reference_wav(reference)
                .map_err(|e| e.to_string())?;
            Ok(Arc::new(engine))
        }
        // The upstream factory supports OmniVoice stock voices. The native engine
        // also accepts a reference WAV and transcript for zero-shot cloning.
        #[cfg(feature = "desktop")]
        "omnivoice-local" if !field("referenceAudio").is_empty() => {
            let (model, codec) = if !field("modelId").is_empty() {
                omnivoice_files(field("modelId"))
                    .ok_or("Install the selected OmniVoice model first.")?
            } else {
                (field("modelPath").into(), field("codecPath").into())
            };
            let mut engine = OmniVoiceLocalEngine::new(OmniVoiceLocalParams {
                model_path: model,
                codec_path: codec,
                num_steps: field("numSteps").parse().unwrap_or(32),
                seed: field("seed").parse().unwrap_or(42),
                language: field("language").into(),
                ..Default::default()
            })
            .map_err(|e| e.to_string())?;
            engine
                .set_reference(field("referenceAudio"), field("referenceText"))
                .map_err(|e| e.to_string())?;
            Ok(Arc::new(engine))
        }
        _ => factory::create_engine(engine, credentials).map_err(|e| e.to_string()),
    }
}

#[cfg(feature = "desktop")]
fn omnivoice_files(model_id: &str) -> Option<(String, String)> {
    let model = sherpa_onnx_models::models().get(model_id)?;
    if !model
        .engines
        .split(',')
        .any(|engine| engine.trim() == OMNIVOICE_ENGINE)
    {
        return None;
    }
    let base = rust_tts_wrapper::tts_models_dir(c"omnivoice-local".as_ptr());
    if base.is_null() {
        return None;
    }
    let dir = Path::new(read(base)).join(model_id);
    rust_tts_wrapper::tts_free_string(base);
    let model_path = dir.join(model.url.rsplit('/').next()?);
    let codec_path = dir.join(&model.extra_files.first()?.name);
    if model_path.is_file() && codec_path.is_file() {
        Some((model_path.to_str()?.into(), codec_path.to_str()?.into()))
    } else {
        None
    }
}

type Progress = extern "C" fn(f64, *const c_char, *mut c_void);
type Cancel = extern "C" fn(*mut c_void) -> bool;

#[no_mangle]
extern "C" fn vg_model_details() -> *mut c_char {
    ffi_json(|| {
        let mut details = serde_json::Map::new();
        for (id, model) in sherpa_onnx_models::models() {
            details.insert(
                id.clone(),
                json!({
                    "developer": model.developer,
                    "quantization": model.quantization,
                    "voiceNames": model.voice_names,
                }),
            );
        }
        #[cfg(feature = "desktop")]
        details.insert(
            qwen_model::ID.into(),
            json!({
                "choices": rust_tts_wrapper::qwen3_local_support::supported_languages()
                    .iter()
                    .map(|(id, _, display, _)| json!({ "id": id, "name": display }))
                    .collect::<Vec<_>>(),
            }),
        );
        Ok(Value::Object(details))
    })
}

#[no_mangle]
extern "C" fn vg_qwen_model() -> *mut c_char {
    #[cfg(feature = "desktop")]
    {
        return ffi_json(|| Ok(qwen_model::entry()?.to_json()));
    }
    // Without Qwen3 there is no model to report, and the caller treats no model
    // as "this platform does not have it".
    #[cfg(not(feature = "desktop"))]
    ffi_json(|| Ok(Value::Null))
}

#[no_mangle]
extern "C" fn vg_qwen_install(
    progress: Progress,
    cancel: Cancel,
    context: *mut c_void,
) -> *mut c_char {
    #[cfg(feature = "desktop")]
    {
        return ffi_json(|| {
            qwen_model::install(
                |fraction, stage| {
                    if let Ok(stage) = CString::new(stage) {
                        progress(fraction, stage.as_ptr(), context);
                    }
                },
                || cancel(context),
            )?;
            Ok(Value::Null)
        });
    }
    #[cfg(not(feature = "desktop"))]
    {
        let _ = (progress, cancel, context);
        ffi_json(|| Err("Qwen3 is not available on this platform.".into()))
    }
}

#[no_mangle]
extern "C" fn vg_qwen_uninstall() -> *mut c_char {
    #[cfg(feature = "desktop")]
    {
        return ffi_json(|| {
            qwen_model::uninstall()?;
            Ok(Value::Null)
        });
    }
    #[cfg(not(feature = "desktop"))]
    ffi_json(|| Err("Qwen3 is not available on this platform.".into()))
}

#[no_mangle]
extern "C" fn vg_engine_create(
    engine: *const c_char,
    credentials: *const c_char,
    out: *mut *mut Engine,
) -> *mut c_char {
    ffi_json(|| {
        let id = read(engine);
        let credentials = read(credentials);
        #[cfg_attr(not(feature = "desktop"), allow(unused_mut))]
        let mut fields = factory::parse_credentials(credentials);
        #[cfg(feature = "desktop")]
        let credentials = if id == QWEN_ENGINE {
            qwen_model::credentials(&mut fields)?;
            let model_credentials =
                serde_json::to_string(&fields).map_err(|e| e.to_string())?;
            &model_credentials
        } else {
            credentials
        };
        #[cfg(not(feature = "desktop"))]
        let credentials = credentials;
        let engine = match (id, fields.get("clonedVoiceLanguage")) {
            ("google", Some(language)) => {
                Engine::GoogleClone(google_clone::GoogleClone::new(&fields, language)?)
            }
            ("sherpaonnx", _) => Engine::Sherpa(Box::new(SherpaOnnxEngine::new(credentials))),
            _ => {
                let engine = create(id, credentials)?;
                // Phonon only streams when its "streaming" credential asks for it.
                let streams = streams_in_chunks(engine.as_ref())
                    && (engine.engine_id() != "phonon" || switched_on(&fields, "streaming"));
                Engine::Speech { engine, streams }
            }
        };
        // Swift initializes and passes a writable out-pointer.
        unsafe { *out = Box::into_raw(Box::new(engine)) };
        Ok(Value::Null)
    })
}

#[no_mangle]
extern "C" fn vg_engine_free(engine: *mut Engine) {
    if !engine.is_null() {
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            drop(unsafe { Box::from_raw(engine) });
        }));
    }
}

#[no_mangle]
extern "C" fn vg_engine_stop(engine: *const Engine) {
    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if let Some(engine) = unsafe { &*engine }.speech() {
            let _ = engine.stop();
        }
    }));
}

/// Whether the engine hands over audio in chunks while it synthesizes. When it does
/// not, a long run of text only reaches the host once it is complete, so the caller
/// synthesizes such text a few sentences at a time. These are the engines the
/// chunk-streaming arm of `vg_engine_synthesize` serves; Pocket goes through that
/// arm too, but with one complete WAV.
fn streams_in_chunks(engine: &dyn TtsEngine) -> bool {
    matches!(engine.engine_id(), "qwen3-local" | "omnivoice-local" | "phonon")
}

/// Whether the engine still hands audio over live for a request at this rate and
/// pitch.
///
/// Some engines apply a rate or a pitch to the finished audio, which needs the whole
/// utterance first, so they only stream when both are the default:
/// - Phonon stretches the finished audio by the rate, and ignores the pitch.
/// - Qwen3 stretches and shifts the finished audio by the rate and the pitch.
///
/// Sherpa applies the rate in the model itself and shifts the pitch per sentence,
/// so it keeps streaming. OmniVoice gives the model a duration to aim for, so it
/// keeps streaming too.
fn streams_with(engine: &dyn TtsEngine, rate: f32, pitch: f32) -> bool {
    if !streams_in_chunks(engine) {
        return false;
    }
    let default_rate = (rate - 1.0).abs() < f32::EPSILON;
    let default_pitch = (pitch - 1.0).abs() < f32::EPSILON;
    match engine.engine_id() {
        "phonon" => default_rate,
        "qwen3-local" => default_rate && default_pitch,
        _ => true,
    }
}

/// Whether the engine hands over audio while it synthesizes a request at this rate
/// and pitch. A caller that needs audio early can fall back to a few sentences at a
/// time when this is false.
#[no_mangle]
extern "C" fn vg_engine_streams(engine: *const Engine, rate: f32, pitch: f32) -> bool {
    match unsafe { &*engine } {
        Engine::Sherpa(engine) => engine.loaded_sample_rate() > 0,
        Engine::Speech { engine, streams } => {
            *streams && streams_with(engine.as_ref(), rate, pitch)
        }
        Engine::GoogleClone(_) => false,
    }
}

#[no_mangle]
extern "C" fn vg_engine_voices(engine: *const Engine) -> *mut c_char {
    ffi_json(|| {
        let Some(engine) = unsafe { &*engine }.speech() else {
            return Ok(json!([]));
        };
        let voices = engine.get_voices().map_err(|e| e.to_string())?;
        Ok(json!(voices.iter().map(|voice| json!({
            "voice": voice.id, "name": voice.name, "gender": voice.gender.to_string(),
            "languages": voice.language_codes.iter().map(|lang| &lang.bcp47).collect::<Vec<_>>(),
        })).collect::<Vec<_>>()))
    })
}

#[no_mangle]
extern "C" fn vg_engine_synthesize(
    engine: *const Engine,
    text: *const c_char,
    voice: *const c_char,
    rate: f32,
    pitch: f32,
    volume: f32,
    audio: Audio,
    boundary: Boundary,
    context: *mut c_void,
) -> *mut c_char {
    ffi_json(|| {
        let text = read(text);
        let voice = Some(read(voice)).filter(|voice| !voice.is_empty());
        let engine = match unsafe { &*engine } {
            Engine::Speech { engine, .. } => engine,
            Engine::Sherpa(engine) => {
                let sample_rate = engine.loaded_sample_rate();
                if sample_rate <= 0 {
                    let wav = engine
                        .synth_to_wav(text, voice, rate, pitch, volume)
                        .map_err(|e| e.to_string())?;
                    audio(wav.as_ptr(), wav.len(), 0, context);
                    return Ok(Value::Null);
                }

                // Sherpa interleaves PCM16 mono and word events. The audio
                // cursor is already in playback time, including changes in rate.
                let delivered = Cell::new(0);
                engine
                    .speak_sync(
                        text,
                        voice,
                        rate,
                        pitch,
                        volume,
                        Some(&mut |bytes| {
                            audio(bytes.as_ptr(), bytes.len(), sample_rate as u32, context);
                            delivered.set(delivered.get() + bytes.len() / 2);
                        }),
                        Some(&mut |word, _, _, _, _, _| {
                            let start = delivered.get() as f32 / sample_rate as f32;
                            emit_boundary(boundary, word, start, start, context);
                        }),
                        None,
                    )
                    .map_err(|e| e.to_string())?;
                return Ok(Value::Null);
            }
            Engine::GoogleClone(engine) => {
                let wav =
                    engine.speak(text, voice.ok_or("Choose a cloned Google voice.")?, rate)?;
                audio(wav.as_ptr(), wav.len(), 0, context);
                return Ok(Value::Null);
            }
        };
        match engine.engine_id() {
            "qwen3-local" | "omnivoice-local" | "pocket-timing" | "phonon" => {
                // Pocket emits a complete RIFF/WAVE. The two GGML engines stream native
                // 24 kHz mono PCM16 chunks, and so does Phonon when it was created with
                // its "streaming" credential, reporting its estimated word boundaries
                // once the audio is through. A long sentence therefore reaches the host
                // while it is still being generated.
                let sample_rate = if engine.engine_id() == "pocket-timing" {
                    0
                } else {
                    24_000
                };
                engine
                    .speak_sync(
                        text,
                        voice,
                        rate,
                        pitch,
                        volume,
                        Some(&mut |bytes| audio(bytes.as_ptr(), bytes.len(), sample_rate, context)),
                        Some(&mut |word, start, end, _, _, _| {
                            emit_boundary(boundary, word, start, end, context)
                        }),
                        None,
                    )
                    .map_err(|e| e.to_string())?;
            }
            _ => {
                // The wrapper reports the negotiated rate in the WAV header, including
                // cloud providers that return multi-rate encoded audio.
                let wav = engine
                    .synth_to_wav(text, voice, rate, pitch, volume)
                    .map_err(|e| e.to_string())?;
                audio(wav.as_ptr(), wav.len(), 0, context);
                // Upstream WAV synthesis does not expose its boundary callbacks.
                // Swift maps the wrapper's duration-scaled estimates to source ranges.
            }
        }
        Ok(Value::Null)
    })
}

fn emit_boundary(callback: Boundary, word: &str, start: f32, end: f32, context: *mut c_void) {
    if let Ok(word) = CString::new(word) {
        callback(word.as_ptr(), start, end, context);
    }
}

#[no_mangle]
extern "C" fn vg_estimate_boundaries(
    text: *const c_char,
    duration: f32,
    boundary: Boundary,
    context: *mut c_void,
) {
    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        for word in engine::weighted_boundaries_scaled(read(text), duration) {
            emit_boundary(
                boundary,
                &word.text,
                word.offset as f32 / 1000.0,
                (word.offset + word.duration) as f32 / 1000.0,
                context,
            );
        }
    }));
}

#[no_mangle]
extern "C" fn vg_cloning_engines() -> *mut c_char {
    ffi_json(|| Ok(json!(cloning::cloning_engines())))
}

#[no_mangle]
extern "C" fn vg_clone_languages(engine: *const c_char) -> *mut c_char {
    ffi_json(|| {
        let languages: Vec<String> = match read(engine) {
            #[cfg(feature = "desktop")]
            QWEN_ENGINE => rust_tts_wrapper::qwen3_local_support::supported_languages()
                .iter()
                .map(|(_, code, _, _)| (*code).into())
                .collect(),
            #[cfg(feature = "desktop")]
            OMNIVOICE_ENGINE => {
                rust_tts_wrapper::omnivoice_local_support::omnivoice_language_codes()
                    .into_iter()
                    .map(|language| language.bcp47)
                    .collect()
            }
            _ => Vec::new(),
        };
        Ok(json!(languages))
    })
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CloneRequest {
    action: String,
    engine: String,
    credentials: HashMap<String, String>,
    name: Option<String>,
    language: Option<String>,
    source: Option<String>,
    consent_file: Option<String>,
    consent_metadata: Option<HashMap<String, String>>,
    job_id: Option<String>,
    handle: Option<CloneHandle>,
}

#[no_mangle]
extern "C" fn vg_clone(request: *const c_char) -> *mut c_char {
    ffi_json(|| {
        #[cfg_attr(not(feature = "desktop"), allow(unused_mut))]
        let mut request: CloneRequest =
            serde_json::from_str(read(request)).map_err(|e| e.to_string())?;
        #[cfg(feature = "desktop")]
        if request.engine == QWEN_ENGINE {
            qwen_model::credentials(&mut request.credentials)?;
        }
        let credentials = serde_json::to_string(&request.credentials).map_err(|e| e.to_string())?;
        let cloner = cloning::create_cloner(&request.engine, &credentials)
            .ok_or("Could not open this voice cloning engine. Check its setup.")?;
        let outcome = match request.action.as_str() {
            "consent" => return Ok(cloner.consent_spec().map_or(Value::Null, |spec| json!({
                "script": spec.script, "locale": spec.locale, "metadataKeys": spec.metadata_keys,
            }))),
            "delete" => {
                cloner.delete_cloned(&request.handle.ok_or("Missing voice handle.")?)
                    .map_err(|e| e.to_string())?;
                return Ok(Value::Null);
            }
            "poll" => cloner.poll_clone(&request.job_id.ok_or("Missing job identifier.")?),
            "enroll" => {
                let path = request.source.as_deref().ok_or("Choose a voice recording.")?;
                let language = request.language.as_deref().filter(|lang| !lang.is_empty());
                let name = request.name.ok_or("Enter a voice name.")?;
                let mut identity = if Path::new(path).extension().is_some_and(|ext| ext.eq_ignore_ascii_case("zip")) {
                    let mut identity = VoiceCorpus::from_personal_voice_zip(path)
                        .map_err(|e| e.to_string())?.to_identity(language);
                    identity.name = name;
                    identity
                } else {
                    VoiceIdentity::builder(&name).language(language.unwrap_or("en"))
                        .add_clip(AudioClip::from_audio_file(path).map_err(|e| e.to_string())?)
                        .finish().map_err(|e| e.to_string())?
                };
                if let Some(spec) = cloner.consent_spec() {
                    let path = request.consent_file.ok_or("Choose a recording of the consent script.")?;
                    let clip = AudioClip::from_audio_file(path).map_err(|e| e.to_string())?;
                    let mut metadata = request.consent_metadata.unwrap_or_default();
                    metadata.entry("locale".into()).or_insert_with(|| spec.locale.clone());
                    metadata.entry("language_code".into())
                        .or_insert_with(|| language.unwrap_or(&spec.locale).into());
                    identity.consent.push(ConsentRecording {
                        engine: request.engine.clone(), pcm: clip.pcm, sample_rate: clip.sample_rate, metadata,
                    });
                }
                if request.engine == "google" {
                    let spec = cloner.consent_spec().ok_or("Google consent script is unavailable.")?;
                    if language != Some(spec.locale.as_str()) {
                        return Err(format!("The wrapper supplies the Google consent script for {}.", spec.locale));
                    }
                    let google = google_clone::GoogleClone::new(&request.credentials, &spec.locale)?;
                    google.enroll(&identity, &spec).map_err(rust_tts_wrapper::types::TtsError)
                } else {
                    cloner.clone_voice(&identity)
                }
            }
            _ => return Err("Unknown voice cloning operation.".into()),
        }.map_err(|e| e.to_string())?;
        Ok(match outcome {
            CloneOutcome::Ready(handle) => json!({ "handle": handle }),
            CloneOutcome::Pending { job_id, .. } => json!({ "jobId": job_id }),
        })
    })
}
