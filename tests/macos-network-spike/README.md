# macOS speech provider network spike

Run with an Apple Development identity, XcodeGen and Python 3.

```sh
DEVELOPMENT_TEAM=YOUR_TEAM_ID tests/macos-network-spike/run.sh
DEVELOPMENT_TEAM=YOUR_TEAM_ID tests/macos-network-spike/run.sh --speech
```

The signed app and Audio Unit extension both have App Sandbox and outgoing connections enabled. The app is a control. The extension sends its own loopback and public HTTPS HEAD requests during Audio Unit initialization. With `--speech`, a second pair runs in `synthesizeSpeechRequest` if AVSpeechSynthesizer resolves the probe voice. The requests carry no speech text or credentials. Check the process and caller in the logs.

On macOS 27.3 (26C5035r), the signed extension reached both the loopback server and `https://example.com/` during initialization. The standalone out-of-process Audio Unit test returned HTTP 200 for both requests in the extension process, which had a distinct PID from the app. A separate run observed outbound HTTPS during initialization under the macOS accessibility service. This establishes that outgoing networking can work in the macOS extension process with the entitlement. AVSpeechSynthesizer did not reach the synthesis callback in this run. The host's `axassetsd` encountered a checked-continuation crash during voice discovery and entered a restart backoff. The result covers one macOS build and does not establish system playback or behaviour on older versions.

[Apple's speech provider API reference](https://developer.apple.com/documentation/avfaudio/avspeechsynthesisprovideraudiounit) describes a network restriction without a platform qualifier. Keep the documented policy and the observed runtime behaviour distinct.
