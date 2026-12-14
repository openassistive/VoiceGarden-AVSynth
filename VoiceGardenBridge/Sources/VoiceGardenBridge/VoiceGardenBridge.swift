import AVFoundation
import Foundation
import VoiceGardenBridgeC

public struct VoiceGardenError: LocalizedError {
    public let message: String
    public let isRetryableDownload: Bool

    public init(_ message: String, isRetryableDownload: Bool = false) {
        self.message = message
        self.isRetryableDownload = isRetryableDownload
    }
    public var errorDescription: String? { message }
}

public struct EngineSetup: Decodable, Identifiable, Sendable {
    public struct Field: Decodable, Identifiable, Sendable {
        public let key: String
        public let label: String
        public let kind: String
        public let required: Bool
        public let defaultValue: String?
        public let choices: [String]?
        public let helpText: String?
        public var id: String { key }
    }

    public struct Capabilities: Decodable, Sendable {
        public let requiresInternet: Bool
        public let supportsRate: Bool
        public let supportsPitch: Bool
        public let supportsVolume: Bool
    }

    public let id: String
    public let name: String
    public let fields: [Field]
    public let capabilities: Capabilities
    private let requiredAny: [[String]]?

    public func isConfigured(_ values: [String: String]) -> Bool {
        fields.allSatisfy { !$0.required || !(values[$0.key] ?? "").isEmpty }
            && (requiredAny ?? []).allSatisfy { group in
                group.contains { !(values[$0] ?? "").isEmpty }
            }
    }
}

public struct Voice: Codable, Identifiable, Hashable, Sendable {
    public let engine: String
    public let model: String?
    public let voice: String
    public let name: String
    public let languages: [String]
    public let gender: String?
    public let cloneID: UUID?

    public init(engine: String, model: String? = nil, voice: String, name: String,
                languages: [String], gender: String? = nil, cloneID: UUID? = nil) {
        self.engine = engine
        self.model = model
        self.voice = voice
        self.name = name
        self.languages = languages
        self.gender = gender
        self.cloneID = cloneID
    }

    public var id: String {
        if let cloneID { return "clone.\(cloneID.uuidString)" }
        return [engine, model ?? "", voice].map {
            Data($0.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
        }.joined(separator: ".")
    }

    public var canRegister: Bool {
        ["sherpaonnx", "qwen3-local", "omnivoice-local", "pocket", "phonon"].contains(engine)
    }

    public func renamed(to name: String) -> Voice {
        Voice(engine: engine, model: model, voice: voice, name: name,
              languages: languages, gender: gender, cloneID: cloneID)
    }

    public var languageTags: [String] {
        var seen = Set<String>()
        let tags = languages.compactMap { language -> String? in
            let tag = language.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "_", with: "-")
            guard tag.range(of: #"^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$"#, options: .regularExpression) != nil
            else { return nil }
            let canonical = Locale(identifier: tag).identifier(.bcp47)
            guard canonical != "und", !canonical.hasPrefix("und-"), seen.insert(canonical).inserted else { return nil }
            return canonical
        }
        return tags.isEmpty ? ["en-US"] : tags
    }
}

public struct LocalModel: Decodable, Identifiable, Sendable {
    public struct Language: Decodable, Sendable {
        public let code: String
        public let name: String
    }

    public struct Choice: Decodable, Identifiable, Sendable {
        public let id: String
        public let name: String
    }

    fileprivate struct Details: Decodable, Sendable {
        var developer: String?
        var quantization: String?
        var voiceNames: [String: String]?
        var choices: [Choice]?
    }

    public let engine: String
    public let id: String
    public let name: String
    public let modelType: String
    public let quality: String
    public let numSpeakers: Int
    public let languages: [Language]
    public let filesizeMb: Double
    public let license: String
    public let installed: Bool
    public let updateAvailable: Bool
    public let availability: String
    public let missing: [String]?
    public let reason: String?
    fileprivate var details: Details?
    fileprivate var distinguishingSuffix: String?

    public var displayName: String {
        let title = name == name.lowercased() ? name.prefix(1).uppercased() + name.dropFirst() : name
        let qualityLabel = ["x_low": "Extra Low", "low": "Low", "medium": "Medium", "high": "High"][quality]
        let precision = details?.quantization?.uppercased()
        let variants = [qualityLabel, precision].compactMap { $0 }
            .filter { !$0.isEmpty && !title.localizedCaseInsensitiveContains($0) }
        let variantTitle = variants.isEmpty ? title : "\(title) (\(variants.joined(separator: ", ")))"
        return distinguishingSuffix.map { "\(variantTitle) · \($0)" } ?? variantTitle
    }

