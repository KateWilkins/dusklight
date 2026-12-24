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
}
