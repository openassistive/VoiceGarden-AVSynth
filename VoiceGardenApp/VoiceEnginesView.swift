import SwiftUI
import VoiceGardenBridge

/// Master switchboard for every speech engine — local ONNX and cloud.
/// Each engine can be enabled/disabled; cloud engines expose their
/// credential fields inline.
struct VoiceEnginesView: View {
    @ObservedObject private var store = VoiceEngineStore.shared

    @State private var selectedEngineID: String = "azure"
    @State private var validationStatus: [String: String] = [:]
    @State private var isValidating: [String: Bool] = [:]

    // Cloud credential fields — written through to the App Group suite.
    private static let appGroupStore = VoiceEngineStore.appGroupStore
    @AppStorage("azure_speech_key", store: appGroupStore) private var azureSpeechKey: String = ""
    @AppStorage("azure_region", store: appGroupStore) private var azureRegion: String = "eastus"
    @AppStorage("elevenlabs_api_key", store: appGroupStore) private var elevenLabsKey: String = ""
    @AppStorage("openai_api_key", store: appGroupStore) private var openAIKey: String = ""
    @AppStorage("google_tts_key", store: appGroupStore) private var googleKey: String = ""
    @AppStorage("aws_polly_key", store: appGroupStore) private var awsKey: String = ""
    @AppStorage("watson_key", store: appGroupStore) private var watsonKey: String = ""
    @AppStorage("wit_key", store: appGroupStore) private var witKey: String = ""
    @AppStorage("cartesia_key", store: appGroupStore) private var cartesiaKey: String = ""
    @AppStorage("deepgram_key", store: appGroupStore) private var deepgramKey: String = ""
    @AppStorage("playht_key", store: appGroupStore) private var playhtKey: String = ""
    @AppStorage("rime_key", store: appGroupStore) private var rimeKey: String = ""
    @AppStorage("inworld_key", store: appGroupStore) private var inworldKey: String = ""

    var body: some View {
        HStack(spacing: 0) {
            engineList
            Divider()
            engineDetail
        }
        .onAppear { selectFirstUnavailableIfNeeded() }
    }

    // MARK: - Sidebar

    private var engineList: some View {
        List(selection: $selectedEngineID) {
            localSection
            cloudSection
        }
        .frame(minWidth: 260, maxWidth: 300)
        .listStyle(.sidebar)
    }

    private var localSection: some View {
        Section(VoiceEngine.Kind.local.rawValue) {
            ForEach(engines(ofKind: .local)) { engine in
                engineButton(engine)
            }
        }
    }

    private var cloudSection: some View {
        Section(VoiceEngine.Kind.cloud.rawValue) {
            ForEach(engines(ofKind: .cloud)) { engine in
                engineButton(engine)
            }
        }
    }

    private func engineButton(_ engine: VoiceEngine) -> some View {
        Button(action: { selectedEngineID = engine.id }) {
            engineRow(engine)
        }
        .buttonStyle(.plain)
        .listRowBackground(rowBackground(engine))
    }

    private func rowBackground(_ engine: VoiceEngine) -> Color {
        selectedEngineID == engine.id ? Color.accentColor.opacity(0.15) : Color.clear
    }

    private func engines(ofKind kind: VoiceEngine.Kind) -> [VoiceEngine] {
        VoiceEngineStore.catalog.filter { $0.kind == kind }
    }

