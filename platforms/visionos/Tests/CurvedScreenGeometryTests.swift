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

    func testEdgeOverlayForwardOffsetIsZeroWhenFlat() {
        XCTAssertEqual(CurvedScreenGeometry.edgeOverlayForwardOffset(width: 1280, curved: false, curveAmount: 0.75), 0)
        XCTAssertEqual(CurvedScreenGeometry.edgeOverlayForwardOffset(width: 1280, curved: false, curveAmount: 1.0), 0)
        XCTAssertEqual(CurvedScreenGeometry.edgeOverlayForwardOffset(width: 1280, curved: true, curveAmount: 0), 0)
        XCTAssertEqual(CurvedScreenGeometry.edgeOverlayForwardOffset(width: 1280, curved: true, curveAmount: -0.5), 0)
        XCTAssertEqual(CurvedScreenGeometry.edgeOverlayForwardOffset(width: 0, curved: true, curveAmount: 0.75), 0)
    }

    func testEdgeOverlayForwardOffsetStaysAheadOfCurvedLeftEdge() {
        for amount: CGFloat in [0.25, 0.5, 0.75, 1.0] {
            let sag = CurvedScreenGeometry.sagitta(width: 1280, curveAmount: amount)
            let offset = CurvedScreenGeometry.edgeOverlayForwardOffset(width: 1280, curved: true, curveAmount: amount)
            XCTAssertGreaterThan(sag, 0)
            XCTAssertGreaterThan(offset, sag, "FPS overlay must sit ahead of the curved left edge at curve \(amount)")
            XCTAssertEqual(offset, sag + CurvedScreenGeometry.edgeOverlayClearance, accuracy: 1e-6)
            // The edge depth is the same forward distance the leading tray follows.
            XCTAssertEqual(sag, CurvedScreenGeometry.trayFollow(width: 1280, curveAmount: amount).dz, accuracy: 1e-6)
        }
    }

    func testEdgeOverlayForwardOffsetIncreasesMonotonicallyWithCurve() {
        let amounts: [CGFloat] = [0.1, 0.25, 0.5, 0.75, 0.9, 1.0]
        var previous: CGFloat = 0
        for amount in amounts {
            let offset = CurvedScreenGeometry.edgeOverlayForwardOffset(width: 1280, curved: true, curveAmount: amount)
            XCTAssertGreaterThan(offset, previous, "offset should grow with curve amount \(amount)")
            previous = offset
        }
        let atDefault = CurvedScreenGeometry.edgeOverlayForwardOffset(width: 1280, curved: true, curveAmount: 0.75)
        let atMax = CurvedScreenGeometry.edgeOverlayForwardOffset(width: 1280, curved: true, curveAmount: 1.0)
        XCTAssertGreaterThan(atMax, atDefault)
        // Clamped above 1, like sagitta.
        XCTAssertEqual(CurvedScreenGeometry.edgeOverlayForwardOffset(width: 1280, curved: true, curveAmount: 3), atMax, accuracy: 1e-6)
    }

    func testPictureWidthFitsTheLiveWindowAndFallsBackTo1280() {
        let aspect: CGFloat = 16.0 / 9.0
        // Before first layout.
        XCTAssertEqual(CurvedScreenGeometry.pictureWidth(contentSize: .zero, aspect: aspect), 1280)
        // Default window.
        XCTAssertEqual(CurvedScreenGeometry.pictureWidth(contentSize: CGSize(width: 1280, height: 720), aspect: aspect), 1280, accuracy: 1e-6)
        // Resized wider, still 16:9.
        XCTAssertEqual(CurvedScreenGeometry.pictureWidth(contentSize: CGSize(width: 2560, height: 1440), aspect: aspect), 2560, accuracy: 1e-6)
        // Taller than 16:9: width limited by height.
        XCTAssertEqual(CurvedScreenGeometry.pictureWidth(contentSize: CGSize(width: 1600, height: 720), aspect: aspect), 1280, accuracy: 1e-6)
    }

    func testDrawnCurveStaysLiveAndIsOnlyFittedWhenVeryWide() {
        XCTAssertEqual(CurvedScreenGeometry.drawnCurveAmount(curved: true, curveAmount: 0.75), 0.75, accuracy: 1e-9)
        XCTAssertEqual(CurvedScreenGeometry.drawnCurveAmount(curved: false, curveAmount: 1.0), 0)
        let budget: CGFloat = 200 - CurvedScreenGeometry.dialogClearance
        // Default and moderately wide windows: the chosen curvature is drawn unchanged.
        for width: CGFloat in [1280, 1500] {
            XCTAssertEqual(CurvedScreenGeometry.curveAmountWithin(width: width, depthBudget: budget), 1, accuracy: 1e-9)
            XCTAssertEqual(CurvedScreenGeometry.fittedCurveAmount(width: width, curved: true, curveAmount: 1.0, depthBudget: budget), 1.0, accuracy: 1e-9)
        }
        // Very wide: scaled down so the edges stay within the budget, never flattened to 0.
        let wide: CGFloat = 3840
        let fitted = CurvedScreenGeometry.fittedCurveAmount(width: wide, curved: true, curveAmount: 1.0, depthBudget: budget)
        XCTAssertGreaterThan(fitted, 0)
        XCTAssertLessThan(fitted, 1)
        XCTAssertEqual(CurvedScreenGeometry.sagitta(width: wide, curveAmount: fitted), budget, accuracy: 0.01)
        XCTAssertEqual(CurvedScreenGeometry.fittedCurveAmount(width: wide, curved: false, curveAmount: 1.0, depthBudget: budget), 0)
    }

    func testForwardOffsetsUseLivePictureWidthAndAreZeroWhenFlat() {
        for width: CGFloat in [1280, 1920, 2560] {
            for amount: CGFloat in [0.25, 0.75, 1.0] {
                let sag = CurvedScreenGeometry.sagitta(width: width, curveAmount: amount)
                let edge = CurvedScreenGeometry.edgeOverlayForwardOffset(width: width, curved: true, curveAmount: amount)
                let dialog = CurvedScreenGeometry.dialogForwardOffset(width: width, curved: true, curveAmount: amount)
                XCTAssertEqual(edge, sag + CurvedScreenGeometry.edgeOverlayClearance, accuracy: 1e-6, "width \(width) curve \(amount)")
                XCTAssertEqual(dialog, sag + CurvedScreenGeometry.dialogClearance, accuracy: 1e-6, "width \(width) curve \(amount)")
                XCTAssertGreaterThan(dialog, edge)
                XCTAssertEqual(CurvedScreenGeometry.edgeOverlayForwardOffset(width: width, curved: false, curveAmount: amount), 0)
                XCTAssertEqual(CurvedScreenGeometry.dialogForwardOffset(width: width, curved: false, curveAmount: amount), 0)
            }
        }
        // Wider picture: larger forward offset at the same curvature.
        XCTAssertGreaterThan(
            CurvedScreenGeometry.dialogForwardOffset(width: 2560, curved: true, curveAmount: 0.75),
            CurvedScreenGeometry.dialogForwardOffset(width: 1280, curved: true, curveAmount: 0.75))
        // Known values at the default width.
        XCTAssertEqual(CurvedScreenGeometry.sagitta(width: 1280, curveAmount: 0.75), 106.98, accuracy: 0.05)
        XCTAssertEqual(CurvedScreenGeometry.sagitta(width: 1280, curveAmount: 1.0), 141.59, accuracy: 0.05)
    }
}
