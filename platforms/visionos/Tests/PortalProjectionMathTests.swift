import XCTest
import Metal
import simd
@testable import DusklightVision

final class PortalProjectionMathTests: XCTestCase {
    func testAsymmetricFrustumProducesDistinctLeftAndRightEyes() {
        let left = PortalProjectionMath.asymmetricFrustum(
            eye: .left, fovYRadians: .pi / 3, aspect: 16.0 / 9.0,
            nearZ: 0.1, farZ: 100.0, ipdMeters: 0.064, convergenceMeters: 1.5
        )
        let right = PortalProjectionMath.asymmetricFrustum(
            eye: .right, fovYRadians: .pi / 3, aspect: 16.0 / 9.0,
            nearZ: 0.1, farZ: 100.0, ipdMeters: 0.064, convergenceMeters: 1.5
        )

        // Asymmetric horizontal shear (column 2, row 0) must be equal and opposite.
        XCTAssertEqual(left.columns.2.x, -right.columns.2.x, accuracy: 1e-5)
        XCTAssertNotEqual(left.columns.2.x, 0, accuracy: 1e-5)
    }

    func testConvergencePointProjectsToZeroDisparity() {
        let ipd: Float = 0.064
        let conv: Float = 1.5
        let pLeft = PortalProjectionMath.asymmetricFrustum(
            eye: .left, fovYRadians: .pi / 3, aspect: 16.0 / 9.0,
            nearZ: 0.1, farZ: 100.0, ipdMeters: ipd, convergenceMeters: conv
        )
        let pRight = PortalProjectionMath.asymmetricFrustum(
            eye: .right, fovYRadians: .pi / 3, aspect: 16.0 / 9.0,
            nearZ: 0.1, farZ: 100.0, ipdMeters: ipd, convergenceMeters: conv
        )
        let vLeft = PortalProjectionMath.eyeViewOffset(eye: .left, ipdMeters: ipd)
        let vRight = PortalProjectionMath.eyeViewOffset(eye: .right, ipdMeters: ipd)

        let pointOnGlass = SIMD4<Float>(0, 0, -conv, 1)
        let clipL = pLeft * vLeft * pointOnGlass
        let clipR = pRight * vRight * pointOnGlass
        let ndcL = clipL.x / clipL.w
        let ndcR = clipR.x / clipR.w
        XCTAssertEqual(ndcL, 0, accuracy: 1e-5)
        XCTAssertEqual(ndcR, 0, accuracy: 1e-5)
    }

    func testPlacementInFrontOfHeadFacesViewer() {
        let placement = PortalProjectionMath.placementInFront(of: matrix_identity_float4x4, distance: 1.2, verticalDrop: 0.05)
        XCTAssertEqual(placement.columns.3.x, 0, accuracy: 1e-5)
        XCTAssertEqual(placement.columns.3.y, -0.05, accuracy: 1e-5)
        XCTAssertEqual(placement.columns.3.z, -1.2, accuracy: 1e-5)
    }

