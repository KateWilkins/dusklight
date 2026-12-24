import CompositorServices
import SwiftUI

@main
struct DusklightVisionApp: App {
    @State private var model: PlayerModel = {
        let isUITesting = ProcessInfo.processInfo.arguments.contains("-UITesting")
        let guest: DusklightEngineGuest = isUITesting ? MockDusklightGuest() : NativeDusklightGuest()
        return PlayerModel(guest: guest)
    }()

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
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    @State private var immersiveOpen = false

    private var isUITesting: Bool {
        ProcessInfo.processInfo.arguments.contains("-UITesting")
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            StereoScreenView(model: model)

            if model.showFps {
                Text("\(Int(model.fps)) FPS")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(16)
                    .accessibilityIdentifier("hud.fps")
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
            }
        }
        .ornament(
            visibility: .visible,
            attachmentAnchor: .scene(.leading),
            contentAlignment: .trailing
        ) {
            ModeOrnament(model: model)
                .padding(.trailing, 18)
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
