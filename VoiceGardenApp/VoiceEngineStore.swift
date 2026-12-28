import AVFoundation
import Network
import Security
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
    @Published private(set) var modelStatus = ""
    let downloadProgress = ModelDownloadProgress()
    @Published private(set) var systemVoiceIdentifiers: Set<String> = []
    @Published private(set) var checkingSystemVoices = false
    @Published private(set) var phononTokenSaved = false
    private let launchHuggingFaceToken = ProcessInfo.processInfo.environment["HF_TOKEN"]
    private var cancellation: InstallCancellation?
    private var systemQueryInFlight = false
    private var systemRefresh: Task<Void, Never>?
    private var lastAdvertisedRegistrations: [VoiceGardenStorage.Registration]
    let engines: [EngineSetup]
    let setupError: String?

    init() {
        let enabledEngines = VoiceGardenStorage.enabledEngines
        lastAdvertisedRegistrations = VoiceGardenStorage.registrations.filter {
            enabledEngines.contains($0.voice.engine)
        }
        do {
            engines = try VoiceGardenRuntime.engineSetups().sorted { $0.name < $1.name }
            setupError = nil
        } catch {
            engines = []
            setupError = error.localizedDescription
        }
        if let token = try? PhononCredential.read() {
            applyPhononToken(token)
        }
        // The launch is reported once the app is up. The events the speech extension
        // queued while it was running are sent with it.
        Task { @MainActor in
            Analytics.track("app_launch", ["os_build": .text(Analytics.osBuild)])
            Analytics.flushQueue()
        }
    }

    func savePhononToken(_ token: String?) async throws {
        try PhononCredential.write(token)
        applyPhononToken(token)
        await reloadModels()
    }

    private func applyPhononToken(_ token: String?) {
        phononTokenSaved = token != nil
        // The wrapper reads this process's environment for gated downloads.
        if let value = token ?? launchHuggingFaceToken {
            setenv("HF_TOKEN", value, 1)
        } else {
            unsetenv("HF_TOKEN")
        }
    }

    func engine(_ id: String) -> EngineSetup? { engines.first { $0.id == id } }

    /// Reports what is set up, for the anonymous usage analytics. Only the kinds of
    /// engines and the number of models: no names, no paths.
    func reportAnalytics() {
        guard Analytics.isEnabled else { return }
        var installed: [String: Int] = [:]
        for model in models where model.installed {
            installed[model.engine, default: 0] += 1
        }
        Analytics.track("app_state", [
            "enabled_engines": .list(enabled.sorted()),
            "enabled_count": .number(Double(enabled.count)),
            "installed_models": .number(Double(installed.values.reduce(0, +))),
            "installed_models_by_engine": .list(installed.map { "\($0.key):\($0.value)" }.sorted()),
            "voices_registered": .number(Double(registrations.count)),
            "os_build": .text(Analytics.osBuild),
        ])
    }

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
        Analytics.track("engines_changed", [
            "enabled_engines": .list(enabled.sorted()),
            "enabled_count": .number(Double(enabled.count)),
            "changed": .text(id),
            "switched_on": .flag(on),
        ])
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
        let unique = all.filter { seen.insert($0.id).inserted }
        let counts = Dictionary(grouping: unique, by: { $0.name.lowercased() }).mapValues(\.count)
        return unique.map { voice in
            guard counts[voice.name.lowercased(), default: 0] > 1, !voice.canRegister else { return voice }
            return voice.renamed(to: "\(voice.name) (\(voice.voice))")
        }
    }

    func loadVoices(_ id: String, reload: Bool = false) async {
        guard let engine = engine(id), enabled.contains(id), !loadingVoices.contains(id),
              reload || voiceLists[id] == nil else { return }
        if id == "avsynth" {
            loadingVoices.insert(id)
            defer { loadingVoices.remove(id) }
            voiceLists[id] = await Task.detached(priority: .userInitiated) {
                AVSpeechSynthesisVoice.speechVoices()
                    .filter { !$0.identifier.contains(VoiceGardenStorage.voicePrefix) }
                    .map { Voice(engine: id, voice: $0.identifier, name: $0.name, languages: [$0.language]) }
            }.value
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
                let installed = if id == "sherpaonnx" || id == "omnivoice-local" || id == "phonon" {
                    try VoiceGardenRuntime.installedVoices().compactMap { voice -> Voice? in
                        guard voice.engine == id,
                              let model = managed.first(where: { $0.id == voice.model }) else { return nil }
                        return model.namedVoice(voice)
                    }
                } else { [Voice]() }
                if id == "qwen3-local", let model = managed.first {
                    return try VoiceGardenRuntime.installedVoices(for: model)
                }
                let hasManualModel = !(credentials["modelPath"] ?? "").isEmpty
                if (["sherpaonnx", "phonon"].contains(id) && !hasManualModel) || !ready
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
            models = try await Task.detached(priority: .userInitiated) {
                try VoiceGardenRuntime.models()
                    .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            }.value
            if VoiceGardenStorage.updateRegistrationNames(using: models) { refreshSystemVoices() }
            reportAnalytics()
        } catch { modelStatus = error.localizedDescription }
    }

    func install(_ model: LocalModel) async {
        await install(model, forSystemSpeech: false, voiceID: nil)
    }

    func installVoice(_ model: LocalModel, voiceID: String? = nil) async {
        guard !model.requiresReference else { return }
        await install(model, forSystemSpeech: true, voiceID: voiceID)
    }

    /// The online voices that need no key, which the quick start offers.
    var onlineVoices: [Voice] { voiceLists[QuickStartCatalog.freeOnlineEngine] ?? [] }

    /// Loads the online voices, so the quick start can offer them.
    func loadOnlineVoices() async {
        guard enabled.contains(QuickStartCatalog.freeOnlineEngine) else { return }
        await loadVoices(QuickStartCatalog.freeOnlineEngine)
    }

    /// Installs a voice and registers it with system speech, reporting a failure
    /// rather than only showing it.
    func installForQuickStart(_ model: LocalModel) async throws {
        guard modelOperation == nil else { throw VoiceGardenError("Another installation is in progress.") }
        try await performInstall(model, forSystemSpeech: true, voiceID: nil)
    }

    private func install(_ model: LocalModel, forSystemSpeech: Bool, voiceID: String?) async {
        do {
            try await performInstall(model, forSystemSpeech: forSystemSpeech, voiceID: voiceID)
        } catch {
            modelStatus = error.localizedDescription
        }
    }

    private func performInstall(_ model: LocalModel, forSystemSpeech: Bool, voiceID: String?) async throws {
        guard modelOperation == nil else { return }
        let signal = InstallCancellation()
        let displayName = model.displayName
        modelOperation = model.id
        modelStatus = ""
        defer { modelOperation = nil; downloadProgress.state = nil; cancellation = nil }
        do {
            if !model.installed || model.updateAvailable || !model.isReadyForSpeech {
                cancellation = signal
                downloadProgress.state = .init(name: displayName, sizeMB: model.filesizeMb, phase: "Preparing download…")
                try await downloadModel(model, signal: signal)
                cancellation = nil
                downloadProgress.update(phase: "Finishing installation…", canCancel: false)
            }
            await reloadModels()
            if forSystemSpeech {
                guard let installed = models.first(where: { $0.id == model.id && $0.engine == model.engine }),
                      installed.installed, installed.isReadyForSpeech else {
                    throw VoiceGardenError("\(model.displayName) is downloaded and still needs assets for system speech.")
                }
                let voices = try await Task.detached(priority: .userInitiated) {
                    try VoiceGardenRuntime.installedVoices(for: installed)
                }.value
                guard enabled.contains(model.engine) else {
                    throw VoiceGardenError("Enable the engine to add \(model.displayName) to System Voices.")
                }
                let selectedID = voiceID ?? model.defaultVoiceID
                guard let voice = voices.first(where: { $0.voice == selectedID }) else {
                    throw VoiceGardenError("The installed model did not provide the selected voice.")
                }
                VoiceGardenStorage.register(voice)
                refreshSystemVoices()
                modelStatus = "Registered \(voice.name). Check System Voices for \(VoiceGardenPlatform.name) availability."
            } else {
                modelStatus = "Installed \(model.displayName)."
            }
        } catch {
            cancellation = nil
            downloadProgress.update(phase: "Refreshing voice catalog…", canCancel: false)
            await reloadModels()
            modelStatus = signal.isCancelled ? "Download cancelled. Install again to resume." : error.localizedDescription
            throw error
        }
        await loadVoices(model.engine, reload: true)
    }

    func cancelInstall() {
        guard let cancellation else { return }
        cancellation.cancel()
        downloadProgress.update(phase: "Cancelling…", canCancel: false)
    }

    private func downloadModel(_ model: LocalModel, signal: InstallCancellation) async throws {
        let monitor = NWPathMonitor()
        monitor.start(queue: DispatchQueue(label: "org.voicegarden.download-connectivity", qos: .utility))
        defer { monitor.cancel() }
        for attempt in 0...5 {
            guard !signal.isCancelled else { throw CancellationError() }
            do {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    modelDownloadQueue.async {
                        continuation.resume(with: Result {
                            try VoiceGardenRuntime.install(model, progress: { fraction, stage in
                                guard signal.shouldReport(stage: stage) else { return }
                                Task { @MainActor in
                                    guard self.cancellation === signal, !signal.isCancelled else { return }
                                    self.downloadProgress.report(fraction: fraction, stage: stage)
                                }
                            }, cancelled: { signal.isCancelled })
                        })
                    }
                }
                return
            } catch let error as VoiceGardenError where error.isRetryableDownload && attempt < 5 {
                let deadline = ContinuousClock.now.advanced(by: .seconds(2 << attempt))
                while true {
                    guard !signal.isCancelled else { throw CancellationError() }
                    let offline = monitor.currentPath.status == .unsatisfied
                    if !offline && ContinuousClock.now >= deadline { break }
                    let message = offline ? "Offline. Waiting to resume…"
                        : "Reconnecting · retry \(attempt + 1) of 5"
                    downloadProgress.update(phase: message)
                    try await Task.sleep(for: .seconds(1))
                }
                signal.resetProgress()
            }
        }
    }

    func uninstall(_ model: LocalModel) async {
        guard modelOperation == nil else { return }
        modelOperation = model.id
        defer { modelOperation = nil }
        do {
            try await Task.detached(priority: .userInitiated) { try VoiceGardenRuntime.uninstall(model) }.value
            VoiceGardenStorage.unregister(model: model)
            refreshSystemVoices()
            modelStatus = "Removed \(model.displayName)."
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

    func setEnglishUSAlias(_ on: Bool, for registration: VoiceGardenStorage.Registration) {
        VoiceGardenStorage.setEnglishUSAlias(on, for: registration.id)
        refreshSystemVoices()
    }

    func registration(for model: LocalModel, voiceID: String? = nil) -> VoiceGardenStorage.Registration? {
        registrations.first {
            $0.voice.engine == model.engine && $0.voice.model == model.id && $0.voice.cloneID == nil
                && (voiceID == nil || $0.voice.voice == voiceID)
        }
    }

    func refreshClones() { clones = VoiceGardenStorage.clones }

    func refreshSystemVoices() {
        registrations = VoiceGardenStorage.registrations
        refreshClones()
        systemRefresh?.cancel()
        let active = registrations.filter { enabled.contains($0.voice.engine) }
        guard active != lastAdvertisedRegistrations else { return }
        systemRefresh = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            lastAdvertisedRegistrations = active
            await Task.detached { AVSpeechSynthesisProviderVoice.updateSpeechVoices() }.value
        }
    }

    func checkSystemVoices() {
        guard !registrations.isEmpty, !systemQueryInFlight else { return }
        systemQueryInFlight = true
        checkingSystemVoices = true
        let timeout = Task {
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { checkingSystemVoices = false }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let identifiers = Set(AVSpeechSynthesisVoice.speechVoices().map(\.identifier))
            Task { @MainActor in
                timeout.cancel()
                self.systemVoiceIdentifiers = identifiers
                self.checkingSystemVoices = false
                self.systemQueryInFlight = false
            }
        }
    }

    /// Whether the system already offers the registration as a voice.
    func isAvailableInSystemSpeech(_ registration: VoiceGardenStorage.Registration) -> Bool {
        systemVoiceIdentifiers.contains(where: registration.matchesSystemIdentifier)
    }
}

