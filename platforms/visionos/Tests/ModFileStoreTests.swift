import Compression
import XCTest
@testable import DusklightVision

/// Records engine calls so tests can check reload/enable wiring without a running engine.
final class FakeModEngine: ModEngineControlling, @unchecked Sendable {
    var available = false
    var started = false
    var exited = false
    var reloadCount = 0
    var registrations = 3
    var replacementsEnabled = true
    var modLoaded = true
    var setCalls: [(String, Bool)] = []
    var storedEnabled: [String: Bool] = [:]

    var engineCommandsAvailable: Bool { available }
    var engineExited: Bool { exited }
    var engineWasStarted: Bool { started }

    func reloadTextureReplacements(timeout: TimeInterval) -> TextureReloadOutcome {
        reloadCount += 1
        guard available else { return TextureReloadOutcome(status: .engineNotRunning, registrationCount: 0, enabledInSettings: true) }
        return TextureReloadOutcome(status: .ok, registrationCount: registrations, enabledInSettings: replacementsEnabled)
    }
    func textureReplacementCount(timeout: TimeInterval) -> TextureReloadOutcome {
        guard available else { return TextureReloadOutcome(status: .engineNotRunning, registrationCount: 0, enabledInSettings: true) }
        return TextureReloadOutcome(status: .ok, registrationCount: registrations, enabledInSettings: replacementsEnabled)
    }
    func setModEnabled(id: String, enabled: Bool, timeout: TimeInterval) -> ModEngineStateOutcome {
        setCalls.append((id, enabled))
        guard available else { return ModEngineStateOutcome(status: .engineNotRunning, loaded: false, enabled: enabled, active: false) }
        storedEnabled[id] = enabled
        return ModEngineStateOutcome(status: .ok, loaded: modLoaded, enabled: enabled, active: enabled && modLoaded)
    }
    func modState(id: String, timeout: TimeInterval) -> ModEngineStateOutcome {
        guard available else { return ModEngineStateOutcome(status: .engineNotRunning, loaded: false, enabled: true, active: false) }
        let e = storedEnabled[id] ?? true
        return ModEngineStateOutcome(status: .ok, loaded: modLoaded, enabled: e, active: e && modLoaded)
    }
}

final class ModFileStoreTests: XCTestCase {
    var root: URL!
    var docs: URL!
    var sources: URL!
    var store: ModFileStore!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("dus28-\(UUID().uuidString)", isDirectory: true)
        docs = root.appendingPathComponent("Documents", isDirectory: true)
        sources = root.appendingPathComponent("Sources", isDirectory: true)
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        try fm.createDirectory(at: sources, withIntermediateDirectories: true)
        store = ModFileStore(documentsDirectory: docs)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    // MARK: helpers

    @discardableResult
    func write(_ relative: String, _ content: String = "data", in base: URL) throws -> URL {
        let url = base.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url
    }

    func makeTexturePack(_ name: String, files: [String] = ["GZ2P01/tex1_32x32_0123456789abcdef_5.dds", "GZ2P01/sub/tex1_64x64_m_aaaaaaaaaaaaaaaa_bbbbbbbbbbbbbbbb_8.png"]) throws -> URL {
        let dir = sources.appendingPathComponent(name, isDirectory: true)
        for f in files { try write(f, "texture-\(f)", in: dir) }
        try write("readme.txt", "hello", in: dir)
        return dir
    }

    static let manifestJSON = #"{"id":"cool.mod_x","name":"Cool Mod","version":"1.2.3","author":"Hen","description":"Does things"}"#

    func makeModFolder(_ name: String, json: String = ModFileStoreTests.manifestJSON) throws -> URL {
        let dir = sources.appendingPathComponent(name, isDirectory: true)
        try write("mod.json", json, in: dir)
        try write("files/a.bin", "abc", in: dir)
        return dir
    }

