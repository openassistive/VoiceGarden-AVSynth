import AVFoundation
import AudioToolbox
#if canImport(CoreAudioKit)
import CoreAudioKit
#endif
import os
import VoiceGardenBridge

#if os(iOS)
private let log = Logger(subsystem: "org.voicegarden.ios.AudioUnit", category: "speech")
#else
private let log = Logger(subsystem: "org.voicegarden.mac.AudioUnit", category: "speech")
#endif

public class VoiceGardenAudioUnitFactory: NSObject, AUAudioUnitFactory {
    public override init() {
        super.init()
    }

    public func beginRequest(with context: NSExtensionContext) {
    }

    @objc
    public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        try VoiceGardenAudioUnit(componentDescription: componentDescription, options: [])
    }
}

/// A weak reference that can be passed as an argument without keeping the object alive.
struct Weak<Value: AnyObject> {
    weak var value: Value?
}

/// One speech request: its synthesis and the audio waiting for the host.
///
/// The audio unit and the synthesis queue both hold the request, so the host can
/// release the unit while a model is working and the engine still gets stopped.
final class SpeechJob: @unchecked Sendable {
    /// The request producing audio in this process. Another request interrupts it.
    private static let currentLock = NSLock()
    private static weak var current: SpeechJob?

    let id = UUID()
    let voice: String
    let began = Date()

    private let engineLock = NSLock()
    private var engine: SpeechSynthesizing?
    private var interrupted = false

    private let audioLock = NSLock()
    private var segments: [AVAudioPCMBuffer] = []
    /// Frames of the first segment that the host has already taken.
    private var segmentFrame = 0
    private var appendedFrames: Int64 = 0
    private var deliveredFrames: Int64 = 0
    private var accepting = false
    private var starved = 0
    private var firstAudio: Date?
    /// Signals the request handler once the request's work has ended.
    private let settled = DispatchSemaphore(value: 0)

    /// Set when every run finished without the request being cancelled.
    private(set) var completed = false

    init(voice: String) {
        self.voice = voice
    }

    var elapsed: TimeInterval { Date().timeIntervalSince(began) }
    var firstAudioDelay: TimeInterval? { audioLock.withLock { firstAudio.map { $0.timeIntervalSince(began) } } }
    var starvationCount: Int { audioLock.withLock { starved } }

    // MARK: Engine

    var isInterrupted: Bool { engineLock.withLock { interrupted } }

    /// Makes this the request running in this process, ending any other.
    func begin() {
        let previous: SpeechJob? = SpeechJob.currentLock.withLock {
            let previous = SpeechJob.current
            SpeechJob.current = self
            return previous
        }
        previous?.interrupt()
    }

    /// Registers the engine that `interrupt()` must stop. Returns false when the
    /// request was already cancelled, in which case the engine has been stopped.
    func attach(_ engine: SpeechSynthesizing) -> Bool {
        let stop: Bool = engineLock.withLock {
            self.engine = engine
            return interrupted
        }
        if stop { engine.stop() }
        return !stop
    }

    func detach() { engineLock.withLock { engine = nil } }

    /// Ends the synthesis in progress. Further calls do nothing.
    func interrupt() {
        let engine: SpeechSynthesizing? = engineLock.withLock {
            guard !interrupted else { return nil }
            interrupted = true
            return self.engine
        }
        engine?.stop()
    }

    // MARK: Audio

    func startAccepting() { audioLock.withLock { accepting = true } }

    /// States that no more audio will arrive for this request.
    func stopAccepting() { audioLock.withLock { accepting = false } }

    /// Audio the host has not taken yet, in frames.
    var queuedFrames: Int64 { audioLock.withLock { appendedFrames - deliveredFrames } }

    var hasAudio: Bool { audioLock.withLock { appendedFrames > 0 } }

    /// Lets a request handler that is waiting in `waitUntilServed` go on.
    func settle() { settled.signal() }

