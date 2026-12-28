import AVFAudio
import CoreAudioKit
import XCTest
@testable import VoiceGardenBridge
@testable import VoiceGardenAudioUnit

/// An engine that streams a steady tone in chunks and stops between them.
private final class ToneEngine: SpeechSynthesizing {
    private let lock = NSLock()
    private var stops = 0
    private var finished: [Int] = []
    private var spoken: [String] = []

    /// Samples in each chunk of a call. Empty gives 0.2 s of tone at once.
    var chunks: [Int] = []
    /// The pause before each chunk.
    var pause: TimeInterval = 0
    var amplitude: Float = 0.5
    /// Streams for exactly as long as a voice at the estimated pace would take.
    var matchesPredictedPace = false
    /// False models an engine that returns each sentence only when it is complete.
    var streams = true
    /// False models an engine that the caller must feed a few sentences at a time.
    var deliversAudio = true
    /// Rates and pitches the engine keeps streaming at. Empty means every one.
    var streamsOnlyAtDefaultRate = false
    /// True gives each word a timing of its own, as a measured engine does.
    var timesWords = false
    let sampleRate = 24_000.0

    var stopped: Int { lock.withLock { stops } }
    /// Chunks delivered by each finished call.
    var calls: [Int] { lock.withLock { finished } }
    /// Text of each call.
    var texts: [String] { lock.withLock { spoken } }

    func stop() { lock.withLock { stops += 1 } }

    func streamsAudio(rate: Float, pitch: Float) -> Bool {
        guard deliversAudio else { return false }
        guard streamsOnlyAtDefaultRate else { return true }
        return abs(rate - 1) < 0.0001 && abs(pitch - 1) < 0.0001
    }

    func synthesize(_ text: String, voice: String, options: SynthesisOptions,
                    onAudio: (([Float], Double) -> Void)?) throws -> SpeechAudio {
        let characters = Double(text.filter { !$0.isWhitespace }.count)
        let total = Int(characters / 18 * sampleRate)
        var counts = chunks.isEmpty ? [4800] : chunks
        if matchesPredictedPace { counts = [total / 3, total / 3, total - 2 * (total / 3)] }
        var samples: [Float] = []
        var delivered = 0
        for count in counts {
            if pause > 0 { Thread.sleep(forTimeInterval: pause) }
            if stopped > 0 { break }
            let chunk = [Float](repeating: amplitude, count: count)
            samples += chunk
            delivered += 1
            if streams { onAudio?(chunk, sampleRate) }
        }
        lock.withLock {
            finished.append(delivered)
            spoken.append(text)
        }
        var markers: [SpeechAudio.Marker] = []
        if timesWords {
            let source = text as NSString
            let words = source.components(separatedBy: " ").filter { !$0.isEmpty }
            var cursor = 0
            for (position, word) in words.enumerated() {
                let range = source.range(of: word, range: NSRange(location: cursor, length: source.length - cursor))
                markers.append(.init(range: range, start: Double(samples.count) * Double(position) / Double(words.count) / sampleRate))
                cursor = NSMaxRange(range)
            }
        }
        return SpeechAudio(samples: samples, sampleRate: sampleRate, markers: markers, hasMeasuredMarkers: timesWords)
    }
}

private final class Locked: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: TimeInterval
    var interval: TimeInterval {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    init(interval: TimeInterval) { stored = interval }
}

/// Marker deliveries with the amount of audio the host had when each arrived.
private final class DeliveryLedger: @unchecked Sendable {
    struct Delivery {
        let markers: [AVSpeechSynthesisMarker]
        let renderedBytes: Int
    }

    private let lock = NSLock()
    private var renderedFrames = 0
    private var log: [Delivery] = []

    var deliveries: [Delivery] { lock.withLock { log } }

    func rendered(_ frames: Int) { lock.withLock { renderedFrames = frames } }

    func deliver(_ markers: [AVSpeechSynthesisMarker]) {
        lock.withLock { log.append(Delivery(markers: markers, renderedBytes: renderedFrames * 4)) }
    }
}

