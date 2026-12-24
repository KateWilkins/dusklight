import ARKit
import CompositorServices
import Metal
import simd
import SwiftUI

/// Head-Tracked 3D Portal ImmersiveSpace using CompositorServices,
/// modeled on SM64-Vision/app/Sources/PortalRenderer.swift.
/// Queries live per-eye head pose via ARKit WorldTrackingProvider, computes
/// true off-axis asymmetric frustums via PortalProjectionMath.portalMatrix,
/// renders Left and Right eyes independently in NativeDusklightGuest,
/// and composites the floating portal quad into the headset's stereo views.
struct PortalLayerConfiguration: CompositorLayerConfiguration {
    func makeConfiguration(capabilities: LayerRenderer.Capabilities, configuration: inout LayerRenderer.Configuration) {
        configuration.colorFormat = .rgba16Float
        configuration.depthFormat = .depth32Float
        configuration.layout = capabilities.supportedLayouts(options: []).contains(.layered) ? .layered : .dedicated
    }
}

final class PortalShellRenderer {
    // 1.28 m x 0.72 m floating 16:9 portal glass positioned 1.45 m in front of the user
    static let portalHalfWidth: Float = 0.64
    static let portalHalfHeight: Float = 0.36
    static let portalCenterWorld = SIMD3<Float>(0, 1.40, -1.45)

    private let layerRenderer: LayerRenderer
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let model: PlayerModel

    private let arSession = ARKitSession()
    private let worldTracking = WorldTrackingProvider()

    private var pipelineLayered: MTLRenderPipelineState?
    private var pipelineDedicated: MTLRenderPipelineState?
    private var depthState: MTLDepthStencilState?

    private struct PortalUniforms {
        var viewProj0: simd_float4x4
        var viewProj1: simd_float4x4
        var portalCenterAndHalfSize: SIMD4<Float> // xyz = center, w = halfWidth
        var portalHalfHeightAndEye: SIMD4<Float>  // x = halfHeight, y = eyeIndex (dedicated), z = time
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
            float4 portalCenterAndHalfSize;
            float4 portalHalfHeightAndEye;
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
            float3 center = u.portalCenterAndHalfSize.xyz;
            float hw = u.portalCenterAndHalfSize.w;
            float hh = u.portalHalfHeightAndEye.x;
            float4 worldPos = float4(center.x + q.x * hw, center.y + q.y * hh, center.z, 1.0);
            float4x4 vp = (iid == 0) ? u.viewProj0 : u.viewProj1;
            out.position = vp * worldPos;
            out.uv = kQuadUV[vid];
            out.eye = iid;
            out.layer = iid;
            return out;
        }

        vertex VOut portal_vs_dedicated(uint vid [[vertex_id]],
                                        constant PortalUniforms& u [[buffer(0)]]) {
            VOut out;
            float2 q = kQuadPos[vid];
            float3 center = u.portalCenterAndHalfSize.xyz;
            float hw = u.portalCenterAndHalfSize.w;
            float hh = u.portalHalfHeightAndEye.x;
            uint eye = uint(u.portalHalfHeightAndEye.y);
            float4 worldPos = float4(center.x + q.x * hw, center.y + q.y * hh, center.z, 1.0);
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

        let dsd = MTLDepthStencilDescriptor()
        dsd.depthCompareFunction = .less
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
                return
            @unknown default:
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

        // Compute per-eye head-tracked off-axis portal matrices & render Left/Right eyes in NativeDusklightGuest
        let viewCount = min(drawable.views.count, 2)
        var viewProj: [simd_float4x4] = [matrix_identity_float4x4, matrix_identity_float4x4]
        let nativeGuest = model.guest as? NativeDusklightGuest

        for i in 0..<viewCount {
            let view = drawable.views[i]
            let eyeWorldTransform = headFromWorld * view.transform
            let proj = drawable.computeProjection(viewIndex: i)
            let invView = eyeWorldTransform.inverse
            viewProj[i] = proj * invView

            // SM64-Vision-style head-tracked portal matrix:
            // Q_e = eyeProjection * inverse(deviceTransform * eyeLocal) * portalPlacement * scale(worldScale)
            var portalPlacement = matrix_identity_float4x4
            portalPlacement.columns.3 = SIMD4<Float>(Self.portalCenterWorld.x, Self.portalCenterWorld.y, Self.portalCenterWorld.z, 1.0)
            let portalVP = PortalProjectionMath.portalMatrix(
                eyeProjection: proj,
                deviceTransform: headFromWorld,
                eyeLocal: view.transform,
                portalPlacement: portalPlacement,
                worldScale: 1.0,
                stereoScale: Float(max(model.stereoDepth * 2.0, 0.25))
            )
            nativeGuest?.setPortalEyeMatrices(eye: i, view: matrix_identity_float4x4, projection: portalVP)
        }

        nativeGuest?.renderFrame()

        if let h = nativeGuest?.bridgeHandle {
            dusk_vision_bridge_encode_consumer_wait(h, Unmanaged.passUnretained(commandBuffer).toOpaque())
        }
        let leftTex = nativeGuest?.eyeTexture(0)
        let rightTex = nativeGuest?.eyeTexture(1) ?? leftTex

        var uniforms = PortalUniforms(
            viewProj0: viewProj[0],
            viewProj1: viewCount > 1 ? viewProj[1] : viewProj[0],
            portalCenterAndHalfSize: SIMD4<Float>(Self.portalCenterWorld.x, Self.portalCenterWorld.y, Self.portalCenterWorld.z, Self.portalHalfWidth),
            portalHalfHeightAndEye: SIMD4<Float>(Self.portalHalfHeight, 0, Float(CACurrentMediaTime()), 0)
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
            pass.depthAttachment.clearDepth = 1.0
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
                uniforms.portalHalfHeightAndEye.y = Float(i)
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = drawable.colorTextures[i]
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                pass.depthAttachment.texture = drawable.depthTextures[i]
                pass.depthAttachment.loadAction = .clear
                pass.depthAttachment.storeAction = .dontCare
                pass.depthAttachment.clearDepth = 1.0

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
