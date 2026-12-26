import Foundation
import Observation
import SwiftUI

public enum SceneID {
    public static let play = "play"
    public static let portal = "portal"
    /// One-frame mixed ImmersiveSpace used only to read the headset's real IPD.
    public static let ipdProbe = "ipd-probe"
}

public enum PlayMode: String, Equatable, Sendable, Identifiable {
    /// Constant on purpose: every sheet is the same presented sheet, so switching
    /// Settings -> Mods changes the content without dismissing and re-presenting.
    public var id: String { "play-sheet" }

    case play
    case settings
    case mods
    case discSetup
}

public enum Dimming: String, CaseIterable, Identifiable, Sendable {
    case off
    case semiDark
    case dark

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: return "Off"
        case .semiDark: return "Semi-Dark"
        case .dark: return "Dark"
        }
    }

    public var effect: SurroundingsEffect? {
        switch self {
        case .off: return nil
        case .semiDark: return .semiDark
        case .dark: return .dark
        }
    }
}

public enum RenderMode: String, CaseIterable, Identifiable, Sendable {
    case window2D
    case stereoWindow
    case immersivePortal

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .window2D: return "2D Window"
        case .stereoWindow: return "3D Window (Per-Eye)"
        case .immersivePortal: return "3D Portal (Head-Tracked)"
        }
    }

    public var shortTitle: String {
        switch self {
        case .window2D: return "2D"
        case .stereoWindow: return "3D Window"
        case .immersivePortal: return "3D Portal"
        }
    }

    public var isStereo: Bool { self != .window2D }
}

public struct DiscInfo: Equatable, Identifiable, Sendable {
    public let id: String
    public let fileName: String
    public let format: String
    public let region: String
    public let fileSizeBytes: Int64
    public let path: URL

    public init(id: String = UUID().uuidString, fileName: String, format: String, region: String, fileSizeBytes: Int64, path: URL) {
        self.id = id
        self.fileName = fileName
        self.format = format
        self.region = region
        self.fileSizeBytes = fileSizeBytes
        self.path = path
    }
}

public enum ModKind: String, Sendable {
    case texturePack = "Texture Pack"
    case assetOverlay = "Asset / Audio Mod"
    case luauScript = "Luau Script Mod"
    case bundledCodeMod = "Bundled Code Mod"
}

public struct ModEntry: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let version: String
    public let author: String
    public let description: String
    public let kind: ModKind
    public var enabled: Bool
    public let path: URL?

    public init(
        id: String,
        name: String,
        version: String,
        author: String,
        description: String,
        kind: ModKind,
        enabled: Bool,
        path: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.author = author
        self.description = description
        self.kind = kind
        self.enabled = enabled
        self.path = path
    }
}

/// How Switch-style controllers map their face buttons to GameCube A/B/X/Y.
/// Raw values match aurora_vision_set_face_button_layout(int32_t).
public enum FaceButtonLayout: Int, CaseIterable, Identifiable, Sendable {
    /// Nintendo controllers by printed letter, everything else by position.
    case automatic = 0
    /// Printed letter maps to the GameCube button with the same letter (Switch Pro: right = A, bottom = B).
    case nintendoLabels = 1
    /// Physical position maps to the GameCube button (bottom = A, right = B, left = X, top = Y).
    case positional = 2

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .nintendoLabels: return "Nintendo Labels"
        case .positional: return "Positional"
        }
    }
}

/// Bridge protocol between the SwiftUI shell and the Dusklight C++ engine.
/// Unit tests and simulator UI tests inject MockDusklightGuest so no disc image is required.
public protocol DusklightEngineGuest: AnyObject {
    var pauseCount: Int { get }
    var resumeCount: Int { get }
    var screenshotCount: Int { get }
    var quitCount: Int { get }
    func pause()
    func resume()
    func takeScreenshot(spatial: Bool)
    func takeScreenshot(spatial: Bool, completion: @escaping @Sendable (ScreenshotResult) -> Void)
    func applyRenderMode(_ mode: RenderMode, stereoDepth: Double, convergenceDistance: Double)
    func applyMods(_ mods: [ModEntry])
    func applyFaceButtonLayout(_ layout: FaceButtonLayout)
    func requestQuit()
}

