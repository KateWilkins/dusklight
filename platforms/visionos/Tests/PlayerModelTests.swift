import XCTest
@testable import DusklightVision

final class PlayerModelTests: XCTestCase {
    func testPauseResumeAndSettingsDoNotPause() {
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest)

        XCTAssertFalse(model.userPaused)
        XCTAssertEqual(guest.pauseCount, 0)
        XCTAssertEqual(guest.resumeCount, 0)

        // Opening settings keeps game running
        model.openSettings()
        XCTAssertEqual(model.mode, .settings)
        XCTAssertFalse(model.userPaused)
        XCTAssertEqual(guest.pauseCount, 0)

        // Explicit pause toggles guest
        model.togglePause()
        XCTAssertTrue(model.userPaused)
        XCTAssertEqual(guest.pauseCount, 1)

        // Closing settings preserves user's chosen pause state
        model.closeSheet()
        XCTAssertEqual(model.mode, .play)
        XCTAssertTrue(model.userPaused)
        XCTAssertEqual(guest.resumeCount, 0)

        // Resume
        model.togglePause()
        XCTAssertFalse(model.userPaused)
        XCTAssertEqual(guest.resumeCount, 1)
    }

    func testStereoToggleRemembersLastStereoMode() {
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest)

        XCTAssertEqual(model.renderMode, .window2D)
        model.toggleStereo()
        XCTAssertEqual(model.renderMode, .stereoWindow)
        XCTAssertEqual(guest.lastRenderMode, .stereoWindow)

        model.renderMode = .immersivePortal
        model.toggleStereo()
        XCTAssertEqual(model.renderMode, .window2D)

        model.toggleStereo()
        XCTAssertEqual(model.renderMode, .immersivePortal)
    }

    func testSpatialScreenshotFlagFollowsStereoMode() {
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest)

        model.takeScreenshot()
        XCTAssertEqual(guest.screenshotCount, 1)
        XCTAssertEqual(guest.spatialScreenshotCount, 0)

        model.toggleStereo()
        model.takeScreenshot()
        XCTAssertEqual(guest.screenshotCount, 2)
        XCTAssertEqual(guest.spatialScreenshotCount, 1)
    }

    func testModToggleAndImportValidation() throws {
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest)
        let firstId = try XCTUnwrap(model.mods.first?.id)
        let initial = try XCTUnwrap(model.mods.first?.enabled)

        model.setModEnabled(id: firstId, enabled: !initial)
        XCTAssertEqual(model.mods.first?.enabled, !initial)
        XCTAssertEqual(guest.appliedMods.first?.enabled, !initial)

        let imported = try model.importMod(from: URL(fileURLWithPath: "/tmp/HDPack.dusk"))
        XCTAssertEqual(imported.name, "HDPack")
        XCTAssertEqual(model.mods.first?.id, imported.id)

        XCTAssertThrowsError(try model.importMod(from: URL(fileURLWithPath: "/tmp/not_a_mod.txt")))
    }

    func testDiscImportValidation() throws {
        let model = PlayerModel(guest: MockDusklightGuest())
        let rvz = try model.importDisc(from: URL(fileURLWithPath: "/tmp/TwilightPrincess.rvz"))
        XCTAssertEqual(rvz.format, "RVZ")
        XCTAssertEqual(model.discInfo?.fileName, "TwilightPrincess.rvz")

        XCTAssertThrowsError(try model.importDisc(from: URL(fileURLWithPath: "/tmp/readme.pdf")))
    }

    func testStereoDefaultsAndConvergencePropagation() {
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest)

        XCTAssertEqual(model.stereoDepth, 0.525, accuracy: 1e-6)
        XCTAssertEqual(model.convergenceDistance, 360.0, accuracy: 1e-6)
        XCTAssertEqual(model.portalWorldScale, 0.01, accuracy: 1e-6)
        XCTAssertEqual(guest.lastStereoDepth, 0.525, accuracy: 1e-6)
        XCTAssertEqual(guest.lastConvergenceDistance, 360.0, accuracy: 1e-6)

        model.convergenceDistance = 480.0
        XCTAssertEqual(guest.lastConvergenceDistance, 480.0, accuracy: 1e-6)
    }
}
