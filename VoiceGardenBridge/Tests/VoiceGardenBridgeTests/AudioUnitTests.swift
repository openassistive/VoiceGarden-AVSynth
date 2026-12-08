import XCTest
import AVFAudio
import CoreAudioKit
import VoiceGardenBridge
@testable import VoiceGardenAudioUnit

final class AudioUnitTests: XCTestCase {
    private func makeUnit() throws -> VoiceGardenAudioUnit {
        func fourCC(_ value: String) -> UInt32 {
            value.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
        }
        return try VoiceGardenAudioUnit(componentDescription: .init(
            componentType: fourCC("ausp"), componentSubType: fourCC("vgdn"),
            componentManufacturer: fourCC("Vgdn"), componentFlags: 0, componentFlagsMask: 0))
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

    func testRegisteredSherpaRendersAndReportsByteOffsets() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let model = environment["VOICEGARDEN_TEST_MODEL"], environment["VOICEGARDEN_DATA_DIR"] != nil else {
            throw XCTSkip("Configure an isolated data directory and a live model first.")
        }
        let entry = try XCTUnwrap(VoiceGardenRuntime.models().first { $0.id == model && $0.engine == "sherpaonnx" })
        if !entry.installed {
            try VoiceGardenRuntime.install(entry, progress: { _, _ in }, cancelled: { false })
        }
        let stock = try XCTUnwrap(VoiceGardenRuntime.installedVoices().first { $0.model == model })
        let voice = Voice(engine: stock.engine, model: stock.model, voice: stock.voice,
                          name: "VoiceGarden Test", languages: stock.languages, cloneID: UUID())
        // Register a unique alias without disturbing an existing default voice.
        let clone = SavedClone(id: try XCTUnwrap(voice.cloneID), engine: voice.engine,
                               name: voice.name, language: voice.languageTags[0])
        VoiceGardenStorage.saveClone(clone)
        VoiceGardenStorage.register(voice)
        defer { VoiceGardenStorage.removeClone(clone); VoiceGardenStorage.unregister(voice: voice) }
        let unit = try makeUnit()
        let registered = try XCTUnwrap(unit.speechVoices.first { $0.identifier == VoiceGardenStorage.voicePrefix + voice.id })
        var markers: [AVSpeechSynthesisMarker] = []
        unit.speechSynthesisOutputMetadataBlock = { received, _ in markers = received }
        unit.synthesizeSpeechRequest(.init(ssmlRepresentation: "<speak>Hello, this is a live test.</speak>", voice: registered))
        XCTAssertFalse(markers.isEmpty)
        XCTAssertTrue(markers.allSatisfy { $0.byteSampleOffset.isMultiple(of: 4) && $0.textRange.length > 0 })
        var peak: Float = 0
        var complete = false
        for _ in 0..<128 {
            let result = render(unit, frames: 1024)
            XCTAssertEqual(result.status, noErr)
            peak = max(peak, result.samples.map(abs).max() ?? 0)
            if result.complete { complete = true; break }
        }
        XCTAssertTrue(complete)
        XCTAssertGreaterThan(peak, 0.05)
        unit.cancelSpeechRequest()
        XCTAssertTrue(render(unit, frames: 32).complete)
    }

    private func render(_ unit: VoiceGardenAudioUnit, frames: UInt32)
        -> (status: OSStatus, complete: Bool, samples: [Float]) {
        var samples = [Float](repeating: 1, count: Int(frames))
        var flags: AudioUnitRenderActionFlags = []
        var timestamp = AudioTimeStamp()
        let status = samples.withUnsafeMutableBufferPointer { samples in
            var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: frames * 4, mData: samples.baseAddress))
            return unit.internalRenderBlock(&flags, &timestamp, frames, 0, &buffers, nil, nil)
        }
        return (status, flags.contains(.offlineUnitRenderAction_Complete), samples)
    }
}
