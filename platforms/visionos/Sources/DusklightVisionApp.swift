import CompositorServices
import SwiftUI
import UniformTypeIdentifiers

@main
struct DusklightVisionApp: App {
    @State private var model: PlayerModel = {
        let isUITesting = ProcessInfo.processInfo.arguments.contains("-UITesting")
        let guest: DusklightEngineGuest = isUITesting ? MockDusklightGuest() : NativeDusklightGuest()
        let m = PlayerModel(guest: guest)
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
                _ = try? m.importDisc(from: url)
            }
        }
        return m
    }()

    /// First .iso/.rvz/.gcm found directly in the app's Documents directory, if any.
    static func discInDocuments() -> URL? {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first,
              let items = try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil) else {
            return nil
        }
        let exts: Set<String> = ["iso", "rvz", "gcm"]
        return items
            .filter { exts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .first
    }

    var body: some Scene {
        Window("Play", id: SceneID.play) {
            PlayWindow(model: model)
        }
        .defaultSize(width: 1280, height: 720)

        ImmersiveSpace(id: SceneID.portal) {
            CompositorLayer(configuration: PortalLayerConfiguration()) { layerRenderer in
                let renderer = PortalShellRenderer(layerRenderer: layerRenderer, model: model)
                renderer.start()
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
    @State private var immersiveOpen = false

    private var isUITesting: Bool {
        let args = ProcessInfo.processInfo.arguments
        // -UITestControls shows the in-window test controls while the real engine runs.
        return args.contains("-UITesting") || args.contains("-UITestControls")
    }

    /// Overlays stand just in front of the picture, which is 1 mm in front of the glass.
    private var overlayZ: CGFloat {
        CGFloat(metrics.convert(0.001, from: .meters)) + PlayLayout.overlayStandoff
    }

    /// Flat screen: pull the ornament back by the distance visionOS floats it forward.
    /// Curved: the left edge comes forward, so the pull-back shrinks as the curve grows.
    private var trayZ: CGFloat {
        guard model.curved else { return -PlayLayout.trayStandoff }
        let dz = CurvedScreenGeometry.trayFollow(width: 1280, curveAmount: CGFloat(model.curveAmount)).dz
        let t = min(max(dz / PlayLayout.sceneDepth, 0), 1)
        return dz - PlayLayout.trayStandoff * (1 - t)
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

    private var importerTypes: [UTType] {
        model.pendingImport == .disc ? Self.discImportTypes : Self.modImportTypes
    }

    var body: some View {
        // Back-aligned in depth: the glass is the back face, and the picture, the FPS
        // badge and the status items all sit just in front of it (see PlayLayout).
        SpatialContainer(alignment: .back) {
            if model.renderMode == .immersivePortal {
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
        .background(WindowSceneReader { scene in shaper.attach(scene) })
        .ornament(
            visibility: .visible,
            attachmentAnchor: .scene(.leading),
            contentAlignment: .trailing
        ) {
            ModeOrnament(model: model)
                .padding(.trailing, PlayLayout.trayGap)
                // visionOS floats an ornament in front of its anchor; pull it back onto the glass plane.
                .offset(z: trayZ)
        }
        // One sheet for Settings, Mods and disc setup. Switching between them (e.g.
        // Settings -> Mods) swaps the content inside the same presented sheet instead of
        // dismissing one sheet modifier and presenting another.
        .sheet(item: $model.presentedSheet, onDismiss: {
            model.sheetDidDismiss()
        }) { sheet in
            PlaySheetContent(model: model, initial: sheet)
        }
        // File importers live on the Play window, not inside a sheet. They open only
        // after the requesting sheet has closed, and that sheet reopens afterwards.
        .fileImporter(
            isPresented: $model.importerPresented,
            allowedContentTypes: importerTypes
        ) { result in
            model.finishImport(result)
        }
        .onChange(of: model.importerPresented) { _, presented in
            if !presented {
                model.importerDidDismiss()
            }
        }
        .preferredSurroundingsEffect(model.dimming.effect)
        .task {
            guard !isUITesting else { return }
            if model.renderMode == .immersivePortal && !immersiveOpen {
                let result = await openImmersiveSpace(id: SceneID.portal)
                if case .opened = result {
                    immersiveOpen = true
                }
            }
        }
        .onChange(of: model.renderMode) { _, newMode in
            guard !isUITesting else { return }
            Task {
                if newMode == .immersivePortal && !immersiveOpen {
                    let result = await openImmersiveSpace(id: SceneID.portal)
                    if case .opened = result {
                        immersiveOpen = true
                    }
                } else if newMode != .immersivePortal && immersiveOpen {
                    await dismissImmersiveSpace()
                    immersiveOpen = false
                }
            }
        }
    }
}

/// Picks the content of the single Play-window sheet from the model.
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
private struct PortalActivePlaceholder: View {
    @Bindable var model: PlayerModel

    var body: some View {
        VStack(spacing: 16) {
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
            Button("Exit 3D Portal") {
                model.renderMode = .stereoWindow
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("portal.exit")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
    }
}
