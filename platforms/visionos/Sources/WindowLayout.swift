import GameController
import SwiftUI
import UIKit

/// Depth layout of the Play window, following nxnative-avp's PlayLayout.
///
/// A RealityView in a plain window is given a deep content volume and centres its
/// content in that volume, so the game picture stood well in front of the window
/// glass. SwiftUI overlays (FPS, status) stayed on the glass behind it, and the
/// leading ornament floats in front of its anchor. The result on the headset was
/// three separated planes, and the extra depth pushed the window's drag bar and
/// resize controls out of view.
///
/// The window content now has one fixed depth. The glass is its back face; the
/// picture sits 1 mm in front of the glass, the overlays just in front of the
/// picture, and the ornament is pulled back onto the glass plane.
enum PlayLayout {
    /// Depth of the window's content, in points (200 pt is about 15 cm).
    static let sceneDepth: CGFloat = 200
    /// Gap between the leading ornament and the window's left edge.
    static let trayGap: CGFloat = 18
    /// How far visionOS floats an ornament in front of its anchor (estimate from nxnative-avp).
    static let trayStandoff: CGFloat = 20
    /// How far overlays stand in front of the picture.
    static let overlayStandoff: CGFloat = 2
    /// The game's render target is 1280x720.
    static let gameAspect: Double = 16.0 / 9.0
}

/// UIKit backstop for gamepad routing (matches nxnative-avp and SM64-Vision).
///
/// On visionOS, controller presses are converted into pinch events on the gazed view unless
/// a `GCEventInteraction` claims them. With `receivesEventsInView = false` the claimed gamepad
/// events are delivered exclusively through the Game Controller framework, which SDL3 reads.
enum GamepadEventClaim {
    /// Attaches one gamepad-claiming `GCEventInteraction` to `window`. Safe to call repeatedly:
    /// if the window already has a `GCEventInteraction`, nothing is added.
    @MainActor
    @discardableResult
    static func install(on window: UIWindow) -> GCEventInteraction {
        if let existing = window.interactions.compactMap({ $0 as? GCEventInteraction }).first {
            return existing
        }
        let interaction = GCEventInteraction()
        interaction.handledEventTypes = .gamepad
        interaction.receivesEventsInView = false
        window.addInteraction(interaction)
        return interaction
    }
}

/// Hidden UIKit view that hands its UIWindowScene to the window shaper
/// and claims gamepad events on the Play window.
struct WindowSceneReader: UIViewRepresentable {
    let onScene: @MainActor (UIWindowScene) -> Void

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onScene = onScene
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.onScene = onScene
        if let window = view.window { GamepadEventClaim.install(on: window) }
        if let scene = view.window?.windowScene { onScene(scene) }
    }

    final class ReaderView: UIView {
        var onScene: (@MainActor (UIWindowScene) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { GamepadEventClaim.install(on: window) }
            if let scene = window?.windowScene { onScene?(scene) }
        }
    }
}

/// Keeps the Play window at the game's aspect ratio and lets it resize only
/// uniformly, so the picture is never stretched or letterboxed.
@MainActor
final class WindowShaper {
    private(set) weak var scene: UIWindowScene?
    private var shaped = false

    func attach(_ scene: UIWindowScene) {
        guard scene !== self.scene else { return }
        self.scene = scene
        shaped = false
        shape()
    }

    func shape() {
        guard let scene, !shaped else { return }
        shaped = true
        let aspect = PlayLayout.gameAspect
        let bounds = scene.effectiveGeometry.coordinateSpace.bounds.size
        // Keep the current width when the window is landscape; if it opened or was
        // restored as a portrait window, rebuild a landscape size from its height.
        var width = bounds.width >= bounds.height ? bounds.width : bounds.height * aspect
        if width < 640 { width = 1280 }
        width = min(width, 2560)
        let size = CGSize(width: width, height: width / aspect)
        let prefs = UIWindowScene.GeometryPreferences.Vision(
            size: size,
            minimumSize: CGSize(width: 480, height: 480 / aspect),
            maximumSize: CGSize(width: 3840, height: 3840 / aspect),
            resizingRestrictions: .uniform
        )
        NSLog("[DusklightVision] window shape: current %.0fx%.0f, requesting uniform %.0fx%.0f",
              bounds.width, bounds.height, size.width, size.height)
        scene.requestGeometryUpdate(prefs) { error in
            NSLog("[DusklightVision] window shape refused: \(error.localizedDescription)")
        }
    }
}
