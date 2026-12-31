import Foundation
import Observation
import SwiftUI

public enum SceneID {
    public static let play = "play"
    public static let portal = "portal"
    /// One-frame mixed ImmersiveSpace used only to read the headset's real IPD.
    public static let ipdProbe = "ipd-probe"
    /// Flat utility window that hosts the system Files picker in front of the Play window.
    public static let fileImporter = "file-importer"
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
    var isEngineStopped: Bool { get }
    func requestQuit()
    /// True once the engine has been started in this process (it cannot be restarted without a relaunch).
    var isEngineStarted: Bool { get }
    /// Points the engine at a disc image that the app can read (already inside its container).
    func setDiscPath(_ url: URL) -> DiscStartOutcome
}

/// Result of handing a disc image to the engine.
public enum DiscStartOutcome: Equatable, Sendable {
    /// The engine thread was started with this disc.
    case started
    /// The engine was already running; the disc is stored and loads on the next launch.
    case alreadyRunning
    /// The engine could not use the disc.
    case failed(reason: String)
}

public extension DusklightEngineGuest {
    var isEngineStopped: Bool { true }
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
    public var isEngineStopped: Bool = true
    public func requestQuit() { quitCount += 1 }

    /// Mirrors the native bridge: the first readable disc starts the (mock) engine,
    /// later discs are recorded as replacements, and missing/unreadable files fail.
    public private(set) var isEngineStarted = false
    public private(set) var discPaths: [URL] = []
    /// Test hook: pretend the engine thread could not be created.
    public var failDiscStart = false

    public func setDiscPath(_ url: URL) -> DiscStartOutcome {
        discPaths.append(url)
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            return .failed(reason: "\(url.lastPathComponent) is missing or not readable.")
        }
        if isEngineStarted {
            return .alreadyRunning
        }
        if failDiscStart {
            return .failed(reason: "The game engine could not be started.")
        }
        isEngineStarted = true
        return .started
    }
}

@Observable
public final class PlayerModel {
    public let guest: DusklightEngineGuest

    public var mode: PlayMode = .play
    public var gameRunning: Bool = true
    public var userPaused: Bool = false

    public static let dimmingDefaultsKey = "dusklight.dimming"
    public static let curvedDefaultsKey = "dusklight.curved"
    public static let curveAmountDefaultsKey = "dusklight.curveAmount"
    public static let renderModeDefaultsKey = "dusklight.renderMode"

    /// Dedicated defaults suite used only by simulator UI-test launches, so every
    /// persisted setting starts clean for each test without touching the user's
    /// real standard defaults.
    public static let uiTestDefaultsSuiteName = "dev.twilitrealm.dusk.vision.uitests"

