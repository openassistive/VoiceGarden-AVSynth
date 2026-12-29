#if canImport(AppKit)
import AppKit
#endif
import SwiftUI
import VoiceGardenBridge

struct VoiceCatalogView: View {
    @EnvironmentObject private var store: VoiceEngineStore
    @Environment(\.openURL) private var openURL
    @Binding var engineFilter: String
    @State private var search = ""
    @State private var installedOnly = false
    @State private var section = "Offline"
    @State private var service = ""
    @State private var removal: LocalModel?
    @State private var pack: LocalModel?
    @State private var quickStart = false
    @FocusState private var searchFocused: Bool

    private var offlineEngines: [EngineSetup] {
        store.engines.filter { engine in
            store.enabled.contains(engine.id)
                && store.models.contains { $0.engine == engine.id && !$0.requiresReference }
        }
    }

    private var visibleModels: [LocalModel] {
        let query = searchTokens(search)
        return store.models.filter { model in
            store.enabled.contains(model.engine) && !model.requiresReference
                && (engineFilter.isEmpty || model.engine == engineFilter)
                && (!installedOnly || model.installed)
                && (query.isEmpty || matches(query, model: model))
        }
    }

    private func matches(_ query: [String], model: LocalModel) -> Bool {
        let fields = [model.displayName, model.id] + model.languages.map(\.name) + model.choices.map(\.name)
        let words = fields.flatMap(searchTokens)
        return query.allSatisfy { prefix in words.contains { $0.hasPrefix(prefix) } }
    }

