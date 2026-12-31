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

    // MARK: - Portal World Scale

    private func portalSetup() -> (head: simd_float4x4, placement: simd_float4x4, eyeL: simd_float4x4, eyeR: simd_float4x4) {
        var headPose = matrix_identity_float4x4
        headPose.columns.3 = SIMD4<Float>(0, 1.40, 0, 1)
        let placement = PortalProjectionMath.placementInFront(of: headPose, distance: 1.45, verticalDrop: 0.0)
        var eyeL = matrix_identity_float4x4; eyeL.columns.3 = SIMD4<Float>(-0.0315, 0, 0, 1)
        var eyeR = matrix_identity_float4x4; eyeR.columns.3 = SIMD4<Float>( 0.0315, 0, 0, 1)
        return (headPose, placement, eyeL, eyeR)
    }

    private func eye(
        _ setup: (head: simd_float4x4, placement: simd_float4x4, eyeL: simd_float4x4, eyeR: simd_float4x4),
        right: Bool = false,
        worldScale: Float
    ) -> PortalProjectionMath.KooimaPortalEye {
        PortalProjectionMath.kooimaPortalEye(
            deviceTransform: setup.head, eyeLocal: right ? setup.eyeR : setup.eyeL, portalPlacement: setup.placement,
            portalHalfWidthMeters: 0.80, portalHalfHeightMeters: 0.45,
            glassDepthUnits: 150.0, worldScale: worldScale
        )
    }

    /// Projects a base-camera-space point exactly as vision_stereo.cpp does for the portal:
    /// eye shift by (ex, ey, ez - ref), then the Kooima frustum.
    private func project(
        _ e: PortalProjectionMath.KooimaPortalEye,
        _ p: SIMD3<Float>
    ) -> SIMD2<Float> {
        let zShift = e.ez - e.refDistance
        let vx = p.x - e.ex
        let vy = p.y - e.ey
        let vz = p.z - zShift
        let cx = (e.ez / e.halfWidth) * vx + (-e.ex / e.halfWidth) * vz
        let cy = (e.ez / e.halfHeight) * vy + (-e.ey / e.halfHeight) * vz
        let cw = -vz
        return SIMD2<Float>(cx / cw, cy / cw)
    }

    func testPortalWorldScaleDividesEyeAndPortalSize() {
        let s = portalSetup()
        for scale: Float in [0.0015, 0.009, 0.015] {
            let l = eye(s, worldScale: scale)
            let r = eye(s, right: true, worldScale: scale)
            XCTAssertEqual(l.ex, -0.0315 / scale, accuracy: 1e-2)
            XCTAssertEqual(r.ex,  0.0315 / scale, accuracy: 1e-2)
            XCTAssertEqual(l.halfWidth, 0.80 / scale, accuracy: 1e-2)
            XCTAssertEqual(l.halfHeight, 0.45 / scale, accuracy: 1e-2)
            // Eye at the 1.45 m neutral distance: ez = 1.45 / worldScale.
            XCTAssertEqual(l.ez, 1.45 / scale, accuracy: 1e-2)
            XCTAssertEqual(l.refDistance, 150.0, accuracy: 1e-3)
            XCTAssertNotEqual(l.ex, r.ex, "Left and right eyes must differ")
        }
        // Changing world scale moves the camera: zShift = ez - glass.
        XCTAssertGreaterThan(eye(s, worldScale: 0.0015).ez - 150.0, 800.0, "Diorama pulls the camera back")
        XCTAssertLessThan(eye(s, worldScale: 0.015).ez - 150.0, -50.0, "Life-size moves the camera forward")
    }

    func testPortalGlassStaysZeroDisparityAtEveryWorldScale() {
        let s = portalSetup()
        for scale: Float in [0.0015, 0.009, 0.015] {
            let l = eye(s, worldScale: scale)
            let r = eye(s, right: true, worldScale: scale)
            for x: Float in [-40, -10, 0, 25, 60] {
                let pl = project(l, SIMD3<Float>(x, 12, -150))
                let pr = project(r, SIMD3<Float>(x, 12, -150))
                XCTAssertEqual(pl.x, pr.x, accuracy: 1e-3, "\(scale): glass disparity must be zero")
                XCTAssertEqual(pl.y, pr.y, accuracy: 1e-3)
            }
            // Something behind the glass still has uncrossed disparity, so the eyes differ.
            let bl = project(l, SIMD3<Float>(0, 0, -600))
            let br = project(r, SIMD3<Float>(0, 0, -600))
            XCTAssertGreaterThan(br.x - bl.x, 1e-3, "\(scale): behind-glass disparity")
        }
    }

    func testDioramaEndShrinksApparentSizeToAbout016() {
        let s = portalSetup()
        let referenceScale: Float = 1.45 / 150.0 // reference framing (~9.67 mm/u)
        let refL = eye(s, worldScale: referenceScale)
        let refR = eye(s, right: true, worldScale: referenceScale)
        // A 20 u wide feature on the glass.
        let refWidth = project(refR, SIMD3<Float>(10, 0, -150)).x - project(refL, SIMD3<Float>(-10, 0, -150)).x
        let dL = eye(s, worldScale: 0.0015)
        let dR = eye(s, right: true, worldScale: 0.0015)
        let dioramaWidth = project(dR, SIMD3<Float>(10, 0, -150)).x - project(dL, SIMD3<Float>(-10, 0, -150)).x
        let ratio = dioramaWidth / refWidth
        XCTAssertEqual(ratio, 0.0015 / referenceScale, accuracy: 0.01, "diorama ratio \(ratio)")
        XCTAssertLessThan(ratio, 0.17)
        XCTAssertGreaterThan(ratio, 0.14)

        let bigL = eye(s, worldScale: 0.015)
        let bigR = eye(s, right: true, worldScale: 0.015)
        let lifeWidth = project(bigR, SIMD3<Float>(10, 0, -150)).x - project(bigL, SIMD3<Float>(-10, 0, -150)).x
        XCTAssertGreaterThan(lifeWidth / refWidth, 1.5, "life-size end enlarges")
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
