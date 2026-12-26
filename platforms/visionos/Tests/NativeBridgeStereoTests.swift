import Metal
import simd
import XCTest
@testable import DusklightVision

/// Exercises DusklightVisionBridge's Metal fallback renderer, GPU-synchronized texture readback,
/// and per-eye disparity direction (no TP disc loaded). Production C++ Twilight Princess stereo
/// projection (src/dusk/vision_stereo.cpp) is tested directly in NativeStereoCoreTests.mm.
final class NativeBridgeStereoTests: XCTestCase {
    private func readRGBA16FloatPixels(
        device: MTLDevice,
        queue: MTLCommandQueue,
        texture: MTLTexture
    ) throws -> [Float] {
        let w = texture.width
        let h = texture.height
        let bytesPerRow = w * 8
        let buf = try XCTUnwrap(device.makeBuffer(length: bytesPerRow * h, options: .storageModeShared))
        let cmd = try XCTUnwrap(queue.makeCommandBuffer())
        let blit = try XCTUnwrap(cmd.makeBlitCommandEncoder())
        blit.copy(
            from: texture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: w, height: h, depth: 1),
            to: buf,
            destinationOffset: 0,
            destinationBytesPerRow: bytesPerRow,
            destinationBytesPerImage: bytesPerRow * h
        )
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        XCTAssertNil(cmd.error, "Metal readback command buffer failed: \(String(describing: cmd.error))")