    private func engineRow(_ engine: VoiceEngine) -> some View {
        HStack {
            Image(systemName: engine.iconName)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(engine.name)
                    .font(.body)
                    .bold(selectedEngineID == engine.id)
                Text(statusLine(engine))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { store.isEnabled(engine.id) },
                set: { store.setEnabled(engine.id, $0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func statusLine(_ engine: VoiceEngine) -> String {
        let enabled = store.isEnabled(engine.id)
        switch engine.kind {
        case .local:
            let count = localModelCount()
            return enabled ? "On • \(count) model\(count == 1 ? "" : "s") installed" : "Off"
        case .cloud:
            if !VoiceEngineStore.isConfigured(engine) { return "Needs API key" }
            return enabled ? "On" : "Configured • Off"
        }
    }

    private func localModelCount() -> Int {
        let fm = FileManager.default
        var count = 0
        let dirs = [
            fm.containerURL(forSecurityApplicationGroupIdentifier: VoiceEngineStore.appGroupID)?.appendingPathComponent("models"),
            fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("VoiceGarden/models"),
            URL(fileURLWithPath: "/Users/Shared/VoiceGarden/models"),
        ].compactMap { $0 }
        for dir in dirs {
            if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                count += files.filter { $0.pathExtension == "onnx" }.count
            }
        }
        return count
    }

    private func selectFirstUnavailableIfNeeded() {
        if VoiceEngineStore.catalog.first(where: { $0.id == selectedEngineID }) == nil {
            selectedEngineID = VoiceEngineStore.catalog.first?.id ?? "onnx-local"
        }
    }

    // MARK: - Detail pane

    private var engineDetail: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let engine = store.engine(withID: selectedEngineID) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: engine.iconName)
                            .foregroundStyle(.secondary)
                        Text(engine.name).font(.title2).bold()
                        Spacer()
                        Toggle("Enabled", isOn: Binding(
                            get: { store.isEnabled(engine.id) },
                            set: { store.setEnabled(engine.id, $0) }
                        ))
                        .toggleStyle(.switch)
                    }
                    Text(engine.description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(engine.kind == .local
                         ? "Voices are model files you download in the Voice Store; synthesis runs fully offline."
                         : "Voices are fetched live from the provider once your API key is validated. Internet required at synthesis time.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                Form {
                    switch engine.kind {
                    case .local:
                        Section("Local Voices") {
                            Text("\(localModelCount()) model(s) installed. Browse and download voices in the Voice Store tab.")
                                .foregroundStyle(.secondary)
                        }
                    case .cloud:
                        Section("API Authentication") {
                            credentialFields(for: engine)
                        }
                        Section {
                            Toggle("Enable \(engine.name) voices", isOn: Binding(
                                get: { store.isEnabled(engine.id) && VoiceEngineStore.isConfigured(engine) },
                                set: { store.setEnabled(engine.id, $0) }
                            ))
                            .disabled(!VoiceEngineStore.isConfigured(engine))
                            Text(VoiceEngineStore.isConfigured(engine)
                                 ? "Enabled engines appear in the Playground filter and the Voice Store."
                                 : "Validate an API key first to enable this engine.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func credentialFields(for engine: VoiceEngine) -> some View {
        switch engine.id {
        case "azure":
            SecureField("Azure Subscription Key", text: $azureSpeechKey)
            TextField("Azure Region (e.g. eastus)", text: $azureRegion)
            validateButton(for: engine, apiKey: azureSpeechKey, extraParam: azureRegion)
        case "elevenlabs":
            SecureField("ElevenLabs API Key (xi-api-key)", text: $elevenLabsKey)
            validateButton(for: engine, apiKey: elevenLabsKey)
        case "openai":
            SecureField("OpenAI API Key (sk-...)", text: $openAIKey)
            validateButton(for: engine, apiKey: openAIKey)
        case "google":
            SecureField("Google Cloud API Key", text: $googleKey)
            validateButton(for: engine, apiKey: googleKey)
        case "aws":
            SecureField("AWS Access Key / Secret", text: $awsKey)
            validateButton(for: engine, apiKey: awsKey)
        case "watson":
            SecureField("IBM Watson API Key", text: $watsonKey)
            validateButton(for: engine, apiKey: watsonKey)
        case "wit":
            SecureField("Wit.ai Server Access Token", text: $witKey)
            validateButton(for: engine, apiKey: witKey)
        case "cartesia":
            SecureField("Cartesia API Key", text: $cartesiaKey)
            validateButton(for: engine, apiKey: cartesiaKey)
        case "deepgram":
            SecureField("Deepgram API Key", text: $deepgramKey)
            validateButton(for: engine, apiKey: deepgramKey)
        case "playht":
            SecureField("Play.ht API Key", text: $playhtKey)
            validateButton(for: engine, apiKey: playhtKey)
        case "rime":
            SecureField("Rime API Key", text: $rimeKey)
            validateButton(for: engine, apiKey: rimeKey)
        case "inworld":
            SecureField("Inworld API Key", text: $inworldKey)
            validateButton(for: engine, apiKey: inworldKey)
        default:
            Text("No configuration required.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func validateButton(for engine: VoiceEngine, apiKey: String, extraParam: String = "") -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(action: { validate(engine: engine, apiKey: apiKey, extraParam: extraParam) }) {
                    if isValidating[engine.id] == true {
                        ProgressView().scaleEffect(0.8)
                    } else {
                        Label("Validate & Enable", systemImage: "checkmark.seal.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let status = validationStatus[engine.id] {
                if status.starts(with: "VALID") {
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                        Text(status.replacingOccurrences(of: "VALID: ", with: ""))
                            .font(.callout).foregroundColor(.green)
                    }
                } else {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.red)
                        Text(status.replacingOccurrences(of: "INVALID: ", with: ""))
                            .font(.callout).foregroundColor(.red)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func validate(engine: VoiceEngine, apiKey: String, extraParam: String) {
        isValidating[engine.id] = true
        validationStatus[engine.id] = nil

        DispatchQueue.global(qos: .userInitiated).async {
            let result = VoiceGardenEngine.validateCredentials(
                provider: engine.id, apiKey: apiKey, extraParam: extraParam)

            DispatchQueue.main.async {
                self.isValidating[engine.id] = false
                switch result {
                case .success:
                    self.validationStatus[engine.id] = "VALID: Credentials verified — engine enabled."
                    Self.appGroupStore.set(apiKey, forKey: engine.credentialKey ?? "")
                    if let extraKey = engine.extraKey {
                        Self.appGroupStore.set(extraParam, forKey: extraKey)
                    }
                    self.store.enableAfterCredentialSave(engine.id)
                    NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
                case .failure(let error):
                    self.validationStatus[engine.id] = "INVALID: \(error.localizedDescription)"
                }
            }
        }
    }
}
