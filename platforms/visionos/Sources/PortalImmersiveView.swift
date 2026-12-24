import ARKit
import CompositorServices
import Metal
import simd
import SwiftUI

/// Head-Tracked 3D Portal ImmersiveSpace using CompositorServices (Option A: Kooima off-axis projection).
/// Spawns a room-locked portal quad in front of where the user is looking on entry, transforms each eye's
/// live room-space position into portal-local coordinates, computes Kooima off-axis eye parameters for
/// Twilight Princess, and composites the offscreen left/right eye textures onto the quad at 90 Hz.
struct PortalLayerConfiguration: CompositorLayerConfiguration {
    func makeConfiguration(capabilities: LayerRenderer.Capabilities, configuration: inout LayerRenderer.Configuration) {
        configuration.colorFormat = .rgba16Float
        configuration.depthFormat = .depth32Float
        configuration.layout = capabilities.supportedLayouts(options: []).contains(.layered) ? .layered : .dedicated
    }
}

final class PortalShellRenderer {
    // 1.28 m x 0.72 m floating 16:9 portal glass spawned 1.45 m in front of the user
    static let portalHalfWidth: Float = 0.64
    static let portalHalfHeight: Float = 0.36
    static let portalSpawnDistance: Float = 1.45
    static let portalVerticalDrop: Float = 0.06

    private let layerRenderer: LayerRenderer
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let model: PlayerModel

    private let arSession = ARKitSession()
    private let worldTracking = WorldTrackingProvider()

    private var pipelineLayered: MTLRenderPipelineState?
    private var pipelineDedicated: MTLRenderPipelineState?
    private var depthState: MTLDepthStencilState?

