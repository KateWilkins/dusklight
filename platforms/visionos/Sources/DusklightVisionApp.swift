import Metal
import simd
import os
import CompositorServices
import GameController
import SwiftUI
import UniformTypeIdentifiers

/// Diagnostics for opening/closing ImmersiveSpaces (IPD probe and 3D Portal).
/// The subsystem is the app's bundle identifier.
/// Read on a Mac with: log stream --predicate 'subsystem == "dev.twilitrealm.dusk.vision"'
/// (or your own DUSKLIGHT_BUNDLE_ID from Local.xcconfig)
let immersiveLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.twilitrealm.dusk.vision", category: "Immersive")

func describe(_ result: OpenImmersiveSpaceAction.Result) -> String {
    switch result {
    case .opened: return "opened"
    case .userCancelled: return "userCancelled"
    case .error: return "error"
    @unknown default: return "unknown(\(String(describing: result)))"
    }
}

@main
struct DusklightVisionApp: App {
    @State private var model: PlayerModel = {
        let isUITesting = ProcessInfo.processInfo.arguments.contains("-UITesting")
        let guest: DusklightEngineGuest = isUITesting ? MockDusklightGuest() : NativeDusklightGuest()
        let defaults = PlayerModel.defaultsForLaunch()
        let m = PlayerModel(guest: guest, defaults: defaults)
        if !isUITesting, let native = guest as? NativeDusklightGuest {
            let args = ProcessInfo.processInfo.arguments
            if let modeIdx = args.firstIndex(of: "--render-mode"), modeIdx + 1 < args.count {
                switch args[modeIdx + 1].lowercased() {
                case "2d": m.renderMode = .window2D
                case "stereo", "3d": m.renderMode = .stereoWindow
                case "portal": m.renderMode = .immersivePortal
                default: break
                }
            }
            var discPath: String? = ProcessInfo.processInfo.environment["DUSKLIGHT_DISC_PATH"]
            if let dvdIdx = args.firstIndex(of: "--dvd"), dvdIdx + 1 < args.count {
                discPath = args[dvdIdx + 1]
            }
            if discPath == nil || discPath?.isEmpty == true {
                // No disc passed on the command line: fall back to a disc image
                // placed in the app's Documents folder (e.g. copied from the Mac
                // with devicectl, or via the Files app).
                discPath = Self.discInDocuments()?.path
            }
            if let discPath, !discPath.isEmpty, FileManager.default.fileExists(atPath: discPath) {
                let url = URL(fileURLWithPath: discPath)
                if m.cloudSavesEnabled && m.cloudSaveFolderName != nil {
                    // Defer launching the native engine until PlayWindow's pre-launch cloud sync finishes,
                    // so a newer cloud save is in place before Dusklight mounts the memory card.
                    m.deferredLaunchDiscURL = url
                } else {
                    _ = try? m.importDisc(from: url)
                }
            }
        }
        return m
    }()

    /// First .iso/.rvz/.gcm found in the app's Documents directory, or in Documents/Disc, if any.
    /// Hidden staging files from an interrupted import are ignored.
    static func discInDocuments() -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        return discInDocuments(docs)
    }

    static func discInDocuments(_ docs: URL) -> URL? {
        let fm = FileManager.default
        let exts: Set<String> = ["iso", "rvz", "gcm"]
        var found: [URL] = []
        for dir in [docs, docs.appendingPathComponent("Disc", isDirectory: true)] {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            found.append(contentsOf: items.filter { exts.contains($0.pathExtension.lowercased()) })
        }
        return found.sorted { $0.lastPathComponent < $1.lastPathComponent }.first
    }

    var body: some Scene {
        Window("Play", id: SceneID.play) {
            PlayWindow(model: model)
        }
        .defaultSize(width: 1280, height: 720)

        // Flat host window for the system Files picker (disc, mod, cloud-save folder).
        // visionOS pins .fileImporter to its presenting window's modal plane, so it is
        // presented from this separate flat utility panel, which visionOS places in front
        // of the Play window, instead of from the curved Play window. Opened only while a
        // picker is requested; never launched or restored on its own.
        Window("File Picker", id: SceneID.fileImporter) {
            FileImporterWindow(model: model)
        }
        .defaultWindowPlacement { _, _ in WindowPlacement(.utilityPanel) }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)

        ImmersiveSpace(id: SceneID.portal) {
            CompositorLayer(configuration: PortalLayerConfiguration()) { layerRenderer in
                let renderer = PortalShellRenderer(layerRenderer: layerRenderer, model: model)
                renderer.start()
            }
        }
        .immersionStyle(selection: .constant(.mixed), in: .mixed)

        // Invisible one-frame space: reads the distance between the two eye views, then closes.
        ImmersiveSpace(id: SceneID.ipdProbe) {
            CompositorLayer(configuration: IpdProbeLayerConfiguration()) { layerRenderer in
                IpdProbeRenderer(layerRenderer: layerRenderer, model: model).start()
            }
        }
        .immersionStyle(selection: .constant(.mixed), in: .mixed)
    }
}