    /// Holds the request handler until the request is ready for a host that renders
    /// offline and turns every empty slice into silence: until it finishes, or until
    /// it has audio once `budget` has passed. Returns at once when the request is
    /// cancelled, and never waits longer than `limit`.
    func waitUntilServed(budget: TimeInterval, limit: TimeInterval) {
        let start = Date()
        while settled.wait(timeout: .now() + .milliseconds(20)) == .timedOut {
            let elapsed = Date().timeIntervalSince(start)
            if isInterrupted || elapsed >= limit || (elapsed >= budget && hasAudio) { return }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        audioLock.lock()
        segments.append(buffer)
        appendedFrames += Int64(buffer.frameLength)
        if firstAudio == nil { firstAudio = Date() }
        audioLock.unlock()
    }

    func appendSilence(frames: Int, format: AVAudioFormat) {
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        memset(channel, 0, frames * MemoryLayout<Float>.size)
        append(buffer)
    }

    /// Fills the start of `destination` with up to `frames` frames of audio. The
    /// second result is true once the request has ended and nothing is left to play.
    func render(into destination: UnsafeMutablePointer<Float>, frames: Int) -> (written: Int, complete: Bool) {
        audioLock.lock()
        defer { audioLock.unlock() }
        var written = 0
        while written < frames, let head = segments.first {
            let available = Int(head.frameLength) - segmentFrame
            if available <= 0 {
                segments.removeFirst()
                segmentFrame = 0
                continue
            }
            let count = min(frames - written, available)
            if let source = head.floatChannelData?[0] {
                destination.advanced(by: written).update(from: source + segmentFrame, count: count)
            }
            written += count
            segmentFrame += count
            if segmentFrame == Int(head.frameLength) {
                segments.removeFirst()
                segmentFrame = 0
            }
        }
        deliveredFrames += Int64(written)
        renders += 1
        if written < frames {
            if accepting {
                starved += 1
                return (written, false)
            }
            return (written, true)
        }
        return (written, false)
    }

    /// Renders so far, and the frames the host has taken, for the log.
    private(set) var renders = 0
    var deliveredTotal: Int64 { audioLock.withLock { deliveredFrames } }

    // MARK: Synthesis

    /// Synthesizes the runs of `plan`, queueing each run's audio as it arrives and
    /// reporting markers through `deliver` before the audio they describe. A run's
    /// estimate arrives first and its final markers, when they differ, after it.
    func synthesize(_ plan: [ProviderSpeechRun], with engine: SpeechSynthesizing, voice: String, paceKey: String,
                    outputRate: Double, format: AVAudioFormat,
                    deliver: ([AVSpeechSynthesisMarker], _ run: Int, _ final: Bool) -> Void,
                    isCurrent: @escaping () -> Bool) throws {
        for (index, run) in plan.enumerated() {
            guard !isInterrupted, isCurrent() else { return }
            // Marker offsets count from the start of the request's audio.
            let base = Int(appendedFrameCount)
            func announce(_ markers: [SpeechAudio.Marker], final: Bool, base: Int) {
                deliver(markers.map {
                    AVSpeechSynthesisMarker(wordRange: $0.range,
                        atByteSampleOffset: (base + Int($0.start * outputRate)) * MemoryLayout<Float>.size)
                }, index, final)
            }
            if !run.text.isEmpty {
                // A host may hold audio back until markers cover it, so say where the
                // words are expected before the first chunk arrives.
                let predicted = SpeakingPace.estimate(run.text, voice: paceKey)
                announce(run.requestMarkers(SpeechAudio.estimatedMarkers(run.text, duration: predicted)),
                         final: false, base: base)
                // An engine that returns whole sentences gets the run a few sentences
                // at a time, so its audio starts arriving long before the run is done.
                // Some engines only stream at the default rate and pitch, because a
                // change is applied to the finished audio.
                let streams = engine.streamsAudio(rate: run.options.rate, pitch: run.options.pitch)
                let string = run.text as NSString
                let pace = SpeakingPace.charactersPerSecond(paceKey)
                var seconds = 0.0
                var location = 0
                var first = true
                var maximumCharacters = TextPieces.maximumLength
                while location < string.length {
                    guard !isInterrupted, isCurrent() else { return }
                    // The first piece is short, so the speech starts at once. The later
                    // ones are long enough to keep ahead of the host, but no longer than
                    // the engine can produce in a few seconds.
                    let limit = first ? TextPieces.firstCharacters(pace: pace) : maximumCharacters
                    let piece = streams
                        ? NSRange(location: 0, length: string.length)
                        : TextPieces.next(of: string, from: location, limit: limit)
                    let text = string.substring(with: piece)
                    // Each piece's audio follows the pieces before it in the stream.
                    let pieceBase = Int(appendedFrameCount)
                    waitForRoom(outputRate)
                    let chunks = ChunkStream(outputRate: outputRate)
                    let began = Date()
                    let audio = try engine.synthesize(text, voice: voice, options: run.options) { [self] samples, sampleRate in
                        guard !isInterrupted, isCurrent() else { return }
                        waitForRoom(outputRate)
                        do {
                            try chunks.append(samples, sampleRate: sampleRate) { append($0) }
                        } catch {
                            chunks.failure = error
                        }
                    }
                    if let failure = chunks.failure { throw failure }
                    guard !isInterrupted, isCurrent() else { return }
                    if let tail = try chunks.finish() { append(tail) }
                    // An engine that returns whole sentences delivers its piece only now.
                    if !chunks.streamed { append(try audio.pcmBuffer(sampleRate: outputRate)) }
                    let spoken = Double(audio.samples.count) / audio.sampleRate
                    seconds += spoken
                    // Replace the estimate with the engine's timings when they disagree.
                    let expected = first && streams ? predicted : SpeakingPace.estimate(text, voice: paceKey)
                    if audio.hasMeasuredMarkers || abs(spoken - expected) > 0.08 * spoken {
                        announce(run.requestMarkers(audio.markers(offsetBy: piece.location)), final: true, base: pieceBase)
                    }
                    if streams {
                        // The whole run was handed over at once.
                        location = string.length
                    } else {
                        // Keep the next piece within what the engine manages, so the
                        // host always has audio.
                        let took = Date().timeIntervalSince(began)
                        maximumCharacters = TextPieces.characters(pace: pace, synthesisSeconds: took,
                                                                spokenSeconds: spoken)
                        location = NSMaxRange(piece)
                    }
                    first = false
                }
                SpeakingPace.record(run.text, seconds: seconds, voice: paceKey)
            }
            if run.pauseAfterMs > 0 {
                appendSilence(frames: Int((Double(run.pauseAfterMs) * outputRate / 1000).rounded()), format: format)
            }
        }
        completed = true
    }

    /// Frames of audio queued for this request so far, including what the host took.
    private var appendedFrameCount: Int64 { audioLock.withLock { appendedFrames } }

    /// Called on the synthesis thread so the request stays at most
    /// `VoiceGardenAudioUnit.maximumQueuedSeconds` ahead of the host.
    private func waitForRoom(_ rate: Double) {
        while !isInterrupted, Double(queuedFrames) / rate > VoiceGardenAudioUnit.maximumQueuedSeconds {
            Thread.sleep(forTimeInterval: 0.02)
        }
    }
}

/// Cuts a run of spoken text into pieces that an engine returning whole sentences can
/// synthesize one at a time, so its audio starts arriving long before the run is done.
enum TextPieces {
    /// Characters in the first piece when the voice's pace is unknown.
    static var firstLength = 160
    /// Characters in the later pieces.
    static var maximumLength = 400
    /// Seconds of speech the first piece should hold. It decides how soon the
    /// speech starts.
    static var firstSeconds = 1.5
    /// Seconds of synthesis a later piece should take. The host has to have audio
    /// within ten seconds, and it must not run out before the next piece is ready.
    static var synthesisBudget = 3.0

