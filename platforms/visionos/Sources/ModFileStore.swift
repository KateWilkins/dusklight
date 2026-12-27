import Foundation
import Compression

// MARK: - Aurora replacement filename rules

/// Mirrors aurora::texture::parse_replacement_filename and is_sidecar_mip
/// (extern/aurora/lib/gfx/texture_replacement.cpp) so the app classifies exactly the files
/// the engine would register from Documents/texture_replacements/.
enum DolphinTextureName {
    /// True if Aurora would consider this file name a replacement texture (not a mip sidecar).
    static func isReplacementTexture(_ filename: String) -> Bool {
        guard let parsed = parse(filename) else { return false }
        return !parsed.isSidecar
    }

    static func parse(_ filename: String) -> (isSidecar: Bool, ())? {
        let bytes = Array(filename.utf8)
        guard let dot = bytes.lastIndex(of: UInt8(ascii: ".")) else { return nil }
        let ext = String(decoding: bytes[(dot + 1)...], as: UTF8.self).lowercased()
        guard ext == "dds" || ext == "png" else { return nil }
        let stemBytes = Array(bytes[..<dot])
        let stem = String(decoding: stemBytes, as: UTF8.self)
        guard stem.hasPrefix("tex1_") else { return nil }

        // Split stem on '_' keeping empty parts, max 6 parts; more than 6 fails.
        var parts: [String] = []
        var current: [UInt8] = []
        for b in stemBytes {
            if b == UInt8(ascii: "_") {
                parts.append(String(decoding: current, as: UTF8.self))
                current.removeAll()
                if parts.count >= 6 { return nil }
            } else {
                current.append(b)
            }
        }
        parts.append(String(decoding: current, as: UTF8.self))
        guard parts.count >= 4, parts.count <= 6, parts[0] == "tex1" else { return nil }
        guard parseDimensions(parts[1]) else { return nil }

        var index = 2
        if parts[index] == "m" { index += 1 }
        var remaining = parts.count - index
        guard remaining == 2 || remaining == 3 else { return nil }

        if parts[index] != "$" && !isHex(parts[index]) { return nil }

        var formatPart = parts[parts.count - 1]
        if formatPart == "arb" {
            formatPart = parts[parts.count - 2]
            remaining -= 1
        }
        guard parseU32(formatPart) else { return nil }

        if remaining == 3 {
            let tlut = parts[index + 1]
            if tlut != "$" && !isHex(tlut) { return nil }
        }
        return (isSidecarMip(stem), ())
    }

    static func isSidecarMip(_ stem: String) -> Bool {
        let chars = Array(stem.utf8)
        var i = chars.count
        while i > 0, chars[i - 1] >= UInt8(ascii: "0"), chars[i - 1] <= UInt8(ascii: "9") { i -= 1 }
        let tag = Array("_mip".utf8)
        if i == chars.count || i < tag.count { return false }
        return Array(chars[(i - tag.count)..<i]) == tag
    }

    private static func parseDimensions(_ text: String) -> Bool {
        guard let sep = text.firstIndex(of: "x") else { return false }
        return parseU32(String(text[..<sep])) && parseU32(String(text[text.index(after: sep)...]))
    }

    private static func parseU32(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return false }
        return UInt32(text) != nil
    }

    private static func isHex(_ text: String) -> Bool {
        // Aurora's parse_hex accepts any non-empty hex string (no 16-character cap).
        guard !text.isEmpty else { return false }
        return text.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66) || (b >= 0x41 && b <= 0x46)
        }
    }
}

// MARK: - Minimal ZIP reader (for mod.json inside .dusk archives)

enum ZipArchiveReader {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    enum ZipError: LocalizedError {
        case notZip
        case unsupported(String)
        case corrupt(String)

        var errorDescription: String? {
            switch self {
            case .notZip: return "The file is not a valid .dusk (ZIP) archive."
            case .unsupported(let m), .corrupt(let m): return m
            }
        }
    }

