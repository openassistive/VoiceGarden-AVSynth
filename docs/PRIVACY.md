# Privacy Policy

**VoiceGarden** for macOS and iOS is an open-source, non-profit project.

## Analytics

VoiceGarden can send anonymous usage analytics to help us understand which voices and
features are used, and how fast the speech starts. This is **opt-in** — off by
default, and nothing is sent until you answer yes.

### What we collect

- App launch events, with the app version and the system build
- Which voice engines are enabled, and how many models are installed (counts per
  engine, never model or voice names)
- Speech requests per voice engine: how many, how many completed, how many were
  cancelled, how many failed, and the time to the first audio (the median and the
  90th percentile)
- Synthesis failures, by the runtime's own error code, such as `NetworkError` or
  `ModelNotFound`
- The number of voices registered with system speech

### What we do NOT collect

- ❌ Text spoken by the user
- ❌ API keys or credentials
- ❌ Voice names or model names (only the engine type and counts)
- ❌ Personal information (name, email; the IP address is not stored)
- ❌ Audio content
- ❌ File system paths

### How to control it

- **Enable/disable**: VoiceGarden → Settings… → "Send anonymous usage analytics" on
  macOS, and the Privacy tab on iOS
- **The quick start asks once**, on its last page, the first time it is run. The
  answer is remembered.
- **Stored setting**: `group.org.voicegarden.mac` on macOS and
  `group.org.voicegarden.ios` on iOS, the `analytics_enabled` key
- **Anonymous ID**: the same group, the `analytics_id` key (a random string made on
  this machine, not linked to any account). Deleting it starts a new one.

### The speech extension

The speech extension that the system loads for system speech sends nothing on its
own. On macOS it has no network permission at all, so it cannot: it writes
anonymous counts into the shared app group and the app sends them.

On iOS the extension may reach the network, because a voice that needs a cloud
provider can be offered to the system there. When such a voice is used, the text
being spoken goes from the extension to that provider, in the same way it goes
from the app to the provider when the voice is played in the app. The extension
sends the text to be spoken and nothing else — no voice names, no file paths, no
personal information.

### Data processor

Analytics are processed by [PostHog](https://posthog.com) (EU-hosted, GDPR
compliant). They go to the same project as the Windows build.

### Open source

The analytics code is in `VoiceGardenBridge/Sources/VoiceGardenBridge/Analytics.swift`
— fully auditable. You can verify exactly what is sent.