    /// Chooses the UserDefaults a launch should use. UI-test launches
    /// (-UITesting or -UITestControls) get a freshly cleared isolated suite,
    /// which resets every persisted setting (render mode, stereo, curved screen,
    /// dimming, FPS, face-button layout, portal tuning) for that launch while
    /// leaving normal in-test writes and reads working. Every other launch gets
    /// UserDefaults.standard, untouched.
    public static func defaultsForLaunch(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> UserDefaults {
        guard arguments.contains("-UITesting") || arguments.contains("-UITestControls") else {
            return .standard
        }
        let suite = UserDefaults(suiteName: uiTestDefaultsSuiteName) ?? .standard
        suite.removePersistentDomain(forName: uiTestDefaultsSuiteName)
        return suite
    }
    public static let lastStereoModeDefaultsKey = "dusklight.lastStereoMode"
    public static let showFpsDefaultsKey = "dusklight.showFps"
    public static let portalWorldScaleDefaultsKey = "dusklight.portalWorldScale"
    public static let portalWidthMetersDefaultsKey = "dusklight.portalWidthMeters"
    public static let portalHeightOffsetMetersDefaultsKey = "dusklight.portalHeightOffsetMeters"
    public static let portalDistanceMetersDefaultsKey = "dusklight.portalDistanceMeters"

    public var dimming: Dimming = .semiDark {
        didSet {
            guard dimming != oldValue else { return }
            preferences.set(dimming.rawValue, forKey: Self.dimmingDefaultsKey)
        }
    }
    public var curved: Bool = true {
        didSet {
            guard curved != oldValue else { return }
            preferences.set(curved, forKey: Self.curvedDefaultsKey)
            if statusFeedbackEnabled {
                showStatusToast(curved ? "Curved screen on" : "Curved screen off")
            }
        }
    }
    public var curveAmount: Double = 0.75 {
        didSet {
            let clamped = min(max(curveAmount, 0.0), 1.0)
            if clamped != curveAmount {
                curveAmount = clamped
                return
            }
            guard curveAmount != oldValue else { return }
            preferences.set(curveAmount, forKey: Self.curveAmountDefaultsKey)
        }
    }

    public var renderMode: RenderMode = .stereoWindow {
        didSet {
            if renderMode != oldValue {
                preferences.set(renderMode.rawValue, forKey: Self.renderModeDefaultsKey)
                if renderMode.isStereo {
                    lastStereoMode = renderMode
                }
                guest.applyRenderMode(renderMode, stereoDepth: stereoDepth, convergenceDistance: convergenceDistance)
                if statusFeedbackEnabled {
                    showStatusToast(renderMode.title)
                }
            }
        }
    }

    public private(set) var lastStereoMode: RenderMode = .stereoWindow {
        didSet {
            guard lastStereoMode != oldValue else { return }
            preferences.set(lastStereoMode.rawValue, forKey: Self.lastStereoModeDefaultsKey)
        }
    }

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
    public static let defaultStereoStrength: Double = 1.00

    public static let convergenceDistanceDefaultsKey = "dusklight.convergenceDistanceUnits"
    public static let convergenceDistanceRange: ClosedRange<Double> = 100.0...800.0
    public static let defaultConvergenceDistance: Double = 360.0

    /// SM64-Vision-style comfort scaling (0.10...1.00, default 1.00) applied on top of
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
    public var portalWorldScale: Double = 0.0090 {
        didSet {
            let clamped = min(max(portalWorldScale, 0.0015), 0.015)
            if clamped != portalWorldScale {
                portalWorldScale = clamped
                return
            }
            guard portalWorldScale != oldValue else { return }
            preferences.set(portalWorldScale, forKey: Self.portalWorldScaleDefaultsKey)
        }
    }

    // TEMP (Kate, 31 Dec 2026): Portal World Scale comparison mode, switched live by the temporary
    // "Scale: Window / Squash" toggle. Not persisted; starts in Window mode on every launch.
    public var portalWorldScaleMode: PortalWorldScaleMode = .window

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
    public var portalWidthMeters: Double = 1.60 {
        didSet {
            let clamped = min(max(portalWidthMeters, 0.8), 2.8)
            if clamped != portalWidthMeters {
                portalWidthMeters = clamped
                return
            }
            guard portalWidthMeters != oldValue else { return }
            preferences.set(portalWidthMeters, forKey: Self.portalWidthMetersDefaultsKey)
        }
    }
    /// 3D Portal vertical offset in metres (world +Y) relative to the locked eye-level anchor. Range -0.8...0.8 m.
    public var portalHeightOffsetMeters: Double = 0.0 {
        didSet {
            let clamped = min(max(portalHeightOffsetMeters, -0.8), 0.8)
            if clamped != portalHeightOffsetMeters {
                portalHeightOffsetMeters = clamped
                return
            }
            guard portalHeightOffsetMeters != oldValue else { return }
            preferences.set(portalHeightOffsetMeters, forKey: Self.portalHeightOffsetMetersDefaultsKey)
        }
    }
    /// 3D Portal distance in metres from the locked anchor along its forward axis. Range 0.8...3.0 m.
    public var portalDistanceMeters: Double = 1.45 {
        didSet {
            let clamped = min(max(portalDistanceMeters, 0.8), 3.0)
            if clamped != portalDistanceMeters {
                portalDistanceMeters = clamped
                return
            }
            guard portalDistanceMeters != oldValue else { return }
            preferences.set(portalDistanceMeters, forKey: Self.portalDistanceMetersDefaultsKey)
        }
    }

    public func recenterPortal() {
        portalHeightOffsetMeters = 0.0
        portalRecenterToken += 1
    }

    public var showFps: Bool = true {
        didSet {
            guard showFps != oldValue else { return }
            preferences.set(showFps, forKey: Self.showFpsDefaultsKey)
        }
    }
    public var fps: Double = 60.0
    public var pictureAspect: Double = 16.0 / 9.0

    public var discInfo: DiscInfo?
    /// App container folder that imported discs are copied into (injectable for tests).
    public let documentsDirectory: URL
    /// True while a picked disc image is being copied into the app container.
    public private(set) var isImportingDisc: Bool = false
    /// Set when a successful disc import should not bring the disc setup sheet back.
    private var suppressSheetReopenAfterDiscImport = false
    public var mods: [ModEntry]
    public var statusToast: String?
    /// False while saved preferences are being restored, so launch does not toast.
    private var statusFeedbackEnabled = false
    /// Status pills are hidden while the game runs and shown together while paused.
    public var showsStatusPills: Bool { userPaused }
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

    /// Live size of the Play window's content in points, reported by PlayWindow.
    /// Zero until the first layout; the Z offsets then fall back to 1280 pt.
    public var playContentSize: CGSize = .zero

    /// Width of the picture in points, fitted to the live Play window like the curved mesh.
    public var pictureWidth: CGFloat {
        CurvedScreenGeometry.pictureWidth(contentSize: playContentSize, aspect: CGFloat(PlayLayout.gameAspect))
    }

    /// Depth budget for the curved edges: the window content depth less the dialog clearance,
    /// so a dialog placed sagitta + dialogClearance ahead still fits inside the content depth.
    public static let curveDepthBudget: CGFloat = PlayLayout.sceneDepth - CurvedScreenGeometry.dialogClearance

    /// The curvature actually drawn on the picture. Follows the saved `curved` / `curveAmount`
    /// whatever is presented (Settings, Mods, Disc Setup or a file picker never flatten it),
    /// and is only scaled down if the window is so wide the edges would leave the content depth.
    public var displayedCurveAmount: Double {
        Double(CurvedScreenGeometry.fittedCurveAmount(
            width: pictureWidth,
            curved: curved,
            curveAmount: CGFloat(curveAmount),
            depthBudget: Self.curveDepthBudget
        ))
    }

    public var modImportError: String?
    /// Installed loose texture packs (Documents/texture_replacements and _disabled).
    private(set) var texturePacks: [TexturePackInfo] = []
    /// Installed packaged mods (Documents/mods: .dusk archives or folders with mod.json).
    private(set) var packagedMods: [PackagedModInfo] = []
    /// Folders/files in Documents/mods that Dusklight will not load as mods.
    private(set) var unrecognizedModItems: [UnrecognizedItem] = []
    /// Live progress of the current mod/texture pack import, nil when idle.
    private(set) var modImportProgress: ModImportProgress?
    /// True while a mod/texture pack import is running.
    public var isImportingMod: Bool { modOperation == .importing }
    /// True while any mod/texture pack operation (import, enable/disable, delete) runs.
    /// Imports, toggles and deletes share this single guard and never run concurrently.
    public private(set) var isModOperationInProgress: Bool = false
    private var modOperation: ModOperationKind?
    enum ModOperationKind { case importing, action }
    /// Result of the last successful import, for the Mods screen.
    public private(set) var modImportSummary: String?
    /// User texture replacement registrations the engine reported after its last reload.
    /// nil when the engine is not running.
    public private(set) var engineTextureRegistrationCount: Int?
    /// Whether game.enableTextureReplacements is on, as reported by the engine.
    public private(set) var engineTextureReplacementsEnabled: Bool?
    /// True while an enable/disable/delete is being applied.
    public var modActionInProgress: Bool { modOperation == .action }
    public private(set) var modActionError: String?
    let modStore: ModFileStore
    let modEngine: ModEngineControlling
    private var modImportCancelled = false
    /// Incremented on every refresh request and every applied inventory, so a slow background
    /// scan can never overwrite a newer result.
    private var inventoryRefreshRequest = 0
    private var inventoryApplied = 0
    private let modImportCancelLock = NSLock()
    public var discImportError: String?

    // MARK: - Face Button Layout
    public static let faceButtonLayoutDefaultsKey = "dusklight.faceButtonLayout"
    private let preferences: UserDefaults
    private let modsDirectoryURL: URL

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

    init(
        guest: DusklightEngineGuest = MockDusklightGuest(),
        initialMods: [ModEntry]? = nil,
        modsDirectoryURL: URL? = nil,
        documentsDirectoryURL: URL? = nil,
        modEngine: ModEngineControlling? = nil,
        cloudSaveStore: CloudSaveBookmarkStore = CloudSaveBookmarkStore(),
        cloudSaveCoordinator: CloudSaveCoordinator? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.guest = guest
        self.preferences = defaults
        self.modsDirectoryURL = modsDirectoryURL
            ?? (documentsDirectoryURL ?? Self.defaultDocumentsDirectoryURL()).appendingPathComponent("mods", isDirectory: true)
        // Tests that only pass a mods directory keep everything under its parent folder.
        let docsRoot = documentsDirectoryURL
            ?? modsDirectoryURL?.deletingLastPathComponent()
            ?? Self.defaultDocumentsDirectoryURL()
        self.documentsDirectory = docsRoot
        self.modStore = ModFileStore(documentsDirectory: docsRoot, modsDirectory: self.modsDirectoryURL)
        if let modEngine {
            self.modEngine = modEngine
        } else if let native = guest as? NativeDusklightGuest {
            self.modEngine = NativeModEngineController(bridge: { [weak native] in native?.bridgeHandle })
        } else {
            self.modEngine = NoEngineModController()
        }
        if let rawDimming = defaults.string(forKey: Self.dimmingDefaultsKey),
           let restoredDimming = Dimming(rawValue: rawDimming) {
            self.dimming = restoredDimming
        }
        if defaults.object(forKey: Self.curvedDefaultsKey) != nil {
            self.curved = defaults.bool(forKey: Self.curvedDefaultsKey)
        }
        if let storedCurve = defaults.object(forKey: Self.curveAmountDefaultsKey) as? Double,
           storedCurve.isFinite {
            self.curveAmount = min(max(storedCurve, 0.0), 1.0)
        }
        if let rawLastStereo = defaults.string(forKey: Self.lastStereoModeDefaultsKey),
           let restoredLastStereo = RenderMode(rawValue: rawLastStereo),
           restoredLastStereo.isStereo {
            self.lastStereoMode = restoredLastStereo
        }
        if let rawRenderMode = defaults.string(forKey: Self.renderModeDefaultsKey),
           let restoredRenderMode = RenderMode(rawValue: rawRenderMode) {
            self.renderMode = restoredRenderMode
            if restoredRenderMode.isStereo {
                self.lastStereoMode = restoredRenderMode
            }
        }
        if defaults.object(forKey: Self.showFpsDefaultsKey) != nil {
            self.showFps = defaults.bool(forKey: Self.showFpsDefaultsKey)
        }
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
        if let storedScale = defaults.object(forKey: Self.portalWorldScaleDefaultsKey) as? Double,
           storedScale.isFinite {
            self.portalWorldScale = min(max(storedScale, 0.0015), 0.015)
        }
        if let storedWidth = defaults.object(forKey: Self.portalWidthMetersDefaultsKey) as? Double,
           storedWidth.isFinite {
            self.portalWidthMeters = min(max(storedWidth, 0.8), 2.8)
        }
        if let storedHeight = defaults.object(forKey: Self.portalHeightOffsetMetersDefaultsKey) as? Double,
           storedHeight.isFinite {
            self.portalHeightOffsetMeters = min(max(storedHeight, -0.8), 0.8)
        }
        if let storedDist = defaults.object(forKey: Self.portalDistanceMetersDefaultsKey) as? Double,
           storedDist.isFinite {
            self.portalDistanceMeters = min(max(storedDist, 0.8), 3.0)
        }
        self.mods = initialMods ?? []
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
        statusFeedbackEnabled = true
        // Clean interrupted-import leftovers once at launch, then read the installed items,
        // both off the main thread.
        refreshInstalledMods(cleanUpLeftovers: true)
    }

    /// Shows a short status message and clears it after about 2.5 seconds.
    public func showStatusToast(_ message: String, duration: TimeInterval = 2.5) {
        toastDismissTask?.cancel()
        statusToast = message
        toastDismissTask = Task { @MainActor [weak self] in
            let nanos = UInt64(max(duration, 0) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.statusToast = nil
        }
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
                    guard !Task.isCancelled else { return }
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
            beginModImport(from: url)
        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
                return
            }
            modImportError = error.localizedDescription
        }
    }

