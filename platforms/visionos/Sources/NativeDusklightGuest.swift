import Foundation
import Metal
import QuartzCore
import UniformTypeIdentifiers
import simd

/// Live native C++/Metal guest connected to DusklightVisionBridge.
/// Renders separate Left and Right eye offscreen Metal textures and manages
/// Dusklight's ConfigPath-compatible disc, texture_replacements, and mods directories.
public final class NativeDusklightGuest: DusklightEngineGuest {
    public private(set) var pauseCount = 0
    public private(set) var resumeCount = 0
    public private(set) var screenshotCount = 0
    public private(set) var quitCount = 0

    public let device: MTLDevice?
    private let bridge: DuskVisionBridgeRef?
    private let captureQueue: MTLCommandQueue?
    private let photoSaver: PhotoLibrarySaving
    private let renderLock = NSLock()
    public var bridgeHandle: DuskVisionBridgeRef? { bridge }
    private let documentsURL: URL

    public init(
        width: UInt32 = 1280,
        height: UInt32 = 720,
        device: MTLDevice? = MTLCreateSystemDefaultDevice(),
        photoSaver: PhotoLibrarySaving = SystemPhotoLibrarySaver()
    ) {
        self.device = device
        self.photoSaver = photoSaver
        self.documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        _ = documentsURL.path.withCString { dusk_vision_bridge_ensure_mod_dirs($0) }

        if let dev = device {
            let ptr = Unmanaged.passUnretained(dev).toOpaque()
            self.bridge = dusk_vision_bridge_create(ptr, width, height)
            self.captureQueue = dev.makeCommandQueue()
        } else {
            self.bridge = nil
            self.captureQueue = nil
        }
    }

    deinit {
        if let bridge {
            dusk_vision_bridge_destroy(bridge)
        }
    }

    public var textureWidth: Int {
        guard let bridge else { return 0 }
        return Int(dusk_vision_bridge_get_width(bridge))
    }

    public var textureHeight: Int {
        guard let bridge else { return 0 }
        return Int(dusk_vision_bridge_get_height(bridge))
    }

    public var frameIndex: UInt64 {
        guard let bridge else { return 0 }
        return dusk_vision_bridge_get_frame_index(bridge)
    }

    public var currentFps: Double {
        guard let bridge else { return 60.0 }
        return dusk_vision_bridge_get_fps(bridge)
    }

    public func pause() {
        pauseCount += 1
        if let bridge { dusk_vision_bridge_set_paused(bridge, true) }
    }

    public func resume() {
        resumeCount += 1
        if let bridge { dusk_vision_bridge_set_paused(bridge, false) }
    }

    public func takeScreenshot(spatial: Bool) {
        takeScreenshot(spatial: spatial) { _ in }
    }

    public func takeScreenshot(spatial: Bool, completion: @escaping @Sendable (ScreenshotResult) -> Void) {
        screenshotCount += 1
        guard let bridge, let device, let captureQueue else {
            completion(.failed("Renderer unavailable"))
            return
        }

        // Synchronize with renderFrame() so Left and Right eye textures are always
        // captured from the exact same completed stereo frame pair.
        renderLock.lock()
        guard let leftTex = eyeTexture(0) else {
            renderLock.unlock()
            completion(.failed("Eye texture unavailable"))
            return
        }
        let rightTex: MTLTexture? = spatial ? eyeTexture(1) : nil
        if spatial {
            guard let r = rightTex, r.width == leftTex.width, r.height == leftTex.height else {
                renderLock.unlock()
                completion(.failed("Right eye texture unavailable"))
                return
            }
        }
        guard leftTex.pixelFormat == .rgba16Float, leftTex.width > 0, leftTex.height > 0 else {
            renderLock.unlock()
            completion(.failed("Unexpected eye texture format"))
            return
        }
        if let r = rightTex, r.pixelFormat != .rgba16Float {
            renderLock.unlock()
            completion(.failed("Unexpected right eye texture format"))
            return
        }

        let w = leftTex.width
        let h = leftTex.height
        let bytesPerRow = w * 8
        let byteCount = bytesPerRow * h

        guard let leftBuf = device.makeBuffer(length: byteCount, options: .storageModeShared) else {
            renderLock.unlock()
            completion(.failed("Could not allocate capture buffer"))
            return
        }
        let rightBuf: MTLBuffer?
        if spatial {
            guard let rb = device.makeBuffer(length: byteCount, options: .storageModeShared) else {
                renderLock.unlock()
                completion(.failed("Could not allocate stereo capture buffer"))
                return
            }
            rightBuf = rb
        } else {
            rightBuf = nil
        }

        guard let cmdBuf = captureQueue.makeCommandBuffer() else {
            renderLock.unlock()
            completion(.failed("Could not create Metal command buffer"))
            return
        }

        // Wait on the GPU until the latest bridge blit into eyeColor[0/1] finishes.
        // Must be encoded before any command encoder is created on this command buffer (Metal API rule).
        dusk_vision_bridge_encode_consumer_wait(bridge, Unmanaged.passUnretained(cmdBuf).toOpaque())

        guard let blit = cmdBuf.makeBlitCommandEncoder() else {
            renderLock.unlock()
            completion(.failed("Could not create Metal blit encoder"))
            return
        }

        let size = MTLSize(width: w, height: h, depth: 1)
        let origin = MTLOrigin(x: 0, y: 0, z: 0)
        blit.copy(
            from: leftTex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: origin, sourceSize: size,
            to: leftBuf, destinationOffset: 0, destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: byteCount
        )
        if let rTex = rightTex, let rBuf = rightBuf {
            blit.copy(
                from: rTex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: origin, sourceSize: size,
                to: rBuf, destinationOffset: 0, destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: byteCount
            )
        }
        blit.endEncoding()

        let saver = self.photoSaver
        let fallbackDir = self.documentsURL.appendingPathComponent("Screenshots")
        let keptTextures: [MTLTexture] = [leftTex] + (rightTex.map { [$0] } ?? [])

        cmdBuf.addCompletedHandler { completed in
            let status = completed.status
            let errorMessage = completed.error?.localizedDescription
            DispatchQueue.global(qos: .userInitiated).async {
                withExtendedLifetime(keptTextures) {}
                guard status == .completed else {
                    completion(.failed(errorMessage ?? "GPU capture failed"))
                    return
                }
                guard let leftImage = SpatialPhotoEncoder.cgImageFromRGBA16Float(
                    leftBuf.contents(), width: w, height: h, bytesPerRow: bytesPerRow
                ) else {
                    completion(.failed("Could not build left eye image"))
                    return
                }

                let encodedData: Data?
                let uti: UTType
                if spatial, let rBuf = rightBuf {
                    guard let rightImage = SpatialPhotoEncoder.cgImageFromRGBA16Float(
                        rBuf.contents(), width: w, height: h, bytesPerRow: bytesPerRow
                    ) else {
                        completion(.failed("Could not build right eye image"))
                        return
                    }
                    encodedData = SpatialPhotoEncoder.encodeSpatialHEIC(left: leftImage, right: rightImage)
                    uti = .heic
                } else {
                    encodedData = SpatialPhotoEncoder.encodePNG(image: leftImage)
                    uti = .png
                }

                guard let data = encodedData else {
                    completion(.failed(spatial ? "Spatial HEIC encoding failed" : "PNG encoding failed"))
                    return
                }

                saver.save(
                    data: data,
                    uti: uti,
                    spatial: spatial,
                    fallbackDirectory: fallbackDir,
                    completion: completion
                )
            }
        }
        cmdBuf.commit()
        renderLock.unlock()
    }

