import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VoiceGardenBridge

struct VoiceEnginesView: View {
    @EnvironmentObject private var store: VoiceEngineStore
    @State private var selection: String?

    var body: some View {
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
                EngineSettingsView(engine: engine).id(selection)
            } else {
                ContentUnavailableView(store.setupError ?? "Select a voice engine", systemImage: "switch.2")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if selection == nil { selection = store.engines.first?.id } }
    }
}

private struct EngineSettingsView: View {
    @EnvironmentObject private var store: VoiceEngineStore
    let engine: EngineSetup
    @State private var values: [String: String] = [:]
    @State private var status = ""
    @State private var working = false

    private var downloadableGGUF: Bool { ["qwen3-local", "omnivoice-local"].contains(engine.id) }
    private var manualKeys: Set<String> {
        engine.id == "qwen3-local" ? ["modelsDir"] : ["modelPath", "codecPath"]
    }

    var body: some View {
        Form {
            Section {
                Toggle("Enable \(engine.name)", isOn: Binding(
                    get: { store.enabled.contains(engine.id) },
                    set: { store.setEnabled(engine.id, $0) }
                ))
                if engine.id == "sherpaonnx" {
                    Text("Install Sherpa models in Voice Store.")
                        .foregroundStyle(.secondary)
                }
                if engine.id == "pocket" {
                    Text("Pocket requires an extracted model bundle and a reference WAV. Its phoneme bundle accepts IPA input.")
                        .foregroundStyle(.secondary)
                }
            }
            if downloadableGGUF {
                Section("Model") {
                    ForEach(store.models.filter { $0.engine == engine.id }) { model in
                        LabeledContent {
                            HStack {
                                if model.installed { Label("Installed", systemImage: "checkmark.circle") }
                                ModelInstallControl(model: model)
                            }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(model.name)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(model.filesizeMb * 1_000_000),
                                                               countStyle: .file))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !store.modelStatus.isEmpty { Text(store.modelStatus).foregroundStyle(.secondary) }
                }
            }
            if !engine.fields.isEmpty {
                Section("Settings") {
                    if downloadableGGUF {
                        DisclosureGroup("Use existing model files") {
                            ForEach(engine.fields.filter { manualKeys.contains($0.key) }) { field in
                                fieldControl(field)
                            }
                        }
                    }
                    ForEach(engine.fields.filter { !downloadableGGUF || !manualKeys.contains($0.key) }) { field in
                        fieldControl(field)
                        if let help = field.helpText { Text(help).font(.caption).foregroundStyle(.secondary) }
                    }
                    if engine.id == "google" {
                        SecureField("OAuth access token (Instant Custom Voice)", text: Binding(
                            get: { values["accessToken"] ?? "" }, set: { values["accessToken"] = $0 }
                        ))
                    }
                    HStack {
                        Button("Save") { save() }
                            .buttonStyle(.borderedProminent)
                        if engine.capabilities.requiresInternet {
                            Button("Verify Credentials") {
                                Task { await verify() }
                            }
                            .disabled(working)
                        }
                    }
                }
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
        .frame(minWidth: 360)
        .onAppear { values = store.settings(engine) }
    }

    @ViewBuilder
    private func fieldControl(_ field: EngineSetup.Field) -> some View {
        let value = Binding(get: { values[field.key] ?? "" }, set: { values[field.key] = $0 })
        let label = field.required && !downloadableGGUF ? "\(field.label) *" : field.label
        switch field.kind {
        case "secret":
            SecureField(label, text: value)
        case "filePath", "directoryPath":
            LabeledContent(label) {
                HStack {
                    Text(value.wrappedValue.isEmpty ? "Choose…" : URL(fileURLWithPath: value.wrappedValue).lastPathComponent)
                        .lineLimit(1)
                    Button("Browse…") { importPath(field) }.disabled(working)
                    if !value.wrappedValue.isEmpty {
                        Button("Clear", systemImage: "xmark.circle") { value.wrappedValue = "" }
                            .labelStyle(.iconOnly)
                    }
                }
            }
        case "choice" where field.choices?.isEmpty == false:
            TextField(label, text: value)
            Menu("Suggested \(field.label)") {
                ForEach(field.choices ?? [], id: \.self) { choice in Button(choice) { value.wrappedValue = choice } }
            }
        default:
            TextField(label, text: value)
        }
    }

    private func save() {
        let cleaned = values.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        store.saveSettings(cleaned, engine: engine)
        status = "Settings saved."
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

    private func importPath(_ field: EngineSetup.Field) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = field.kind == "directoryPath"
        panel.canChooseFiles = !panel.canChooseDirectories
        guard panel.runModal() == .OK, let url = panel.url else { return }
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