struct PlayWindow: View {
    @Bindable var model: PlayerModel
    @Environment(\.physicalMetrics) private var metrics
    @State private var shaper = WindowShaper()
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    /// Which ImmersiveSpace this window currently has open, if any.
    private enum OpenSpace { case none, portal, ipdProbe }
    @State private var openSpace: OpenSpace = .none
    /// Serialises immersive-space transitions so a probe and the portal never race.
    @State private var spaceSyncRunning = false
    @State private var spaceSyncPending = false

    private var isUITesting: Bool {
        let args = ProcessInfo.processInfo.arguments
        // -UITestControls shows the in-window test controls while the real engine runs.
        return args.contains("-UITesting") || args.contains("-UITestControls")
    }

    /// Overlays stand just in front of the picture, which is 1 mm in front of the glass.
    /// Curved, the left and right edges bend forward by the sagitta, so the top-left FPS badge
    /// (and the bottom-left UI-test controls) move forward by that edge depth plus a small
    /// clearance and stay just ahead of the curved left edge, like the bottom status items.
    /// The depth comes from the live picture width and the curvature actually drawn.
    private var overlayZ: CGFloat {
        let flat = CGFloat(metrics.convert(0.001, from: .meters)) + PlayLayout.overlayStandoff
        // The 3D Portal placeholder replaces the curved picture, so there is no curved edge then.
        let curvedPictureShowing = model.displayedCurveAmount > 0
            && model.renderMode != .immersivePortal
            && !model.portalRendererActive
        let forward = CurvedScreenGeometry.edgeOverlayForwardOffset(
            width: model.pictureWidth,
            curved: curvedPictureShowing,
            curveAmount: CGFloat(model.displayedCurveAmount)
        )
        return min(flat + forward, PlayLayout.sceneDepth)
    }

    /// Flat screen: pull the ornament back by the distance visionOS floats it forward.
    /// Curved: the left edge comes forward, so the pull-back shrinks as the curve grows.
    private var trayZ: CGFloat {
        guard model.displayedCurveAmount > 0 else { return -PlayLayout.trayStandoff }
        let dz = CurvedScreenGeometry.trayFollow(width: model.pictureWidth, curveAmount: CGFloat(model.displayedCurveAmount)).dz
        let t = min(max(dz / PlayLayout.sceneDepth, 0), 1)
        return dz - PlayLayout.trayStandoff * (1 - t)
    }

    /// Forward offset for the centred dialog panel (Settings, Mods, Disc Setup): the curved
    /// edge depth plus the dialog clearance, so the panel stands in front of the front edge of
    /// the live curve. 0 when flat or when the 3D Portal placeholder replaces the picture.
    private var dialogForwardZ: CGFloat {
        let curvedPictureShowing = model.displayedCurveAmount > 0
            && model.renderMode != .immersivePortal
            && !model.portalRendererActive
        let forward = CurvedScreenGeometry.dialogForwardOffset(
            width: model.pictureWidth,
            curved: curvedPictureShowing,
            curveAmount: CGFloat(model.displayedCurveAmount)
        )
        return min(forward, PlayLayout.sceneDepth)
    }

