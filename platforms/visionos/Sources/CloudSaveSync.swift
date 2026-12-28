import CryptoKit
import Foundation
import os

private let cloudSaveLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.twilitrealm.dusk.vision", category: "CloudSaves")

public enum CloudSaveSyncReason: String, Sendable {
    case launch
    case manual
    case foreground
    case background
    case saveChanged
    case quit
    case folderSelected
    case enabled
}

public struct CloudSaveSyncResult: Equatable, Sendable {
    public let enabled: Bool
    public let pulled: [String]
    public let pushed: [String]
    public let unchanged: [String]
    public let skipped: [String]
    public let timestamp: Date

    public init(
        enabled: Bool,
        pulled: [String] = [],
        pushed: [String] = [],
        unchanged: [String] = [],
        skipped: [String] = [],
        timestamp: Date = Date()
    ) {
        self.enabled = enabled
        self.pulled = pulled
        self.pushed = pushed
        self.unchanged = unchanged
        self.skipped = skipped
        self.timestamp = timestamp
    }

    public var didTransfer: Bool {
        !pulled.isEmpty || !pushed.isEmpty
    }

    public var summary: String {
        guard enabled else { return "Disabled" }
        var parts: [String] = []
        if !pulled.isEmpty {
            parts.append("Downloaded \(pulled.count) \(pulled.count == 1 ? "save" : "saves")")
        }
        if !pushed.isEmpty {
            parts.append("Uploaded \(pushed.count) \(pushed.count == 1 ? "save" : "saves")")
        }
        if !skipped.isEmpty {
            parts.append("Skipped \(skipped.count) tied")
        }
        if parts.isEmpty {
            if unchanged.isEmpty {
                return "Up to date (no saves yet)"
            }
            return "Up to date (\(unchanged.count) \(unchanged.count == 1 ? "save" : "saves"))"
        }
        return parts.joined(separator: ", ")
    }
}

public enum CloudSaveSyncError: LocalizedError {
    case bookmarkCreationFailed(String)
    case bookmarkStale(String)
    case folderUnavailable(String)
    case ubiquitousDownloadFailed(String)
    case coordinationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .bookmarkCreationFailed(let msg): return msg
        case .bookmarkStale(let msg): return msg
        case .folderUnavailable(let msg): return msg
        case .ubiquitousDownloadFailed(let msg): return msg
        case .coordinationFailed(let msg): return msg
        }
    }
}

/// Persists the user's Cloud Saves toggle and security-scoped folder bookmark.
/// Adapted from NxNative's CloudSaves.m:
/// - Bookmarks are created while holding startAccessingSecurityScopedResource()
///   and immediately round-trip verified before storing.
/// - Stale bookmarks are refreshed automatically when still resolvable, or reported
///   as expired when a re-signed build can no longer resolve them.
public final class CloudSaveBookmarkStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let enabledKey: String
    private let bookmarkKey: String
    private let folderNameKey: String

    public init(
        defaults: UserDefaults = .standard,
        keyPrefix: String = "dusklight.cloudSaves"
    ) {
        self.defaults = defaults
        self.enabledKey = "\(keyPrefix).enabled"
        self.bookmarkKey = "\(keyPrefix).bookmark"
        self.folderNameKey = "\(keyPrefix).folderName"
    }

    public var isEnabled: Bool {
        get { defaults.bool(forKey: enabledKey) }
        set { defaults.set(newValue, forKey: enabledKey) }
    }

    public var hasBookmark: Bool {
        guard let data = defaults.data(forKey: bookmarkKey) else { return false }
        return !data.isEmpty
    }

    public var folderDisplayName: String? {
        defaults.string(forKey: folderNameKey)
    }

    /// Creates a security-scoped bookmark while holding access and verifies it resolves back.
    @discardableResult
    public func storeFolder(_ url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }

        let bookmark: Data
        do {
            bookmark = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            throw CloudSaveSyncError.bookmarkCreationFailed(
                "Could not save access to \(url.lastPathComponent): \(error.localizedDescription)"
            )
        }

        // Verify the bookmark resolves before persisting (matches NxNative dm_store_cloud_saves).
        var verifyStale = false
        do {
            _ = try URL(
                resolvingBookmarkData: bookmark,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &verifyStale
            )
        } catch {
            throw CloudSaveSyncError.bookmarkCreationFailed(
                "Bookmark verification failed for \(url.lastPathComponent): \(error.localizedDescription)"
            )
        }

        let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        defaults.set(bookmark, forKey: bookmarkKey)
        defaults.set(name, forKey: folderNameKey)
        cloudSaveLog.info("Stored cloud save folder bookmark: \(name, privacy: .public)")
        return name
    }

    public func clearFolder() {
        defaults.removeObject(forKey: bookmarkKey)
        defaults.removeObject(forKey: folderNameKey)
    }

    /// Resolves the stored bookmark, refreshing it if stale.
    public func resolveFolder() -> (url: URL?, isStale: Bool, error: String?) {
        guard let bookmark = defaults.data(forKey: bookmarkKey), !bookmark.isEmpty else {
            return (nil, false, nil)
        }

        var isStale = false
        do {
            let url = try URL(
                resolvingBookmarkData: bookmark,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            if isStale {
                let scoped = url.startAccessingSecurityScopedResource()
                defer {
                    if scoped { url.stopAccessingSecurityScopedResource() }
                }
                if let refreshed = try? url.bookmarkData(
                    options: [],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                ) {
                    defaults.set(refreshed, forKey: bookmarkKey)
                }
            }
            let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
            if defaults.string(forKey: folderNameKey) != name {
                defaults.set(name, forKey: folderNameKey)
            }
            return (url, isStale, nil)
        } catch {
            cloudSaveLog.error("Cloud save bookmark failed to resolve: \(error.localizedDescription, privacy: .public)")
            return (nil, true, "Cloud folder access expired. Please select the folder again.")
        }
    }
}

