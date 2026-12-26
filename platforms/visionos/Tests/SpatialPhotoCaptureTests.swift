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

    func testEncodeSpatialHEICProducesValidTwoImageStereoPair() throws {
        let w = 64, h = 48
        let leftBuf = makeRGBA16FloatBuffer(width: w, height: h, r: 0.9, g: 0.2, b: 0.1)
        let rightBuf = makeRGBA16FloatBuffer(width: w, height: h, r: 0.1, g: 0.3, b: 0.9)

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

        let props0 = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let props1 = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 1, nil) as? [CFString: Any])

        XCTAssertEqual(props0[kCGImagePropertyPixelWidth] as? Int, w)
        XCTAssertEqual(props0[kCGImagePropertyPixelHeight] as? Int, h)
        XCTAssertEqual(props1[kCGImagePropertyPixelWidth] as? Int, w)
        XCTAssertEqual(props1[kCGImagePropertyPixelHeight] as? Int, h)

        let containerProps = try XCTUnwrap(CGImageSourceCopyProperties(source, nil) as? [CFString: Any])
        let groups = containerProps[kCGImagePropertyGroups] as? [[CFString: Any]]
        let hasStereoGroup = groups?.contains { group in
            (group[kCGImagePropertyGroupType] as? String) == (kCGImagePropertyGroupTypeStereoPair as String)
        } ?? false
        XCTAssertTrue(hasStereoGroup, "HEIC container must declare a StereoPair group (groups=\(String(describing: groups)))")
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

    func testNativeGuestCapturesSpatialHEICAndInvokesPhotoSaver() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let spy = SpyPhotoLibrarySaver()
        let guest = NativeDusklightGuest(width: 160, height: 90, device: device, photoSaver: spy)
        guest.applyRenderMode(.stereoWindow, stereoDepth: 0.525, convergenceDistance: 150.0)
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
    }

    func testNativeGuestCaptures2DPNGInMonoMode() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let spy = SpyPhotoLibrarySaver()
        let guest = NativeDusklightGuest(width: 160, height: 90, device: device, photoSaver: spy)
        guest.applyRenderMode(.window2D, stereoDepth: 0.525, convergenceDistance: 150.0)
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
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest)
        var shutterPlays = 0
        model.playShutterSound = { shutterPlays += 1 }

        // 2D Photos success
        model.takeScreenshot()
        XCTAssertEqual(shutterPlays, 1)
        XCTAssertEqual(model.statusToast, "Screenshot saved to Photos")

        // 3D Spatial Photos success
        model.toggleStereo()
        model.takeScreenshot()
        XCTAssertEqual(shutterPlays, 2)
        XCTAssertEqual(model.statusToast, "Spatial Photo saved to Photos")

        // Fallback to Files must NOT claim saved to Photos
        let fallbackURL = URL(fileURLWithPath: "/tmp/dusklight-spatial.heic")
        guest.nextScreenshotResult = .savedToFiles(spatial: true, url: fallbackURL, reason: "Photos access denied")
        model.takeScreenshot()
        XCTAssertEqual(shutterPlays, 3)
        XCTAssertEqual(model.statusToast, "Spatial Photo saved to Files")

        // Failure must NEVER claim saved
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
