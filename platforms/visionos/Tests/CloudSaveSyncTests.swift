import Foundation
import XCTest
@testable import DusklightVision

final class CloudSaveSyncTests: XCTestCase {
    private var tempRoot: URL!
    private var localRoot: URL!
    private var cloudRoot: URL!
    private var backupRoot: URL!

    override func setUpWithError() throws {
        let fm = FileManager.default
        tempRoot = fm.temporaryDirectory.appendingPathComponent("DusklightCloudSaveTests-\(UUID().uuidString)", isDirectory: true)
        localRoot = tempRoot.appendingPathComponent("local", isDirectory: true)
        cloudRoot = tempRoot.appendingPathComponent("cloud", isDirectory: true)
        backupRoot = tempRoot.appendingPathComponent("backups", isDirectory: true)
        try fm.createDirectory(at: localRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: cloudRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    @discardableResult
    private func writeFile(
        root: URL,
        relativePath: String,
        content: String,
        mtime: Date
    ) throws -> URL {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(content.utf8)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        return url
    }

    private func readString(root: URL, relativePath: String) throws -> String {
        let data = try Data(contentsOf: root.appendingPathComponent(relativePath))
        return String(decoding: data, as: UTF8.self)
    }

    func testCloudNewerOverwritesLocal() throws {
        let rel = "USA/Card A/01-GZ2E-gczelda2.gci"
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_000_600)

        try writeFile(root: localRoot, relativePath: rel, content: "LOCAL_OLDER_SAVE", mtime: older)
        try writeFile(root: cloudRoot, relativePath: rel, content: "CLOUD_NEWER_SAVE", mtime: newer)

        let result = try CloudSaveSyncEngine.sync(
            enabled: true,
            localRoot: localRoot,
            cloudRoot: cloudRoot,
            backupRoot: backupRoot
        )

        XCTAssertTrue(result.enabled)
        XCTAssertEqual(result.pulled, [rel])
        XCTAssertTrue(result.pushed.isEmpty)
        XCTAssertTrue(result.unchanged.isEmpty)
        XCTAssertEqual(try readString(root: localRoot, relativePath: rel), "CLOUD_NEWER_SAVE")
        // Verify safety backup kept the overwritten local save outside Documents
        XCTAssertEqual(try readString(root: backupRoot, relativePath: rel + ".bak"), "LOCAL_OLDER_SAVE")
    }

    func testLocalNewerOverwritesCloud() throws {
        let rel = "USA/Card A/01-GZ2E-gczelda2.gci"
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_000_900)

        try writeFile(root: localRoot, relativePath: rel, content: "LOCAL_NEWER_SAVE", mtime: newer)
        try writeFile(root: cloudRoot, relativePath: rel, content: "CLOUD_OLDER_SAVE", mtime: older)

        let result = try CloudSaveSyncEngine.sync(
            enabled: true,
            localRoot: localRoot,
            cloudRoot: cloudRoot,
            backupRoot: backupRoot
        )

        XCTAssertTrue(result.enabled)
        XCTAssertEqual(result.pushed, [rel])
        XCTAssertTrue(result.pulled.isEmpty)
        XCTAssertEqual(try readString(root: cloudRoot, relativePath: rel), "LOCAL_NEWER_SAVE")
    }

    func testMissingLocalPullsFromCloud() throws {
        let rel = "EUR/Card A/01-GZ2P-gczelda2.gci"
        let rawRel = "MemoryCardA.EUR.raw"
        let ts = Date(timeIntervalSince1970: 1_700_001_000)

        try writeFile(root: cloudRoot, relativePath: rel, content: "CLOUD_ONLY_GCI", mtime: ts)
        try writeFile(root: cloudRoot, relativePath: rawRel, content: "CLOUD_ONLY_RAW", mtime: ts)

        let result = try CloudSaveSyncEngine.sync(
            enabled: true,
            localRoot: localRoot,
            cloudRoot: cloudRoot,
            backupRoot: backupRoot
        )

        XCTAssertEqual(Set(result.pulled), Set([rel, rawRel]))
        XCTAssertTrue(result.pushed.isEmpty)
        XCTAssertEqual(try readString(root: localRoot, relativePath: rel), "CLOUD_ONLY_GCI")
        XCTAssertEqual(try readString(root: localRoot, relativePath: rawRel), "CLOUD_ONLY_RAW")
    }

