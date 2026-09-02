import SwiftUI
import VoiceGardenBridge

struct EngineCredential: Identifiable {
    let id: String
    let name: String
    let description: String
    let requiresRegion: Bool
}

struct CredentialManagerView: View {
    private static let appGroupStore = UserDefaults(suiteName: "group.org.voicegarden.mac")!

    @AppStorage("elevenlabs_api_key", store: appGroupStore) private var elevenLabsKey: String = ""
    @AppStorage("openai_api_key", store: appGroupStore) private var openAIKey: String = ""
    @AppStorage("azure_speech_key", store: appGroupStore) private var azureSpeechKey: String = ""
    @AppStorage("azure_region", store: appGroupStore) private var azureRegion: String = "eastus"
    @AppStorage("google_tts_key", store: appGroupStore) private var googleKey: String = ""
    @AppStorage("aws_polly_key", store: appGroupStore) private var awsKey: String = ""
    @AppStorage("watson_key", store: appGroupStore) private var watsonKey: String = ""
    @AppStorage("wit_key", store: appGroupStore) private var witKey: String = ""
    @AppStorage("cartesia_key", store: appGroupStore) private var cartesiaKey: String = ""
    @AppStorage("deepgram_key", store: appGroupStore) private var deepgramKey: String = ""
    @AppStorage("playht_key", store: appGroupStore) private var playhtKey: String = ""
    @AppStorage("rime_key", store: appGroupStore) private var rimeKey: String = ""
    @AppStorage("inworld_key", store: appGroupStore) private var inworldKey: String = ""

    @State private var selectedProvider: String = "azure"
    @State private var validationStatus: [String: String] = [:]
    @State private var isValidating: [String: Bool] = [:]

    let providers: [EngineCredential] = [
        EngineCredential(id: "azure", name: "Azure Speech Services", description: "Microsoft Azure Cognitive Services Speech API", requiresRegion: true),
        EngineCredential(id: "elevenlabs", name: "ElevenLabs", description: "High-fidelity neural voice cloning & streaming", requiresRegion: false),
        EngineCredential(id: "openai", name: "OpenAI Speech", description: "OpenAI tts-1 / tts-1-hd API endpoints", requiresRegion: false),
        EngineCredential(id: "google", name: "Google Cloud TTS", description: "Google Cloud Neural2 and Journey voices", requiresRegion: false),
        EngineCredential(id: "aws", name: "Amazon Polly", description: "AWS Neural and Generative Polly voices", requiresRegion: true),
        EngineCredential(id: "watson", name: "IBM Watson TTS", description: "IBM Watson Neural Voice Synthesis", requiresRegion: false),
        EngineCredential(id: "wit", name: "Wit.ai (Meta Speech)", description: "Meta Wit.ai Speech Synthesis API", requiresRegion: false),
        EngineCredential(id: "cartesia", name: "Cartesia AI", description: "Cartesia Sonic low-latency neural TTS", requiresRegion: false),
        EngineCredential(id: "deepgram", name: "Deepgram Aura", description: "Deepgram Aura real-time voice API", requiresRegion: false),
        EngineCredential(id: "playht", name: "Play.ht", description: "Play.ht Conversational AI voices", requiresRegion: false),
        EngineCredential(id: "rime", name: "Rime AI", description: "Rime AI fast neural speech models", requiresRegion: false),
        EngineCredential(id: "inworld", name: "Inworld AI", description: "Inworld Interactive Character voices", requiresRegion: false)
    ]