    /// Classifies and copies a picked mod / texture pack off the main thread with live progress.
    public func beginModImport(from url: URL) {
        guard beginModOperation(.importing) else {
            modImportError = "Another mod or texture pack operation is still in progress."
            return
        }
        modImportError = nil
        modImportSummary = nil
        modImportCancelLock.lock(); modImportCancelled = false; modImportCancelLock.unlock()
        modImportProgress = ModImportProgress(itemName: url.lastPathComponent, filesCopied: 0, totalFiles: 0, bytesCopied: 0, totalBytes: 0, phase: "Scanning")
        let store = modStore
        Task.detached(priority: .userInitiated) {
            let outcome: Result<ModFileStore.ImportOutcome, Error>
            do {
                outcome = .success(try store.importItem(
                    from: url,
                    isCancelled: { [weak self] in
                        guard let self else { return true }
                        self.modImportCancelLock.lock(); defer { self.modImportCancelLock.unlock() }
                        return self.modImportCancelled
                    },
                    progress: { p in
                        // Delivered on the main queue in the order the copy produced them, and
                        // never allowed to move backwards.
                        DispatchQueue.main.async { [weak self] in
                            MainActor.assumeIsolated {
                                guard let self, self.isImportingMod else { return }
                                if let current = self.modImportProgress,
                                   p.phase == "Copying", current.phase == "Copying",
                                   (p.filesCopied < current.filesCopied || p.bytesCopied < current.bytesCopied) {
                                    return
                                }
                                self.modImportProgress = p
                            }
                        }
                    }
                ))
            } catch {
                outcome = .failure(error)
            }
            let reload = Self.reloadTexturesIfNeeded(outcome: outcome, engine: self.modEngine)
            let inventory = store.discover()
            await MainActor.run {
                self.modImportProgress = nil
                switch outcome {
                case .success(let done):
                    self.modImportError = nil
                    let kindText: String
                    switch done.kind {
                    case .texturePack: kindText = "texture pack"
                    case .modFolder, .duskArchive: kindText = "mod"
                    }
                    var summary = "Imported \(kindText) \(done.itemName): \(done.fileCount) file(s), \(Self.formatBytes(done.byteCount))."
                    if done.kind == .texturePack {
                        summary += " " + reload
                    } else if self.modEngine.engineWasStarted && !self.modEngine.engineExited {
                        summary += " Mods are scanned at launch, so it loads the next time the app starts."
                    }
                    if let warning = done.backupExclusionWarning {
                        summary += " " + warning
                    }
                    self.modImportSummary = summary
                case .failure(let error):
                    if case ModStoreError.cancelled = error {
                        self.modImportError = nil
                        self.modImportSummary = "Import cancelled. Nothing was installed."
                    } else {
                        self.modImportError = error.localizedDescription
                    }
                }
                self.applyInventory(inventory, textureCount: nil, texturesEnabled: nil)
                self.endModOperation()
                self.refreshEngineState()
            }
        }
    }