    /// Builds a ZIP with stored or deflated entries.
    static func zip(_ entries: [(String, Data)], deflate: Bool) throws -> Data {
        var out = Data()
        var central = Data()
        func u16(_ v: Int) -> Data { Data([UInt8(v & 0xff), UInt8((v >> 8) & 0xff)]) }
        func u32(_ v: Int) -> Data { Data([UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)]) }
        for (name, content) in entries {
            let nameData = Data(name.utf8)
            var payload = content
            var method = 0
            if deflate && !content.isEmpty {
                var dst = Data(count: content.count + 1024)
                let n = dst.withUnsafeMutableBytes { d in
                    content.withUnsafeBytes { s in
                        compression_encode_buffer(d.bindMemory(to: UInt8.self).baseAddress!, d.count,
                                                  s.bindMemory(to: UInt8.self).baseAddress!, content.count, nil, COMPRESSION_ZLIB)
                    }
                }
                dst.count = n
                payload = dst
                method = 8
            }
            let offset = out.count
            out.append(u32(0x04034b50)); out.append(u16(20)); out.append(u16(0)); out.append(u16(method))
            out.append(u16(0)); out.append(u16(0)); out.append(u32(0))
            out.append(u32(payload.count)); out.append(u32(content.count))
            out.append(u16(nameData.count)); out.append(u16(0))
            out.append(nameData); out.append(payload)

            central.append(u32(0x02014b50)); central.append(u16(20)); central.append(u16(20)); central.append(u16(0)); central.append(u16(method))
            central.append(u16(0)); central.append(u16(0)); central.append(u32(0))
            central.append(u32(payload.count)); central.append(u32(content.count))
            central.append(u16(nameData.count)); central.append(u16(0)); central.append(u16(0))
            central.append(u16(0)); central.append(u16(0)); central.append(u32(0))
            central.append(u32(offset))
            central.append(nameData)
        }
        let cdOffset = out.count
        out.append(central)
        out.append(u32(0x06054b50)); out.append(u16(0)); out.append(u16(0))
        out.append(u16(entries.count)); out.append(u16(entries.count))
        out.append(u32(central.count)); out.append(u32(cdOffset)); out.append(u16(0))
        return out
    }

    func makeDusk(_ name: String, deflate: Bool, manifest: String? = ModFileStoreTests.manifestJSON) throws -> URL {
        var entries: [(String, Data)] = [("files/x.bin", Data("xyz".utf8))]
        if let manifest { entries.insert(("mod.json", Data(manifest.utf8)), at: 0) }
        let url = sources.appendingPathComponent(name)
        try Self.zip(entries, deflate: deflate).write(to: url)
        return url
    }

    func stagingLeftovers() -> [String] {
        (try? fm.contentsOfDirectory(atPath: store.stagingDirectory.path)) ?? []
    }

    // MARK: filename rules

    func testDolphinTextureNameRulesMatchAurora() {
        XCTAssertTrue(DolphinTextureName.isReplacementTexture("tex1_32x32_0123456789abcdef_5.dds"))
        XCTAssertTrue(DolphinTextureName.isReplacementTexture("TEX1_32x32_0123456789ABCDEF_5.DDS".replacingOccurrences(of: "TEX1", with: "tex1")))
        XCTAssertTrue(DolphinTextureName.isReplacementTexture("tex1_64x64_m_aaaaaaaaaaaaaaaa_bbbbbbbbbbbbbbbb_8.png"))
        XCTAssertTrue(DolphinTextureName.isReplacementTexture("tex1_64x64_$_8_arb.png"))
        XCTAssertFalse(DolphinTextureName.isReplacementTexture("tex1_32x32_0123456789abcdef_5.dds.icloud"))
        XCTAssertFalse(DolphinTextureName.isReplacementTexture("tex1_32x32_0123456789abcdef_5.jpg"))
        XCTAssertFalse(DolphinTextureName.isReplacementTexture("tex2_32x32_0123456789abcdef_5.dds"))
        XCTAssertFalse(DolphinTextureName.isReplacementTexture("tex1_32x32_nothex_5.dds"))
        XCTAssertFalse(DolphinTextureName.isReplacementTexture("tex1_32_0123456789abcdef_5.dds"))
        XCTAssertFalse(DolphinTextureName.isReplacementTexture("photo.png"))
        // Mip sidecars are skipped by Aurora's directory loader.
        XCTAssertFalse(DolphinTextureName.isReplacementTexture("tex1_32x32_0123456789abcdef_5_mip1.dds"))
        XCTAssertTrue(DolphinTextureName.isSidecarMip("tex1_32x32_0123456789abcdef_5_mip12"))
        XCTAssertFalse(DolphinTextureName.isSidecarMip("tex1_32x32_0123456789abcdef_5"))
    }

    // MARK: classification

    func testClassifyDuskArchiveStoredAndDeflated() throws {
        for deflate in [false, true] {
            let url = try makeDusk("Pack\(deflate).dusk", deflate: deflate)
            let c = try store.classify(url)
            XCTAssertEqual(c.kind, .duskArchive)
        }
    }

    func testClassifyDuskWithoutManifestIsRejected() throws {
        let url = try makeDusk("NoManifest.dusk", deflate: false, manifest: nil)
        XCTAssertThrowsError(try store.classify(url))
        let bad = sources.appendingPathComponent("Garbage.dusk")
        try Data("not a zip".utf8).write(to: bad)
        XCTAssertThrowsError(try store.classify(bad))
    }

    func testClassifyModFolder() throws {
        let dir = try makeModFolder("MyMod")
        XCTAssertEqual(try store.classify(dir).kind, .modFolder)
    }

    func testClassifyLooseTexturePackIncludingNested() throws {
        let dir = try makeTexturePack("HenrikosTP4K")
        let c = try store.classify(dir)
        XCTAssertEqual(c.kind, .texturePack)
        XCTAssertEqual(c.replacementTextureCount, 2)
    }

    func testClassifyModFolderWinsOverTextures() throws {
        let dir = try makeModFolder("Both")
        try write("textures/tex1_32x32_0123456789abcdef_5.dds", "t", in: dir)
        XCTAssertEqual(try store.classify(dir).kind, .modFolder)
    }

    func testClassifyUnrecognizedFolderAndFileRejected() throws {
        let dir = sources.appendingPathComponent("Random", isDirectory: true)
        try write("notes.txt", "x", in: dir)
        try write("image.png", "x", in: dir)
        XCTAssertThrowsError(try store.classify(dir))
        let file = try write("readme.txt", "x", in: sources)
        XCTAssertThrowsError(try store.classify(file))
    }

    // MARK: import

    func testImportTexturePackRoutesToTextureReplacementsAndVerifies() throws {
        let dir = try makeTexturePack("HenrikosTP4K")
        var progressUpdates: [ModImportProgress] = []
        let lock = NSLock()
        let outcome = try store.importItem(from: dir, progress: { p in lock.lock(); progressUpdates.append(p); lock.unlock() })
        XCTAssertEqual(outcome.kind, .texturePack)
        let dest = docs.appendingPathComponent("texture_replacements/HenrikosTP4K")
        XCTAssertEqual(outcome.destination.standardizedFileURL.path, dest.standardizedFileURL.path)
        XCTAssertTrue(fm.fileExists(atPath: dest.appendingPathComponent("GZ2P01/sub/tex1_64x64_m_aaaaaaaaaaaaaaaa_bbbbbbbbbbbbbbbb_8.png").path))
        XCTAssertTrue(fm.fileExists(atPath: dest.appendingPathComponent("readme.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("mods/HenrikosTP4K").path))
        XCTAssertEqual(outcome.fileCount, 3)
        XCTAssertEqual(progressUpdates.last?.filesCopied, 3)
        XCTAssertEqual(progressUpdates.last?.totalFiles, 3)
        XCTAssertEqual(progressUpdates.last?.bytesCopied, progressUpdates.last?.totalBytes)
        XCTAssertTrue(stagingLeftovers().isEmpty)
        let excluded = try dest.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        XCTAssertEqual(excluded, true)
    }

    func testImportModFolderAndDuskRouteToMods() throws {
        let folder = try makeModFolder("MyMod")
        let a = try store.importItem(from: folder)
        XCTAssertEqual(a.kind, .modFolder)
        XCTAssertTrue(fm.fileExists(atPath: docs.appendingPathComponent("mods/MyMod/mod.json").path))

        let dusk = try makeDusk("Cool.dusk", deflate: true)
        let b = try store.importItem(from: dusk)
        XCTAssertEqual(b.kind, .duskArchive)
        XCTAssertTrue(fm.fileExists(atPath: docs.appendingPathComponent("mods/Cool.dusk").path))
        XCTAssertEqual(try Data(contentsOf: docs.appendingPathComponent("mods/Cool.dusk")), try Data(contentsOf: dusk))
        let excluded = try docs.appendingPathComponent("mods/Cool.dusk").resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        XCTAssertEqual(excluded, true)
    }

    func testImportUnrecognizedCopiesNothing() throws {
        let dir = sources.appendingPathComponent("Random", isDirectory: true)
        try write("notes.txt", "x", in: dir)
        XCTAssertThrowsError(try store.importItem(from: dir))
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("mods/Random").path))
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements/Random").path))
        XCTAssertTrue(stagingLeftovers().isEmpty)
    }

    func testReimportReplacesExistingAndRemovesDisabledDuplicate() throws {
        let dir = try makeTexturePack("Pack")
        try store.importItem(from: dir)
        try store.setTexturePack(named: "Pack", enabled: false)
        XCTAssertTrue(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements_disabled/Pack").path))

        // New version with different content.
        try write("GZ2P01/tex1_16x16_0123456789abcdef_5.dds", "new-texture-content", in: dir)
        let outcome = try store.importItem(from: dir)
        XCTAssertEqual(outcome.fileCount, 4)
        XCTAssertTrue(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements/Pack/GZ2P01/tex1_16x16_0123456789abcdef_5.dds").path))
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements_disabled/Pack").path))
        XCTAssertTrue(stagingLeftovers().isEmpty)
        let leftovers = try fm.contentsOfDirectory(atPath: docs.appendingPathComponent("texture_replacements").path).filter { $0.hasPrefix(".replacing-") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testCancellationCleansStagingAndInstallsNothing() throws {
        let dir = try makeTexturePack("Pack")
        var checks = 0
        XCTAssertThrowsError(try store.importItem(from: dir, isCancelled: {
            checks += 1
            return checks > 2
        })) { error in
            XCTAssertEqual(error as? ModStoreError, .cancelled)
        }
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements/Pack").path))
        XCTAssertTrue(stagingLeftovers().isEmpty)
    }

    func testVerificationDetectsSizeMismatchAndPlaceholders() throws {
        let staged = root.appendingPathComponent("staged/Pack", isDirectory: true)
        let tex = "GZ2P01/tex1_32x32_0123456789abcdef_5.dds"
        try write(tex, "0123456789", in: staged)
        try write("readme.txt", "hello", in: staged)
        let classification = ModImportClassification(kind: .texturePack, itemName: "Pack", replacementTextureCount: 1)
        let sources = [
            ModFileStore.SourceFile(source: staged.appendingPathComponent(tex), relativePath: tex, size: 10),
            ModFileStore.SourceFile(source: staged.appendingPathComponent("readme.txt"), relativePath: "readme.txt", size: 5),
        ]
        // Complete copy verifies.
        XCTAssertNoThrow(try store.verifyStaging(staged, sources: sources, classification: classification))

        // Size mismatch: readme.txt is truncated.
        try write("readme.txt", "hel", in: staged)
        XCTAssertThrowsError(try store.verifyStaging(staged, sources: sources, classification: classification)) { error in
            guard case ModStoreError.incomplete(let m) = error else { return XCTFail("expected incomplete, got \(error)") }
            XCTAssertTrue(m.contains("copied incompletely (3 of 5 bytes)"), m)
        }
        try write("readme.txt", "hello", in: staged)

        // A leftover iCloud placeholder in staging means contents were not copied.
        let placeholder = try write("GZ2P01/.tex1_64x64_aaaaaaaaaaaaaaaa_5.dds.icloud", "stub", in: staged)
        XCTAssertThrowsError(try store.verifyStaging(staged, sources: sources, classification: classification)) { error in
            guard case ModStoreError.incomplete(let m) = error else { return XCTFail("expected incomplete, got \(error)") }
            XCTAssertTrue(m.contains("iCloud placeholder"), m)
        }
        try fm.removeItem(at: placeholder)

        // A missing file is detected.
        try fm.removeItem(at: staged.appendingPathComponent("readme.txt"))
        XCTAssertThrowsError(try store.verifyStaging(staged, sources: sources, classification: classification)) { error in
            guard case ModStoreError.incomplete = error else { return XCTFail("expected incomplete, got \(error)") }
        }
    }

    func testUnreadableSourceFileInstallsNothing() throws {
        let dir = try makeTexturePack("Pack")
        let victim = dir.appendingPathComponent("readme.txt")
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: victim.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: victim.path) }
        if fm.isReadableFile(atPath: victim.path) {
            throw XCTSkip("Running as a user that can read mode-000 files")
        }
        XCTAssertThrowsError(try store.importItem(from: dir))
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements/Pack").path))
        XCTAssertTrue(stagingLeftovers().isEmpty)
    }

    func testEvictedICloudPlaceholdersAreClassifiedByLogicalName() throws {
        // Every texture evicted: only ".name.icloud" placeholders remain.
        let dir = sources.appendingPathComponent("EvictedPack", isDirectory: true)
        try write("GZ2P01/.tex1_32x32_0123456789abcdef_5.dds.icloud", "stub", in: dir)
        try write("GZ2P01/sub/.tex1_64x64_m_aaaaaaaaaaaaaaaa_bbbbbbbbbbbbbbbb_8.png.icloud", "stub", in: dir)
        try write(".readme.txt.icloud", "stub", in: dir)
        XCTAssertEqual(store.countReplacementTextures(in: dir), 2)
        let c = try store.classify(dir)
        XCTAssertEqual(c.kind, .texturePack)
        XCTAssertEqual(c.replacementTextureCount, 2)

        // Evicted mip sidecars and non-texture placeholders are not counted.
        let other = sources.appendingPathComponent("EvictedOther", isDirectory: true)
        try write(".tex1_32x32_0123456789abcdef_5_mip1.dds.icloud", "stub", in: other)
        try write(".notes.txt.icloud", "stub", in: other)
        XCTAssertEqual(store.countReplacementTextures(in: other), 0)
        XCTAssertThrowsError(try store.classify(other))
    }

    func testDuskExtensionIsCaseSensitiveLikeEngine() throws {
        let upper = try makeDusk("Cool.DUSK", deflate: false)
        XCTAssertThrowsError(try store.classify(upper))
        try fm.createDirectory(at: store.modsDirectory, withIntermediateDirectories: true)
        try Self.zip([("mod.json", Data(Self.manifestJSON.utf8))], deflate: false)
            .write(to: store.modsDirectory.appendingPathComponent("Upper.DUSK"))
        try Self.zip([("mod.json", Data(Self.manifestJSON.utf8))], deflate: false)
            .write(to: store.modsDirectory.appendingPathComponent("Lower.dusk"))
        let inv = store.discover()
        XCTAssertEqual(inv.mods.map(\.id), ["Lower.dusk"])
    }

    func testLongHexHashesMatchAurora() {
        XCTAssertTrue(DolphinTextureName.isReplacementTexture("tex1_32x32_0123456789abcdef0_5.dds"))
        XCTAssertTrue(DolphinTextureName.isReplacementTexture("tex1_32x32_1_5.dds"))
        XCTAssertFalse(DolphinTextureName.isReplacementTexture("tex1_32x32__5.dds"))
    }

    func testCancelRightBeforeCommitInstallsNothing() throws {
        let dir = try makeTexturePack("Pack")
        // Cancel only once verification has started (the last cancellation checks).
        var cancelled = false
        XCTAssertThrowsError(try store.importItem(from: dir, isCancelled: { cancelled }, progress: { p in
            if p.phase == "Verifying" { cancelled = true }
        })) { error in
            XCTAssertEqual(error as? ModStoreError, .cancelled)
        }
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements/Pack").path))
        XCTAssertTrue(stagingLeftovers().isEmpty)
    }

    func testCleanUpStagingRemovesReplacingLeftoversAndRestoresInterruptedReplace() throws {
        let tex = docs.appendingPathComponent("texture_replacements", isDirectory: true)
        let dis = docs.appendingPathComponent("texture_replacements_disabled", isDirectory: true)
        try write("Pack/a.dds", "new", in: tex)
        try write(".replacing-\(UUID().uuidString)-Pack/a.dds", "old", in: tex)
        try write(".replacing-\(UUID().uuidString)-Gone/a.dds", "old", in: dis)
        try write(".replacing-\(UUID().uuidString)-Mod/mod.json", "{}", in: store.modsDirectory)
        try write(".replacing-not-ours/x", "x", in: tex)
        store.cleanUpStaging()
        let texItems = try fm.contentsOfDirectory(atPath: tex.path).sorted()
        XCTAssertEqual(texItems, [".replacing-not-ours", "Pack"])
        XCTAssertEqual(try String(contentsOf: tex.appendingPathComponent("Pack/a.dds"), encoding: .utf8), "new")
        // Interrupted replace: original missing, so the old copy is restored.
        XCTAssertEqual(try String(contentsOf: dis.appendingPathComponent("Gone/a.dds"), encoding: .utf8), "old")
        XCTAssertTrue(fm.fileExists(atPath: store.modsDirectory.appendingPathComponent("Mod/mod.json").path))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: store.modsDirectory.path).contains { $0.hasPrefix(".replacing-") })
    }

    func testImportedItemIsExcludedFromBackup() throws {
        let outcome = try store.importItem(from: try makeTexturePack("Pack"))
        XCTAssertNil(outcome.backupExclusionWarning)
        XCTAssertEqual(try outcome.destination.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testPlaceholderLogicalName() {
        let p = URL(fileURLWithPath: "/x/Pack/.tex1_32x32_0123456789abcdef_5.dds.icloud")
        XCTAssertEqual(ModFileStore.logicalURL(forPlaceholder: p)?.lastPathComponent, "tex1_32x32_0123456789abcdef_5.dds")
        XCTAssertNil(ModFileStore.logicalURL(forPlaceholder: URL(fileURLWithPath: "/x/.DS_Store")))
    }

    func testCleanUpStagingRemovesLeftovers() throws {
        try write("abc/Pack/file.dds", "x", in: store.stagingDirectory)
        store.cleanUpStaging()
        XCTAssertFalse(fm.fileExists(atPath: store.stagingDirectory.path))
    }

    // MARK: enable / disable

    func testTexturePackDisableAndEnableMovesFolders() throws {
        try store.importItem(from: try makeTexturePack("Pack"))
        try store.setTexturePack(named: "Pack", enabled: false)
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements/Pack").path))
        XCTAssertTrue(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements_disabled/Pack/readme.txt").path))
        var inv = store.discover()
        XCTAssertEqual(inv.texturePacks.map(\.id), ["Pack"])
        XCTAssertEqual(inv.texturePacks.first?.enabled, false)

        // Disabling again is idempotent.
        try store.setTexturePack(named: "Pack", enabled: false)

        try store.setTexturePack(named: "Pack", enabled: true)
        XCTAssertTrue(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements/Pack/readme.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements_disabled/Pack").path))
        inv = store.discover()
        XCTAssertEqual(inv.texturePacks.first?.enabled, true)
        XCTAssertEqual(inv.texturePacks.first?.replacementTextureCount, 2)
        XCTAssertEqual(inv.texturePacks.first?.fileCount, 3)
    }

    func testTexturePackToggleConflictIsReportedAndKeepsBoth() throws {
        try store.importItem(from: try makeTexturePack("Pack"))
        try write("Pack/other.txt", "disabled copy", in: store.disabledTextureDirectory)
        XCTAssertThrowsError(try store.setTexturePack(named: "Pack", enabled: false)) { error in
            guard case ModStoreError.conflict = error else { return XCTFail("expected conflict, got \(error)") }
        }
        XCTAssertTrue(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements/Pack/readme.txt").path))
        XCTAssertEqual(try String(contentsOf: docs.appendingPathComponent("texture_replacements_disabled/Pack/other.txt"), encoding: .utf8), "disabled copy")
    }

    func testDeleteTexturePackRemovesEnabledOrDisabledCopy() throws {
        try store.importItem(from: try makeTexturePack("Pack"))
        try store.setTexturePack(named: "Pack", enabled: false)
        try store.deleteTexturePack(named: "Pack")
        XCTAssertTrue(store.discover().texturePacks.isEmpty)
    }

    // MARK: discovery & mod.json

    func testDiscoveryParsesManifestAndFlagsUnrecognizedFolders() throws {
        try store.importItem(from: try makeModFolder("MyMod"))
        try store.importItem(from: try makeDusk("Cool.dusk", deflate: false))
        // Kate's old partial texture pack folder sitting in Documents/mods.
        try write("HenrikosTP4K_4.0d_4K/tex1_32x32_0123456789abcdef_5.dds", "t", in: store.modsDirectory)
        try write("Junk/readme.txt", "x", in: store.modsDirectory)

        let inv = store.discover()
        XCTAssertEqual(inv.mods.map(\.id).sorted(), ["Cool.dusk", "MyMod"])
        for mod in inv.mods {
            XCTAssertEqual(mod.manifest?.id, "cool.mod_x")
            XCTAssertEqual(mod.manifest?.name, "Cool Mod")
            XCTAssertEqual(mod.manifest?.version, "1.2.3")
            XCTAssertEqual(mod.manifest?.author, "Hen")
            XCTAssertEqual(mod.manifest?.description, "Does things")
            XCTAssertTrue(mod.enabled)
        }
        XCTAssertEqual(inv.unrecognizedMods.map(\.id).sorted(), ["HenrikosTP4K_4.0d_4K", "Junk"])
        let henriko = inv.unrecognizedMods.first { $0.id == "HenrikosTP4K_4.0d_4K" }
        XCTAssertTrue(henriko?.reason.contains("replacement texture") ?? false)
    }

    func testInvalidManifestIsReportedNotInvented() throws {
        try write("Bad/mod.json", #"{"id":"Bad ID!"}"#, in: store.modsDirectory)
        let inv = store.discover()
        XCTAssertEqual(inv.mods.count, 1)
        XCTAssertNil(inv.mods[0].manifest)
        XCTAssertNotNil(inv.mods[0].manifestError)
    }

    func testManifestDefaults() throws {
        let m = try ModManifest.parse(Data(#"{"id":"abc"}"#.utf8), fallbackName: "Folder")
        XCTAssertEqual(m.name, "Folder")
        XCTAssertEqual(m.version, "?")
        XCTAssertEqual(m.author, "unknown")
    }

    func testModEnabledConfigKeyEscaping() {
        XCTAssertEqual(ModFileStore.escapeModIDForConfig("cool.mod_x"), "cool_mod__x")
        XCTAssertEqual(ModFileStore.modEnabledConfigKey(for: "cool.mod_x"), "mod.cool_mod__x.enabled")
    }

    func testModEnableStatePersistsInConfigJSON() throws {
        try store.importItem(from: try makeModFolder("MyMod"))
        try write("config.json", #"{"game.foo": 1}"#, in: docs)
        try store.writeModEnabledToConfig(id: "cool.mod_x", enabled: false)
        var inv = store.discover()
        XCTAssertEqual(inv.mods.first?.enabled, false)
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: store.configURL)) as? [String: Any]
        XCTAssertEqual(obj?["game.foo"] as? Int, 1, "other config keys preserved")
        XCTAssertEqual(obj?["mod.cool_mod__x.enabled"] as? Bool, false)

        try store.writeModEnabledToConfig(id: "cool.mod_x", enabled: true)
        inv = store.discover()
        XCTAssertEqual(inv.mods.first?.enabled, true)
    }

    // MARK: PlayerModel integration

    @MainActor
    func waitUntil(_ timeout: TimeInterval = 10, _ condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    @MainActor
    func testPlayerModelImportRoutesTexturePackAndReloadsEngineWhenRunning() async throws {
        let engine = FakeModEngine()
        engine.available = true
        engine.started = true
        let model = PlayerModel(guest: MockDusklightGuest(), documentsDirectoryURL: docs, modEngine: engine)
        let dir = try makeTexturePack("Pack")
        model.beginModImport(from: dir)
        await waitUntil { !model.isImportingMod && model.modImportSummary != nil || (!model.isImportingMod && model.modImportError != nil) }
        XCTAssertNil(model.modImportError)
        XCTAssertEqual(model.texturePacks.map(\.id), ["Pack"])
        XCTAssertEqual(engine.reloadCount, 1)
                XCTAssertTrue(model.modImportSummary?.contains("3 texture(s) registered") ?? false, model.modImportSummary ?? "nil")
        XCTAssertTrue(model.packagedMods.isEmpty)
    }

    @MainActor
    func testPlayerModelImportModDoesNotReloadTexturesAndUnrecognizedShowsError() async throws {
        let engine = FakeModEngine()
        let model = PlayerModel(guest: MockDusklightGuest(), documentsDirectoryURL: docs, modEngine: engine)
        model.beginModImport(from: try makeModFolder("MyMod"))
        await waitUntil { !model.isImportingMod && model.modImportSummary != nil || (!model.isImportingMod && model.modImportError != nil) }
        XCTAssertEqual(model.packagedMods.map(\.id), ["MyMod"])
        XCTAssertEqual(model.packagedMods.first?.manifest?.name, "Cool Mod")
        XCTAssertEqual(engine.reloadCount, 0)

        let bad = sources.appendingPathComponent("Random", isDirectory: true)
        try write("notes.txt", "x", in: bad)
        model.beginModImport(from: bad)
        await waitUntil { !model.isImportingMod && model.modImportSummary != nil || (!model.isImportingMod && model.modImportError != nil) }
        XCTAssertNotNil(model.modImportError)
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("mods/Random").path))
    }

    @MainActor
    func testPlayerModelTextureToggleMovesAndReloads() async throws {
        let engine = FakeModEngine()
        engine.available = true
        engine.started = true
        let model = PlayerModel(guest: MockDusklightGuest(), documentsDirectoryURL: docs, modEngine: engine)
        try store.importItem(from: try makeTexturePack("Pack"))
        model.setTexturePack(id: "Pack", enabled: false)
        await waitUntil { !model.modActionInProgress && model.texturePacks.first?.enabled == false }
        XCTAssertEqual(model.texturePacks.first?.enabled, false)
        XCTAssertEqual(engine.reloadCount, 1)
        XCTAssertTrue(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements_disabled/Pack").path))

        model.deleteTexturePack(id: "Pack")
        await waitUntil { !model.modActionInProgress && model.texturePacks.isEmpty }
        XCTAssertTrue(model.texturePacks.isEmpty)
        XCTAssertEqual(engine.reloadCount, 2)
    }

    @MainActor
    func testImportToggleAndDeleteAreMutuallyExclusive() async throws {
        let engine = FakeModEngine()
        engine.available = true
        engine.started = true
        let model = PlayerModel(guest: MockDusklightGuest(), documentsDirectoryURL: docs, modEngine: engine)
        try store.importItem(from: try makeTexturePack("Installed"))
        await waitUntil { model.texturePacks.map(\.id) == ["Installed"] }

        model.beginModImport(from: try makeTexturePack("NewPack"))
        XCTAssertTrue(model.isModOperationInProgress)
        XCTAssertTrue(model.isImportingMod)
        // While the import runs, toggles and deletes are refused.
        model.setTexturePack(id: "Installed", enabled: false)
        model.deleteTexturePack(id: "Installed")
        XCTAssertFalse(model.modActionInProgress)
        // A second import is refused too.
        model.beginModImport(from: try makeModFolder("MyMod"))
        XCTAssertNotNil(model.modImportError)
        await waitUntil { !model.isModOperationInProgress }
        XCTAssertNil(model.modImportError == nil ? nil : model.modImportError)
        XCTAssertEqual(model.texturePacks.first { $0.id == "Installed" }?.enabled, true, "toggle during import must not run")
        XCTAssertTrue(fm.fileExists(atPath: docs.appendingPathComponent("texture_replacements/Installed").path), "delete during import must not run")
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("mods/MyMod").path), "second import must not run")
        XCTAssertTrue(model.texturePacks.contains { $0.id == "NewPack" })

        // While a delete runs, an import is refused.
        model.deleteTexturePack(id: "Installed")
        XCTAssertTrue(model.modActionInProgress)
        XCTAssertTrue(model.isModOperationInProgress)
        model.beginModImport(from: try makeModFolder("MyMod"))
        XCTAssertFalse(model.isImportingMod)
        XCTAssertNotNil(model.modImportError)
        await waitUntil { !model.isModOperationInProgress }
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("mods/MyMod").path))
        XCTAssertFalse(model.texturePacks.contains { $0.id == "Installed" })
    }

    @MainActor
    func testPlayerModelModToggleUsesEngineWhenRunningAndConfigWhenNot() async throws {
        try store.importItem(from: try makeModFolder("MyMod"))

        let offline = FakeModEngine()
        let model = PlayerModel(guest: MockDusklightGuest(), documentsDirectoryURL: docs, modEngine: offline)
        model.setPackagedMod(id: "MyMod", enabled: false)
        await waitUntil { !model.modActionInProgress && model.packagedMods.first?.enabled == false }
        XCTAssertEqual(model.packagedMods.first?.enabled, false)
        XCTAssertTrue(offline.setCalls.isEmpty)
        XCTAssertEqual(store.readModEnabledStates()["mod.cool_mod__x.enabled"], false)

        let running = FakeModEngine()
        running.available = true
        running.started = true
        let model2 = PlayerModel(guest: MockDusklightGuest(), documentsDirectoryURL: docs, modEngine: running)
        model2.setPackagedMod(id: "MyMod", enabled: true)
        await waitUntil { !model2.modActionInProgress && running.setCalls.count == 1 }
        XCTAssertEqual(running.setCalls.first?.0, "cool.mod_x")
        XCTAssertEqual(running.setCalls.first?.1, true)
        // Engine owns config.json while running: Swift must not rewrite it.
        XCTAssertEqual(store.readModEnabledStates()["mod.cool_mod__x.enabled"], false)
    }
}
