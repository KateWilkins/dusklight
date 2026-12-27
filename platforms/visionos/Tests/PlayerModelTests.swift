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

        XCTAssertEqual(model.renderMode, .stereoWindow)
        model.toggleStereo()
        XCTAssertEqual(model.renderMode, .window2D)
        XCTAssertEqual(guest.lastRenderMode, .window2D)

        model.toggleStereo()
        XCTAssertEqual(model.renderMode, .stereoWindow)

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
        XCTAssertEqual(guest.spatialScreenshotCount, 1, "Default mode is 3D Window, so screenshots are spatial")

        model.toggleStereo()
        XCTAssertEqual(model.renderMode, .window2D)
        model.takeScreenshot()
        XCTAssertEqual(guest.screenshotCount, 2)
        XCTAssertEqual(guest.spatialScreenshotCount, 1)
    }

    @MainActor
    func testModDiscoveryImportAndRemovalInTempDir() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("dusklight-mods-test-\(UUID().uuidString)", isDirectory: true)
        let modsDir = tempRoot.appendingPathComponent("mods", isDirectory: true)
        let sourcePack = tempRoot.appendingPathComponent("HDPack.dusk")
        let badFile = tempRoot.appendingPathComponent("not_a_mod.txt")
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }
        try ModFileStoreTests.zip([("mod.json", Data(#"{"id":"hdpack","name":"HDPack"}"#.utf8))], deflate: false).write(to: sourcePack)
        try Data("nope".utf8).write(to: badFile)

        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, modsDirectoryURL: modsDir, defaults: defaults)
        XCTAssertTrue(model.mods.isEmpty, "Should never invent fake sample mods when Documents/mods/ is empty")

        let imported = try model.importMod(from: sourcePack)
        XCTAssertEqual(imported.itemName, "HDPack.dusk")
        XCTAssertEqual(model.mods.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: modsDir.appendingPathComponent("HDPack.dusk").path))

        // Fresh PlayerModel discovers the real installed mod on disk.
        let reloaded = PlayerModel(guest: MockDusklightGuest(), modsDirectoryURL: modsDir, defaults: defaults)
        // Launch discovery runs off the main thread.
        let discoverDeadline = Date().addingTimeInterval(10)
        while reloaded.mods.isEmpty && Date() < discoverDeadline { try? await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(reloaded.mods.map(\.name), ["HDPack"])

        // Removing deletes the file from disk (also off the main thread).
        reloaded.removeMod(id: "HDPack.dusk")
        let removeDeadline = Date().addingTimeInterval(10)
        while reloaded.isModOperationInProgress && Date() < removeDeadline { try? await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(reloaded.mods.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: modsDir.appendingPathComponent("HDPack.dusk").path))

        XCTAssertThrowsError(try model.importMod(from: badFile))
    }

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dusklight-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private func writeDisc(_ url: URL, contents: String = "disc-bytes") throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func discNames(in dir: URL) -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return items.filter { ["iso", "rvz", "gcm"].contains(($0 as NSString).pathExtension.lowercased()) }.sorted()
    }

    func testDiscImportValidation() throws {
        let docs = try makeTempDir("disc-docs")
        let outside = try makeTempDir("disc-src")
        defer {
            try? FileManager.default.removeItem(at: docs)
            try? FileManager.default.removeItem(at: outside)
        }
        let rvzURL = try writeDisc(outside.appendingPathComponent("TwilightPrincess.rvz"))
        let model = PlayerModel(guest: MockDusklightGuest(), documentsDirectoryURL: docs, defaults: defaults)
        let rvz = try model.importDisc(from: rvzURL)
        XCTAssertEqual(rvz.format, "RVZ")
        XCTAssertEqual(model.discInfo?.fileName, "TwilightPrincess.rvz")

        XCTAssertThrowsError(try model.importDisc(from: URL(fileURLWithPath: "/tmp/readme.pdf")))
    }

    func testFreshInstallDefaults() {
        let model = PlayerModel(guest: MockDusklightGuest(), defaults: defaults)
        XCTAssertEqual(model.dimming, .semiDark)
        XCTAssertEqual(model.renderMode, .stereoWindow)
        XCTAssertEqual(model.stereoStrength, 1.00, accuracy: 1e-6)
        XCTAssertEqual(PlayerModel.defaultStereoStrength, 1.00, accuracy: 1e-6)
        XCTAssertTrue(model.curved)
        XCTAssertEqual(model.curveAmount, 0.75, accuracy: 1e-6)
    }

    func testSavedSettingsOverrideNewDefaults() {
        defaults.set(Dimming.off.rawValue, forKey: PlayerModel.dimmingDefaultsKey)
        defaults.set(RenderMode.window2D.rawValue, forKey: PlayerModel.renderModeDefaultsKey)
        defaults.set(0.30, forKey: PlayerModel.stereoStrengthDefaultsKey)
        defaults.set(false, forKey: PlayerModel.curvedDefaultsKey)
        defaults.set(0.45, forKey: PlayerModel.curveAmountDefaultsKey)
        let model = PlayerModel(guest: MockDusklightGuest(), defaults: defaults)
        XCTAssertEqual(model.dimming, .off)
        XCTAssertEqual(model.renderMode, .window2D)
        XCTAssertEqual(model.stereoStrength, 0.30, accuracy: 1e-6)
        XCTAssertFalse(model.curved)
        XCTAssertEqual(model.curveAmount, 0.45, accuracy: 1e-6)
    }

    func testDiscImportCopiesIntoDocumentsExcludesBackupAndReplacesOldDisc() throws {
        let fm = FileManager.default
        let docs = try makeTempDir("disc-docs")
        let outside = try makeTempDir("disc-src")
        defer {
            try? fm.removeItem(at: docs)
            try? fm.removeItem(at: outside)
        }
        // An older imported disc in Documents and one in Documents/Disc.
        try writeDisc(docs.appendingPathComponent("OldDisc.iso"), contents: "old")
        try writeDisc(docs.appendingPathComponent("Disc/OlderDisc.gcm"), contents: "older")
        let source = try writeDisc(outside.appendingPathComponent("ZeldaTP.iso"), contents: "new-disc")

        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, documentsDirectoryURL: docs, defaults: defaults)
        let info = try model.importDisc(from: source)

        let copied = docs.appendingPathComponent("ZeldaTP.iso")
        XCTAssertTrue(fm.fileExists(atPath: copied.path))
        XCTAssertEqual(try Data(contentsOf: copied), Data("new-disc".utf8))
        XCTAssertTrue(fm.fileExists(atPath: source.path), "The original picked file is left alone")
        XCTAssertEqual(info.path.standardizedFileURL.path, copied.standardizedFileURL.path)
        XCTAssertEqual(model.discInfo?.path.standardizedFileURL.path, copied.standardizedFileURL.path)
        XCTAssertEqual(guest.discPaths.map { $0.standardizedFileURL.path }, [copied.standardizedFileURL.path])
        XCTAssertTrue(guest.isEngineStarted)
        XCTAssertNil(model.discImportError)
        XCTAssertEqual(model.statusToast, "Disc ready: ZeldaTP.iso")

        let excluded = try copied.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        XCTAssertEqual(excluded, true)

        XCTAssertEqual(discNames(in: docs), ["ZeldaTP.iso"], "Old disc in Documents is replaced")
        XCTAssertEqual(discNames(in: docs.appendingPathComponent("Disc")), [], "Old disc in Documents/Disc is replaced")
        let leftovers = try fm.contentsOfDirectory(atPath: docs.path).filter { $0.hasPrefix(".importing-") }
        XCTAssertTrue(leftovers.isEmpty, "No staging files left behind")
    }

    func testDiscImportUsesDiscAlreadyInDocumentsInPlace() throws {
        let fm = FileManager.default
        let docs = try makeTempDir("disc-docs")
        defer { try? fm.removeItem(at: docs) }
        let inRoot = try writeDisc(docs.appendingPathComponent("Root.iso"), contents: "root")
        let inDisc = try writeDisc(docs.appendingPathComponent("Disc/Sub.rvz"), contents: "sub")

        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, documentsDirectoryURL: docs, defaults: defaults)
        let info = try model.importDisc(from: inRoot)
        XCTAssertEqual(info.path.standardizedFileURL.path, inRoot.standardizedFileURL.path)
        XCTAssertEqual(try Data(contentsOf: inRoot), Data("root".utf8))
        XCTAssertTrue(fm.fileExists(atPath: inDisc.path), "In-place launch must not delete other discs")

        let guest2 = MockDusklightGuest()
        let model2 = PlayerModel(guest: guest2, documentsDirectoryURL: docs, defaults: defaults)
        let info2 = try model2.importDisc(from: inDisc)
        XCTAssertEqual(info2.path.standardizedFileURL.path, inDisc.standardizedFileURL.path)
        XCTAssertEqual(model2.discInfo?.fileName, "Sub.rvz")
        XCTAssertTrue(fm.fileExists(atPath: inRoot.path))
        XCTAssertEqual(discNames(in: docs), ["Root.iso"])
    }

    func testLaunchDiscoveryFindsDiscInDocumentsAndDiscSubfolder() throws {
        let fm = FileManager.default
        let docs = try makeTempDir("disc-docs")
        defer { try? fm.removeItem(at: docs) }
        XCTAssertNil(DusklightVisionApp.discInDocuments(docs))
        try Data("x".utf8).write(to: docs.appendingPathComponent(".importing-stale.iso"))
        XCTAssertNil(DusklightVisionApp.discInDocuments(docs), "Hidden staging files are ignored")
        let sub = try writeDisc(docs.appendingPathComponent("Disc/Sub.rvz"))
        XCTAssertEqual(DusklightVisionApp.discInDocuments(docs)?.standardizedFileURL.path, sub.standardizedFileURL.path)
        let rootDisc = try writeDisc(docs.appendingPathComponent("AAA.iso"))
        XCTAssertEqual(DusklightVisionApp.discInDocuments(docs)?.standardizedFileURL.path, rootDisc.standardizedFileURL.path)
    }

    func testMissingDiscKeepsDiscInfoNilAndSetsError() throws {
        let docs = try makeTempDir("disc-docs")
        defer { try? FileManager.default.removeItem(at: docs) }
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, documentsDirectoryURL: docs, defaults: defaults)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).iso")

        XCTAssertThrowsError(try model.importDisc(from: missing))
        XCTAssertNil(model.discInfo)
        XCTAssertNotNil(model.discImportError)
        XCTAssertFalse(guest.isEngineStarted)
        XCTAssertTrue(discNames(in: docs).isEmpty)
    }

    func testFailedEngineStartKeepsDiscInfoNilAndSetsError() throws {
        let docs = try makeTempDir("disc-docs")
        let outside = try makeTempDir("disc-src")
        defer {
            try? FileManager.default.removeItem(at: docs)
            try? FileManager.default.removeItem(at: outside)
        }
        let source = try writeDisc(outside.appendingPathComponent("TP.iso"))
        let guest = MockDusklightGuest()
        guest.failDiscStart = true
        let model = PlayerModel(guest: guest, documentsDirectoryURL: docs, defaults: defaults)

        XCTAssertThrowsError(try model.importDisc(from: source))
        XCTAssertNil(model.discInfo, "Import button must stay visible when the engine did not start")
        XCTAssertEqual(model.discImportError?.contains("TP.iso"), true)
        XCTAssertNotEqual(model.statusToast, "Disc ready: TP.iso")
    }

    @MainActor
    func testUserDiscImportStartsGameAndDoesNotReopenDiscSetup() async throws {
        let docs = try makeTempDir("disc-docs")
        let outside = try makeTempDir("disc-src")
        defer {
            try? FileManager.default.removeItem(at: docs)
            try? FileManager.default.removeItem(at: outside)
        }
        let source = try writeDisc(outside.appendingPathComponent("TP.rvz"))
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, documentsDirectoryURL: docs, defaults: defaults)

        model.openDiscSetup()
        model.requestDiscImport()
        model.sheetDidDismiss()
        model.finishDiscImport(.success(source))
        XCTAssertTrue(model.isImportingDisc)
        let deadline = Date().addingTimeInterval(10)
        while model.isImportingDisc && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(model.isImportingDisc)
        model.importerDidDismiss()

        XCTAssertEqual(model.discInfo?.fileName, "TP.rvz")
        XCTAssertNil(model.discImportError)
        XCTAssertEqual(model.mode, .play, "Successful import goes straight to the game")
        XCTAssertNil(model.presentedSheet)
        XCTAssertTrue(FileManager.default.fileExists(atPath: docs.appendingPathComponent("TP.rvz").path))
    }

    @MainActor
    func testUserDiscImportFailureKeepsDiscSetupAndImportButton() async throws {
        let docs = try makeTempDir("disc-docs")
        defer { try? FileManager.default.removeItem(at: docs) }
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, documentsDirectoryURL: docs, defaults: defaults)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).iso")

        model.openDiscSetup()
        model.requestDiscImport()
        model.sheetDidDismiss()
        model.finishDiscImport(.success(missing))
        let deadline = Date().addingTimeInterval(10)
        while model.isImportingDisc && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        model.importerDidDismiss()

        XCTAssertNil(model.discInfo)
        XCTAssertNotNil(model.discImportError)
        XCTAssertEqual(model.mode, .discSetup, "Failure keeps disc setup visible with the error")
    }

    func testReplacementDiscWhileEngineRunningCopiesAndAsksForRelaunch() throws {
        let fm = FileManager.default
        let docs = try makeTempDir("disc-docs")
        let outside = try makeTempDir("disc-src")
        defer {
            try? fm.removeItem(at: docs)
            try? fm.removeItem(at: outside)
        }
        let first = try writeDisc(outside.appendingPathComponent("First.iso"), contents: "first")
        let second = try writeDisc(outside.appendingPathComponent("Second.rvz"), contents: "second")
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, documentsDirectoryURL: docs, defaults: defaults)

        try model.importDisc(from: first)
        XCTAssertTrue(guest.isEngineStarted)
        XCTAssertEqual(model.statusToast, "Disc ready: First.iso")

        let info = try model.importDisc(from: second)
        XCTAssertEqual(info.fileName, "Second.rvz")
        XCTAssertEqual(model.discInfo?.fileName, "Second.rvz")
        XCTAssertEqual(model.statusToast, "Disc updated (relaunch to load)")
        XCTAssertNil(model.discImportError)
        XCTAssertTrue(fm.fileExists(atPath: docs.appendingPathComponent("Second.rvz").path))
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("First.iso").path))
        XCTAssertEqual(try Data(contentsOf: docs.appendingPathComponent("Second.rvz")), Data("second".utf8))
    }

    func testStereoDefaultsAndConvergencePropagation() {
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)

        let expectedDepth = (0.063 / 0.12) * PlayerModel.defaultStereoStrength
        XCTAssertEqual(model.stereoStrength, 1.00, accuracy: 1e-6)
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
        XCTAssertTrue(model.needsIpdProbe, "Default 3D Window should probe")

        model.renderMode = .window2D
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
        model.renderMode = .window2D
        XCTAssertEqual(model.statusToast, RenderMode.window2D.title)
        model.curved = false
        XCTAssertEqual(model.statusToast, "Curved screen off")
        model.curved = true
        XCTAssertEqual(model.statusToast, "Curved screen on")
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
            suite.set(RenderMode.window2D.rawValue, forKey: PlayerModel.renderModeDefaultsKey)
            suite.set(false, forKey: PlayerModel.curvedDefaultsKey)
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
            XCTAssertEqual(model.renderMode, .stereoWindow, "\(flag) starts in the default stereoWindow")
            XCTAssertTrue(model.curved, "\(flag) starts with the default curved screen on")

            // Switching mode during the test still works and is saved in the isolated suite.
            model.renderMode = .window2D
            XCTAssertEqual(model.renderMode, .window2D)
            XCTAssertEqual(chosen.string(forKey: PlayerModel.renderModeDefaultsKey), RenderMode.window2D.rawValue)
            XCTAssertEqual(suite.string(forKey: PlayerModel.renderModeDefaultsKey), RenderMode.window2D.rawValue)
            XCTAssertEqual(
                PlayerModel(guest: MockDusklightGuest(), defaults: chosen).renderMode,
                .window2D,
                "A mode change made during the test is read back normally"
            )
            // ...but it is not written to the user's real defaults.
            XCTAssertEqual(standard.string(forKey: PlayerModel.renderModeDefaultsKey), RenderMode.stereoWindow.rawValue)
        }
    }

    func testCurveStaysLiveWhilePanelsAndImportersAreOpen() {
        let model = PlayerModel(guest: MockDusklightGuest(), defaults: defaults)
        model.curved = true
        model.curveAmount = 0.75
        func assertLive(_ context: String) {
            XCTAssertTrue(model.curved, context)
            XCTAssertEqual(model.curveAmount, 0.75, accuracy: 1e-9, context)
            XCTAssertEqual(model.displayedCurveAmount, 0.75, accuracy: 1e-9, "curve must stay live: \(context)")
        }
        assertLive("nothing open")

        for open in [model.openSettings, model.openMods, model.openDiscSetup] {
            open()
            XCTAssertNotNil(model.presentedSheet)
            assertLive("panel open")
            model.closeSheet()
            XCTAssertNil(model.presentedSheet)
            assertLive("panel closed")
        }

        // Each importer: panel closes, picker opens, picker ends, panel comes back.
        let flows: [(open: () -> Void, request: () -> Void, back: PlayMode)] = [
            ({ model.openSettings() }, { model.requestCloudFolderImport() }, .settings),
            ({ model.openMods() }, { model.requestModImport() }, .mods),
            ({ model.openDiscSetup() }, { model.requestDiscImport() }, .discSetup),
        ]
        for flow in flows {
            flow.open()
            flow.request()
            XCTAssertNil(model.presentedSheet)
            assertLive("gap before the picker opens")
            model.sheetDidDismiss()
            XCTAssertTrue(model.importerPresented)
            assertLive("file picker open")
            model.importerPresented = false
            model.finishImport(.failure(CocoaError(.userCancelled)))
            model.importerDidDismiss()
            XCTAssertEqual(model.mode, flow.back, "panel that asked for the picker comes back")
            assertLive("panel reopened after the picker")
            model.closeSheet()
            assertLive("all closed")
        }

        model.curved = false
        XCTAssertEqual(model.displayedCurveAmount, 0)
    }

    func testPictureWidthFollowsLivePlayWindowSize() {
        let model = PlayerModel(guest: MockDusklightGuest(), defaults: defaults)
        XCTAssertEqual(model.pictureWidth, 1280, "fallback before first layout")
        model.playContentSize = CGSize(width: 1280, height: 720)
        XCTAssertEqual(model.pictureWidth, 1280, accuracy: 1e-6)
        model.playContentSize = CGSize(width: 2560, height: 1440)
        XCTAssertEqual(model.pictureWidth, 2560, accuracy: 1e-6)

        model.curved = true
        model.curveAmount = 0.75
        model.openSettings()
        let wide = CurvedScreenGeometry.dialogForwardOffset(
            width: model.pictureWidth, curved: true, curveAmount: CGFloat(model.displayedCurveAmount))
        model.playContentSize = CGSize(width: 1280, height: 720)
        let base = CurvedScreenGeometry.dialogForwardOffset(
            width: model.pictureWidth, curved: true, curveAmount: CGFloat(model.displayedCurveAmount))
        XCTAssertGreaterThan(wide, base, "dialog Z follows the live width while Settings is open")
        XCTAssertEqual(model.displayedCurveAmount, 0.75, accuracy: 1e-9)
    }
}