    private static let modImportTypes: [UTType] = [
        UTType(filenameExtension: "dusk") ?? .zip,
        .folder
    ]

    private static let discImportTypes: [UTType] = [
        UTType(filenameExtension: "iso") ?? .data,
        UTType(filenameExtension: "rvz") ?? .data,
        UTType(filenameExtension: "gcm") ?? .data
    ]

    var body: some View {
        // Back-aligned in depth: the glass is the back face, and the picture, the FPS
        // badge and the status items all sit just in front of it (see PlayLayout).
        SpatialContainer(alignment: .back) {
            if model.renderMode == .immersivePortal || model.portalRendererActive {
                PortalActivePlaceholder(model: model)
            } else {
                StereoScreenView(model: model)
            }

            // Its own view, so the once-a-second FPS change only redraws the badge,
            // not the Play window that owns the sheet.
            FpsBadge(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .frame(depth: PlayLayout.sceneDepth, alignment: .back)
                .offset(z: overlayZ)

            // Deterministic state readout + in-window controls for simulator XCUITests
            // (mirrors nxnative-avp VisionShellUITests pattern because visionOS ornament
            // buttons can be outside the primary XCUI hit-test bounds in simulator).
            if isUITesting {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.guestStateSummary)
                        .font(.caption2.monospaced())
                        .accessibilityIdentifier("guest.state")
                    ModeOrnament(model: model, idPrefix: "inwindow.")
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .frame(depth: PlayLayout.sceneDepth, alignment: .back)
                .offset(z: overlayZ)
            }
        }
        .frame(depth: PlayLayout.sceneDepth, alignment: .back)
        // Live content size, so every curved Z offset follows the window as it is resized.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            if model.playContentSize != size { model.playContentSize = size }
        }
        // Claim gamepad presses for the Game Controller framework (SDL3 -> Aurora) so visionOS
        // does not turn them into pinches on whatever the player is looking at. Covers the
        // 2D/3D Window surface (StereoScreenView) and the 3D Portal placeholder.
        .handlesGameControllerEvents(matching: .gamepad)
        .background(WindowSceneReader { scene in shaper.attach(scene) })
        .ornament(
            visibility: .visible,
            attachmentAnchor: .scene(.leading),
            contentAlignment: .trailing
        ) {
            ModeOrnament(model: model)
                // The ornament is its own scene attachment, so claim gamepad events here too:
                // looking at Screenshot / Play / 3D / Settings and pressing A goes to the game.
                // Eye-gaze + hand pinch on these buttons is unaffected.
                .handlesGameControllerEvents(matching: .gamepad)
                .padding(.trailing, PlayLayout.trayGap)
                // visionOS floats an ornament in front of its anchor; pull it back onto the glass plane.
                .offset(z: trayZ)
        }
        // Settings, Mods and Disc Setup are shown in a centred ornament, not a system sheet:
        // visionOS pins a sheet to the window's modal plane, where the curved edges come
        // forward through it, and gives no way to move it. An ornament honours .offset(z:),
        // so the panel is placed in front of the curved edges while the curve stays live.
        // The panel views are unchanged; their Done buttons call model.closeSheet().
        // Switching between them (e.g. Settings -> Mods) swaps the content in place.
        .ornament(
            visibility: model.presentedSheet != nil ? .visible : .hidden,
            attachmentAnchor: .scene(.center),
            contentAlignment: .center
        ) {
            if let sheet = model.presentedSheet {
                PlaySheetContent(model: model, initial: sheet)
                    .glassBackgroundEffect()
                    // Claim gamepad presses while a panel is open, as on the Play window.
                    .handlesGameControllerEvents(matching: .gamepad)
                    .offset(z: dialogForwardZ)
            }
        }
        // The ornament has no onDismiss. When a panel closes (Done, or to make way for a
        // file picker) run the same follow-up the sheet's onDismiss ran.
        .onChange(of: model.presentedSheet) { old, new in
            if old != nil && new == nil {
                model.sheetDidDismiss()
            }
        }
        // File pickers are presented by the separate flat File Picker window. They open only
        // after the requesting panel has closed, and that panel reopens afterwards.
        .onChange(of: model.importerPresented) { _, presented in
            if presented {
                openWindow(id: SceneID.fileImporter)
            } else {
                model.importerDidDismiss()
                dismissWindow(id: SceneID.fileImporter)
            }
        }
        .preferredSurroundingsEffect(model.dimming.effect)
        .task {
            if !isUITesting {
                await model.performInitialCloudSyncAndLaunchIfNeeded()
            }
            await syncImmersiveSpaces()
        }
        .task {
            guard !isUITesting else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { break }
                await model.pollCloudSavesIfLocalChanged()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard !isUITesting else { return }
            switch phase {
            case .active:
                model.syncCloudSaves(reason: .foreground)
            case .background, .inactive:
                model.syncCloudSaves(reason: .background)
            @unknown default:
                break
            }
        }
        .onChange(of: model.renderMode) { _, _ in
            Task { await syncImmersiveSpaces() }
        }
        .onChange(of: model.portalRetryRequests) { _, _ in
            Task { await syncImmersiveSpaces() }
        }
        .onChange(of: model.gameRunning) { _, running in
            guard !running, !isUITesting else { return }
            Task { @MainActor in
                await model.performQuitShutdown(cloudSyncTimeout: 5.0, engineStopTimeout: 3.0)
                if openSpace != .none {
                    await dismissImmersiveSpace()
                    openSpace = .none
                }
                dismissWindow(id: SceneID.fileImporter)
                dismissWindow(id: SceneID.play)
                try? await Task.sleep(for: .milliseconds(50))
                exit(0)
            }
        }
    }

    /// Keeps the open ImmersiveSpace in step with renderMode:
    /// - 3D Portal: the portal space is open.
    /// - 3D Window: if the headset IPD is not known yet, briefly open the IPD probe, then close it.
    /// - otherwise: nothing is open.
    /// Never changes renderMode itself.
    @MainActor
    private func syncImmersiveSpaces() async {
        guard !isUITesting else { return }
        if spaceSyncRunning {
            spaceSyncPending = true
            return
        }
        spaceSyncRunning = true
        defer { spaceSyncRunning = false }
        repeat {
            spaceSyncPending = false
            await reconcileImmersiveSpaces()
        } while spaceSyncPending
    }

    @MainActor
    private func reconcileImmersiveSpaces() async {
        if model.renderMode == .immersivePortal {
            if openSpace == .ipdProbe {
                immersiveLog.info("dismissImmersiveSpace: closing IPD probe to make way for 3D Portal")
                await dismissImmersiveSpace()
                openSpace = .none
                model.isProbingIpd = false
            }
            if openSpace == .none {
                let result = await openImmersiveSpace(id: SceneID.portal)
                immersiveLog.info("openImmersiveSpace(id: \(SceneID.portal, privacy: .public)) -> \(describe(result), privacy: .public)")
                switch result {
                case .opened:
                    openSpace = .portal
                    model.portalRendererActive = true
                    model.portalSpaceError = nil
                case .userCancelled:
                    model.portalSpaceError = "visionOS cancelled opening the 3D Portal space."
                case .error:
                    model.portalSpaceError = "visionOS refused to open the 3D Portal space (error)."
                @unknown default:
                    model.portalSpaceError = "Unknown result opening the 3D Portal space."
                }
            }
            return
        }

        if openSpace == .portal {
            immersiveLog.info("dismissImmersiveSpace: closing 3D Portal (mode is \(model.renderMode.rawValue, privacy: .public))")
            await dismissImmersiveSpace()
            openSpace = .none
            // Wait briefly for PortalShellRenderer's background thread to exit cleanly before
            // StereoScreenView mounts and resumes calling renderFrame().
            let teardownDeadline = Date().addingTimeInterval(1.0)
            while model.portalRendererActive && Date() < teardownDeadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            model.portalRendererActive = false
        }
        model.portalSpaceError = nil

        guard model.needsIpdProbe, openSpace == .none else { return }

        model.beginIpdProbe()
        let probeResult = await openImmersiveSpace(id: SceneID.ipdProbe)
        immersiveLog.info("openImmersiveSpace(id: \(SceneID.ipdProbe, privacy: .public)) -> \(describe(probeResult), privacy: .public)")
        guard case .opened = probeResult else {
            // Simulator or visionOS refused the space: keep the 6.3 cm default.
            model.isProbingIpd = false
            if case .userCancelled = probeResult {
                model.noteIpdProbeFailure("user cancelled")
            } else {
                model.noteIpdProbeFailure("open failed")
            }
            return
        }
        openSpace = .ipdProbe

        // Wait for the probe to report, the user to switch modes, or the 2 s safety timeout.
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline,
              !model.ipdProbeFinished,
              !model.hasMeasuredIpd,
              model.renderMode == .stereoWindow {
            try? await Task.sleep(for: .milliseconds(40))
        }

        if openSpace == .ipdProbe {
            immersiveLog.info("dismissImmersiveSpace: closing IPD probe (measured: \(model.hasMeasuredIpd), renderer finished: \(model.ipdProbeFinished))")
            await dismissImmersiveSpace()
            openSpace = .none
        }
        model.isProbingIpd = false
        if !model.hasMeasuredIpd && model.renderMode == .stereoWindow {
            immersiveLog.error("IPD probe closed without a measurement; keeping the 63 mm default")
            model.noteIpdProbeFailure("timeout")
        }
    }
}