    /// The characters in a first piece for a voice speaking `pace` characters a second.
    static func firstCharacters(pace: Double) -> Int {
        guard pace > 0 else { return firstLength }
        return max(24, min(firstLength, Int((pace * firstSeconds).rounded())))
    }

    /// The characters in a later piece, for a voice speaking `pace` characters a
    /// second and an engine that took `synthesisSeconds` for `spokenSeconds` of speech.
    static func characters(pace: Double, synthesisSeconds: Double, spokenSeconds: Double) -> Int {
        guard pace > 0, spokenSeconds > 0.05 else { return maximumLength }
        // The engine's speed: the seconds of synthesis per second of speech.
        let speed = max(synthesisSeconds / spokenSeconds, 0.05)
        let speech = synthesisBudget / speed
        return max(24, min(maximumLength, Int((pace * speech).rounded())))
    }

    /// The piece of `text` that starts at `location`: whole sentences while they fit
    /// in `limit` characters, and whole words when a sentence is longer than that.
    static func next(of text: NSString, from location: Int, limit: Int) -> NSRange {
        let remaining = NSRange(location: location, length: text.length - location)
        guard remaining.length > 0 else { return NSRange(location: location, length: 0) }
        let grouped = group(of: text, in: remaining, by: .bySentences, first: limit, later: limit)
        return grouped.first ?? NSRange(location: location, length: 0)
    }

