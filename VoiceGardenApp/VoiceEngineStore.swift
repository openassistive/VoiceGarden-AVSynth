import AVFoundation
import SwiftUI
import VoiceGardenBridge

@MainActor
final class VoiceEngineStore: ObservableObject {
    @Published private(set) var enabled = VoiceGardenStorage.enabledEngines
    @Published private(set) var registrations = VoiceGardenStorage.registrations
    @Published private(set) var clones = VoiceGardenStorage.clones
    @Published private(set) var voiceLists: [String: [Voice]] = [:]
    @Published private(set) var loadingVoices: Set<String> = []
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var models: [LocalModel] = []
    @Published private(set) var modelOperation: String?
    @Published private(set) var modelProgress: Double?
    @Published private(set) var modelStatus = ""
    private var cancellation: InstallCancellation?
    let engines: [EngineSetup]
    let setupError: String?

    init() {
        do {
            engines = try VoiceGardenRuntime.engineSetups().sorted { $0.name < $1.name }
            setupError = nil
        } catch {
            engines = []
            setupError = error.localizedDescription
        }
    }

    func engine(_ id: String) -> EngineSetup? { engines.first { $0.id == id } }

    func settings(_ engine: EngineSetup) -> [String: String] {
        var values = VoiceGardenStorage.settings(for: engine.id)
        for field in engine.fields where values[field.key] == nil {
            values[field.key] = field.defaultValue
        }
        return values
    }

    func isConfigured(_ engine: EngineSetup) -> Bool {
        engine.isConfigured(settings(engine))
    }

    var voiceEngines: [EngineSetup] {
        engines.filter { engine in
            enabled.contains(engine.id) && (models.contains { $0.engine == engine.id && $0.installed } || isConfigured(engine)
                || clones.contains { $0.engine == engine.id && $0.voice != nil })
        }
    }

    func setEnabled(_ id: String, _ on: Bool) {
        if on { enabled.insert(id) } else { enabled.remove(id) }
        VoiceGardenStorage.enabledEngines = enabled
        if registrations.contains(where: { $0.voice.engine == id }) { refreshSystemVoices() }
    }

    func saveSettings(_ values: [String: String], engine: EngineSetup) {
        VoiceGardenStorage.saveSettings(values, for: engine.id)
        voiceLists[engine.id] = nil
        errors[engine.id] = nil
    }

    func voices(_ id: String) -> [Voice] {
        guard enabled.contains(id) else { return [] }
        let all = clones.compactMap(\.voice).filter { $0.engine == id } + (voiceLists[id] ?? [])
        var seen = Set<String>()
        return all.filter { seen.insert($0.id).inserted }
    }

    func loadVoices(_ id: String, reload: Bool = false) async {
        guard let engine = engine(id), enabled.contains(id), !loadingVoices.contains(id),
              reload || voiceLists[id] == nil else { return }
        if id == "avsynth" {
            voiceLists[id] = AVSpeechSynthesisVoice.speechVoices()
                .filter { !$0.identifier.hasPrefix(VoiceGardenStorage.voicePrefix) }
                .map { Voice(engine: id, voice: $0.identifier, name: $0.name, languages: [$0.language]) }
            return
        }
        loadingVoices.insert(id)
        errors[id] = nil
        defer { loadingVoices.remove(id) }
        let credentials = settings(engine)
        let ready = isConfigured(engine)
        let managed = models.filter { $0.engine == id && $0.installed }
        do {
            let voices = try await Task.detached(priority: .userInitiated) {
                let installed = if id == "sherpaonnx" || id == "omnivoice-local" {
                    try VoiceGardenRuntime.installedVoices().filter { $0.engine == id }
                } else { [Voice]() }
                if id == "qwen3-local", let model = managed.first {
                    let runtime = try VoiceGardenEngine(engine: id,
                        settings: credentials.merging(["modelId": model.id]) { _, selected in selected })
                    return try runtime.voices(engine: id).map {
                        Voice(engine: id, model: model.id, voice: $0.voice, name: $0.name,
                              languages: $0.languages, gender: $0.gender)
                    }
                }
                let hasManualModel = !(credentials["modelPath"] ?? "").isEmpty
                if (id == "sherpaonnx" && !hasManualModel) || !ready
                    || (id == "pocket" && (credentials["reference"] ?? "").isEmpty) { return installed }
                let runtime = try VoiceGardenEngine(engine: id, settings: credentials)
                return installed + (try runtime.voices(engine: id))
            }.value
            if settings(engine) == credentials { voiceLists[id] = voices }
        } catch {
            if settings(engine) == credentials { errors[id] = error.localizedDescription }
        }
    }

    func reloadModels() async {
        do {
            models = try await Task.detached(priority: .userInitiated) { try VoiceGardenRuntime.models() }.value
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch { modelStatus = error.localizedDescription }
    }

    func install(_ model: LocalModel) async {
        guard modelOperation == nil else { return }
        let signal = InstallCancellation()
        modelOperation = model.id
        cancellation = signal
        modelStatus = "Installing \(model.name)…"
        defer { modelOperation = nil; modelProgress = nil; cancellation = nil }
        do {
            try await Task.detached(priority: .userInitiated) {
                try VoiceGardenRuntime.install(model, progress: { fraction, stage in
                    Task { @MainActor in
                        guard self.cancellation === signal else { return }
                        self.modelProgress = fraction
                        self.modelStatus = "\(model.name) · \(stage.capitalized)"
                    }
                }, cancelled: { signal.isCancelled })
            }.value
            cancellation = nil
            modelStatus = "Installed \(model.name)."
        } catch {
            cancellation = nil
            modelStatus = signal.isCancelled ? "Download cancelled. Install again to resume." : error.localizedDescription
        }
        await reloadModels()
        await loadVoices(model.engine, reload: true)
    }

    var canCancelInstall: Bool { cancellation != nil }

    func cancelInstall() { cancellation?.cancel() }

    func uninstall(_ model: LocalModel) async {
        guard modelOperation == nil else { return }
        modelOperation = model.id
        defer { modelOperation = nil }
        do {
            try await Task.detached(priority: .userInitiated) { try VoiceGardenRuntime.uninstall(model) }.value
            VoiceGardenStorage.unregister(model: model)
            refreshSystemVoices()
            modelStatus = "Removed \(model.name)."
        } catch { modelStatus = error.localizedDescription }
        await reloadModels()
        await loadVoices(model.engine, reload: true)
    }

    func toggleRegistration(_ voice: Voice) {
        guard voice.canRegister else { return }
        if isRegistered(voice) { VoiceGardenStorage.unregister(voice: voice) }
        else { VoiceGardenStorage.register(voice) }
        refreshSystemVoices()
    }

    func isRegistered(_ voice: Voice) -> Bool { registrations.contains { $0.voice.id == voice.id } }

    func refreshClones() { clones = VoiceGardenStorage.clones }

    func refreshSystemVoices() {
        registrations = VoiceGardenStorage.registrations
        refreshClones()
        AVSpeechSynthesisProviderVoice.updateSpeechVoices()
    }
}

private final class InstallCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}