    public var requiresReference: Bool {
        engine == "sherpaonnx" && ["pocket", "zipvoice"].contains(modelType)
    }

    public var defaultVoiceID: String { engine == "sherpaonnx" ? "0" : "default" }

    public var choices: [Choice] {
        if let choices = details?.choices { return choices }
        guard engine == "sherpaonnx", numSpeakers > 1 else { return [] }
        let names = details?.voiceNames ?? [:]
        let speakers = (0..<numSpeakers).map { index in
            Choice(id: String(index), name: names[String(index)] ?? "Speaker \(index + 1)")
        }
        let counts = Dictionary(grouping: speakers, by: { $0.name.lowercased() }).mapValues(\.count)
        let uniqueSpeakers = speakers.map { speaker in
            counts[speaker.name.lowercased()] == 1 ? speaker :
                Choice(id: speaker.id, name: "\(speaker.name) (\(speaker.id))")
        }
        guard modelType == "supertonic" else { return uniqueSpeakers }
        return languages.flatMap { language in
            uniqueSpeakers.map { Choice(id: "\($0.id):\(language.code)", name: "\($0.name) (\(language.name))") }
        }
    }

    public func namedVoice(_ voice: Voice) -> Voice {
        if let choice = choices.first(where: { $0.id == voice.voice }) {
            return voice.renamed(to: "\(choice.name) · \(displayName)")
        }
        return voice.renamed(to: displayName)
    }

    public var supportsReferenceCloning: Bool {
        requiresReference || ["qwen3-local", "omnivoice-local"].contains(engine)
    }

    public var canInstall: Bool {
        isReadyForSpeech || (engine == "phonon" && reason == "gated") || ["needs_download", "needs_bundle"].contains(availability)
            || (modelType == "zipvoice" && missing == ["vocoder"])
    }

    public var isReadyForSpeech: Bool {
        // The wrapper labels MMS as unverified even when the downloaded model passed its checksum.
        availability == "ready" || (installed && engine == "sherpaonnx" && modelType == "mms"
            && availability == "unverified")
    }
}

public enum VoiceGardenRuntime {
    struct Envelope<Value: Decodable>: Decodable {
        let value: Value?
        let error: String?
    }

    public struct Empty: Decodable {}

    public static func engineSetups() throws -> [EngineSetup] {
        let engines: [EngineSetup] = try wrapperJSON(tts_get_engine_setups_json())
        return engines.filter { $0.id != "floravox" }
    }

    public static func models() throws -> [LocalModel] {
        try VoiceGardenStorage.configureRuntime()
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var models: [LocalModel] = try wrapperJSON(tts_models_json(nil), decoder: decoder)
        if let qwen: LocalModel = try nativeJSON(vg_qwen_model(), decoder: decoder) {
            // Keep the existing macOS install path and downloaded GGUFs.
            models.removeAll { $0.engine == qwen.engine }
            models.append(qwen)
        }
        let details: [String: LocalModel.Details] = try nativeJSON(vg_model_details()) ?? [:]
        for index in models.indices { models[index].details = details[models[index].id] }
        let names = Dictionary(grouping: models.indices, by: { models[$0].displayName.lowercased() })
        for duplicate in names.values where duplicate.count > 1 {
            for index in duplicate {
                let model = models[index]
                let languages = model.languages.map(\.code).joined(separator: ", ")
                let developer = model.details?.developer?.capitalized
                models[index].distinguishingSuffix = [developer, languages.isEmpty ? nil : languages]
                    .compactMap { $0 }.joined(separator: " ")
            }
            let qualified = Dictionary(grouping: duplicate, by: { models[$0].displayName.lowercased() })
            for collision in qualified.values where collision.count > 1 {
                for index in collision { models[index].distinguishingSuffix = models[index].id }
            }
        }
        return models
    }

