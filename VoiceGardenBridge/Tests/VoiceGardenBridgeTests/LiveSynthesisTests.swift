import XCTest
import VoiceGardenBridgeC
@testable import VoiceGardenBridge

/// Live end-to-end scratch verification against a real piper voice
/// (NOT for commit — model path is machine-local).
final class LiveSynthesisTests: XCTestCase {
    static let model = NSHomeDirectory() + "/.rust-tts-wrapper/floravox/en_US-amy-medium/en_US-amy-medium.onnx"

    func testSampleRateAndPlainSynthesis() throws {
        let engine = VoiceGardenEngine(modelPath: Self.model)
        XCTAssertNotNil(engine, "engine failed to open amy model")
        let sr = engine!.sampleRate
        XCTAssertTrue(sr == 22050 || sr == 24000, "unexpected sample rate: \(sr)")

        var sampleTotal = 0
        var peaks: [Float] = []
        let rc = engine!.synthesize(
            input: "Hello from Voice Garden. This is a live bridge test.",
            isSSML: false,
            audioHandler: { samples in
                sampleTotal += samples.count
                if let m = samples.map({ abs($0) }).max() { peaks.append(m) }
            },
            markerHandler: { _ in }
        )
        XCTAssertEqual(rc, 0, "synthesize returned \(rc)")
        XCTAssertGreaterThan(sampleTotal, sr, "expected > 1s of audio, got \(sampleTotal) samples")
        XCTAssertGreaterThan(peaks.max() ?? 0, 0.1, "audio is silent (peak \(peaks.max() ?? -1))")
        XCTAssertEqual(sr, engine!.sampleRate) // accessor consistency
        print("plain: \(sampleTotal) samples @ \(sr) Hz, peak \(String(format: "%.3f", peaks.max() ?? 0))")
    }

    func testSSMLAndMarkers() throws {
        let engine = VoiceGardenEngine(modelPath: Self.model)
        XCTAssertNotNil(engine)

        let ssml = "<speak>Hello <break time=\"250ms\"/> world. The time is <say-as interpret-as=\"time\">2:30 PM</say-as>.</speak>"
        var markers: [VoiceGardenWordMarker] = []
        var total = 0
        let rc = engine!.synthesize(
            input: ssml,
            isSSML: true,
            audioHandler: { samples in total += samples.count },
            markerHandler: { markers.append($0) }
        )
        XCTAssertEqual(rc, 0)
        XCTAssertGreaterThan(total, 0)
        XCTAssertGreaterThanOrEqual(markers.count, 3, "expected word markers, got \(markers.count)")

        // markers must be ordered and inside the audio duration
        let duration = Double(total) / Double(engine!.sampleRate)
        for i in 1..<markers.count {
            XCTAssertLessThanOrEqual(markers[i - 1].start_time_seconds, markers[i].start_time_seconds, "markers out of order")
        }
        if let last = markers.last {
            XCTAssertLessThan(last.start_time_seconds + last.duration_seconds, duration + 0.5, "marker beyond audio end")
        }
        print("ssml: \(total) samples, \(markers.count) markers, duration \(String(format: "%.2f", duration))s")
        for m in markers.prefix(5) {
            print("  marker '\(String(describing: m))'")
        }
    }

    func testRateAndVolumeOptions() throws {
        let engine = VoiceGardenEngine(modelPath: Self.model)
        XCTAssertNotNil(engine)
        func len(_ rate: Float, _ vol: Float) -> Int {
            var n = 0
            _ = engine!.synthesize(
                input: "The quick brown fox jumps over the lazy dog.",
                isSSML: false,
                options: VoiceGardenSynthesisOptions(rate: rate, pitch: 1.0, volume: vol),
                audioHandler: { s in n += s.count },
                markerHandler: { _ in }
            )
            return n
        }
        let normal = len(1.0, 1.0)
        let fast = len(2.0, 1.0)
        XCTAssertLessThan(fast, normal, "rate 2.0 should shorten output: normal \(normal), fast \(fast)")
        print("rate check: normal \(normal) samples, fast \(fast) samples")
    }
}
