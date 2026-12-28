import SwiftUI
import VoiceGardenBridge

/// The privacy settings, reachable with VoiceGarden → Settings… (⌘,).
///
/// The analytics are opt-in. The question is asked once, on the first run, and the
/// answer can be changed here at any time.
struct PrivacySettingsView: View {
    @State private var enabled = Analytics.isEnabled

    var body: some View {
        Form {
            Section("Anonymous usage analytics") {
                Toggle("Send anonymous usage analytics", isOn: $enabled)
                Text("Helps us see which voices and features are used, and how fast the speech starts. "
                     + "Off by default, and nothing is sent until you turn it on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Never sent: the text you speak, voice names, API keys, personal information, "
                     + "audio, or file paths.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Text("Anonymous ID")
                    Spacer()
                    Text(Analytics.distinctId.prefix(8) + "…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .font(.caption)
            }
            Section {
                Text("The analytics are processed by PostHog (EU hosted).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 320)
        .onChange(of: enabled) { _, newValue in
            Analytics.isEnabled = newValue
            Analytics.promptShown = true
            // The app may hold events the extension queued before the answer.
            if newValue { Analytics.flushQueue() }
        }
    }
}