@MainActor
final class ModelDownloadProgress: ObservableObject {
    struct State: Equatable {
        let name: String
        let sizeMB: Double
        var phase: String
        var fraction: Double?
        var canCancel = true
    }

    @Published var state: State?

    func update(phase: String, canCancel: Bool = true) {
        guard var current = state else { return }
        current.phase = phase
        current.canCancel = canCancel
        if current != state { state = current }
    }

    func report(fraction: Double, stage: String) {
        guard var current = state, fraction.isFinite, current.canCancel else { return }
        current.fraction = min(max(fraction, 0), 1)
        current.phase = switch stage {
        case "download": "Downloading model files…"
        case "verify": "Verifying model files…"
        case "extract": "Unpacking model files…"
        case "retrying": "Retrying download…"
        case "done": "Finishing installation…"
        default: stage.replacingOccurrences(of: "_", with: " ").capitalized
        }
        if current != state { state = current }
    }
}

private let modelDownloadQueue = DispatchQueue(label: "org.voicegarden.model-download", qos: .utility)

private final class InstallCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var lastStage: String?
    private var lastReport: ContinuousClock.Instant?

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }

    func resetProgress() { lock.withLock { lastReport = nil } }

    func shouldReport(stage: String, now: ContinuousClock.Instant = .now) -> Bool {
        lock.withLock {
            guard !cancelled else { return false }
            if lastStage == stage, let lastReport, now - lastReport < .milliseconds(200) {
                return false
            }
            lastStage = stage
            lastReport = now
            return true
        }
    }
}

private enum PhononCredential {
    private static let service: String = {
        #if os(macOS)
        return "org.voicegarden.mac.phonon"
        #else
        return "org.voicegarden.ios.phonon"
        #endif
    }()

    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: "hugging-face"
    ]

    static func read() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data, let token = String(data: data, encoding: .utf8) else {
            throw VoiceGardenError("Could not read the Hugging Face token from Keychain.")
        }
        return token
    }

    static func write(_ token: String?) throws {
        guard let token else {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
            return
        }

        let value = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            try check(SecItemAdd(query.merging(value) { _, new in new } as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "Error \(status)"
            throw VoiceGardenError("Could not access Keychain. \(message)")
        }
    }
}