public final class MockDusklightGuest: DusklightEngineGuest {
    public private(set) var pauseCount = 0
    public private(set) var resumeCount = 0
    public private(set) var screenshotCount = 0
    public private(set) var spatialScreenshotCount = 0
    public private(set) var quitCount = 0
    public private(set) var lastRenderMode: RenderMode = .window2D
    public private(set) var lastStereoDepth: Double = 0.525
    public private(set) var lastConvergenceDistance: Double = 150.0
    public private(set) var appliedMods: [ModEntry] = []
    public private(set) var lastFaceButtonLayout: FaceButtonLayout = .automatic
    public private(set) var faceButtonLayoutApplyCount = 0

    public init() {}

    public func pause() { pauseCount += 1 }
    public func resume() { resumeCount += 1 }
    public var nextScreenshotResult: ScreenshotResult?
    public private(set) var lastScreenshotResult: ScreenshotResult?

    public func takeScreenshot(spatial: Bool) {
        takeScreenshot(spatial: spatial) { _ in }
    }

    public func takeScreenshot(spatial: Bool, completion: @escaping @Sendable (ScreenshotResult) -> Void) {
        screenshotCount += 1
        if spatial { spatialScreenshotCount += 1 }
        let result = nextScreenshotResult ?? .savedToPhotos(spatial: spatial)
        lastScreenshotResult = result
        completion(result)
    }
    public func applyRenderMode(_ mode: RenderMode, stereoDepth: Double, convergenceDistance: Double) {
        lastRenderMode = mode
        lastStereoDepth = stereoDepth
        lastConvergenceDistance = convergenceDistance
    }
    public func applyMods(_ mods: [ModEntry]) {
        appliedMods = mods
    }
    public func applyFaceButtonLayout(_ layout: FaceButtonLayout) {
        lastFaceButtonLayout = layout
        faceButtonLayoutApplyCount += 1
    }
    public func requestQuit() { quitCount += 1 }
}

@Observable
public final class PlayerModel {
    public let guest: DusklightEngineGuest

    public var mode: PlayMode = .play
    public var gameRunning: Bool = true
    public var userPaused: Bool = false

    public var dimming: Dimming = .off
    public var curved: Bool = false
    public var curveAmount: Double = 0.45

    public var renderMode: RenderMode = .window2D {
        didSet {
            if renderMode != oldValue {
                if renderMode.isStereo {
                    lastStereoMode = renderMode
                }
                guest.applyRenderMode(renderMode, stereoDepth: stereoDepth, convergenceDistance: convergenceDistance)
            }
        }
    }

    public private(set) var lastStereoMode: RenderMode = .stereoWindow

    /// Default human eye separation used until the headset's real IPD has been measured.
    public static let defaultIpdMeters: Double = 0.063
    /// Sanity bounds for a measured adult IPD.
    public static let ipdRangeMeters: ClosedRange<Double> = 0.045...0.085
    /// vision_stereo.cpp maps stereoDepth 0...1 to 0...12 TP units of full eye separation,
    /// and 1 TP unit is ~1 cm, so stereoDepth 1.0 == 0.12 m.
    public static let stereoDepthFullScaleMeters: Double = 0.12

    /// Headset interpupillary distance in metres. Starts at the 6.3 cm default and is
    /// replaced by the Vision Pro's own eye separation once it has been measured.
    public private(set) var measuredIpdMeters: Double = PlayerModel.defaultIpdMeters
    public private(set) var hasMeasuredIpd: Bool = false
    /// True while the one-frame IPD probe ImmersiveSpace is open.
    public var isProbingIpd: Bool = false
    /// Set by the probe renderer when it has finished (measured or gave up), so the
    /// Play window can dismiss the probe space without waiting for the safety timeout.
    public var ipdProbeFinished: Bool = false
    /// The probe runs at most once per app run.
    public private(set) var ipdProbeAttempted: Bool = false
    /// Why the headset IPD is still the default after a probe attempt, e.g.
    /// "open failed", "user cancelled", "timeout". nil while untried, probing, or measured.
    public private(set) var ipdProbeStatus: String? = nil
    /// Why the 3D Portal ImmersiveSpace is not open, if opening it failed or it closed unexpectedly.
    public var portalSpaceError: String? = nil
    /// Live one-line status from PortalShellRenderer (e.g. "Layered · head-tracked" or pipeline error).
    public var portalRenderStatus: String? = nil
    /// True while PortalShellRenderer's background render loop owns the bridge.
    /// Gates StereoScreenView mounting/ticking so the two renderers never overlap on exit.
    public var portalRendererActive: Bool = false
    /// Incremented whenever the user requests recentering the 3D Portal in front of their gaze.
    public private(set) var portalRecenterToken: Int = 0
    /// Bumped by the Retry button so the Play window re-runs the immersive-space sync.
    public private(set) var portalRetryRequests: Int = 0

