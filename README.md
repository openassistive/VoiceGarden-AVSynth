# VoiceGarden for macOS and iOS

VoiceGarden previews and clones voices in the app and registers offline voices with the system speech. The runtime is pinned in `Native/Cargo.toml`, currently to rust-tts-wrapper 1.22.4. The Floravox engine is excluded.

## Build

On an Apple Silicon Mac with Xcode, XcodeGen, CMake, and the stable Rust toolchain installed:

```sh
./scripts/build-native.sh
xcodegen generate
open VoiceGarden.xcodeproj
```

Build and run the **VoiceGarden** scheme with a signing team that can use the app group. The app and speech provider share downloaded models, pronunciation bundles, and voice registrations through that group. Run `swift run VoiceGarden` for the standalone preview UI. Use the Xcode app bundle for system registration.

### iOS

The iOS app lives in the same repository, in its own Xcode project:

```sh
./scripts/build-native-ios.sh device release
./scripts/build-native-ios.sh simulator release
xcodegen generate --spec project-ios.yml
open VoiceGarden-iOS.xcodeproj
```

The iOS build keeps the Sherpa-ONNX engine and leaves the desktop engines out: Qwen3, OmniVoice, Pocket and Phonon need the C++ and GGML toolchain that does not build for iOS. `Native/Cargo.toml` keeps them behind the `desktop` feature, which the iOS build leaves off.

`scripts/build-native-ios.sh` fetches the same Sherpa-ONNX and ONNX Runtime XCFrameworks the wrapper uses and links them into the runtime archive, so the app and the speech provider carry one static archive with the whole speech stack.

The iOS project compiles the bridge sources itself rather than using the Swift package, because the native library is linked per platform: the Mac links the dylibs in `.native/lib`, iOS links the static archive in `.native/ios`. The sources are the same.

The speech provider extension declares the `com.apple.AudioUnit` extension point, the one Apple's audio unit template and the WWDC23 sample use. The app group is `group.org.voicegarden.ios`; Xcode registers it with the team when it makes the profiles.

### TestFlight

The App Store Connect app record has to exist first, with the bundle id `org.voicegarden.ios`. Then:

```sh
./scripts/build-native-ios.sh device release
./scripts/release-ios.sh <app-id> [testflight-group]
```

That signs the release build with the App Store profiles, archives it, exports it for App Store Connect, checks the package the way Apple will, and uploads it to TestFlight.

The package check is worth keeping: App Store Connect answers a rejected build with error codes alone, while the check names the problem — a missing `CFBundleDisplayName` in the extension, or an app icon with an alpha channel, are both invisible in the upload result and obvious in the check.

## Voices and cloning

- **Voice Engines** shows the wrapper's engine setup fields. Enable an engine and enter any credentials or model paths it requires.
- **Voice Store** lists voices from enabled engines. Choose an offline voice and click **Install** to download it and register it for system speech. **System Voices** shows which registrations macOS has discovered. Select a VoiceGarden voice in **System Settings → Accessibility → Read & Speak**.
- On iOS a voice that needs a cloud provider can be added to the system as well, under **Online Voices**. The extension may reach the network there; on macOS it may not, so the macOS app keeps to the offline engines.
- Sherpa-ONNX and OmniVoice models use the wrapper's verified installer and the [Sherpa-ONNX model registry](https://github.com/AACTools/sherpa-onnx-tts-models). Sherpa-ONNX also provisions [VoiceGarden pronunciation bundles](https://github.com/aactools/voicegarden-lexicons). Qwen3-TTS uses the checksum-pinned GGUF pair from [VoiceGarden SAPI](https://github.com/AACTools/VoiceGarden-SAPI).
- **Playground** previews voices. It can also register a manually configured offline voice. Cloud engines play in the app while system-level cloud synthesis remains under investigation. See the [macOS network spike](tests/macos-network-spike/README.md).
- **Cloning** can record a reference or consent clip from your microphone. You can also choose an audio file, or import an Apple Personal Voice recordings export for enrollment with Qwen, ElevenLabs, or local Qwen3-TTS. Azure Personal Voice and Google Instant Custom Voice require approved projects and separate consent recordings. For Google, save an OAuth access token in Voice Engines and enter the project ID when enrolling.
- For offline reference-based cloning, use a Sherpa Pocket or ZipVoice model, an OmniVoice model, or a standalone Pocket bundle. OmniVoice and ZipVoice require the reference transcript. VoiceGarden can transcribe the reference clip on the Mac and lets you review or edit the text. The reference language defaults to a supported macOS language preference and can be changed in Cloning. Google’s configured consent script is en-US. Install the Qwen3 or OmniVoice model from Cloning or Voice Store. Use the advanced model paths if you already have the files. Standalone Pocket uses an extracted bundle selected in Voice Engines.

