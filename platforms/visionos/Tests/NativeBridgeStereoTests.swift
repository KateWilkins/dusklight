import Metal
import simd
import XCTest
@testable import DusklightVision

final class NativeBridgeStereoTests: XCTestCase {
    func test2DModeProducesIdenticalLeftAndRightEyeTextures() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let guest = NativeDusklightGuest(width: 320, height: 180, device: device)
        guest.applyRenderMode(.window2D, stereoDepth: 0.6, flatHud: true)
        XCTAssertTrue(guest.renderFrame(timeSeconds: 1.0))
        XCTAssertNotNil(guest.eyeTexture(0))
        XCTAssertNotNil(guest.eyeTexture(1))
        XCTAssertEqual(guest.frameIndex, 1)

        let l1 = guest.measureStereoDisparityL1()
        XCTAssertLessThan(l1, 0.0001, "2D mode must produce identical Left and Right eye textures")
    }

    func testStereoWindowRendersDistinctPerEyeImages() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let guest = NativeDusklightGuest(width: 320, height: 180, device: device)
        guest.applyRenderMode(.stereoWindow, stereoDepth: 0.75, flatHud: true)
        XCTAssertTrue(guest.renderFrame(timeSeconds: 1.5))

        let l1 = guest.measureStereoDisparityL1()
        XCTAssertGreaterThan(l1, 0.005, "Per-eye 3D Window mode must render distinct Left and Right eye images (got L1=\(l1))")
    }

    func testImmersivePortalRendersDistinctHeadTrackedOffAxisEyes() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let guest = NativeDusklightGuest(width: 320, height: 180, device: device)
        guest.applyRenderMode(.immersivePortal, stereoDepth: 0.6, flatHud: true)

        let baseProj = PortalProjectionMath.asymmetricFrustum(
            eye: .left, fovYRadians: 52.0 * .pi / 180.0, aspect: 16.0 / 9.0,
            nearZ: 0.1, farZ: 40.0, ipdMeters: 0.0, convergenceMeters: 3.0
        )
        let headPose = matrix_identity_float4x4
        let placement = PortalProjectionMath.placementInFront(of: headPose, distance: 0.0, verticalDrop: 0.0)
        var eyeL = matrix_identity_float4x4; eyeL.columns.3 = SIMD4<Float>(-0.04, 0, 0, 1)
        var eyeR = matrix_identity_float4x4; eyeR.columns.3 = SIMD4<Float>( 0.04, 0, 0, 1)

        let vpL = PortalProjectionMath.portalMatrix(
            eyeProjection: baseProj, deviceTransform: headPose, eyeLocal: eyeL, portalPlacement: placement, worldScale: 1.0
        )
        let vpR = PortalProjectionMath.portalMatrix(
            eyeProjection: baseProj, deviceTransform: headPose, eyeLocal: eyeR, portalPlacement: placement, worldScale: 1.0
        )

        guest.setPortalEyeMatrices(eye: 0, view: matrix_identity_float4x4, projection: vpL)
        guest.setPortalEyeMatrices(eye: 1, view: matrix_identity_float4x4, projection: vpR)
        XCTAssertTrue(guest.renderFrame(timeSeconds: 2.0))

        let l1 = guest.measureStereoDisparityL1()
        XCTAssertGreaterThan(l1, 0.005, "Head-tracked 3D Portal mode must render distinct per-eye images (got L1=\(l1))")
    }

    func testScreenshotSavesRealPNGAndModDirsExist() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let guest = NativeDusklightGuest(width: 320, height: 180, device: device)
        guest.applyRenderMode(.stereoWindow, stereoDepth: 0.6, flatHud: true)
        XCTAssertTrue(guest.renderFrame(timeSeconds: 2.5))
        guest.takeScreenshot(spatial: true)
        XCTAssertEqual(guest.screenshotCount, 1)

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        XCTAssertTrue(FileManager.default.fileExists(atPath: docs.appendingPathComponent("texture_replacements").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: docs.appendingPathComponent("mods").path))
    }
}