final class SpeechStreamingTests: XCTestCase {
    private typealias MakeEngine = (String, [String: String]) throws -> SpeechSynthesizing

    private static let rate = 22_050.0

    private var savedMakeEngine: MakeEngine?
    private var savedEngines: Set<String> = []
    private var savedIdleLimit: TimeInterval = 120
    private var savedBudget: TimeInterval = 2
    private var savedLimit: TimeInterval = 8
    private var voice: Voice!
    private var clone: SavedClone!
    private var pending: [ToneEngine] = []
    private var created = 0
    private weak var warm: ToneEngine?

    override func setUpWithError() throws {
        savedMakeEngine = VoiceGardenAudioUnit.makeEngine
        savedEngines = VoiceGardenStorage.enabledEngines
        savedIdleLimit = WarmVoiceCache.shared.idleLimit
        savedBudget = VoiceGardenAudioUnit.readyBudget
        savedLimit = VoiceGardenAudioUnit.readyLimit
        // Most tests here look at streaming, so the handler returns as soon as there is audio.
        VoiceGardenAudioUnit.readyBudget = 0
        VoiceGardenStorage.enabledEngines = savedEngines.union(["phonon"])
        // A unique registration leaves the installed system voices alone. A cloned
        // voice needs its saved clone, or the request's settings lookup fails.
        voice = Voice(engine: "phonon", model: "streaming-test", voice: "default",
                      name: "Streaming test", languages: ["en-US"], cloneID: UUID())
        clone = SavedClone(id: voice.cloneID!, engine: voice.engine, name: voice.name, language: "en-US")
        VoiceGardenStorage.saveClone(clone)
        VoiceGardenStorage.register(voice)
        WarmVoiceCache.shared.evict()
        SpeakingPace.reset()
    }

    override func tearDownWithError() throws {
        WarmVoiceCache.shared.evict()
        WarmVoiceCache.shared.idleLimit = savedIdleLimit
        VoiceGardenAudioUnit.readyBudget = savedBudget
        VoiceGardenAudioUnit.readyLimit = savedLimit
        VoiceGardenStorage.unregister(voice: voice)
        VoiceGardenStorage.removeClone(clone)
        VoiceGardenStorage.enabledEngines = savedEngines
        VoiceGardenAudioUnit.makeEngine = savedMakeEngine ?? { try VoiceGardenEngine(engine: $0, settings: $1) }
    }

    // MARK: Streaming

    func testRequestReturnsAtOnceAndStreamsWhileTheEngineWorks() throws {
        let engine = ToneEngine()
        engine.chunks = [2400, 2400, 2400]
        engine.pause = 0.12
        use([engine])
        let unit = try makeUnit()
        let began = Date()
        unit.synthesizeSpeechRequest(try request("One sentence.", on: unit))
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.3, "the request must not wait for synthesis")

        // Audio reaches the host while the engine is still working.
        var all = take(unit, frames: 1200)
        XCTAssertEqual(engine.calls.count, 0)
        // A dry queue hands back no frames and does not end the request.
        var dry = render(unit)
        var dryRenders = 0
        while dry.written > 0 {
            all += dry.samples
            dry = render(unit)
            dryRenders += 1
        }
        XCTAssertLessThan(dryRenders, 4, "the first chunk is short, so the queue soon runs dry")
        XCTAssertEqual(engine.calls.count, 0)
        XCTAssertEqual(dry.status, noErr)
        XCTAssertEqual(dry.written, 0)
        XCTAssertTrue(dry.silent)
        XCTAssertFalse(dry.complete)