To recover an existing Piper voice, install the corresponding variant in Voice Store. For a matching legacy Piper ID, registration reuses the previous macOS identifier.

If macOS or an AAC app filters out a voice by language, open **Voice Store → System Voices** and turn on **Add English (US) compatibility entry** for that voice. The additional entry uses the same voice model and pronunciation.

For Sherpa-ONNX, Qwen3, OmniVoice, and Phonon, start with Voice Store. It downloads the selected model and the assets its installer requires. **Advanced** holds manual model paths and optional tools for phoneme conversion, word alignment, and imported voice files.

To use Phonon, enable it under **Voice Engines** and install a checkpoint from **Voice Store**. The 31M English checkpoint is Apache-2.0 and downloads without an account. The 40M checkpoints cover 15 languages and are licensed CC-BY-NC 4.0. Request access on the relevant [Gradium model page](https://huggingface.co/gradium), then save an approved token under **Voice Engines → Phonon → Credentials**. VoiceGarden stores the token in macOS Keychain. An existing `HF_TOKEN` environment setting also works when no token is saved. Downloads require a checksum pinned by the wrapper. Installed checkpoints synthesize offline.

## Checks

```sh
swift test
VOICEGARDEN_DATA_DIR="$PWD/.native/smoke-data" \
VOICEGARDEN_TEST_MODEL=piper-de_DE-thorsten-medium \
VOICEGARDEN_TEST_EDGE=1 VOICEGARDEN_TEST_CLONING=1 swift test
```

The second command downloads models and lexicons into an isolated directory, checks Edge synthesis, renders a Sherpa voice through the Audio Unit, and makes a local clone with Sherpa Pocket.

### iOS

The UI test drives the app in a simulator: it walks the tabs, installs an offline voice, and speaks with it.

```sh
xcodebuild -project VoiceGarden-iOS.xcodeproj -scheme VoiceGarden-iOS \
  -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 16' \
  -resultBundlePath /tmp/voicegarden-ios.xcresult test
```

The screenshots are attached to the test result. Read them with:

```sh
xcrun xcresulttool export attachments --path /tmp/voicegarden-ios.xcresult --output-path /tmp/shots
```

The simulator cannot hold the system voice list: `axassetsd` fails to write its "Accessibility" database there, for Apple's own providers too. The voice list and the system speech itself need a device.

### macOS system speech discovery

On macOS 27.3 beta build `26C5035r`, the speech service crashed while discovering a provider with the outgoing network entitlement. In Apple's `TextToSpeech` framework, `_voices()` completed a Swift continuation with an entitlement error and continued into the successful voice-list response, completing the same continuation a second time. The crash occurred before audio synthesis.

The VoiceGarden speech extension runs without the outgoing network entitlement. The main app handles model downloads and cloud engines. On the same macOS build, removing the entitlement from the signed test extension let `AVSpeechSynthesizer` discover VoiceGarden Alan and render audio. The same `axassetsd` process also rendered Samantha and stayed up throughout the test. Use an isolated VM or login to reproduce the network-enabled crash.

1. Run `swift tests/test_avspeech_interop.swift --built-in` to verify macOS lists and renders a built-in voice.
2. Install an offline voice in the signed VoiceGarden app. Run `swift tests/test_avspeech_interop.swift` to verify macOS lists the voice and renders audio.
3. Run the built-in check again and verify that `axassetsd` kept the same process ID.

The probe times out if the macOS speech API stops responding. Compare the service PID and recent `axassetsd` crash reports before and after each run to distinguish a service crash from slow catalogue discovery.

## Setting up a voice

The **quick start** walks through getting a voice: it asks for a language, offers a
few voices for it, and installs the one you choose and registers it with macOS. It
runs on the first run, and again from the Voice Store under "Set up a voice". The
Voice Store has every voice the catalogue holds.

## Privacy

VoiceGarden sends nothing unless you ask it to. The anonymous usage analytics are
opt-in, off by default, and are asked for once at the end of the quick start. The
speech extension has no network permission at all: it writes counts into the shared
app group and the app sends them. See [docs/PRIVACY.md](docs/PRIVACY.md) for
exactly what is and is not collected.

### Speech requests in the log

The speech extension logs every request it receives from macOS:

```sh
log show --last 1h --predicate 'subsystem == "org.voicegarden.mac.AudioUnit"' --style compact
```

On iOS the same log lives under `org.voicegarden.ios.AudioUnit`.

A request logs when it arrives, when its first audio was ready, and whether it finished, stopped or was cancelled. A host gives a request ten seconds to deliver audio and then cancels it, so the extension hands over audio while the engine is still working and keeps one engine loaded between requests. `starved on N renders` counts how often the host asked for audio before the next piece was ready. A host that renders offline rather than playing in real time fills each of those with silence, so a large count there is worth a look.
