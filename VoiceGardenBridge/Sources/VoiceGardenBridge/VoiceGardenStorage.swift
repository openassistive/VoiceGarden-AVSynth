import AVFoundation
import Foundation
import VoiceGardenBridgeC

public enum VoiceGardenStorage {
    #if os(iOS)
    public static let appGroup = "group.org.voicegarden.ios"
    public static let voicePrefix = "org.voicegarden.ios.voice."
    private static let providerPrefix = "org.voicegarden.ios.AudioUnit."
    public static let changed = Notification.Name("org.voicegarden.ios.voicesChanged")
    #else
    public static let appGroup = "group.org.voicegarden.mac"
    public static let voicePrefix = "org.voicegarden.mac.voice."
    private static let providerPrefix = "org.voicegarden.mac.AudioUnit."
    public static let changed = Notification.Name("org.voicegarden.mac.voicesChanged")
    #endif

    private static let defaults = UserDefaults(suiteName: appGroup) ?? .standard
    private static let enabledKey = "enabled_engines"
    private static let registrationsKey = "voicegarden.registrations"
    private static let clonesKey = "voicegarden.clones"

    public static var root: URL {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["VOICEGARDEN_DATA_DIR"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            ?? URL.applicationSupportDirectory.appending(path: "VoiceGarden", directoryHint: .isDirectory)
    }

    private static let runtimeSetup: Result<Void, Error> = Result {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("TTS_MODELS_DIR", root.appending(path: "models").path, 1)
        setenv("VOICEGARDEN_LEXICON_DIR", root.appending(path: "lexicons").path, 1)
    }

    static func configureRuntime() throws { try runtimeSetup.get() }

    public static var enabledEngines: Set<String> {
        get {
            if let stored = defaults.stringArray(forKey: enabledKey) {
                return Set(stored.map { ["onnx-local": "sherpaonnx", "aws": "polly", "wit": "witai"][$0] ?? $0 })
            }
            return Set(["avsynth", "sherpaonnx", "omnivoice-local"])
                .union(legacyFields.keys.filter { !settings(for: $0).isEmpty })
        }
        set { defaults.set(newValue.sorted(), forKey: enabledKey) }
    }

    private static let legacyFields: [String: [String: String]] = [
        "azure": ["subscriptionKey": "azure_speech_key", "region": "azure_region"],
        "elevenlabs": ["apiKey": "elevenlabs_api_key"],
        "openai": ["apiKey": "openai_api_key"],
        "google": ["apiKey": "google_tts_key"],
        "polly": ["accessKeyId": "aws_polly_key"],
        "watson": ["apiKey": "watson_key"],
        "witai": ["token": "wit_key"],
        "cartesia": ["apiKey": "cartesia_key"],
        "deepgram": ["apiKey": "deepgram_key"],
        "playht": ["apiKey": "playht_key"]
    ]

    public static func settings(for engine: String) -> [String: String] {
        if let saved = defaults.dictionary(forKey: "engine_settings_\(engine)") as? [String: String] {
            return saved
        }
        return (legacyFields[engine] ?? [:]).reduce(into: [:]) { result, field in
            let value = defaults.string(forKey: field.value) ?? UserDefaults.standard.string(forKey: field.value)
            if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result[field.key] = value
            }
        }
    }

    public static func saveSettings(_ values: [String: String], for engine: String) {
        defaults.set(values, forKey: "engine_settings_\(engine)")
    }

    public struct Registration: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public fileprivate(set) var voice: Voice
        fileprivate var englishUSAlias: Bool? = nil

        init(id: String, voice: Voice) {
            self.id = id
            self.voice = voice
        }

        public var systemName: String { "VoiceGarden \(voice.name)" }
        public var systemIdentifier: String { VoiceGardenStorage.voicePrefix + id }
        public var qualifiedSystemIdentifier: String { VoiceGardenStorage.providerPrefix + systemIdentifier }
        public var canAddEnglishUSAlias: Bool { voice.canRegister && voice.languageTags.first != "en-US" }
        public var hasEnglishUSAlias: Bool { englishUSAlias == true && canAddEnglishUSAlias }
        public var englishUSAliasIdentifier: String? { hasEnglishUSAlias ? systemIdentifier + ".compat-en-US" : nil }

