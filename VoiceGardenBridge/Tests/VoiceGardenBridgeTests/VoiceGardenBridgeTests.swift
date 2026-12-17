import AVFAudio
import XCTest
@testable import VoiceGardenBridge

final class VoiceGardenBridgeTests: XCTestCase {
    func testRuntimeDiscoversEnginesAndCloners() throws {
        let setups = try VoiceGardenRuntime.engineSetups()
        let ids = Set(setups.map(\.id))
        XCTAssertTrue(["avsynth", "edge", "azure", "qwen", "sherpaonnx", "qwen3-local",
                       "omnivoice-local", "pocket"].allSatisfy(ids.contains))
        XCTAssertFalse(ids.contains("floravox"))
        XCTAssertEqual(Set(try VoiceCloning.engines()), ["azure", "google", "elevenlabs", "qwen", "qwen3-local"])
        let google = try XCTUnwrap(setups.first { $0.id == "google" })
        XCTAssertFalse(google.isConfigured([:]))
        XCTAssertTrue(google.isConfigured(["apiKey": "test-key"]))
    }

    func testRegistryCarriesSherpaAndOmniVoiceModels() throws {
        let models = try VoiceGardenRuntime.models()
        XCTAssertEqual(Set(models.map { $0.displayName.lowercased() }).count, models.count)
        XCTAssertGreaterThan(models.filter { $0.engine == "sherpaonnx" }.count, 100)
        XCTAssertTrue(models.contains { $0.engine == "sherpaonnx" && $0.id == "piper-de_DE-thorsten-medium" })
        XCTAssertTrue(models.contains { $0.engine == "omnivoice-local" && $0.supportsReferenceCloning })
        XCTAssertTrue(models.contains { $0.engine == "qwen3-local" && $0.supportsReferenceCloning && $0.canInstall })
        XCTAssertEqual(models.filter { $0.engine == "qwen3-local" }.count, 1)
        XCTAssertTrue(models.contains { $0.modelType == "pocket" && $0.engine == "sherpaonnx" && $0.supportsReferenceCloning })
        XCTAssertFalse(models.contains { $0.id == "piper-de_DE-thorsten-medium" && $0.supportsReferenceCloning })
        XCTAssertFalse(models.contains { $0.engine == "floravox" })
    }

    func testVoiceIdentifiersIncludeEngineModelAndSpeaker() {
        let voice = Voice(engine: "sherpaonnx", model: "one", voice: "0", name: "A", languages: ["en_GB"])
        let other = Voice(engine: "sherpaonnx", model: "two", voice: "0", name: "A", languages: ["en-GB"])
        XCTAssertNotEqual(voice.id, other.id)
        XCTAssertEqual(voice.languageTags, ["en-GB"])
        XCTAssertTrue(voice.canRegister)
    }

    func testVoiceLanguageTagsCanonicalizeMMSCodesAndPreserveTheOriginal() {
        let languages = ["FRA_ca", "fr-CA", "epo", "ace", "UND"]
        let voice = Voice(engine: "sherpaonnx", model: "mms", voice: "0", name: "MMS", languages: languages)
        XCTAssertEqual(voice.languageTags, ["fr-CA", "eo", "ace"])
        XCTAssertEqual(voice.languages, languages)
    }

    func testAlanVariantsUseRegistryQualityAndPrecisionWithoutChangingVoiceIdentity() throws {
        let variants = try VoiceGardenRuntime.models().filter { $0.id.hasPrefix("piper-en_GB-alan-") }
        XCTAssertEqual(Set(variants.map(\.displayName)), Set([
            "Alan (Low, FP32)", "Alan (Low, FP16)", "Alan (Low, INT8)",
            "Alan (Medium, FP32)", "Alan (Medium, FP16)", "Alan (Medium, INT8)"
        ]))
        for model in variants {
            let raw = Voice(engine: model.engine, model: model.id, voice: "0",
                            name: "Speaker 0", languages: ["en-GB"])
            let named = model.namedVoice(raw)
            XCTAssertEqual(named.id, raw.id)
            XCTAssertEqual(named.languageTags, ["en-GB"])
            let registered = VoiceGardenStorage.Registration(id: "legacy-alan", voice: named)
            XCTAssertEqual(registered.systemName, "VoiceGarden \(model.displayName)")
            XCTAssertTrue(registered.matchesSystemIdentifier(registered.qualifiedSystemIdentifier))
        }
    }

    func testCloningLanguageFollowsTheMacWithinEngineCapabilities() throws {
        let qwen = try VoiceCloning.languageTags(engine: "qwen3-local")
        XCTAssertEqual(qwen.count, 10)
        XCTAssertEqual(VoiceCloning.languageOptions(supported: qwen, preferred: ["en-GB"]).first, "en-GB")
        XCTAssertEqual(VoiceCloning.languageOptions(supported: qwen, preferred: ["zh-Hans-CN"]).first, "zh-CN")
        XCTAssertFalse(VoiceCloning.languageOptions(supported: ["en"], preferred: ["fr-FR"]).contains("fr-FR"))
        XCTAssertTrue(try VoiceCloning.languageTags(engine: "omnivoice-local").contains("en"))
    }