/// Content of the flat File Picker utility window. Hosts the system Files picker for the
/// disc, mod, or cloud-save folder import that asked for it, and closes the window's part of
/// the flow through the same model calls the Play window used before.
struct FileImporterWindow: View {
    @Bindable var model: PlayerModel
    @Environment(\.dismissWindow) private var dismissWindow

    private static let modImportTypes: [UTType] = [
        UTType(filenameExtension: "dusk") ?? .zip,
        .folder
    ]

    private static let discImportTypes: [UTType] = [
        UTType(filenameExtension: "iso") ?? .data,
        UTType(filenameExtension: "rvz") ?? .data,
        UTType(filenameExtension: "gcm") ?? .data
    ]

    private var importerTypes: [UTType] {
        switch model.pendingImport {
        case .disc: return Self.discImportTypes
        case .cloudFolder: return [.folder]
        case .mod, .none: return Self.modImportTypes
        }
    }

    private var prompt: String {
        switch model.pendingImport {
        case .disc: return "Choose a Twilight Princess disc image (.iso / .rvz)"
        case .cloudFolder: return "Choose the cloud save folder"
        case .mod, .none: return "Choose a texture pack folder, mod folder, or .dusk archive"
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder")
                .font(.system(size: 36, weight: .light))
            Text(prompt)
                .font(.callout)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(minWidth: 360, minHeight: 160)
        .accessibilityIdentifier("filePicker.host")
        .fileImporter(
            isPresented: $model.importerPresented,
            allowedContentTypes: importerTypes
        ) { result in
            model.finishImport(result)
        }
        .onAppear {
            // Nothing to pick (e.g. the window was reopened on its own): close it again.
            if !model.importerPresented && model.pendingImport == nil {
                dismissWindow(id: SceneID.fileImporter)
            }
        }
        .onDisappear {
            // The panel was closed without the picker reporting a result: treat it as a
            // cancel so the panel that asked for the picker comes back.
            guard model.importerPresented || model.pendingImport != nil else { return }
            model.importerPresented = false
            model.importerDidDismiss()
        }
    }
}

/// Picks the content of the centred dialog panel (Settings, Mods or Disc Setup) from the model.
private struct PlaySheetContent: View {
    @Bindable var model: PlayerModel
    let initial: PlayMode
    @State private var lastShown: PlayMode?