    private func isConfigured(_ providerId: String) -> Bool {
        switch providerId {
        case "azure": return !azureSpeechKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "elevenlabs": return !elevenLabsKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "openai": return !openAIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "google": return !googleKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "aws": return !awsKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "watson": return !watsonKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "wit": return !witKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "cartesia": return !cartesiaKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "deepgram": return !deepgramKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "playht": return !playhtKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "rime": return !rimeKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "inworld": return !inworldKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: return false
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            // Sidebar List of Cloud Providers
            List(providers) { provider in
                Button(action: { selectedProvider = provider.id }) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(provider.name)
                                .font(.body)
                                .bold(selectedProvider == provider.id)
                            Text(provider.description)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if isConfigured(provider.id) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(selectedProvider == provider.id ? Color.accentColor.opacity(0.15) : Color.clear)
            }
            .frame(minWidth: 240, maxWidth: 280)
            .listStyle(.sidebar)

            Divider()

            // Detail Configuration Pane
            VStack(alignment: .leading, spacing: 20) {
                if let provider = providers.first(where: { $0.id == selectedProvider }) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(provider.name)
                            .font(.title2)
                            .bold()
                        Text(provider.description)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }

                    Form {
                        Section(header: Text("API Authentication")) {
                            if selectedProvider == "azure" {
                                SecureField("Azure Subscription Key", text: $azureSpeechKey)
                                TextField("Azure Region (e.g. eastus)", text: $azureRegion)
                                validateButton(for: "azure", apiKey: azureSpeechKey, extraParam: azureRegion)
                            } else if selectedProvider == "elevenlabs" {
                                SecureField("ElevenLabs API Key (xi-api-key)", text: $elevenLabsKey)
                                validateButton(for: "elevenlabs", apiKey: elevenLabsKey)
                            } else if selectedProvider == "openai" {
                                SecureField("OpenAI API Key (sk-...)", text: $openAIKey)
                                validateButton(for: "openai", apiKey: openAIKey)
                            } else if selectedProvider == "google" {
                                SecureField("Google Cloud API Key", text: $googleKey)
                                validateButton(for: "google", apiKey: googleKey)
                            } else if selectedProvider == "aws" {
                                SecureField("AWS Access Key / Secret", text: $awsKey)
                                validateButton(for: "aws", apiKey: awsKey)
                            } else if selectedProvider == "watson" {
                                SecureField("IBM Watson API Key", text: $watsonKey)
                                validateButton(for: "watson", apiKey: watsonKey)
                            } else if selectedProvider == "wit" {
                                SecureField("Wit.ai Server Access Token", text: $witKey)
                                validateButton(for: "wit", apiKey: witKey)
                            } else if selectedProvider == "cartesia" {
                                SecureField("Cartesia API Key", text: $cartesiaKey)
                                validateButton(for: "cartesia", apiKey: cartesiaKey)
                            } else if selectedProvider == "deepgram" {
                                SecureField("Deepgram API Key", text: $deepgramKey)
                                validateButton(for: "deepgram", apiKey: deepgramKey)
                            } else if selectedProvider == "playht" {
                                SecureField("Play.ht API Key", text: $playhtKey)
                                validateButton(for: "playht", apiKey: playhtKey)
                            } else if selectedProvider == "rime" {
                                SecureField("Rime API Key", text: $rimeKey)
                                validateButton(for: "rime", apiKey: rimeKey)
                            } else if selectedProvider == "inworld" {
                                SecureField("Inworld API Key", text: $inworldKey)
                                validateButton(for: "inworld", apiKey: inworldKey)
                            }
                        }
                    }

                    Spacer()
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private func validateButton(for provider: String, apiKey: String, extraParam: String = "") -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(action: {
                    validateProvider(provider: provider, apiKey: apiKey, extraParam: extraParam)
                }) {
                    if isValidating[provider] == true {
                        ProgressView()
                            .scaleEffect(0.8)
                    } else {
                        Label("Validate & Save Credentials", systemImage: "checkmark.seal.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let status = validationStatus[provider] {
                if status.starts(with: "VALID") {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text(status.replacingOccurrences(of: "VALID: ", with: ""))
                            .font(.callout)
                            .foregroundColor(.green)
                    }
                } else {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                        Text(status.replacingOccurrences(of: "INVALID: ", with: ""))
                            .font(.callout)
                            .foregroundColor(.red)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func validateProvider(provider: String, apiKey: String, extraParam: String) {
        isValidating[provider] = true
        validationStatus[provider] = nil

        DispatchQueue.global(qos: .userInitiated).async {
            let result = VoiceGardenEngine.validateCredentials(provider: provider, apiKey: apiKey, extraParam: extraParam)

            DispatchQueue.main.async {
                self.isValidating[provider] = false
                switch result {
                case .success:
                    self.validationStatus[provider] = "VALID: Credentials successfully verified and saved!"
                    // Sync to App Group suite & post notification
                    let groupDefaults = UserDefaults(suiteName: "group.org.voicegarden.mac") ?? .standard
                    groupDefaults.set(apiKey, forKey: "\(provider)_api_key")
                    if provider == "azure" {
                        groupDefaults.set(apiKey, forKey: "azure_speech_key")
                        groupDefaults.set(extraParam, forKey: "azure_region")
                    }
                    NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
                case .failure(let error):
                    self.validationStatus[provider] = "INVALID: \(error.localizedDescription)"
                }
            }
        }
    }
}
