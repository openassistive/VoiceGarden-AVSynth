import AVFoundation
import Foundation
import VoiceGardenBridgeC

public struct VoiceGardenError: LocalizedError {
    public let message: String
    public let isRetryableDownload: Bool
    /// The runtime's own code for the failure, such as "NetworkError" or
    /// "ModelNotFound". It is used to classify failures, never to show anything.
    public let kind: String?

    public init(_ message: String, isRetryableDownload: Bool = false, kind: String? = nil) {
        self.message = message
        self.isRetryableDownload = isRetryableDownload
        self.kind = kind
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

    /// The engines that speak without the network.
    public static let offlineEngines: Set<String> =
        ["sherpaonnx", "qwen3-local", "omnivoice-local", "pocket", "phonon"]

    /// Whether the voice can be offered to the system speech.
    ///
    /// The offline engines always can. A cloud engine can on iOS, where the
    /// speech extension may reach the network, but not on macOS, where the
    /// extension runs without network access.
    public var canRegister: Bool {
        if Voice.offlineEngines.contains(engine) { return true }
        #if os(iOS)
        return VoiceGardenRuntime.needsNetwork(engine)
        #else
        return false
        #endif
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

    /// Whether the engine speaks through the network.
    ///
    /// The engine setups say so, and they are kept so the voice list can ask
    /// without going back to the runtime every time.
    public static func needsNetwork(_ engine: String) -> Bool {
        setupLock.lock()
        defer { setupLock.unlock() }
        if let setups = setupCache {
            return setups.first { $0.id == engine }?.capabilities.requiresInternet == true
        }
        let setups = (try? engineSetups()) ?? []
        setupCache = setups
        return setups.first { $0.id == engine }?.capabilities.requiresInternet == true
    }

    private static let setupLock = NSLock()
    private static var setupCache: [EngineSetup]?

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
                                    isRetryableDownload: isDownload && detail.name == "NetworkError",
                                    kind: detail.name)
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
    /// Whether the engine reported the word timings itself. Otherwise `markers`
    /// are estimates spread over the audio.
    public let hasMeasuredMarkers: Bool

    public init(samples: [Float], sampleRate: Double, markers: [Marker], hasMeasuredMarkers: Bool = false) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.markers = markers
        self.hasMeasuredMarkers = hasMeasuredMarkers
    }

    /// Maps word timings onto ranges of `text`. Each word is searched for after
    /// the previous match, so repeated words keep their spoken order.
    static func markers(in text: String, words: [(word: String, start: Double)], duration: Double) -> [Marker] {
        let source = text as NSString
        var cursor = 0
        return words.compactMap { word, start -> Marker? in
            guard cursor < source.length, start < duration, !word.isEmpty else { return nil }
            let range = source.range(of: word, options: .caseInsensitive,
                                      range: NSRange(location: cursor, length: source.length - cursor))
            guard range.location != NSNotFound else { return nil }
            cursor = NSMaxRange(range)
            return .init(range: range, start: start)
        }
    }

    /// Word timings estimated from `text` alone, for speech lasting `duration` seconds.
    public static func estimatedMarkers(_ text: String, duration: Double) -> [Marker] {
        guard duration > 0 else { return [] }
        let list = WordList()
        withExtendedLifetime(list) {
            vg_estimate_boundaries(text, Float(duration), collect, Unmanaged.passUnretained(list).toOpaque())
        }
        return markers(in: text, words: list.words, duration: duration)
    }

    /// The same timings for the same words, as ranges of a longer text in which this
    /// audio's text begins at `location`.
    public func markers(offsetBy location: Int) -> [Marker] {
        markers.map { Marker(range: NSRange(location: $0.range.location + location, length: $0.range.length), start: $0.start) }
    }

    private final class WordList {
        var words: [(word: String, start: Double)] = []
    }