    public static let stereoStrengthDefaultsKey = "dusklight.stereoStrength"
    public static let stereoStrengthRange: ClosedRange<Double> = 0.10...1.00
    public static let defaultStereoStrength: Double = 0.30

    public static let convergenceDistanceDefaultsKey = "dusklight.convergenceDistanceUnits"
    public static let convergenceDistanceRange: ClosedRange<Double> = 100.0...800.0
    public static let defaultConvergenceDistance: Double = 360.0

    /// SM64-Vision-style comfort scaling (0.10...1.00, default 0.30) applied on top of
    /// the measured headset IPD so foreground geometry stays comfortable behind dialogue boxes.
    public var stereoStrength: Double = defaultStereoStrength {
        didSet {
            let clamped = min(max(stereoStrength, Self.stereoStrengthRange.lowerBound),
                              Self.stereoStrengthRange.upperBound)
            if clamped != stereoStrength {
                stereoStrength = clamped
                return
            }
            guard stereoStrength != oldValue else { return }
            preferences.set(stereoStrength, forKey: Self.stereoStrengthDefaultsKey)
            guest.applyRenderMode(renderMode, stereoDepth: stereoDepth, convergenceDistance: convergenceDistance)
        }
    }

    /// 3D Window stereo separation, 0...1, derived from the measured headset IPD scaled by stereoStrength.
    public var stereoDepth: Double {
        let ipdDepth = measuredIpdMeters / Self.stereoDepthFullScaleMeters
        return min(max(ipdDepth * stereoStrength, 0.0), 1.0)
    }

    /// Read-only Settings text, e.g. "63.4 mm", "63.0 mm (default)",
    /// "63.0 mm (default — open failed)" or "63.0 mm (default — timeout)".
    public var headsetIpdDescription: String {
        let mm = String(format: "%.1f mm", measuredIpdMeters * 1000.0)
        if hasMeasuredIpd { return mm }
        if let ipdProbeStatus { return "\(mm) (default — \(ipdProbeStatus))" }
        return "\(mm) (default)"
    }

    /// Whether entering 3D Window should open the one-frame IPD probe.
    public var needsIpdProbe: Bool {
        renderMode == .stereoWindow && !hasMeasuredIpd && !isProbingIpd && !ipdProbeAttempted
    }

    public func beginIpdProbe() {
        ipdProbeAttempted = true
        ipdProbeFinished = false
        isProbingIpd = true
        ipdProbeStatus = nil
    }

    /// Records why the probe did not measure the IPD (ignored once a measurement exists).
    public func noteIpdProbeFailure(_ reason: String) {
        guard !hasMeasuredIpd else { return }
        ipdProbeStatus = reason
    }

    public func requestPortalRetry() {
        portalSpaceError = nil
        portalRetryRequests += 1
    }

    /// Records the headset's measured eye separation (metres), clamped to a sane adult range,
    /// and pushes the matching stereo depth to the engine immediately.
    public func applyMeasuredIpd(_ meters: Double) {
        guard meters.isFinite, meters > 0 else { return }
        let clamped = min(max(meters, Self.ipdRangeMeters.lowerBound), Self.ipdRangeMeters.upperBound)
        measuredIpdMeters = clamped
        hasMeasuredIpd = true
        ipdProbeStatus = nil
        guest.applyRenderMode(renderMode, stereoDepth: stereoDepth, convergenceDistance: convergenceDistance)
    }

    /// 3D Window focal plane (zero-parallax convergence) distance in Twilight Princess game units (~1 unit = 1 cm).
    /// Defaults to 360 u (near Link's camera distance) so foreground speakers and dialogue boxes sit comfortably.
    public var convergenceDistance: Double = defaultConvergenceDistance {
        didSet {
            let clamped = min(max(convergenceDistance, Self.convergenceDistanceRange.lowerBound),
                              Self.convergenceDistanceRange.upperBound)
            if clamped != convergenceDistance {
                convergenceDistance = clamped
                return
            }
            guard convergenceDistance != oldValue else { return }
            preferences.set(convergenceDistance, forKey: Self.convergenceDistanceDefaultsKey)
            guest.applyRenderMode(renderMode, stereoDepth: stereoDepth, convergenceDistance: convergenceDistance)
        }
    }

