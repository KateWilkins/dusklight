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

    func testDrawnEdgesNeverComeForwardWhileAPresentationCoversTheWindow() {
        for amount: CGFloat in [0.25, 0.5, 0.75, 1.0] {
            // No sheet or importer: the edges keep their curved depth.
            let open = CurvedScreenGeometry.drawnEdgeForwardDepth(
                width: 1280, curved: true, curveAmount: amount, presentationCoversWindow: false)
            XCTAssertEqual(open, CurvedScreenGeometry.sagitta(width: 1280, curveAmount: amount), accuracy: 1e-6)
            XCTAssertGreaterThan(open, 0)

            // Sheet or file importer up: the picture is drawn flat, edges stay on the glass plane.
            let covered = CurvedScreenGeometry.drawnEdgeForwardDepth(
                width: 1280, curved: true, curveAmount: amount, presentationCoversWindow: true)
            XCTAssertEqual(covered, 0, accuracy: 1e-6)
            XCTAssertEqual(CurvedScreenGeometry.displayedCurveAmount(
                curved: true, curveAmount: amount, presentationCoversWindow: true), 0)
        }
        XCTAssertEqual(CurvedScreenGeometry.displayedCurveAmount(
            curved: false, curveAmount: 1.0, presentationCoversWindow: false), 0)
        XCTAssertEqual(CurvedScreenGeometry.displayedCurveAmount(
            curved: true, curveAmount: 0.75, presentationCoversWindow: false), 0.75, accuracy: 1e-9)
    }

    func testFpsOverlayStaysAheadOfTheDrawnLeftEdgeWithAndWithoutPresentations() {
        for amount: CGFloat in [0.25, 0.5, 0.75, 1.0] {
            for covered in [false, true] {
                let drawn = CurvedScreenGeometry.displayedCurveAmount(
                    curved: true, curveAmount: amount, presentationCoversWindow: covered)
                let edge = CurvedScreenGeometry.drawnEdgeForwardDepth(
                    width: 1280, curved: true, curveAmount: amount, presentationCoversWindow: covered)
                let fpsForward = CurvedScreenGeometry.edgeOverlayForwardOffset(
                    width: 1280, curved: drawn > 0, curveAmount: drawn)
                if covered {
                    XCTAssertEqual(fpsForward, 0)
                    XCTAssertEqual(edge, 0)
                } else {
                    XCTAssertGreaterThan(fpsForward, edge,
                        "FPS badge must sit ahead of the drawn left edge at curve \(amount)")
                }
            }
        }
    }
}