    private static let collect: VoiceGardenBoundary = { word, start, _, context in
        guard let word, let context, start.isFinite, start >= 0 else { return }
        Unmanaged<WordList>.fromOpaque(context).takeUnretainedValue()
            .words.append((String(cString: word), Double(start)))
    }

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

/// An engine that the system voice can synthesize with and interrupt.
public protocol SpeechSynthesizing: AnyObject {
    /// Whether the engine hands over audio in chunks while it synthesizes a request
    /// at this rate and pitch. Some engines apply a rate or a pitch to the finished
    /// audio, which needs the whole utterance first, so they only stream when both
    /// are the default. When this is false, the caller synthesizes long text a few
    /// sentences at a time so the audio still starts early.
    func streamsAudio(rate: Float, pitch: Float) -> Bool
    /// Synthesizes `text`. When `onAudio` is set, the engine passes it each chunk of
    /// audio, at its own sample rate, as the chunk is produced.
    func synthesize(_ text: String, voice: String, options: SynthesisOptions,
                    onAudio: (([Float], Double) -> Void)?) throws -> SpeechAudio
    /// Ends the synthesis in progress.
    func stop()
}

/// Resamples a stream of mono audio chunks to one output rate, keeping the
/// resampler's state between chunks.
public final class SpeechAudioStream {
    /// Output room beyond a chunk's expected length. The resampler releases part of a
    /// chunk's audio with a later call, so it needs somewhere to go.
    private static let headroom: AVAudioFrameCount = 1024
    /// Room for the audio the resampler still holds once the input has ended.
    private static let flushCapacity: AVAudioFrameCount = 8192

    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let ratio: Double
    private let converter: AVAudioConverter?

    public init(sampleRate: Double, outputRate: Double) throws {
        guard let input = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let output = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 1) else {
            throw VoiceGardenError("Could not prepare speech audio for the output format.")
        }
        inputFormat = input
        outputFormat = output
        ratio = outputRate / sampleRate
        if sampleRate == outputRate {
            converter = nil
        } else {
            guard let converter = AVAudioConverter(from: input, to: output) else {
                throw VoiceGardenError("Could not prepare speech audio for the output format.")
            }
            self.converter = converter
        }
    }

    public var outputRate: Double { outputFormat.sampleRate }

    /// Converts one chunk.
    public func convert(_ samples: [Float], endOfStream: Bool) throws -> AVAudioPCMBuffer {
        let expected = (Double(samples.count) * ratio).rounded(.up)
        let capacity = AVAudioFrameCount(expected) + (endOfStream ? Self.flushCapacity : Self.headroom)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw VoiceGardenError("Could not prepare speech audio for the output format.")
        }
        guard let converter else {
            if let target = output.floatChannelData?[0], !samples.isEmpty {
                output.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { target.update(from: $0.baseAddress!, count: samples.count) }
            }
            return output
        }
        guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)) else {
            throw VoiceGardenError("Could not prepare speech audio for the output format.")
        }
        if let source = input.floatChannelData?[0], !samples.isEmpty {
            input.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { source.update(from: $0.baseAddress!, count: samples.count) }
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if !supplied, !samples.isEmpty {
                supplied = true
                state.pointee = .haveData
                return input
            }
            state.pointee = endOfStream ? .endOfStream : .noDataNow
            return nil
        }
        guard status != .error else { throw error ?? VoiceGardenError("Audio conversion failed.") as NSError }
        return output
    }

    /// Ends the input and returns the audio the resampler was still holding, or nil
    /// when there is none.
    public func finish() throws -> AVAudioPCMBuffer? {
        var frames: [Float] = []
        // A full buffer means the resampler may still be holding more.
        for _ in 0..<1000 {
            let tail = try convert([], endOfStream: true)
            if let channel = tail.floatChannelData?[0] {
                frames.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(tail.frameLength)))
            }
            if tail.frameLength < tail.frameCapacity {
                guard !frames.isEmpty,
                      let buffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(frames.count)) else {
                    return nil
                }
                buffer.frameLength = AVAudioFrameCount(frames.count)
                frames.withUnsafeBufferPointer { buffer.floatChannelData?[0].update(from: $0.baseAddress!, count: frames.count) }
                return buffer
            }
        }
        throw VoiceGardenError("Audio conversion did not finish.")
    }
}

public final class VoiceGardenEngine: SpeechSynthesizing, @unchecked Sendable {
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

    public func streamsAudio(rate: Float, pitch: Float) -> Bool {
        vg_engine_streams(handle, rate, pitch)
    }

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

    private final class Capture: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = Data()
        /// The first byte of a 16-bit sample whose second byte is in the next chunk.
        private var carry: UInt8?
        private var timedWords: [(word: String, start: Double)] = []
        private var rate: UInt32 = 0
        private(set) var streamed = false
        private let onAudio: (([Float], Double) -> Void)?