    public func cancelModImport() {
        modImportCancelLock.lock(); modImportCancelled = true; modImportCancelLock.unlock()
    }

    /// Reloads user texture replacements on the engine thread if it is running and returns an
    /// honest description of what the engine reported.
    nonisolated static func reloadTexturesIfNeeded(outcome: Result<ModFileStore.ImportOutcome, Error>, engine: ModEngineControlling) -> String {
        guard case .success(let done) = outcome, done.kind == .texturePack else { return "" }
        return reloadTextureDescription(engine: engine)
    }

    nonisolated static func reloadTextureDescription(engine: ModEngineControlling) -> String {
        guard engine.engineCommandsAvailable else {
            if engine.engineWasStarted && !engine.engineExited {
                return "The engine is starting; texture packs load when it finishes starting or on the next launch."
            }
            return "Texture packs load when the game starts."
        }
        let r = engine.reloadTextureReplacements(timeout: 30)
        switch r.status {
        case .ok:
            if !r.enabledInSettings {
                return "Texture replacements are turned off in the game's graphics settings, so the engine registered 0 textures."
            }
            return "Engine reloaded texture replacements: \(r.registrationCount) texture(s) registered."
        case .engineNotRunning:
            return "The engine stopped before textures could be reloaded; they load on the next launch."
        case .timedOut:
            return "The engine did not reload textures within 30 seconds."
        case .failed:
            return "The engine failed to reload textures."
        }
    }

