import XCTest
@testable import VoiceGardenBridge

final class AnalyticsTests: XCTestCase {
    private var savedEnabled: Bool = false
    private var savedPrompt: Bool = false
    private var savedID: String?

    override func setUp() {
        super.setUp()
        savedEnabled = Analytics.isEnabled
        savedPrompt = Analytics.promptShown
        savedID = UserDefaults(suiteName: VoiceGardenStorage.appGroup)?.string(forKey: "analytics_id")
    }

    override func tearDown() {
        Analytics.isEnabled = savedEnabled
        Analytics.promptShown = savedPrompt
        if let savedID {
            UserDefaults(suiteName: VoiceGardenStorage.appGroup)?.set(savedID, forKey: "analytics_id")
        }
        // Clear anything the tests queued.
        _ = Analytics.readQueue()
        super.tearDown()
    }

    func testAnalyticsAreOffUntilTheUserSaysYes() {
        Analytics.isEnabled = false
        XCTAssertFalse(Analytics.isEnabled)
        Analytics.track("app_launch", ["enabled_count": .number(1)])
        XCTAssertTrue(Analytics.readQueue().isEmpty, "nothing is queued while it is off")
    }

    func testTheAnonymousIDIsStableAndLocal() {
        Analytics.isEnabled = true
        let first = Analytics.distinctId
        XCTAssertEqual(first, Analytics.distinctId)
        XCTAssertFalse(first.isEmpty)
        XCTAssertFalse(first.contains("-"), "the identifier is a plain random string")
    }

    func testEventsTravelThroughTheQueueForTheAppToSend() {
        Analytics.isEnabled = true
        Analytics.queue("speech_requests", ["requests": .number(3), "engine_phonon_requests": .number(3)])
        let queued = Analytics.readQueue()
        XCTAssertEqual(queued.count, 1)
        XCTAssertEqual(queued.first?.name, "speech_requests")
        XCTAssertEqual(queued.first?.properties["requests"], .number(3))
        XCTAssertTrue(Analytics.readQueue().isEmpty, "the queue is cleared once it is read")
    }

    func testTheEventCarriesNoVoiceNames() {
        Analytics.isEnabled = true
        let voice = Voice(engine: "phonon", model: "phonon-31m-en", voice: "default",
                          name: "Phonon 31m (English)", languages: ["en-US"], cloneID: UUID())
        Analytics.queue("speech_requests", ["voices": .number(Double(voice.name.count))])
        let line = Analytics.readQueue().first
        let json = String(describing: try? JSONEncoder().encode(line))
        XCTAssertFalse(json.contains("phonon-31m-en"))
        XCTAssertFalse(json.contains("Phonon 31m"))
        XCTAssertFalse(json.contains(voice.id))
    }

    func testTheCountsHoldNoVoiceNames() {
        let analytics = SpeechAnalytics()
        analytics.record(engine: "phonon", voice: "org.voicegarden.mac.voice.phonon-31m-en.default",
                         outcome: .completed, firstAudioMilliseconds: 120)
        analytics.record(engine: "phonon", voice: "org.voicegarden.mac.voice.phonon-31m-en.default",
                         outcome: .completed, firstAudioMilliseconds: 60)
        analytics.record(engine: "phonon", voice: "org.voicegarden.mac.voice.other.default",
                         outcome: .failed, firstAudioMilliseconds: nil, failureKind: "NetworkError")
        let counts = analytics.drain()
        let phonon = try? XCTUnwrap(counts["phonon"])
        XCTAssertEqual(phonon?.requests, 3)
        XCTAssertEqual(phonon?.completed, 2)
        XCTAssertEqual(phonon?.failed, 1)
        XCTAssertEqual(phonon?.voices.count, 2, "two different voices")
        XCTAssertEqual(phonon?.failures["NetworkError"], 1)
        XCTAssertTrue(analytics.drain().isEmpty, "the counts are cleared once drained")
    }

    func testTheEventCountsTheRequestsAndTheTimes() {
        let analytics = SpeechAnalytics()
        for milliseconds in [10, 20, 30, 40, 500] {
            analytics.record(engine: "phonon", voice: "a", outcome: .completed,
                             firstAudioMilliseconds: milliseconds)
        }
        analytics.record(engine: "sherpaonnx", voice: "b", outcome: .cancelled, firstAudioMilliseconds: nil)
        let (name, properties) = SpeechAnalytics.event(for: analytics.drain())
        XCTAssertEqual(name, "speech_requests")
        XCTAssertEqual(properties["requests"], .number(6))
        XCTAssertEqual(properties["completed"], .number(5))
        XCTAssertEqual(properties["cancelled"], .number(1))
        XCTAssertEqual(properties["engine_phonon_requests"], .number(5))
        XCTAssertEqual(properties["engine_phonon_voices"], .number(1))
        XCTAssertEqual(properties["engine_phonon_first_audio_p50_ms"], .number(30))
        XCTAssertEqual(properties["engine_phonon_first_audio_p90_ms"], .number(500))
        XCTAssertEqual(properties["engine_sherpaonnx_requests"], .number(1))
    }

    func testTheSummaryIsSentOnlyWhenEnoughIsGathered() {
        let analytics = SpeechAnalytics()
        analytics.flushAfterRequests = 3
        XCTAssertFalse(analytics.shouldFlush())
        analytics.record(engine: "phonon", voice: "a", outcome: .completed, firstAudioMilliseconds: 10)
        XCTAssertFalse(analytics.shouldFlush())
        analytics.record(engine: "phonon", voice: "a", outcome: .completed, firstAudioMilliseconds: 10)
        XCTAssertFalse(analytics.shouldFlush())
        analytics.record(engine: "phonon", voice: "a", outcome: .completed, firstAudioMilliseconds: 10)
        XCTAssertTrue(analytics.shouldFlush())
    }
}
