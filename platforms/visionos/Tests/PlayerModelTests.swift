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
        let suiteName = "test.dusklight.stereoDefaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)

        let expectedDepth = (0.063 / 0.12) * PlayerModel.defaultStereoStrength
        XCTAssertEqual(model.stereoStrength, 0.30, accuracy: 1e-6)
        XCTAssertEqual(model.stereoDepth, expectedDepth, accuracy: 1e-6)
        XCTAssertEqual(model.convergenceDistance, 360.0, accuracy: 1e-6)
        XCTAssertEqual(model.portalWorldScale, 0.0090, accuracy: 1e-6)
        XCTAssertEqual(model.portalGlassDepthUnits, 150.0, accuracy: 1e-6)
        XCTAssertEqual(model.portalWidthMeters, 1.60, accuracy: 1e-6)
        XCTAssertEqual(guest.lastStereoDepth, expectedDepth, accuracy: 1e-6)
        XCTAssertEqual(guest.lastConvergenceDistance, 360.0, accuracy: 1e-6)

        model.convergenceDistance = 480.0
        XCTAssertEqual(guest.lastConvergenceDistance, 480.0, accuracy: 1e-6)
    }

    func testHeadsetIpdDefaultsToHumanScale() {
        let suiteName = "test.dusklight.headsetIpd.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)

        XCTAssertEqual(model.measuredIpdMeters, 0.063, accuracy: 1e-9)
        XCTAssertFalse(model.hasMeasuredIpd)
        XCTAssertFalse(model.isProbingIpd)
        XCTAssertEqual(model.stereoDepth, (0.063 / 0.12) * PlayerModel.defaultStereoStrength, accuracy: 1e-6)
        XCTAssertEqual(model.headsetIpdDescription, "63.0 mm (default)")
        XCTAssertFalse(model.needsIpdProbe, "2D Window should not probe")

        model.renderMode = .stereoWindow
        XCTAssertTrue(model.needsIpdProbe)
        model.beginIpdProbe()
        XCTAssertTrue(model.isProbingIpd)
        XCTAssertFalse(model.needsIpdProbe, "Probe runs at most once per run")
    }

    func testMeasuredIpdDrivesStereoDepthAndPropagatesToBridge() {
        let suiteName = "test.dusklight.measuredIpd.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)
        model.renderMode = .stereoWindow

        model.applyMeasuredIpd(0.0654)
        let expectedDepth = (0.0654 / 0.12) * PlayerModel.defaultStereoStrength
        XCTAssertTrue(model.hasMeasuredIpd)
        XCTAssertEqual(model.measuredIpdMeters, 0.0654, accuracy: 1e-9)
        XCTAssertEqual(model.stereoDepth, expectedDepth, accuracy: 1e-6)
        XCTAssertEqual(guest.lastStereoDepth, expectedDepth, accuracy: 1e-6)
        XCTAssertEqual(guest.lastRenderMode, .stereoWindow)
        XCTAssertEqual(model.headsetIpdDescription, "65.4 mm")
        XCTAssertFalse(model.needsIpdProbe)
    }

    func testMeasuredIpdIsClampedToAdultRange() {
        let suiteName = "test.dusklight.clampedIpd.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)

        model.applyMeasuredIpd(0.030)
        XCTAssertEqual(model.measuredIpdMeters, 0.045, accuracy: 1e-9)
        XCTAssertEqual(guest.lastStereoDepth, (0.045 / 0.12) * PlayerModel.defaultStereoStrength, accuracy: 1e-6)

        model.applyMeasuredIpd(0.120)
        XCTAssertEqual(model.measuredIpdMeters, 0.085, accuracy: 1e-9)
        XCTAssertEqual(guest.lastStereoDepth, (0.085 / 0.12) * PlayerModel.defaultStereoStrength, accuracy: 1e-6)

        // Invalid readings are ignored and leave the last good value.
        model.applyMeasuredIpd(.nan)
        model.applyMeasuredIpd(0)
        model.applyMeasuredIpd(-0.06)
        XCTAssertEqual(model.measuredIpdMeters, 0.085, accuracy: 1e-9)
    }

    func testStereoStrengthPersistsClampsAndScalesIpd() {
        let suiteName = "test.dusklight.stereoStrength.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)
        model.applyMeasuredIpd(0.064)

        model.stereoStrength = 0.50
        XCTAssertEqual(model.stereoStrength, 0.50, accuracy: 1e-6)
        XCTAssertEqual(defaults.double(forKey: PlayerModel.stereoStrengthDefaultsKey), 0.50, accuracy: 1e-6)
        XCTAssertEqual(model.stereoDepth, (0.064 / 0.12) * 0.50, accuracy: 1e-6)
        XCTAssertEqual(guest.lastStereoDepth, (0.064 / 0.12) * 0.50, accuracy: 1e-6)

        model.stereoStrength = 0.01
        XCTAssertEqual(model.stereoStrength, 0.10, accuracy: 1e-6)

        model.stereoStrength = 2.50
        XCTAssertEqual(model.stereoStrength, 1.00, accuracy: 1e-6)

        let reloaded = PlayerModel(guest: MockDusklightGuest(), defaults: defaults)
        XCTAssertEqual(reloaded.stereoStrength, 1.00, accuracy: 1e-6)
    }

    func testFocalPlaneConvergencePersistsClampsAndPropagates() {
        let suiteName = "test.dusklight.focalPlane.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)
        XCTAssertEqual(model.convergenceDistance, 360.0, accuracy: 1e-6)

        model.convergenceDistance = 420.0
        XCTAssertEqual(defaults.double(forKey: PlayerModel.convergenceDistanceDefaultsKey), 420.0, accuracy: 1e-6)
        XCTAssertEqual(guest.lastConvergenceDistance, 420.0, accuracy: 1e-6)

        model.convergenceDistance = 40.0
        XCTAssertEqual(model.convergenceDistance, 100.0, accuracy: 1e-6)

        model.convergenceDistance = 1500.0
        XCTAssertEqual(model.convergenceDistance, 800.0, accuracy: 1e-6)

        let reloaded = PlayerModel(guest: MockDusklightGuest(), defaults: defaults)
        XCTAssertEqual(reloaded.convergenceDistance, 800.0, accuracy: 1e-6)
    }

    func testPortalGlassDepthPersistsAndClamps() {
        let suiteName = "test.dusklight.portalGlassDepth.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = PlayerModel(guest: MockDusklightGuest(), defaults: defaults)
        XCTAssertEqual(model.portalGlassDepthUnits, 150.0, accuracy: 1e-6)

        model.portalGlassDepthUnits = 220.0
        XCTAssertEqual(defaults.double(forKey: PlayerModel.portalGlassDepthDefaultsKey), 220.0, accuracy: 1e-6)

        model.portalGlassDepthUnits = 30.0
        XCTAssertEqual(model.portalGlassDepthUnits, 80.0, accuracy: 1e-6)

        model.portalGlassDepthUnits = 900.0
        XCTAssertEqual(model.portalGlassDepthUnits, 500.0, accuracy: 1e-6)

        let reloaded = PlayerModel(guest: MockDusklightGuest(), defaults: defaults)
        XCTAssertEqual(reloaded.portalGlassDepthUnits, 500.0, accuracy: 1e-6)
    }
}
