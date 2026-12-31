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
        waitState("running · pauses 0 · resumes 0 · mode stereoWindow")

        // Toggle 3D mode off, then back on
        stereoBtn.tap()
        waitState("mode window2D")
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


    // MARK: - Sheet dismissal coverage

    /// Taps a sidebar button. The real sidebar ornament sits outside the XCUI hit-test
    /// area in the simulator, so this uses the in-window copy that calls the same model actions.
    private func openFromSidebarOrInWindow(_ name: String) {
        let button = app.buttons["inwindow." + name]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "button \(name)")
        button.tap()
    }

    private func assertGone(_ element: XCUIElement, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForNonExistence(timeout: 10), message, file: file, line: line)
    }

    /// Opens Mods from the sidebar (or the in-window copy), closes it with Done, repeatedly.
    func testModsSheetOpensFromSidebarAndDismissesRepeatedly() {
        XCTAssertTrue(app.buttons["inwindow.mode.mods"].waitForExistence(timeout: 15))
        for i in 1...5 {
            openFromSidebarOrInWindow("mode.mods")
            let done = app.buttons["mods.done"]
            XCTAssertTrue(done.waitForExistence(timeout: 10), "mods sheet opens, round \(i)")
            done.tap()
            assertGone(done, "mods sheet closes, round \(i)")
        }
    }

    /// Settings -> Mods & Textures switches content inside the one sheet; Done then closes it.
    func testSettingsToModsSwitchAndDismiss() {
        XCTAssertTrue(app.buttons["inwindow.mode.settings"].waitForExistence(timeout: 15))
        for i in 1...3 {
            openFromSidebarOrInWindow("mode.settings")
            let settingsDone = app.buttons["settings.done"]
            XCTAssertTrue(settingsDone.waitForExistence(timeout: 10), "settings opens, round \(i)")
            // The row may be exposed as a cell rather than a button, and may sit below the fold.
            let modsRow = app.descendants(matching: .any).matching(identifier: "settings.mods").firstMatch
            var scrolls = 0
            while !modsRow.exists && scrolls < 4 {
                let lists = app.collectionViews
                if lists.count > 0 {
                    lists.element(boundBy: lists.count - 1).swipeUp()
                }
                scrolls += 1
                _ = modsRow.waitForExistence(timeout: 2)
            }
            if !modsRow.waitForExistence(timeout: 5) {
                let tree = XCTAttachment(string: app.debugDescription)
                tree.name = "settings hierarchy round \(i)"
                tree.lifetime = .keepAlways
                add(tree)
            }
            XCTAssertTrue(modsRow.waitForExistence(timeout: 5), "settings.mods row")
            modsRow.tap()
            let modsDone = app.buttons["mods.done"]
            XCTAssertTrue(modsDone.waitForExistence(timeout: 10), "mods replaces settings, round \(i)")
            XCTAssertFalse(settingsDone.exists, "settings content gone, round \(i)")
            modsDone.tap()
            assertGone(modsDone, "mods closes after switch, round \(i)")
            XCTAssertFalse(settingsDone.exists, "settings does not come back, round \(i)")
        }
    }

    /// The + button closes the mods sheet and opens the file importer from the Play window.
    /// Cancelling the importer brings the mods sheet back, and Done then closes it.
    func testModImportPlusOpensImporterAndCancelReturnsToMods() {
        XCTAssertTrue(app.buttons["inwindow.mode.mods"].waitForExistence(timeout: 15))
        for i in 1...3 {
            openFromSidebarOrInWindow("mode.mods")
            let done = app.buttons["mods.done"]
            XCTAssertTrue(done.waitForExistence(timeout: 10), "mods opens, round \(i)")
            app.buttons["mods.import"].tap()
            let cancel = app.buttons["Cancel"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 15), "importer opens, round \(i)")
            XCTAssertFalse(done.exists, "mods sheet closed while importer is up, round \(i)")
            cancel.tap()
            XCTAssertTrue(done.waitForExistence(timeout: 15), "mods sheet returns after cancel, round \(i)")
            done.tap()
            assertGone(done, "mods closes after importer, round \(i)")
        }
    }

    /// Same flow for the disc importer inside the disc setup sheet.
    func testDiscImportOpensImporterAndCancelReturnsToDiscSetup() {
        let importDiscBtn = app.buttons["canvas.importDisc"]
        XCTAssertTrue(importDiscBtn.waitForExistence(timeout: 15))
        importDiscBtn.tap()
        let done = app.buttons["disc.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        app.buttons["disc.import"].tap()
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 15), "disc importer opens")
        cancel.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 15), "disc setup returns after cancel")
        done.tap()
        assertGone(done, "disc setup closes")
    }

    /// Native engine path: launches without -UITesting, so the real Dusklight engine runs,
    /// and shows the in-window test controls with -UITestControls.
    func testNativeEngineModsSheetsAndImporterDismissal() {
        app.terminate()
        app.launchArguments = ["-UITestControls"]
        app.launch()
        XCTAssertTrue(app.buttons["inwindow.mode.mods"].waitForExistence(timeout: 30))
        // Give the engine time to start rendering, so the FPS path is live.
        sleep(5)
        for i in 1...3 {
            openFromSidebarOrInWindow("mode.mods")
            let done = app.buttons["mods.done"]
            XCTAssertTrue(done.waitForExistence(timeout: 10), "native: mods opens, round \(i)")
            if i == 2 {
                app.buttons["mods.import"].tap()
                let cancel = app.buttons["Cancel"]
                XCTAssertTrue(cancel.waitForExistence(timeout: 15), "native: importer opens")
                cancel.tap()
                XCTAssertTrue(done.waitForExistence(timeout: 15), "native: mods returns after cancel")
            }
            done.tap()
            assertGone(done, "native: mods closes, round \(i)")
        }

        openFromSidebarOrInWindow("mode.settings")
        let settingsDone = app.buttons["settings.done"]
        XCTAssertTrue(settingsDone.waitForExistence(timeout: 10), "native: settings opens")
        let modsRow = app.descendants(matching: .any).matching(identifier: "settings.mods").firstMatch
        var scrolls = 0
        while !modsRow.exists && scrolls < 4 {
            let lists = app.collectionViews
            if lists.count > 0 {
                lists.element(boundBy: lists.count - 1).swipeUp()
            }
            scrolls += 1
            _ = modsRow.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(modsRow.waitForExistence(timeout: 5), "native: settings.mods row")
        modsRow.tap()
        let modsDone = app.buttons["mods.done"]
        XCTAssertTrue(modsDone.waitForExistence(timeout: 10), "native: mods replaces settings")
        modsDone.tap()
        assertGone(modsDone, "native: mods closes after switch")
        XCTAssertFalse(settingsDone.exists, "native: settings does not come back")
    }

    /// The Mods panel shows separate Texture Packs and Mods sections, the engine texture status,
    /// and the Import button.
    func testModsPanelShowsTexturePackAndModSections() {
        let modsBtn = app.buttons["inwindow.mode.mods"]
        XCTAssertTrue(modsBtn.waitForExistence(timeout: 15))
        modsBtn.tap()
        let done = app.buttons["mods.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["mods.import"].waitForExistence(timeout: 5), "Import button")
        let textureHeader = app.staticTexts["Texture Packs (Documents/texture_replacements)"]
        XCTAssertTrue(textureHeader.waitForExistence(timeout: 5), "Texture Packs section")
        XCTAssertTrue(app.staticTexts["Mods (Documents/mods)"].waitForExistence(timeout: 5), "Mods section")
        XCTAssertTrue(app.staticTexts["mods.textures.engineCount"].waitForExistence(timeout: 5), "engine texture status")
        XCTAssertFalse(app.progressIndicators["mods.import.progress"].exists, "no import progress while idle")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 10))
    }

    /// TEMP: the temporary Portal World Scale mode toggle appears in 3D Portal and switches modes.
    func testPortalWorldScaleModeToggleSwitchesModes() {
        let settingsBtn = app.buttons["inwindow.mode.settings"]
        XCTAssertTrue(settingsBtn.waitForExistence(timeout: 15))
        settingsBtn.tap()
        let picker = app.segmentedControls["settings.renderMode"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "render mode picker")
        picker.buttons["3D Portal"].tap()
        waitState("mode immersivePortal")
        app.buttons["settings.done"].tap()

        let toggle = app.segmentedControls["portal.scaleMode"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 15), "temporary scale-mode toggle is visible in 3D Portal")
        let label = app.staticTexts["portal.scaleMode.label"]
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        XCTAssertTrue(label.label.hasPrefix("Window:"), "starts in Window mode, got: \(label.label)")

        toggle.buttons["Scale: Squash"].tap()
        let squash = NSPredicate(format: "label BEGINSWITH 'Squash:'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: squash, object: label)], timeout: 5), .completed,
                       "toggle switches to Squash, got: \(label.label)")

        toggle.buttons["Scale: Window"].tap()
        let window = NSPredicate(format: "label BEGINSWITH 'Window:'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: window, object: label)], timeout: 5), .completed,
                       "toggle switches back to Window, got: \(label.label)")

        let exit = app.buttons["portal.exit"]
        if exit.waitForExistence(timeout: 5) { exit.tap() }
    }
}