        all += drain(unit).samples
        XCTAssertEqual(Double(all.count), 7200 * Self.rate / 24000, accuracy: 16)
        XCTAssertGreaterThan(all.map(abs).max() ?? 0, 0.45)
        // The tone is steady apart from the resampler's edges.
        XCTAssertTrue(all.dropFirst(200).dropLast(200).allSatisfy { abs($0 - 0.5) < 0.01 })
        XCTAssertEqual(engine.calls, [3])
    }

    // Plain text is one run; a break or a prosody change starts another.
    func testAnEngineThatReturnsWholeSentencesStillCompletes() throws {
        let engine = ToneEngine()
        engine.streams = false
        use([engine])
        let unit = try makeUnit()
        unit.synthesizeSpeechRequest(try request("One sentence.<break time=\"100ms\"/>Another one.", on: unit))
        let (all, starved) = drain(unit)
        XCTAssertEqual(starved, 0, "nothing waits once the handler has returned")
        XCTAssertEqual(Double(all.count), 9600 * Self.rate / 24000 + 2205, accuracy: 16)
        XCTAssertEqual(engine.calls, [1, 1])
    }

    // MARK: Waiting for audio

    func testAShortRequestIsReadyWhenTheHandlerReturns() throws {
        let engine = ToneEngine()
        use([engine])
        VoiceGardenAudioUnit.readyBudget = 2
        let unit = try makeUnit()
        unit.synthesizeSpeechRequest(try request("One sentence.", on: unit))
        XCTAssertEqual(engine.calls.count, 1, "the handler waits for a short request to finish")
        let (all, starved) = drain(unit)
        XCTAssertEqual(starved, 0, "a host that pulls as fast as it can never finds the queue empty")
        XCTAssertEqual(Double(all.count), 4800 * Self.rate / 24000, accuracy: 16)
    }

    func testALongRequestReturnsWithAudioAndStreamsTheRest() throws {
        let engine = ToneEngine()
        engine.chunks = Array(repeating: 2400, count: 50)
        engine.pause = 0.02
        use([engine])
        VoiceGardenAudioUnit.readyBudget = 0.1
        let unit = try makeUnit()
        let began = Date()
        unit.synthesizeSpeechRequest(try request("A long sentence.", on: unit))
        let waited = Date().timeIntervalSince(began)
        XCTAssertGreaterThanOrEqual(waited, 0.09)
        XCTAssertLessThan(waited, 0.4, "the handler returns once its budget has passed")
        XCTAssertEqual(engine.calls.count, 0, "while work is still in progress")
        let (all, _) = drain(unit)
        XCTAssertEqual(Double(all.count), 120_000 * Self.rate / 24000, accuracy: 16)
    }

    func testTheHandlerWaitsForFirstAudioPastItsBudget() throws {
        let engine = ToneEngine()
        engine.pause = 0.3
        use([engine])
        VoiceGardenAudioUnit.readyBudget = 0.05
        let unit = try makeUnit()
        let began = Date()
        unit.synthesizeSpeechRequest(try request("Slow start.", on: unit))
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(began), 0.28, "the host must not be handed an empty queue")
        XCTAssertEqual(engine.calls.count, 1)
    }

    func testTheHandlerGivesUpWaitingAtItsLimit() throws {
        let engine = ToneEngine()
        engine.pause = 5
        use([engine])
        VoiceGardenAudioUnit.readyBudget = 0.05
        VoiceGardenAudioUnit.readyLimit = 0.3
        let unit = try makeUnit()
        let began = Date()
        unit.synthesizeSpeechRequest(try request("Very slow start.", on: unit))
        XCTAssertLessThan(Date().timeIntervalSince(began), 1)
        unit.cancelSpeechRequest()
        XCTAssertEqual(engine.stopped, 1)
    }

    func testCancellingWhileTheHandlerWaitsReleasesItAtOnce() throws {
        let engine = ToneEngine()
        engine.chunks = Array(repeating: 2400, count: 200)
        engine.pause = 0.02
        use([engine])
        VoiceGardenAudioUnit.readyBudget = 5
        let unit = try makeUnit()
        let request = try request("Long.", on: unit)
        let waited = Locked(interval: 0)
        let returned = expectation(description: "the request handler returned")
        DispatchQueue.global().async {
            let began = Date()
            unit.synthesizeSpeechRequest(request)
            waited.interval = Date().timeIntervalSince(began)
            returned.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.2)
        unit.cancelSpeechRequest()
        wait(for: [returned], timeout: 3)
        XCTAssertLessThan(waited.interval, 0.6, "a cancelled request must not sit out its budget")
        XCTAssertEqual(engine.stopped, 1)
    }

    // MARK: Cancelling

    func testCancelStopsTheEngineAndEndsTheRequest() throws {
        let engine = ToneEngine()
        engine.chunks = Array(repeating: 2400, count: 100)
        engine.pause = 0.02
        use([engine])
        let unit = try makeUnit()
        unit.synthesizeSpeechRequest(try request("A long sentence.", on: unit))
        _ = take(unit, frames: 100)

        unit.cancelSpeechRequest()
        XCTAssertEqual(engine.stopped, 1)
        // With nothing left to play, the block ends the request with a silent slice.
        let after = render(unit)
        XCTAssertTrue(after.complete)
        XCTAssertTrue(after.samples.allSatisfy { $0 == 0 })
        XCTAssertTrue(wait { engine.calls.count == 1 }, "the engine must not run to the end of its script")
        XCTAssertLessThanOrEqual(engine.calls.first ?? .max, 6)
        XCTAssertNil(WarmVoiceCache.shared.cachedKey, "an interrupted engine is not kept")
    }

    func testANewRequestEndsThePreviousOne() throws {
        let first = ToneEngine()
        first.chunks = Array(repeating: 2400, count: 100)
        first.pause = 0.02
        let second = ToneEngine()
        second.amplitude = 0.25
        use([first, second])
        let unit = try makeUnit()
        unit.synthesizeSpeechRequest(try request("First.", on: unit))
        _ = take(unit, frames: 100)

        unit.synthesizeSpeechRequest(try request("Second.", on: unit))
        XCTAssertEqual(first.stopped, 1)
        let (rest, _) = drain(unit)
        XCTAssertFalse(rest.contains { abs($0 - 0.5) < 0.01 }, "none of the replaced request's tone remains")
        XCTAssertEqual(Double(rest.filter { $0 != 0 }.count), 4800 * Self.rate / 24000, accuracy: 16)
        XCTAssertEqual(created, 2)
    }

    func testReleasingTheUnitStopsItsEngine() throws {
        let engine = ToneEngine()
        engine.chunks = Array(repeating: 2400, count: 200)
        engine.pause = 0.02
        use([engine])
        weak var released: VoiceGardenAudioUnit?
        do {
            let unit = try makeUnit()
            released = unit
            unit.synthesizeSpeechRequest(try request("Long.", on: unit))
            _ = take(unit, frames: 100)
        }
        XCTAssertTrue(wait { released == nil && engine.stopped == 1 },
                      "releasing the unit must stop its engine")
    }

    // MARK: Warm engine

    func testAFinishedEngineStaysWarmForTheNextRequest() throws {
        let engine = ToneEngine()
        use([engine])
        let unit = try makeUnit()
        unit.synthesizeSpeechRequest(try request("One.", on: unit))
        drain(unit)
        XCTAssertEqual(created, 1)
        XCTAssertNotNil(WarmVoiceCache.shared.cachedKey)

        unit.synthesizeSpeechRequest(try request("Two.", on: unit))
        drain(unit)
        XCTAssertEqual(created, 1, "the second request must reuse the engine")
        XCTAssertEqual(engine.calls, [1, 1])
    }

    func testAWarmEngineIsReleasedWhenIdleOrEvicted() throws {
        use([ToneEngine()])
        let unit = try makeUnit()
        WarmVoiceCache.shared.idleLimit = 0.05
        unit.synthesizeSpeechRequest(try request("One.", on: unit))
        drain(unit)
        XCTAssertNotNil(warm)
        XCTAssertTrue(wait { self.warm == nil }, "the idle engine should be released after the quiet period")

        unit.synthesizeSpeechRequest(try request("Two.", on: unit))
        drain(unit)
        XCTAssertEqual(created, 2)
        XCTAssertNotNil(warm)
        WarmVoiceCache.shared.evict()
        XCTAssertTrue(wait { self.warm == nil })
    }

    func testADifferentVoiceReleasesTheWarmEngine() throws {
        use([ToneEngine(), ToneEngine()])
        let unit = try makeUnit()
        let other = Voice(engine: "phonon", model: "another-model", voice: "default",
                          name: "Other streaming test", languages: ["en-US"], cloneID: UUID())
        let otherClone = SavedClone(id: other.cloneID!, engine: other.engine, name: other.name, language: "en-US")
        VoiceGardenStorage.saveClone(otherClone)
        VoiceGardenStorage.register(other)
        defer { VoiceGardenStorage.unregister(voice: other); VoiceGardenStorage.removeClone(otherClone) }
        unit.synthesizeSpeechRequest(try request("One.", on: unit))
        drain(unit)
        // Only the cache holds the first voice's engine now.
        weak let firstReference = warm
        XCTAssertNotNil(firstReference, "the finished engine stays warm")

        unit.synthesizeSpeechRequest(try request("Two.", on: unit, voice: other))
        drain(unit)
        XCTAssertEqual(created, 2)
        XCTAssertTrue(wait { firstReference == nil }, "one voice's model must not stay loaded beside another's")
    }

    // MARK: Engines without streaming

    func testAnEngineWithoutStreamingGetsTheRunInSentences() throws {
        let engine = ToneEngine()
        engine.streams = false
        engine.deliversAudio = false
        engine.pause = 0.15
        use([engine])
        let unit = try makeUnit()
        let text = (1...6).map { "Sentence number \($0) says something here." }.joined(separator: " ")
        unit.synthesizeSpeechRequest(try request(text, on: unit))
        // The handler returned with the first piece's audio while later pieces were still to come.
        XCTAssertEqual(engine.calls.count, 1)
        let (all, _) = drain(unit)
        XCTAssertEqual(engine.texts.joined(), text, "the pieces rebuild the run without gaps")
        XCTAssertGreaterThan(engine.texts.count, 1)
        XCTAssertLessThanOrEqual(engine.texts[0].utf16.count, TextPieces.firstLength)
        XCTAssertTrue(engine.texts.dropFirst().allSatisfy { $0.utf16.count <= TextPieces.maximumLength })
        XCTAssertEqual(Double(all.count), Double(engine.texts.count) * 4800 * Self.rate / 24000, accuracy: 16)
    }

    func testMarkersOfPiecesLandOnTheirOwnWords() throws {
        let engine = ToneEngine()
        engine.streams = false
        engine.deliversAudio = false
        engine.timesWords = true
        use([engine])
        let unit = try makeUnit()
        let text = (1...6).map { "Sentence number \($0) says something here." }.joined(separator: " ")
        let request = try request(text, on: unit)
        let ledger = DeliveryLedger()
        unit.speechSynthesisOutputMetadataBlock = { markers, _ in ledger.deliver(markers) }
        unit.synthesizeSpeechRequest(request)
        drain(unit)

        let ssml = request.ssmlRepresentation as NSString
        // The request finished while the handler waited, so each piece's engine
        // timings replaced the run's estimate.
        XCTAssertEqual(ledger.deliveries.count, engine.texts.count)
        let words = ledger.deliveries.flatMap(\.markers).sorted { $0.byteSampleOffset < $1.byteSampleOffset }.map {
            ssml.substring(with: $0.textRange)
        }
        XCTAssertEqual(words, text.split(separator: " ").map(String.init))
        let offsets = ledger.deliveries.flatMap { $0.markers.map(\.byteSampleOffset) }
        XCTAssertEqual(offsets, offsets.sorted())
        // A piece's markers never describe audio the host had already taken.
        for delivery in ledger.deliveries {
            XCTAssertGreaterThanOrEqual(delivery.markers.map(\.byteSampleOffset).min() ?? 0, delivery.renderedBytes)
        }
    }

    func testARunAtAnotherRateIsHandedOverInPieces() throws {
        // An engine that applies a rate to the finished audio only streams at the
        // default rate, so a run at another rate has to arrive in pieces.
        let engine = ToneEngine()
        engine.streamsOnlyAtDefaultRate = true
        use([engine])
        let unit = try makeUnit()
        let text = (1...6).map { "Sentence number \($0) says something here." }.joined(separator: " ")
        unit.synthesizeSpeechRequest(try request("<prosody rate=\"125%\">\(text)</prosody>", on: unit))
        drain(unit)
        XCTAssertGreaterThan(engine.texts.count, 1, "a run at another rate is handed over in pieces")
        XCTAssertEqual(engine.texts.joined(), text, "the pieces rebuild the run without gaps")
        XCTAssertTrue(engine.texts.dropFirst().allSatisfy { $0.utf16.count <= TextPieces.maximumLength })
    }

    func testARunAtTheDefaultRateIsHandedOverWhole() throws {
        let engine = ToneEngine()
        engine.streamsOnlyAtDefaultRate = true
        use([engine])
        let unit = try makeUnit()
        let text = (1...6).map { "Sentence number \($0) says something here." }.joined(separator: " ")
        unit.synthesizeSpeechRequest(try request(text, on: unit))
        drain(unit)
        XCTAssertEqual(engine.texts, [text])
    }

    func testAnEngineWithStreamingGetsTheRunWhole() throws {
        let engine = ToneEngine()
        engine.pause = 0.01
        use([engine])
        let unit = try makeUnit()
        let text = (1...6).map { "Sentence number \($0) says something here." }.joined(separator: " ")
        unit.synthesizeSpeechRequest(try request(text, on: unit))
        drain(unit)
        XCTAssertEqual(engine.texts, [text])
    }

    // MARK: Markers

    func testMarkersPrecedeTheAudioTheyDescribe() throws {
        let engine = ToneEngine()
        engine.matchesPredictedPace = true
        engine.pause = 0.03
        use([engine])
        let unit = try makeUnit()
        let request = try request("Hello there friend.<break time=\"200ms\"/>And goodbye now.", on: unit)
        let ledger = DeliveryLedger()
        unit.speechSynthesisOutputMetadataBlock = { markers, _ in ledger.deliver(markers) }
        unit.synthesizeSpeechRequest(request)

        var all: [Float] = []
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let slice = render(unit)
            if slice.complete {
                // Leave out the silence that pads the final slice.
                let last = slice.samples.lastIndex { $0 != 0 }.map { $0 + 1 } ?? 0
                all += slice.samples.prefix(last)
                break
            }
            all += slice.samples
            ledger.rendered(all.count)
            if slice.written == 0 { Thread.sleep(forTimeInterval: 0.001) }
        }
        let deliveries = ledger.deliveries
        XCTAssertEqual(deliveries.count, 2, "one delivery per run; the pace matched, so none needed replacing")
        let words = { (markers: [AVSpeechSynthesisMarker]) in
            markers.sorted { $0.byteSampleOffset < $1.byteSampleOffset }.map {
                (request.ssmlRepresentation as NSString).substring(with: $0.textRange)
                    .trimmingCharacters(in: .punctuationCharacters)
            }
        }
        XCTAssertEqual(words(try XCTUnwrap(deliveries.first).markers), ["Hello", "there", "friend"])
        XCTAssertEqual(words(try XCTUnwrap(deliveries.last).markers), ["And", "goodbye", "now"])
        // Markers never describe audio the host has already received.
        for delivery in deliveries {
            let offsets = delivery.markers.map(\.byteSampleOffset)
            XCTAssertTrue(offsets.allSatisfy { $0.isMultiple(of: 4) })
            XCTAssertEqual(offsets, offsets.sorted())
            XCTAssertGreaterThanOrEqual(offsets.min() ?? 0, delivery.renderedBytes)
        }
        XCTAssertEqual(deliveries.first?.markers.map(\.byteSampleOffset).min(), 0)
        // The second run starts after the first run's speech and a 200 ms pause. The
        // engine speaks 17 then 14 characters at 18 a second.
        func speech(_ characters: Int) -> Double {
            Double(Int(Double(characters) / 18 * 24000)) * Self.rate / 24000
        }
        let pause = 4410.0
        XCTAssertEqual(Double(deliveries.last?.markers.map(\.byteSampleOffset).min() ?? 0),
                       (speech(17) + pause) * 4, accuracy: 512)
        XCTAssertEqual(Double(all.count), speech(17) + pause + speech(14), accuracy: 4)
    }

    // MARK: Helpers

    /// Each request takes the next engine, creating a fresh one once they run out.
    /// Nothing here keeps a handed-out engine alive.
    private func use(_ engines: [ToneEngine]) {
        pending = engines
        VoiceGardenAudioUnit.makeEngine = { [self] _, _ in
            created += 1
            let engine = pending.isEmpty ? ToneEngine() : pending.removeFirst()
            warm = engine
            return engine
        }
    }

    private func makeUnit() throws -> VoiceGardenAudioUnit {
        func fourCC(_ value: String) -> UInt32 {
            value.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
        }
        let unit = try VoiceGardenAudioUnitFactory().createAudioUnit(with: .init(
            componentType: fourCC("ausp"), componentSubType: fourCC("vgdn"),
            componentManufacturer: fourCC("Vgdn"), componentFlags: 0, componentFlagsMask: 0))
        return try XCTUnwrap(unit as? VoiceGardenAudioUnit)
    }

    private func request(_ ssml: String, on unit: VoiceGardenAudioUnit,
                         voice: Voice? = nil) throws -> AVSpeechSynthesisProviderRequest {
        let identifier = VoiceGardenStorage.voicePrefix + (voice ?? self.voice!).id
        let provider = try XCTUnwrap(unit.speechVoices.first { $0.identifier == identifier })
        return AVSpeechSynthesisProviderRequest(ssmlRepresentation: "<speak>\(ssml)</speak>", voice: provider)
    }

    private struct Slice {
        var status: OSStatus
        var complete: Bool
        var silent: Bool
        var written: Int
        var samples: [Float]
    }

    /// Renders one slice. `samples` holds the frames the block reported as written.
    private func render(_ unit: VoiceGardenAudioUnit, frames: UInt32 = 512) -> Slice {
        var samples = [Float](repeating: 1, count: Int(frames))
        var flags: AudioUnitRenderActionFlags = []
        var timestamp = AudioTimeStamp()
        var written = 0
        let status = samples.withUnsafeMutableBufferPointer { buffer in
            var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: frames * 4, mData: buffer.baseAddress))
            let status = unit.internalRenderBlock(&flags, &timestamp, frames, 0, &buffers, nil, nil)
            written = Int(buffers.mBuffers.mDataByteSize) / MemoryLayout<Float>.size
            return status
        }
        return Slice(status: status, complete: flags.contains(.offlineUnitRenderAction_Complete),
                     silent: flags.contains(.unitRenderAction_OutputIsSilence), written: written,
                     samples: Array(samples[..<written]))
    }

    /// Renders until the request completes. `starved` counts the renders that found
    /// no audio while the request was still running. The silence that pads the final
    /// slice is left out.
    @discardableResult
    private func drain(_ unit: VoiceGardenAudioUnit) -> (samples: [Float], starved: Int) {
        var all: [Float] = []
        var starved = 0
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let slice = render(unit)
            XCTAssertEqual(slice.status, noErr)
            if slice.complete {
                let last = slice.samples.lastIndex { $0 != 0 }.map { $0 + 1 } ?? 0
                return (all + slice.samples.prefix(last), starved)
            }
            all += slice.samples
            if slice.written == 0 {
                starved += 1
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        XCTFail("The request did not complete")
        return (all, starved)
    }

    /// Renders until the host has taken `frames` frames, without ending the request.
    private func take(_ unit: VoiceGardenAudioUnit, frames: Int) -> [Float] {
        var all: [Float] = []
        let deadline = Date().addingTimeInterval(20)
        while all.count < frames && Date() < deadline {
            let slice = render(unit)
            XCTAssertFalse(slice.complete)
            all += slice.samples
            if slice.written == 0 { Thread.sleep(forTimeInterval: 0.002) }
        }
        XCTAssertGreaterThanOrEqual(all.count, frames)
        return all
    }

    @discardableResult
    private func wait(_ seconds: TimeInterval = 10, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return condition()
    }
}

