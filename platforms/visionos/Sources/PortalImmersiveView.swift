import ARKit
import CompositorServices
import Metal
import simd
import SwiftUI
import os

private let portalLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.twilitrealm.dusk.vision", category: "Immersive")

private func fmt(_ v: SIMD3<Float>) -> String {
    String(format: "(%.3f, %.3f, %.3f)", v.x, v.y, v.z)
}

/// Manages room-locking the 3D Portal in front of the user's gaze.
/// On real Vision Pro hardware (`worldTrackingSupported == true`), never permanently locks
/// to the fallback origin before a live `DeviceAnchor` arrives.
struct PortalPlacementLock {
    private(set) var lockedPlacement: simd_float4x4?

    static var fallbackHeadPose: simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4<Float>(0, 1.40, 0, 1)
        return m
    }

    private static func isIdentity(_ m: simd_float4x4) -> Bool {
        m.columns.0 == matrix_identity_float4x4.columns.0 &&
        m.columns.1 == matrix_identity_float4x4.columns.1 &&
        m.columns.2 == matrix_identity_float4x4.columns.2 &&
        m.columns.3 == matrix_identity_float4x4.columns.3
    }

    mutating func reset() {
        lockedPlacement = nil
    }

    mutating func resolve(
        deviceTransform: simd_float4x4?,
        isTracked: Bool = true,
        worldTrackingSupported: Bool,
        distance: Float = PortalShellRenderer.portalSpawnDistance,
        verticalDrop: Float = PortalShellRenderer.portalVerticalDrop
    ) -> (headPose: simd_float4x4, portalPlacement: simd_float4x4) {
        // On real Vision Pro hardware, WorldTrackingProvider can return a DeviceAnchor before
        // tracking converges with isTracked == false and an identity (floor-origin y=0) transform.
        // Never lock onto an untracked or floor-origin identity anchor.
        let validLiveTransform: simd_float4x4?
        if let t = deviceTransform, isTracked, !(worldTrackingSupported && Self.isIdentity(t)) {
            validLiveTransform = t
        } else {
            validLiveTransform = nil
        }
        let headPose = validLiveTransform ?? Self.fallbackHeadPose
        if let locked = lockedPlacement {
            return (headPose, locked)
        }
        let placement = PortalProjectionMath.placementInFront(
            of: headPose,
            distance: distance,
            verticalDrop: verticalDrop
        )
        if validLiveTransform != nil || !worldTrackingSupported {
            lockedPlacement = placement
        }
        return (headPose, placement)
    }
}

/// Head-Tracked 3D Portal ImmersiveSpace using CompositorServices (Option A: Kooima off-axis projection).
/// Spawns a room-locked portal quad in front of where the user is looking on entry, transforms each eye's
/// live room-space position into portal-local coordinates, computes Kooima off-axis eye parameters for
/// Twilight Princess, and composites the offscreen left/right eye textures onto the quad at 90 Hz.
struct PortalLayerConfiguration: CompositorLayerConfiguration {
    func makeConfiguration(capabilities: LayerRenderer.Capabilities, configuration: inout LayerRenderer.Configuration) {
        configuration.colorFormat = .rgba16Float
        configuration.depthFormat = .depth32Float
        configuration.layout = capabilities.supportedLayouts(options: []).contains(.layered) ? .layered : .dedicated
        // The portal draws straight into the drawable without rasterization rate maps,
        // so render at a uniform rate instead of relying on foveated maps being attached.
        configuration.isFoveationEnabled = false
    }
}

final class PortalShellRenderer {
    // 1.28 m x 0.72 m floating 16:9 portal glass spawned 1.45 m in front of the user
    static let portalHalfWidth: Float = 0.64
    static let portalHalfHeight: Float = 0.36
    static let portalSpawnDistance: Float = 1.45
    static let portalVerticalDrop: Float = 0.0

    struct Pipelines {
        let layered: MTLRenderPipelineState
        let dedicated: MTLRenderPipelineState
        let depthState: MTLDepthStencilState
        let usesVertexAmplification: Bool
    }

    static let portalShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct PortalUniforms {
        float4x4 viewProj0;
        float4x4 viewProj1;
        float4x4 portalModel;
        float4 portalHalfSizeAndEye;
    };