        public func matchesSystemIdentifier(_ identifier: String) -> Bool {
            if identifier == systemIdentifier || identifier == qualifiedSystemIdentifier { return true }
            guard let alias = englishUSAliasIdentifier else { return false }
            return identifier == alias || identifier == VoiceGardenStorage.providerPrefix + alias
        }
    }

    public static var registrations: [Registration] { read(registrationsKey) }

    public static func register(_ voice: Voice) {
        guard voice.canRegister else { return }
        var entries = registrations
        if let index = entries.firstIndex(where: { $0.voice.id == voice.id }) {
            guard entries[index].voice != voice else { return }
            entries[index].voice = voice
            write(entries, key: registrationsKey)
            return
        }
        entries.append(.init(id: voice.id, voice: voice))
        if voice.engine == "sherpaonnx", let model = voice.model, model.hasPrefix("piper-") {
            let legacy = String(model.dropFirst("piper-".count))
            let oldIDs = (defaults.stringArray(forKey: "voices") ?? []).map {
                String($0.split(separator: "|", maxSplits: 1).first ?? "")
                    .replacingOccurrences(of: voicePrefix, with: "")
                    .replacingOccurrences(of: "org.voicegarden.voice.", with: "")
            }
            if oldIDs.contains(legacy), !entries.contains(where: { $0.id == legacy }) {
                // Reuse the prior macOS identifier when re-registering its Sherpa voice.
                entries.removeAll { $0.id == voice.id }
                entries.append(.init(id: legacy, voice: voice))
            }
        }
        write(entries, key: registrationsKey)
    }

    public static func setEnglishUSAlias(_ on: Bool, for registrationID: String) {
        var entries = registrations
        guard let index = entries.firstIndex(where: { $0.id == registrationID }),
              !on || entries[index].canAddEnglishUSAlias,
              entries[index].englishUSAlias != (on ? true : nil) else { return }
        entries[index].englishUSAlias = on ? true : nil
        write(entries, key: registrationsKey)
    }

    public static func updateRegistrationNames(using models: [LocalModel]) -> Bool {
        let current = registrations
        var seen = Set<String>()
        let updated = current.compactMap { entry -> Registration? in
            guard seen.insert(entry.voice.id).inserted else { return nil }
            guard entry.voice.cloneID == nil,
                  let model = models.first(where: { $0.id == entry.voice.model && $0.engine == entry.voice.engine }) else {
                return entry
            }
            var renamed = entry
            renamed.voice = model.namedVoice(entry.voice)
            return renamed
        }
        guard updated.map(\.voice) != current.map(\.voice) else { return false }
        write(updated, key: registrationsKey)
        return true
    }

    public static func unregister(voice: Voice) {
        write(registrations.filter { $0.voice.id != voice.id }, key: registrationsKey)
    }

    public static func unregister(model: LocalModel) {
        write(registrations.filter { $0.voice.engine != model.engine || $0.voice.model != model.id },
              key: registrationsKey)
    }

    public static var clones: [SavedClone] { read(clonesKey) }

    public static func saveClone(_ clone: SavedClone) {
        write(clones.filter { $0.id != clone.id } + [clone], key: clonesKey)
    }

    public static func removeClone(_ clone: SavedClone) {
        if let voice = clone.voice { unregister(voice: voice) }
        write(clones.filter { $0.id != clone.id }, key: clonesKey)
        if clone.referenceAudio != nil {
            try? FileManager.default.removeItem(at: root.appending(path: "clones/\(clone.id.uuidString)"))
        }
    }

    public static func synthesisSettings(for voice: Voice) throws -> [String: String] {
        var values = settings(for: voice.engine)
        if let model = voice.model {
            values["modelId"] = model
            if voice.engine == "phonon", values["language", default: ""].isEmpty {
                values["language"] = voice.languages.first
            }
            values.removeValue(forKey: "modelPath")
            if voice.engine == "omnivoice-local" { values.removeValue(forKey: "codecPath") }
            if voice.engine == "qwen3-local" { values.removeValue(forKey: "modelsDir") }
        }
        if let cloneID = voice.cloneID {
            guard let clone = clones.first(where: { $0.id == cloneID }) else {
                throw VoiceGardenError("This cloned voice has been removed.")
            }
            if let model = clone.handle?.model { values["modelId"] = model }
            if clone.engine == "google" {
                values["clonedVoiceLanguage"] = clone.language
                values["projectId"] = clone.projectId
            }
            if let ref = clone.referenceAudio {
                let path = root.appending(path: ref).path
                values["referenceAudio"] = path
                values["reference"] = path
                values["referenceText"] = clone.transcript
            }
        }
        return values
    }

    public static func saveReferenceAudio(_ source: URL, subdirectory: String) throws -> URL {
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
        let audio = try AVAudioFile(forReading: source)
        guard audio.length > 0 else { throw VoiceGardenError("The reference recording contains no audio.") }
        return try copyAsset(source, subdirectory: subdirectory)
    }

    public static func importAsset(_ source: URL, subdirectory: String) throws -> URL {
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
        return try copyAsset(source, subdirectory: subdirectory)
    }

    private static func copyAsset(_ source: URL, subdirectory: String) throws -> URL {
        let directory = root.appending(path: subdirectory, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appending(path: source.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: source, to: target)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        return target
    }

    private static func read<T: Decodable>(_ key: String) -> [T] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([T].self, from: data)) ?? []
    }

    private static func write<T: Encodable>(_ value: [T], key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }
}

