#if canImport(AppKit)
import AppKit
#endif
import SwiftUI
import UniformTypeIdentifiers
import VoiceGardenBridge

struct VoiceEnginesView: View {
    @EnvironmentObject private var store: VoiceEngineStore
    @State private var selection: String?
    let browse: (String) -> Void

    var body: some View {
        #if os(macOS)
        HSplitView {
            List(selection: $selection) {
                ForEach(store.engines) { engine in
                    HStack {
                        Label(engine.name, systemImage: engine.capabilities.requiresInternet ? "cloud" : "cpu")
                        Spacer()
                        if store.enabled.contains(engine.id) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                .accessibilityLabel("Enabled")
                        }
                    }
                    .tag(engine.id)
                }
            }
            .frame(minWidth: 230, idealWidth: 260)

            if let selection, let engine = store.engine(selection) {
                EngineSettingsView(engine: engine, browse: browse).id(selection)
            } else {
                ContentUnavailableView(store.setupError ?? "Select a voice engine", systemImage: "switch.2")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if selection == nil { selection = store.engine("sherpaonnx")?.id ?? store.engines.first?.id } }
        #else
        NavigationStack {
            List(store.engines) { engine in
                NavigationLink {
                    EngineSettingsView(engine: engine, browse: browse).id(engine.id)
                } label: {
                    HStack {
                        Label(engine.name, systemImage: engine.capabilities.requiresInternet ? "cloud" : "cpu")
                        Spacer()
                        if store.enabled.contains(engine.id) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                .accessibilityLabel("Enabled")
                        }
                    }
                }
            }
            .navigationTitle("Voice Engines")
        }
        #endif
    }
}

private struct EngineSettingsView: View {
    @EnvironmentObject private var store: VoiceEngineStore
    let engine: EngineSetup
    let browse: (String) -> Void
    @State private var values: [String: String] = [:]
    @State private var huggingFaceToken = ""
    @State private var status = ""
    @State private var working = false
    @FocusState private var fieldFocused: Bool
    #if os(iOS)
    @State private var importing = false
    @State private var importField: EngineSetup.Field?
    #endif

    private var usesVoiceStore: Bool {
        ["sherpaonnx", "qwen3-local", "omnivoice-local", "phonon"].contains(engine.id)
    }

    var body: some View {
        Form {
            Section {
                Toggle("Enable \(engine.name)", isOn: Binding(
                    get: { store.enabled.contains(engine.id) },
                    set: { store.setEnabled(engine.id, $0) }
                ))
                if store.enabled.contains(engine.id),
                   store.models.contains(where: { $0.engine == engine.id && !$0.requiresReference })
                    || (engine.capabilities.requiresInternet && store.isConfigured(engine)) {
                    Button("Browse Voices") { browse(engine.id) }
                }
                if engine.id == "pocket" {
                    Text("Pocket requires an extracted model bundle and a reference WAV. Its phoneme bundle accepts IPA input.")
                        .foregroundStyle(.secondary)
                }
            }
            if engine.id == "phonon" {
                Section("Credentials") {
                    SecureField("Hugging Face access token", text: $huggingFaceToken)
                    Text(store.phononTokenSaved ? "Token saved in Keychain." : "Required only for gated Phonon downloads.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Save Token") { Task { await savePhononCredential(huggingFaceToken) } }
                            .disabled(huggingFaceToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if store.phononTokenSaved {
                            Button("Remove Token") { Task { await savePhononCredential(nil) } }
                        }
                    }
                    .disabled(working || store.modelOperation != nil)
                }
            }
            if !engine.fields.isEmpty {
                Section("Settings") {
                    if usesVoiceStore {
                        DisclosureGroup("Advanced") { engineFields }
                    } else {
                        engineFields
                    }
                }
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
        #if os(macOS)
        .frame(minWidth: 360)
        #endif
        .doneAboveKeyboard($fieldFocused)
        .onAppear { values = store.settings(engine) }
        #if os(iOS)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .data], allowsMultipleSelection: false) { result in
            let field = importField
            importField = nil
            guard let field else { return }
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                copyAsset(url, field: field)
            case .failure(let error):
                status = error.localizedDescription
            }
        }
        #endif
    }