    static func entries(in data: Data) throws -> [Entry] {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw ZipError.notZip }
        // Find End Of Central Directory (search backwards, comment up to 65535 bytes).
        var eocd = -1
        let minPos = max(0, bytes.count - 22 - 65535)
        var i = bytes.count - 22
        while i >= minPos {
            if u32(bytes, i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notZip }
        let count = Int(u16(bytes, eocd + 10))
        let cdOffset = Int(u32(bytes, eocd + 16))
        if count == 0xFFFF || cdOffset == 0xFFFFFFFF {
            throw ZipError.unsupported("ZIP64 .dusk archives are not supported by the importer.")
        }
        var result: [Entry] = []
        var p = cdOffset
        for _ in 0..<count {
            guard p + 46 <= bytes.count, u32(bytes, p) == 0x02014b50 else { throw ZipError.corrupt("Corrupt ZIP central directory.") }
            let method = u16(bytes, p + 10)
            let csize = Int(u32(bytes, p + 20))
            let usize = Int(u32(bytes, p + 24))
            let nameLen = Int(u16(bytes, p + 28))
            let extraLen = Int(u16(bytes, p + 30))
            let commentLen = Int(u16(bytes, p + 32))
            let local = Int(u32(bytes, p + 42))
            guard p + 46 + nameLen <= bytes.count else { throw ZipError.corrupt("Corrupt ZIP central directory.") }
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            result.append(Entry(name: name, method: method, compressedSize: csize, uncompressedSize: usize, localHeaderOffset: local))
            p += 46 + nameLen + extraLen + commentLen
        }
        return result
    }

    static func extract(_ entry: Entry, from data: Data) throws -> Data {
        let bytes = [UInt8](data)
        let p = entry.localHeaderOffset
        guard p + 30 <= bytes.count, u32(bytes, p) == 0x04034b50 else { throw ZipError.corrupt("Corrupt ZIP local header.") }
        let nameLen = Int(u16(bytes, p + 26))
        let extraLen = Int(u16(bytes, p + 28))
        let start = p + 30 + nameLen + extraLen
        guard start + entry.compressedSize <= bytes.count else { throw ZipError.corrupt("Truncated ZIP entry.") }
        let payload = Data(bytes[start..<(start + entry.compressedSize)])
        switch entry.method {
        case 0:
            return payload
        case 8:
            if entry.uncompressedSize == 0 { return Data() }
            var out = Data(count: entry.uncompressedSize)
            let written = out.withUnsafeMutableBytes { dst -> Int in
                payload.withUnsafeBytes { src -> Int in
                    compression_decode_buffer(
                        dst.bindMemory(to: UInt8.self).baseAddress!, entry.uncompressedSize,
                        src.bindMemory(to: UInt8.self).baseAddress!, payload.count,
                        nil, COMPRESSION_ZLIB)
                }
            }
            guard written == entry.uncompressedSize else { throw ZipError.corrupt("Could not decompress \(entry.name) in the archive.") }
            return out
        default:
            throw ZipError.unsupported("Unsupported ZIP compression method \(entry.method) for \(entry.name).")
        }
    }

    /// Reads a root-level file from the archive, or nil if absent.
    static func readRootFile(_ name: String, in url: URL) throws -> Data? {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        let all = try entries(in: data)
        guard let entry = all.first(where: { $0.name == name }) else { return nil }
        return try extract(entry, from: data)
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 {
        UInt16(b[i]) | (UInt16(b[i + 1]) << 8)
    }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
    }
}

// MARK: - mod.json metadata

struct ModManifest: Equatable, Sendable {
    let id: String
    let name: String
    let version: String
    let author: String
    let description: String

    /// Same rules as dusk::utils::is_valid_mod_id.
    static func isValidModID(_ id: String) -> Bool {
        guard !id.isEmpty, !id.hasPrefix("."), !id.hasSuffix("."), !id.contains("..") else { return false }
        return id.utf8.allSatisfy { b in
            (b >= 0x61 && b <= 0x7a) || (b >= 0x30 && b <= 0x39) || b == UInt8(ascii: "_") || b == UInt8(ascii: ".")
        }
    }

    /// Parses mod.json the way dusk::mods::load_manifest does (defaults for missing fields).
    static func parse(_ data: Data, fallbackName: String) throws -> ModManifest {
        let obj: Any
        do {
            obj = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ModStoreError.invalidManifest("mod.json is not valid JSON: \(error.localizedDescription)")
        }
        guard let dict = obj as? [String: Any] else {
            throw ModStoreError.invalidManifest("mod.json must be a JSON object.")
        }
        func str(_ key: String) -> String? {
            guard let v = dict[key] else { return nil }
            guard let s = v as? String else { return nil }
            return s
        }
        for key in ["id", "name", "version", "author", "description"] where dict[key] != nil && !(dict[key] is String) {
            throw ModStoreError.invalidManifest("mod.json field \"\(key)\" must be a string.")
        }
        let id = str("id") ?? ""
        guard isValidModID(id) else {
            throw ModStoreError.invalidManifest("Invalid mod ID '\(id)' in mod.json.")
        }
        var name = str("name") ?? ""
        if name.isEmpty { name = fallbackName }
        var version = str("version") ?? ""
        if version.isEmpty { version = "?" }
        var author = str("author") ?? ""
        if author.isEmpty { author = "unknown" }
        return ModManifest(id: id, name: name, version: version, author: author, description: str("description") ?? "")
    }
}

