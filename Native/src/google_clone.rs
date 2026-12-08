//! Instant Custom Voice uses a different request shape and OAuth credentials
//! than the wrapper's standard Google TTS engine.
use base64::{engine::general_purpose::STANDARD, Engine as _};
use reqwest::blocking::Client;
use rust_tts_wrapper::{
    cloning::{AudioClip, CloneHandle, CloneOutcome, ConsentSpec, VoiceIdentity},
    engine::{preprocess_speech_markdown, unwrap_voice_tag},
};
use serde_json::{json, Value};
use std::{collections::HashMap, time::Duration};

pub struct GoogleClone {
    client: Client,
    token: String,
    project: String,
    language: String,
}

impl GoogleClone {
    pub fn new(fields: &HashMap<String, String>, language: &str) -> Result<Self, String> {
        let field = |name| fields.get(name).filter(|v| !v.is_empty()).cloned();
        Ok(Self {
            client: Client::builder()
                .timeout(Duration::from_secs(25))
                .build()
                .map_err(|_| "Could not initialize the Google Cloud client.")?,
            token: field("accessToken")
                .ok_or("Add a Google Cloud OAuth access token in Voice Engines.")?,
            project: field("projectId").ok_or("Enter the Google Cloud project ID.")?,
            language: language.to_owned(),
        })
    }

    fn request(&self, endpoint: &str, body: Value) -> Result<Value, String> {
        let response = self
            .client
            .post(format!(
                "https://texttospeech.googleapis.com/v1beta1/{endpoint}"
            ))
            .bearer_auth(&self.token)
            .header("x-goog-user-project", &self.project)
            .json(&body)
            .send()
            .map_err(|_| "Could not reach Google Cloud Text-to-Speech.")?;
        let status = response.status();
        if !status.is_success() {
            return Err(format!("Google Instant Custom Voice returned HTTP {status}. Check the OAuth token and project access."));
        }
        response
            .json()
            .map_err(|_| "Google Cloud returned an invalid response.".into())
    }

    pub fn enroll(
        &self,
        identity: &VoiceIdentity,
        spec: &ConsentSpec,
    ) -> Result<CloneOutcome, String> {
        // Use the canonical PCM imported by the wrapper. The provider accepts
        // at most ten seconds each of reference and consent audio.
        let reference = identity
            .clips
            .iter()
            .max_by_key(|clip| clip.pcm.len())
            .ok_or("No reference audio was imported.")?;
        let consent = identity
            .consent
            .iter()
            .find(|clip| clip.engine == "google")
            .ok_or("Choose a consent recording.")?;
        let pcm =
            |data: &[u8], rate: u32| STANDARD.encode(&data[..data.len().min(rate as usize * 20)]);
        let wave = |clip: &AudioClip| {
            json!({
                "audioConfig": {"audioEncoding": "LINEAR16"},
                "content": pcm(&clip.pcm, clip.sample_rate),
            })
        };
        let response = self.request(
            "voices:generateVoiceCloningKey",
            json!({
                "referenceAudio": wave(reference),
                "voiceTalentConsent": {
                    "audioConfig": {"audioEncoding": "LINEAR16"},
                    "content": pcm(&consent.pcm, consent.sample_rate),
                },
                "consentScript": spec.script,
                "languageCode": spec.locale,
            }),
        )?;
        let key = response["voiceCloningKey"]
            .as_str()
            .filter(|key| !key.is_empty())
            .ok_or("Google returned no voice cloning key.")?;
        Ok(CloneOutcome::Ready(CloneHandle {
            engine: "google".into(),
            voice_id: key.into(),
            model: None,
        }))
    }

    pub fn speak(&self, text: &str, voice: &str, rate: f32) -> Result<Vec<u8>, String> {
        let (input, ssml) = preprocess_speech_markdown(text, "google");
        let input = if ssml {
            json!({"ssml": unwrap_voice_tag(&input).1})
        } else {
            json!({"text": input})
        };
        let response = self.request("text:synthesize", json!({
            "input": input,
            "voice": {
                "languageCode": self.language,
                "voiceClone": {"voiceCloningKey": voice},
            },
            "audioConfig": {"audioEncoding": "LINEAR16", "sampleRateHertz": 24000, "speakingRate": rate},
        }))?;
        let audio = response["audioContent"]
            .as_str()
            .ok_or("Google returned no audio.")?;
        STANDARD
            .decode(audio)
            .map_err(|_| "Google returned invalid audio.".into())
    }
}