    public static let portalGlassDepthDefaultsKey = "dusklight.portalGlassDepthUnits"

    /// 3D Portal world scale in metres per TP game unit (0.0015 = diorama, 0.015 = life-size).
    public var portalWorldScale: Double = 0.0090

    /// 3D Portal zero-parallax glass plane depth in TP game units (80...500 u, default 150 u).
    /// Persisted in UserDefaults so subjects behind this depth sit comfortably behind the portal glass.
    public var portalGlassDepthUnits: Double = 150.0 {
        didSet {
            let clamped = min(max(portalGlassDepthUnits, 80.0), 500.0)
            if clamped != portalGlassDepthUnits {
                portalGlassDepthUnits = clamped
                return
            }
            guard portalGlassDepthUnits != oldValue else { return }
            preferences.set(portalGlassDepthUnits, forKey: Self.portalGlassDepthDefaultsKey)
        }
    }

    /// 3D Portal glass width in metres (16:9, height = width * 9/16). Range 0.8...2.8 m.
    public var portalWidthMeters: Double = 1.60
    /// 3D Portal vertical offset in metres (world +Y) relative to the locked eye-level anchor. Range -0.8...0.8 m.
    public var portalHeightOffsetMeters: Double = 0.0
    /// 3D Portal distance in metres from the locked anchor along its forward axis. Range 0.8...3.0 m.
    public var portalDistanceMeters: Double = 1.45

    public func recenterPortal() {
        portalHeightOffsetMeters = 0.0
        portalRecenterToken += 1
    }

    public var showFps: Bool = true
    public var fps: Double = 60.0
    public var pictureAspect: Double = 16.0 / 9.0

    public var discInfo: DiscInfo?
    public var mods: [ModEntry]
    public var statusToast: String?
    public var playShutterSound: () -> Void = { playVisionShutterSound() }
    private var screenshotToastToken: UInt64 = 0
    private var toastDismissTask: Task<Void, Never>?

    public var stereoEnabled: Bool {
        get { renderMode.isStereo }
        set {
            if newValue {
                renderMode = lastStereoMode
            } else {
                renderMode = .window2D
            }
        }
    }

    /// Which file importer the Play window should present, if any.
    public enum ImportRequest: Equatable, Sendable {
        case mod
        case disc
        case cloudFolder
    }

    /// Single source of truth for the one Play-window sheet. Nil means no sheet.
    /// SwiftUI writes nil here when the sheet is dismissed (Done, or the system close).
    public var presentedSheet: PlayMode? {
        get { mode == .play ? nil : mode }
        set { mode = newValue ?? .play }
    }

    /// Set when the + (mods) or disc import button asks for a file importer.
    /// The importer is presented by the Play window, and only after the sheet has closed,
    /// so the importer is never nested inside the sheet.
    public private(set) var pendingImport: ImportRequest?
    /// Sheet to bring back once the importer finishes or is cancelled.
    private var sheetAfterImport: PlayMode?
    public var importerPresented: Bool = false

    public var modImportError: String?
    public var discImportError: String?

    // MARK: - Face Button Layout
    public static let faceButtonLayoutDefaultsKey = "dusklight.faceButtonLayout"
    private let preferences: UserDefaults

    /// Persisted in UserDefaults (default .automatic) and pushed to the engine whenever it changes.
    public var faceButtonLayout: FaceButtonLayout = .automatic {
        didSet {
            guard faceButtonLayout != oldValue else { return }
            preferences.set(faceButtonLayout.rawValue, forKey: Self.faceButtonLayoutDefaultsKey)
            guest.applyFaceButtonLayout(faceButtonLayout)
        }
    }

    // MARK: - Cloud Saves
    private let cloudSaveStore: CloudSaveBookmarkStore
    private let cloudSaveCoordinator: CloudSaveCoordinator
    public var deferredLaunchDiscURL: URL?

    public var cloudSavesEnabled: Bool = false {
        didSet {
            guard cloudSavesEnabled != oldValue else { return }
            cloudSaveStore.isEnabled = cloudSavesEnabled
            if cloudSavesEnabled {
                cloudSaveError = nil
                if cloudSaveStore.hasBookmark {
                    syncCloudSaves(reason: .enabled)
                }
            }
        }
    }

