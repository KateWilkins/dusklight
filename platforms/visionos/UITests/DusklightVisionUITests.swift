import XCTest

final class DusklightVisionUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-UITesting"]
        app.launch()
    }

    private func waitState(_ expectedSubstring: String, file: StaticString = #filePath, line: UInt = #line) {
        let label = app.staticTexts["guest.state"]
        XCTAssertTrue(label.waitForExistence(timeout: 10), "guest.state label exists", file: file, line: line)
        let predicate = NSPredicate(format: "label CONTAINS %@", expectedSubstring)
        let exp = XCTNSPredicateExpectation(predicate: predicate, object: label)
        XCTAssertEqual(XCTWaiter().wait(for: [exp], timeout: 10), .completed, "state was: \(label.label)", file: file, line: line)
    }

    func testOrnamentSettingsPlayPauseAndStereoMode() {
        let settingsBtn = app.buttons["inwindow.mode.settings"]
        let playBtn = app.buttons["inwindow.mode.play"]
        let stereoBtn = app.buttons["inwindow.mode.stereo"]

        XCTAssertTrue(settingsBtn.waitForExistence(timeout: 15))
        XCTAssertTrue(playBtn.exists)
        XCTAssertTrue(stereoBtn.exists)
        waitState("running · pauses 0 · resumes 0 · mode window2D")

        // Toggle 3D mode on
        stereoBtn.tap()
        waitState("mode stereoWindow")

        // Open Settings without pausing
        settingsBtn.tap()
        let doneBtn = app.buttons["settings.done"]
        XCTAssertTrue(doneBtn.waitForExistence(timeout: 10))
        waitState("running · pauses 0 · resumes 0")

        // Close Settings
        doneBtn.tap()
        XCTAssertTrue(doneBtn.waitForNonExistence(timeout: 10))

        // Pause and resume
        playBtn.tap()
        waitState("paused · pauses 1 · resumes 0")
        playBtn.tap()
        waitState("running · pauses 1 · resumes 1")
    }

    func testModsAndDiscSetupSheetsOpenAndClose() {
        let modsBtn = app.buttons["inwindow.mode.mods"]
        XCTAssertTrue(modsBtn.waitForExistence(timeout: 15))
        modsBtn.tap()
        let modsDone = app.buttons["mods.done"]
        XCTAssertTrue(modsDone.waitForExistence(timeout: 10))
        modsDone.tap()
        XCTAssertTrue(modsDone.waitForNonExistence(timeout: 10))

        let importDiscBtn = app.buttons["canvas.importDisc"]
        XCTAssertTrue(importDiscBtn.waitForExistence(timeout: 10))
        importDiscBtn.tap()
        let discDone = app.buttons["disc.done"]
        XCTAssertTrue(discDone.waitForExistence(timeout: 10))
        discDone.tap()
        XCTAssertTrue(discDone.waitForNonExistence(timeout: 10))
    }
}
