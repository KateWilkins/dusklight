import AudioToolbox
import CoreGraphics
import Foundation
import ImageIO
import Metal
import Photos
import UniformTypeIdentifiers

/// Outcome of a screenshot or Spatial Photo capture attempt.
public enum ScreenshotResult: Equatable, Sendable {
    case savedToPhotos(spatial: Bool)
    case savedToFiles(spatial: Bool, url: URL, reason: String)
    case failed(String)

    public var isSuccess: Bool {
        switch self {
        case .savedToPhotos, .savedToFiles:
            return true
        case .failed:
            return false
        }
    }

    public var toastMessage: String {
        switch self {
        case .savedToPhotos(let spatial):
            return spatial ? "Spatial Photo saved to Photos" : "Screenshot saved to Photos"
        case .savedToFiles(let spatial, _, _):
            return spatial ? "Spatial Photo saved to Files" : "Screenshot saved to Files"
        case .failed(let reason):
            return reason.isEmpty ? "Screenshot not saved" : "Screenshot not saved: \(reason)"
        }
    }
}

/// Encodes left/right eye Metal buffers into Apple Spatial Photo HEIC or 2D PNG data.
public enum SpatialPhotoEncoder {
    /// Converts raw RGBA16Float pixel bytes (in sRGB [0, 1] range) to an opaque sRGB CGImage.
    public static func cgImageFromRGBA16Float(
        _ baseAddress: UnsafeRawPointer,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> CGImage? {
        guard width > 0, height > 0, bytesPerRow >= width * 8 else { return nil }

        let dstBytesPerRow = width * 4
        var rgba = Data(count: dstBytesPerRow * height)

        rgba.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for y in 0..<height {
                let srcRow = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float16.self)
                let dstRow = dstBase.advanced(by: y * dstBytesPerRow)
                for x in 0..<width {
                    let si = x * 4
                    let di = x * 4
                    dstRow[di + 0] = float16ToByte(srcRow[si + 0])
                    dstRow[di + 1] = float16ToByte(srcRow[si + 1])
                    dstRow[di + 2] = float16ToByte(srcRow[si + 2])
                    dstRow[di + 3] = 255
                }
            }
        }

        guard let provider = CGDataProvider(data: rgba as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        )
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: dstBytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    @inline(__always)
    private static func float16ToByte(_ v: Float16) -> UInt8 {
        let f = Float(v)
        if !f.isFinite || f <= 0.0 { return 0 }
        if f >= 1.0 { return 255 }
        return UInt8(f * 255.0 + 0.5)
    }

    /// Encodes a two-image Apple Spatial Photo HEIC with stereo-pair group and camera metadata
    /// ("Writing spatial photos": 64 mm baseline, ~55° horizontal FOV, zero disparity adjustment).
    public static func encodeSpatialHEIC(
        left: CGImage,
        right: CGImage,
        horizontalFOVDegrees: Double = 55.0,
        baselineMeters: Double = 0.064
    ) -> Data? {
        guard left.width > 0, left.height > 0,
              left.width == right.width, left.height == right.height else {
            return nil
        }

        let w = Double(left.width)
        let h = Double(left.height)
        let fovRad = horizontalFOVDegrees * Double.pi / 180.0
        let focalPx = (w * 0.5) / tan(fovRad * 0.5)
        let intrinsics: [Double] = [focalPx, 0, w * 0.5, 0, focalPx, h * 0.5, 0, 0, 1]
        let identityRotation: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]

        func imageProperties(isLeft: Bool, xMeters: Double) -> [CFString: Any] {
            [
                kCGImagePropertyGroups: [
                    kCGImagePropertyGroupIndex: 0,
                    kCGImagePropertyGroupType: kCGImagePropertyGroupTypeStereoPair,
                    (isLeft ? kCGImagePropertyGroupImageIsLeftImage : kCGImagePropertyGroupImageIsRightImage): true,
                    kCGImagePropertyGroupImageDisparityAdjustment: 0,
                ] as [CFString: Any],
                kCGImagePropertyHEIFDictionary: [
                    kIIOMetadata_CameraExtrinsicsKey: [
                        kIIOCameraExtrinsics_Position: [xMeters, 0.0, 0.0],
                        kIIOCameraExtrinsics_Rotation: identityRotation,
                    ] as [CFString: Any],
                    kIIOMetadata_CameraModelKey: [
                        kIIOCameraModel_ModelType: kIIOCameraModelType_SimplifiedPinhole,
                        kIIOCameraModel_Intrinsics: intrinsics,
                    ] as [CFString: Any],
                ] as [CFString: Any],
                kCGImagePropertyHasAlpha: false,
            ]
        }