    // Room-locked portal transform; captured on first live DeviceAnchor (or simulator fallback).
    private var lockedPortalPlacement: simd_float4x4?
    private var framesWithoutAnchor: Int = 0
    private var reportedIpd = false
    private var lastFpsPublish: CFTimeInterval = 0
    private var lastPublishedFps: Int = -1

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
        setupPipelines()
    }

    func start() {
        Task {
            if WorldTrackingProvider.isSupported {
                try? await arSession.run([worldTracking])
            }
        }
        let thread = Thread { [self] in
            self.renderLoop()
        }
        thread.name = "dusklight.portal.render"
        thread.start()
    }

    private func setupPipelines() {
        let shaderSrc = """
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
            float2 uv;
            uint eye [[flat]];
        };

        struct VOutLayered {
            float4 position [[position]];
            float2 uv;
            uint eye [[flat]];
            uint layer [[render_target_array_index]];
            uint viewport [[viewport_array_index]];
        };

        constant float2 kQuadPos[6] = {
            float2(-1, -1), float2( 1, -1), float2( 1,  1),
            float2(-1, -1), float2( 1,  1), float2(-1,  1)
        };
        constant float2 kQuadUV[6] = {
            float2(0, 1), float2(1, 1), float2(1, 0),
            float2(0, 1), float2(1, 0), float2(0, 0)
        };

        vertex VOutLayered portal_vs_layered(uint vid [[vertex_id]],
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

        fragment float4 portal_fs(float2 uv [[stage_in]],
                                  uint eye [[flat]],
                                  texture2d<float> leftTex [[texture(0)]],
                                  texture2d<float> rightTex [[texture(1)]]) {
            constexpr sampler s(mag_filter::linear, min_filter::linear);
            float edgeX = min(uv.x, 1.0 - uv.x);
            float edgeY = min(uv.y, 1.0 - uv.y);
            float border = min(edgeX * 1.777, edgeY);
            if (border < 0.012) {
                // Glowing twilight portal glass bezel
                return float4(0.18, 0.85, 0.82, 0.95);
            }
            float4 col = (eye == 0) ? leftTex.sample(s, uv) : rightTex.sample(s, uv);
            return float4(col.rgb, 1.0);
        }
        """

        guard let lib = try? device.makeLibrary(source: shaderSrc, options: nil) else { return }

        // CompositorServices uses reversed-Z depth [+1 near, 0 far].
        let dsd = MTLDepthStencilDescriptor()
        dsd.depthCompareFunction = .greaterEqual
        dsd.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: dsd)

        let pLayered = MTLRenderPipelineDescriptor()
        pLayered.vertexFunction = lib.makeFunction(name: "portal_vs_layered")
        pLayered.fragmentFunction = lib.makeFunction(name: "portal_fs")
        pLayered.colorAttachments[0].pixelFormat = .rgba16Float
        pLayered.depthAttachmentPixelFormat = .depth32Float
        pLayered.inputPrimitiveTopology = .triangle
        pipelineLayered = try? device.makeRenderPipelineState(descriptor: pLayered)

        let pDed = MTLRenderPipelineDescriptor()
        pDed.vertexFunction = lib.makeFunction(name: "portal_vs_dedicated")
        pDed.fragmentFunction = lib.makeFunction(name: "portal_fs")
        pDed.colorAttachments[0].pixelFormat = .rgba16Float
        pDed.depthAttachmentPixelFormat = .depth32Float
        pipelineDedicated = try? device.makeRenderPipelineState(descriptor: pDed)
    }

    private func renderLoop() {
        while true {
            switch layerRenderer.state {
            case .paused:
                layerRenderer.waitUntilRunning()
            case .running:
                autoreleasepool { renderFrame() }
            case .invalidated:
                (model.guest as? NativeDusklightGuest)?.clearPortalEyeParams()
                return
            @unknown default:
                (model.guest as? NativeDusklightGuest)?.clearPortalEyeParams()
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

        frame.startSubmission()
        guard let drawable = frame.queryDrawable(),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            frame.endSubmission()
            return
        }

        // Query live headset pose (or seated fallback in simulator)
        let presentationTime = LayerRenderer.Clock.Instant.epoch.duration(to: timing.presentationTime).timeInterval
        let deviceAnchor: DeviceAnchor? = (worldTracking.state == .running)
            ? worldTracking.queryDeviceAnchor(atTimestamp: presentationTime)
            : nil
        drawable.deviceAnchor = deviceAnchor

        let headFromWorld: simd_float4x4
        if let anchor = deviceAnchor {
            headFromWorld = anchor.originFromAnchorTransform
        } else {
            var fallback = matrix_identity_float4x4
            fallback.columns.3 = SIMD4<Float>(0, 1.40, 0, 1)
            headFromWorld = fallback
        }

        // Lock portal placement in front of the user's gaze on the first live DeviceAnchor
        // (or fall back after a short wait in the Simulator where WorldTrackingProvider is unsupported).
        let portalPlacement: simd_float4x4
        if let locked = lockedPortalPlacement {
            portalPlacement = locked
        } else if deviceAnchor != nil {
            let p = PortalProjectionMath.placementInFront(
                of: headFromWorld,
                distance: Self.portalSpawnDistance,
                verticalDrop: Self.portalVerticalDrop
            )
            lockedPortalPlacement = p
            portalPlacement = p
        } else {
            framesWithoutAnchor += 1
            let p = PortalProjectionMath.placementInFront(
                of: headFromWorld,
                distance: Self.portalSpawnDistance,
                verticalDrop: Self.portalVerticalDrop
            )
            if !WorldTrackingProvider.isSupported || framesWithoutAnchor >= 30 {
                lockedPortalPlacement = p
            }
            portalPlacement = p
        }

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
                portalHalfWidthMeters: Self.portalHalfWidth,
                portalHalfHeightMeters: Self.portalHalfHeight,
                spawnDistanceMeters: Self.portalSpawnDistance,
                worldScale: worldScale
            )
            nativeGuest?.setPortalEyeParams(eye: i, params: kooima)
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
        let leftTex = nativeGuest?.eyeTexture(0)
        let rightTex = nativeGuest?.eyeTexture(1) ?? leftTex

        var uniforms = PortalUniforms(
            viewProj0: viewProj[0],
            viewProj1: viewCount > 1 ? viewProj[1] : viewProj[0],
            portalModel: portalPlacement,
            portalHalfSizeAndEye: SIMD4<Float>(Self.portalHalfWidth, Self.portalHalfHeight, 0, Float(CACurrentMediaTime()))
        )

        let isLayered = drawable.colorTextures.count == 1 && viewCount > 1
        if isLayered, let pso = pipelineLayered, let leftTex, let rightTex {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.colorTextures[0]
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.depthAttachment.texture = drawable.depthTextures[0]
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .dontCare
            pass.depthAttachment.clearDepth = 0.0
            pass.renderTargetArrayLength = viewCount

            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                enc.setRenderPipelineState(pso)
                if let depthState { enc.setDepthStencilState(depthState) }
                let viewports = (0..<viewCount).map { drawable.views[$0].textureMap.viewport }
                enc.setViewports(viewports)
                enc.setVertexBytes(&uniforms, length: MemoryLayout<PortalUniforms>.stride, index: 0)
                enc.setFragmentTexture(leftTex, index: 0)
                enc.setFragmentTexture(rightTex, index: 1)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: viewCount)
                enc.endEncoding()
            }
        } else if let pso = pipelineDedicated, let leftTex, let rightTex {
            for i in 0..<min(drawable.colorTextures.count, viewCount) {
                uniforms.portalHalfSizeAndEye.z = Float(i)
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = drawable.colorTextures[i]
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                pass.depthAttachment.texture = drawable.depthTextures[i]
                pass.depthAttachment.loadAction = .clear
                pass.depthAttachment.storeAction = .dontCare
                pass.depthAttachment.clearDepth = 0.0

                if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                    enc.setRenderPipelineState(pso)
                    if let depthState { enc.setDepthStencilState(depthState) }
                    enc.setViewport(drawable.views[i].textureMap.viewport)
                    enc.setVertexBytes(&uniforms, length: MemoryLayout<PortalUniforms>.stride, index: 0)
                    enc.setFragmentTexture(leftTex, index: 0)
                    enc.setFragmentTexture(rightTex, index: 1)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
                    enc.endEncoding()
                }
            }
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