    nonisolated static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    public func finishDiscImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            beginDiscImport(from: url)
        case .failure(let error):
            discImportError = error.localizedDescription
        }
    }

    /// Copies a disc picked in the Files importer into the app container off the main thread,
    /// then starts the engine. Used by the importer; launch-time discovery uses importDisc(from:).
    public func beginDiscImport(from url: URL) {
        let ext = url.pathExtension.lowercased()
        guard DiscFileStore.discExtensions.contains(ext) else {
            discImportError = DiscFileStore.unsupportedFormatMessage(ext)
            return
        }
        guard !isImportingDisc else { return }
        isImportingDisc = true
        discImportError = nil
        let docs = documentsDirectory
        Task.detached(priority: .userInitiated) {
            let prepared: Result<URL, Error>
            do {
                prepared = .success(try DiscFileStore.prepareDisc(from: url, documentsDirectory: docs))
            } catch {
                prepared = .failure(error)
            }
            await MainActor.run {
                self.isImportingDisc = false
                switch prepared {
                case .success(let dest):
                    _ = self.applyImportedDisc(at: dest, fromUserImport: true)
                case .failure(let error):
                    self.discImportFailed(error.localizedDescription)
                }
            }
        }
    }

    /// Called when the importer's presentation ends (picked or cancelled): reopen the sheet.
    public func importerDidDismiss() {
        guard pendingImport != nil || sheetAfterImport != nil else { return }
        pendingImport = nil
        if suppressSheetReopenAfterDiscImport {
            suppressSheetReopenAfterDiscImport = false
            sheetAfterImport = nil
            return
        }
        if let back = sheetAfterImport {
            sheetAfterImport = nil
            mode = back
        }
    }

    /// Synchronous import (tests). Throws if the item is not a mod or texture pack or the copy
    /// cannot be verified.
    @discardableResult
    func importMod(from url: URL) throws -> ModFileStore.ImportOutcome {
        let outcome = try modStore.importItem(from: url)
        applyInventory(modStore.discover(), textureCount: nil, texturesEnabled: nil)
        refreshEngineState()
        return outcome
    }

    /// Starts an exclusive mod/texture operation. Returns false if another is running.
    private func beginModOperation(_ kind: ModOperationKind) -> Bool {
        guard !isModOperationInProgress else { return false }
        modOperation = kind
        isModOperationInProgress = true
        return true
    }

    private func endModOperation() {
        modOperation = nil
        isModOperationInProgress = false
    }

    public func removeMod(id: String) {
        deletePackagedMod(id: id)
    }

    /// Re-reads installed packs/mods from disk on a background task (walking a multi-GB pack
    /// must not block the UI), then updates the lists on the main thread.
    public func refreshInstalledMods(cleanUpLeftovers: Bool = false) {
        let store = modStore
        inventoryRefreshRequest += 1
        let request = inventoryRefreshRequest
        Task.detached(priority: .userInitiated) {
            // Never while an import is staging files.
            if cleanUpLeftovers { store.cleanUpStaging() }
            let inventory = store.discover()
            await MainActor.run {
                guard request > self.inventoryApplied else { return }
                self.inventoryApplied = request
                self.applyInventory(inventory, textureCount: self.engineTextureRegistrationCount, texturesEnabled: self.engineTextureReplacementsEnabled)
                self.refreshEngineState()
            }
        }
    }

    /// Asks the running engine (on its own thread) for the registered texture count and mod states.
    private func refreshEngineState() {
        let engine = modEngine
        guard engine.engineCommandsAvailable else {
            engineTextureRegistrationCount = nil
            engineTextureReplacementsEnabled = nil
            return
        }
        let ids = packagedMods.compactMap { $0.manifest?.id }
        Task.detached(priority: .userInitiated) {
            let t = engine.textureReplacementCount(timeout: 10)
            var states: [String: ModEngineStateOutcome] = [:]
            for id in ids {
                let st = engine.modState(id: id, timeout: 10)
                if st.status == .ok { states[id] = st }
            }
            await MainActor.run {
                guard engine.engineCommandsAvailable else { return }
                if t.status == .ok {
                    self.engineTextureRegistrationCount = t.registrationCount
                    self.engineTextureReplacementsEnabled = t.enabledInSettings
                }
                for i in self.packagedMods.indices {
                    guard let id = self.packagedMods[i].manifest?.id, let st = states[id] else { continue }
                    self.packagedMods[i].loadedInEngine = st.loaded
                    self.packagedMods[i].activeInEngine = st.active
                    if st.loaded { self.packagedMods[i].enabled = st.enabled }
                }
            }
        }
    }

    private func applyInventory(_ inventory: ModInventory, textureCount: Int?, texturesEnabled: Bool?) {
        // Anything scanned before this point is stale.
        inventoryApplied = max(inventoryApplied, inventoryRefreshRequest)
        texturePacks = inventory.texturePacks
        packagedMods = inventory.mods
        unrecognizedModItems = inventory.unrecognizedMods
        mods = inventory.mods.map(Self.modEntry(for:))
        engineTextureRegistrationCount = textureCount
        engineTextureReplacementsEnabled = texturesEnabled
    }

    /// Number of installed mods and texture packs, for the Settings row.
    var installedModAndPackCount: Int {
        packagedMods.count + texturePacks.count
    }

    public func setTexturePack(id: String, enabled: Bool) {
        performModAction({ store in
            try store.setTexturePack(named: id, enabled: enabled)
            return "Texture pack \(id) \(enabled ? "enabled" : "disabled")."
        }, engineWork: { engine in Self.reloadTextureDescription(engine: engine) })
    }

    public func deleteTexturePack(id: String) {
        performModAction({ store in
            try store.deleteTexturePack(named: id)
            return "Deleted texture pack \(id)."
        }, engineWork: { engine in Self.reloadTextureDescription(engine: engine) })
    }

    public func setPackagedMod(id: String, enabled: Bool) {
        guard !isModOperationInProgress else { return }
        let engine = modEngine
        // The manifest is looked up on disk inside the background action, not in the cached
        // list, which may not have been refreshed yet.
        let lookup: @Sendable (ModFileStore) throws -> ModManifest = { store in
            guard let manifest = store.discover().mods.first(where: { $0.id == id })?.manifest else {
                throw ModStoreError.copyFailed("\(id) has no readable mod.json, so it cannot be enabled or disabled.")
            }
            return manifest
        }
        if engine.engineCommandsAvailable {
            performModAction({ store in
                "Updating \(try lookup(store).name)…"
            }, engineWork: { engine in
                let manifest = try lookup(self.modStore)
                let r = engine.setModEnabled(id: manifest.id, enabled: enabled, timeout: 30)
                switch r.status {
                case .ok:
                    if r.loaded {
                        return "\(manifest.name) \(enabled ? "enabled" : "disabled")."
                    }
                    return "\(manifest.name) \(enabled ? "enabled" : "disabled") in config.json. It is not loaded in this session, so this applies the next time the app starts."
                case .engineNotRunning:
                    throw ModStoreError.copyFailed("The engine stopped before \(manifest.name) could be changed. Try again.")
                case .timedOut:
                    throw ModStoreError.copyFailed("The engine did not apply the change to \(manifest.name) within 30 seconds.")
                case .failed:
                    throw ModStoreError.copyFailed("The engine could not change \(manifest.name).")
                }
            })
            return
        }
        if engine.engineWasStarted && !engine.engineExited {
            modActionError = "The engine is still starting. Try again in a moment."
            return
        }
        performModAction { store in
            let manifest = try lookup(store)
            try store.writeModEnabledToConfig(id: manifest.id, enabled: enabled)
            return "\(manifest.name) \(enabled ? "enabled" : "disabled"). Applies when the game starts."
        }
    }

    public func deletePackagedMod(id: String) {
        performModAction { store in
            guard let mod = store.discover().mods.first(where: { $0.id == id }) else {
                throw ModStoreError.copyFailed("\(id) is no longer installed.")
            }
            try store.deleteMod(at: mod.url)
            return "Deleted mod \(mod.manifest?.name ?? id). A mod loaded in this session stays loaded until the app restarts."
        }
    }

    public func deleteUnrecognizedModItem(id: String) {
        performModAction { store in
            guard let item = store.discover().unrecognizedMods.first(where: { $0.id == id }) else {
                throw ModStoreError.copyFailed("\(id) is no longer present.")
            }
            try store.deleteUnrecognized(at: item.url)
            return "Deleted \(id)."
        }
    }

    /// Runs a filesystem change and the disk re-scan on a background task (deleting a multi-GB
    /// pack must not block the UI), updates the lists on the main thread, then does any
    /// engine-thread work. Exclusive with imports and other mod actions.
    private func performModAction(
        _ change: @escaping @Sendable (ModFileStore) throws -> String,
        engineWork: (@Sendable (ModEngineControlling) throws -> String?)? = nil
    ) {
        guard beginModOperation(.action) else { return }
        modActionError = nil
        let store = modStore
        let engine = modEngine
        Task.detached(priority: .userInitiated) {
            var message: String?
            var changeError: String?
            do {
                message = try change(store)
            } catch {
                changeError = error.localizedDescription
            }
            var extra: String?
            var failure: String?
            if changeError == nil, let engineWork {
                do {
                    extra = try engineWork(engine)
                } catch {
                    failure = error.localizedDescription
                }
            }
            let inventory = store.discover()
            let msg = message
            let ce = changeError
            let e = extra
            let f = failure
            await MainActor.run {
                self.applyInventory(inventory, textureCount: self.engineTextureRegistrationCount, texturesEnabled: self.engineTextureReplacementsEnabled)
                if let ce {
                    self.modActionError = ce
                } else if let msg {
                    if let f {
                        // Do not leave a stale "Updating …" (or success text) when the engine failed.
                        self.modActionError = f
                        self.modImportSummary = nil
                    } else if let e {
                        self.modImportSummary = msg + " " + e
                    } else {
                        self.modImportSummary = msg
                    }
                }
                self.endModOperation()
                self.refreshEngineState()
            }
        }
    }

    private static func modEntry(for mod: PackagedModInfo) -> ModEntry {
        ModEntry(
            id: mod.id,
            name: mod.manifest?.name ?? mod.id,
            version: mod.manifest?.version ?? "",
            author: mod.manifest?.author ?? "",
            description: mod.manifest?.description ?? (mod.manifestError ?? ""),
            kind: .assetOverlay,
            enabled: mod.enabled,
            path: mod.url
        )
    }

    /// Synchronous import used at launch (and by tests). A disc already inside the app's
    /// Documents folder is used in place, so launch does not copy and starts immediately.
    @discardableResult
    public func importDisc(from url: URL) throws -> DiscInfo {
        let ext = url.pathExtension.lowercased()
        guard DiscFileStore.discExtensions.contains(ext) else {
            throw NSError(domain: "DusklightVision", code: 2, userInfo: [
                NSLocalizedDescriptionKey: DiscFileStore.unsupportedFormatMessage(ext)
            ])
        }
        let dest: URL
        do {
            dest = try DiscFileStore.prepareDisc(from: url, documentsDirectory: documentsDirectory)
        } catch {
            discImportFailed(error.localizedDescription)
            throw error
        }
        guard let info = applyImportedDisc(at: dest, fromUserImport: false) else {
            throw NSError(domain: "DusklightVision", code: 3, userInfo: [
                NSLocalizedDescriptionKey: discImportError ?? "The disc could not be started."
            ])
        }
        return info
    }

    private func discImportFailed(_ message: String) {
        // Keep discInfo as it was so the Import button stays visible when no disc is loaded,
        // and bring the disc setup sheet back (if it is not already) so the error is visible.
        discImportError = message
        if sheetAfterImport == .discSetup || mode == .play {
            sheetAfterImport = nil
            mode = .discSetup
        }
    }

    /// Hands a disc that is inside the app container to the engine and updates UI state
    /// only according to what the engine actually did.
    @discardableResult
    private func applyImportedDisc(at dest: URL, fromUserImport: Bool) -> DiscInfo? {
        let ext = dest.pathExtension.lowercased()
        let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
        let info = DiscInfo(
            fileName: dest.lastPathComponent,
            format: ext.uppercased(),
            region: "Auto-Detect (GC/Wii)",
            fileSizeBytes: size,
            path: dest
        )
        let outcome = guest.setDiscPath(dest)
        switch outcome {
        case .started:
            discInfo = info
            discImportError = nil
            if fromUserImport {
                dismissDiscSetupAfterSuccessfulImport()
            }
            showStatusToast("Disc ready: \(info.fileName)")
            return info
        case .alreadyRunning:
            discInfo = info
            discImportError = nil
            showStatusToast("Disc updated (relaunch to load)")
            return info
        case .failed(let reason):
            discImportFailed("Could not start \(info.fileName): \(reason)")
            return nil
        }
    }

    private func dismissDiscSetupAfterSuccessfulImport() {
        if sheetAfterImport == .discSetup {
            // The importer may not have reported its dismissal yet; don't reopen the sheet then.
            suppressSheetReopenAfterDiscImport = true
            sheetAfterImport = nil
        }
        if mode == .discSetup {
            mode = .play
        }
    }

    public func quitGame() {
        mode = .play
        userPaused = true
        guest.requestQuit()
        gameRunning = false
    }

    /// Awaits final cloud-save upload and native engine thread exit with bounded timeouts
    /// before PlayWindow dismisses scenes and terminates the process.
    @MainActor
    public func performQuitShutdown(
        cloudSyncTimeout: TimeInterval = 5.0,
        engineStopTimeout: TimeInterval = 3.0
    ) async {
        if cloudSavesEnabled && cloudSaveStore.hasBookmark {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in
                    await self.syncCloudSavesNow(reason: .quit, downloadTimeout: cloudSyncTimeout)
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(cloudSyncTimeout))
                }
                await group.next()
                group.cancelAll()
            }
        }
        let deadline = Date().addingTimeInterval(max(0, engineStopTimeout))
        while !guest.isEngineStopped && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    public static func defaultDocumentsDirectoryURL() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }

    public static func defaultModsDirectoryURL() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return docs.appendingPathComponent("mods", isDirectory: true)
    }

}