    private func searchTokens(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private var onlineEngines: [EngineSetup] {
        store.voiceEngines.filter(\.capabilities.requiresInternet)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Catalog", selection: $section) {
                Text("Offline Voices").tag("Offline")
                Text("Online Voices").tag("Online")
                Text("System Voices").tag("System")
            }
            .pickerStyle(.segmented)

            switch section {
            case "Online": onlineVoices
            case "System": systemVoices
            default: offlineVoices
            }

            if !store.modelStatus.isEmpty { Text(store.modelStatus).font(.caption).foregroundStyle(.secondary) }
        }
        .padding()
        .doneAboveKeyboard($searchFocused)
        .onChange(of: engineFilter, initial: true) {
            if let engine = store.engine(engineFilter), engine.capabilities.requiresInternet {
                service = engine.id
                section = "Online"
                engineFilter = ""
            } else if !engineFilter.isEmpty {
                section = "Offline"
            }
        }
        .onChange(of: store.enabled) {
            if !store.enabled.contains(engineFilter) { engineFilter = "" }
            if !onlineEngines.contains(where: { $0.id == service }) { service = "" }
        }
        .sheet(item: $pack) { model in
            let matchedSpeaker = !search.isEmpty && !model.displayName.localizedCaseInsensitiveContains(search)
                && model.choices.contains { $0.name.localizedCaseInsensitiveContains(search) }
            VoicePackPicker(model: model, search: matchedSpeaker ? search : "") { choice in
                pack = nil
                Task { await store.installVoice(model, voiceID: choice.id) }
            }
        }
        .sheet(isPresented: $quickStart) {
            QuickStartView()
                .environmentObject(store)
        }
        .confirmationDialog("Remove \(removal?.displayName ?? "voice download")?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible) {
            Button("Remove download", role: .destructive) {
                guard let model = removal else { return }
                removal = nil
                Task { await store.uninstall(model) }
            }
        } message: {
            Text("This removes the downloaded files and removes voices that use them from \(VoiceGardenPlatform.name).")
        }
    }

    private var offlineVoices: some View {
        VStack(alignment: .leading) {
            // Set up a voice: the quick start, again
            setupCard
            searchControls
            List(visibleModels) { model in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.displayName).font(.headline)
                        Text(modelSummary(model)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        if !model.canInstall || (model.installed && !model.isReadyForSpeech) {
                            Text(modelStatus(model)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    voiceControls(model)
                }
            }
            .overlay {
                if visibleModels.isEmpty {
                    ContentUnavailableView(
                        offlineEngines.isEmpty ? "Enable an offline engine in Voice Engines" : "No matching voices",
                        systemImage: "waveform")
                }
            }
        }
    }

    /// The card that offers the guided setup.
    @ViewBuilder
    private var setupCard: some View {
        #if os(macOS)
        HStack(alignment: .top, spacing: 12) {
            cardText
            Spacer()
            setUpButton
        }
        #else
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                cardText
                Spacer()
            }
            setUpButton
        }
        #endif
    }

    private var cardText: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "sparkles").foregroundStyle(Color.accentColor).font(.title2)
            VStack(alignment: .leading, spacing: 3) {
                Text("Set up a voice").font(.headline)
                Text("A short guided setup: pick a language, pick a voice, and it is installed "
                     + "and registered with \(VoiceGardenPlatform.name).")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var setUpButton: some View {
        Button("Set Up a Voice…") { quickStart = true }
            .buttonStyle(.borderedProminent)
    }

    /// The search field, the engine filter and the refresh button. A phone has no
    /// room for them side by side.
    @ViewBuilder
    private var searchControls: some View {
        #if os(macOS)
        HStack {
            searchField
            enginePicker
            Toggle("Downloaded only", isOn: $installedOnly)
            refreshButton
        }
        #else
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                searchField
                refreshButton
            }
            enginePicker
            Toggle("Downloaded only", isOn: $installedOnly)
        }
        #endif
    }

    private var searchField: some View {
        TextField("Search voices by name or language", text: $search)
            .focused($searchFocused)
    }

    private var enginePicker: some View {
        Picker("Engine", selection: $engineFilter) {
            Text("All enabled engines").tag("")
            ForEach(offlineEngines) { Text($0.name).tag($0.id) }
        }
    }

    private var refreshButton: some View {
        Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.reloadModels() } }
            .labelStyle(.iconOnly)
            .disabled(store.modelOperation != nil)
    }

    @ViewBuilder
    private func voiceControls(_ model: LocalModel) -> some View {
        if store.modelOperation == model.id {
            ModelInstallControl(model: model)
        } else {
            if model.canInstall {
                if model.engine == "qwen3-local" || model.choices.isEmpty {
                    if store.registration(for: model, voiceID: model.defaultVoiceID) != nil,
                       !model.updateAvailable, model.isReadyForSpeech {
                        Label("Added", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    } else {
                        Button(model.updateAvailable ? "Update" : "Install") {
                            Task { await store.installVoice(model) }
                        }
                        .disabled(store.modelOperation != nil)
                    }
                }
                if !model.choices.isEmpty {
                    Button(model.engine == "qwen3-local" ? "Choose Language…" : "Choose Voice…") { pack = model }
                        .disabled(store.modelOperation != nil)
                }
            }
            if model.installed {
                Menu {
                    Button("Remove Download", role: .destructive) { removal = model }
                } label: {
                    Label("Manage download", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .fixedSize()
                .disabled(store.modelOperation != nil)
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
            if store.loadingVoices.contains(service) {
                ProgressView("Loading voices…")
            } else if let error = store.errors[service] {
                Text(error).foregroundStyle(.secondary)
            }
            List(store.voices(service)) { voice in
                HStack {
                    LabeledContent(voice.name, value: voice.languageTags.joined(separator: ", "))
                    if voice.canRegister {
                        Button(store.isRegistered(voice) ? "Remove from System Voices" : "Add to System Voices") {
                            store.toggleRegistration(voice)
                        }
                        .buttonStyle(.bordered)
                        .font(.caption)
                    }
                }
            }
        }
    }

    private var systemVoices: some View {
        VStack(alignment: .leading) {
            systemVoicesHeader
            List(store.registrations) { registration in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(registration.systemName)
                        Text(systemStatus(registration)).font(.caption).foregroundStyle(.secondary)
                        if registration.canAddEnglishUSAlias {
                            Toggle("Add English (US) compatibility entry", isOn: Binding(
                                get: { registration.hasEnglishUSAlias },
                                set: { store.setEnglishUSAlias($0, for: registration) }
                            ))
                            .help("Show this voice under English (US) in \(VoiceGardenPlatform.name). It still speaks its original language.")
                        }
                    }
                    Spacer()
                    #if os(macOS)
                    Text(store.engine(registration.voice.engine)?.name ?? registration.voice.engine)
                        .foregroundStyle(.secondary)
                    Text(registration.voice.languageTags.joined(separator: ", ")).foregroundStyle(.secondary)
                    #endif
                    Button("Remove") { store.toggleRegistration(registration.voice) }
                }
            }
            .overlay {
                if store.registrations.isEmpty {
                    ContentUnavailableView("No VoiceGarden system voices", systemImage: "waveform",
                        description: Text("Install an offline voice to add it here."))
                }
            }
        }
        .onAppear { store.checkSystemVoices() }
    }

    @ViewBuilder
    private var systemVoicesHeader: some View {
        #if os(macOS)
        HStack {
            Text("Select a VoiceGarden voice in \(VoiceGardenPlatform.spokenContent).")
                .foregroundStyle(.secondary)
            Spacer()
            if let url = VoiceGardenPlatform.accessibilitySettings {
                Button("Open Accessibility Settings") { openURL(url) }
            }
            Button("Check \(VoiceGardenPlatform.name) Voices", systemImage: "arrow.clockwise") { store.checkSystemVoices() }
                .labelStyle(.iconOnly)
                .disabled(store.checkingSystemVoices || store.registrations.isEmpty)
        }
        #else
        VStack(alignment: .leading, spacing: 10) {
            Text("Select a VoiceGarden voice in \(VoiceGardenPlatform.spokenContent).")
                .foregroundStyle(.secondary)
            HStack {
                if let url = VoiceGardenPlatform.accessibilitySettings {
                    Button("Open Accessibility Settings") { openURL(url) }
                }
                Button("Check \(VoiceGardenPlatform.name) Voices", systemImage: "arrow.clockwise") { store.checkSystemVoices() }
                    .labelStyle(.iconOnly)
                    .disabled(store.checkingSystemVoices || store.registrations.isEmpty)
            }
        }
        #endif
    }

    private func systemStatus(_ registration: VoiceGardenStorage.Registration) -> String {
        if !store.enabled.contains(registration.voice.engine) { return "Engine disabled" }
        if store.isAvailableInSystemSpeech(registration) { return "Available in \(VoiceGardenPlatform.name)" }
        if store.checkingSystemVoices { return "Checking \(VoiceGardenPlatform.name)…" }
        return "Registered with VoiceGarden · Awaiting \(VoiceGardenPlatform.name) discovery"
    }

    private func modelSummary(_ model: LocalModel) -> String {
        let languages = model.languages
        let language = languages.count > 4 ? "\(languages.count) languages" : languages.map { entry in
            if !entry.code.contains("-") { return entry.name }
            return Locale.current.localizedString(forIdentifier: entry.code) ?? entry.name
        }.joined(separator: ", ")
        let size = model.filesizeMb > 0
            ? ByteCountFormatter.string(fromByteCount: Int64(model.filesizeMb * 1_000_000), countStyle: .file) : ""
        return [store.engine(model.engine)?.name ?? model.engine, language, size, model.license]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func modelStatus(_ model: LocalModel) -> String {
        if model.engine == "phonon", model.reason == "gated:no-token" {
            return "Request access on Hugging Face, then save your token in Phonon credentials."
        }
        if let reason = model.reason { return reason.replacingOccurrences(of: "_", with: " ").capitalized }
        if let missing = model.missing { return "Requires \(missing.joined(separator: ", "))" }
        return model.availability.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

private struct VoicePackPicker: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: VoiceEngineStore
    let model: LocalModel
    @State var search: String
    let install: (LocalModel.Choice) -> Void

    private var choices: [LocalModel.Choice] {
        let all = model.choices
        guard !search.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text(model.displayName).font(.headline)
            TextField("Search this voice pack", text: $search)
            List(choices) { choice in
                HStack {
                    Text(choice.name)
                    Spacer()
                    if store.registration(for: model, voiceID: choice.id) != nil, !model.updateAvailable {
                        Label("Added", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    } else {
                        Button(model.updateAvailable ? "Update and Install" : "Install") { install(choice) }
                            .disabled(store.modelOperation != nil)
                    }
                }
            }
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding()
        #if os(macOS)
        .frame(width: 430, height: 400)
        #endif
    }
}

struct ModelInstallControl: View {
    @EnvironmentObject private var store: VoiceEngineStore
    let model: LocalModel

    var body: some View {
        if store.modelOperation == model.id {
            Text("In progress").foregroundStyle(.secondary)
        } else if model.updateAvailable || (!model.installed && model.canInstall) {
            Button(model.updateAvailable ? "Update" : "Install") { Task { await store.install(model) } }
                .disabled(store.modelOperation != nil)
        }
    }
}