    func testMissingCloudPushesFromLocal() throws {
        let rel = "JAP/Card B/01-GZ2J-gczelda2.gci"
        let ts = Date(timeIntervalSince1970: 1_700_002_000)

        try writeFile(root: localRoot, relativePath: rel, content: "LOCAL_ONLY_GCI", mtime: ts)

        let result = try CloudSaveSyncEngine.sync(
            enabled: true,
            localRoot: localRoot,
            cloudRoot: cloudRoot,
            backupRoot: backupRoot
        )

        XCTAssertEqual(result.pushed, [rel])
        XCTAssertTrue(result.pulled.isEmpty)
        XCTAssertEqual(try readString(root: cloudRoot, relativePath: rel), "LOCAL_ONLY_GCI")
    }

    func testIdenticalContentAndTimestampsIsNoOp() throws {
        let rel = "USA/Card A/01-GZ2E-gczelda2.gci"
        let ts = Date(timeIntervalSince1970: 1_700_003_000)

        try writeFile(root: localRoot, relativePath: rel, content: "SAME_SAVE_BYTES", mtime: ts)
        try writeFile(root: cloudRoot, relativePath: rel, content: "SAME_SAVE_BYTES", mtime: ts)

        let result = try CloudSaveSyncEngine.sync(
            enabled: true,
            localRoot: localRoot,
            cloudRoot: cloudRoot,
            backupRoot: backupRoot
        )

        XCTAssertTrue(result.enabled)
        XCTAssertTrue(result.pulled.isEmpty)
        XCTAssertTrue(result.pushed.isEmpty)
        XCTAssertEqual(result.unchanged, [rel])
        XCTAssertFalse(result.didTransfer)
    }

    func testCloudSyncDisabledIsNoOp() throws {
        let rel = "USA/Card A/01-GZ2E-gczelda2.gci"
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_005_000)

        try writeFile(root: localRoot, relativePath: rel, content: "LOCAL_UNTOUCHED", mtime: older)
        try writeFile(root: cloudRoot, relativePath: rel, content: "CLOUD_NEWER_IGNORED", mtime: newer)

        let result = try CloudSaveSyncEngine.sync(
            enabled: false,
            localRoot: localRoot,
            cloudRoot: cloudRoot,
            backupRoot: backupRoot
        )