        let count = w * h * 4
        let raw = buf.contents().bindMemory(to: Float16.self, capacity: count)
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            out[i] = Float(raw[i])
        }
        return out
    }

    private func meanLuminance(_ rgba: [Float]) -> Float {
        let pixelCount = rgba.count / 4
        guard pixelCount > 0 else { return 0 }
        var sum: Double = 0
        for i in 0..<pixelCount {
            let idx = i * 4
            sum += Double(0.2126 * rgba[idx] + 0.7152 * rgba[idx + 1] + 0.0722 * rgba[idx + 2])
        }
        return Float(sum / Double(pixelCount))
    }

    /// Finds the integer horizontal shift dx (right_x - left_x) that minimizes L1 error between
    /// Left and Right eye images in the background band (farther than convergence -> dx > 0 for
    /// uncrossed stereo; swapped eyes would yield dx < 0).
    private func bestHorizontalShift(
        left: [Float],
        right: [Float],
        width: Int,
        height: Int,
        maxShift: Int = 20
    ) -> Int {
        var bestDx = 0
        var bestErr = Double.greatestFiniteMagnitude
        // Sample upper/mid rows where distant background geometry dominates (z < -convergence).
        let yStart = height / 6
        let yEnd = height / 2
        let margin = maxShift + 4
        for dx in -maxShift...maxShift {
            var err = 0.0
            var count = 0
            for y in stride(from: yStart, to: yEnd, by: 2) {
                for x in stride(from: margin, to: width - margin, by: 2) {
                    let li = (y * width + x) * 4
                    let ri = (y * width + (x + dx)) * 4
                    err += Double(abs(left[li] - right[ri]) + abs(left[li + 1] - right[ri + 1]) + abs(left[li + 2] - right[ri + 2]))
                    count += 1
                }
            }
            let meanErr = err / Double(max(count, 1))
            if meanErr < bestErr {
                bestErr = meanErr
                bestDx = dx
            }
        }
        return bestDx
    }

    func test2DModeProducesNonBlackIdenticalLeftAndRightEyeTextures() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let guest = NativeDusklightGuest(width: 320, height: 180, device: device)
        guest.applyRenderMode(.window2D, stereoDepth: 0.525, convergenceDistance: 360.0)
        XCTAssertTrue(guest.renderFrame(timeSeconds: 1.0))
        let tex0 = try XCTUnwrap(guest.eyeTexture(0))
        let tex1 = try XCTUnwrap(guest.eyeTexture(1))
        XCTAssertEqual(guest.frameIndex, 1)

        // Synchronized L1 must be 0, AND pixels must actually be non-black (guards against blank-texture false pass).
        let l1 = guest.measureStereoDisparityL1()
        XCTAssertLessThan(l1, 0.0001, "2D mode must produce identical Left and Right eye textures")

        let leftPx = try readRGBA16FloatPixels(device: device, queue: queue, texture: tex0)
        let rightPx = try readRGBA16FloatPixels(device: device, queue: queue, texture: tex1)
        XCTAssertGreaterThan(meanLuminance(leftPx), 0.03, "Left eye must contain rendered non-black content")
        XCTAssertGreaterThan(meanLuminance(rightPx), 0.03, "Right eye must contain rendered non-black content")
    }

    func testStereoWindowRendersNonBlackEyesWithUncrossedBackgroundDisparitySign() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let guest = NativeDusklightGuest(width: 320, height: 180, device: device)
        guest.applyRenderMode(.stereoWindow, stereoDepth: 0.75, convergenceDistance: 360.0)
        XCTAssertTrue(guest.renderFrame(timeSeconds: 1.5))

        let l1 = guest.measureStereoDisparityL1()
        XCTAssertGreaterThan(l1, 0.005, "3D Window mode must render distinct Left and Right eye images (got L1=\(l1))")

        let leftPx = try readRGBA16FloatPixels(device: device, queue: queue, texture: try XCTUnwrap(guest.eyeTexture(0)))
        let rightPx = try readRGBA16FloatPixels(device: device, queue: queue, texture: try XCTUnwrap(guest.eyeTexture(1)))
        XCTAssertGreaterThan(meanLuminance(leftPx), 0.03)
        XCTAssertGreaterThan(meanLuminance(rightPx), 0.03)

        // Background geometry sits farther than convergence (z < -3.0 m), so right-eye features shift right (dx > 0).
        let dx = bestHorizontalShift(left: leftPx, right: rightPx, width: 320, height: 180)
        XCTAssertGreaterThan(dx, 0, "Background disparity must be uncrossed (x_R > x_L); got dx=\(dx) (swapped eyes?)")
    }

    func testImmersivePortalRendersNonBlackHeadTrackedOffAxisEyes() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let guest = NativeDusklightGuest(width: 320, height: 180, device: device)
        guest.applyRenderMode(.immersivePortal, stereoDepth: 0.525, convergenceDistance: 360.0)

        let headPose = matrix_identity_float4x4
        let placement = PortalProjectionMath.placementInFront(of: headPose, distance: 1.45, verticalDrop: 0.06)
        var eyeL = matrix_identity_float4x4; eyeL.columns.3 = SIMD4<Float>(-0.04, 0, 0, 1)
        var eyeR = matrix_identity_float4x4; eyeR.columns.3 = SIMD4<Float>( 0.04, 0, 0, 1)

        let kL = PortalProjectionMath.kooimaPortalEye(
            deviceTransform: headPose, eyeLocal: eyeL, portalPlacement: placement,
            portalHalfWidthMeters: 0.64, portalHalfHeightMeters: 0.36,
            neutralDistanceMeters: 1.45, glassDepthUnits: 150.0, worldScale: 0.015
        )
        let kR = PortalProjectionMath.kooimaPortalEye(
            deviceTransform: headPose, eyeLocal: eyeR, portalPlacement: placement,
            portalHalfWidthMeters: 0.64, portalHalfHeightMeters: 0.36,
            neutralDistanceMeters: 1.45, glassDepthUnits: 150.0, worldScale: 0.015
        )

        guest.setPortalEyePair(left: kL, right: kR)
        XCTAssertTrue(guest.renderFrame(timeSeconds: 2.0))

        let l1 = guest.measureStereoDisparityL1()
        XCTAssertGreaterThan(l1, 0.005, "Head-tracked 3D Portal mode must render distinct per-eye images (got L1=\(l1))")

        let leftPx = try readRGBA16FloatPixels(device: device, queue: queue, texture: try XCTUnwrap(guest.eyeTexture(0)))
        let rightPx = try readRGBA16FloatPixels(device: device, queue: queue, texture: try XCTUnwrap(guest.eyeTexture(1)))
        XCTAssertGreaterThan(meanLuminance(leftPx), 0.03)
        XCTAssertGreaterThan(meanLuminance(rightPx), 0.03)
    }

    func testEnsureModDirsCreatesRequiredDirectories() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("dusklight-moddirs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        XCTAssertTrue(dusk_vision_bridge_ensure_mod_dirs(tmp.path))
        for sub in ["texture_replacements", "mods", "Disc", "Screenshots"] {
            var isDir: ObjCBool = false
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: tmp.appendingPathComponent(sub).path, isDirectory: &isDir) && isDir.boolValue,
                "Expected directory \(sub) to be created"
            )
        }
    }

    func testNativeGuestRequestQuitStopsBridgeAndHaltsRendering() {
        let guest = NativeDusklightGuest(width: 320, height: 180)
        XCTAssertFalse(guest.isStopRequested)
        XCTAssertTrue(guest.renderFrame(timeSeconds: 1.0))

        guest.requestQuit()
        XCTAssertEqual(guest.quitCount, 1)
        XCTAssertTrue(guest.isStopRequested)
        XCTAssertFalse(guest.renderFrame(timeSeconds: 2.0))
    }
}