/// Copies a user-picked disc image into the app container so it stays readable after the
/// security-scoped picker access ends and across relaunches.
enum DiscFileStore {
    static let discExtensions: Set<String> = ["iso", "rvz", "gcm"]

    static func unsupportedFormatMessage(_ ext: String) -> String {
        "Unsupported disc format .\(ext). Supply your own GameCube/Wii .iso or .rvz dump."
    }

    static func prepareDisc(from url: URL, documentsDirectory: URL) throws -> URL {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var outcome: Result<URL, Error>?
        // Coordinated read makes an evicted iCloud Drive file download before it is copied.
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
            outcome = Result { try place(readable, documentsDirectory: documentsDirectory) }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else {
            throw NSError(domain: "DusklightVision", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Could not read \(url.lastPathComponent)."
            ])
        }
        return try outcome.get()
    }

    private static func place(_ url: URL, documentsDirectory: URL) throws -> URL {
        let fm = FileManager.default
        let discDir = documentsDirectory.appendingPathComponent("Disc", isDirectory: true)
        guard fm.isReadableFile(atPath: url.path) else {
            throw NSError(domain: "DusklightVision", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "\(url.lastPathComponent) could not be read. If it is in iCloud Drive, make sure it has downloaded, then try again."
            ])
        }
        if isInside(url, directory: documentsDirectory) || isInside(url, directory: discDir) {
            return url
        }

        try fm.createDirectory(at: documentsDirectory, withIntermediateDirectories: true)
        let ext = url.pathExtension.lowercased()
        let staging = documentsDirectory.appendingPathComponent(".importing-\(UUID().uuidString).\(ext)")
        do {
            try fm.copyItem(at: url, to: staging)
        } catch {
            try? fm.removeItem(at: staging)
            throw NSError(domain: "DusklightVision", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "Could not copy \(url.lastPathComponent) into the app: \(error.localizedDescription)"
            ])
        }

        // Staging succeeded: remove any previously imported disc, then move the new one into place.
        for dir in [documentsDirectory, discDir] {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for item in items where discExtensions.contains(item.pathExtension.lowercased()) {
                try? fm.removeItem(at: item)
            }
        }
        var destination = documentsDirectory.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: staging, to: destination)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? destination.setResourceValues(values)
        return destination
    }

    static func isInside(_ url: URL, directory: URL) -> Bool {
        let file = url.standardizedFileURL.resolvingSymlinksInPath().path
        var dir = directory.standardizedFileURL.resolvingSymlinksInPath().path
        if !dir.hasSuffix("/") { dir += "/" }
        return file.hasPrefix(dir) && file != dir
    }
}