// MARK: - Errors

enum ModStoreError: LocalizedError, Equatable {
    case unrecognized(String)
    case invalidManifest(String)
    case copyFailed(String)
    case incomplete(String)
    case conflict(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unrecognized(let m), .invalidManifest(let m), .copyFailed(let m), .incomplete(let m), .conflict(let m):
            return m
        case .cancelled:
            return "Import cancelled."
        }
    }
}

// MARK: - Classification

enum ModImportKind: Equatable, Sendable {
    case duskArchive
    case modFolder
    case texturePack
}

struct ModImportClassification: Equatable, Sendable {
    let kind: ModImportKind
    let itemName: String
    /// Number of Aurora replacement textures found (texture packs only).
    let replacementTextureCount: Int
}

// MARK: - Progress

struct ModImportProgress: Equatable, Sendable {
    var itemName: String
    var filesCopied: Int
    var totalFiles: Int
    var bytesCopied: Int64
    var totalBytes: Int64
    var phase: String

    var fraction: Double {
        if totalBytes > 0 { return min(1, Double(bytesCopied) / Double(totalBytes)) }
        if totalFiles > 0 { return min(1, Double(filesCopied) / Double(totalFiles)) }
        return 0
    }
}

// MARK: - Discovered items

struct TexturePackInfo: Equatable, Identifiable, Sendable {
    /// Folder name.
    let id: String
    let url: URL
    let enabled: Bool
    let fileCount: Int
    let replacementTextureCount: Int
    let sizeBytes: Int64
}

enum PackagedModSource: Equatable, Sendable {
    case duskArchive
    case modFolder
}

struct PackagedModInfo: Equatable, Identifiable, Sendable {
    /// Path-based identifier (folder or file name).
    let id: String
    let url: URL
    let source: PackagedModSource
    /// nil when mod.json could not be parsed; manifestError explains why.
    let manifest: ModManifest?
    let manifestError: String?
    /// Configured enabled state (mod.<escaped_id>.enabled, default true). Meaningless if manifest is nil.
    var enabled: Bool
    /// nil when the engine is not running or the state could not be read.
    var loadedInEngine: Bool?
    var activeInEngine: Bool?
}

struct UnrecognizedItem: Equatable, Identifiable, Sendable {
    let id: String
    let url: URL
    let reason: String
}

struct ModInventory: Equatable, Sendable {
    var texturePacks: [TexturePackInfo] = []
    var mods: [PackagedModInfo] = []
    var unrecognizedMods: [UnrecognizedItem] = []
}

// MARK: - Store

/// Owns Documents/mods, Documents/texture_replacements, Documents/texture_replacements_disabled
/// and Documents/.mod-import-staging. All methods do file I/O and must run off the main thread.
final class ModFileStore: @unchecked Sendable {
    static let modsFolderName = "mods"
    static let textureFolderName = "texture_replacements"
    static let disabledTextureFolderName = "texture_replacements_disabled"
    static let stagingFolderName = ".mod-import-staging"

    let documentsDirectory: URL
    let modsDirectory: URL
    private let fileManager: FileManager

    /// How long to wait for one evicted iCloud item to download.
    var iCloudDownloadTimeout: TimeInterval = 60 * 30

    init(documentsDirectory: URL, modsDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.documentsDirectory = documentsDirectory
        self.modsDirectory = modsDirectory ?? documentsDirectory.appendingPathComponent(Self.modsFolderName, isDirectory: true)
        self.fileManager = fileManager
    }

    var textureDirectory: URL { documentsDirectory.appendingPathComponent(Self.textureFolderName, isDirectory: true) }
    var disabledTextureDirectory: URL { documentsDirectory.appendingPathComponent(Self.disabledTextureFolderName, isDirectory: true) }
    var stagingDirectory: URL { documentsDirectory.appendingPathComponent(Self.stagingFolderName, isDirectory: true) }
    var configURL: URL { documentsDirectory.appendingPathComponent("config.json") }

    // MARK: Classification

