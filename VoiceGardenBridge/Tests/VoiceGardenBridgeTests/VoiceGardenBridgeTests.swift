import XCTest
import VoiceGardenBridgeC
@testable import VoiceGardenBridge

final class VoiceGardenBridgeTests: XCTestCase {
    func testInvalidModelPathReturnsNil() {
        let engine = VoiceGardenEngine(modelPath: "/nonexistent/model.onnx")
        XCTAssertNil(engine)
    }

    func testSynthesisOptionsDefault() {
        let opts = VoiceGardenSynthesisOptions(rate: 1.0, pitch: 1.0, volume: 1.0)
        XCTAssertEqual(opts.rate, 1.0)
        XCTAssertEqual(opts.pitch, 1.0)
        XCTAssertEqual(opts.volume, 1.0)
    }
}
