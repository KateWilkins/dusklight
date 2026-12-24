import simd

/// Pure math for off-axis asymmetric frustum stereo and Kooima head-tracked 3D Portal rendering.
public enum PortalProjectionMath {
    public enum Eye: Int, Sendable {
        case left = 0
        case right = 1

        public var sign: Float { self == .left ? -1.0 : 1.0 }
    }

    /// Portal-local eye position and portal rectangle dimensions in Twilight Princess game units.
    public struct KooimaPortalEye: Equatable, Sendable {
        public let ex: Float
        public let ey: Float
        public let ez: Float
        public let halfWidth: Float
        public let halfHeight: Float
        public let refDistance: Float

        public init(ex: Float, ey: Float, ez: Float, halfWidth: Float, halfHeight: Float, refDistance: Float) {
            self.ex = ex
            self.ey = ey
            self.ez = ez
            self.halfWidth = halfWidth
            self.halfHeight = halfHeight
            self.refDistance = refDistance
        }
    }

    /// Off-axis asymmetric perspective projection matrix (Metal NDC: z in [0, 1], right-handed -Z forward).
    /// Eliminates toe-in keystone distortion and aligns zero parallax at `convergenceMeters`.
    public static func asymmetricFrustum(
        eye: Eye,
        fovYRadians: Float,
        aspect: Float,
        nearZ: Float,
        farZ: Float,
        ipdMeters: Float,
        convergenceMeters: Float
    ) -> simd_float4x4 {
        let top = nearZ * tan(fovYRadians * 0.5)
        let bottom = -top
        let halfWidth = top * aspect
        let frustumShift = -eye.sign * (ipdMeters * 0.5) * (nearZ / max(convergenceMeters, nearZ + 0.01))
        let left = -halfWidth + frustumShift
        let right = halfWidth + frustumShift

        let rl = right - left
        let tb = top - bottom
        let nf = nearZ - farZ

        var m = simd_float4x4(0)
        m.columns.0 = SIMD4<Float>((2.0 * nearZ) / rl, 0, 0, 0)
        m.columns.1 = SIMD4<Float>(0, (2.0 * nearZ) / tb, 0, 0)
        m.columns.2 = SIMD4<Float>((right + left) / rl, (top + bottom) / tb, farZ / nf, -1.0)
        m.columns.3 = SIMD4<Float>(0, 0, (farZ * nearZ) / nf, 0)
        return m
    }

    /// View-space horizontal eye offset translation for a given eye and IPD.
    public static func eyeViewOffset(eye: Eye, ipdMeters: Float) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4<Float>(-eye.sign * ipdMeters * 0.5, 0, 0, 1)
        return m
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

    /// Computes Kooima off-axis portal eye parameters in Twilight Princess game units.
    ///
    /// The portal glass is anchored at a fixed game-world depth (`glassDepthUnits`, TP units) in the
    /// base camera space, so `refDistance` does NOT depend on `worldScale`. The eye's distance from the
    /// glass in game units is `ez = eyeDistanceMeters / worldScale`, so changing `worldScale` moves the
    /// virtual eye closer to or further from the glass and scales the world: a point on the glass at
    /// `z_base = -glassDepthUnits` lands at `z_eye = -ez` (zero disparity on the glass at every scale)
    /// and projects to `x_ndc = x_base / halfWidth = x_base * worldScale / portalHalfWidthMeters`.
    public static func kooimaPortalEye(
        deviceTransform: simd_float4x4,
        eyeLocal: simd_float4x4,
        portalPlacement: simd_float4x4,
        portalHalfWidthMeters: Float,
        portalHalfHeightMeters: Float,
        glassDepthUnits: Float = 360.0,
        worldScale: Float
    ) -> KooimaPortalEye {
        let s = max(worldScale, 0.0005)
        let localMeters = portalLocalEyePosition(
            deviceTransform: deviceTransform,
            eyeLocal: eyeLocal,
            portalPlacement: portalPlacement
        )
        let minEzMeters: Float = 0.05
        return KooimaPortalEye(
            ex: localMeters.x / s,
            ey: localMeters.y / s,
            ez: max(localMeters.z, minEzMeters) / s,
            halfWidth: max(portalHalfWidthMeters, 0.05) / s,
            halfHeight: max(portalHalfHeightMeters, 0.05) / s,
            refDistance: max(glassDepthUnits, 10.0)
        )
    }

    /// Pure 6-parameter Kooima off-axis projection matrix in GameCube/GX [-1, 0] depth
    /// (Near = -1, Far = 0, matching C_MTXFrustum / GXSetProjection so Aurora's UseReversedZ
    /// row-2 negation yields [+1, 0] reversed-Z).
    public static func kooimaGXFrustum(eye: KooimaPortalEye, nearZ: Float, farZ: Float) -> simd_float4x4 {
        let hw = max(eye.halfWidth, 1.0)
        let hh = max(eye.halfHeight, 1.0)
        let ez = max(eye.ez, 5.0)
        let invFN = 1.0 / (farZ - nearZ)

        var m = simd_float4x4(0)
        m.columns.0 = SIMD4<Float>(ez / hw, 0, 0, 0)
        m.columns.1 = SIMD4<Float>(0, ez / hh, 0, 0)
        m.columns.2 = SIMD4<Float>(-eye.ex / hw, -eye.ey / hh, -nearZ * invFN, -1.0)
        m.columns.3 = SIMD4<Float>(0, 0, -(farZ * nearZ) * invFN, 0)
        return m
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
