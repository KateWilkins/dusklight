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
}
