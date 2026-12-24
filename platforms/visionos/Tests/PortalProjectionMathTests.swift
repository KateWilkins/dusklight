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
            spawnDistanceMeters: 1.45, worldScale: 0.01
        )
        let kR = PortalProjectionMath.kooimaPortalEye(
            deviceTransform: headPose, eyeLocal: eyeR, portalPlacement: placement,
            portalHalfWidthMeters: 0.64, portalHalfHeightMeters: 0.36,
            spawnDistanceMeters: 1.45, worldScale: 0.01
        )

        // At 0.01 m/unit: 6.4 cm IPD -> -3.2 and +3.2 TP units; portal 1.28x0.72 m -> halfW=64, halfH=36
        XCTAssertEqual(kL.ex, -3.2, accuracy: 1e-3)
        XCTAssertEqual(kR.ex,  3.2, accuracy: 1e-3)
        XCTAssertEqual(kL.ey,  6.0, accuracy: 1e-3) // verticalDrop 0.06 m -> eye is +6 units above portal center
        XCTAssertEqual(kL.ez, 145.0, accuracy: 1e-3)
        XCTAssertEqual(kL.halfWidth, 64.0, accuracy: 1e-3)
        XCTAssertEqual(kL.halfHeight, 36.0, accuracy: 1e-3)
        XCTAssertEqual(kL.refDistance, 145.0, accuracy: 1e-3)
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
}