    func testConsentRequirementsComeFromEachProvider() throws {
        for provider in ["azure", "google"] {
            let request = VoiceCloning.Request(action: "consent", engine: provider, credentials: [:])
            let consent = try XCTUnwrap(VoiceCloning.request(request, as: VoiceCloning.Consent.self))
            XCTAssertFalse(consent.script.isEmpty)
            XCTAssertEqual(consent.locale, "en-US")
            XCTAssertTrue(consent.metadataKeys.contains(provider == "azure" ? "voiceTalentName" : "language_code"))
        }
    }

    func testRecordedReferenceIsReadableFromSharedCloneStorage() throws {
        guard ProcessInfo.processInfo.environment["VOICEGARDEN_DATA_DIR"] != nil else {
            throw XCTSkip("Set an isolated data directory for the shared reference test.")
        }
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let directory = "clones/" + UUID().uuidString
        defer {
            try? FileManager.default.removeItem(at: wav)
            try? FileManager.default.removeItem(at: VoiceGardenStorage.root.appending(path: directory))
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ]
        do {
            let file = try AVAudioFile(forWriting: wav, settings: settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2_400))
            buffer.frameLength = 2_400
            buffer.floatChannelData?[0].initialize(repeating: 0.1, count: 2_400)
            try file.write(from: buffer)
        }
        let shared = try VoiceGardenStorage.saveReferenceAudio(wav, subdirectory: directory)
        try FileManager.default.removeItem(at: wav)
        let file = try AVAudioFile(forReading: shared)
        XCTAssertEqual(file.length, 2_400)
        XCTAssertEqual(file.fileFormat.sampleRate, 24_000)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
    }

    func testPocketRequiresModelBundle() {
        XCTAssertThrowsError(try VoiceGardenEngine(engine: "pocket"))
    }

    func testStreamedConversionMatchesConvertingOnce() throws {
        let input = (0..<24_000).map { Float(sin(Double($0) / 12)) }
        let stream = try SpeechAudioStream(sampleRate: 24_000, outputRate: 22_050)
        var frames: [Float] = []
        var start = 0
        for size in [100, 2_500, 1, 7_777, 13_622] {
            frames += try stream.convert(Array(input[start..<(start + size)]), endOfStream: false).floats
            start += size
        }
        frames += (try stream.finish())?.floats ?? []
        let once = try SpeechAudio(samples: input, sampleRate: 24_000, markers: [])
            .pcmBuffer(sampleRate: 22_050).floats
        XCTAssertLessThanOrEqual(abs(frames.count - once.count), 4)
        XCTAssertGreaterThan(frames.count, 22_000)
        // Same waveform, apart from the edges.
        for index in 200..<(min(frames.count, once.count) - 200) {
            XCTAssertLessThan(abs(frames[index] - once[index]), 0.02, "sample \(index)")
        }
    }

    func testStreamAtTheOutputRateCopiesEachChunk() throws {
        let stream = try SpeechAudioStream(sampleRate: 22_050, outputRate: 22_050)
        var frames: [Float] = []
        let chunks: [[Float]] = [[0.25, -0.5], [1], [0, 0, 0.125]]
        for chunk in chunks {
            frames += try stream.convert(chunk, endOfStream: false).floats
        }
        XCTAssertEqual(frames, [0.25, -0.5, 1, 0, 0, 0.125])
        XCTAssertNil(try stream.finish())
    }

    func testMarkersMoveWithTheirText() {
        let audio = SpeechAudio(samples: [0, 0, 0, 0, 0, 0], sampleRate: 1, markers: [
            .init(range: NSRange(location: 0, length: 3), start: 0),
            .init(range: NSRange(location: 4, length: 2), start: 1.5)
        ])
        let moved = audio.markers(offsetBy: 20)
        XCTAssertEqual(moved.map(\.range), [NSRange(location: 20, length: 3), NSRange(location: 24, length: 2)])
        XCTAssertEqual(moved.map(\.start), [0, 1.5])
    }

    func testEstimatedMarkersFollowTheWordsInOrder() {
        let markers = SpeechAudio.estimatedMarkers("Hello there friend.", duration: 1)
        XCTAssertEqual(markers.map { ("Hello there friend." as NSString).substring(with: $0.range) },
                       ["Hello", "there", "friend."])
        XCTAssertEqual(markers.map(\.start), markers.map(\.start).sorted())
        XCTAssertLessThan(markers.last?.start ?? 1, 1)
        XCTAssertTrue(SpeechAudio.estimatedMarkers("Anything.", duration: 0).isEmpty)
    }
}

private extension AVAudioPCMBuffer {
    var floats: [Float] {
        guard let channel = floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(frameLength)))
    }
}
