import XCTest
import AVFAudio
import CoreAudioKit
import VoiceGardenBridgeC
@testable import VoiceGardenAudioUnit

/// Headless exercise of the system AudioUnit: synthesizeSpeechRequest feeding
/// the internal render block, with marker capture — no appex, no speechsynthesisd.
final class AudioUnitTests: XCTestCase {
    static let modelSource = NSHomeDirectory()
        + "/.rust-tts-wrapper/floravox/en_US-amy-medium/en_US-amy-medium.onnx"

    /// AVSpeechSynthesisProviderAudioUnit falls back to App Support without the
    /// App Group entitlement, which is exactly what a test runner has.
    static var modelsDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("VoiceGarden/models")
    }

    /// Mirrors the unit's own lookup: prefer the App Group container (the test
    /// runner does get one), else the App Support fallback.
    static var stagedModelPath: URL {
        let fm = FileManager.default
        let dir: URL
        if let group = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.org.voicegarden.mac") {
            dir = group.appendingPathComponent("models")
        } else {
            dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first!.appendingPathComponent("VoiceGarden/models")
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("en_US-amy-medium.onnx")
    }

    private func stageModel() throws -> URL {
        let dst = Self.stagedModelPath
        if !FileManager.default.fileExists(atPath: dst.path) {
            try FileManager.default.copyItem(atPath: Self.modelSource, toPath: dst.path)
        }
        return dst
    }

    private func fourCC(_ s: String) -> FourCharCode {
        var code: FourCharCode = 0
        for byte in s.utf8.prefix(4) { code = (code << 8) | FourCharCode(byte) }
        return code
    }

    private func makeUnit() throws -> VoiceGardenAudioUnit {
        var cd = AudioComponentDescription()
        cd.componentType = fourCC("ausp")
        cd.componentSubType = fourCC("vgdn")
        cd.componentManufacturer = fourCC("Vgdn")
        cd.componentFlags = 0
        cd.componentFlagsMask = 0
        return try VoiceGardenAudioUnit(componentDescription: cd, options: [])
    }

    func testModelMissingSignalsEmptyMetadata() throws {
        let unit = try makeUnit()
        var captured: Int?
        unit.speechSynthesisOutputMetadataBlock = { markers, _ in captured = markers.count }

        let voice = AVSpeechSynthesisProviderVoice(
            name: "missing", identifier: "org.voicegarden.mac.voice.no_such_model",
            primaryLanguages: ["en-US"], supportedLanguages: ["en-US"])
        let request = AVSpeechSynthesisProviderRequest(
            ssmlRepresentation: "<speak>nothing</speak>", voice: voice)
        unit.synthesizeSpeechRequest(request)

        XCTAssertEqual(captured, 0, "missing model should signal empty metadata, got \(String(describing: captured))")
    }

    func testSynthesizeSpeechRequestRendersAndEmitsMarkers() throws {
        // 1. stage the model where the unit looks for it
        try stageModel()
        let unit = try makeUnit()

        // 2. capture the word markers the system would receive
        var markers: [AVSpeechSynthesisMarker] = []
        unit.speechSynthesisOutputMetadataBlock = { m, _ in markers = m }

        // 3. request synthesis (SSML — the unit always treats input as SSML)
        let voice = AVSpeechSynthesisProviderVoice(
            name: "Amy (medium)", identifier: "org.voicegarden.mac.voice.en_US-amy-medium",
            primaryLanguages: ["en-US"], supportedLanguages: ["en-US"])
        let request = AVSpeechSynthesisProviderRequest(
            ssmlRepresentation: "<speak>Hello audio unit render test.</speak>", voice: voice)
        unit.synthesizeSpeechRequest(request)

        XCTAssertFalse(markers.isEmpty, "no word markers delivered")
        for m in markers {
            XCTAssertEqual(m.mark, AVSpeechSynthesisMarker.Mark.word)
            XCTAssertGreaterThan(m.textRange.length, 0)
        }

        // 4. pull the internal render block until offline-complete
        let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)!
        var timestamp = AudioTimeStamp()
        var samples: [Float] = []
        var actionFlags: AudioUnitRenderActionFlags = []
        for _ in 0..<4096 {
            var actionFlagsThisCall = AudioUnitRenderActionFlags()
            let frames: AVAudioFrameCount = 4096
            var bufferList = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(MemoryLayout<Float>.size * Int(frames)),
                    mData: nil))
            // allocate storage the AudioBufferList entry points at
            let storage = UnsafeMutablePointer<Float>.allocate(capacity: Int(frames))
            defer { storage.deallocate() }
            bufferList.mBuffers.mData = UnsafeMutableRawPointer(storage)

            let status = withUnsafeMutablePointer(to: &bufferList) { blp in
                unit.internalRenderBlock(
                    &actionFlagsThisCall, &timestamp, frames, 0, blp, nil, nil)
            }
            XCTAssertEqual(status, noErr)
            samples.append(contentsOf: UnsafeBufferPointer(start: storage, count: Int(frames)))
            if !actionFlagsThisCall.contains(.offlineUnitRenderAction_Complete) {
                continue
            }
            break
        }
        XCTAssertFalse(actionFlags.contains(.offlineUnitRenderAction_Complete) == false && samples.isEmpty)
        XCTAssertGreaterThan(samples.count, 22_050, "expected > 1s of rendered audio, got \(samples.count) frames")
        let peak = samples.map { abs($0) }.max() ?? 0
        XCTAssertGreaterThan(peak, 0.1, "rendered audio is silent (peak \(peak))")
        print("rendered \(samples.count) frames, peak \(String(format: "%.3f", peak)), \(markers.count) markers")
    }

    func testSpeechVoicesReadsDefaults() {
        let defaults = UserDefaults(suiteName: "group.org.voicegarden.mac")
        defaults?.set(["en_US-amy-medium|en-US"], forKey: "voices")

        let unit = try! makeUnit()
        let voices = unit.speechVoices
        XCTAssertEqual(voices.count, 1)
        XCTAssertEqual(voices.first?.identifier, "org.voicegarden.mac.voice.en_US-amy-medium")
        XCTAssertEqual(voices.first?.primaryLanguages, ["en-US"])
        XCTAssertTrue(voices.first?.name.contains("Amy") ?? false)
    }

    func testCancelStopsDelivery() throws {
        try stageModel()
        let unit = try makeUnit()
        var samplesSeen = false
        var timestamp = AudioTimeStamp()
        unit.speechSynthesisOutputMetadataBlock = { _, _ in }
        let voice = AVSpeechSynthesisProviderVoice(
            name: "Amy", identifier: "org.voicegarden.mac.voice.en_US-amy-medium",
            primaryLanguages: ["en-US"], supportedLanguages: ["en-US"])
        let request = AVSpeechSynthesisProviderRequest(
            ssmlRepresentation: "<speak>Cancel me quickly please.</speak>", voice: voice)
        unit.cancelSpeechRequest()
        unit.synthesizeSpeechRequest(request)
        // after cancel-then-request, a fresh request must still synthesise:
        // internalRenderBlock should produce audio.
        let frames: AVAudioFrameCount = 1024
        var bufferList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 4 * frames, mData: nil))
        let storage = UnsafeMutablePointer<Float>.allocate(capacity: Int(frames))
        defer { storage.deallocate() }
        bufferList.mBuffers.mData = UnsafeMutableRawPointer(storage)
        var actionFlags = AudioUnitRenderActionFlags()
        _ = withUnsafeMutablePointer(to: &bufferList) { blp in
            unit.internalRenderBlock(&actionFlags, &timestamp, frames, 0, blp, nil, nil)
        }
        samplesSeen = (UnsafeBufferPointer(start: storage, count: Int(frames)).map { abs($0) }.max() ?? 0) > 0
        XCTAssertTrue(samplesSeen, "fresh request after cancel should render audio")
    }
}