/// Core local-vs-cloud save synchronization engine for Dusklight on visionOS.
///
/// Only syncs Dusklight's GameCube memory card save files under Documents:
/// - GCI folder saves (default CARD_GCIFOLDER mode): {USA,EUR,JAP}/{Card A,Card B}/*.gci
/// - Root .gci files (if any)
/// - Raw memory card images (CARD_RAWIMAGE mode): MemoryCard{A,B}.{USA,EUR,JAP}.raw
/// - Optional raw card mod sidecars: MemoryCard{A,B}.{USA,EUR,JAP}.raw.mods/*
///
/// Never syncs disc images (.iso/.rvz/.gcm), texture_replacements/, shader caches, or config files.
/// Also never syncs mods/, texture_replacements_disabled/, or .mod-import-staging/: only the save
/// locations listed above are discovered, so these folders are excluded by construction.
public enum CloudSaveSyncEngine {
    private static let regions = ["USA", "EUR", "JAP"]
    private static let cardSlots = ["Card A", "Card B"]
    private static let mtimeEpsilon: TimeInterval = 0.001

    /// Strips iCloud placeholder framing (".<name>.icloud") to recover the logical filename.
    public static func logicalFilename(from diskFilename: String) -> (name: String, isPlaceholder: Bool) {
        if diskFilename.hasPrefix("."),
           diskFilename.hasSuffix(".icloud"),
           diskFilename.count > ".icloud".count + 1 {
            let start = diskFilename.index(after: diskFilename.startIndex)
            let end = diskFilename.index(diskFilename.endIndex, offsetBy: -".icloud".count)
            return (String(diskFilename[start..<end]), true)
        }
        return (diskFilename, false)
    }

    /// True if a filename inside a Card A/B directory (or root) is a GCI save file.
    private static func isGciSaveFilename(_ name: String) -> Bool {
        guard !name.hasPrefix(".") else { return false }
        return name.lowercased().hasSuffix(".gci")
    }

    /// True if a filename at the root is a Dusklight raw GameCube memory card image.
    private static func isRawMemoryCardFilename(_ name: String) -> Bool {
        guard !name.hasPrefix(".") else { return false }
        return name.hasPrefix("MemoryCard") && name.lowercased().hasSuffix(".raw")
    }

    /// True if a directory name at the root is a Dusklight raw card mod sidecar folder.
    private static func isRawCardModsDirName(_ name: String) -> Bool {
        guard !name.hasPrefix(".") else { return false }
        return name.hasPrefix("MemoryCard") && name.lowercased().hasSuffix(".raw.mods")
    }