    /// Ranges covering all of `text`, each ending where a sentence begins, or for a
    /// sentence longer than its limit, near a word boundary.
    static func ranges(of text: String, firstCharacters: Int? = nil, maximumCharacters: Int? = nil) -> [NSRange] {
        let string = text as NSString
        guard string.length > 0 else { return [] }
        return group(of: string, in: NSRange(location: 0, length: string.length), by: .bySentences,
                     first: firstCharacters ?? firstLength, later: maximumCharacters ?? maximumLength)
    }

    /// Groups the sentences in `range`, or the words of one sentence longer than its
    /// limit, into pieces of at most `first`, then `later`, characters.
    private static func group(of string: NSString, in range: NSRange,
                              by granularity: NSString.EnumerationOptions,
                              first: Int, later: Int) -> [NSRange] {
        let starts = starts(in: string, range: range, by: granularity)
        var grouped: [NSRange] = []
        var index = 0
        while index < starts.count - 1 {
            let start = starts[index]
            let limit = grouped.isEmpty ? first : later
            var end = index + 1
            while end < starts.count - 1, starts[end + 1] - start <= limit { end += 1 }
            let piece = NSRange(location: start, length: starts[end] - start)
            // A sentence past the limit is cut at word boundaries instead.
            if piece.length > limit, granularity == .bySentences {
                grouped += group(of: string, in: piece, by: .byWords, first: first, later: later)
            } else {
                grouped.append(piece)
            }
            index = end
        }
        return grouped
    }

    /// Where each sentence or word of `range` begins, followed by the range's end.
    private static func starts(in string: NSString, range: NSRange,
                               by granularity: NSString.EnumerationOptions) -> [Int] {
        var starts = [range.location]
        string.enumerateSubstrings(in: range, options: [granularity, .substringNotRequired]) { _, found, _, _ in
            if found.location > range.location { starts.append(found.location) }
        }
        starts.append(NSMaxRange(range))
        return starts
    }
}

/// Resamples the chunks of one run as the engine produces them.
private final class ChunkStream {
    private let outputRate: Double
    private var stream: SpeechAudioStream?
    private(set) var streamed = false
    var failure: Error?

    init(outputRate: Double) {
        self.outputRate = outputRate
    }

    func append(_ samples: [Float], sampleRate: Double, sink: (AVAudioPCMBuffer) -> Void) throws {
        if stream == nil { stream = try SpeechAudioStream(sampleRate: sampleRate, outputRate: outputRate) }
        guard let stream else { return }
        streamed = true
        let buffer = try stream.convert(samples, endOfStream: false)
        if buffer.frameLength > 0 { sink(buffer) }
    }

    /// Releases the audio the resampler holds back for the end of the run.
    func finish() throws -> AVAudioPCMBuffer? {
        guard let stream else { return nil }
        return try stream.finish()
    }
}

/// The speaking pace of each voice, learned from finished runs. It places markers
/// before any audio of a run exists.
enum SpeakingPace {
    private static let lock = NSLock()
    private static var rates: [String: Double] = [:]
    /// Characters a second, for a voice that has not been heard yet.
    private static let fallback = 18.0

    static func estimate(_ text: String, voice: String) -> Double {
        Double(characters(text)) / (lock.withLock { rates[voice] } ?? fallback)
    }

    /// How many characters the voice speaks a second.
    static func charactersPerSecond(_ voice: String) -> Double {
        lock.withLock { rates[voice] } ?? fallback
    }

