import XCTest
@testable import VoiceGardenBridge

final class QuickStartCatalogTests: XCTestCase {
    /// A model as the catalogue has it.
    private func model(_ id: String, engine: String = "sherpaonnx", language: String = "en",
                        name: String? = nil, quality: String = "medium", size: Double = 60,
                        speakers: Int = 1, installed: Bool = false) -> LocalModel {
        LocalModel(engine: engine, id: id, name: name ?? id, modelType: "piper", quality: quality,
                   numSpeakers: speakers, languages: [.init(code: language, name: "English")],
                   filesizeMb: size, license: "", installed: installed, updateAvailable: false,
                   availability: "ready", missing: nil, reason: nil)
    }

    func testTheLanguageListCountsTheVoicesAndTheFreeOnlineOnes() {
        let models = [model("piper-en_US-amy-medium", name: "Amy"), model("piper-en_US-ryan-medium", name: "Ryan"),
                      model("piper-de_DE-thorsten-medium", language: "de")]
        let online = [Voice(engine: "edge", voice: "en-US-Aria", name: "Aria", languages: ["en-US"])]
        let languages = QuickStartCatalog.languages(models: models, online: online)
        XCTAssertEqual(languages.count, 2)
        let english = languages.first { $0.id == "en" }
        XCTAssertEqual(english?.offlineVoices, 2)
        XCTAssertEqual(english?.hasFreeOnline, true)
        XCTAssertEqual(english?.availability, "2 offline · free online")
        let german = languages.first { $0.id == "de" }
        XCTAssertEqual(german?.offlineVoices, 1)
        XCTAssertEqual(german?.hasFreeOnline, false)
    }

    func testTheShortlistOffersTheBestPiperVoiceFirst() {
        let models = [
            model("piper-en_US-amy-low", name: "Amy", quality: "low", size: 20),
            model("piper-en_US-ryan-medium", name: "Ryan", quality: "medium", size: 60),
            model("piper-en_US-bob-high", name: "Bob", quality: "high", size: 100),
            model("piper-en_US-vctk-medium", name: "Vctk", size: 76, speakers: 109),
        ]
        let language = QuickStartCatalog.languages(models: models, online: []).first { $0.id == "en" }!
        let suggestions = QuickStartCatalog.suggest(language: language, models: models, online: [])
        XCTAssertEqual(suggestions.first?.title, "Ryan")
        XCTAssertEqual(suggestions.first?.note, QuickStartVoice.Note.recommended)
        XCTAssertEqual(suggestions.first?.isOffline, true)
        // A second voice, and not the multi-speaker pack.
        XCTAssertEqual(suggestions.count, 2)
        XCTAssertFalse(suggestions.contains { $0.title == "Vctk" })
    }

    func testTheRuntimeItsOwnModelIsOfferedAsSmallAndQuick() {
        let models = [
            model("piper-en_US-amy-medium", name: "Amy"),
            model("phonon-31m-en", engine: "phonon", name: "Phonon 31m en", size: 65),
        ]
        let language = QuickStartCatalog.languages(models: models, online: []).first { $0.id == "en" }!
        let suggestions = QuickStartCatalog.suggest(language: language, models: models, online: [])
        XCTAssertTrue(suggestions.contains { $0.title == "Phonon 31m en" })
        XCTAssertTrue(suggestions.contains { $0.note == .smallAndFast })
    }

    func testTheOnlineVoicesThatNeedNoKeyAreOffered() {
        let models = [model("piper-en_US-amy-medium", name: "Amy")]
        let online = [
            Voice(engine: "edge", voice: "en-US-Aria", name: "Aria", languages: ["en-US"]),
            Voice(engine: "edge", voice: "en-US-Jenny", name: "Jenny", languages: ["en-US"]),
            Voice(engine: "azure", voice: "en-US-Nancy", name: "Nancy", languages: ["en-US"]),
        ]
        let language = QuickStartCatalog.languages(models: models, online: online).first { $0.id == "en" }!
        let suggestions = QuickStartCatalog.suggest(language: language, models: models, online: online)
        let onlineSuggestions = suggestions.filter { !$0.isOffline }
        XCTAssertEqual(onlineSuggestions.count, 2)
        XCTAssertTrue(onlineSuggestions.allSatisfy { $0.family == "Microsoft Edge" })
        XCTAssertTrue(onlineSuggestions.allSatisfy { $0.kind == "Online · free · no key" })
    }

    func testEverythingAddsTheRestOfTheLanguagesVoices() {
        let models = [model("piper-en_US-amy-medium", name: "Amy"), model("piper-en_US-ryan-medium", name: "Ryan"),
                      model("piper-en_US-sam-medium", name: "Sam")]
        let language = QuickStartCatalog.languages(models: models, online: []).first { $0.id == "en" }!
        XCTAssertEqual(QuickStartCatalog.suggest(language: language, models: models, online: []).count, 2)
        XCTAssertEqual(QuickStartCatalog.suggest(language: language, models: models, online: [], everything: true).count, 3)
    }

    func testALanguageWithNoPiperVoiceStillOffersSomething() {
        let models = [model("kokoro-en_abc-medium", engine: "sherpaonnx", name: "Kokoro abc", size: 80)]
        let language = QuickStartCatalog.languages(models: models, online: []).first { $0.id == "en" }!
        let suggestions = QuickStartCatalog.suggest(language: language, models: models, online: [])
        XCTAssertEqual(suggestions.count, 1)
        XCTAssertEqual(suggestions.first?.note, .higherQuality)
    }

    func testACharacterIsNotOfferedAsAFirstVoice() {
        let models = [model("piper-en_US-glados-medium", name: "Glados")]
        let language = QuickStartCatalog.languages(models: models, online: []).first { $0.id == "en" }!
        XCTAssertTrue(QuickStartCatalog.suggest(language: language, models: models, online: []).isEmpty)
    }

    func testTheLanguageKeyIsInTheFormTheAppUses() {
        XCTAssertEqual(QuickStartCatalog.canonical("en_GB"), "en-GB")
        XCTAssertEqual(QuickStartCatalog.canonical("en"), "en")
        XCTAssertEqual(QuickStartCatalog.canonical(""), "")
        // A region is one language, as the catalogue has it.
        XCTAssertEqual(QuickStartCatalog.key("en-US"), "en")
        XCTAssertEqual(QuickStartCatalog.key("en_GB"), "en")
        XCTAssertEqual(QuickStartCatalog.key("zh-Hans"), "zh")
        XCTAssertEqual(QuickStartCatalog.key("yue-CN"), "yue")
        XCTAssertEqual(QuickStartCatalog.key("de"), "de")
    }
}
