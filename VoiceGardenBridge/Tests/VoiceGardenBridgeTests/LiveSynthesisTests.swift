import AVFAudio
import XCTest
@testable import VoiceGardenBridge
@testable import VoiceGardenAudioUnit

final class LiveSynthesisTests: XCTestCase {
    func testInstalledPhononEnglishRenders() throws {
        guard ProcessInfo.processInfo.environment["VOICEGARDEN_TEST_PHONON"] == "1",
              ProcessInfo.processInfo.environment["VOICEGARDEN_DATA_DIR"] != nil else {
            throw XCTSkip("Enable the Phonon download smoke test with isolated model storage.")
        }
        let catalog = try VoiceGardenRuntime.models().filter { $0.engine == "phonon" }
        XCTAssertEqual(catalog.filter { $0.id.hasPrefix("phonon-40m-") }.count, 15)
        let model = try XCTUnwrap(catalog.first { $0.id == "phonon-31m-en" })
        if !model.installed {
            try VoiceGardenRuntime.install(model, progress: { _, _ in }, cancelled: { false })
        }
        let voice = try XCTUnwrap(VoiceGardenRuntime.installedVoices(for: model).first)
        XCTAssertTrue(voice.canRegister)
        // Phonon streams only when asked. Without that, a boundary callback makes it
        // buffer the whole utterance first.
        var settings = try VoiceGardenStorage.synthesisSettings(for: voice)
        let buffered = try VoiceGardenEngine(engine: voice.engine, settings: settings)
        XCTAssertFalse(buffered.streamsAudio(rate: 1, pitch: 1))
        settings["streaming"] = "true"
        let engine = try VoiceGardenEngine(engine: voice.engine, settings: settings)
        XCTAssertTrue(engine.streamsAudio(rate: 1, pitch: 1))
        // A rate is applied to the finished audio, so Phonon only streams at the
        // default rate.
        XCTAssertFalse(engine.streamsAudio(rate: 1.25, pitch: 1))
        // The chunks handed over while it works rebuild the complete audio.
        var chunks: [[Float]] = []
        let audio = try engine.synthesize("This is a Phonon voice.", voice: voice.voice) { samples, rate in
            XCTAssertEqual(rate, 24_000)
            chunks.append(samples)
        }
        XCTAssertTrue(audio.samples.contains { abs($0) > 0.01 })
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertEqual(chunks.flatMap { $0 }, audio.samples)
        // The wrapper estimates word timings once the audio is through.
        XCTAssertFalse(audio.markers.isEmpty)
        // The same engine speaks again, as it does when it is kept warm.
        XCTAssertTrue(try engine.synthesize("And once more.", voice: voice.voice).samples.contains { abs($0) > 0.01 })
    }