    public func applyRenderMode(_ mode: RenderMode, stereoDepth: Double, convergenceDistance: Double) {
        guard let bridge else { return }
        let rawMode: Int32
        switch mode {
        case .window2D: rawMode = Int32(DUSK_VISION_MODE_2D.rawValue)
        case .stereoWindow: rawMode = Int32(DUSK_VISION_MODE_STEREO_WINDOW.rawValue)
        case .immersivePortal: rawMode = Int32(DUSK_VISION_MODE_IMMERSIVE_PORTAL.rawValue)
        }
        dusk_vision_bridge_set_render_mode(bridge, rawMode)
        dusk_vision_bridge_set_stereo_params(bridge, Float(stereoDepth), Float(convergenceDistance))
        if mode != .immersivePortal {
            dusk_vision_bridge_clear_portal_eye_params(bridge)
        }
    }

    public func applyFaceButtonLayout(_ layout: FaceButtonLayout) {
        dusk_vision_bridge_set_face_button_layout(Int32(layout.rawValue))
    }

    public func applyMods(_ mods: [ModEntry]) {
        // Dusklight's native ModLoader automatically loads installed mods from Documents/mods/
        // on launch; there is no separate enabled_mods.json manifest.
        _ = mods
    }

    public func setDiscPath(_ url: URL?) {
        guard let bridge else { return }
        if let path = url?.path {
            path.withCString { dusk_vision_bridge_set_disc_path(bridge, $0) }
        } else {
            dusk_vision_bridge_set_disc_path(bridge, nil)
        }
    }

    public var isStopRequested: Bool {
        guard let bridge else { return false }
        return dusk_vision_bridge_is_stop_requested(bridge)
    }

    public func requestQuit() {
        quitCount += 1
        if let bridge { dusk_vision_bridge_request_stop(bridge) }
    }

    public func setPortalEyeParams(eye: Int, params: PortalProjectionMath.KooimaPortalEye) {
        guard let bridge else { return }
        dusk_vision_bridge_set_portal_eye_params(
            bridge,
            Int32(eye),
            params.ex,
            params.ey,
            params.ez,
            params.halfWidth,
            params.halfHeight,
            params.refDistance
        )
    }

    public func setPortalEyePair(
        left: PortalProjectionMath.KooimaPortalEye,
        right: PortalProjectionMath.KooimaPortalEye
    ) {
        guard let bridge else { return }
        dusk_vision_bridge_set_portal_eye_pair(
            bridge,
            left.ex, left.ey, left.ez, left.halfWidth, left.halfHeight, left.refDistance,
            right.ex, right.ey, right.ez, right.halfWidth, right.halfHeight, right.refDistance
        )
    }

    public func clearPortalEyeParams() {
        guard let bridge else { return }
        dusk_vision_bridge_clear_portal_eye_params(bridge)
    }

    @discardableResult
    public func renderFrame(timeSeconds: Double = CACurrentMediaTime()) -> Bool {
        guard let bridge else { return false }
        renderLock.lock()
        defer { renderLock.unlock() }
        return dusk_vision_bridge_render_frame(bridge, timeSeconds)
    }

    public func eyeTexture(_ eye: Int) -> MTLTexture? {
        guard let bridge, let raw = dusk_vision_bridge_get_eye_texture(bridge, Int32(eye)) else { return nil }
        return Unmanaged<MTLTexture>.fromOpaque(raw).takeUnretainedValue()
    }

    public func measureStereoDisparityL1() -> Float {
        guard let bridge else { return 0 }
        return dusk_vision_bridge_compare_eyes_l1(bridge)
    }
}