    static func record(_ text: String, seconds: Double, voice: String) {
        guard seconds > 0.2 else { return }
        let rate = Double(characters(text)) / seconds
        // Follow the voice gradually, so one odd sentence does not skew later estimates.
        lock.lock()
        rates[voice] = (rates[voice] ?? rate) / 2 + rate / 2
        lock.unlock()
    }

    static func reset() { lock.withLock { rates = [:] } }

    private static func characters(_ text: String) -> Int { text.filter { !$0.isWhitespace }.count }
}

/// One warm engine per process.
///
/// A request takes exclusive ownership of the cached engine, and only a request that
/// finished normally returns it. The engine is released when another voice is
/// requested, after a quiet period, or when the kernel reports memory pressure.
final class WarmVoiceCache: @unchecked Sendable {
    struct Key: Equatable {
        let engine: String
        let settings: [String: String]
    }

    static let shared = WarmVoiceCache()

    /// How long an unused engine stays loaded.
    var idleLimit: TimeInterval = 120

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "org.voicegarden.provider-warm-engine", qos: .utility)
    private var idle: (key: Key, engine: SpeechSynthesizing)?
    private var timer: DispatchSourceTimer?
    private var pressure: DispatchSourceMemoryPressure?

    init(observeMemory: Bool = true) {
        guard observeMemory else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: queue)
        source.setEventHandler { [weak self] in self?.evict() }
        source.resume()
        pressure = source
    }

    var cachedKey: Key? { lock.withLock { idle?.key } }

    /// Takes the cached engine when it matches `key`, and releases any other one.
    func take(_ key: Key) -> SpeechSynthesizing? {
        lock.lock()
        defer { lock.unlock() }
        let cached = idle
        idle = nil
        timer?.cancel()
        timer = nil
        return cached?.key == key ? cached?.engine : nil
    }

    func store(_ engine: SpeechSynthesizing, key: Key) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + idleLimit)
        timer.setEventHandler { [weak self] in self?.evict() }
        lock.lock()
        self.timer?.cancel()
        self.timer = timer
        idle = (key, engine)
        lock.unlock()
        timer.resume()
    }

    func evict() {
        lock.lock()
        let engine = idle?.engine
        idle = nil
        timer?.cancel()
        timer = nil
        lock.unlock()
        // The model is released here, outside the lock.
        withExtendedLifetime(engine) { log.debug("Released the idle engine") }
    }
}

/// Renders offline VoiceGarden voices for AVSpeechSynthesizer and accessibility clients.
///
/// A host drops a request that has produced no audio for about ten seconds. So
/// `synthesizeSpeechRequest` returns at once, and the work fills a queue that the
/// render block drains while the engine is still running.
public final class VoiceGardenAudioUnit: AVSpeechSynthesisProviderAudioUnit {
    /// Seconds of synthesized audio to hold ahead of the host before synthesis waits.
    static var maximumQueuedSeconds = 120.0
    /// How long a request handler waits for its request's audio before it returns.
    /// A host that renders offline fills every empty slice with silence and polls as
    /// fast as it can, so a short request is complete before the host starts pulling.
    /// A longer request returns with audio queued and streams the rest.
    static var readyBudget: TimeInterval = 2
    /// The longest a request handler waits. A host gives up on a request after ten seconds.
    static var readyLimit: TimeInterval = 8

    /// Opens the engine for a request. Tests replace it to run without a model.
    static var makeEngine: (String, [String: String]) throws -> SpeechSynthesizing = {
        try VoiceGardenEngine(engine: $0, settings: $1)
    }

    private let outputBus: AUAudioUnitBus
    private var buses: AUAudioUnitBusArray!
    private var emptyBuses: AUAudioUnitBusArray!
    private let stateLock = NSLock()
    private let synthesisQueue = DispatchQueue(label: "org.voicegarden.provider-synthesis", qos: .userInitiated)
    private let scratchLock = NSLock()
    private var renderScratch: AVAudioPCMBuffer?
    /// The request whose audio the render block is serving. Guarded by stateLock.
    private var active: SpeechJob?
    /// The counts of the requests this process served, for the anonymous usage
    /// analytics. The host makes a new audio unit for each request, so the counts are
    /// kept for the whole process.
    private let analytics = SpeechAnalytics.shared
    /// Markers reported while the request handler waits for its audio. Guarded by stateLock.
    private var holdingMarkers = false
    private var pendingMarkers: [(run: Int, final: Bool, markers: [AVSpeechSynthesisMarker])] = []