    // One sentence of about 4,000 characters needs seconds of synthesis, so it only
    // clears the host's ten-second limit if its audio streams.
    func testInstalledPhononStreamsALongSentenceThroughTheProvider() throws {
        guard ProcessInfo.processInfo.environment["VOICEGARDEN_TEST_PHONON"] == "1",
              ProcessInfo.processInfo.environment["VOICEGARDEN_DATA_DIR"] != nil else {
            throw XCTSkip("Enable the Phonon smoke test with isolated model storage.")
        }
        let model = try XCTUnwrap(try VoiceGardenRuntime.models().first { $0.id == "phonon-31m-en" })
        if !model.installed {
            try VoiceGardenRuntime.install(model, progress: { _, _ in }, cancelled: { false })
        }
        let stock = try XCTUnwrap(try VoiceGardenRuntime.installedVoices(for: model).first)
        let voice = Voice(engine: stock.engine, model: stock.model, voice: stock.voice,
                          name: stock.name, languages: stock.languages, cloneID: UUID())
        // A unique registration leaves existing system voices alone. It needs its
        // saved clone, or the request's settings lookup fails.
        let clone = SavedClone(id: voice.cloneID!, engine: voice.engine, name: voice.name,
                               language: voice.languageTags[0])
        let savedEngines = VoiceGardenStorage.enabledEngines
        let savedBudget = VoiceGardenAudioUnit.readyBudget
        VoiceGardenStorage.enabledEngines = savedEngines.union([voice.engine])
        VoiceGardenStorage.saveClone(clone)
        VoiceGardenStorage.register(voice)
        WarmVoiceCache.shared.evict()
        // Measure when audio first arrives, not when the handler returns.
        VoiceGardenAudioUnit.readyBudget = 0
        defer {
            WarmVoiceCache.shared.evict()
            VoiceGardenAudioUnit.readyBudget = savedBudget
            VoiceGardenStorage.unregister(voice: voice)
            VoiceGardenStorage.removeClone(clone)
            VoiceGardenStorage.enabledEngines = savedEngines
        }

        let unit = try VoiceGardenAudioUnit(componentDescription: .init(
            componentType: 0x61757370, componentSubType: 0x7667646e, componentManufacturer: 0x5667646e,
            componentFlags: 0, componentFlagsMask: 0))
        let identifier = VoiceGardenStorage.voicePrefix + voice.id
        let provider = try XCTUnwrap(unit.speechVoices.first { $0.identifier == identifier })
        let text = String(repeating: "the quick brown fox jumps over the lazy dog while the rain falls gently "
            + "on the quiet village green and ", count: 40) + "then everyone went home."
        unit.synthesizeSpeechRequest(.init(ssmlRepresentation: "<speak>\(text)</speak>", voice: provider))

        let frames = 4096
        let output = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        defer { output.deallocate() }
        var flags: AudioUnitRenderActionFlags = []
        var timestamp = AudioTimeStamp()
        var complete = false
        func render() -> Int {
            var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: output))
            flags = []
            XCTAssertEqual(unit.internalRenderBlock(&flags, &timestamp, AVAudioFrameCount(frames), 0, &buffers, nil, nil), noErr)
            if flags.contains(.offlineUnitRenderAction_Complete) { complete = true }
            return Int(buffers.mBuffers.mDataByteSize) / 4
        }
        let began = Date()
        var firstAudio: TimeInterval?
        var delivered = 0
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline && !complete {
            let written = render()
            delivered += written
            if written > 0, firstAudio == nil { firstAudio = Date().timeIntervalSince(began) }
            if written == 0 { Thread.sleep(forTimeInterval: 0.005) }
        }
        XCTAssertTrue(complete)
        print(String(format: "Phonon provider: %d characters, first audio after %.2f s, %.1f s of audio",
                     text.count, firstAudio ?? -1, Double(delivered) / 22_050))
        XCTAssertLessThan(firstAudio ?? .infinity, 5, "first audio must arrive well inside the host's ten-second limit")
        XCTAssertGreaterThan(Double(delivered) / 22_050, 100, "the whole sentence should be spoken")
        unit.cancelSpeechRequest()
    }

    // Use an isolated data directory. The wrapper fetches the model and any
    // required pronunciation bundle using its published registry.
    func testInstallAndSynthesizeSherpa() throws {
        guard let modelID = ProcessInfo.processInfo.environment["VOICEGARDEN_TEST_MODEL"] else {
            throw XCTSkip("Set VOICEGARDEN_TEST_MODEL to run the network-backed model smoke test.")
        }
        let catalog = try VoiceGardenRuntime.models()
        let model = try XCTUnwrap(catalog.first { $0.id == modelID && $0.engine == "sherpaonnx" })
        if !model.installed {
            try VoiceGardenRuntime.install(model, progress: { _, _ in }, cancelled: { false })
        }
        let voice = try XCTUnwrap(VoiceGardenRuntime.installedVoices().first { $0.model == modelID })
        let engine = try VoiceGardenEngine(engine: voice.engine,
                                           settings: VoiceGardenStorage.synthesisSettings(for: voice))
        let started = Date()
        let audio = try engine.synthesize("Hello, this is VoiceGarden.", voice: voice.voice)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertGreaterThan(audio.samples.count, Int(audio.sampleRate / 2))
        XCTAssertGreaterThan(audio.samples.map(abs).max() ?? 0, 0.05)
        XCTAssertFalse(audio.markers.isEmpty)
        XCTAssertGreaterThan(try audio.pcmBuffer(sampleRate: 48_000).frameLength, 0)
        let duration = Double(audio.samples.count) / audio.sampleRate
        print("Sherpa \(modelID): \(audio.samples.count) frames at \(audio.sampleRate) Hz, \(audio.markers.count) markers")
        print(String(format: "Synthesis %.3f s, audio %.3f s, RTF %.3f", elapsed, duration, elapsed / duration))
    }

    func testSherpaPocketClonesFromReference() throws {
        guard ProcessInfo.processInfo.environment["VOICEGARDEN_TEST_CLONING"] == "1",
              let donorModel = ProcessInfo.processInfo.environment["VOICEGARDEN_TEST_MODEL"] else {
            throw XCTSkip("Enable VOICEGARDEN_TEST_CLONING and set a source model for the local cloning smoke test.")
        }
        let catalog = try VoiceGardenRuntime.models()
        let pocket = try XCTUnwrap(catalog.first { $0.id == "kyutai-en-pocket-tts-int8" })
        let donor = try XCTUnwrap(catalog.first { $0.id == donorModel })
        for model in [donor, pocket] where !model.installed {
            try VoiceGardenRuntime.install(model, progress: { _, _ in }, cancelled: { false })
        }
        let source = try VoiceGardenEngine(engine: donor.engine, settings: ["modelId": donor.id])
        let recording = try source.synthesize("Guten Morgen. Dies ist eine kurze Aufnahme zum Testen.", voice: "")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reference = directory.appendingPathComponent("reference.wav")
        let buffer = try recording.pcmBuffer()
        do {
            let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16,
                sampleRate: recording.sampleRate, channels: 1, interleaved: true))
            let file = try AVAudioFile(forWriting: reference, settings: format.settings)
            try file.write(from: buffer)
        }
        let engine = try VoiceGardenEngine(engine: pocket.engine, settings: [
            "modelId": pocket.id, "referenceAudio": reference.path,
        ])
        let cloned = try engine.synthesize("This is a local VoiceGarden clone.", voice: "")
        XCTAssertGreaterThan(cloned.samples.count, Int(cloned.sampleRate / 2))
        XCTAssertGreaterThan(cloned.samples.map(abs).max() ?? 0, 0.05)
    }

    func testDownloadedGGUFClonesWithoutManualFiles() throws {
        guard let engines = ProcessInfo.processInfo.environment["VOICEGARDEN_TEST_GGUF"] else {
            throw XCTSkip("Set VOICEGARDEN_TEST_GGUF to qwen3-local or omnivoice-local for the model download smoke test.")
        }
        let catalog = try VoiceGardenRuntime.models()
        let donor = try XCTUnwrap(catalog.first { $0.id == "piper-en_US-amy-medium" })
        if !donor.installed {
            try VoiceGardenRuntime.install(donor, progress: { _, _ in }, cancelled: { false })
        }
        let phrase = "This is a short reference recording for the VoiceGarden local voice clone."
        let source = try VoiceGardenEngine(engine: donor.engine, settings: ["modelId": donor.id])
        let recording = try source.synthesize(phrase, voice: "")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reference = directory.appendingPathComponent("reference.wav")
        let buffer = try recording.pcmBuffer(sampleRate: 24_000)
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16,
            sampleRate: buffer.format.sampleRate, channels: 1, interleaved: true))
        do {
            let file = try AVAudioFile(forWriting: reference, settings: format.settings)
            try file.write(from: buffer)
        }

        for engine in engines.split(separator: ",").map(String.init) {
            let model = try XCTUnwrap(catalog.first { $0.engine == engine && $0.supportsReferenceCloning })
            if !model.installed {
                var report = -1
                try VoiceGardenRuntime.install(model, progress: { fraction, stage in
                    let percent = Int(fraction * 100)
                    if percent / 10 > report {
                        report = percent / 10
                        print("\(engine) \(stage): \(percent)%")
                        fflush(stdout)
                    }
                }, cancelled: { false })
            }
            XCTAssertTrue(try VoiceGardenRuntime.models().contains { $0.id == model.id && $0.installed })
            var settings = ["modelId": model.id]
            var voice = "en"
            if engine == "qwen3-local" {
                var request = VoiceCloning.Request(action: "enroll", engine: engine, credentials: settings)
                request.name = "VoiceGarden smoke test"
                request.language = "en-US"
                request.source = reference.path
                let outcome = try VoiceCloning.request(request, as: VoiceCloning.Outcome.self)
                voice = try XCTUnwrap(outcome?.handle?.voiceID)
            } else {
                settings["referenceAudio"] = reference.path
                settings["referenceText"] = phrase
            }
            let clonedEngine = try VoiceGardenEngine(engine: engine, settings: settings)
            let audio = try clonedEngine.synthesize("Hello, this is a local clone.", voice: voice)
            XCTAssertGreaterThan(audio.samples.count, Int(audio.sampleRate / 2))
            XCTAssertGreaterThan(audio.samples.map(abs).max() ?? 0, 0.05)
            if engine == "omnivoice-local" {
                try verifyOmniVoiceProvider(model: model.id, reference: reference, transcript: phrase)
            }
        }
    }

    private func verifyOmniVoiceProvider(model: String, reference: URL, transcript: String) throws {
        var clone = SavedClone(engine: "omnivoice-local", name: "OmniVoice system test", language: "en")
        clone.model = model
        clone.transcript = transcript
        let folder = "clones/\(clone.id.uuidString)"
        let copy = try VoiceGardenStorage.saveReferenceAudio(reference, subdirectory: folder)
        clone.referenceAudio = "\(folder)/\(copy.lastPathComponent)"
        VoiceGardenStorage.saveClone(clone)
        defer { VoiceGardenStorage.removeClone(clone) }
        let voice = try XCTUnwrap(clone.voice)
        VoiceGardenStorage.register(voice)
        let description = AudioComponentDescription(componentType: 0x61757370, componentSubType: 0x7667646e,
            componentManufacturer: 0x5667646e, componentFlags: 0, componentFlagsMask: 0)
        let unit = try VoiceGardenAudioUnit(componentDescription: description)
        for text in ["Hello from system speech.", "Here is a second request."] {
            let providerVoice = try XCTUnwrap(unit.speechVoices.first {
                $0.identifier == VoiceGardenStorage.voicePrefix + voice.id
            })
            let finished = expectation(description: "OmniVoice finishes request")
            unit.speechSynthesisOutputMetadataBlock = { output, _ in
                XCTAssertFalse(output.isEmpty)
                finished.fulfill()
            }
            unit.synthesizeSpeechRequest(.init(ssmlRepresentation: "<speak>\(text)</speak>", voice: providerVoice))
            wait(for: [finished], timeout: 60)
            unit.cancelSpeechRequest()
        }
    }

    func testEdgeVoiceListAndWAV() throws {
        guard ProcessInfo.processInfo.environment["VOICEGARDEN_TEST_EDGE"] == "1" else {
            throw XCTSkip("Set VOICEGARDEN_TEST_EDGE=1 to exercise Microsoft's live endpoint.")
        }
        let engine = try VoiceGardenEngine(engine: "edge")
        XCTAssertFalse(try engine.voices(engine: "edge").isEmpty)
        let audio = try engine.synthesize("Hello from VoiceGarden.", voice: "en-US-AriaNeural")
        XCTAssertGreaterThan(audio.samples.count, Int(audio.sampleRate / 2))
        XCTAssertGreaterThan(audio.samples.map(abs).max() ?? 0, 0.05)
    }
}