    public private(set) var cloudSaveFolderName: String?
    public private(set) var cloudSaveSyncInProgress: Bool = false
    public private(set) var cloudSaveLastSyncResult: CloudSaveSyncResult?
    public private(set) var cloudSaveLastSyncDate: Date?
    public private(set) var cloudSaveError: String?

    private static let cloudTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    public var cloudSaveStatusDescription: String {
        if cloudSaveSyncInProgress {
            return "Syncing…"
        }
        if let err = cloudSaveError, !err.isEmpty {
            return err
        }
        if !cloudSavesEnabled {
            return "Off"
        }
        if cloudSaveFolderName == nil {
            return "Select a cloud folder"
        }
        if let result = cloudSaveLastSyncResult, let date = cloudSaveLastSyncDate {
            return "\(result.summary) · \(Self.cloudTimeFormatter.string(from: date))"
        }
        return "Ready"
    }

    /// Deterministic summary string used by simulator UI tests (mirrors nxnative-avp VisionShellUITests).
    public var guestStateSummary: String {
        let state = userPaused ? "paused" : "running"
        return "\(state) · pauses \(guest.pauseCount) · resumes \(guest.resumeCount) · mode \(renderMode.rawValue)"
    }

    public init(
        guest: DusklightEngineGuest = MockDusklightGuest(),
        initialMods: [ModEntry]? = nil,
        cloudSaveStore: CloudSaveBookmarkStore = CloudSaveBookmarkStore(),
        cloudSaveCoordinator: CloudSaveCoordinator? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.guest = guest
        self.preferences = defaults
        if let stored = defaults.object(forKey: Self.faceButtonLayoutDefaultsKey) as? Int,
           let layout = FaceButtonLayout(rawValue: stored) {
            self.faceButtonLayout = layout
        }
        if let storedStrength = defaults.object(forKey: Self.stereoStrengthDefaultsKey) as? Double,
           storedStrength.isFinite {
            self.stereoStrength = min(max(storedStrength, Self.stereoStrengthRange.lowerBound),
                                      Self.stereoStrengthRange.upperBound)
        }
        if let storedConvergence = defaults.object(forKey: Self.convergenceDistanceDefaultsKey) as? Double,
           storedConvergence.isFinite {
            self.convergenceDistance = min(max(storedConvergence, Self.convergenceDistanceRange.lowerBound),
                                           Self.convergenceDistanceRange.upperBound)
        }
        if let storedGlass = defaults.object(forKey: Self.portalGlassDepthDefaultsKey) as? Double,
           storedGlass.isFinite {
            self.portalGlassDepthUnits = min(max(storedGlass, 80.0), 500.0)
        }
        self.mods = initialMods ?? Self.defaultSampleMods()
        self.cloudSaveStore = cloudSaveStore
        self.cloudSaveCoordinator = cloudSaveCoordinator ?? CloudSaveCoordinator(store: cloudSaveStore)
        self.cloudSavesEnabled = cloudSaveStore.isEnabled
        let resolved = cloudSaveStore.resolveFolder()
        self.cloudSaveFolderName = cloudSaveStore.folderDisplayName
        if cloudSaveStore.isEnabled, let err = resolved.error {
            self.cloudSaveError = err
        }
        self.guest.applyRenderMode(renderMode, stereoDepth: stereoDepth, convergenceDistance: convergenceDistance)
        self.guest.applyMods(self.mods)
        self.guest.applyFaceButtonLayout(faceButtonLayout)
    }

    public func togglePause() {
        if userPaused {
            userPaused = false
            guest.resume()
        } else {
            userPaused = true
            guest.pause()
        }
    }

    public func toggleStereo() {
        stereoEnabled.toggle()
    }

