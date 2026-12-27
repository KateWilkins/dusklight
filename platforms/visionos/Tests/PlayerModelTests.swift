import XCTest
@testable import DusklightVision

final class PlayerModelTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "test.dusklight.playerModel.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testPauseResumeAndSettingsDoNotPause() {
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)

        XCTAssertFalse(model.userPaused)
        XCTAssertEqual(guest.pauseCount, 0)
        XCTAssertEqual(guest.resumeCount, 0)

        model.openSettings()
        XCTAssertEqual(model.mode, .settings)
        XCTAssertFalse(model.userPaused)
        XCTAssertEqual(guest.pauseCount, 0)

        model.togglePause()
        XCTAssertTrue(model.userPaused)
        XCTAssertEqual(guest.pauseCount, 1)

        model.closeSheet()
        XCTAssertEqual(model.mode, .play)
        XCTAssertTrue(model.userPaused)
        XCTAssertEqual(guest.resumeCount, 0)

        model.togglePause()
        XCTAssertFalse(model.userPaused)
        XCTAssertEqual(guest.resumeCount, 1)
    }

    func testStereoToggleRemembersLastStereoMode() {
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)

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
        let model = PlayerModel(guest: guest, defaults: defaults)

        model.takeScreenshot()
        XCTAssertEqual(guest.screenshotCount, 1)
        XCTAssertEqual(guest.spatialScreenshotCount, 0)

        model.toggleStereo()
        model.takeScreenshot()
        XCTAssertEqual(guest.screenshotCount, 2)
        XCTAssertEqual(guest.spatialScreenshotCount, 1)
    }

    func testModDiscoveryImportAndRemovalInTempDir() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("dusklight-mods-test-\(UUID().uuidString)", isDirectory: true)
        let modsDir = tempRoot.appendingPathComponent("mods", isDirectory: true)
        let sourcePack = tempRoot.appendingPathComponent("HDPack.dusk")
        let badFile = tempRoot.appendingPathComponent("not_a_mod.txt")
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }
        try Data("dusk-pack".utf8).write(to: sourcePack)
        try Data("nope".utf8).write(to: badFile)

        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, modsDirectoryURL: modsDir, defaults: defaults)
        XCTAssertTrue(model.mods.isEmpty, "Should never invent fake sample mods when Documents/mods/ is empty")

        let imported = try model.importMod(from: sourcePack)
        XCTAssertEqual(imported.name, "HDPack")
        XCTAssertEqual(model.mods.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: modsDir.appendingPathComponent("HDPack.dusk").path))

        // Fresh PlayerModel discovers the real installed mod on disk.
        let reloaded = PlayerModel(guest: MockDusklightGuest(), modsDirectoryURL: modsDir, defaults: defaults)
        XCTAssertEqual(reloaded.mods.map(\.name), ["HDPack"])

        // Removing deletes the file from disk.
        reloaded.removeMod(id: imported.id)
        XCTAssertTrue(reloaded.mods.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: modsDir.appendingPathComponent("HDPack.dusk").path))

        XCTAssertThrowsError(try model.importMod(from: badFile))
    }

    func testDiscImportValidation() throws {
        let model = PlayerModel(guest: MockDusklightGuest(), defaults: defaults)
        let rvz = try model.importDisc(from: URL(fileURLWithPath: "/tmp/TwilightPrincess.rvz"))
        XCTAssertEqual(rvz.format, "RVZ")
        XCTAssertEqual(model.discInfo?.fileName, "TwilightPrincess.rvz")

        XCTAssertThrowsError(try model.importDisc(from: URL(fileURLWithPath: "/tmp/readme.pdf")))
    }

    func testStereoDefaultsAndConvergencePropagation() {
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
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)

        model.applyMeasuredIpd(0.030)
        XCTAssertEqual(model.measuredIpdMeters, 0.045, accuracy: 1e-9)
        XCTAssertEqual(guest.lastStereoDepth, (0.045 / 0.12) * PlayerModel.defaultStereoStrength, accuracy: 1e-6)

        model.applyMeasuredIpd(0.120)
        XCTAssertEqual(model.measuredIpdMeters, 0.085, accuracy: 1e-9)
        XCTAssertEqual(guest.lastStereoDepth, (0.085 / 0.12) * PlayerModel.defaultStereoStrength, accuracy: 1e-6)

        model.applyMeasuredIpd(.nan)
        model.applyMeasuredIpd(0)
        model.applyMeasuredIpd(-0.06)
        XCTAssertEqual(model.measuredIpdMeters, 0.085, accuracy: 1e-9)
    }

    func testStereoStrengthPersistsClampsAndScalesIpd() {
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

    func testAllSettingsPersistAcrossSessions() {
        let guest1 = MockDusklightGuest()
        let model = PlayerModel(guest: guest1, defaults: defaults)

        model.renderMode = .immersivePortal
        model.dimming = .dark
        model.curved = true
        model.curveAmount = 0.72
        model.showFps = false
        model.stereoStrength = 0.65
        model.portalWorldScale = 0.012
        model.portalWidthMeters = 2.15
        model.portalHeightOffsetMeters = -0.25
        model.portalDistanceMeters = 1.90
        model.faceButtonLayout = .nintendoLabels

        let guest2 = MockDusklightGuest()
        let reloaded = PlayerModel(guest: guest2, defaults: defaults)

        XCTAssertEqual(reloaded.renderMode, .immersivePortal)
        XCTAssertEqual(reloaded.lastStereoMode, .immersivePortal)
        XCTAssertEqual(reloaded.dimming, .dark)
        XCTAssertTrue(reloaded.curved)
        XCTAssertEqual(reloaded.curveAmount, 0.72, accuracy: 1e-6)
        XCTAssertFalse(reloaded.showFps)
        XCTAssertEqual(reloaded.stereoStrength, 0.65, accuracy: 1e-6)
        XCTAssertEqual(reloaded.portalWorldScale, 0.012, accuracy: 1e-6)
        XCTAssertEqual(reloaded.portalWidthMeters, 2.15, accuracy: 1e-6)
        XCTAssertEqual(reloaded.portalHeightOffsetMeters, -0.25, accuracy: 1e-6)
        XCTAssertEqual(reloaded.portalDistanceMeters, 1.90, accuracy: 1e-6)
        XCTAssertEqual(reloaded.faceButtonLayout, .nintendoLabels)
        // Restored renderMode must be pushed to the guest during init.
        XCTAssertEqual(guest2.lastRenderMode, .immersivePortal)
    }

    func testQuitGameRequestsStopAndResetsState() {
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)
        model.openSettings()
        XCTAssertTrue(model.gameRunning)
        XCTAssertEqual(model.mode, .settings)

        model.quitGame()
        XCTAssertEqual(guest.quitCount, 1)
        XCTAssertFalse(model.gameRunning)
        XCTAssertTrue(model.userPaused)
        XCTAssertEqual(model.mode, .play)
    }

    @MainActor
    func testPerformQuitShutdownAwaitsEngineStop() async {
        let guest = MockDusklightGuest()
        guest.isEngineStopped = false
        let model = PlayerModel(guest: guest, defaults: defaults)

        Task {
            try? await Task.sleep(for: .milliseconds(80))
            guest.isEngineStopped = true
        }

        let start = Date()
        await model.performQuitShutdown(cloudSyncTimeout: 1.0, engineStopTimeout: 1.0)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertTrue(guest.isEngineStopped)
        XCTAssertGreaterThanOrEqual(elapsed, 0.05)
        XCTAssertLessThan(elapsed, 0.8)
    }
    func testStatusPillsHiddenWhileRunningAndShownWhenPaused() {
        let model = PlayerModel(guest: MockDusklightGuest(), defaults: defaults)
        XCTAssertFalse(model.userPaused)
        XCTAssertFalse(model.showsStatusPills)
        model.togglePause()
        XCTAssertTrue(model.userPaused)
        XCTAssertTrue(model.showsStatusPills)
        model.togglePause()
        XCTAssertFalse(model.showsStatusPills)
    }

    func testRenderModeAndCurvedChangesShowTransientToast() {
        let model = PlayerModel(guest: MockDusklightGuest(), defaults: defaults)
        XCTAssertNil(model.statusToast)
        model.renderMode = .stereoWindow
        XCTAssertEqual(model.statusToast, RenderMode.stereoWindow.title)
        model.curved = true
        XCTAssertEqual(model.statusToast, "Curved screen on")
        model.curved = false
        XCTAssertEqual(model.statusToast, "Curved screen off")
    }

    func testNormalLaunchUsesStandardDefaultsWithoutMutatingThem() {
        let standard = UserDefaults.standard
        let domain = Bundle.main.bundleIdentifier ?? ""
        let before = standard.persistentDomain(forName: domain) as NSDictionary?
        let renderBefore = standard.object(forKey: PlayerModel.renderModeDefaultsKey) as? String

        let chosen = PlayerModel.defaultsForLaunch(arguments: ["DusklightVision"])
        XCTAssertTrue(chosen === standard, "A normal launch must use UserDefaults.standard")

        let chosenNoArgs = PlayerModel.defaultsForLaunch(arguments: [])
        XCTAssertTrue(chosenNoArgs === standard)

        XCTAssertEqual(
            standard.object(forKey: PlayerModel.renderModeDefaultsKey) as? String,
            renderBefore,
            "Choosing defaults for a normal launch must not change the saved render mode"
        )
        let after = standard.persistentDomain(forName: domain) as NSDictionary?
        XCTAssertEqual(before, after, "Normal launch must not mutate UserDefaults.standard")
    }

    func testUITestLaunchesUseClearedIsolatedSuiteWithoutTouchingStandard() {
        let suiteName = PlayerModel.uiTestDefaultsSuiteName
        XCTAssertEqual(suiteName, "dev.trantor.dusklight.vision.uitests")
        let suite = UserDefaults(suiteName: suiteName)!
        let standard = UserDefaults.standard
        defer { suite.removePersistentDomain(forName: suiteName) }

        // Seed the real standard defaults with a stereo mode, as a previous session would,
        // and restore the original value afterwards so this test cannot leak into others.
        let standardRenderBefore = standard.object(forKey: PlayerModel.renderModeDefaultsKey)
        standard.set(RenderMode.stereoWindow.rawValue, forKey: PlayerModel.renderModeDefaultsKey)
        defer {
            if let standardRenderBefore {
                standard.set(standardRenderBefore, forKey: PlayerModel.renderModeDefaultsKey)
            } else {
                standard.removeObject(forKey: PlayerModel.renderModeDefaultsKey)
            }
        }
        standard.set(true, forKey: "dusklight.dus24.standardMarker")
        defer { standard.removeObject(forKey: "dusklight.dus24.standardMarker") }

        for flag in ["-UITesting", "-UITestControls"] {
            // A previous UI test left settings behind in the isolated suite.
            suite.set(RenderMode.stereoWindow.rawValue, forKey: PlayerModel.renderModeDefaultsKey)
            suite.set(true, forKey: PlayerModel.curvedDefaultsKey)
            suite.set(true, forKey: PlayerModel.showFpsDefaultsKey)
            suite.synchronize()

            let chosen = PlayerModel.defaultsForLaunch(arguments: ["DusklightVision", flag])
            XCTAssertFalse(chosen === standard, "\(flag) must not use UserDefaults.standard")
            XCTAssertNil(chosen.object(forKey: PlayerModel.renderModeDefaultsKey), "\(flag) clears the saved render mode")
            XCTAssertNil(chosen.object(forKey: PlayerModel.curvedDefaultsKey), "\(flag) clears other saved settings")
            XCTAssertNil(chosen.object(forKey: PlayerModel.showFpsDefaultsKey), "\(flag) clears other saved settings")
            XCTAssertNil(suite.object(forKey: PlayerModel.renderModeDefaultsKey))

            // The user's real defaults are untouched, including the seeded stereo mode.
            XCTAssertEqual(standard.string(forKey: PlayerModel.renderModeDefaultsKey), RenderMode.stereoWindow.rawValue)
            XCTAssertEqual(standard.object(forKey: "dusklight.dus24.standardMarker") as? Bool, true)

            let model = PlayerModel(guest: MockDusklightGuest(), defaults: chosen)
            XCTAssertEqual(model.renderMode, .window2D, "\(flag) starts in window2D")
            XCTAssertFalse(model.curved)

            // Switching mode during the test still works and is saved in the isolated suite.
            model.renderMode = .stereoWindow
            XCTAssertEqual(model.renderMode, .stereoWindow)
            XCTAssertEqual(chosen.string(forKey: PlayerModel.renderModeDefaultsKey), RenderMode.stereoWindow.rawValue)
            XCTAssertEqual(suite.string(forKey: PlayerModel.renderModeDefaultsKey), RenderMode.stereoWindow.rawValue)
            XCTAssertEqual(
                PlayerModel(guest: MockDusklightGuest(), defaults: chosen).renderMode,
                .stereoWindow,
                "A mode change made during the test is read back normally"
            )
            // ...but it is not written to the user's real defaults.
            XCTAssertEqual(standard.string(forKey: PlayerModel.renderModeDefaultsKey), RenderMode.stereoWindow.rawValue)
        }
    }
}