    @objc
    public override init(componentDescription: AudioComponentDescription,
                         options: AudioComponentInstantiationOptions = []) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)!
        outputBus = try AUAudioUnitBus(format: format)
        try super.init(componentDescription: componentDescription, options: options)
        buses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
        emptyBuses = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [])
    }

    deinit {
        stateLock.withLock { active }?.interrupt()
    }

    public override var channelCapabilities: [NSNumber]? { [0, 1] }
    public override var outputBusses: AUAudioUnitBusArray { buses }
    public override var inputBusses: AUAudioUnitBusArray { emptyBuses }

    public override func allocateRenderResources() throws {
        guard scratchBuffer() != nil else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        try super.allocateRenderResources()
    }

    public override func deallocateRenderResources() {
        super.deallocateRenderResources()
        scratchLock.lock()
        renderScratch = nil
        scratchLock.unlock()
    }

    /// The buffer the render block writes into when the host asks for frames
    /// without a buffer of its own.
    ///
    /// A host that renders offline pulls the frames one slice at a time and
    /// never calls `allocateRenderResources`, so the buffer is made when it is
    /// first needed rather than only there.
    private func scratchBuffer() -> AVAudioPCMBuffer? {
        scratchLock.lock()
        defer { scratchLock.unlock() }
        if let renderScratch { return renderScratch }
        guard outputBus.format.channelCount == 1,
              outputBus.format.commonFormat == .pcmFormatFloat32,
              let scratch = AVAudioPCMBuffer(pcmFormat: outputBus.format, frameCapacity: maximumFramesToRender) else {
            return nil
        }
        renderScratch = scratch
        return scratch
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        { [weak self] flags, _, frameCount, _, output, _, _ in
            guard let self else { return kAudioUnitErr_Uninitialized }
            let output = UnsafeMutableAudioBufferListPointer(output)
            guard output.count == 1 else { return kAudioUnitErr_FormatNotSupported }
            if output[0].mData == nil {
                guard let scratch = self.scratchBuffer(), frameCount <= scratch.frameCapacity,
                      let channel = scratch.floatChannelData?[0] else { return kAudioUnitErr_TooManyFramesToProcess }
                output[0].mData = UnsafeMutableRawPointer(channel)
            }
            let byteCount = Int(frameCount) * MemoryLayout<Float>.size
            output[0].mDataByteSize = UInt32(byteCount)
            guard let destination = output[0].mData else { return kAudio_ParamError }
            memset(destination, 0, byteCount)

            // The render thread never waits for synthesis or cancellation. With no audio
            // ready it hands back no frames rather than silence, so the host's position
            // in the stream keeps matching the byte offsets reported for markers.
            guard self.stateLock.try() else {
                output[0].mDataByteSize = 0
                flags.pointee.insert(.unitRenderAction_OutputIsSilence)
                return noErr
            }
            defer { self.stateLock.unlock() }
            guard let job = self.active else {
                flags.pointee.insert(.offlineUnitRenderAction_Complete)
                return noErr
            }
            let result = job.render(into: destination.assumingMemoryBound(to: Float.self), frames: Int(frameCount))
            if result.complete {
                self.active = nil
                let taken = Int(job.deliveredTotal)
                log.log("Request \(job.id.uuidString, privacy: .public) played out: \(taken) frames in \(job.renders) renders")
                // The slice that ends a request is always a full one. Some hosts only
                // notice the end on a slice that carries its frames.
                flags.pointee.insert(.offlineUnitRenderAction_Complete)
            } else {
                output[0].mDataByteSize = UInt32(result.written * MemoryLayout<Float>.size)
                if result.written == 0 { flags.pointee.insert(.unitRenderAction_OutputIsSilence) }
            }
            return noErr
        }
    }

    public override var speechVoices: [AVSpeechSynthesisProviderVoice] {
        get {
            // XPC enumeration reads only stored registration metadata and switches.
            let enabled = VoiceGardenStorage.enabledEngines
            let voices = VoiceGardenStorage.registrations.flatMap { registration -> [AVSpeechSynthesisProviderVoice] in
                let voice = registration.voice
                guard voice.canRegister, enabled.contains(voice.engine) else { return [] }
                let languages = voice.languageTags
                let primary = AVSpeechSynthesisProviderVoice(name: registration.systemName,
                    identifier: registration.systemIdentifier,
                    primaryLanguages: Array(languages.prefix(1)), supportedLanguages: languages)
                guard let alias = registration.englishUSAliasIdentifier else { return [primary] }
                let compatibility = AVSpeechSynthesisProviderVoice(name: registration.systemName + " (en-US compatibility)",
                    identifier: alias, primaryLanguages: ["en-US"], supportedLanguages: ["en-US"])
                return [primary, compatibility]
            }
            return voices
        }
        set {}
    }

    public override func synthesizeSpeechRequest(_ request: AVSpeechSynthesisProviderRequest) {
        let identifier = request.voice.identifier
        let job = SpeechJob(voice: identifier)
        job.begin()
        let previous = stateLock.withLock { () -> SpeechJob? in
            let previous = active
            active = job
            holdingMarkers = true
            pendingMarkers.removeAll(keepingCapacity: true)
            return previous
        }
        if let previous {
            logRequest(previous, "replaced after \(milliseconds(previous)) ms")
            previous.interrupt()
        }
        job.startAccepting()
        logRequest(job, "for \(identifier), \(request.ssmlRepresentation.count) characters of markup")

        guard let registration = VoiceGardenStorage.registrations.first(where: { $0.matchesSystemIdentifier(identifier) }),
              registration.voice.canRegister,
              VoiceGardenStorage.enabledEngines.contains(registration.voice.engine) else {
            logRequest(job, "\(identifier) is not a registered VoiceGarden voice")
            discard(job, request: request)
            return
        }
        let voice = registration.voice
        // The unit is referenced weakly, so the host can release it while a model works.
        synthesisQueue.async { [weak self] in
            VoiceGardenAudioUnit.perform(request, job: job, voice: voice, unit: Weak(value: self))
        }
        job.waitUntilServed(budget: Self.readyBudget, limit: Self.readyLimit)
        flushMarkers(for: job, request: request)
    }

    public override func cancelSpeechRequest() {
        let job = stateLock.withLock { () -> SpeechJob? in
            let job = active
            active = nil
            return job
        }
        guard let job else { return }
        job.interrupt()
        logRequest(job, "cancelled after \(milliseconds(job)) ms")
    }

    // MARK: Synthesis

    private var outputRate: Double { outputBus.format.sampleRate }
    private var outputFormat: AVAudioFormat { outputBus.format }

    private func isActive(_ job: SpeechJob) -> Bool { stateLock.withLock { active === job } }

    private func logRequest(_ job: SpeechJob, _ message: String) {
        log.log("Request \(job.id.uuidString, privacy: .public) \(message, privacy: .public)")
    }

    private func milliseconds(_ job: SpeechJob) -> Int { Int(job.elapsed * 1000) }

    /// Runs a request on the synthesis queue. Always settles the job at the end, so
    /// the request handler is never left waiting.
    private static func perform(_ request: AVSpeechSynthesisProviderRequest, job: SpeechJob, voice: Voice,
                                unit: Weak<VoiceGardenAudioUnit>) {
        var failure: Error?
        do {
            let plan = try ProviderSpeechRun.parse(request.ssmlRepresentation)
            var settings = try VoiceGardenStorage.synthesisSettings(for: voice)
            // A host gives a request ten seconds to deliver audio, so Phonon has to
            // hand audio over while it works. The wrapper streams Phonon only when
            // asked, and this asks regardless of the choice in Voice Engines: the
            // ten-second limit applies to system speech either way.
            if voice.engine == "phonon" { settings["streaming"] = "true" }
            let key = WarmVoiceCache.Key(engine: voice.engine, settings: settings)
            if unit.value?.isActive(job) == true {
                let engine = try WarmVoiceCache.shared.take(key) ?? makeEngine(voice.engine, key.settings)
                // A request cancelled while its engine was loading must not use it.
                if job.attach(engine) {
                    defer { job.detach() }
                    if let format = unit.value?.outputFormat {
                        try job.synthesize(plan, with: engine, voice: voice.voice,
                                           paceKey: "\(voice.engine)|\(voice.model ?? "")|\(voice.voice)",
                                           outputRate: format.sampleRate, format: format,
                                           deliver: { [unit] markers, run, final in
                                               unit.value?.deliver(markers, run: run, final: final, for: job, request: request)
                                           },
                                           isCurrent: { [unit] in unit.value?.isActive(job) == true })
                    }
                    // Only an engine whose request ran to completion returns to the cache.
                    if job.completed { WarmVoiceCache.shared.store(engine, key: key) }
                }
            }
        } catch {
            failure = error
            log.error("Request \(job.id.uuidString, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
        job.settle()
        unit.value?.finish(job, failure: failure)
    }

    /// Reports markers for a request that is still current. While the request handler
    /// waits for its audio they are held and delivered on its return.
    private func deliver(_ markers: [AVSpeechSynthesisMarker], run: Int, final: Bool,
                         for job: SpeechJob, request: AVSpeechSynthesisProviderRequest) {
        let deliverNow: Bool = stateLock.withLock {
            guard active === job else { return false }
            guard holdingMarkers else { return true }
            pendingMarkers.append((run, final, markers))
            return false
        }
        if deliverNow { speechSynthesisOutputMetadataBlock?(markers, request) }
    }
    /// Delivers the markers held for a request on the request handler's thread. A run
    /// whose final markers arrived needs no estimate.
    private func flushMarkers(for job: SpeechJob, request: AVSpeechSynthesisProviderRequest) {
        let pending: [(run: Int, final: Bool, markers: [AVSpeechSynthesisMarker])] = stateLock.withLock {
            holdingMarkers = false
            let pending = active === job ? pendingMarkers : []
            pendingMarkers.removeAll(keepingCapacity: true)
            return pending
        }
        let settled = Set(pending.filter { $0.final }.map { $0.run })
        for delivery in pending where delivery.final || !settled.contains(delivery.run) {
            speechSynthesisOutputMetadataBlock?(delivery.markers, request)
        }
    }

    private func finish(_ job: SpeechJob, failure: Error?) {
        job.stopAccepting()
        if let first = job.firstAudioDelay {
            let outcome = job.completed ? "finished" : "stopped"
            let detail = "first audio at \(Int(first * 1000)) ms, starved on \(job.starvationCount) renders"
            logRequest(job, "\(outcome) after \(milliseconds(job)) ms, \(detail)")
        } else {
            logRequest(job, "ended after \(milliseconds(job)) ms without audio")
        }
        record(job, failure: failure)
    }

    /// Counts the request for the anonymous usage analytics, and sends a summary
    /// now and then.
    private func record(_ job: SpeechJob, failure: Error?) {
        let outcome: SpeechAnalytics.Outcome = failure != nil ? .failed
            : (job.completed ? .completed : .cancelled)
        let engine = VoiceGardenStorage.registrations.first(where: { $0.matchesSystemIdentifier(job.voice) })?
            .voice.engine ?? "unknown"
        let kind = failure.map { ($0 as? VoiceGardenError)?.kind ?? "Unknown" }
        analytics.record(engine: engine, voice: job.voice, outcome: outcome,
                         firstAudioMilliseconds: job.firstAudioDelay.map { Int($0 * 1000) },
                         failureKind: kind)
        guard analytics.shouldFlush() else { return }
        let counts = analytics.drain()
        guard !counts.isEmpty else { return }
        let (event, properties) = SpeechAnalytics.event(for: counts)
        Analytics.track(event, properties)
    }

    /// Ends `job` without audio. The host's next render completes the request.
    private func discard(_ job: SpeechJob, request: AVSpeechSynthesisProviderRequest) {
        job.stopAccepting()
        let current = stateLock.withLock { () -> Bool in
            guard active === job else { return false }
            active = nil
            return true
        }
        if current { speechSynthesisOutputMetadataBlock?([], request) }
    }
}
