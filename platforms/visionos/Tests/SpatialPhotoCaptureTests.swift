import CoreGraphics
import ImageIO
import Metal
import UniformTypeIdentifiers
import XCTest
@testable import DusklightVision

private final class SpyPhotoLibrarySaver: PhotoLibrarySaving, @unchecked Sendable {
    struct Call {
        let data: Data
        let uti: UTType
        let spatial: Bool
        let fallbackDirectory: URL
    }

    private let lock = NSLock()
    private(set) var calls: [Call] = []
    var resultToReturn: ScreenshotResult?

    func save(
        data: Data,
        uti: UTType,
        spatial: Bool,
        fallbackDirectory: URL,
        completion: @escaping @Sendable (ScreenshotResult) -> Void
    ) {
        lock.lock()
        calls.append(Call(data: data, uti: uti, spatial: spatial, fallbackDirectory: fallbackDirectory))
        let res = resultToReturn ?? .savedToPhotos(spatial: spatial)
        lock.unlock()
        completion(res)
    }
}

final class SpatialPhotoCaptureTests: XCTestCase {
    private func makeRGBA16FloatBuffer(width: Int, height: Int, r: Float, g: Float, b: Float) -> [Float16] {
        var buf = [Float16](repeating: 0, count: width * height * 4)
        let hr = Float16(r), hg = Float16(g), hb = Float16(b), ha = Float16(1.0)
        for i in 0..<(width * height) {
            let idx = i * 4
            buf[idx + 0] = hr
            buf[idx + 1] = hg
            buf[idx + 2] = hb
            buf[idx + 3] = ha
        }
        return buf
    }

    /// Renders a CGImage into an 8-bit sRGB RGBA buffer and returns average (r, g, b) in [0, 255].
    private func averageRGB(of image: CGImage) throws -> (r: Double, g: Double, b: Double) {
        let w = image.width
        let h = image.height
        let bytesPerRow = w * 4
        var rgba = [UInt8](repeating: 0, count: bytesPerRow * h)
        let cs = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sr = 0.0, sg = 0.0, sb = 0.0
        let n = Double(w * h)
        for i in 0..<(w * h) {
            sr += Double(rgba[i * 4 + 0])
            sg += Double(rgba[i * 4 + 1])
            sb += Double(rgba[i * 4 + 2])
        }
        return (sr / n, sg / n, sb / n)
    }

    func testEncodeSpatialHEICPreservesDistinctLeftRightPixelsAndVisionOSMetadata() throws {
        let w = 64, h = 48
        // Distinct left (red) and right (blue) eye images so swapped or duplicated eyes fail immediately.
        let leftBuf = makeRGBA16FloatBuffer(width: w, height: h, r: 0.90, g: 0.15, b: 0.10)
        let rightBuf = makeRGBA16FloatBuffer(width: w, height: h, r: 0.10, g: 0.20, b: 0.90)

        let leftImg = try XCTUnwrap(leftBuf.withUnsafeBytes {
            SpatialPhotoEncoder.cgImageFromRGBA16Float($0.baseAddress!, width: w, height: h, bytesPerRow: w * 8)
        })
        let rightImg = try XCTUnwrap(rightBuf.withUnsafeBytes {
            SpatialPhotoEncoder.cgImageFromRGBA16Float($0.baseAddress!, width: w, height: h, bytesPerRow: w * 8)
        })

        let heic = try XCTUnwrap(SpatialPhotoEncoder.encodeSpatialHEIC(left: leftImg, right: rightImg))
        XCTAssertGreaterThan(heic.count, 100)

        let source = try XCTUnwrap(CGImageSourceCreateWithData(heic as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 2, "Spatial Photo HEIC must contain 2 images (left + right)")

        // 1. Decode BOTH frames and verify actual left/right RGB colors survived HEIC compression.
        let decodedLeft = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let decodedRight = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 1, nil))
        XCTAssertEqual(decodedLeft.width, w)
        XCTAssertEqual(decodedLeft.height, h)
        XCTAssertEqual(decodedRight.width, w)
        XCTAssertEqual(decodedRight.height, h)