    /// Discovers relative paths of all Dusklight save files under `root`.
    public static func discoverSaveRelativePaths(
        in root: URL,
        includeCloudPlaceholders: Bool,
        fileManager: FileManager = .default
    ) -> [String] {
        var found = Set<String>()

        // 1. GCI folder mode (default in Dusklight/Aurora): {USA,EUR,JAP}/{Card A,Card B}/*.gci
        for region in regions {
            for slot in cardSlots {
                let cardDir = root.appendingPathComponent(region, isDirectory: true)
                    .appendingPathComponent(slot, isDirectory: true)
                guard let entries = try? fileManager.contentsOfDirectory(atPath: cardDir.path) else {
                    continue
                }
                for entry in entries {
                    let (logical, isPlaceholder) = logicalFilename(from: entry)
                    if isPlaceholder && !includeCloudPlaceholders { continue }
                    guard isGciSaveFilename(logical) else { continue }
                    found.insert("\(region)/\(slot)/\(logical)")
                }
            }
        }

        // 2. Root-level raw memory card images, root .gci files, and MemoryCard*.raw.mods/ sidecars
        if let rootEntries = try? fileManager.contentsOfDirectory(atPath: root.path) {
            for entry in rootEntries {
                let (logical, isPlaceholder) = logicalFilename(from: entry)
                if isPlaceholder && !includeCloudPlaceholders { continue }

                if isRawMemoryCardFilename(logical) || isGciSaveFilename(logical) {
                    found.insert(logical)
                } else if !isPlaceholder && isRawCardModsDirName(logical) {
                    let modsDir = root.appendingPathComponent(logical, isDirectory: true)
                    var isDir: ObjCBool = false
                    if fileManager.fileExists(atPath: modsDir.path, isDirectory: &isDir), isDir.boolValue,
                       let modEntries = try? fileManager.contentsOfDirectory(atPath: modsDir.path) {
                        for modEntry in modEntries {
                            let (modLogical, modPlaceholder) = logicalFilename(from: modEntry)
                            if modPlaceholder && !includeCloudPlaceholders { continue }
                            guard !modLogical.hasPrefix("."), !modLogical.hasSuffix(".tmp") else { continue }
                            found.insert("\(logical)/\(modLogical)")
                        }
                    }
                }
            }
        }

        return found.sorted()
    }

    /// Lightweight metadata fingerprint of local save files (for background change detection).
    public static func localSaveFingerprint(
        in localRoot: URL,
        fileManager: FileManager = .default
    ) -> String {
        let paths = discoverSaveRelativePaths(in: localRoot, includeCloudPlaceholders: false, fileManager: fileManager)
        return paths.map { rel in
            let url = localRoot.appendingPathComponent(rel)
            let attrs = try? fileManager.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
            let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(rel)|\(size)|\(String(format: "%.3f", mtime))"
        }.joined(separator: "\n")
    }

    /// Ensures an iCloud Drive placeholder (".<name>.icloud") is downloaded before reading.
    /// Adapted from NxNative's save_sync_apple.m front_save_sync_fetch().
    private static func materializeCloudFileIfNeeded(
        at url: URL,
        timeoutSeconds: TimeInterval,
        fileManager: FileManager = .default
    ) throws {
        if fileManager.fileExists(atPath: url.path) {
            return
        }
        let placeholder = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).icloud")
        guard fileManager.fileExists(atPath: placeholder.path) else {
            return
        }