final class TextPiecesTests: XCTestCase {
    private func text(_ string: String, first: Int, rest: Int) -> [String] {
        TextPieces.firstLength = first
        TextPieces.maximumLength = rest
        defer { TextPieces.firstLength = 160; TextPieces.maximumLength = 400 }
        return TextPieces.ranges(of: string).map { (string as NSString).substring(with: $0) }
    }

    func testPiecesCoverTheWholeTextWithoutGaps() {
        let string = "One sentence. Another one! Is it? Yes.  " + String(repeating: "word ", count: 200)
        let ranges = TextPieces.ranges(of: string)
        XCTAssertEqual(ranges.first?.location, 0)
        XCTAssertEqual(NSMaxRange(ranges.last ?? NSRange(location: 0, length: 0)), (string as NSString).length)
        for (piece, next) in zip(ranges, ranges.dropFirst()) { XCTAssertEqual(NSMaxRange(piece), next.location) }
    }

    func testPiecesEndWhereASentenceBegins() {
        XCTAssertEqual(text("One sentence. Another one! Is it? Yes.", first: 14, rest: 14),
                       ["One sentence. ", "Another one! ", "Is it? Yes."])
    }

    func testTheFirstPieceIsShortAndTheRestFollowSentences() {
        XCTAssertEqual(text("ab cd. ef gh. ij kl.", first: 7, rest: 100), ["ab cd. ", "ef gh. ij kl."])
    }