    func classify(_ url: URL) throws -> ModImportClassification {
        let name = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        let isDir = values?.isDirectory ?? false
        if !isDir {
            // packages.cpp only loads files whose extension is exactly ".dusk" (case-sensitive).
            guard url.pathExtension == "dusk" else {
                throw ModStoreError.unrecognized("\(name) is not a mod or texture pack. Choose a .dusk archive, a mod folder containing mod.json, or a folder of Dolphin-style replacement textures (tex1_*.dds / tex1_*.png).")
            }
            do {
                guard let manifestData = try ZipArchiveReader.readRootFile("mod.json", in: url) else {
                    throw ModStoreError.invalidManifest("\(name) does not contain mod.json at the root of the archive, so Dusklight would not load it.")
                }
                _ = try ModManifest.parse(manifestData, fallbackName: url.deletingPathExtension().lastPathComponent)
            } catch let e as ModStoreError {
                throw e
            } catch {
                throw ModStoreError.invalidManifest("\(name) could not be read as a .dusk mod: \(error.localizedDescription)")
            }
            return ModImportClassification(kind: .duskArchive, itemName: name, replacementTextureCount: 0)
        }

        if fileManager.fileExists(atPath: url.appendingPathComponent("mod.json").path) {
            return ModImportClassification(kind: .modFolder, itemName: name, replacementTextureCount: 0)
        }
        let count = countReplacementTextures(in: url)
        if count > 0 {
            return ModImportClassification(kind: .texturePack, itemName: name, replacementTextureCount: count)
        }
        throw ModStoreError.unrecognized("\(name) is not a mod or texture pack: it has no mod.json and contains no Dolphin-style replacement textures (tex1_*.dds / tex1_*.png). Nothing was copied.")
    }

    func countReplacementTextures(in directory: URL) -> Int {
        guard let en = fileManager.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: []) else { return 0 }
        var count = 0
        for case let file as URL in en {
            // An evicted iCloud file appears as ".name.icloud"; classify it by its real name so a
            // fully evicted texture pack is still recognised (it is downloaded during the copy).
            if let logical = Self.logicalURL(forPlaceholder: file) {
                if DolphinTextureName.isReplacementTexture(logical.lastPathComponent) { count += 1 }
                continue
            }
            let isRegular = (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            if isRegular && DolphinTextureName.isReplacementTexture(file.lastPathComponent) { count += 1 }
        }
        return count
    }

    // MARK: Import

    struct ImportOutcome: Sendable {
        let kind: ModImportKind
        let destination: URL
        let itemName: String
        let fileCount: Int
        let byteCount: Int64
        /// Non-nil if the installed item could not be excluded from backup (not a failure).
        var backupExclusionWarning: String? = nil
    }

    /// Warning from the most recent importItem call, if the installed item could not be
    /// excluded from backup after it was moved into place.
    private(set) var backupExclusionWarning: String?

    struct SourceFile {
        let source: URL
        let relativePath: String
        let size: Int64
    }

    /// Classifies, copies through a staging directory with iCloud coordination, verifies, and
    /// atomically moves the item into place. Cleans up staging on any failure.
    func importItem(
        from pickedURL: URL,
        isCancelled: @escaping () -> Bool = { false },
        progress: @escaping (ModImportProgress) -> Void = { _ in }
    ) throws -> ImportOutcome {
        let accessed = pickedURL.startAccessingSecurityScopedResource()
        defer { if accessed { pickedURL.stopAccessingSecurityScopedResource() } }

        let classification = try classify(pickedURL)
        let itemName = classification.itemName
        progress(ModImportProgress(itemName: itemName, filesCopied: 0, totalFiles: 0, bytesCopied: 0, totalBytes: 0, phase: "Scanning"))

        let sources = try enumerateSourceFiles(pickedURL, isDirectory: classification.kind != .duskArchive, isCancelled: isCancelled)
        let totalBytes = sources.reduce(Int64(0)) { $0 + $1.size }

        let stagingRoot = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let stagedItem = stagingRoot.appendingPathComponent(itemName, isDirectory: classification.kind != .duskArchive)
        defer { try? fileManager.removeItem(at: stagingRoot) }

        do {
            try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            if classification.kind != .duskArchive {
                try fileManager.createDirectory(at: stagedItem, withIntermediateDirectories: true)
            }
            var copied = 0
            var bytes: Int64 = 0
            for file in sources {
                if isCancelled() { throw ModStoreError.cancelled }
                let dest = classification.kind == .duskArchive ? stagedItem : stagedItem.appendingPathComponent(file.relativePath)
                try fileManager.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try coordinatedCopy(file.source, to: dest)
                copied += 1
                bytes += file.size
                progress(ModImportProgress(itemName: itemName, filesCopied: copied, totalFiles: sources.count, bytesCopied: bytes, totalBytes: totalBytes, phase: "Copying"))
            }

            progress(ModImportProgress(itemName: itemName, filesCopied: copied, totalFiles: sources.count, bytesCopied: bytes, totalBytes: totalBytes, phase: "Verifying"))
            try verifyStaging(stagedItem, sources: sources, classification: classification)

            // Exclude from backup before installing, so a failure here installs nothing.
            try excludeFromBackup(stagedItem)

            // A cancel that arrives after verification must not still install the item.
            if isCancelled() { throw ModStoreError.cancelled }

            let destination = try commit(stagedItem, classification: classification)
            backupExclusionWarning = nil
            do {
                // Moving can drop the attribute on some volumes; re-apply. The item is already
                // installed, so a failure here is only reported as a warning.
                try excludeFromBackup(destination)
            } catch {
                backupExclusionWarning = "\(itemName) was installed, but could not be excluded from iCloud backup: \(error.localizedDescription)"
            }
            return ImportOutcome(kind: classification.kind, destination: destination, itemName: itemName, fileCount: sources.count, byteCount: totalBytes, backupExclusionWarning: backupExclusionWarning)
        } catch {
            try? fileManager.removeItem(at: stagingRoot)
            throw error
        }
    }

