import XCTest
import Metal
import simd
@testable import DusklightVision

final class PortalProjectionMathTests: XCTestCase {
    func testPlacementInFrontOfHeadFacesViewer() {
        let placement = PortalProjectionMath.placementInFront(of: matrix_identity_float4x4, distance: 1.2, verticalDrop: 0.05)
        XCTAssertEqual(placement.columns.3.x, 0, accuracy: 1e-5)
        XCTAssertEqual(placement.columns.3.y, -0.05, accuracy: 1e-5)
        XCTAssertEqual(placement.columns.3.z, -1.2, accuracy: 1e-5)
    }

    func testKooimaPortalEyeAnchorsNeutralZAndScalesBaselineSmoothly() {
        var headPose = matrix_identity_float4x4
        headPose.columns.3 = SIMD4<Float>(0, 1.40, 0, 1)
        let placement = PortalProjectionMath.placementInFront(of: headPose, distance: 1.45, verticalDrop: 0.06)

        var eyeL = matrix_identity_float4x4; eyeL.columns.3 = SIMD4<Float>(-0.032, 0, 0, 1)
        var eyeR = matrix_identity_float4x4; eyeR.columns.3 = SIMD4<Float>( 0.032, 0, 0, 1)

        // At maxWorldScale (0.015), depthScale = 1.0 and scaleRef = 1.45 / 150.0.
        let scaleRef: Float = 1.45 / 150.0
        let kL = PortalProjectionMath.kooimaPortalEye(
            deviceTransform: headPose, eyeLocal: eyeL, portalPlacement: placement,
            portalHalfWidthMeters: 0.80, portalHalfHeightMeters: 0.45,
            neutralDistanceMeters: 1.45, glassDepthUnits: 150.0, worldScale: 0.015
        )
        let kR = PortalProjectionMath.kooimaPortalEye(
            deviceTransform: headPose, eyeLocal: eyeR, portalPlacement: placement,
            portalHalfWidthMeters: 0.80, portalHalfHeightMeters: 0.45,
            neutralDistanceMeters: 1.45, glassDepthUnits: 150.0, worldScale: 0.015
        )

        XCTAssertEqual(kL.ex, -0.032 / scaleRef, accuracy: 1e-3)
        XCTAssertEqual(kR.ex,  0.032 / scaleRef, accuracy: 1e-3)
        XCTAssertEqual(kL.ey,  0.06  / scaleRef, accuracy: 1e-3)
        // At neutral distance (1.45 m), virtual camera Z shift is exactly 0 (ez == refDistance == 150 u).
        XCTAssertEqual(kL.ez, 150.0, accuracy: 1e-3)
        XCTAssertEqual(kR.ez, 150.0, accuracy: 1e-3)
        XCTAssertEqual(kL.halfWidth, 0.80 / scaleRef, accuracy: 1e-3)
        XCTAssertEqual(kL.halfHeight, 0.45 / scaleRef, accuracy: 1e-3)
        XCTAssertEqual(kL.refDistance, 150.0, accuracy: 1e-3)
    }