    func testASentencePastTheLimitIsCutAtWords() {
        XCTAssertEqual(text("aaa bbb ccc ddd eee", first: 10, rest: 10), ["aaa bbb ", "ccc ddd ", "eee"])
        XCTAssertEqual(text("abcdefgh ijkl mnop", first: 4, rest: 100), ["abcdefgh ", "ijkl mnop"])
    }

    func testTheFirstPieceIsSizedByTheVoicesPace() {
        // A voice speaking 16 characters a second holds about a second and a half in
        // the first piece, so the speech starts at once.
        XCTAssertEqual(TextPieces.firstCharacters(pace: 16), 24)
        XCTAssertEqual(TextPieces.firstCharacters(pace: 100), 150)
        XCTAssertEqual(TextPieces.firstCharacters(pace: 400), TextPieces.firstLength)
        XCTAssertEqual(TextPieces.firstCharacters(pace: 0), TextPieces.firstLength)
    }

    func testALaterPieceIsSizedByTheEnginesSpeed() {
        // An engine as fast as real time gets three seconds of speech per piece.
        XCTAssertEqual(TextPieces.characters(pace: 16, synthesisSeconds: 1, spokenSeconds: 1), 48)
        // An engine ten times faster gets the most a piece may hold.
        XCTAssertEqual(TextPieces.characters(pace: 16, synthesisSeconds: 1, spokenSeconds: 10), TextPieces.maximumLength)
        // An engine three times slower than real time gets a short piece, so the host
        // still has audio well inside its ten seconds.
        XCTAssertEqual(TextPieces.characters(pace: 16, synthesisSeconds: 3, spokenSeconds: 1), 24)
        XCTAssertEqual(TextPieces.characters(pace: 0, synthesisSeconds: 1, spokenSeconds: 1), TextPieces.maximumLength)
    }

    func testNothingToCut() {
        XCTAssertTrue(TextPieces.ranges(of: "").isEmpty)
        XCTAssertEqual(text("Short.", first: 160, rest: 400), ["Short."])
    }
}