    var body: some View {
        // While dismissing, mode is already .play; keep showing the sheet that was open.
        let shown = model.mode == .play ? (lastShown ?? initial) : model.mode
        Group {
        switch shown {
        case .settings:
            SettingsView(model: model)
        case .mods:
            ModsView(model: model)
        case .discSetup:
            DiscSetupView(model: model)
        case .play:
            Color.clear
        }
        }
        .onChange(of: model.mode, initial: true) { _, mode in
            if mode != .play { lastShown = mode }
        }
    }
}

/// FPS readout. Reads model.fps here so only this view observes it.
private struct FpsBadge: View {
    let model: PlayerModel

    var body: some View {
        if model.showFps {
            Text("\(Int(model.fps)) FPS")
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(16)
                .accessibilityIdentifier("hud.fps")
        }
    }
}

/// Shown in the Play window while 3D Portal ImmersiveSpace owns rendering,
/// preventing StereoScreenView from racing with PortalShellRenderer while keeping controls reachable.
/// If the portal space failed to open, shows the failure and a Retry button instead of claiming it is open.
private struct PortalActivePlaceholder: View {
    @Bindable var model: PlayerModel

    var body: some View {
        VStack(spacing: 16) {
            if let error = model.portalSpaceError {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.orange)
                Text("3D Portal Could Not Open")
                    .font(.title2.weight(.semibold))
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                    .accessibilityIdentifier("portal.error")
                HStack(spacing: 16) {
                    Button("Retry") {
                        model.requestPortalRetry()
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("portal.retry")
                    Button("Exit 3D Portal") {
                        model.renderMode = .stereoWindow
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("portal.exit")
                }
            } else {
                Image(systemName: "view.3d")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.teal)
                Text("3D Portal Active")
                    .font(.title2.weight(.semibold))
                Text("Look ahead for the floating Twilight Princess portal.\nUse the side controls or Settings to adjust scale or switch modes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                if let status = model.portalRenderStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("portal.status")
                }
                if let toast = model.statusToast {
                    Text(toast)
                        .font(.caption)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(.thinMaterial, in: Capsule())
                        .accessibilityIdentifier("portal.toast")
                }
                if model.renderMode != .immersivePortal {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Closing 3D Portal…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    HStack(spacing: 14) {
                        Button {
                            model.recenterPortal()
                        } label: {
                            Label("Recenter Portal", systemImage: "scope")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("portal.recenter")

                        Button("Exit 3D Portal") {
                            model.renderMode = .stereoWindow
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("portal.exit")
                    }
                    // TEMP: Portal World Scale mode comparison toggle (see PortalWorldScaleModeToggle.swift).
                    PortalWorldScaleModeToggle(model: model)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        // While 3D Portal is active the Play window shows this placeholder; keep gamepad
        // presses (including on Retry / Recenter / Exit) going to the game.
        .handlesGameControllerEvents(matching: .gamepad)
    }
}

/// Layer configuration for the IPD probe: same stereo layout choice as the portal.
struct IpdProbeLayerConfiguration: CompositorLayerConfiguration {
    func makeConfiguration(capabilities: LayerRenderer.Capabilities, configuration: inout LayerRenderer.Configuration) {
        configuration.colorFormat = .rgba16Float
        configuration.depthFormat = .depth32Float
        configuration.layout = capabilities.supportedLayouts(options: []).contains(.layered) ? .layered : .dedicated
        // The probe only clears to transparent; no rasterization rate maps are needed.
        configuration.isFoveationEnabled = false
    }
}

/// Renders fully transparent frames in a mixed ImmersiveSpace just long enough to read
/// the distance between the left and right eye views, which is the headset's IPD.
final class IpdProbeRenderer {
    private let layerRenderer: LayerRenderer
    private let commandQueue: MTLCommandQueue
    private let model: PlayerModel

    init(layerRenderer: LayerRenderer, model: PlayerModel) {
        self.layerRenderer = layerRenderer
        self.commandQueue = layerRenderer.device.makeCommandQueue()!
        self.model = model
    }

    func start() {
        immersiveLog.info("IPD probe renderer started; layer state = \(String(describing: self.layerRenderer.state), privacy: .public)")
        let thread = Thread { [self] in
            self.run()
        }
        thread.name = "dusklight.ipd.probe"
        thread.start()
    }

    private func run() {
        let deadline = Date().addingTimeInterval(1.8)
        var lastState: String?
        while Date() < deadline {
            let state = String(describing: layerRenderer.state)
            if state != lastState {
                immersiveLog.info("IPD probe layerRenderer.state = \(state, privacy: .public)")
                lastState = state
            }
            switch layerRenderer.state {
            case .paused:
                layerRenderer.waitUntilRunning()
            case .running:
                if autoreleasepool(invoking: { renderFrameAndMeasure() }) {
                    finish()
                    return
                }
            case .invalidated:
                immersiveLog.info("IPD probe layer invalidated before a measurement")
                finish()
                return
            @unknown default:
                finish()
                return
            }
        }
        immersiveLog.error("IPD probe timed out after 1.8 s without a stereo drawable")
        finish()
    }

    /// Returns true once a stereo drawable was seen (whether or not the IPD looked plausible).
    private func renderFrameAndMeasure() -> Bool {
        guard let frame = layerRenderer.queryNextFrame() else { return false }
        frame.startUpdate()
        frame.endUpdate()

        let drawables = frame.queryDrawables()
        guard !drawables.isEmpty, let commandBuffer = commandQueue.makeCommandBuffer() else {
            return false
        }
        frame.startSubmission()

        // Collect every eye position (device space). Layered layout has both views in one
        // drawable; dedicated layout has one view per drawable.
        var eyePositions: [SIMD3<Float>] = []
        var viewLog: [String] = []
        for (di, drawable) in drawables.enumerated() {
            for (vi, view) in drawable.views.enumerated() {
                let c = view.transform.columns.3
                eyePositions.append(SIMD3<Float>(c.x, c.y, c.z))
                viewLog.append(String(format: "drawable %d view %d pos (%.4f, %.4f, %.4f)", di, vi, c.x, c.y, c.z))
            }
            clearTransparent(drawable: drawable, commandBuffer: commandBuffer)
            drawable.encodePresent(commandBuffer: commandBuffer)
        }
        commandBuffer.commit()
        frame.endSubmission()

        let summary = "drawables=\(drawables.count) views=\(eyePositions.count) [\(viewLog.joined(separator: "; "))]"
        guard eyePositions.count >= 2 else {
            immersiveLog.info("IPD probe frame has fewer than 2 eye views: \(summary, privacy: .public)")
            return false
        }
        let ipd = Double(simd_distance(eyePositions[0], eyePositions[1]))
        immersiveLog.info("IPD probe \(summary, privacy: .public) -> IPD \(String(format: "%.2f", ipd * 1000.0), privacy: .public) mm")
        if ipd.isFinite && ipd > 0.02 && ipd < 0.2 {
            let m = model
            Task { @MainActor in
                m.applyMeasuredIpd(ipd)
                m.ipdProbeFinished = true
            }
        } else {
            immersiveLog.error("IPD probe saw stereo views but the IPD was not plausible; ignoring it")
        }
        return true
    }

    private func clearTransparent(drawable: LayerRenderer.Drawable, commandBuffer: MTLCommandBuffer) {
        for (index, texture) in drawable.colorTextures.enumerated() {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            if index < drawable.depthTextures.count {
                pass.depthAttachment.texture = drawable.depthTextures[index]
                pass.depthAttachment.loadAction = .clear
                pass.depthAttachment.storeAction = .dontCare
                pass.depthAttachment.clearDepth = 0.0
            }
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                enc.endEncoding()
            }
        }
    }

    private func finish() {
        let m = model
        Task { @MainActor in
            m.ipdProbeFinished = true
        }
    }
}
