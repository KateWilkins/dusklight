import CoreGraphics
import Foundation

/// Pure math for curved screen geometry and leading-ornament tray follow,
/// matching the layout conventions of nxnative-avp's CurvedScreen.
public enum CurvedScreenGeometry {
    /// Maximum curvature wrap angle in radians (about 52 degrees at curveAmount = 1.0).
    public static let maxArcRadians: CGFloat = 0.90

    /// Returns the cylinder radius in points for a given picture width and curvature [0, 1].
    /// Returns nil when flat (curveAmount <= 0.001).
    public static func radius(width: CGFloat, curveAmount: CGFloat) -> CGFloat? {
        let clamped = max(0, min(1, curveAmount))
        guard width > 0, clamped > 0.001 else { return nil }
        let arc = clamped * maxArcRadians
        return width / arc
    }

    /// How far the left/right edges curve forward (in points) toward the viewer.
    public static func sagitta(width: CGFloat, curveAmount: CGFloat) -> CGFloat {
        guard let r = radius(width: width, curveAmount: curveAmount) else { return 0 }
        let halfAngle = (width / r) * 0.5
        return r * (1.0 - cos(halfAngle))
    }

    /// How far the left edge pulls inward horizontally (dx >= 0) and forward (dz >= 0)
    /// so the leading ornament tray stays aligned with the curved screen edge.
    public static func trayFollow(width: CGFloat, curveAmount: CGFloat) -> (dx: CGFloat, dz: CGFloat) {
        guard let r = radius(width: width, curveAmount: curveAmount) else { return (0, 0) }
        let halfAngle = (width / r) * 0.5
        let projectedHalfWidth = r * sin(halfAngle)
        let dx = max(0, (width * 0.5) - projectedHalfWidth)
        let dz = r * (1.0 - cos(halfAngle))
        return (dx, dz)
    }

    /// Forward clearance, in points, that keeps a left-edge overlay just ahead of the curved edge.
    /// Matches `PlayLayout.overlayStandoff`, the gap flat overlays keep in front of the picture.
    public static let edgeOverlayClearance: CGFloat = 2

    /// Curvature actually drawn on the picture: the chosen amount when the curved screen is on
    /// and nothing covers the Play window, otherwise 0 (flat). While a sheet or system file
    /// importer is presented the picture is drawn flat, so its edges stay on the glass plane and
    /// can never come forward through the presentation.
    public static func displayedCurveAmount(curved: Bool, curveAmount: CGFloat, presentationCoversWindow: Bool) -> CGFloat {
        guard curved, !presentationCoversWindow else { return 0 }
        return max(0, min(1, curveAmount))
    }

    /// How far the drawn left/right edges stand in front of the picture's centre plane, in points.
    /// 0 while flat, including while a presentation covers the window.
    public static func drawnEdgeForwardDepth(
        width: CGFloat,
        curved: Bool,
        curveAmount: CGFloat,
        presentationCoversWindow: Bool
    ) -> CGFloat {
        let drawn = displayedCurveAmount(curved: curved, curveAmount: curveAmount, presentationCoversWindow: presentationCoversWindow)
        return sagitta(width: width, curveAmount: drawn)
    }

    /// Extra forward (+Z, toward the viewer) offset in points for an overlay pinned near the
    /// left edge, such as the top-left FPS badge, so it stays just ahead of the curved left edge.
    ///
    /// The curved mesh bends its left and right edges forward by `sagitta`, so the extra offset is
    /// that edge depth plus `clearance`. Returns 0 when the screen is flat (`curved == false`)
    /// or the curvature is effectively zero, leaving the flat overlay depth unchanged.
    /// `width` is the picture width in points, as for `sagitta` and `trayFollow`.
    public static func edgeOverlayForwardOffset(
        width: CGFloat,
        curved: Bool,
        curveAmount: CGFloat,
        clearance: CGFloat = edgeOverlayClearance
    ) -> CGFloat {
        guard curved else { return 0 }
        let sag = sagitta(width: width, curveAmount: curveAmount)
        guard sag > 0 else { return 0 }
        return sag + max(0, clearance)
    }
}