    func testKooimaGXFrustumMapsPortalCornersExactlyAndUsesGXDepth() {
        // Off-center eye in TP game units (e.g. leaning right 25 cm, up 12 cm, 110 cm from glass)
        let eye = PortalProjectionMath.KooimaPortalEye(
            ex: 25.0, ey: 12.0, ez: 110.0,
            halfWidth: 64.0, halfHeight: 36.0, refDistance: 145.0
        )
        let nearZ: Float = 5.0
        let farZ: Float = 100000.0
        let proj = PortalProjectionMath.kooimaGXFrustum(eye: eye, nearZ: nearZ, farZ: farZ)

        // All 4 portal corners on the glass plane (z = -ez in shifted eye space) must map to (+-1, +-1)
        let corners: [(Float, Float, Float, Float)] = [
            (-eye.halfWidth, -eye.halfHeight, -1.0, -1.0),
            ( eye.halfWidth, -eye.halfHeight,  1.0, -1.0),
            ( eye.halfWidth,  eye.halfHeight,  1.0,  1.0),
            (-eye.halfWidth,  eye.halfHeight, -1.0,  1.0),
            (0.0,             0.0,             0.0,  0.0),
        ]
        for (px, py, expectedX, expectedY) in corners {
            let pEye = SIMD4<Float>(px - eye.ex, py - eye.ey, -eye.ez, 1.0)
            let clip = proj * pEye
            XCTAssertEqual(clip.x / clip.w, expectedX, accuracy: 1e-5)
            XCTAssertEqual(clip.y / clip.w, expectedY, accuracy: 1e-5)
        }

        // Verify GX [-1, 0] depth convention (Near = -1, Far = 0)
        let clipNear = proj * SIMD4<Float>(0, 0, -nearZ, 1)
        let clipFar = proj * SIMD4<Float>(0, 0, -farZ, 1)
        XCTAssertEqual(clipNear.z / clipNear.w, -1.0, accuracy: 1e-4)
        XCTAssertEqual(clipFar.z / clipFar.w, 0.0, accuracy: 1e-4)

        // Verify Aurora UseReversedZ row-2 negation produces [+1, 0] reversed-Z
        var auroraReversed = proj
        auroraReversed.columns.2.z = -proj.columns.2.z
        auroraReversed.columns.3.z = -proj.columns.3.z
        let revNear = auroraReversed * SIMD4<Float>(0, 0, -nearZ, 1)
        let revFar = auroraReversed * SIMD4<Float>(0, 0, -farZ, 1)
        XCTAssertEqual(revNear.z / revNear.w, 1.0, accuracy: 1e-4)
        XCTAssertEqual(revFar.z / revFar.w, 0.0, accuracy: 1e-4)
    }

    func testKooimaPortalEyeScalesMetresToTPGameUnits() {
        var headPose = matrix_identity_float4x4
        headPose.columns.3 = SIMD4<Float>(0, 1.40, 0, 1)
        let placement = PortalProjectionMath.placementInFront(of: headPose, distance: 1.45, verticalDrop: 0.06)

        var eyeL = matrix_identity_float4x4; eyeL.columns.3 = SIMD4<Float>(-0.032, 0, 0, 1)
        var eyeR = matrix_identity_float4x4; eyeR.columns.3 = SIMD4<Float>( 0.032, 0, 0, 1)

        let kL = PortalProjectionMath.kooimaPortalEye(
            deviceTransform: headPose, eyeLocal: eyeL, portalPlacement: placement,
            portalHalfWidthMeters: 0.64, portalHalfHeightMeters: 0.36,
            glassDepthUnits: 360.0, worldScale: 0.01
        )
        let kR = PortalProjectionMath.kooimaPortalEye(
            deviceTransform: headPose, eyeLocal: eyeR, portalPlacement: placement,
            portalHalfWidthMeters: 0.64, portalHalfHeightMeters: 0.36,
            glassDepthUnits: 360.0, worldScale: 0.01
        )

        // At 0.01 m/unit: 6.4 cm IPD -> -3.2 and +3.2 TP units; portal 1.28x0.72 m -> halfW=64, halfH=36
        XCTAssertEqual(kL.ex, -3.2, accuracy: 1e-3)
        XCTAssertEqual(kR.ex,  3.2, accuracy: 1e-3)
        XCTAssertEqual(kL.ey,  6.0, accuracy: 1e-3) // verticalDrop 0.06 m -> eye is +6 units above portal center
        XCTAssertEqual(kL.ez, 145.0, accuracy: 1e-3)
        XCTAssertEqual(kL.halfWidth, 64.0, accuracy: 1e-3)
        XCTAssertEqual(kL.halfHeight, 36.0, accuracy: 1e-3)
        XCTAssertEqual(kL.refDistance, 360.0, accuracy: 1e-3)
    }

