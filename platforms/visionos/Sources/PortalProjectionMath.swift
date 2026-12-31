import simd

/// TEMP (Kate, 31 Dec 2026): which Portal World Scale maths is used, so the two can be compared
/// on the headset with the temporary toggle. Remove together with the toggle once decided.
public enum PortalWorldScaleMode: String, CaseIterable, Sendable {
    /// Option 1: true window maths; ex, ey, ez and the portal size are divided by worldScale.
    case window
    /// Option 3: world scaled about the glass centre; eye stays anchored (zShift = 0).
    case squash

    public var title: String {
        switch self {
        case .window: return "Window"
        case .squash: return "Squash"
        }
    }

    public var other: PortalWorldScaleMode { self == .window ? .squash : .window }
}

/// Pure math for Kooima head-tracked 3D Portal placement and eye-parameter conversion.
/// Actual off-axis & Kooima GX projection matrices are computed in C++ (src/dusk/vision_stereo.cpp).
public enum PortalProjectionMath {
    /// Portal-local eye position and portal rectangle dimensions in Twilight Princess game units.
    public struct KooimaPortalEye: Equatable, Sendable {
        public let ex: Float
        public let ey: Float
        public let ez: Float
        public let halfWidth: Float
        public let halfHeight: Float
        public let refDistance: Float
        /// Squash mode only: uniform scale of the world about the glass centre (1 = unchanged).
        public let squashScale: Float

        public init(ex: Float, ey: Float, ez: Float, halfWidth: Float, halfHeight: Float, refDistance: Float, squashScale: Float = 1.0) {
            self.ex = ex
            self.ey = ey
            self.ez = ez
            self.halfWidth = halfWidth
            self.halfHeight = halfHeight
            self.refDistance = refDistance
            self.squashScale = squashScale
        }
    }

    /// Transforms an eye's room-space position into the locked portal quad's local frame (in metres).
    /// Portal local frame: +X right, +Y up, +Z normal pointing toward the viewer.
    public static func portalLocalEyePosition(
        deviceTransform: simd_float4x4,
        eyeLocal: simd_float4x4,
        portalPlacement: simd_float4x4
    ) -> SIMD3<Float> {
        let eyeWorld = deviceTransform * eyeLocal
        let eyeWorldPos = SIMD4<Float>(eyeWorld.columns.3.x, eyeWorld.columns.3.y, eyeWorld.columns.3.z, 1.0)
        let eyeLocalPos = portalPlacement.inverse * eyeWorldPos
        return SIMD3<Float>(eyeLocalPos.x, eyeLocalPos.y, eyeLocalPos.z)
    }

    /// Maximum world-scale slider value (15 mm/TP unit).
    public static let maxWorldScale: Float = 0.015