public struct CloneHandle: Codable, Sendable {
    public let engine: String
    public let voiceID: String
    public let model: String?

    enum CodingKeys: String, CodingKey {
        case engine, model
        case voiceID = "voice_id"
    }
}

public struct SavedClone: Codable, Identifiable, Sendable {
    public let id: UUID
    public let engine: String
    public let name: String
    public let language: String
    public var handle: CloneHandle?
    public var jobId: String?
    public var projectId: String?
    public var model: String?
    public var referenceAudio: String?
    public var transcript: String?

    public init(id: UUID = UUID(), engine: String, name: String, language: String) {
        self.id = id
        self.engine = engine
        self.name = name
        self.language = language
    }

    public var voice: Voice? {
        guard handle != nil || referenceAudio != nil else { return nil }
        return Voice(engine: engine, model: model, voice: handle?.voiceID ?? (engine == "omnivoice-local" ? language : ""),
                     name: name, languages: [language], cloneID: id)
    }
}

public enum VoiceCloning {
    public struct Request: Encodable, Sendable {
        public let action: String
        public let engine: String
        public var credentials: [String: String]
        public var name: String?
        public var language: String?
        public var source: String?
        public var consentFile: String?
        public var consentMetadata: [String: String]?
        public var jobId: String?
        public var handle: CloneHandle?

        public init(action: String, engine: String, credentials: [String: String]) {
            self.action = action
            self.engine = engine
            self.credentials = credentials
        }
    }

    public struct Consent: Decodable, Sendable {
        public let script: String
        public let locale: String
        public let metadataKeys: [String]
    }

    public struct Outcome: Decodable, Sendable {
        public let handle: CloneHandle?
        public let jobId: String?
    }

    public static func engines() throws -> [String] {
        try VoiceGardenRuntime.nativeJSON(vg_cloning_engines()) ?? []
    }

    public static func languageTags(engine: String) throws -> [String] {
        try VoiceGardenRuntime.nativeJSON(vg_clone_languages(engine)) ?? []
    }

    public static func languageOptions(supported: [String], preferred: [String]) -> [String] {
        func tags(_ values: [String]) -> [String] {
            values.compactMap { value in
                let tag = Locale(identifier: value).identifier(.bcp47)
                guard tag != "und",
                      tag.range(of: #"^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$"#,
                                options: .regularExpression) != nil else { return nil }
                return tag
            }
        }
        let supported = tags(supported)
        let preferred = tags(preferred)
        func base(_ tag: String) -> String {
            String(tag.split(separator: "-").first ?? "").lowercased()
        }
        let variants = preferred.compactMap { tag in
            // Keep the Mac's preferred region when the engine publishes a base language.
            if supported.contains(tag) || supported.contains(base(tag)) { return tag }
            return supported.first { base($0) == base(tag) }
        }
        var seen = Set<String>()
        return (supported.isEmpty ? preferred + ["en-US"] : variants + supported)
            .filter { seen.insert($0.lowercased()).inserted }
    }

    public static func request<T: Decodable>(_ request: Request, as type: T.Type) throws -> T? {
        try VoiceGardenStorage.configureRuntime()
        let json = try VoiceGardenRuntime.encode(request)
        return try VoiceGardenRuntime.nativeJSON(vg_clone(json))
    }
}