    /// Projects a base-camera-space point through the same view shift + Kooima frustum the engine applies
    /// (vision_stereo.cpp: view translation -= (ex, ey, ez - refDistance)).
    private func projectBasePoint(_ p: SIMD3<Float>, eye: PortalProjectionMath.KooimaPortalEye) -> SIMD2<Float> {
        let shifted = SIMD4<Float>(p.x - eye.ex, p.y - eye.ey, p.z - (eye.ez - eye.refDistance), 1.0)
        let proj = PortalProjectionMath.kooimaGXFrustum(eye: eye, nearZ: 5.0, farZ: 100000.0)
        let clip = proj * shifted
        return SIMD2<Float>(clip.x / clip.w, clip.y / clip.w)
    }

    func testPortalGlassAnchoredAtFixedGameDepthSoWorldScaleScalesTheWorld() {
        var headPose = matrix_identity_float4x4
        headPose.columns.3 = SIMD4<Float>(0, 1.40, 0, 1)
        let placement = PortalProjectionMath.placementInFront(of: headPose, distance: 1.45, verticalDrop: 0.06)
        // Cyclopean eye sitting at the spawn distance, centred on the portal.
        let eye = matrix_identity_float4x4

        func kooima(_ scale: Float, halfW: Float = 0.80) -> PortalProjectionMath.KooimaPortalEye {
            PortalProjectionMath.kooimaPortalEye(
                deviceTransform: headPose, eyeLocal: eye, portalPlacement: placement,
                portalHalfWidthMeters: halfW, portalHalfHeightMeters: halfW * 9.0 / 16.0,
                glassDepthUnits: 360.0, worldScale: scale
            )
        }

        let small = kooima(0.0015)
        let mid = kooima(0.0045)
        let big = kooima(0.015)

        // refDistance is the fixed glass depth in TP units, never spawnDistance / worldScale.
        for k in [small, mid, big] {
            XCTAssertEqual(k.refDistance, 360.0, accuracy: 1e-3)
        }

        // Sitting at 1.45 m, ez = 1.45 / worldScale: changing worldScale moves the virtual eye
        // relative to the glass (ez - refDistance changes with scale).
        XCTAssertEqual(small.ez, 1.45 / 0.0015, accuracy: 0.05)
        XCTAssertEqual(mid.ez, 1.45 / 0.0045, accuracy: 0.05)
        XCTAssertEqual(big.ez, 1.45 / 0.015, accuracy: 0.05)
        XCTAssertNotEqual(small.ez - small.refDistance, big.ez - big.refDistance, accuracy: 1.0)
        XCTAssertGreaterThan(small.ez - small.refDistance, 0)
        XCTAssertLessThan(big.ez - big.refDistance, 0)

        // A point on the glass plane (z_base = -360) projects identically at every scale in depth:
        // its shifted depth is -ez, so it maps onto the portal glass.
        // Its horizontal NDC scales linearly with worldScale: x_ndc = x * worldScale / halfWidthMeters.
        let x: Float = 20.0
        let onGlass = SIMD3<Float>(x, 0, -360.0)
        let ndcSmall = projectBasePoint(onGlass, eye: small).x
        let ndcMid = projectBasePoint(onGlass, eye: mid).x
        let ndcBig = projectBasePoint(onGlass, eye: big).x
        XCTAssertEqual(ndcSmall, x * 0.0015 / 0.80, accuracy: 1e-4)
        XCTAssertEqual(ndcMid, x * 0.0045 / 0.80, accuracy: 1e-4)
        XCTAssertEqual(ndcBig, x * 0.015 / 0.80, accuracy: 1e-4)
        XCTAssertEqual(ndcBig / ndcSmall, 10.0, accuracy: 1e-3)

        // Default portal width 1.60 m -> halfWidth 0.80 m; changing halfWidth scales the frustum
        // (game-unit half extents) inversely, without touching refDistance.
        let wide = kooima(0.0045, halfW: 1.40)
        XCTAssertEqual(mid.halfWidth, 0.80 / 0.0045, accuracy: 1e-2)
        XCTAssertEqual(mid.halfHeight, 0.45 / 0.0045, accuracy: 1e-2)
        XCTAssertEqual(wide.halfWidth, 1.40 / 0.0045, accuracy: 1e-2)
        XCTAssertEqual(wide.refDistance, 360.0, accuracy: 1e-3)
        let ndcWide = projectBasePoint(onGlass, eye: wide).x
        XCTAssertEqual(ndcWide, ndcMid * (0.80 / 1.40), accuracy: 1e-4)
    }