    struct VOut {
        float4 position [[position]];
        float2 uv [[user(uv)]];
        uint eye [[user(eye)]] [[flat]];
    };

    struct VOutLayered {
        float4 position [[position]];
        float2 uv [[user(uv)]];
        uint eye [[user(eye)]] [[flat]];
        uint layer [[render_target_array_index]];
        uint viewport [[viewport_array_index]];
    };

    struct FIn {
        float2 uv [[user(uv)]];
        uint eye [[user(eye)]] [[flat]];
    };

    constant float2 kQuadPos[6] = {
        float2(-1, -1), float2( 1, -1), float2( 1,  1),
        float2(-1, -1), float2( 1,  1), float2(-1,  1)
    };
    constant float2 kQuadUV[6] = {
        float2(0, 1), float2(1, 1), float2(1, 0),
        float2(0, 1), float2(1, 0), float2(0, 0)
    };

    vertex VOut portal_vs_layered_amp(uint vid [[vertex_id]],
                                      ushort ampId [[amplification_id]],
                                      constant PortalUniforms& u [[buffer(0)]]) {
        VOut out;
        float2 q = kQuadPos[vid];
        float hw = u.portalHalfSizeAndEye.x;
        float hh = u.portalHalfSizeAndEye.y;
        float4 localPos = float4(q.x * hw, q.y * hh, 0.0, 1.0);
        float4 worldPos = u.portalModel * localPos;
        float4x4 vp = (ampId == 0) ? u.viewProj0 : u.viewProj1;
        out.position = vp * worldPos;
        out.uv = kQuadUV[vid];
        out.eye = uint(ampId);
        return out;
    }

    vertex VOutLayered portal_vs_layered_inst(uint vid [[vertex_id]],
                                              uint iid [[instance_id]],
                                              constant PortalUniforms& u [[buffer(0)]]) {
        VOutLayered out;
        float2 q = kQuadPos[vid];
        float hw = u.portalHalfSizeAndEye.x;
        float hh = u.portalHalfSizeAndEye.y;
        float4 localPos = float4(q.x * hw, q.y * hh, 0.0, 1.0);
        float4 worldPos = u.portalModel * localPos;
        float4x4 vp = (iid == 0) ? u.viewProj0 : u.viewProj1;
        out.position = vp * worldPos;
        out.uv = kQuadUV[vid];
        out.eye = iid;
        out.layer = iid;
        out.viewport = iid;
        return out;
    }

    vertex VOut portal_vs_dedicated(uint vid [[vertex_id]],
                                    constant PortalUniforms& u [[buffer(0)]]) {
        VOut out;
        float2 q = kQuadPos[vid];
        float hw = u.portalHalfSizeAndEye.x;
        float hh = u.portalHalfSizeAndEye.y;
        uint eye = uint(u.portalHalfSizeAndEye.z);
        float4 localPos = float4(q.x * hw, q.y * hh, 0.0, 1.0);
        float4 worldPos = u.portalModel * localPos;
        float4x4 vp = (eye == 0) ? u.viewProj0 : u.viewProj1;
        out.position = vp * worldPos;
        out.uv = kQuadUV[vid];
        out.eye = eye;
        return out;
    }

