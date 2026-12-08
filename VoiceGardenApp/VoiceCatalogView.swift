import SwiftUI
import VoiceGardenBridge

struct VoiceCatalogView: View {
    @EnvironmentObject private var store: VoiceEngineStore
    @State private var search = ""
    @State private var installedOnly = false
    @State private var section = "Models"
    @State private var service = ""
    @State private var removal: LocalModel?

    private var visibleModels: [LocalModel] {
        store.models.filter { model in
            store.enabled.contains(model.engine)
                && (!installedOnly || model.installed)
                && (search.isEmpty || ([model.name, model.id] + model.languages.map(\.name))
                    .contains { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    private var onlineEngines: [EngineSetup] {
        store.voiceEngines.filter(\.capabilities.requiresInternet)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Catalog", selection: $section) {
                Text("Models").tag("Models")
                Text("Online Voices").tag("Online")
                Text("System Voices").tag("System")
            }
            .pickerStyle(.segmented)

            switch section {
            case "Online": onlineVoices
            case "System": systemVoices
            default: modelCatalog
            }

            if !store.modelStatus.isEmpty { Text(store.modelStatus).font(.caption).foregroundStyle(.secondary) }
        }
        .padding()
        .confirmationDialog("Remove \(removal?.name ?? "model")?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible) {
            Button("Remove model", role: .destructive) {
                guard let model = removal else { return }
                removal = nil
                Task { await store.uninstall(model) }
            }
        } message: {
            Text("This removes the downloaded files and unregisters voices that use the model.")
        }
    }

    private var modelCatalog: some View {
        VStack(alignment: .leading) {
            HStack {
                TextField("Search models by name or language", text: $search)
                Toggle("Installed only", isOn: $installedOnly)
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.reloadModels() } }
                    .labelStyle(.iconOnly)
                    .disabled(store.modelOperation != nil)
            }
            List(visibleModels) { model in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.name).font(.headline)
                        Text(([store.engine(model.engine)?.name ?? model.engine,
                               model.languages.map(\.name).joined(separator: ", "),
                               model.filesizeMb > 0 ? "\(Int(model.filesizeMb.rounded())) MB" : "",
                               model.license].filter { !$0.isEmpty }).joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        if model.installed && model.availability != "ready" {
                            Text(modelStatus(model)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    ModelInstallControl(model: model)
                    if model.installed {
                        Button("Remove") { removal = model }.disabled(store.modelOperation != nil)
                    } else if !model.canInstall {
                        Text(modelStatus(model)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            if visibleModels.isEmpty {
                Text(installedOnly ? "No installed models match this filter." : "Enable an offline engine in Voice Engines to browse its models.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var onlineVoices: some View {
        VStack(alignment: .leading) {
            HStack {
                Picker("Engine", selection: $service) {
                    Text("Select an engine").tag("")
                    ForEach(onlineEngines) { Text($0.name).tag($0.id) }
                }
                Button("Refresh") { Task { await store.loadVoices(service, reload: true) } }
                    .disabled(service.isEmpty || store.loadingVoices.contains(service))
            }
            .task(id: service) {
                if !service.isEmpty { await store.loadVoices(service) }
            }
            .onChange(of: store.enabled) {
                if !onlineEngines.contains(where: { $0.id == service }) { service = "" }
            }
            if store.loadingVoices.contains(service) {
                ProgressView("Loading voices…")
            } else if let error = store.errors[service] {
                Text(error).foregroundStyle(.secondary)
            }
            List(store.voices(service)) { voice in
                LabeledContent(voice.name, value: voice.languageTags.joined(separator: ", "))
            }
        }
    }

    private var systemVoices: some View {
        List(store.registrations) { registration in
            HStack {
                VStack(alignment: .leading) {
                    Text(registration.voice.name)
                    if !store.enabled.contains(registration.voice.engine) {
                        Text("Engine disabled").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(registration.voice.languageTags.joined(separator: ", ")).foregroundStyle(.secondary)
                Button("Unregister") { store.toggleRegistration(registration.voice) }
            }
        }
        .overlay {
            if store.registrations.isEmpty {
                ContentUnavailableView("No registered voices", systemImage: "waveform",
                    description: Text("Register an offline voice from Playground."))
            }
        }
    }

    private func modelStatus(_ model: LocalModel) -> String {
        if let reason = model.reason { return reason.replacingOccurrences(of: "_", with: " ").capitalized }
        if let missing = model.missing { return "Requires \(missing.joined(separator: ", "))" }
        return model.availability.replacingOccurrences(of: "_", with: " ").capitalized
    }

}

struct ModelInstallControl: View {
    @EnvironmentObject private var store: VoiceEngineStore
    let model: LocalModel

    var body: some View {
        if store.modelOperation == model.id {
            if let progress = store.modelProgress {
                ProgressView(value: progress).frame(width: 90)
                    .accessibilityLabel("Installing \(model.name)")
            } else { ProgressView().controlSize(.small) }
            if store.canCancelInstall { Button("Cancel") { store.cancelInstall() } }
        } else if model.updateAvailable || (!model.installed && model.canInstall) {
            Button(model.updateAvailable ? "Update" : "Install") { Task { await store.install(model) } }
                .disabled(store.modelOperation != nil)
        }
    }
}