        XCTAssertFalse(result.enabled)
        XCTAssertTrue(result.pulled.isEmpty)
        XCTAssertTrue(result.pushed.isEmpty)
        XCTAssertTrue(result.unchanged.isEmpty)
        XCTAssertEqual(try readString(root: localRoot, relativePath: rel), "LOCAL_UNTOUCHED")
    }

    func testNonSaveFilesAreNeverSynced() throws {
        let ts = Date(timeIntervalSince1970: 1_700_004_000)
        try writeFile(root: localRoot, relativePath: "TwilightPrincess.iso", content: "BIG_ISO", mtime: ts)
        try writeFile(root: localRoot, relativePath: "config.json", content: "{}", mtime: ts)
        try writeFile(root: localRoot, relativePath: "texture_replacements/GZ2E/tex.dds", content: "TEX", mtime: ts)
        try writeFile(root: localRoot, relativePath: "USA/Card A/01-GZ2E-gczelda2.gci", content: "REAL_SAVE", mtime: ts)

        let result = try CloudSaveSyncEngine.sync(
            enabled: true,
            localRoot: localRoot,
            cloudRoot: cloudRoot,
            backupRoot: backupRoot
        )

        XCTAssertEqual(result.pushed, ["USA/Card A/01-GZ2E-gczelda2.gci"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloudRoot.appendingPathComponent("TwilightPrincess.iso").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloudRoot.appendingPathComponent("config.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloudRoot.appendingPathComponent("texture_replacements/GZ2E/tex.dds").path))
    }

    func testPlaceholderFilenameUnwrapping() {
        let unwrapped = CloudSaveSyncEngine.logicalFilename(from: ".01-GZ2E-gczelda2.gci.icloud")
        XCTAssertEqual(unwrapped.name, "01-GZ2E-gczelda2.gci")
        XCTAssertTrue(unwrapped.isPlaceholder)

        let normal = CloudSaveSyncEngine.logicalFilename(from: "01-GZ2E-gczelda2.gci")
        XCTAssertEqual(normal.name, "01-GZ2E-gczelda2.gci")
        XCTAssertFalse(normal.isPlaceholder)
    }

    func testEqualMtimeDifferentContentIsSkippedWithoutOverwritingEitherSide() throws {
        let rel = "USA/Card A/01-GZ2E-gczelda2.gci"
        let ts = Date(timeIntervalSince1970: 1_700_005_000)

        try writeFile(root: localRoot, relativePath: rel, content: "LOCAL_VARIANT_A", mtime: ts)
        try writeFile(root: cloudRoot, relativePath: rel, content: "CLOUD_VARIANT_B", mtime: ts)

        let result = try CloudSaveSyncEngine.sync(
            enabled: true,
            localRoot: localRoot,
            cloudRoot: cloudRoot,
            backupRoot: backupRoot
        )

        XCTAssertEqual(result.skipped, [rel])
        XCTAssertTrue(result.pulled.isEmpty)
        XCTAssertTrue(result.pushed.isEmpty)
        XCTAssertEqual(try readString(root: localRoot, relativePath: rel), "LOCAL_VARIANT_A")
        XCTAssertEqual(try readString(root: cloudRoot, relativePath: rel), "CLOUD_VARIANT_B")
    }

    func testBackToBackSyncIsIdempotentAndPreservesMtime() throws {
        let rel = "USA/Card A/01-GZ2E-gczelda2.gci"
        let ts = Date(timeIntervalSince1970: 1_700_006_000)
        try writeFile(root: localRoot, relativePath: rel, content: "SAVE_V1", mtime: ts)

        let first = try CloudSaveSyncEngine.sync(
            enabled: true,
            localRoot: localRoot,
            cloudRoot: cloudRoot,
            backupRoot: backupRoot
        )
        XCTAssertEqual(first.pushed, [rel])

        let cloudAttrs = try FileManager.default.attributesOfItem(atPath: cloudRoot.appendingPathComponent(rel).path)
        let cloudMtime = try XCTUnwrap(cloudAttrs[.modificationDate] as? Date)
        XCTAssertEqual(cloudMtime.timeIntervalSince1970, ts.timeIntervalSince1970, accuracy: 2.0)

        let second = try CloudSaveSyncEngine.sync(
            enabled: true,
            localRoot: localRoot,
            cloudRoot: cloudRoot,
            backupRoot: backupRoot
        )
        XCTAssertTrue(second.pushed.isEmpty)
        XCTAssertTrue(second.pulled.isEmpty)
        XCTAssertEqual(second.unchanged, [rel])
    }

    func testMissingCloudFolderThrowsFolderUnavailable() {
        let missing = tempRoot.appendingPathComponent("does-not-exist", isDirectory: true)
        XCTAssertThrowsError(
            try CloudSaveSyncEngine.sync(
                enabled: true,
                localRoot: localRoot,
                cloudRoot: missing,
                backupRoot: backupRoot
            )
        ) { error in
            guard case CloudSaveSyncError.folderUnavailable = error else {
                return XCTFail("Expected folderUnavailable, got \(error)")
            }
        }
    }

    func testRawCardModsSidecarDirectoryIsSynced() throws {
        let rel = "MemoryCardA.USA.raw.mods/patch.bin"
        let ts = Date(timeIntervalSince1970: 1_700_007_000)
        try writeFile(root: localRoot, relativePath: rel, content: "MOD_DATA", mtime: ts)

        let result = try CloudSaveSyncEngine.sync(
            enabled: true,
            localRoot: localRoot,
            cloudRoot: cloudRoot,
            backupRoot: backupRoot
        )
        XCTAssertEqual(result.pushed, [rel])
        XCTAssertEqual(try readString(root: cloudRoot, relativePath: rel), "MOD_DATA")
    }

    func testCloudSaveCoordinatorSyncIfLocalChangedOnlySyncsOnMutation() async throws {
        let suiteName = "test.dusklight.cloudCoordinator.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CloudSaveBookmarkStore(defaults: defaults, keyPrefix: "test.cloud")
        try store.storeFolder(cloudRoot)
        store.isEnabled = true

        let coordinator = CloudSaveCoordinator(store: store, localRoot: localRoot, backupRoot: backupRoot)

        // No local saves yet -> syncIfLocalChanged returns nil.
        let initial = try await coordinator.syncIfLocalChanged()
        XCTAssertNil(initial)

        // Writing a local save triggers a sync.
        let rel = "USA/Card A/01-GZ2E-gczelda2.gci"
        let t1 = Date(timeIntervalSince1970: 1_700_008_000)
        try writeFile(root: localRoot, relativePath: rel, content: "SAVE_1", mtime: t1)
        let synced1 = try await coordinator.syncIfLocalChanged()
        XCTAssertEqual(synced1?.pushed, [rel])

        // Polling again without changes is a no-op (returns nil).
        let noop = try await coordinator.syncIfLocalChanged()
        XCTAssertNil(noop)

        // Updating local save triggers another sync.
        let t2 = Date(timeIntervalSince1970: 1_700_008_120)
        try writeFile(root: localRoot, relativePath: rel, content: "SAVE_2_UPDATED", mtime: t2)
        let synced2 = try await coordinator.syncIfLocalChanged()
        XCTAssertEqual(synced2?.pushed, [rel])
        XCTAssertEqual(try readString(root: cloudRoot, relativePath: rel), "SAVE_2_UPDATED")
    }

    func testTexturePackDisabledAndModImportStagingAreNeverSynced() throws {
        let ts = Date(timeIntervalSince1970: 1_700_005_000)
        try writeFile(root: localRoot, relativePath: "texture_replacements_disabled/Pack/tex1_32x32_0123456789abcdef_5.dds", content: "TEX", mtime: ts)
        try writeFile(root: localRoot, relativePath: ".mod-import-staging/ABC/Pack/tex1_32x32_0123456789abcdef_5.dds", content: "TEX", mtime: ts)
        try writeFile(root: localRoot, relativePath: "mods/HenrikosTP4K_4.0d_4K/tex.dds", content: "TEX", mtime: ts)
        try writeFile(root: cloudRoot, relativePath: "texture_replacements_disabled/CloudPack/a.dds", content: "CLOUD", mtime: ts)
        try writeFile(root: cloudRoot, relativePath: ".mod-import-staging/DEF/x.dds", content: "CLOUD", mtime: ts)
        try writeFile(root: localRoot, relativePath: "USA/Card A/01-GZ2E-gczelda2.gci", content: "REAL_SAVE", mtime: ts)

        let discovered = CloudSaveSyncEngine.discoverSaveRelativePaths(in: localRoot, includeCloudPlaceholders: true)
        XCTAssertEqual(discovered, ["USA/Card A/01-GZ2E-gczelda2.gci"])

        let result = try CloudSaveSyncEngine.sync(enabled: true, localRoot: localRoot, cloudRoot: cloudRoot, backupRoot: backupRoot)
        XCTAssertEqual(result.pushed, ["USA/Card A/01-GZ2E-gczelda2.gci"])
        XCTAssertTrue(result.pulled.isEmpty)
        // The cloud root only holds the files the test put there itself.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cloudRoot.appendingPathComponent("texture_replacements_disabled").path), ["CloudPack"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cloudRoot.appendingPathComponent(".mod-import-staging").path), ["DEF"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloudRoot.appendingPathComponent("mods").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: localRoot.appendingPathComponent("texture_replacements_disabled/CloudPack").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: localRoot.appendingPathComponent(".mod-import-staging/DEF").path))
        XCTAssertEqual(try readString(root: cloudRoot, relativePath: "texture_replacements_disabled/CloudPack/a.dds"), "CLOUD")
    }
}