    fragment float4 portal_fs(FIn in [[stage_in]],
                              texture2d<float> leftTex [[texture(0)]],
                              texture2d<float> rightTex [[texture(1)]]) {
        constexpr sampler s(mag_filter::linear, min_filter::linear);
        float4 col = (in.eye == 0) ? leftTex.sample(s, in.uv) : rightTex.sample(s, in.uv);
        return float4(col.rgb, 1.0);
    }
    """

    static func makePipelines(device: MTLDevice) throws -> Pipelines {
        let lib = try device.makeLibrary(source: portalShaderSource, options: nil)
        guard let fs = lib.makeFunction(name: "portal_fs"),
              let vsDed = lib.makeFunction(name: "portal_vs_dedicated") else {
            throw NSError(domain: "DusklightPortal", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing portal Metal shader entry points"
            ])
        }

        // CompositorServices uses reversed-Z depth [+1 near, 0 far].
        let dsd = MTLDepthStencilDescriptor()
        dsd.depthCompareFunction = .greaterEqual
        dsd.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: dsd) else {
            throw NSError(domain: "DusklightPortal", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Failed to create portal depth stencil state"
            ])
        }

        let useAmp = device.supportsVertexAmplificationCount(2)
        let pLayered = MTLRenderPipelineDescriptor()
        pLayered.vertexFunction = lib.makeFunction(name: useAmp ? "portal_vs_layered_amp" : "portal_vs_layered_inst")
        pLayered.fragmentFunction = fs
        pLayered.colorAttachments[0].pixelFormat = .rgba16Float
        pLayered.depthAttachmentPixelFormat = .depth32Float
        if useAmp {
            pLayered.maxVertexAmplificationCount = 2
        } else {
            pLayered.inputPrimitiveTopology = .triangle
        }
        let layeredPSO = try device.makeRenderPipelineState(descriptor: pLayered)

        let pDed = MTLRenderPipelineDescriptor()
        pDed.vertexFunction = vsDed
        pDed.fragmentFunction = fs
        pDed.colorAttachments[0].pixelFormat = .rgba16Float
        pDed.depthAttachmentPixelFormat = .depth32Float
        let dedicatedPSO = try device.makeRenderPipelineState(descriptor: pDed)

        return Pipelines(
            layered: layeredPSO,
            dedicated: dedicatedPSO,
            depthState: depthState,
            usesVertexAmplification: useAmp
        )
    }

    private let layerRenderer: LayerRenderer
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let model: PlayerModel

    private let arSession = ARKitSession()
    private let worldTracking = WorldTrackingProvider()

    private var pipelines: Pipelines?
    private var pipelineError: String?

    // Room-locked portal transform; captured on first live tracked DeviceAnchor (or simulator fallback).
    private var placementLock = PortalPlacementLock()
    private var lastRecenterToken: Int = 0
    private var reportedIpd = false
    private var lastFpsPublish: CFTimeInterval = 0
    private var lastPublishedFps: Int = -1
    private var lastPublishedStatus: String?

    // Diagnostics
    private var loggedFirstFrame = false
    private var loggedAnchorState: Bool?
    private var loggedNoPipeline = false
    private var loggedNoTexture = false
    private var frameCounter = 0
    /// Opaque fallback bound when the engine has not produced an eye texture yet, so the
    /// portal glass (dark, with its glowing bezel) is still visible instead of nothing.
    private var fallbackTexture: MTLTexture?

    private struct PortalUniforms {
        var viewProj0: simd_float4x4
        var viewProj1: simd_float4x4
        var portalModel: simd_float4x4
        var portalHalfSizeAndEye: SIMD4<Float> // x = halfWidth, y = halfHeight, z = eyeIndex (dedicated), w = time
    }

    init(layerRenderer: LayerRenderer, model: PlayerModel) {
        self.layerRenderer = layerRenderer
        self.device = layerRenderer.device
        self.commandQueue = device.makeCommandQueue()!
        self.model = model
        self.lastRecenterToken = model.portalRecenterToken
        setupPipelines()
    }

    func start() {
        portalLog.info("Portal renderer start; world tracking supported = \(WorldTrackingProvider.isSupported)")
        let m = model
        Task { @MainActor in
            m.portalRendererActive = true
        }
        if let pipelineError {
            publishStatus("Pipeline error: \(pipelineError)")
        } else {
            publishStatus("Starting portal renderer…")
        }
        Task { [arSession, worldTracking] in
            guard WorldTrackingProvider.isSupported else {
                portalLog.info("WorldTrackingProvider unsupported (simulator?): using seated fallback head pose")
                return
            }
            do {
                try await arSession.run([worldTracking])
                portalLog.info("ARKitSession.run(worldTracking) succeeded")
            } catch {
                portalLog.error("ARKitSession.run(worldTracking) failed: \(String(describing: error), privacy: .public)")
            }
        }
        makeFallbackTexture()
        let thread = Thread { [self] in
            self.renderLoop()
        }
        thread.name = "dusklight.portal.render"
        thread.start()
    }

    private func publishStatus(_ status: String?) {
        guard status != lastPublishedStatus else { return }
        lastPublishedStatus = status
        let m = model
        Task { @MainActor in
            m.portalRenderStatus = status
        }
    }

    private func setupPipelines() {
        do {
            let built = try Self.makePipelines(device: device)
            pipelines = built
            pipelineError = nil
            portalLog.info("Portal pipelines compiled (vertexAmplification=\(built.usesVertexAmplification))")
        } catch {
            pipelineError = error.localizedDescription
            portalLog.error("Portal pipeline setup failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func makeFallbackTexture() {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return }
        var px: [UInt16] = [0x2C00, 0x3000, 0x3400, 0x3C00] // ~dark blue, alpha 1 (half floats)
        t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &px, bytesPerRow: 8)
        fallbackTexture = t
    }

    private func renderLoop() {
        defer {
            arSession.stop()
            publishStatus(nil)
            (model.guest as? NativeDusklightGuest)?.clearPortalEyeParams()
            let m = model
            Task { @MainActor in
                m.portalRendererActive = false
            }
        }
        while true {
            switch layerRenderer.state {
            case .paused:
                layerRenderer.waitUntilRunning()
            case .running:
                autoreleasepool { renderFrame() }
            case .invalidated:
                portalLog.info("Portal layer invalidated after \(self.frameCounter) frames")
                return
            @unknown default:
                portalLog.info("Portal layer unknown state after \(self.frameCounter) frames")
                return
            }
        }
    }

    private func renderFrame() {
        guard let frame = layerRenderer.queryNextFrame() else { return }
        frame.startUpdate()
        frame.endUpdate()

        guard let timing = frame.predictTiming() else { return }
        LayerRenderer.Clock().wait(until: timing.optimalInputTime)

        guard layerRenderer.state == .running else { return }
        // Per CompositorServices frame.h: if queryDrawables() is empty, the frame has been
        // cancelled (e.g. ImmersiveSpace dismissed) and must be discarded without calling
        // startSubmission()/endSubmission() — calling endSubmission() on a cancelled frame
        // aborts with BUG IN CLIENT.
        let drawables = frame.queryDrawables()
        guard let drawable = drawables.first,
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return
        }
        frame.startSubmission()

        // Check if the user tapped "Recenter Portal".
        let recenterToken = model.portalRecenterToken
        if recenterToken != lastRecenterToken {
            lastRecenterToken = recenterToken
            placementLock.reset()
            portalLog.info("Portal recentered by user (token=\(recenterToken))")
        }

        // Query live headset pose (or seated fallback in simulator)
        let presentationTime = LayerRenderer.Clock.Instant.epoch.duration(to: timing.presentationTime).timeInterval
        let deviceAnchor: DeviceAnchor? = (worldTracking.state == .running)
            ? worldTracking.queryDeviceAnchor(atTimestamp: presentationTime)
            : nil
        let isTracked = deviceAnchor?.isTracked ?? false
        drawable.deviceAnchor = isTracked ? deviceAnchor : nil
        frameCounter += 1
        if loggedAnchorState != isTracked {
            loggedAnchorState = isTracked
            portalLog.info("Portal deviceAnchor tracked=\(isTracked) (anchor=\(deviceAnchor != nil ? "non-nil" : "nil", privacy: .public)) at frame \(self.frameCounter); worldTracking.state = \(String(describing: self.worldTracking.state), privacy: .public)")
        }

        let resolved = placementLock.resolve(
            deviceTransform: deviceAnchor?.originFromAnchorTransform,
            isTracked: isTracked,
            worldTrackingSupported: WorldTrackingProvider.isSupported
        )
        let headFromWorld = resolved.headPose
        let targetDistance = Float(min(max(model.portalDistanceMeters, 0.8), 3.0))
        let heightOffset = Float(min(max(model.portalHeightOffsetMeters, -0.8), 0.8))
        let portalPlacement = PortalProjectionMath.applyingOffsets(
            to: resolved.portalPlacement,
            baseDistance: Self.portalSpawnDistance,
            targetDistance: targetDistance,
            heightOffset: heightOffset
        )

        // The portal's per-eye views carry the headset's real eye separation; cache it once
        // per run so 3D Window uses the same IPD without needing its own probe.
        if !reportedIpd && drawable.views.count >= 2 {
            let a = drawable.views[0].transform.columns.3
            let b = drawable.views[1].transform.columns.3
            let ipd = Double(simd_distance(SIMD3<Float>(a.x, a.y, a.z), SIMD3<Float>(b.x, b.y, b.z)))
            if ipd.isFinite && ipd > 0.02 && ipd < 0.2 {
                reportedIpd = true
                let m = model
                Task { @MainActor in
                    if !m.hasMeasuredIpd {
                        m.applyMeasuredIpd(ipd)
                    }
                }
            }
        }

        // Compute per-eye Kooima off-axis portal parameters & render Left/Right eyes in NativeDusklightGuest
        let viewCount = min(drawable.views.count, 2)
        var viewProj: [simd_float4x4] = [matrix_identity_float4x4, matrix_identity_float4x4]
        let nativeGuest = model.guest as? NativeDusklightGuest
        let worldScale = Float(model.portalWorldScale)
        let glassDepthUnits = Float(min(max(model.portalGlassDepthUnits, 80.0), 500.0))
        // Live Portal Size slider: width in metres -> half extents, 16:9.
        let halfW = Float(max(0.4, min(model.portalWidthMeters * 0.5, 1.5)))
        let halfH = halfW * (9.0 / 16.0)
        var kooimaEyes: [PortalProjectionMath.KooimaPortalEye] = []
        kooimaEyes.reserveCapacity(viewCount)

        for i in 0..<viewCount {
            let view = drawable.views[i]
            let eyeWorldTransform = headFromWorld * view.transform
            let proj = drawable.computeProjection(viewIndex: i)
            let invView = eyeWorldTransform.inverse
            viewProj[i] = proj * invView

            let kooima = PortalProjectionMath.kooimaPortalEye(
                deviceTransform: headFromWorld,
                eyeLocal: view.transform,
                portalPlacement: portalPlacement,
                portalHalfWidthMeters: halfW,
                portalHalfHeightMeters: halfH,
                neutralDistanceMeters: targetDistance,
                glassDepthUnits: glassDepthUnits,
                worldScale: worldScale,
                mode: model.portalWorldScaleMode
            )
            kooimaEyes.append(kooima)
        }
        // TEMP: Squash mode scales the world in the engine (and the no-disc placeholder scene).
        let squashMode = model.portalWorldScaleMode == .squash
        nativeGuest?.setPortalSquash(
            enabled: squashMode,
            scale: squashMode ? (kooimaEyes.first?.squashScale ?? 1) : 1
        )
        if kooimaEyes.count >= 2 {
            nativeGuest?.setPortalEyePair(left: kooimaEyes[0], right: kooimaEyes[1])
        } else if let only = kooimaEyes.first {
            nativeGuest?.setPortalEyePair(left: only, right: only)
        }

        nativeGuest?.renderFrame()

        if let nativeGuest {
            let now = CACurrentMediaTime()
            if now - lastFpsPublish >= 1.0 {
                lastFpsPublish = now
                let fps = nativeGuest.currentFps
                if Int(fps) != lastPublishedFps {
                    lastPublishedFps = Int(fps)
                    let m = model
                    Task { @MainActor in
                        m.fps = fps
                    }
                }
            }
        }

        if let h = nativeGuest?.bridgeHandle {
            dusk_vision_bridge_encode_consumer_wait(h, Unmanaged.passUnretained(commandBuffer).toOpaque())
        }
        var leftTex = nativeGuest?.eyeTexture(0)
        var rightTex = nativeGuest?.eyeTexture(1) ?? leftTex
        if leftTex == nil || rightTex == nil {
            if !loggedNoTexture {
                loggedNoTexture = true
                portalLog.error("Portal eye texture missing (bridge \(nativeGuest?.bridgeHandle != nil)); drawing fallback glass")
            }
            leftTex = leftTex ?? fallbackTexture
            rightTex = rightTex ?? leftTex
        }

        var uniforms = PortalUniforms(
            viewProj0: viewProj[0],
            viewProj1: viewCount > 1 ? viewProj[1] : viewProj[0],
            // portalPlacement stays a pure rigid transform (kooimaPortalEye inverts it in metres);
            // the quad itself is sized by portalHalfSizeAndEye in the vertex shader.
            portalModel: portalPlacement,
            portalHalfSizeAndEye: SIMD4<Float>(halfW, halfH, 0, Float(CACurrentMediaTime()))
        )

        let isLayered = drawable.colorTextures.count == 1 && viewCount > 1
        if !loggedFirstFrame {
            loggedFirstFrame = true
            let pp = portalPlacement.columns.3
            let hp = headFromWorld.columns.3
            let e0 = drawable.views.first.map { $0.transform.columns.3 } ?? SIMD4<Float>(0, 0, 0, 1)
            portalLog.info("""
            Portal first frame: layout=\(isLayered ? "layered" : "dedicated", privacy: .public) \
            colorTextures=\(drawable.colorTextures.count) depthTextures=\(drawable.depthTextures.count) \
            views=\(drawable.views.count) rateMaps=\(drawable.rasterizationRateMaps.count) \
            pipelines=\(self.pipelines != nil) amp=\(self.pipelines?.usesVertexAmplification ?? false) \
            eyeTextures=\(leftTex != nil)/\(rightTex != nil) anchor=\(deviceAnchor != nil) \
            head=\(fmt(SIMD3<Float>(hp.x, hp.y, hp.z)), privacy: .public) \
            portal=\(fmt(SIMD3<Float>(pp.x, pp.y, pp.z)), privacy: .public) \
            view0=\(fmt(SIMD3<Float>(e0.x, e0.y, e0.z)), privacy: .public)
            """)
        }

        if let pipelines, let leftTex, let rightTex {
            let layoutLabel = isLayered ? "Layered" : "Dedicated"
            let trackingLabel = deviceAnchor != nil ? "head-tracked" : (WorldTrackingProvider.isSupported ? "waiting for tracking" : "simulator")
            publishStatus("\(layoutLabel) · \(trackingLabel)")

            if isLayered {
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = drawable.colorTextures[0]
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                pass.depthAttachment.texture = drawable.depthTextures[0]
                pass.depthAttachment.loadAction = .clear
                pass.depthAttachment.storeAction = .store
                pass.depthAttachment.clearDepth = 0.0
                pass.renderTargetArrayLength = viewCount

                if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                    enc.setRenderPipelineState(pipelines.layered)
                    enc.setCullMode(.none)
                    enc.setDepthStencilState(pipelines.depthState)
                    let viewports = (0..<viewCount).map { drawable.views[$0].textureMap.viewport }
                    enc.setViewports(viewports)
                    enc.setVertexBytes(&uniforms, length: MemoryLayout<PortalUniforms>.stride, index: 0)
                    enc.setFragmentTexture(leftTex, index: 0)
                    enc.setFragmentTexture(rightTex, index: 1)
                    if pipelines.usesVertexAmplification {
                        var viewMappings = (0..<viewCount).map { i in
                            MTLVertexAmplificationViewMapping(
                                viewportArrayIndexOffset: UInt32(i),
                                renderTargetArrayIndexOffset: UInt32(drawable.views[i].textureMap.sliceIndex)
                            )
                        }
                        enc.setVertexAmplificationCount(viewCount, viewMappings: &viewMappings)
                        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
                    } else {
                        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: viewCount)
                    }
                    enc.endEncoding()
                }
            } else {
                for i in 0..<min(drawable.colorTextures.count, viewCount) {
                    uniforms.portalHalfSizeAndEye.z = Float(i)
                    let pass = MTLRenderPassDescriptor()
                    pass.colorAttachments[0].texture = drawable.colorTextures[i]
                    pass.colorAttachments[0].loadAction = .clear
                    pass.colorAttachments[0].storeAction = .store
                    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                    pass.depthAttachment.texture = drawable.depthTextures[i]
                    pass.depthAttachment.loadAction = .clear
                    pass.depthAttachment.storeAction = .store
                    pass.depthAttachment.clearDepth = 0.0

                    if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                        enc.setRenderPipelineState(pipelines.dedicated)
                        enc.setCullMode(.none)
                        enc.setDepthStencilState(pipelines.depthState)
                        enc.setViewport(drawable.views[i].textureMap.viewport)
                        enc.setVertexBytes(&uniforms, length: MemoryLayout<PortalUniforms>.stride, index: 0)
                        enc.setFragmentTexture(leftTex, index: 0)
                        enc.setFragmentTexture(rightTex, index: 1)
                        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
                        enc.endEncoding()
                    }
                }
            }
        } else if !loggedNoPipeline {
            loggedNoPipeline = true
            portalLog.error("Portal has no render pipeline; nothing will be drawn")
            publishStatus("Pipeline error: \(pipelineError ?? "unavailable")")
        }

        drawable.encodePresent(commandBuffer: commandBuffer)
        commandBuffer.commit()
        frame.endSubmission()
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        TimeInterval(components.seconds) + TimeInterval(components.attoseconds) * 1e-18
    }
}
