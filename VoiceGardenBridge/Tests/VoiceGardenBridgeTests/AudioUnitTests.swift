import XCTest
import AVFAudio
import CoreAudioKit
@testable import VoiceGardenBridge
@testable import VoiceGardenAudioUnit

final class AudioUnitTests: XCTestCase {
    private func makeUnit() throws -> VoiceGardenAudioUnit {
        func fourCC(_ value: String) -> UInt32 {
            value.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
        }
        let factory = VoiceGardenAudioUnitFactory()
        let audioUnit = try factory.createAudioUnit(with: .init(
            componentType: fourCC("ausp"), componentSubType: fourCC("vgdn"),
            componentManufacturer: fourCC("Vgdn"), componentFlags: 0, componentFlagsMask: 0))
        return try XCTUnwrap(audioUnit as? VoiceGardenAudioUnit)
    }

    func testUnknownVoiceCompletesWithSilence() throws {
        let unit = try makeUnit()
        var count: Int?
        unit.speechSynthesisOutputMetadataBlock = { markers, _ in count = markers.count }
        let unknown = AVSpeechSynthesisProviderVoice(name: "Unknown",
            identifier: VoiceGardenStorage.voicePrefix + UUID().uuidString,
            primaryLanguages: ["en-US"], supportedLanguages: ["en-US"])
        unit.synthesizeSpeechRequest(.init(ssmlRepresentation: "<speak>Hello</speak>", voice: unknown))
        XCTAssertEqual(count, 0)
        let result = render(unit, frames: 32)
        XCTAssertEqual(result.status, noErr)
        XCTAssertTrue(result.complete)
        XCTAssertTrue(result.samples.allSatisfy { $0 == 0 })
    }

    func testProviderSSMLUsesSpokenTextAndMapsMarkersBackToTheRequest() throws {
        let request = #"<speak><prosody rate="125%">💡 Caf&#233; &amp; tea.</prosody><break time="100ms"/><sub alias="artificial intelligence">AI</sub></speak>"#
        let plan = try ProviderSpeechRun.parse(request)
        XCTAssertEqual(plan.map(\.text), ["💡 Café & tea.", "artificial intelligence"])
        XCTAssertEqual(plan.map(\.pauseAfterMs), [100, 0])
        XCTAssertEqual(plan.map(\.options.rate), [1.25, 1])
        let originalWords = try XCTUnwrap(plan.first)
        let substitutedWords = try XCTUnwrap(plan.dropFirst().first)

        let cafe = (originalWords.text as NSString).range(of: "Café")
        let cafeMarkers = originalWords.requestMarkers([.init(range: cafe, start: 0)])
        XCTAssertEqual(cafeMarkers.map { (request as NSString).substring(with: $0.range) }, ["Caf&#233;"])

        let alias = substitutedWords.text as NSString
        let aliasMarkers = substitutedWords.requestMarkers([
            .init(range: alias.range(of: "artificial"), start: 0),
            .init(range: alias.range(of: "intelligence"), start: 0.5)
        ])
        XCTAssertEqual(aliasMarkers.map { (request as NSString).substring(with: $0.range) }, ["AI"])
    }

    func testEnglishUSAliasPreservesTheNativeRegistration() throws {
        let voice = Voice(engine: "sherpaonnx", model: "mms_ace", voice: "0",
                          name: "Acehnese test", languages: ["ace"], cloneID: UUID())
        VoiceGardenStorage.register(voice)
        defer { VoiceGardenStorage.unregister(voice: voice) }

        let unit = try makeUnit()
        let identifier = VoiceGardenStorage.voicePrefix + voice.id
        let native = try XCTUnwrap(unit.speechVoices.first { $0.identifier == identifier })
        XCTAssertEqual(native.primaryLanguages, ["ace"])
        XCTAssertFalse(unit.speechVoices.contains { $0.identifier == identifier + ".compat-en-US" })

        VoiceGardenStorage.setEnglishUSAlias(true, for: voice.id)
        VoiceGardenStorage.register(voice.renamed(to: "Renamed test"))
        let registration = try XCTUnwrap(VoiceGardenStorage.registrations.first { $0.id == voice.id })
        let alias = try XCTUnwrap(unit.speechVoices.first { $0.identifier == registration.englishUSAliasIdentifier })
        XCTAssertEqual(alias.name, "VoiceGarden Renamed test (en-US compatibility)")
        XCTAssertEqual(alias.primaryLanguages, ["en-US"])
        XCTAssertEqual(alias.supportedLanguages, ["en-US"])
        XCTAssertTrue(registration.matchesSystemIdentifier(alias.identifier))
        XCTAssertTrue(registration.matchesSystemIdentifier("org.voicegarden.mac.AudioUnit." + alias.identifier))
        XCTAssertEqual(registration.voice.languages, ["ace"])

        VoiceGardenStorage.setEnglishUSAlias(false, for: voice.id)
        XCTAssertFalse(unit.speechVoices.contains { $0.identifier == alias.identifier })
        XCTAssertTrue(unit.speechVoices.contains { $0.identifier == identifier })
    }