        let rgbL = try averageRGB(of: decodedLeft)
        let rgbR = try averageRGB(of: decodedRight)
        XCTAssertGreaterThan(rgbL.r, 180, "Frame 0 (left eye) must stay strongly red; got \(rgbL)")
        XCTAssertLessThan(rgbL.b, 80, "Frame 0 (left eye) must have low blue; got \(rgbL)")
        XCTAssertGreaterThan(rgbR.b, 180, "Frame 1 (right eye) must stay strongly blue; got \(rgbR)")
        XCTAssertLessThan(rgbR.r, 80, "Frame 1 (right eye) must have low red; got \(rgbR)")

        // 2. Verify container StereoPair group + left/right eye index assignment.
        let containerProps = try XCTUnwrap(CGImageSourceCopyProperties(source, nil) as? [CFString: Any])
        let groups = try XCTUnwrap(containerProps[kCGImagePropertyGroups] as? [[CFString: Any]])
        let stereoGroup = try XCTUnwrap(groups.first {
            ($0[kCGImagePropertyGroupType] as? String) == (kCGImagePropertyGroupTypeStereoPair as String)
        })
        XCTAssertEqual(stereoGroup[kCGImagePropertyGroupImageIndexLeft] as? Int, 0)
        XCTAssertEqual(stereoGroup[kCGImagePropertyGroupImageIndexRight] as? Int, 1)

