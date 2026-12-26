import XCTest
@testable import DusklightVision

final class CurvedScreenGeometryTests: XCTestCase {
    func testFlatReturnsZeroSagittaAndTrayFollow() {
        XCTAssertNil(CurvedScreenGeometry.radius(width: 1280, curveAmount: 0))
        XCTAssertEqual(CurvedScreenGeometry.sagitta(width: 1280, curveAmount: 0), 0)
        let follow = CurvedScreenGeometry.trayFollow(width: 1280, curveAmount: 0)
        XCTAssertEqual(follow.dx, 0)
        XCTAssertEqual(follow.dz, 0)
    }

    func testCurvedSagittaIncreasesMonotonically() {
        let gentle = CurvedScreenGeometry.sagitta(width: 1280, curveAmount: 0.25)
        let strong = CurvedScreenGeometry.sagitta(width: 1280, curveAmount: 1.0)
        XCTAssertGreaterThan(gentle, 0)
        XCTAssertGreaterThan(strong, gentle)
    }

    func testRadiusAndTrayFollowGeometryAtFullCurve() throws {
        let width: CGFloat = 1280
        let r = try XCTUnwrap(CurvedScreenGeometry.radius(width: width, curveAmount: 1.0))
        XCTAssertEqual(r, width / CurvedScreenGeometry.maxArcRadians, accuracy: 1e-6)

        let sag = CurvedScreenGeometry.sagitta(width: width, curveAmount: 1.0)
        let follow = CurvedScreenGeometry.trayFollow(width: width, curveAmount: 1.0)
        XCTAssertGreaterThan(follow.dx, 0)
        XCTAssertEqual(follow.dz, sag, accuracy: 1e-6)
    }

    func testOutOfRangeCurveAndNonPositiveWidthAreClamped() {
        XCTAssertNil(CurvedScreenGeometry.radius(width: 1280, curveAmount: -0.5))
        XCTAssertEqual(CurvedScreenGeometry.sagitta(width: 1280, curveAmount: -0.5), 0)

        let atOne = CurvedScreenGeometry.sagitta(width: 1280, curveAmount: 1.0)
        let aboveOne = CurvedScreenGeometry.sagitta(width: 1280, curveAmount: 2.5)
        XCTAssertEqual(aboveOne, atOne, accuracy: 1e-6)

        XCTAssertNil(CurvedScreenGeometry.radius(width: 0, curveAmount: 0.5))
        XCTAssertNil(CurvedScreenGeometry.radius(width: -400, curveAmount: 0.5))
        XCTAssertEqual(CurvedScreenGeometry.sagitta(width: 0, curveAmount: 0.5), 0)
        let zeroFollow = CurvedScreenGeometry.trayFollow(width: 0, curveAmount: 0.5)
        XCTAssertEqual(zeroFollow.dx, 0)
        XCTAssertEqual(zeroFollow.dz, 0)
    }
}
