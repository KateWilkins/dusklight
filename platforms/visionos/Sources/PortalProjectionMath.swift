import simd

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

        public init(ex: Float, ey: Float, ez: Float, halfWidth: Float, halfHeight: Float, refDistance: Float) {
            self.ex = ex
            self.ey = ey
            self.ez = ez
            self.halfWidth = halfWidth
            self.halfHeight = halfHeight
            self.refDistance = refDistance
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

    /// Computes Kooima off-axis portal eye parameters in Twilight Princess game units.
    ///
    /// The portal glass sits at `z_base = -glassDepthUnits` in TP camera space (default 150 u, so
    /// close-up cutscene subjects like Link at 200-280 u sit naturally behind the glass).
    /// `worldScale` is metres per TP game unit (slider 0.0015 = Diorama ... 0.015 = Life-size).
    ///
    /// True window maths: `ex`, `ey`, `ez`, `halfWidth` and `halfHeight` are all divided by
    /// `worldScale`, so the portal spans `portalWidth / worldScale` game units. The virtual eye sits
    /// `ez = eyeDistance / worldScale` from the glass, so changing `worldScale` moves the camera by
    /// `zShift = ez - glass`: backward for a diorama and forward for life-size.
    ///
    /// The glass is the zero-disparity plane at every scale: a point on the glass projects to
    /// `x_ndc = x_glass / halfWidth` for both eyes.
    public static func kooimaPortalEye(
        deviceTransform: simd_float4x4,
        eyeLocal: simd_float4x4,
        portalPlacement: simd_float4x4,
        portalHalfWidthMeters: Float,
        portalHalfHeightMeters: Float,
        glassDepthUnits: Float = 150.0,
        worldScale: Float
    ) -> KooimaPortalEye {
        let s = max(worldScale, 0.0005)
        let localMeters = portalLocalEyePosition(
            deviceTransform: deviceTransform,
            eyeLocal: eyeLocal,
            portalPlacement: portalPlacement
        )
        return KooimaPortalEye(
            ex: localMeters.x / s,
            ey: localMeters.y / s,
            ez: max(localMeters.z, 0.05) / s,
            halfWidth: max(portalHalfWidthMeters, 0.05) / s,
            halfHeight: max(portalHalfHeightMeters, 0.05) / s,
            refDistance: max(glassDepthUnits, 10.0)
        )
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
