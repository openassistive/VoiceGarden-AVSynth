// Qwen3 is not a ModelSource in rust-tts-wrapper 1.18.0. Use the GGUF
// pair used by VoiceGarden SAPI, pinned to its Hugging Face LFS revision.
use reqwest::{
    blocking::Client,
    header::{CACHE_CONTROL, CONTENT_RANGE, RANGE},
    StatusCode,
};
use rust_tts_wrapper::local_models::{Availability, ModelEntry};
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
    thread,
    time::Duration,
};

pub const ENGINE: &str = "qwen3-local";
pub const ID: &str = "qwen3-tts-0.6b-q8_0";
const RELEASE: &str = "https://huggingface.co/willwade/qwen3-tts-0.6b-gguf/resolve/982aa2ecb6ed1cc9b92c1e396c96eb60c1a63903";

struct Asset {
    name: &'static str,
    bytes: u64,
    sha256: &'static str,
}
const ASSETS: [Asset; 2] = [
    Asset {
        name: "qwen3-tts-0.6b-q8_0.gguf",
        bytes: 1_342_926_080,
        sha256: "6ccfe8b9b88a44de9ae84148878a3884b2029dc3e0eca48df4f92821c264d053",
    },
    Asset {
        name: "qwen3-tts-tokenizer-f16.gguf",
        bytes: 341_157_120,
        sha256: "d1ad9660bd99343f4851d5a4b17e31f65648feb3559f6ea062ae6575e5cd9d90",
    },
];

fn root() -> Result<PathBuf, String> {
    std::env::var_os("TTS_MODELS_DIR")
        .map(|dir| PathBuf::from(dir).join(ENGINE))
        .ok_or("VoiceGarden's model directory is unavailable.".into())
}

fn has_asset(path: &Path, asset: &Asset) -> bool {
    path.metadata()
        .is_ok_and(|m| m.is_file() && m.len() == asset.bytes)
}

fn has_assets(dir: &Path) -> bool {
    ASSETS
        .iter()
        .all(|asset| has_asset(&dir.join(asset.name), asset))
}

pub fn entry() -> Result<ModelEntry, String> {
    let installed = has_assets(&root()?.join(ID));
    Ok(ModelEntry {
        engine: ENGINE,
        id: ID.into(),
        name: "Qwen3-TTS 0.6B (Q8_0)".into(),
        model_type: "gguf".into(),
        quality: "Q8_0".into(),
        languages: rust_tts_wrapper::qwen3_local_support::supported_languages()
            .iter()
            .map(|(_, code, name, _)| ((*code).into(), (*name).into()))
            .collect(),
        num_speakers: 1,
        sample_rate: 24_000,
        filesize_mb: ASSETS.iter().map(|asset| asset.bytes).sum::<u64>() as f64 / 1_000_000.0,
        license: "Apache-2.0".into(),
        installed,
        update_available: false,
        experimental: false,
        availability: if installed {
            Availability::Ready
        } else {
            Availability::NeedsDownload
        },
    })
}

pub fn credentials(values: &mut HashMap<String, String>) -> Result<(), String> {
    if let Some(id) = values.get("modelId") {
        if id != ID {
            return Err("Unknown Qwen3 model.".into());
        }
        let dir = root()?.join(id);
        if !has_assets(&dir) {
            return Err("Install the Qwen3-TTS model in Voice Store.".into());
        }
        values.insert("modelsDir".into(), dir.to_string_lossy().into_owned());
    }
    Ok(())
}

fn lock(root: &Path) -> Result<File, String> {
    fs::create_dir_all(root).map_err(|e| e.to_string())?;
    let file = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .open(root.join(".install.lock"))
        .map_err(|e| e.to_string())?;
    file.try_lock()
        .map_err(|e| format!("Could not lock the Qwen3 model directory: {e}"))?;
    Ok(file)
}