    public static func installedVoices() throws -> [Voice] {
        struct Installed: Decodable {
            struct Language: Decodable { let bcp47: String }
            let engine: String
            let model: String
            let voice: String
            let name: String
            let languages: [Language]
        }
        try VoiceGardenStorage.configureRuntime()
        let installed: [Installed] = try wrapperJSON(tts_installed_voice_catalog_json())
        return installed.map {
            Voice(engine: $0.engine, model: $0.model, voice: $0.voice, name: $0.name,
                  languages: $0.languages.map(\.bcp47))
        }
    }

    public static func installedVoices(for model: LocalModel) throws -> [Voice] {
        let voices: [Voice]
        if model.engine == "qwen3-local" {
            let runtime = try VoiceGardenEngine(engine: model.engine, settings: ["modelId": model.id])
            voices = try runtime.voices(engine: model.engine).map {
                Voice(engine: $0.engine, model: model.id, voice: $0.voice, name: $0.name,
                      languages: $0.languages, gender: $0.gender)
            }
        } else {
            voices = try installedVoices().filter { $0.engine == model.engine && $0.model == model.id }
        }
        return voices.map(model.namedVoice)
    }

    public enum CredentialCheck: Sendable {
        case verified, unverified
    }

    public static func checkCredentials(engine: String, settings: [String: String]) throws -> CredentialCheck {
        try VoiceGardenStorage.configureRuntime()
        let credentials = try encode(settings)
        guard let context = tts_create(engine, credentials) else { throw wrapperError() }
        defer { tts_destroy(context) }
        switch tts_check_credentials(context) {
        case 1: return .verified
        case 2: return .unverified
        case 0: throw VoiceGardenError("The provider rejected these credentials.")
        default: throw wrapperError(context)
        }
    }

    private final class InstallCallbacks {
        let progress: (Double, String) -> Void
        let cancelled: () -> Bool
        init(_ progress: @escaping (Double, String) -> Void, _ cancelled: @escaping () -> Bool) {
            self.progress = progress
            self.cancelled = cancelled
        }
    }

    public static func install(_ model: LocalModel,
                               progress: @escaping (Double, String) -> Void,
                               cancelled: @escaping () -> Bool) throws {
        try VoiceGardenStorage.configureRuntime()
        let callbacks = InstallCallbacks(progress, cancelled)
        let report: VoiceGardenInstallProgress = { fraction, stage, context in
            guard let context, let stage else { return }
            Unmanaged<InstallCallbacks>.fromOpaque(context).takeUnretainedValue()
                .progress(fraction, String(cString: stage))
        }
        let isCancelled: VoiceGardenInstallCancelled = { context in
            guard let context else { return false }
            return Unmanaged<InstallCallbacks>.fromOpaque(context).takeUnretainedValue().cancelled()
        }
        let context = Unmanaged.passUnretained(callbacks).toOpaque()
        if model.engine == "qwen3-local" {
            let _: Empty? = try withExtendedLifetime(callbacks) {
                try nativeJSON(vg_qwen_install(report, isCancelled, context))
            }
            return
        }
        let success = withExtendedLifetime(callbacks) {
            tts_model_install(model.engine, model.id, report, isCancelled, context)
        }
        guard success else { throw wrapperError(isDownload: true) }
    }

    public static func uninstall(_ model: LocalModel) throws {
        try VoiceGardenStorage.configureRuntime()
        if model.engine == "qwen3-local" {
            let _: Empty? = try nativeJSON(vg_qwen_uninstall())
            return
        }
        guard tts_model_uninstall(model.engine, model.id) else { throw wrapperError() }
    }

    static func encode(_ value: some Encodable) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    private static func wrapperError(_ context: OpaquePointer? = nil, isDownload: Bool = false) -> VoiceGardenError {
        struct Detail: Decodable {
            let name: String?
            let displayMessage: String
        }
        if let detail: Detail = try? wrapperJSON(tts_get_last_error_detail_json(context), fallback: false) {
            return VoiceGardenError(detail.displayMessage,
                                    isRetryableDownload: isDownload && detail.name == "NetworkError")
        }
        return VoiceGardenError("The speech runtime could not complete the request.")
    }

    private static func wrapperJSON<T: Decodable>(_ pointer: UnsafeMutablePointer<CChar>?,
                                                   decoder: JSONDecoder = JSONDecoder(),
                                                   fallback: Bool = true) throws -> T {
        guard let pointer else {
            throw fallback ? wrapperError() : VoiceGardenError("The speech runtime returned no error detail.")
        }
        defer { tts_free_string(pointer) }
        return try decoder.decode(T.self, from: Data(String(cString: pointer).utf8))
    }