        let data = NSMutableData()
        let destProps: [CFString: Any] = [kCGImagePropertyPrimaryImage: 0]
        guard let dest = CGImageDestinationCreateWithData(
            data,
            UTType.heic.identifier as CFString,
            2,
            destProps as CFDictionary
        ) else {
            return nil
        }

        CGImageDestinationAddImage(dest, left, imageProperties(isLeft: true, xMeters: 0.0) as CFDictionary)
        CGImageDestinationAddImage(dest, right, imageProperties(isLeft: false, xMeters: baselineMeters) as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return data as Data
    }

    /// Encodes a single 2D PNG screenshot.
    public static func encodePNG(image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return data as Data
    }
}

/// Abstraction over PhotoKit saving so unit tests can verify Photos success, fallback, and error paths
/// without prompting TCC on the simulator.
public protocol PhotoLibrarySaving: Sendable {
    func save(
        data: Data,
        uti: UTType,
        spatial: Bool,
        fallbackDirectory: URL,
        completion: @escaping @Sendable (ScreenshotResult) -> Void
    )
}

/// Production saver: saves to the user's Photos library (add-only authorization), falling back to
/// Documents/Screenshots/ only if Photos permission is denied, missing plist key, or import fails.
public struct SystemPhotoLibrarySaver: PhotoLibrarySaving {
    public init() {}

    public func save(
        data: Data,
        uti: UTType,
        spatial: Bool,
        fallbackDirectory: URL,
        completion: @escaping @Sendable (ScreenshotResult) -> Void
    ) {
        let fallback: @Sendable (String) -> Void = { reason in
            let result = Self.writeFallbackFile(
                data: data,
                uti: uti,
                spatial: spatial,
                directory: fallbackDirectory,
                reason: reason
            )
            completion(result)
        }

        // Guard against TCC SIGABRT if a custom host bundle omits NSPhotoLibraryAddUsageDescription.
        guard Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") != nil else {
            NSLog("[DusklightScreenshot] NSPhotoLibraryAddUsageDescription missing from Info.plist; saving to Files")
            fallback("Photos permission key missing")
            return
        }

        let commit: @Sendable (PHAuthorizationStatus) -> Void = { status in
            guard status == .authorized || status == .limited else {
                NSLog("[DusklightScreenshot] Photos add-only permission not granted (status=%ld); saving to Files", status.rawValue)
                fallback("Photos access denied")
                return
            }

            PHPhotoLibrary.shared().performChanges {
                let options = PHAssetResourceCreationOptions()
                options.uniformTypeIdentifier = uti.identifier
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: options)
            } completionHandler: { success, error in
                if success {
                    NSLog("[DusklightScreenshot] Saved %@ to Photos (%lu bytes)", spatial ? "Spatial Photo" : "2D Screenshot", UInt(data.count))
                    completion(.savedToPhotos(spatial: spatial))
                } else {
                    let msg = error?.localizedDescription ?? "Photos import failed"
                    NSLog("[DusklightScreenshot] Photos save failed: %@; falling back to Files", msg)
                    fallback(msg)
                }
            }
        }

        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .addOnly, handler: commit)
        } else {
            commit(status)
        }
    }

    public static func writeFallbackFile(
        data: Data,
        uti: UTType,
        spatial: Bool,
        directory: URL,
        reason: String
    ) -> ScreenshotResult {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd_HH.mm.ss"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            let ext = uti == .heic ? "heic" : "png"
            let prefix = spatial ? "dusklight-spatial" : "dusklight"
            let unique = UUID().uuidString.prefix(6)
            let url = directory.appendingPathComponent("\(prefix)_\(formatter.string(from: Date()))_\(unique).\(ext)")
            try data.write(to: url, options: .atomic)
            NSLog("[DusklightScreenshot] Saved fallback file (%@): %@", reason, url.path)
            return .savedToFiles(spatial: spatial, url: url, reason: reason)
        } catch {
            NSLog("[DusklightScreenshot] Fallback file write failed (%@): %@", reason, error.localizedDescription)
            return .failed(error.localizedDescription)
        }
    }
}

/// Plays the standard visionOS camera shutter sound (system sound ID 1108).
public func playVisionShutterSound() {
    AudioServicesPlaySystemSound(1108)
}
