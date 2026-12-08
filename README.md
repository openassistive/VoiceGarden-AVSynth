# VoiceGarden for macOS

VoiceGarden previews and clones voices in the app and registers offline voices with macOS System Speech. The runtime is pinned to rust-tts-wrapper 1.18.0. The Floravox engine is excluded.

## Build

On an Apple Silicon Mac with Xcode, XcodeGen, CMake, and the stable Rust toolchain installed:

```sh
./scripts/build-native.sh
xcodegen generate
open VoiceGarden.xcodeproj
```

Build and run the **VoiceGarden** scheme with a signing team that can use the app group. The app and speech provider share downloaded models, pronunciation bundles, and voice registrations through that group. Run `swift run VoiceGarden` for the standalone preview UI. Use the Xcode app bundle for system registration.

## Voices and cloning

- **Voice Engines** shows the wrapper's engine setup fields. Enable an engine and enter any credentials or model paths it requires.
- **Voice Store** installs Sherpa-ONNX and OmniVoice models through the wrapper's verified installer. The installer draws from the [Sherpa-ONNX model registry](https://github.com/AACTools/sherpa-onnx-tts-models) and provisions [VoiceGarden pronunciation bundles](https://github.com/aactools/voicegarden-lexicons). Qwen3-TTS uses the same install controls with the checksum-pinned GGUF pair used in [VoiceGarden SAPI](https://github.com/AACTools/VoiceGarden-SAPI). Both GGUF engines also offer installation directly in Voice Engines.
- **Playground** previews voices and registers offline voices for use in macOS accessibility. Apple's built-in voices are already available to the system. Cloud engines play in the app while system-level cloud synthesis remains under investigation. See the [macOS network spike](tests/macos-network-spike/README.md).
- **Cloning** can record a reference or consent clip from your microphone. You can also choose an audio file, or import an Apple Personal Voice recordings export for enrollment with Qwen, ElevenLabs, or local Qwen3-TTS. Azure Personal Voice and Google Instant Custom Voice require approved projects and separate consent recordings. For Google, save an OAuth access token in Voice Engines and enter the project ID when enrolling.
- For offline reference-based cloning, use a Sherpa Pocket or ZipVoice model, an OmniVoice model, or a standalone Pocket bundle. OmniVoice and ZipVoice require the reference transcript. VoiceGarden can transcribe the reference clip on the Mac and lets you review or edit the text. The reference language defaults to a supported macOS language preference and can be changed in Cloning. Google’s configured consent script is en-US. Install the Qwen3 or OmniVoice model from the Cloning tab, Voice Engines, or Voice Store. Use the advanced model paths if you already have the files. Standalone Pocket uses an extracted bundle selected in Voice Engines.

To recover an existing Piper voice, install the corresponding Sherpa model and register its voice in Playground. For a matching legacy Piper ID, registration reuses the previous macOS identifier.

## Checks

```sh
swift test
VOICEGARDEN_DATA_DIR="$PWD/.native/smoke-data" \
VOICEGARDEN_TEST_MODEL=piper-de_DE-thorsten-medium \
VOICEGARDEN_TEST_EDGE=1 VOICEGARDEN_TEST_CLONING=1 swift test
```

The second command downloads models and lexicons into an isolated directory, checks Edge synthesis, renders a Sherpa voice through the Audio Unit, and makes a local clone with Sherpa Pocket. Use a signed app and `swift tests/test_avspeech_interop.swift` for the separate system playback check.
