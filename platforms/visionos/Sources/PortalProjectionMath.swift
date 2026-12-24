import Foundation
import simd

/// True per-eye stereo and off-axis 3D Portal projection math.
///
/// Unlike depth-buffer image warping, Dusklight renders two genuinely separate
/// left/right eye views. In 3D Window mode each eye uses an asymmetric off-axis
/// frustum derived from IPD and convergence distance; in Head-Tracked 3D Portal
/// mode (SM64-Vision style), each eye uses the live CompositorServices projection
/// and head-pose view matrix through the virtual glass placement:
///
///     Q_e = P_e * V_e * M_place * S
public enum PortalProjectionMath {
    public enum Eye: Int, CaseIterable, Sendable {
        case left = 0
        case right = 1

        /// -1 for left eye, +1 for right eye.
        public var sign: Float { self == .left ? -1.0 : 1.0 }
    }

    /// Computes a right-handed asymmetric perspective projection matrix (Metal NDC z in [0, 1])
    /// for one eye in true per-eye 3D Window mode.
    public static func asymmetricFrustum(
        eye: Eye,
        fovYRadians: Float,
        aspect: Float,
        nearZ: Float,
        farZ: Float,
        ipdMeters: Float,
        convergenceMeters: Float
    ) -> simd_float4x4 {
        let safeNear = max(nearZ, 0.001)
        let safeFar = max(farZ, safeNear + 0.01)
        let safeConv = max(convergenceMeters, safeNear)
        let halfHeight = safeNear * tan(fovYRadians * 0.5)
        let halfWidth = halfHeight * max(aspect, 0.1)

        // Shift the frustum horizontally in the opposite direction of the eye offset
        // so objects at convergenceMeters have zero screen disparity (sit on the glass).
        let eyeOffset = eye.sign * (ipdMeters * 0.5)
        let frustumShift = (eyeOffset * safeNear) / safeConv

        let left = -halfWidth - frustumShift
        let right = halfWidth - frustumShift
        let bottom = -halfHeight
        let top = halfHeight

        let xs = (2.0 * safeNear) / (right - left)
        let ys = (2.0 * safeNear) / (top - bottom)
        let a = (right + left) / (right - left)
        let b = (top + bottom) / (top - bottom)
        let zs = safeFar / (safeNear - safeFar)
        let zt = (safeNear * safeFar) / (safeNear - safeFar)

        return simd_float4x4(columns: (
            SIMD4<Float>(xs, 0, 0, 0),
            SIMD4<Float>(0, ys, 0, 0),
            SIMD4<Float>(a, b, zs, -1),
            SIMD4<Float>(0, 0, zt, 0)
        ))
    }

    /// Computes the horizontal eye translation matrix in camera space for 3D Window mode.
    public static func eyeViewOffset(eye: Eye, ipdMeters: Float) -> simd_float4x4 {
        let tx = -eye.sign * (ipdMeters * 0.5)
        return simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(tx, 0, 0, 1)
        ))
    }

    /// Computes the SM64-Vision-style head-tracked portal projection matrix:
    /// Q_e = eyeProjection * inverse(deviceTransform * eyeLocal) * portalPlacement * scale(worldScale)
    public static func portalMatrix(
        eyeProjection: simd_float4x4,
        deviceTransform: simd_float4x4,
        eyeLocal: simd_float4x4,
        portalPlacement: simd_float4x4,
        worldScale: Float,
        stereoScale: Float = 1.0
    ) -> simd_float4x4 {
        var scaledEyeLocal = eyeLocal
        if stereoScale != 1.0 {
            scaledEyeLocal.columns.3 = SIMD4<Float>(
                eyeLocal.columns.3.x * stereoScale,
                eyeLocal.columns.3.y * stereoScale,
                eyeLocal.columns.3.z * stereoScale,
                1.0
            )
        }
        let eyeWorld = deviceTransform * scaledEyeLocal
        let viewFromWorld = eyeWorld.inverse
        let s = max(worldScale, 0.0001)
        let scaleMtx = simd_float4x4(diagonal: SIMD4<Float>(s, s, s, 1.0))
        return eyeProjection * viewFromWorld * portalPlacement * scaleMtx
    }

    /// Places a portal window directly in front of the user's head pose at a given distance.
    public static func placementInFront(of headPose: simd_float4x4, distance: Float, verticalDrop: Float = 0.06) -> simd_float4x4 {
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
}