    static func nativeJSON<T: Decodable>(_ pointer: UnsafeMutablePointer<CChar>?,
                                         decoder: JSONDecoder = JSONDecoder()) throws -> T? {
        guard let pointer else { throw VoiceGardenError("The speech runtime returned no response.") }
        defer { vg_free_json(pointer) }
        let response = try decoder.decode(Envelope<T>.self, from: Data(String(cString: pointer).utf8))
        if let error = response.error { throw VoiceGardenError(error) }
        return response.value
    }
}

public struct SynthesisOptions: Sendable {
    public var rate: Float
    public var pitch: Float
    public var volume: Float

    public init(rate: Float = 1, pitch: Float = 1, volume: Float = 1) {
        self.rate = rate
        self.pitch = pitch
        self.volume = volume
    }
}

public struct ProviderSpeechRun: Decodable, Sendable {
    private struct Span: Decodable, Sendable {
        let start: Int
        let end: Int
        var range: NSRange { NSRange(location: start, length: end - start) }
    }

    private struct Word: Decodable, Sendable {
        let spoken: Span
        let source: Span
    }

    public let text: String
    public let pauseAfterMs: UInt32
    private let rate: Float
    private let pitch: Float
    private let volume: Float
    private let words: [Word]

    public var options: SynthesisOptions { .init(rate: rate, pitch: pitch, volume: volume) }

    public static func parse(_ request: String) throws -> [ProviderSpeechRun] {
        try VoiceGardenRuntime.nativeJSON(vg_provider_speech_plan(request)) ?? []
    }

    public func requestMarkers(_ markers: [SpeechAudio.Marker]) -> [SpeechAudio.Marker] {
        var wordIndex = 0
        var previous: NSRange?
        return markers.compactMap { marker in
            while wordIndex < words.count && words[wordIndex].spoken.end <= marker.range.location {
                wordIndex += 1
            }
            guard wordIndex < words.count,
                  words[wordIndex].spoken.start < NSMaxRange(marker.range) else { return nil }
            let source = words[wordIndex].source.range
            guard source != previous else { return nil }
            previous = source
            return .init(range: source, start: marker.start)
        }
    }
}

public struct SpeechAudio: Sendable {
    public struct Marker: Sendable {
        public let range: NSRange
        public let start: Double
    }

    public let samples: [Float]
    public let sampleRate: Double
    public let markers: [Marker]

    public func pcmBuffer(sampleRate targetRate: Double? = nil) throws -> AVAudioPCMBuffer {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let count = AVAudioFrameCount(exactly: samples.count), count > 0,
              let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let channel = source.floatChannelData?[0] else {
            throw VoiceGardenError("The engine returned an invalid audio buffer.")
        }
        source.frameLength = count
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
        guard let targetRate, targetRate != sampleRate else { return source }
        guard let target = AVAudioFormat(standardFormatWithSampleRate: targetRate, channels: 1),
              let converter = AVAudioConverter(from: format, to: target),
              let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity:
                AVAudioFrameCount((Double(count) * targetRate / sampleRate).rounded(.up) + 64)) else {
            throw VoiceGardenError("Could not prepare speech audio for the output format.")
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, state in
            state.pointee = supplied ? .endOfStream : .haveData
            defer { supplied = true }
            return supplied ? nil : source
        }
        guard status != .error, converted.frameLength > 0 else {
            throw error ?? VoiceGardenError("Audio conversion failed.") as NSError
        }
        return converted
    }
}

public final class VoiceGardenEngine: @unchecked Sendable {
    private let handle: OpaquePointer

    public init(engine: String, settings: [String: String] = [:]) throws {
        try VoiceGardenStorage.configureRuntime()
        var handle: OpaquePointer?
        let credentials = try VoiceGardenRuntime.encode(settings)
        let _: VoiceGardenRuntime.Empty? = try VoiceGardenRuntime.nativeJSON(
            vg_engine_create(engine, credentials, &handle))
        guard let handle else { throw VoiceGardenError("Could not open \(engine).") }
        self.handle = handle
    }

    deinit { vg_engine_free(handle) }

    public func stop() { vg_engine_stop(handle) }