        init(onAudio: (([Float], Double) -> Void)?) { self.onAudio = onAudio }

        var sampleRate: UInt32 { lock.withLock { rate } }
        var data: Data { lock.withLock { bytes } }
        var words: [(word: String, start: Double)] { lock.withLock { timedWords } }

        static let audio: VoiceGardenAudio = { bytes, count, rate, context in
            guard let bytes, let context else { return }
            Unmanaged<Capture>.fromOpaque(context).takeUnretainedValue().receive(bytes, count: count, rate: rate)
        }

        static let boundary: VoiceGardenBoundary = { word, start, _, context in
            guard let word, let context, start.isFinite, start >= 0 else { return }
            let capture = Unmanaged<Capture>.fromOpaque(context).takeUnretainedValue()
            let spoken = String(cString: word)
            capture.lock.lock()
            capture.timedWords.append((spoken, Double(start)))
            capture.lock.unlock()
        }

        /// Keeps the whole utterance for the result and, when the engine streams raw
        /// PCM, hands each chunk on as it arrives.
        private func receive(_ bytes: UnsafeRawPointer, count: Int, rate: UInt32) {
            guard count > 0 else { return }
            guard rate > 0 else {
                // A complete WAV arrives at once and is read after the call returns.
                lock.withLock {
                    self.bytes.append(bytes.assumingMemoryBound(to: UInt8.self), count: count)
                    self.rate = rate
                }
                return
            }
            let chunk: [Float]? = lock.withLock {
                self.bytes.append(bytes.assumingMemoryBound(to: UInt8.self), count: count)
                self.rate = rate
                guard onAudio != nil else { return nil }
                streamed = true
                if carry == nil, count.isMultiple(of: 2) { return Self.samples(bytes, count: count) }
                var split = Data(bytes: bytes, count: count)
                if let carry { split.insert(carry, at: 0) }
                self.carry = split.count.isMultiple(of: 2) ? nil : split.removeLast()
                return split.isEmpty ? [] : split.withUnsafeBytes { Self.samples($0.baseAddress!, count: $0.count) }
            }
            if let chunk, let onAudio { onAudio(chunk, Double(rate)) }
        }

        /// Converts little-endian 16-bit samples.
        private static func samples(_ bytes: UnsafeRawPointer, count: Int) -> [Float] {
            [Float](unsafeUninitializedCapacity: count / 2) { buffer, size in
                for offset in 0..<(count / 2) {
                    buffer[offset] = Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset * 2, as: Int16.self))) / 32768
                }
                size = count / 2
            }
        }
    }

    /// Synthesizes `text`. When `onAudio` is set, the chunks of audio the engine
    /// produces are passed to it, at the engine's sample rate, before this returns.
    /// They arrive as the engine works only while `streamsAudio` is true.
    public func synthesize(_ text: String, voice: String, options: SynthesisOptions = .init(),
                           onAudio: (([Float], Double) -> Void)? = nil) throws -> SpeechAudio {
        let capture = Capture(onAudio: onAudio)
        let context = Unmanaged.passUnretained(capture).toOpaque()
        let _: VoiceGardenRuntime.Empty? = try withExtendedLifetime(capture) {
            try VoiceGardenRuntime.nativeJSON(vg_engine_synthesize(handle, text, voice,
                options.rate, options.pitch, options.volume, Capture.audio, Capture.boundary, context))
        }
        let audio: (data: Data, sampleRate: Double)
        if capture.sampleRate > 0 {
            audio = (capture.data, Double(capture.sampleRate))
        } else {
            audio = try Self.readWave(capture.data)
        }
        let samples = audio.data.withUnsafeBytes { bytes in
            (0..<(bytes.count / 2)).map { offset in
                Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset * 2, as: Int16.self))) / 32768
            }
        }
        guard !samples.isEmpty else { throw VoiceGardenError("The engine returned no audio.") }

        let duration = Double(samples.count) / audio.sampleRate
        let measured = !capture.words.isEmpty
        if !measured {
            let plain = text.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
            withExtendedLifetime(capture) {
                vg_estimate_boundaries(plain, Float(duration), Capture.boundary, context)
            }
        }
        return SpeechAudio(samples: samples, sampleRate: audio.sampleRate,
                           markers: SpeechAudio.markers(in: text, words: capture.words, duration: duration),
                           hasMeasuredMarkers: measured)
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