    @ViewBuilder
    private var engineFields: some View {
        ForEach(engine.fields) { field in
            fieldControl(field)
            if let help = field.helpText { Text(help).font(.caption).foregroundStyle(.secondary) }
        }
        if engine.id == "google" {
            SecureField("OAuth access token (Instant Custom Voice)", text: Binding(
                get: { values["accessToken"] ?? "" }, set: { values["accessToken"] = $0 }
            ))
            .focused($fieldFocused)
        }
        HStack {
            Button("Save") { save() }
                .buttonStyle(.borderedProminent)
            if engine.capabilities.requiresInternet {
                Button("Verify Credentials") { Task { await verify() } }
                    .disabled(working)
            }
        }
    }

    @ViewBuilder
    private func fieldControl(_ field: EngineSetup.Field) -> some View {
        let value = Binding(get: { values[field.key] ?? "" }, set: { values[field.key] = $0 })
        let label = field.required && !usesVoiceStore ? "\(field.label) *" : field.label
        switch field.kind {
        case "secret":
            SecureField(label, text: value)
                .focused($fieldFocused)
        case "filePath", "directoryPath":
            LabeledContent(label) {
                HStack {
                    Text(value.wrappedValue.isEmpty ? "Choose…" : URL(fileURLWithPath: value.wrappedValue).lastPathComponent)
                        .lineLimit(1)
                    #if os(macOS)
                    Button("Browse…") { importPath(field) }.disabled(working)
                    #else
                    // iOS has no folder picker, so only a file can be chosen.
                    if field.kind == "filePath" {
                        Button("Browse…") {
                            importField = field
                            importing = true
                        }
                        .disabled(working)
                    }
                    #endif
                    if !value.wrappedValue.isEmpty {
                        Button("Clear", systemImage: "xmark.circle") { value.wrappedValue = "" }
                            .labelStyle(.iconOnly)
                    }
                }
            }
        case "choice" where field.choices?.isEmpty == false:
            TextField(label, text: value)
                .focused($fieldFocused)
            Menu("Suggested \(field.label)") {
                ForEach(field.choices ?? [], id: \.self) { choice in Button(choice) { value.wrappedValue = choice } }
            }
        default:
            TextField(label, text: value)
                .focused($fieldFocused)
        }
    }

    private func save() {
        let cleaned = values.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        store.saveSettings(cleaned, engine: engine)
        status = "Settings saved."
    }

    private func savePhononCredential(_ token: String?) async {
        guard !working, store.modelOperation == nil else { return }
        working = true
        defer { working = false }
        do {
            try await store.savePhononToken(token?.trimmingCharacters(in: .whitespacesAndNewlines))
            huggingFaceToken = ""
            status = token == nil ? "Saved token removed." : "Token saved."
        } catch {
            status = error.localizedDescription
        }
    }

    private func verify() async {
        let credentials = values.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let id = engine.id
        working = true
        defer { working = false }
        do {
            let result = try await Task.detached {
                try VoiceGardenRuntime.checkCredentials(engine: id, settings: credentials)
            }.value
            status = switch result {
            case .verified: "Credentials verified."
            case .unverified: "This provider does not offer an authenticated credential check. Try a voice in Playground."
            }
        } catch { status = error.localizedDescription }
    }

    #if os(macOS)
    private func importPath(_ field: EngineSetup.Field) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = field.kind == "directoryPath"
        panel.canChooseFiles = !panel.canChooseDirectories
        guard panel.runModal() == .OK, let url = panel.url else { return }
        copyAsset(url, field: field)
    }
    #endif

    /// Copies a chosen file into the app's own storage, so the setting keeps
    /// working after the picker closes.
    private func copyAsset(_ url: URL, field: EngineSetup.Field) {
        let folder = "imports/\(engine.id)/\(field.key)/\(UUID().uuidString)"
        working = true
        status = "Copying \(url.lastPathComponent)…"
        Task {
            defer { working = false }
            do {
                let imported = try await Task.detached {
                    try VoiceGardenStorage.importAsset(url, subdirectory: folder)
                }.value
                values[field.key] = imported.path
                status = "File ready. Save to apply this setting."
            } catch { status = error.localizedDescription }
        }
    }
}