    /// Computes Kooima off-axis portal eye parameters in Twilight Princess game units.
    ///
    /// The portal glass sits at `z_base = -glassDepthUnits` in TP camera space (default 150 u).
    /// `worldScale` is metres per TP game unit (slider 0.0015 = Diorama ... 0.015 = Life-size).
    ///
    /// Two TEMP comparison modes (Kate, 31 Dec 2026):
    ///
    /// * `.window` (option 1, true window maths): every metre is `1 / worldScale` game units, so
    ///   `ex`, `ey`, `ez`, `halfWidth` and `halfHeight` are all divided by `worldScale`. The portal
    ///   spans `portalWidth / worldScale` game units, so the world looks `worldScale / scaleRef`
    ///   times its current size. The virtual eye sits `ez = eyeDistance / worldScale` from the glass,
    ///   so `zShift = ez - glass` moves the camera: back for a diorama, forward for life-size.
    /// * `.squash` (option 3): the eye stays anchored (`ez == glass` at the neutral distance, so
    ///   `zShift == 0`) and the portal keeps its current framing, but the engine scales the world by
    ///   `squashScale = worldScale / scaleRef` about the centre of the glass plane (see
    ///   `compute_eye_matrices`). `scaleRef = neutralDistance / glass` is the framing scale at which
    ///   the physical portal subtends the same field of view in game units.
    ///
    /// In both modes the glass is the zero-disparity plane: a point on the glass projects to
    /// `x_ndc = x_glass / halfWidth` for both eyes.
    public static func kooimaPortalEye(
        deviceTransform: simd_float4x4,
        eyeLocal: simd_float4x4,
        portalPlacement: simd_float4x4,
        portalHalfWidthMeters: Float,
        portalHalfHeightMeters: Float,
        neutralDistanceMeters: Float = 1.45,
        glassDepthUnits: Float = 150.0,
        worldScale: Float,
        mode: PortalWorldScaleMode = .window
    ) -> KooimaPortalEye {
        let glass = max(glassDepthUnits, 10.0)
        let neutralDist = max(neutralDistanceMeters, 0.2)
        let localMeters = portalLocalEyePosition(
            deviceTransform: deviceTransform,
            eyeLocal: eyeLocal,
            portalPlacement: portalPlacement
        )
        let halfWMeters = max(portalHalfWidthMeters, 0.05)
        let halfHMeters = max(portalHalfHeightMeters, 0.05)

        switch mode {
        case .window:
            let s = max(worldScale, 0.0005)
            return KooimaPortalEye(
                ex: localMeters.x / s,
                ey: localMeters.y / s,
                ez: max(localMeters.z, 0.05) / s,
                halfWidth: halfWMeters / s,
                halfHeight: halfHMeters / s,
                refDistance: glass,
                squashScale: 1.0
            )
        case .squash:
            // Framing scale of the current portal: metres per game unit.
            let scaleRef = neutralDist / glass
            let k = min(max(worldScale, 0.0005) / scaleRef, 8.0)
            return KooimaPortalEye(
                ex: localMeters.x / scaleRef,
                ey: localMeters.y / scaleRef,
                ez: glass,
                halfWidth: halfWMeters / scaleRef,
                halfHeight: halfHMeters / scaleRef,
                refDistance: glass,
                squashScale: k
            )
        }
    }

    /// Places a portal window directly in front of the user's head pose at a given distance.
    public static func placementInFront(of headPose: simd_float4x4, distance: Float, verticalDrop: Float = 0.0) -> simd_float4x4 {
        let forward = -SIMD3<Float>(headPose.columns.2.x, 0, headPose.columns.2.z)
        let flatForward: SIMD3<Float>
        if simd_length_squared(forward) > 1e-6 {
            flatForward = simd_normalize(forward)
        } else {
            flatForward = SIMD3<Float>(0, 0, -1)
        }
        let up = SIMD3<Float>(0, 1, 0)
        let right = simd_normalize(simd_cross(flatForward, up))
        let back = -flatForward

        let headPos = SIMD3<Float>(headPose.columns.3.x, headPose.columns.3.y, headPose.columns.3.z)
        let pos = headPos + flatForward * distance - SIMD3<Float>(0, verticalDrop, 0)

        return simd_float4x4(columns: (
            SIMD4<Float>(right.x, right.y, right.z, 0),
            SIMD4<Float>(up.x, up.y, up.z, 0),
            SIMD4<Float>(back.x, back.y, back.z, 0),
            SIMD4<Float>(pos.x, pos.y, pos.z, 1)
        ))
    }

    /// Applies live distance (along the portal's forward axis, -columns.2) and world-Y height
    /// offsets to a room-locked base portal placement while preserving its rigid orthonormal axes.
    public static func applyingOffsets(
        to basePlacement: simd_float4x4,
        baseDistance: Float,
        targetDistance: Float,
        heightOffset: Float
    ) -> simd_float4x4 {
        var result = basePlacement
        let back = SIMD3<Float>(basePlacement.columns.2.x, basePlacement.columns.2.y, basePlacement.columns.2.z)
        let forward = -back
        let deltaDist = targetDistance - baseDistance
        let basePos = SIMD3<Float>(basePlacement.columns.3.x, basePlacement.columns.3.y, basePlacement.columns.3.z)
        let pos = basePos + forward * deltaDist + SIMD3<Float>(0, heightOffset, 0)
        result.columns.3 = SIMD4<Float>(pos.x, pos.y, pos.z, 1)
        return result
    }
}