    func testPortalMetalShadersAndPipelinesCompile() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }
        let pipelines = try PortalShellRenderer.makePipelines(device: device)
        XCTAssertNotNil(pipelines.layered)
        XCTAssertNotNil(pipelines.dedicated)
        XCTAssertNotNil(pipelines.depthState)
    }

    func testPortalPlacementLockWaitsForLiveAnchorWhenWorldTrackingSupported() {
        var lock = PortalPlacementLock()

        // Even after 100 frames without a DeviceAnchor on real hardware, must NOT lock to fallback origin.
        for _ in 0..<100 {
            let r = lock.resolve(deviceTransform: nil, worldTrackingSupported: true)
            XCTAssertNil(lock.lockedPlacement)
            XCTAssertEqual(r.portalPlacement.columns.3.z, -PortalShellRenderer.portalSpawnDistance, accuracy: 1e-4)
        }

        // Once a real DeviceAnchor arrives at a room pose (e.g. (2.5, 1.3, 1.8) facing +X), lock there.
        var roomHead = matrix_identity_float4x4
        roomHead.columns.0 = SIMD4<Float>(0, 0, 1, 0)
        roomHead.columns.1 = SIMD4<Float>(0, 1, 0, 0)
        roomHead.columns.2 = SIMD4<Float>(-1, 0, 0, 0) // -columns.2 = +X forward
        roomHead.columns.3 = SIMD4<Float>(2.5, 1.3, 1.8, 1)

        let locked = lock.resolve(deviceTransform: roomHead, worldTrackingSupported: true)
        XCTAssertNotNil(lock.lockedPlacement)
        XCTAssertEqual(locked.portalPlacement.columns.3.x, 2.5 + PortalShellRenderer.portalSpawnDistance, accuracy: 1e-4)
        XCTAssertEqual(locked.portalPlacement.columns.3.z, 1.8, accuracy: 1e-4)

        // Subsequent head motion must keep the portal locked in the room.
        var movedHead = roomHead
        movedHead.columns.3 = SIMD4<Float>(3.0, 1.35, 2.1, 1)
        let afterMove = lock.resolve(deviceTransform: movedHead, worldTrackingSupported: true)
        XCTAssertEqual(afterMove.portalPlacement.columns.3.x, locked.portalPlacement.columns.3.x, accuracy: 1e-5)
        XCTAssertEqual(afterMove.portalPlacement.columns.3.z, locked.portalPlacement.columns.3.z, accuracy: 1e-5)
    }

    func testPortalPlacementLockLocksImmediatelyInSimulator() {
        var lock = PortalPlacementLock()
        let r = lock.resolve(deviceTransform: nil, worldTrackingSupported: false)
        XCTAssertNotNil(lock.lockedPlacement)
        XCTAssertEqual(r.portalPlacement.columns.3.z, -PortalShellRenderer.portalSpawnDistance, accuracy: 1e-4)
    }

    func testPortalPlacementLockIgnoresUntrackedAndIdentityAnchorsAndSupportsReset() {
        var lock = PortalPlacementLock()

        // Untracked anchor (e.g. first ARKit frames before convergence, often at floor y=0) must be ignored.
        var floorPose = matrix_identity_float4x4
        floorPose.columns.3 = SIMD4<Float>(0, 0, 0, 1)
        let rUntracked = lock.resolve(deviceTransform: floorPose, isTracked: false, worldTrackingSupported: true)
        XCTAssertNil(lock.lockedPlacement)
        XCTAssertEqual(rUntracked.headPose.columns.3.y, PortalPlacementLock.fallbackHeadPose.columns.3.y, accuracy: 1e-5)

        // Exact identity matrix even with isTracked == true on real hardware must also be ignored.
        let rIdentity = lock.resolve(deviceTransform: matrix_identity_float4x4, isTracked: true, worldTrackingSupported: true)
        XCTAssertNil(lock.lockedPlacement)
        XCTAssertEqual(rIdentity.headPose.columns.3.y, PortalPlacementLock.fallbackHeadPose.columns.3.y, accuracy: 1e-5)

        // Real tracked seated pose at y=1.25 locks at eye level (verticalDrop == 0).
        var pose1 = matrix_identity_float4x4
        pose1.columns.3 = SIMD4<Float>(0.5, 1.25, -0.3, 1)
        let r1 = lock.resolve(deviceTransform: pose1, isTracked: true, worldTrackingSupported: true)
        XCTAssertNotNil(lock.lockedPlacement)
        XCTAssertEqual(r1.portalPlacement.columns.3.x, 0.5, accuracy: 1e-4)
        XCTAssertEqual(r1.portalPlacement.columns.3.y, 1.25, accuracy: 1e-4)
        XCTAssertEqual(r1.portalPlacement.columns.3.z, -0.3 - PortalShellRenderer.portalSpawnDistance, accuracy: 1e-4)

        // Calling reset() unlocks so the next tracked pose re-anchors the portal in front of the user.
        lock.reset()
        XCTAssertNil(lock.lockedPlacement)
        var pose2 = matrix_identity_float4x4
        pose2.columns.3 = SIMD4<Float>(-1.0, 1.55, 0.4, 1)
        let r2 = lock.resolve(deviceTransform: pose2, isTracked: true, worldTrackingSupported: true)
        XCTAssertNotNil(lock.lockedPlacement)
        XCTAssertEqual(r2.portalPlacement.columns.3.x, -1.0, accuracy: 1e-4)
        XCTAssertEqual(r2.portalPlacement.columns.3.y, 1.55, accuracy: 1e-4)
        XCTAssertEqual(r2.portalPlacement.columns.3.z, 0.4 - PortalShellRenderer.portalSpawnDistance, accuracy: 1e-4)
    }

    func testApplyingOffsetsTranslatesRigidlyAlongForwardAndUp() {
        // User at (1.0, 1.4, 2.0) looking toward +X (-columns.2 = +X)
        var head = matrix_identity_float4x4
        head.columns.0 = SIMD4<Float>(0, 0, 1, 0)
        head.columns.1 = SIMD4<Float>(0, 1, 0, 0)
        head.columns.2 = SIMD4<Float>(-1, 0, 0, 0)
        head.columns.3 = SIMD4<Float>(1.0, 1.4, 2.0, 1)

        let baseDist: Float = 1.45
        let base = PortalProjectionMath.placementInFront(of: head, distance: baseDist, verticalDrop: 0.0)
        let shifted = PortalProjectionMath.applyingOffsets(
            to: base,
            baseDistance: baseDist,
            targetDistance: 2.25,
            heightOffset: 0.35
        )

        // Rigid orthonormal axes must be unchanged.
        XCTAssertEqual(shifted.columns.0, base.columns.0)
        XCTAssertEqual(shifted.columns.1, base.columns.1)
        XCTAssertEqual(shifted.columns.2, base.columns.2)
        // Forward is +X, so moving from 1.45m to 2.25m adds +0.80m in X; heightOffset adds +0.35m in Y.
        XCTAssertEqual(shifted.columns.3.x, 1.0 + 2.25, accuracy: 1e-5)
        XCTAssertEqual(shifted.columns.3.y, 1.4 + 0.35, accuracy: 1e-5)
        XCTAssertEqual(shifted.columns.3.z, 2.0, accuracy: 1e-5)
    }
}