    public func takeScreenshot() {
        let spatial = stereoEnabled
        playShutterSound()
        screenshotToastToken &+= 1
        let token = screenshotToastToken
        toastDismissTask?.cancel()
        statusToast = spatial ? "Saving Spatial Photo…" : "Saving Screenshot…"

        guest.takeScreenshot(spatial: spatial) { [weak self] result in
            let apply = {
                guard let self, self.screenshotToastToken == token else { return }
                self.statusToast = result.toastMessage
                self.toastDismissTask?.cancel()
                self.toastDismissTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 3_500_000_000)
                    guard let self, self.screenshotToastToken == token else { return }
                    self.statusToast = nil
                }
            }
            if Thread.isMainThread {
                apply()
            } else {
                DispatchQueue.main.async(execute: apply)
            }
        }
    }

    public func openSettings() {
        mode = .settings
    }

    public func openMods() {
        mode = .mods
    }

    public func openDiscSetup() {
        mode = .discSetup
    }

    public func closeSheet() {
        mode = .play
    }

    /// Called by the + button in the mods sheet: close the sheet, then import.
    public func requestModImport() {
        sheetAfterImport = .mods
        pendingImport = .mod
        modImportError = nil
        mode = .play
    }

    /// Called by the import button in the disc setup sheet: close the sheet, then import.
    public func requestDiscImport() {
        sheetAfterImport = .discSetup
        pendingImport = .disc
        discImportError = nil
        mode = .play
    }

    /// Called by the Cloud Folder button in Settings: close the sheet, then open the folder picker.
    public func requestCloudFolderImport() {
        sheetAfterImport = .settings
        pendingImport = .cloudFolder
        cloudSaveError = nil
        mode = .play
    }

    /// Called from the sheet's onDismiss, i.e. after the sheet is fully gone.
    public func sheetDidDismiss() {
        if pendingImport != nil {
            importerPresented = true
        }
    }

    /// Routes the Play-window importer result to the mod, disc, or cloud folder import that asked for it.
    public func finishImport(_ result: Result<URL, Error>) {
        // sheetAfterImport records which sheet asked, and survives the importer closing.
        if sheetAfterImport == .settings || pendingImport == .cloudFolder {
            finishCloudFolderImport(result)
        } else if sheetAfterImport == .discSetup || pendingImport == .disc {
            finishDiscImport(result)
        } else {
            finishModImport(result)
        }
    }

    public func finishCloudFolderImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            do {
                let name = try cloudSaveStore.storeFolder(url)
                cloudSaveFolderName = name
                cloudSaveError = nil
                statusToast = "Cloud folder: \(name)"
                if cloudSavesEnabled {
                    syncCloudSaves(reason: .folderSelected)
                }
            } catch {
                cloudSaveError = error.localizedDescription
            }
        case .failure(let error):
            cloudSaveError = error.localizedDescription
        }
    }

    public func syncCloudSaves(reason: CloudSaveSyncReason) {
        Task { @MainActor [weak self] in
            await self?.syncCloudSavesNow(reason: reason)
        }
    }

    @MainActor
    public func syncCloudSavesNow(reason: CloudSaveSyncReason, downloadTimeout: TimeInterval = 15) async {
        guard cloudSavesEnabled else {
            cloudSaveLastSyncResult = CloudSaveSyncResult(enabled: false)
            return
        }
        guard cloudSaveStore.hasBookmark else {
            cloudSaveError = "Select a cloud folder first."
            return
        }
        guard !cloudSaveSyncInProgress else { return }

        cloudSaveSyncInProgress = true
        cloudSaveError = nil
        defer { cloudSaveSyncInProgress = false }

        do {
            let result = try await cloudSaveCoordinator.syncNow(reason: reason, downloadTimeout: downloadTimeout)
            cloudSaveLastSyncResult = result
            cloudSaveLastSyncDate = result.timestamp
            if result.didTransfer && reason == .manual {
                statusToast = result.summary
            }
        } catch {
            cloudSaveError = error.localizedDescription
        }
    }

    @MainActor
    public func pollCloudSavesIfLocalChanged() async {
        guard cloudSavesEnabled, cloudSaveStore.hasBookmark, !cloudSaveSyncInProgress else { return }
        do {
            if let result = try await cloudSaveCoordinator.syncIfLocalChanged() {
                cloudSaveLastSyncResult = result
                cloudSaveLastSyncDate = result.timestamp
                cloudSaveError = nil
            }
        } catch {
            cloudSaveError = error.localizedDescription
        }
    }

    /// Runs a pre-launch cloud save sync so newer cloud saves are in place before Aurora
    /// mounts the GameCube memory card, then launches any deferred disc.
    @MainActor
    public func performInitialCloudSyncAndLaunchIfNeeded() async {
        if cloudSavesEnabled && cloudSaveStore.hasBookmark {
            await syncCloudSavesNow(reason: .launch, downloadTimeout: 10)
        }
        if let discURL = deferredLaunchDiscURL {
            deferredLaunchDiscURL = nil
            _ = try? importDisc(from: discURL)
        }
    }

    public func finishModImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            do {
                _ = try importMod(from: url)
                modImportError = nil
            } catch {
                modImportError = error.localizedDescription
            }
        case .failure(let error):
            modImportError = error.localizedDescription
        }
    }

    public func finishDiscImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            do {
                _ = try importDisc(from: url)
                discImportError = nil
            } catch {
                discImportError = error.localizedDescription
            }
        case .failure(let error):
            discImportError = error.localizedDescription
        }
    }

    /// Called when the importer's presentation ends (picked or cancelled): reopen the sheet.
    public func importerDidDismiss() {
        guard pendingImport != nil || sheetAfterImport != nil else { return }
        pendingImport = nil
        if let back = sheetAfterImport {
            sheetAfterImport = nil
            mode = back
        }
    }

    public func setModEnabled(id: String, enabled: Bool) {
        guard let idx = mods.firstIndex(where: { $0.id == id }) else { return }
        mods[idx].enabled = enabled
        guest.applyMods(mods)
    }

    public func moveMods(from offsets: IndexSet, to destination: Int) {
        mods.move(fromOffsets: offsets, toOffset: destination)
        guest.applyMods(mods)
    }

    public func importMod(from url: URL) throws -> ModEntry {
        let ext = url.pathExtension.lowercased()
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        guard ext == "dusk" || isDir else {
            throw NSError(domain: "DusklightVision", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Select a .dusk archive or a mod folder containing mod.json."
            ])
        }
        let name = url.deletingPathExtension().lastPathComponent
        let entry = ModEntry(
            id: "user.\(name.lowercased().replacingOccurrences(of: " ", with: "_"))",
            name: name,
            version: "1.0.0",
            author: "User Imported",
            description: "Imported from \(url.lastPathComponent)",
            kind: .texturePack,
            enabled: true,
            path: url
        )
        mods.removeAll { $0.id == entry.id }
        mods.insert(entry, at: 0)
        guest.applyMods(mods)
        statusToast = "Imported mod: \(name)"
        return entry
    }

    public func importDisc(from url: URL) throws -> DiscInfo {
        let ext = url.pathExtension.lowercased()
        guard ext == "iso" || ext == "rvz" || ext == "gcm" else {
            throw NSError(domain: "DusklightVision", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Unsupported disc format .\(ext). Supply your own GameCube/Wii .iso or .rvz dump."
            ])
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
        let info = DiscInfo(
            fileName: url.lastPathComponent,
            format: ext.uppercased(),
            region: "Auto-Detect (GC/Wii)",
            fileSizeBytes: size,
            path: url
        )
        discInfo = info
        (guest as? NativeDusklightGuest)?.setDiscPath(url)
        statusToast = "Disc ready: \(info.fileName)"
        return info
    }

    public func quitGame() {
        if cloudSavesEnabled && cloudSaveStore.hasBookmark {
            syncCloudSaves(reason: .quit)
        }
        guest.requestQuit()
        gameRunning = false
        mode = .play
    }

    public static func defaultSampleMods() -> [ModEntry] {
        [
            ModEntry(
                id: "dev.twilitrealm.hd_textures",
                name: "Twilight Princess HD Textures",
                version: "1.0.0",
                author: "Community Pack",
                description: "Hash-matched Aurora texture replacements (runtime importable).",
                kind: .texturePack,
                enabled: true
            ),
            ModEntry(
                id: "dev.twilitrealm.luau",
                name: "Luau Script Runtime",
                version: "1.0.0",
                author: "Twilit Realm",
                description: "Runtime Luau scripting support for cross-platform mods.",
                kind: .luauScript,
                enabled: true
            ),
            ModEntry(
                id: "dev.twilitrealm.ao_mod",
                name: "Ambient Occlusion (GTAO)",
                version: "1.0.0",
                author: "Twilit Realm",
                description: "Bundled signed code mod (DUSK_HAS_PREPATCH).",
                kind: .bundledCodeMod,
                enabled: false
            ),
            ModEntry(
                id: "dev.twilitrealm.cosmetics",
                name: "Cosmetics",
                version: "1.0.0",
                author: "Twilit Realm",
                description: "Bundled signed tunic & equipment cosmetics.",
                kind: .bundledCodeMod,
                enabled: false
            )
        ]
    }
}
