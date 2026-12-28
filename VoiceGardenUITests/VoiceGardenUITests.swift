import XCTest

/// Drives the iOS app in the simulator and keeps a picture of every screen.
///
/// The screenshots are attached to the test result, so they can be read from
/// the result bundle with `xcresulttool`.
final class VoiceGardenUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    /// Leaves the quick start, whether it is showing or not.
    private func dismissQuickStart() {
        let skip = app.buttons["Skip for now"]
        if skip.waitForExistence(timeout: 20) {
            skip.tap()
        }
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Puts the keyboard away, so the tab bar is reachable again.
    private func dismissKeyboard() {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return }
        let enter = app.keyboards.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "return")).firstMatch
        if enter.exists {
            enter.tap()
        }
    }

    func testTheAppWalksThroughItsTabs() throws {
        dismissQuickStart()

        // Voice Engines
        XCTAssertTrue(app.buttons["Voice Engines"].waitForExistence(timeout: 10),
                      "The tab bar is missing")
        attach("01-voice-engines")

        // Voice Store: the catalogue loads from the native runtime.
        app.buttons["Voice Store"].tap()
        let search = app.textFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 30), "The voice store did not open")
        attach("02-voice-store")

        // Playground
        app.buttons["Playground"].tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20),
                      "The playground did not open")
        attach("03-playground")

        // Privacy
        app.buttons["Privacy"].tap()
        XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout: 20),
                      "The privacy settings did not open")
        attach("04-privacy")
    }

    /// Downloads an offline voice, registers it and speaks with it.
    ///
    /// This is the whole loop: the model comes from the registry through the
    /// native runtime, Sherpa-ONNX speaks it, and the voice is registered with
    /// the system.
    func testAVoiceInstallsAndSpeaks() throws {
        dismissQuickStart()
        app.buttons["Voice Store"].tap()

        let search = app.textFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 30), "The voice store did not open")
        search.tap()
        search.typeText("lessac")

        // The row of the English voice, with its install button.
        let title = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Lessac")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 30), "The Lessac voice is not in the catalogue")
        attach("05-the-voice")

        let row = app.cells.containing(.staticText, identifier: title.label).firstMatch
        let install = row.buttons["Install"]
        let added = row.staticTexts["Added"]
        if install.waitForExistence(timeout: 10) {
            install.tap()
            // The download runs in the app; the row turns into "Added" when it is done.
            XCTAssertTrue(added.waitForExistence(timeout: 600), "The voice did not install")
            attach("06-the-voice-installed")
        } else {
            // The voice was already installed by an earlier run.
            XCTAssertTrue(added.waitForExistence(timeout: 10),
                          "The voice has neither an install button nor the added mark")
        }
        dismissKeyboard()

        // Speak with it in the playground.
        app.buttons["Playground"].tap()
        let chosen = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Lessac")).firstMatch
        if !chosen.waitForExistence(timeout: 20) {
            // The playground has not picked the voice yet, so choose it.
            let picker = app.buttons["Select a voice"]
            XCTAssertTrue(picker.waitForExistence(timeout: 20), "The playground has no voice picker")
            picker.tap()
            let item = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Lessac")).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 20), "The installed voice is not in the playground")
            item.tap()
        }
        attach("07-the-voice-chosen")

        // Play it and wait for the speech to finish.
        let play = app.buttons["Play"]
        XCTAssertTrue(play.waitForExistence(timeout: 20), "The playground has no play button")
        play.tap()
        let done = app.staticTexts["Playback complete"]
        XCTAssertTrue(done.waitForExistence(timeout: 120),
                      "The voice did not finish playing: \(app.debugDescription)")
        attach("08-the-voice-speaking")
    }
}