    func testRegisteredSherpaRendersAndReportsByteOffsets() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let model = environment["VOICEGARDEN_TEST_MODEL"], environment["VOICEGARDEN_DATA_DIR"] != nil else {
            throw XCTSkip("Configure an isolated data directory and a live model first.")
        }
        let entry = try XCTUnwrap(VoiceGardenRuntime.models().first { $0.id == model && $0.engine == "sherpaonnx" })
        if !entry.installed {
            try VoiceGardenRuntime.install(entry, progress: { _, _ in }, cancelled: { false })
        }
        let stock = try XCTUnwrap(VoiceGardenRuntime.installedVoices(for: entry).first)
        XCTAssertTrue(stock.name.contains(entry.displayName))
        let voice = Voice(engine: stock.engine, model: stock.model, voice: stock.voice,
                          name: stock.name, languages: stock.languages, cloneID: UUID())
        // Use a unique registration so the test leaves existing system voices alone.
        let clone = SavedClone(id: try XCTUnwrap(voice.cloneID), engine: voice.engine,
                               name: voice.name, language: voice.languageTags[0])
        VoiceGardenStorage.saveClone(clone)
        VoiceGardenStorage.register(voice)
        defer { VoiceGardenStorage.removeClone(clone); VoiceGardenStorage.unregister(voice: voice) }
        let unit = try makeUnit()
        let registered = try XCTUnwrap(unit.speechVoices.first { $0.identifier == VoiceGardenStorage.voicePrefix + voice.id })
        XCTAssertEqual(registered.name, "VoiceGarden \(stock.name)")
        // A host merges deliveries: a marker about the same words replaces the earlier one.
        let markers = MarkerLedger()
        unit.speechSynthesisOutputMetadataBlock = { received, _ in markers.merge(received) }
        let request = #"<speak><prosody rate="100%">Hello, this is</prosody><break time="100ms"/><prosody rate="85%">a live test.</prosody></speak>"#
        unit.synthesizeSpeechRequest(.init(ssmlRepresentation: request, voice: registered))
        // Synthesis runs off the request thread, so the host renders while it works.
        var peak: Float = 0
        var complete = false
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            let result = render(unit, frames: 1024)
            XCTAssertEqual(result.status, noErr)
            peak = max(peak, result.samples.map(abs).max() ?? 0)
            if result.complete {
                complete = true
                break
            }
            if result.written == 0 { Thread.sleep(forTimeInterval: 0.002) }
        }
        XCTAssertTrue(complete)
        let spokenWords = markers.words.sorted { $0.byteSampleOffset < $1.byteSampleOffset }.map {
            (request as NSString).substring(with: $0.textRange).trimmingCharacters(in: .punctuationCharacters)
        }
        XCTAssertEqual(spokenWords, ["Hello", "this", "is", "a", "live", "test"])
        XCTAssertTrue(markers.words.allSatisfy { $0.byteSampleOffset.isMultiple(of: 4) && $0.textRange.length > 0 })
        XCTAssertGreaterThan(peak, 0.05)
        unit.cancelSpeechRequest()
        XCTAssertTrue(render(unit, frames: 32).complete)
    }

    /// Renders one slice. `samples` holds the frames the block reported as written.
    private func render(_ unit: VoiceGardenAudioUnit, frames: UInt32)
        -> (status: OSStatus, complete: Bool, written: Int, samples: [Float]) {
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
        return (status, flags.contains(.offlineUnitRenderAction_Complete), written, Array(samples[..<written]))
    }
}

/// Collects marker deliveries the way a host does: a later marker about the same
/// words replaces the one it supersedes.
private final class MarkerLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [AVSpeechSynthesisMarker] = []

    var words: [AVSpeechSynthesisMarker] { lock.withLock { stored } }

    func merge(_ markers: [AVSpeechSynthesisMarker]) {
        lock.withLock {
            for marker in markers {
                stored.removeAll { $0.textRange == marker.textRange }
                stored.append(marker)
            }
        }
    }
}
