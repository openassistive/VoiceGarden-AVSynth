import SwiftUI
import Foundation
import VoiceGardenBridge

extension Notification.Name {
    /// Ask the app to switch to the Voice Engines tab.
    static let switchToEnginesTab = Notification.Name("org.voicegarden.switchToEnginesTab")
}

/// A speech engine — either a cloud provider or a local ONNX runtime — that
/// can be enabled or disabled by the user.
struct VoiceEngine: Identifiable, Hashable {
    enum Kind: String, Hashable {
        case cloud = "Cloud"
        case local = "Local"
    }

    let id: String
    let name: String
    let kind: Kind
    let description: String
    let requiresRegion: Bool
    /// App Group defaults key holding the API key (cloud engines only).
    let credentialKey: String?
    /// Optional secondary setting key (e.g. azure region).
    let extraKey: String?
    /// Symbols/icon name.
    let iconName: String

    var credentialDefaultsKey: String { "engine_enabled_\(id)" }
}

/// Shared store: which engines the user has enabled. Persisted in the App
/// Group suite so the AudioUnit extension can honour the same switches.
@MainActor
final class VoiceEngineStore: ObservableObject {
    static let appGroupID = "group.org.voicegarden.mac"
    static let appGroupStore = UserDefaults(suiteName: appGroupID)!
    static let enabledKey = "enabled_engines"

    /// Shared instance — every tab observes the same store so toggles in
    /// Voice Engines immediately affect Playground and the Voice Store.
    static let shared = VoiceEngineStore()

    /// The full engine catalog: one local runtime + the cloud providers.
    static let catalog: [VoiceEngine] = [
        VoiceEngine(
            id: "onnx-local", name: "ONNX Local (floravox)", kind: .local,
            description: "Offline neural voices — piper/MMS/Matcha/Kokoro models run on-device",
            requiresRegion: false, credentialKey: nil, extraKey: nil,
            iconName: "cpu"),
        VoiceEngine(
            id: "azure", name: "Azure Speech", kind: .cloud,
            description: "Microsoft Azure Cognitive Services Speech API",
            requiresRegion: true, credentialKey: "azure_speech_key", extraKey: "azure_region",
            iconName: "cloud"),
        VoiceEngine(
            id: "elevenlabs", name: "ElevenLabs", kind: .cloud,
            description: "High-fidelity neural voice cloning & streaming",
            requiresRegion: false, credentialKey: "elevenlabs_api_key", extraKey: nil,
            iconName: "cloud"),
        VoiceEngine(
            id: "openai", name: "OpenAI Speech", kind: .cloud,
            description: "OpenAI tts-1 / tts-1-hd API endpoints",
            requiresRegion: false, credentialKey: "openai_api_key", extraKey: nil,
            iconName: "cloud"),
        VoiceEngine(
            id: "google", name: "Google Cloud TTS", kind: .cloud,
            description: "Google Cloud Neural2 and Journey voices",
            requiresRegion: false, credentialKey: "google_tts_key", extraKey: nil,
            iconName: "cloud"),
        VoiceEngine(
            id: "aws", name: "Amazon Polly", kind: .cloud,
            description: "AWS Neural and Generative Polly voices",
            requiresRegion: true, credentialKey: "aws_polly_key", extraKey: nil,
            iconName: "cloud"),
        VoiceEngine(
            id: "watson", name: "IBM Watson TTS", kind: .cloud,
            description: "IBM Watson Neural Voice Synthesis",
            requiresRegion: false, credentialKey: "watson_key", extraKey: nil,
            iconName: "cloud"),
        VoiceEngine(
            id: "wit", name: "Wit.ai (Meta Speech)", kind: .cloud,
            description: "Meta Wit.ai Speech Synthesis API",
            requiresRegion: false, credentialKey: "wit_key", extraKey: nil,
            iconName: "cloud"),
        VoiceEngine(
            id: "cartesia", name: "Cartesia AI", kind: .cloud,
            description: "Cartesia Sonic low-latency neural TTS",
            requiresRegion: false, credentialKey: "cartesia_key", extraKey: nil,
            iconName: "cloud"),
        VoiceEngine(
            id: "deepgram", name: "Deepgram Aura", kind: .cloud,
            description: "Deepgram Aura real-time voice API",
            requiresRegion: false, credentialKey: "deepgram_key", extraKey: nil,
            iconName: "cloud"),
        VoiceEngine(
            id: "playht", name: "Play.ht", kind: .cloud,
            description: "Play.ht Conversational AI voices",
            requiresRegion: false, credentialKey: "playht_key", extraKey: nil,
            iconName: "cloud"),
        VoiceEngine(
            id: "rime", name: "Rime AI", kind: .cloud,
            description: "Rime AI fast neural speech models",
            requiresRegion: false, credentialKey: "rime_key", extraKey: nil,
            iconName: "cloud"),
        VoiceEngine(
            id: "inworld", name: "Inworld AI", kind: .cloud,
            description: "Inworld Interactive Character voices",
            requiresRegion: false, credentialKey: "inworld_key", extraKey: nil,
            iconName: "cloud"),
    ]

    @Published var enabledEngines: Set<String> {
        didSet { persistEnabled() }
    }

    init() {
        let stored = Self.appGroupStore.stringArray(forKey: Self.enabledKey) ?? []
        if stored.isEmpty {
            // First run: local engine on by default, plus any cloud engine that
            // already has credentials (so nothing disappears for existing users).
            var initial: Set<String> = ["onnx-local"]
            for engine in Self.catalog where engine.kind == .cloud {
                if !Self.credentialValue(for: engine).isEmpty { initial.insert(engine.id) }
            }
            enabledEngines = initial
            persistEnabled()
        } else {
            enabledEngines = Set(stored)
        }
    }

    // MARK: - Queries

    func engine(withID id: String) -> VoiceEngine? {
        Self.catalog.first { $0.id == id }
    }

    func isEnabled(_ id: String) -> Bool {
        enabledEngines.contains(id)
    }

    /// Engine has its credentials/settings present (cloud), or always true (local).
    static func isConfigured(_ engine: VoiceEngine) -> Bool {
        guard engine.kind == .cloud else { return true }
        return !credentialValue(for: engine).isEmpty
    }

    static func credentialValue(for engine: VoiceEngine) -> String {
        guard let key = engine.credentialKey else { return "" }
        let trimmed = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let v = appGroupStore.string(forKey: key), !trimmed(v).isEmpty { return v }
        return trimmed(UserDefaults.standard.string(forKey: key) ?? "")
    }

    static func extraValue(for engine: VoiceEngine) -> String {
        guard let key = engine.extraKey else { return "" }
        return appGroupStore.string(forKey: key) ?? UserDefaults.standard.string(forKey: key) ?? ""
    }

    /// Enabled AND set up — appears in Playground filters and the Voice Store.
    func usableEngines() -> [VoiceEngine] {
        Self.catalog.filter { isEnabled($0.id) && Self.isConfigured($0) }
    }

    func engineID(forVoiceProvider providerName: String) -> String? {
        Self.catalog.first { $0.name == providerName }?.id
    }

    // MARK: - Mutation

    func setEnabled(_ id: String, _ on: Bool) {
        if on { enabledEngines.insert(id) } else { enabledEngines.remove(id) }
    }

    /// Auto-enable a cloud engine the moment its credentials validate.
    func enableAfterCredentialSave(_ id: String) {
        enabledEngines.insert(id)
    }

    private func persistEnabled() {
        Self.appGroupStore.set(Array(enabledEngines).sorted(), forKey: Self.enabledKey)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
    }
}
