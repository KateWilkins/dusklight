import CompositorServices
import SwiftUI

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
        ProcessInfo.processInfo.arguments.contains("-UITesting")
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

    var body: some View {
        // Back-aligned in depth: the glass is the back face, and the picture, the FPS
        // badge and the status items all sit just in front of it (see PlayLayout).
        SpatialContainer(alignment: .back) {
            StereoScreenView(model: model)

            if model.showFps {
                Text("\(Int(model.fps)) FPS")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(16)
                    .accessibilityIdentifier("hud.fps")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .frame(depth: PlayLayout.sceneDepth, alignment: .back)
                    .offset(z: overlayZ)
            }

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
        .sheet(isPresented: $model.settingsPresented) {
            SettingsView(model: model)
        }
        .sheet(isPresented: $model.modsPresented) {
            ModsView(model: model)
        }
        .sheet(isPresented: $model.discSetupPresented) {
            DiscSetupView(model: model)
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
