import XCTest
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
}