        var downloadRequested = false
        do {
            try fileManager.startDownloadingUbiquitousItem(at: url)
            downloadRequested = true
        } catch {
            cloudSaveLog.warning("startDownloadingUbiquitousItem refused for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }

        guard downloadRequested else { return }

        let deadline = Date().addingTimeInterval(max(timeoutSeconds, 0.5))
        while !fileManager.fileExists(atPath: url.path) {
            var mutableURL = url
            mutableURL.removeAllCachedResourceValues()
            if let values = try? mutableURL.resourceValues(forKeys: [.ubiquitousItemDownloadingErrorKey]),
               let dlError = values.ubiquitousItemDownloadingError {
                throw CloudSaveSyncError.ubiquitousDownloadFailed(
                    "iCloud download failed for \(url.lastPathComponent): \(dlError.localizedDescription)"
                )
            }
            if Date() >= deadline {
                throw CloudSaveSyncError.ubiquitousDownloadFailed(
                    "Timed out waiting for iCloud to download \(url.lastPathComponent)."
                )
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
    }

    private static func coordinatedRead(
        at url: URL,
        fileManager: FileManager = .default
    ) throws -> (data: Data, mtime: Date) {
        var coordinatorError: NSError?
        var innerResult: Result<(Data, Date), Error>?

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { coordinatedURL in
            do {
                let data = try Data(contentsOf: coordinatedURL)
                let attrs = try fileManager.attributesOfItem(atPath: coordinatedURL.path)
                let mtime = (attrs[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
                innerResult = .success((data, mtime))
            } catch {
                innerResult = .failure(error)
            }
        }

        if let coordinatorError {
            throw CloudSaveSyncError.coordinationFailed(
                "Cloud read failed for \(url.lastPathComponent): \(coordinatorError.localizedDescription)"
            )
        }
        switch innerResult {
        case .success(let pair): return pair
        case .failure(let error): throw error
        case nil:
            throw CloudSaveSyncError.coordinationFailed("Cloud read produced no result for \(url.lastPathComponent).")
        }
    }

    private static func coordinatedAtomicWrite(
        data: Data,
        mtime: Date,
        to url: URL,
        fileManager: FileManager = .default
    ) throws {
        let parent = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)

        var coordinatorError: NSError?
        var innerError: Error?

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinatorError) { coordinatedURL in
            do {
                try data.write(to: coordinatedURL, options: .atomic)
                try? fileManager.setAttributes([.modificationDate: mtime], ofItemAtPath: coordinatedURL.path)
            } catch {
                innerError = error
            }
        }

        if let coordinatorError {
            throw CloudSaveSyncError.coordinationFailed(
                "Cloud write failed for \(url.lastPathComponent): \(coordinatorError.localizedDescription)"
            )
        }
        if let innerError {
            throw innerError
        }
    }

    private static func atomicLocalWrite(
        data: Data,
        mtime: Date,
        to url: URL,
        backupRoot: URL?,
        relativePath: String,
        fileManager: FileManager = .default
    ) throws {
        let parent = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)

        // Keep a safety backup outside Documents/ before overwriting an existing local save.
        if let backupRoot, fileManager.fileExists(atPath: url.path) {
            let backupURL = backupRoot.appendingPathComponent(relativePath + ".bak")
            try? fileManager.createDirectory(at: backupURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let existing = try? Data(contentsOf: url) {
                try? existing.write(to: backupURL, options: .atomic)
            }
        }

        try data.write(to: url, options: .atomic)
        try? fileManager.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
    }

    /// Synchronizes Dusklight save files between `localRoot` and `cloudRoot`.
    /// - Returns immediately as a no-op when `enabled == false`.
    public static func sync(
        enabled: Bool,
        localRoot: URL,
        cloudRoot: URL,
        backupRoot: URL? = nil,
        downloadTimeout: TimeInterval = 15,
        fileManager: FileManager = .default
    ) throws -> CloudSaveSyncResult {
        guard enabled else {
            return CloudSaveSyncResult(enabled: false)
        }

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: cloudRoot.path, isDirectory: &isDir), isDir.boolValue else {
            throw CloudSaveSyncError.folderUnavailable("Selected cloud folder is no longer available.")
        }

        let localPaths = Set(discoverSaveRelativePaths(in: localRoot, includeCloudPlaceholders: false, fileManager: fileManager))
        let cloudPaths = Set(discoverSaveRelativePaths(in: cloudRoot, includeCloudPlaceholders: true, fileManager: fileManager))
        let allPaths = localPaths.union(cloudPaths).sorted()

        var pulled: [String] = []
        var pushed: [String] = []
        var unchanged: [String] = []
        var skipped: [String] = []

        for relPath in allPaths {
            let localURL = localRoot.appendingPathComponent(relPath)
            let cloudURL = cloudRoot.appendingPathComponent(relPath)
            let hasLocal = localPaths.contains(relPath) && fileManager.fileExists(atPath: localURL.path)
            let hasCloud = cloudPaths.contains(relPath)

            if hasCloud {
                try materializeCloudFileIfNeeded(at: cloudURL, timeoutSeconds: downloadTimeout, fileManager: fileManager)
            }
            let cloudExistsNow = fileManager.fileExists(atPath: cloudURL.path)

            if hasLocal && !cloudExistsNow {
                // Missing in cloud -> push local to cloud
                let localData = try Data(contentsOf: localURL)
                let attrs = try fileManager.attributesOfItem(atPath: localURL.path)
                let localMtime = (attrs[.modificationDate] as? Date) ?? Date()
                try coordinatedAtomicWrite(data: localData, mtime: localMtime, to: cloudURL, fileManager: fileManager)
                pushed.append(relPath)
            } else if !hasLocal && cloudExistsNow {
                // Missing locally -> pull cloud to local
                let (cloudData, cloudMtime) = try coordinatedRead(at: cloudURL, fileManager: fileManager)
                try atomicLocalWrite(
                    data: cloudData,
                    mtime: cloudMtime,
                    to: localURL,
                    backupRoot: backupRoot,
                    relativePath: relPath,
                    fileManager: fileManager
                )
                pulled.append(relPath)
            } else if hasLocal && cloudExistsNow {
                let localData = try Data(contentsOf: localURL)
                let localAttrs = try fileManager.attributesOfItem(atPath: localURL.path)
                let localMtime = (localAttrs[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
                let (cloudData, cloudMtime) = try coordinatedRead(at: cloudURL, fileManager: fileManager)

                let localDigest = SHA256.hash(data: localData)
                let cloudDigest = SHA256.hash(data: cloudData)

                if localDigest == cloudDigest {
                    unchanged.append(relPath)
                } else {
                    let delta = cloudMtime.timeIntervalSince(localMtime)
                    if delta > mtimeEpsilon {
                        // Cloud is newer -> overwrite local
                        try atomicLocalWrite(
                            data: cloudData,
                            mtime: cloudMtime,
                            to: localURL,
                            backupRoot: backupRoot,
                            relativePath: relPath,
                            fileManager: fileManager
                        )
                        pulled.append(relPath)
                    } else if delta < -mtimeEpsilon {
                        // Local is newer -> overwrite cloud
                        try coordinatedAtomicWrite(data: localData, mtime: localMtime, to: cloudURL, fileManager: fileManager)
                        pushed.append(relPath)
                    } else {
                        // Different content with identical timestamp: leave both intact
                        skipped.append(relPath)
                    }
                }
            }
        }

        return CloudSaveSyncResult(
            enabled: true,
            pulled: pulled,
            pushed: pushed,
            unchanged: unchanged,
            skipped: skipped,
            timestamp: Date()
        )
    }
}

/// Serializes cloud save sync operations off the main thread.
public actor CloudSaveCoordinator {
    private let store: CloudSaveBookmarkStore
    private let localRoot: URL
    private let backupRoot: URL?
    private var lastLocalFingerprint: String = ""

    public init(
        store: CloudSaveBookmarkStore = CloudSaveBookmarkStore(),
        localRoot: URL? = nil,
        backupRoot: URL? = nil
    ) {
        self.store = store
        let fm = FileManager.default
        self.localRoot = localRoot
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        self.backupRoot = backupRoot
            ?? fm.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("CloudSaveBackups", isDirectory: true)
    }

    public func syncNow(reason: CloudSaveSyncReason, downloadTimeout: TimeInterval = 15) throws -> CloudSaveSyncResult {
        guard store.isEnabled else {
            return CloudSaveSyncResult(enabled: false)
        }
        let resolved = store.resolveFolder()
        if let err = resolved.error {
            throw CloudSaveSyncError.bookmarkStale(err)
        }
        guard let cloudURL = resolved.url else {
            throw CloudSaveSyncError.folderUnavailable("No cloud save folder selected.")
        }

        let scoped = cloudURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { cloudURL.stopAccessingSecurityScopedResource() }
        }

        let result = try CloudSaveSyncEngine.sync(
            enabled: true,
            localRoot: localRoot,
            cloudRoot: cloudURL,
            backupRoot: backupRoot,
            downloadTimeout: downloadTimeout
        )
        lastLocalFingerprint = CloudSaveSyncEngine.localSaveFingerprint(in: localRoot)
        cloudSaveLog.info("Cloud save sync (\(reason.rawValue, privacy: .public)): \(result.summary, privacy: .public)")
        return result
    }

    /// Lightweight periodic poll: only syncs if a local save file changed since the last sync.
    public func syncIfLocalChanged() throws -> CloudSaveSyncResult? {
        guard store.isEnabled, store.hasBookmark else { return nil }
        let current = CloudSaveSyncEngine.localSaveFingerprint(in: localRoot)
        guard !current.isEmpty, current != lastLocalFingerprint else {
            return nil
        }
        return try syncNow(reason: .saveChanged, downloadTimeout: 10)
    }
}