        // 3. Verify per-frame HEIF CameraExtrinsics (64 mm baseline) and CameraModel intrinsics.
        let props0 = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let props1 = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 1, nil) as? [CFString: Any])

        let heif0 = try XCTUnwrap(props0[kCGImagePropertyHEIFDictionary] as? [CFString: Any])
        let heif1 = try XCTUnwrap(props1[kCGImagePropertyHEIFDictionary] as? [CFString: Any])

        let extr0 = try XCTUnwrap(heif0[kIIOMetadata_CameraExtrinsicsKey] as? [CFString: Any])
        let extr1 = try XCTUnwrap(heif1[kIIOMetadata_CameraExtrinsicsKey] as? [CFString: Any])
        let pos0 = try XCTUnwrap(extr0[kIIOCameraExtrinsics_Position] as? [Double])
        let pos1 = try XCTUnwrap(extr1[kIIOCameraExtrinsics_Position] as? [Double])
        XCTAssertEqual(pos0.count, 3)
        XCTAssertEqual(pos1.count, 3)
        XCTAssertEqual(pos0[0], 0.0, accuracy: 1e-5)
        XCTAssertEqual(pos1[0], 0.064, accuracy: 1e-5)

        let model0 = try XCTUnwrap(heif0[kIIOMetadata_CameraModelKey] as? [CFString: Any])
        let model1 = try XCTUnwrap(heif1[kIIOMetadata_CameraModelKey] as? [CFString: Any])
        let intr0 = try XCTUnwrap(model0[kIIOCameraModel_Intrinsics] as? [Double])
        let intr1 = try XCTUnwrap(model1[kIIOCameraModel_Intrinsics] as? [Double])
        XCTAssertEqual(intr0.count, 9)
        XCTAssertEqual(intr1.count, 9)
        XCTAssertGreaterThan(intr0[0], 10.0)
        XCTAssertEqual(intr0[0], intr1[0], accuracy: 1e-4)
    }

    func testRGBA16FloatConversionClampsNaNNegativeAndHDRValues() throws {
        // 4x1 strip: [NaN/-inf/-0.5, 0.0/0.5/1.0, 2.5/+inf/-10.0, 0.25/0.75/1.5]
        let pixels: [Float16] = [
            Float16.nan, -Float16.infinity, Float16(-0.5), Float16(1.0),
            Float16(0.0), Float16(0.5), Float16(1.0), Float16(1.0),
            Float16(2.5), Float16.infinity, Float16(-10.0), Float16(1.0),
            Float16(0.25), Float16(0.75), Float16(1.5), Float16(1.0),
        ]
        let img = try XCTUnwrap(pixels.withUnsafeBytes {
            SpatialPhotoEncoder.cgImageFromRGBA16Float($0.baseAddress!, width: 4, height: 1, bytesPerRow: 4 * 8)
        })
        let data = try XCTUnwrap(img.dataProvider?.data as Data?)
        let bytes = [UInt8](data)
        XCTAssertEqual(bytes.count, 16)
        // Pixel 0: NaN -> 0, -inf -> 0, -0.5 -> 0
        XCTAssertEqual(bytes[0], 0)
        XCTAssertEqual(bytes[1], 0)
        XCTAssertEqual(bytes[2], 0)
        // Pixel 1: 0.0 -> 0, 0.5 -> 128, 1.0 -> 255
        XCTAssertEqual(bytes[4], 0)
        XCTAssertEqual(Int(bytes[5]), 128, accuracy: 1)
        XCTAssertEqual(bytes[6], 255)
        // Pixel 2: 2.5 -> 255, +inf -> 0 (!isFinite), -10.0 -> 0
        XCTAssertEqual(bytes[8], 255)
        XCTAssertEqual(bytes[9], 0)
        XCTAssertEqual(bytes[10], 0)
        // Pixel 3: 0.25 -> 64, 0.75 -> 191, 1.5 -> 255
        XCTAssertEqual(Int(bytes[12]), 64, accuracy: 1)
        XCTAssertEqual(Int(bytes[13]), 191, accuracy: 1)
        XCTAssertEqual(bytes[14], 255)
    }

    func testEncodePNGProducesValidSingleImage() throws {
        let w = 32, h = 24
        let buf = makeRGBA16FloatBuffer(width: w, height: h, r: 0.25, g: 0.75, b: 0.5)
        let img = try XCTUnwrap(buf.withUnsafeBytes {
            SpatialPhotoEncoder.cgImageFromRGBA16Float($0.baseAddress!, width: w, height: h, bytesPerRow: w * 8)
        })
        let png = try XCTUnwrap(SpatialPhotoEncoder.encodePNG(image: img))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.width, w)
        XCTAssertEqual(decoded.height, h)
    }

    func testMetalSharedEventWaitBeforeBlitEncoderCompletesCleanly() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let producerQueue = device.makeCommandQueue(),
              let consumerQueue = device.makeCommandQueue(),
              let sharedEvent = device.makeSharedEvent() else {
            throw XCTSkip("Metal shared events unavailable")
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 16, height: 16, mipmapped: false)
        desc.usage = [.shaderWrite, .shaderRead]
        desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        let dst = try XCTUnwrap(device.makeBuffer(length: 16 * 16 * 8, options: .storageModeShared))

        let prodCmd = try XCTUnwrap(producerQueue.makeCommandBuffer())
        prodCmd.encodeSignalEvent(sharedEvent, value: 1)
        prodCmd.commit()

        let consCmd = try XCTUnwrap(consumerQueue.makeCommandBuffer())
        // Must encode wait BEFORE creating blit encoder (Metal API rule).
        consCmd.encodeWaitForEvent(sharedEvent, value: 1)
        let blit = try XCTUnwrap(consCmd.makeBlitCommandEncoder())
        blit.copy(
            from: tex,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: 16, height: 16, depth: 1),
            to: dst,
            destinationOffset: 0,
            destinationBytesPerRow: 16 * 8,
            destinationBytesPerImage: 16 * 16 * 8
        )
        blit.endEncoding()
        consCmd.commit()
        consCmd.waitUntilCompleted()
        XCTAssertNil(consCmd.error)
        XCTAssertEqual(consCmd.status, .completed)
    }

    func testNativeGuestCapturesSpatialHEICWithSignaledEventAndInvokesPhotoSaver() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let spy = SpyPhotoLibrarySaver()
        let guest = NativeDusklightGuest(width: 160, height: 90, device: device, photoSaver: spy)
        guest.applyRenderMode(.stereoWindow, stereoDepth: 0.525, convergenceDistance: 360.0)
        // renderFrame now signals blitDoneEvent even on the fallback path, so takeScreenshot exercises
        // dusk_vision_bridge_encode_consumer_wait -> encodeWaitForEvent: before makeBlitCommandEncoder().
        XCTAssertTrue(guest.renderFrame(timeSeconds: 1.5))

        let exp = expectation(description: "Spatial screenshot completion")
        var received: ScreenshotResult?
        guest.takeScreenshot(spatial: true) { result in
            received = result
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)

        XCTAssertEqual(received, .savedToPhotos(spatial: true))
        XCTAssertEqual(spy.calls.count, 1)
        let call = try XCTUnwrap(spy.calls.first)
        XCTAssertEqual(call.uti, .heic)
        XCTAssertTrue(call.spatial)

        let source = try XCTUnwrap(CGImageSourceCreateWithData(call.data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 2)
        let img0 = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let img1 = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 1, nil))
        let rgb0 = try averageRGB(of: img0)
        let rgb1 = try averageRGB(of: img1)
        XCTAssertGreaterThan(rgb0.r + rgb0.g + rgb0.b, 20.0, "Captured left eye frame must be non-black")
        XCTAssertGreaterThan(rgb1.r + rgb1.g + rgb1.b, 20.0, "Captured right eye frame must be non-black")
    }

    func testNativeGuestCaptures2DPNGInMonoMode() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let spy = SpyPhotoLibrarySaver()
        let guest = NativeDusklightGuest(width: 160, height: 90, device: device, photoSaver: spy)
        guest.applyRenderMode(.window2D, stereoDepth: 0.525, convergenceDistance: 360.0)
        XCTAssertTrue(guest.renderFrame(timeSeconds: 1.5))

        let exp = expectation(description: "2D screenshot completion")
        var received: ScreenshotResult?
        guest.takeScreenshot(spatial: false) { result in
            received = result
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)

        XCTAssertEqual(received, .savedToPhotos(spatial: false))
        XCTAssertEqual(spy.calls.count, 1)
        let call = try XCTUnwrap(spy.calls.first)
        XCTAssertEqual(call.uti, .png)
        XCTAssertFalse(call.spatial)

        let source = try XCTUnwrap(CGImageSourceCreateWithData(call.data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
    }

    func testPlayerModelPlaysShutterSoundAndReportsActualSaveOutcome() {
        let suiteName = "test.dusklight.shutter.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)
        var shutterPlays = 0
        model.playShutterSound = { shutterPlays += 1 }

        // Default render mode is 3D Window, so the first screenshot is spatial.
        model.takeScreenshot()
        XCTAssertEqual(shutterPlays, 1)
        XCTAssertEqual(model.statusToast, "Spatial Photo saved to Photos")

        model.toggleStereo()
        XCTAssertEqual(model.renderMode, .window2D)
        model.takeScreenshot()
        XCTAssertEqual(shutterPlays, 2)
        XCTAssertEqual(model.statusToast, "Screenshot saved to Photos")

        model.toggleStereo()
        XCTAssertEqual(model.renderMode, .stereoWindow)

        let fallbackURL = URL(fileURLWithPath: "/tmp/dusklight-spatial.heic")
        guest.nextScreenshotResult = .savedToFiles(spatial: true, url: fallbackURL, reason: "Photos access denied")
        model.takeScreenshot()
        XCTAssertEqual(shutterPlays, 3)
        XCTAssertEqual(model.statusToast, "Spatial Photo saved to Files")

        guest.nextScreenshotResult = .failed("GPU capture failed")
        model.takeScreenshot()
        XCTAssertEqual(shutterPlays, 4)
        XCTAssertEqual(model.statusToast, "Screenshot not saved: GPU capture failed")
    }

    func testFallbackFileWriteSavesHEIC() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("dusklight-shot-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let dummy = Data([0x00, 0x01, 0x02, 0x03])
        let res = SystemPhotoLibrarySaver.writeFallbackFile(
            data: dummy,
            uti: .heic,
            spatial: true,
            directory: tmpDir,
            reason: "test"
        )
        guard case .savedToFiles(let spatial, let url, _) = res else {
            return XCTFail("Expected savedToFiles, got \(res)")
        }
        XCTAssertTrue(spatial)
        XCTAssertEqual(url.pathExtension, "heic")
        XCTAssertEqual(try Data(contentsOf: url), dummy)
    }

    func testHostAppInfoPlistIncludesPhotoLibraryAddUsageDescription() {
        let desc = Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") as? String
        XCTAssertNotNil(desc, "NSPhotoLibraryAddUsageDescription must be present in Info.plist")
        XCTAssertFalse((desc ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
