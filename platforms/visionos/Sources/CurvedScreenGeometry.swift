import CoreGraphics
import Foundation

/// Pure math for curved screen geometry and leading-ornament tray follow,
/// matching the layout conventions of nxnative-avp's CurvedScreen.
public enum CurvedScreenGeometry {
    /// Maximum curvature wrap angle in radians (about 52 degrees at curveAmount = 1.0).
    public static let maxArcRadians: CGFloat = 0.90

    /// Picture width assumed before the Play window has reported its live size.
    public static let defaultPictureWidth: CGFloat = 1280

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

    /// Forward clearance, in points, that keeps a centred dialog panel ahead of the curved edges.
    public static let dialogClearance: CGFloat = 24

    /// Width of the picture inside the Play window, in points, as the curved mesh fits it:
    /// the picture keeps the game's aspect ratio and is centred, so its width is the smaller of
    /// the window width and the window height times the aspect. Before the window has reported
    /// its size (zero), the default 1280 pt width is used.
    public static func pictureWidth(
        contentSize: CGSize,
        aspect: CGFloat,
        fallback: CGFloat = defaultPictureWidth
    ) -> CGFloat {
        let w = contentSize.width, h = contentSize.height
        guard w > 0, h > 0 else { return fallback }
        let a = aspect > 0.2 ? aspect : 16.0 / 9.0
        return min(w, h * a)
    }

    /// The curvature actually drawn on the picture: the chosen amount when the curved screen is
    /// on, otherwise 0. Presentations (Settings, Mods, Disc Setup, file pickers) never change it;
    /// the curve stays live while they are open.
    public static func drawnCurveAmount(curved: Bool, curveAmount: CGFloat) -> CGFloat {
        guard curved else { return 0 }
        return max(0, min(1, curveAmount))
    }

    /// Largest curvature in [0, 1] whose edge sagitta at `width` stays within `depthBudget` points.
    /// 1 when the full curve fits (always true at the default 1280 pt width).
    public static func curveAmountWithin(width: CGFloat, depthBudget: CGFloat) -> CGFloat {
        guard width > 0, depthBudget > 0 else { return 0 }
        if sagitta(width: width, curveAmount: 1) <= depthBudget { return 1 }
        var lo: CGFloat = 0, hi: CGFloat = 1
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            if sagitta(width: width, curveAmount: mid) <= depthBudget { lo = mid } else { hi = mid }
        }
        return lo
    }

    /// Curvature drawn by the mesh and used by every overlay Z calculation, so they agree.
    /// Normally the chosen amount; only when the window is resized so wide that the curved edges
    /// would pass the front of the window's content (`depthBudget`, as nxnative-avp's
    /// `dm_curve_amount_within`) is it scaled down to fit.
    public static func fittedCurveAmount(
        width: CGFloat,
        curved: Bool,
        curveAmount: CGFloat,
        depthBudget: CGFloat
    ) -> CGFloat {
        let drawn = drawnCurveAmount(curved: curved, curveAmount: curveAmount)
        guard drawn > 0 else { return 0 }
        return drawn * curveAmountWithin(width: width, depthBudget: depthBudget)
    }

    /// How far the drawn left/right edges stand in front of the picture's centre plane, in points.
    public static func drawnEdgeForwardDepth(
        width: CGFloat,
        curved: Bool,
        curveAmount: CGFloat,
        depthBudget: CGFloat
    ) -> CGFloat {
        sagitta(width: width, curveAmount: fittedCurveAmount(
            width: width, curved: curved, curveAmount: curveAmount, depthBudget: depthBudget))
    }

    /// Extra forward (+Z, toward the viewer) offset in points for an overlay pinned near the
    /// left edge, such as the top-left FPS badge, so it stays just ahead of the curved left edge.
    ///
    /// The curved mesh bends its left and right edges forward by `sagitta`, so the extra offset is
    /// that edge depth plus `clearance`. Returns 0 when the screen is flat (`curved == false`)
    /// or the curvature is effectively zero, leaving the flat overlay depth unchanged.
    /// `width` is the live picture width in points, as for `sagitta` and `trayFollow`.
    public static func edgeOverlayForwardOffset(
        width: CGFloat,
        curved: Bool,
        curveAmount: CGFloat,
        depthBudget: CGFloat = .infinity,
        clearance: CGFloat = edgeOverlayClearance
    ) -> CGFloat {
        let sag = drawnEdgeForwardDepth(width: width, curved: curved, curveAmount: curveAmount, depthBudget: depthBudget)
        guard sag > 0 else { return 0 }
        return sag + max(0, clearance)
    }

    /// Forward (+Z, toward the viewer) offset in points for the centred dialog panel
    /// (Settings, Mods, Disc Setup): the curved edge depth plus `clearance`, so the whole panel
    /// stands in front of the front edge of the curve. 0 when the screen is flat.
    public static func dialogForwardOffset(
        width: CGFloat,
        curved: Bool,
        curveAmount: CGFloat,
        depthBudget: CGFloat = .infinity,
        clearance: CGFloat = dialogClearance
    ) -> CGFloat {
        let sag = drawnEdgeForwardDepth(width: width, curved: curved, curveAmount: curveAmount, depthBudget: depthBudget)
        guard sag > 0 else { return 0 }
        return sag + max(0, clearance)
    }
}