pub fn install(progress: impl Fn(f64, &str), cancelled: impl Fn() -> bool) -> Result<(), String> {
    let root = root()?;
    let _guard = lock(&root)?;
    let destination = root.join(ID);
    if has_assets(&destination) {
        progress(1.0, "done");
        return Ok(());
    }
    let staging = root.join(format!(".staging-{ID}"));
    fs::create_dir_all(&staging).map_err(|e| e.to_string())?;
    let client = Client::builder()
        .connect_timeout(Duration::from_secs(20))
        .timeout(Duration::from_secs(30 * 60))
        .build()
        .map_err(|e| e.to_string())?;
    let total = ASSETS.iter().map(|asset| asset.bytes).sum::<u64>() as f64;
    let mut previous = 0;
    for asset in &ASSETS {
        let target = staging.join(asset.name);
        let part = staging.join(format!("{}.part", asset.name));
        if !has_asset(&target, asset) {
            let update = |bytes| progress((previous + bytes) as f64 / total, "download");
            for attempt in 1..=3 {
                match fetch(&client, asset, &part, &update, &cancelled) {
                    Ok(()) => break,
                    Err(error) if attempt == 3 || cancelled() => return Err(error),
                    Err(_) => {
                        progress(previous as f64 / total, "retrying");
                        thread::sleep(Duration::from_millis(500 * attempt));
                    }
                }
            }
            progress((previous + asset.bytes) as f64 / total, "verify");
            verify(asset, &part, &cancelled)?;
            fs::rename(&part, &target).map_err(|e| e.to_string())?;
        }
        previous += asset.bytes;
    }
    if cancelled() {
        return Err("Qwen3 download cancelled.".into());
    }
    if !has_assets(&staging) {
        return Err("The Qwen3 model download is incomplete.".into());
    }
    if destination.exists() {
        fs::remove_dir_all(&destination).map_err(|e| e.to_string())?;
    }
    fs::rename(staging, destination).map_err(|e| e.to_string())?;
    progress(1.0, "done");
    Ok(())
}

fn fetch(
    client: &Client,
    asset: &Asset,
    part: &Path,
    progress: &impl Fn(u64),
    cancelled: &impl Fn() -> bool,
) -> Result<(), String> {
    if cancelled() {
        return Err("Qwen3 download cancelled.".into());
    }
    let mut count = part.metadata().map_or(0, |m| m.len());
    if count == asset.bytes {
        return Ok(());
    }
    if count > asset.bytes {
        count = 0;
    }
    let mut request = client
        .get(format!("{RELEASE}/{}?download=true", asset.name))
        .header(CACHE_CONTROL, "no-cache");
    if count > 0 {
        request = request.header(RANGE, format!("bytes={count}-"));
    }
    let mut response = request
        .send()
        .map_err(|e| format!("Could not download {}: {e}", asset.name))?;
    match response.status() {
        StatusCode::OK => count = 0,
        StatusCode::PARTIAL_CONTENT if count > 0 => {
            let expected = format!("bytes {count}-{}/{}", asset.bytes - 1, asset.bytes);
            if response
                .headers()
                .get(CONTENT_RANGE)
                .and_then(|value| value.to_str().ok())
                != Some(&expected)
            {
                return Err(format!("Unexpected download range for {}.", asset.name));
            }
        }
        status => {
            return Err(format!(
                "Download of {} returned HTTP {status}.",
                asset.name
            ))
        }
    }
    let mut file = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(count == 0)
        .append(count != 0)
        .open(part)
        .map_err(|e| e.to_string())?;
    let mut buffer = vec![0; 128 * 1024];
    loop {
        if cancelled() {
            return Err("Qwen3 download cancelled.".into());
        }
        let read = response.read(&mut buffer).map_err(|e| e.to_string())?;
        if read == 0 {
            break;
        }
        count += read as u64;
        if count > asset.bytes {
            return Err(format!("Unexpected file size for {}.", asset.name));
        }
        file.write_all(&buffer[..read]).map_err(|e| e.to_string())?;
        progress(count);
    }
    if count != asset.bytes {
        return Err(format!("The download of {} was interrupted.", asset.name));
    }
    Ok(())
}

fn verify(asset: &Asset, file: &Path, cancelled: &impl Fn() -> bool) -> Result<(), String> {
    let mut input = File::open(file).map_err(|e| e.to_string())?;
    let mut hash = Sha256::new();
    let mut buffer = vec![0; 256 * 1024];
    loop {
        if cancelled() {
            return Err("Qwen3 download cancelled.".into());
        }
        let count = input.read(&mut buffer).map_err(|e| e.to_string())?;
        if count == 0 {
            break;
        }
        hash.update(&buffer[..count]);
    }
    if hash
        .finalize()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect::<String>()
        != asset.sha256
    {
        drop(input);
        fs::remove_file(file).map_err(|e| e.to_string())?;
        return Err(format!(
            "Checksum mismatch for {}. Install again to retry.",
            asset.name
        ));
    }
    Ok(())
}

pub fn uninstall() -> Result<(), String> {
    let root = root()?;
    let _guard = lock(&root)?;
    for dir in [root.join(ID), root.join(format!(".staging-{ID}"))] {
        if dir.exists() {
            fs::remove_dir_all(dir).map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}