    /// Removes staging leftovers from interrupted imports and ".replacing-*" items left by an
    /// interrupted replace in texture_replacements/, texture_replacements_disabled/ and mods/
    /// (call at launch).
    func cleanUpStaging() {
        try? fileManager.removeItem(at: stagingDirectory)
        for directory in [textureDirectory, disabledTextureDirectory, modsDirectory] {
            guard let items = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: []) else { continue }
            for item in items {
                let name = item.lastPathComponent
                guard name.hasPrefix(Self.replacingPrefix) else { continue }
                // ".replacing-<UUID>-<original name>"
                let rest = String(name.dropFirst(Self.replacingPrefix.count))
                guard rest.count > 37, rest.dropFirst(36).first == "-", UUID(uuidString: String(rest.prefix(36))) != nil else { continue }
                let original = item.deletingLastPathComponent().appendingPathComponent(String(rest.dropFirst(37)))
                if fileManager.fileExists(atPath: original.path) {
                    // The replacement finished (or the old item was restored): drop the old copy.
                    try? fileManager.removeItem(at: item)
                } else {
                    // Interrupted between moving the old item aside and moving the new one in:
                    // restore the old item rather than losing it.
                    try? fileManager.moveItem(at: item, to: original)
                }
            }
        }
    }

    static let replacingPrefix = ".replacing-"

    private func enumerateSourceFiles(_ root: URL, isDirectory: Bool, isCancelled: () -> Bool) throws -> [SourceFile] {
        if !isDirectory {
            let materialized = try materialize(root, isCancelled: isCancelled)
            let size = try fileSize(materialized)
            return [SourceFile(source: materialized, relativePath: root.lastPathComponent, size: size)]
        }
        try downloadIfUbiquitous(root, isCancelled: isCancelled)
        guard let en = fileManager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey], options: []) else {
            throw ModStoreError.copyFailed("Could not list the contents of \(root.lastPathComponent).")
        }
        var files: [SourceFile] = []
        let rootPath = root.standardizedFileURL.path
        for case let item as URL in en {
            if isCancelled() { throw ModStoreError.cancelled }
            // Detect an evicted ".name.icloud" placeholder on the enumerated URL itself, before
            // mapping it to the logical URL, so the download is actually requested.
            let placeholderLogical = Self.logicalURL(forPlaceholder: item)
            let logical = placeholderLogical ?? item
            if placeholderLogical == nil {
                let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                if values?.isDirectory == true { continue }
                if values?.isRegularFile != true { continue }
            }
            let materialized = try materialize(item, isCancelled: isCancelled)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: materialized.path, isDirectory: &isDir), isDir.boolValue { continue }
            var rel = logical.standardizedFileURL.path
            if rel.hasPrefix(rootPath + "/") { rel.removeFirst(rootPath.count + 1) }
            files.append(SourceFile(source: materialized, relativePath: rel, size: try fileSize(materialized)))
        }
        return files.sorted { $0.relativePath < $1.relativePath }
    }

    /// ".name.icloud" placeholder -> URL of the real item "name" in the same folder.
    static func logicalURL(forPlaceholder url: URL) -> URL? {
        let n = url.lastPathComponent
        guard n.hasPrefix("."), n.hasSuffix(".icloud"), n.count > ".icloud".count + 1 else { return nil }
        let inner = String(n.dropFirst().dropLast(".icloud".count))
        return url.deletingLastPathComponent().appendingPathComponent(inner)
    }

    /// Ensures an item (given either as its real URL or as its ".name.icloud" placeholder) is
    /// downloaded, and returns the logical URL to read.
    private func materialize(_ url: URL, isCancelled: () -> Bool) throws -> URL {
        let logical = Self.logicalURL(forPlaceholder: url) ?? url
        try downloadIfUbiquitous(enumerated: url, logical: logical, isCancelled: isCancelled)
        return logical
    }

    private func downloadIfUbiquitous(_ url: URL, isCancelled: () -> Bool) throws {
        try downloadIfUbiquitous(enumerated: url, logical: Self.logicalURL(forPlaceholder: url) ?? url, isCancelled: isCancelled)
    }

    private func isCurrent(_ url: URL) -> Bool {
        guard fileManager.fileExists(atPath: url.path) else { return false }
        let v = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        return v?.ubiquitousItemDownloadingStatus == .current
    }

    private func downloadIfUbiquitous(enumerated: URL, logical: URL, isCancelled: () -> Bool) throws {
        let placeholder = enumerated.standardizedFileURL.path != logical.standardizedFileURL.path
        let probe = placeholder ? enumerated : logical
        let values = try? probe.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        let ubiquitous = values?.isUbiquitousItem ?? false
        guard placeholder || ubiquitous else { return }
        if !placeholder, values?.ubiquitousItemDownloadingStatus == .current { return }
        do {
            // Always ask for the logical item; the placeholder itself is not downloadable.
            try fileManager.startDownloadingUbiquitousItem(at: logical)
        } catch {
            throw ModStoreError.copyFailed("Could not start downloading \(logical.lastPathComponent) from iCloud: \(error.localizedDescription)")
        }
        let deadline = Date().addingTimeInterval(iCloudDownloadTimeout)
        while true {
            if isCancelled() { throw ModStoreError.cancelled }
            if isCurrent(logical) { return }
            let status = (try? logical.resourceValues(forKeys: [.ubiquitousItemDownloadingErrorKey]))?.ubiquitousItemDownloadingError
            if let status {
                throw ModStoreError.copyFailed("\(logical.lastPathComponent) could not be downloaded from iCloud: \(status.localizedDescription)")
            }
            if Date() > deadline {
                throw ModStoreError.copyFailed("\(logical.lastPathComponent) did not finish downloading from iCloud. Check the connection and try again.")
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    private func fileSize(_ url: URL) throws -> Int64 {
        let attrs = try fileManager.attributesOfItem(atPath: url.path)
        return (attrs[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func coordinatedCopy(_ source: URL, to dest: URL) throws {
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readable in
            do {
                if self.fileManager.fileExists(atPath: dest.path) { try self.fileManager.removeItem(at: dest) }
                try self.fileManager.copyItem(at: readable, to: dest)
            } catch {
                copyError = error
            }
        }
        if let coordinationError {
            throw ModStoreError.copyFailed("Could not read \(source.lastPathComponent): \(coordinationError.localizedDescription)")
        }
        if let copyError {
            throw ModStoreError.copyFailed("Could not copy \(source.lastPathComponent): \(copyError.localizedDescription)")
        }
    }

    func verifyStaging(_ staged: URL, sources: [SourceFile], classification: ModImportClassification) throws {
        var stagedFiles: [String: Int64] = [:]
        var placeholders = 0
        if classification.kind == .duskArchive {
            guard fileManager.fileExists(atPath: staged.path) else {
                throw ModStoreError.incomplete("The copied archive is missing.")
            }
            stagedFiles[staged.lastPathComponent] = try fileSize(staged)
        } else {
            guard let en = fileManager.enumerator(at: staged, includingPropertiesForKeys: [.isRegularFileKey], options: []) else {
                throw ModStoreError.incomplete("Could not verify the copied files.")
            }
            let base = staged.standardizedFileURL.path
            for case let f as URL in en {
                if Self.logicalURL(forPlaceholder: f) != nil { placeholders += 1; continue }
                let isRegular = (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                guard isRegular else { continue }
                var rel = f.standardizedFileURL.path
                if rel.hasPrefix(base + "/") { rel.removeFirst(base.count + 1) }
                stagedFiles[rel] = try fileSize(f)
            }
        }
        if placeholders > 0 {
            throw ModStoreError.incomplete("\(placeholders) iCloud placeholder file(s) were copied instead of their contents. Nothing was installed.")
        }
        guard stagedFiles.count == sources.count else {
            throw ModStoreError.incomplete("Copied \(stagedFiles.count) of \(sources.count) files. Nothing was installed.")
        }
        for s in sources {
            let key = classification.kind == .duskArchive ? staged.lastPathComponent : s.relativePath
            guard let size = stagedFiles[key] else {
                throw ModStoreError.incomplete("\(s.relativePath) was not copied. Nothing was installed.")
            }
            guard size == s.size else {
                throw ModStoreError.incomplete("\(s.relativePath) was copied incompletely (\(size) of \(s.size) bytes). Nothing was installed.")
            }
        }
        if classification.kind == .texturePack {
            guard countReplacementTextures(in: staged) > 0 else {
                throw ModStoreError.incomplete("No replacement textures were copied. Nothing was installed.")
            }
        }
    }

    private func commit(_ staged: URL, classification: ModImportClassification) throws -> URL {
        let name = staged.lastPathComponent
        let parent: URL
        switch classification.kind {
        case .duskArchive, .modFolder: parent = modsDirectory
        case .texturePack: parent = textureDirectory
        }
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let destination = parent.appendingPathComponent(name, isDirectory: classification.kind != .duskArchive)

        if staged.standardizedFileURL.resolvingSymlinksInPath() == destination.standardizedFileURL.resolvingSymlinksInPath() {
            return destination
        }

        // Move any existing item aside, move the staged item in, then delete the old one.
        var aside: URL?
        if fileManager.fileExists(atPath: destination.path) {
            let a = destination.deletingLastPathComponent().appendingPathComponent("\(Self.replacingPrefix)\(UUID().uuidString)-\(name)")
            try fileManager.moveItem(at: destination, to: a)
            aside = a
        }
        do {
            try fileManager.moveItem(at: staged, to: destination)
        } catch {
            if let aside { try? fileManager.moveItem(at: aside, to: destination) }
            throw ModStoreError.copyFailed("Could not move \(name) into \(parent.lastPathComponent): \(error.localizedDescription)")
        }
        if let aside { try? fileManager.removeItem(at: aside) }

        if classification.kind == .texturePack {
            // A re-imported pack is enabled; drop any disabled copy with the same name.
            let disabledCopy = disabledTextureDirectory.appendingPathComponent(name, isDirectory: true)
            if fileManager.fileExists(atPath: disabledCopy.path) {
                try fileManager.removeItem(at: disabledCopy)
            }
        }
        return destination
    }

    private func excludeFromBackup(_ url: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(values)
        let check = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        guard check.isExcludedFromBackup == true else {
            throw ModStoreError.copyFailed("\(url.lastPathComponent) was installed, but could not be excluded from iCloud backup.")
        }
    }

    private func discoverTexturePacks(in directory: URL, enabled: Bool) -> [TexturePackInfo] {
        guard let items = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        var result: [TexturePackInfo] = []
        for url in items {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            var files = 0
            var bytes: Int64 = 0
            var replacements = 0
            if let en = fileManager.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: []) {
                for case let f as URL in en {
                    let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard v?.isRegularFile == true else { continue }
                    files += 1
                    bytes += Int64(v?.fileSize ?? 0)
                    if DolphinTextureName.isReplacementTexture(f.lastPathComponent) { replacements += 1 }
                }
            }
            result.append(TexturePackInfo(id: url.lastPathComponent, url: url, enabled: enabled, fileCount: files, replacementTextureCount: replacements, sizeBytes: bytes))
        }
        return result
    }

    // MARK: Texture pack enable/disable

    @discardableResult
    func setTexturePack(named name: String, enabled: Bool) throws -> URL {
        let from = (enabled ? disabledTextureDirectory : textureDirectory).appendingPathComponent(name, isDirectory: true)
        let to = (enabled ? textureDirectory : disabledTextureDirectory).appendingPathComponent(name, isDirectory: true)
        let fromExists = fileManager.fileExists(atPath: from.path)
        let toExists = fileManager.fileExists(atPath: to.path)
        if !fromExists {
            if toExists { return to } // already in the requested state
            throw ModStoreError.copyFailed("Texture pack \(name) is no longer installed.")
        }
        if toExists {
            throw ModStoreError.conflict("A texture pack named \(name) already exists in \(to.deletingLastPathComponent().lastPathComponent). Delete one of them first.")
        }
        try fileManager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.moveItem(at: from, to: to)
        return to
    }

    func deleteTexturePack(named name: String) throws {
        for dir in [textureDirectory, disabledTextureDirectory] {
            let url = dir.appendingPathComponent(name, isDirectory: true)
            if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
        }
    }

    // MARK: Discovery

    func discover() -> ModInventory {
        var inv = ModInventory()
        inv.texturePacks = discoverTexturePacks(in: textureDirectory, enabled: true)
            + discoverTexturePacks(in: disabledTextureDirectory, enabled: false)
        inv.texturePacks.sort { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }

        let enabledStates = readModEnabledStates()
        if let items = try? fileManager.contentsOfDirectory(at: modsDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for url in items.sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }) {
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let name = url.lastPathComponent
                var manifestData: Data?
                var source: PackagedModSource
                if isDir {
                    let manifestURL = url.appendingPathComponent("mod.json")
                    guard fileManager.fileExists(atPath: manifestURL.path) else {
                        let textures = countReplacementTextures(in: url)
                        let reason = textures > 0
                            ? "Not a mod: this folder has no mod.json but contains \(textures) replacement texture(s). It is in Documents/mods, which only loads mods, so the textures are not used. Delete it and import the texture pack again."
                            : "Not a mod: no mod.json and no replacement textures. Dusklight ignores this folder."
                        inv.unrecognizedMods.append(UnrecognizedItem(id: name, url: url, reason: reason))
                        continue
                    }
                    manifestData = try? Data(contentsOf: manifestURL)
                    source = .modFolder
                } else if url.pathExtension == "dusk" {
                    manifestData = (try? ZipArchiveReader.readRootFile("mod.json", in: url)) ?? nil
                    source = .duskArchive
                } else {
                    continue
                }
                var manifest: ModManifest?
                var error: String?
                if let manifestData {
                    do {
                        manifest = try ModManifest.parse(manifestData, fallbackName: isDir ? name : url.deletingPathExtension().lastPathComponent)
                    } catch let parseError {
                        error = parseError.localizedDescription
                    }
                } else {
                    error = "mod.json is missing or could not be read."
                }
                let enabled = manifest.map { enabledStates[Self.modEnabledConfigKey(for: $0.id)] ?? true } ?? false
                inv.mods.append(PackagedModInfo(id: name, url: url, source: source, manifest: manifest, manifestError: error, enabled: enabled, loadedInEngine: nil, activeInEngine: nil))
            }
        }
        return inv
    }

    func deleteUnrecognized(at url: URL) throws {
        try fileManager.removeItem(at: url)
    }

    func deleteMod(at url: URL) throws {
        try fileManager.removeItem(at: url)
    }

    // MARK: config.json mod.<id>.enabled

    /// dusk::mods::escape_mod_id_for_config: '.' -> '_', '_' -> '__'.
    static func escapeModIDForConfig(_ id: String) -> String {
        var out = ""
        for ch in id {
            if ch == "." { out.append("_") }
            else if ch == "_" { out.append("__") }
            else { out.append(ch) }
        }
        return out
    }

    static func modEnabledConfigKey(for id: String) -> String {
        "mod.\(escapeModIDForConfig(id)).enabled"
    }

    func readModEnabledStates() -> [String: Bool] {
        guard let data = try? Data(contentsOf: configURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var result: [String: Bool] = [:]
        for (k, v) in obj where k.hasPrefix("mod.") && k.hasSuffix(".enabled") {
            if let b = v as? Bool { result[k] = b }
        }
        return result
    }

    /// Persists mod.<escaped_id>.enabled in config.json. Only safe while the engine is not
    /// running; while it runs, the engine owns config.json and the bridge must be used.
    func writeModEnabledToConfig(id: String, enabled: Bool) throws {
        var obj: [String: Any] = [:]
        if fileManager.fileExists(atPath: configURL.path) {
            let data = try Data(contentsOf: configURL)
            if !data.isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw ModStoreError.copyFailed("config.json is not a JSON object; the mod setting was not saved.")
                }
                obj = parsed
            }
        }
        obj[Self.modEnabledConfigKey(for: id)] = enabled
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        try fileManager.createDirectory(at: documentsDirectory, withIntermediateDirectories: true)
        try data.write(to: configURL, options: [.atomic])
    }
}