    public func voices(engine: String) throws -> [Voice] {
        struct Item: Decodable {
            let voice: String
            let name: String
            let languages: [String]
            let gender: String?
        }
        let items: [Item] = try VoiceGardenRuntime.nativeJSON(vg_engine_voices(handle)) ?? []
        return items.map {
            Voice(engine: engine, voice: $0.voice, name: $0.name, languages: $0.languages, gender: $0.gender)
        }
    }

    private final class Capture {
        var bytes = Data()
        var sampleRate: UInt32 = 0
        var words: [(String, Double)] = []

        static let audio: VoiceGardenAudio = { bytes, count, rate, context in
            guard let bytes, let context else { return }
            let capture = Unmanaged<Capture>.fromOpaque(context).takeUnretainedValue()
            capture.bytes.append(bytes, count: count)
            capture.sampleRate = rate
        }

        static let boundary: VoiceGardenBoundary = { word, start, _, context in
            guard let word, let context, start.isFinite, start >= 0 else { return }
            Unmanaged<Capture>.fromOpaque(context).takeUnretainedValue()
                .words.append((String(cString: word), Double(start)))
        }
    }

    public func synthesize(_ text: String, voice: String, options: SynthesisOptions = .init()) throws -> SpeechAudio {
        let capture = Capture()
        let context = Unmanaged.passUnretained(capture).toOpaque()
        let _: VoiceGardenRuntime.Empty? = try withExtendedLifetime(capture) {
            try VoiceGardenRuntime.nativeJSON(vg_engine_synthesize(handle, text, voice,
                options.rate, options.pitch, options.volume, Capture.audio, Capture.boundary, context))
        }
        let audio: (data: Data, sampleRate: Double)
        if capture.sampleRate > 0 {
            audio = (capture.bytes, Double(capture.sampleRate))
        } else {
            audio = try Self.readWave(capture.bytes)
        }
        let samples = audio.data.withUnsafeBytes { bytes in
            (0..<(bytes.count / 2)).map { offset in
                Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset * 2, as: Int16.self))) / 32768
            }
        }
        guard !samples.isEmpty else { throw VoiceGardenError("The engine returned no audio.") }

        let duration = Double(samples.count) / audio.sampleRate
        let source = text as NSString
        if capture.words.isEmpty {
            let plain = text.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
            withExtendedLifetime(capture) {
                vg_estimate_boundaries(plain, Float(duration), Capture.boundary, context)
            }
        }
        var cursor = 0
        let markers = capture.words.compactMap { word, start -> SpeechAudio.Marker? in
            guard cursor < source.length, start < duration, !word.isEmpty else { return nil }
            let range = source.range(of: word, options: .caseInsensitive,
                                     range: NSRange(location: cursor, length: source.length - cursor))
            guard range.location != NSNotFound else { return nil }
            cursor = NSMaxRange(range)
            return .init(range: range, start: start)
        }
        return SpeechAudio(samples: samples, sampleRate: audio.sampleRate, markers: markers)
    }

    static func readWave(_ bytes: Data) throws -> (Data, Double) {
        func fourCC(_ offset: Int) -> String {
            String(decoding: bytes[offset..<(offset + 4)], as: UTF8.self)
        }
        func u32(_ offset: Int) -> Int {
            Int(UInt32(littleEndian: bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }))
        }
        func u16(_ offset: Int) -> UInt16 {
            UInt16(littleEndian: bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self) })
        }
        let invalid = VoiceGardenError("The engine returned an invalid mono PCM WAV.")
        guard bytes.count >= 12, fourCC(0) == "RIFF", fourCC(8) == "WAVE" else { throw invalid }
        var offset = 12
        var sampleRate = 0
        var audio: Data?
        while offset + 8 <= bytes.count {
            let key = fourCC(offset)
            let size = u32(offset + 4)
            let start = offset + 8
            guard size <= bytes.count - start else { throw invalid }
            if key == "fmt " {
                guard size >= 16, u16(start) == 1, u16(start + 2) == 1,
                      u16(start + 14) == 16 else { throw invalid }
                sampleRate = u32(start + 4)
            } else if key == "data" {
                audio = bytes.subdata(in: start..<(start + size))
            }
            offset = start + size + (size % 2)
        }
        guard let audio, !audio.isEmpty, audio.count.isMultiple(of: 2),
              (8_000...192_000).contains(sampleRate) else { throw invalid }
        return (audio, Double(sampleRate))
    }
}
