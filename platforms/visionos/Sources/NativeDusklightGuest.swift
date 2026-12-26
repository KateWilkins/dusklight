import Foundation
import Metal
import QuartzCore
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
    private let renderLock = NSLock()
    public var bridgeHandle: DuskVisionBridgeRef? { bridge }
    private let documentsURL: URL

    public init(width: UInt32 = 1280, height: UInt32 = 720, device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        self.device = device
        self.documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        _ = documentsURL.path.withCString { dusk_vision_bridge_ensure_mod_dirs($0) }

        if let dev = device {
            let ptr = Unmanaged.passUnretained(dev).toOpaque()
            self.bridge = dusk_vision_bridge_create(ptr, width, height)
        } else {
            self.bridge = nil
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
        screenshotCount += 1
        guard let bridge else { return }
        let stamp = Int(Date().timeIntervalSince1970)
        let name = spatial ? "dusklight-stereo-\(stamp).png" : "dusklight-\(stamp).png"
        let outURL = documentsURL.appendingPathComponent("Screenshots").appendingPathComponent(name)
        _ = outURL.path.withCString { dusk_vision_bridge_save_screenshot(bridge, $0, spatial) }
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
        // Persist enabled mod IDs so Dusklight's mod loader / texture_replacements stays in sync.
        let enabledIDs = mods.filter(\.enabled).map(\.id)
        let manifestURL = documentsURL.appendingPathComponent("mods").appendingPathComponent("enabled_mods.json")
        if let data = try? JSONEncoder().encode(enabledIDs) {
            try? data.write(to: manifestURL, options: .atomic)
        }
    }

    public func setDiscPath(_ url: URL?) {
        guard let bridge else { return }
        if let path = url?.path {
            path.withCString { dusk_vision_bridge_set_disc_path(bridge, $0) }
        } else {
            dusk_vision_bridge_set_disc_path(bridge, nil)
        }
    }

    public func requestQuit() {
        quitCount += 1
        if let bridge { dusk_vision_bridge_set_paused(bridge, true) }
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