    func testKooimaPortalEyeBoundsZShiftAndScalesParallaxWithWorldScale() {
        var headPose = matrix_identity_float4x4
        headPose.columns.3 = SIMD4<Float>(0, 1.40, 0, 1)
        let neutralDist: Float = 1.45
        let glassDepth: Float = 150.0
        let placement = PortalProjectionMath.placementInFront(of: headPose, distance: neutralDist, verticalDrop: 0.0)

        var eyeL = matrix_identity_float4x4; eyeL.columns.3 = SIMD4<Float>(-0.0315, 0, 0, 1)
        var eyeR = matrix_identity_float4x4; eyeR.columns.3 = SIMD4<Float>( 0.0315, 0, 0, 1)

        // Smaller worldScale reduces eye separation without moving neutral Z.
        let dioramaL = PortalProjectionMath.kooimaPortalEye(
            deviceTransform: headPose, eyeLocal: eyeL, portalPlacement: placement,
            portalHalfWidthMeters: 0.80, portalHalfHeightMeters: 0.45,
            neutralDistanceMeters: neutralDist, glassDepthUnits: glassDepth, worldScale: 0.003
        )
        let lifeSizeL = PortalProjectionMath.kooimaPortalEye(
            deviceTransform: headPose, eyeLocal: eyeL, portalPlacement: placement,
            portalHalfWidthMeters: 0.80, portalHalfHeightMeters: 0.45,
            neutralDistanceMeters: neutralDist, glassDepthUnits: glassDepth, worldScale: 0.015
        )
        XCTAssertLessThan(abs(dioramaL.ex), abs(lifeSizeL.ex))
        XCTAssertEqual(dioramaL.ez, glassDepth, accuracy: 1e-3)
        XCTAssertEqual(lifeSizeL.ez, glassDepth, accuracy: 1e-3)

        // Leaning far forward clamps ez to >= 0.55 * glassDepth (never punches through the glass).
        var leanedIn = headPose
        leanedIn.columns.3.z = -1.20
        let closeEye = PortalProjectionMath.kooimaPortalEye(
            deviceTransform: leanedIn, eyeLocal: eyeR, portalPlacement: placement,
            portalHalfWidthMeters: 0.80, portalHalfHeightMeters: 0.45,
            neutralDistanceMeters: neutralDist, glassDepthUnits: glassDepth, worldScale: 0.015
        )
        XCTAssertEqual(closeEye.ez, glassDepth * 0.55, accuracy: 1e-3)

        // Leaning far back clamps ez to <= 1.60 * glassDepth.
        var leanedBack = headPose
        leanedBack.columns.3.z = 2.50
        let farEye = PortalProjectionMath.kooimaPortalEye(
            deviceTransform: leanedBack, eyeLocal: eyeR, portalPlacement: placement,
            portalHalfWidthMeters: 0.80, portalHalfHeightMeters: 0.45,
            neutralDistanceMeters: neutralDist, glassDepthUnits: glassDepth, worldScale: 0.015
        )
        XCTAssertEqual(farEye.ez, glassDepth * 1.60, accuracy: 1e-3)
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

        var floorPose = matrix_identity_float4x4
        floorPose.columns.3 = SIMD4<Float>(0, 0, 0, 1)
        let rUntracked = lock.resolve(deviceTransform: floorPose, isTracked: false, worldTrackingSupported: true)
        XCTAssertNil(lock.lockedPlacement)
        XCTAssertEqual(rUntracked.headPose.columns.3.y, PortalPlacementLock.fallbackHeadPose.columns.3.y, accuracy: 1e-5)

        let rIdentity = lock.resolve(deviceTransform: matrix_identity_float4x4, isTracked: true, worldTrackingSupported: true)
        XCTAssertNil(lock.lockedPlacement)
        XCTAssertEqual(rIdentity.headPose.columns.3.y, PortalPlacementLock.fallbackHeadPose.columns.3.y, accuracy: 1e-5)

        var pose1 = matrix_identity_float4x4
        pose1.columns.3 = SIMD4<Float>(0.5, 1.25, -0.3, 1)
        let r1 = lock.resolve(deviceTransform: pose1, isTracked: true, worldTrackingSupported: true)
        XCTAssertNotNil(lock.lockedPlacement)
        XCTAssertEqual(r1.portalPlacement.columns.3.x, 0.5, accuracy: 1e-4)
        XCTAssertEqual(r1.portalPlacement.columns.3.y, 1.25, accuracy: 1e-4)
        XCTAssertEqual(r1.portalPlacement.columns.3.z, -0.3 - PortalShellRenderer.portalSpawnDistance, accuracy: 1e-4)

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

        XCTAssertEqual(shifted.columns.0, base.columns.0)
        XCTAssertEqual(shifted.columns.1, base.columns.1)
        XCTAssertEqual(shifted.columns.2, base.columns.2)
        XCTAssertEqual(shifted.columns.3.x, 1.0 + 2.25, accuracy: 1e-5)
        XCTAssertEqual(shifted.columns.3.y, 1.4 + 0.35, accuracy: 1e-5)
        XCTAssertEqual(shifted.columns.3.z, 2.0, accuracy: 1e-5)
    }
}
