import GameController
import Metal
import RealityKit
import SwiftUI
import UIKit

/// Hosts the Dusklight game surface inside the Play window.
/// Renders separate Left and Right offscreen Metal eye textures from NativeDusklightGuest
/// onto a flat or curved RealityKit mesh using a MaterialX CameraIndexSwitch ShaderGraphMaterial.
struct StereoScreenView: View {
    @Bindable var model: PlayerModel
    @Environment(\.physicalMetrics) private var metrics
    @State private var screen = DusklightStereoScreenEntity()

    private var isUITesting: Bool {
        ProcessInfo.processInfo.arguments.contains("-UITesting")
    }

    /// Depth of the overlays in front of the glass: just in front of the picture,
    /// and in front of the curved edges when the screen is curved. Uses the live picture
    /// width and the curvature actually drawn, the same values as the mesh.
    private var overlayZ: CGFloat {
        let glassLift = CGFloat(metrics.convert(Double(DusklightStereoScreenEntity.glassLift), from: .meters))
        var z = glassLift + PlayLayout.overlayStandoff
        if model.displayedCurveAmount > 0 {
            // Curved edges come forward by the sagitta; keep the status in front of them.
            z += CurvedScreenGeometry.sagitta(width: model.pictureWidth, curveAmount: CGFloat(model.displayedCurveAmount))
        }
        return min(z, PlayLayout.sceneDepth)
    }

    var body: some View {
        // Back-aligned in depth so the status items measure z from the glass, like the picture.
        SpatialContainer(alignment: .back) {
            if let nativeGuest = model.guest as? NativeDusklightGuest, !isUITesting {
                GeometryReader3D { proxy in
                    // Picture fitted to this view like the overlay Z offsets (model.pictureWidth).
                    let pictureW = CurvedScreenGeometry.pictureWidth(
                        contentSize: CGSize(width: proxy.size.width, height: proxy.size.height),
                        aspect: CGFloat(PlayLayout.gameAspect),
                        fallback: 0)
                    let widthM = max(Float(metrics.convert(pictureW, to: .meters)), 0.3)
                    let heightM = max(Float(metrics.convert(pictureW / CGFloat(PlayLayout.gameAspect), to: .meters)), 0.2)
                    // The saved curvature, always live: presentations never flatten the picture.
                    let curve = Float(model.displayedCurveAmount)
                    // Fixed depth: the content origin is the centre of this frame, so the
                    // window glass (the back face) is at z = -depth/2.
                    let depthM = Float(metrics.convert(PlayLayout.sceneDepth, to: .meters))

                    RealityView { content in
                        content.add(screen.root)
                        screen.attach(guest: nativeGuest, model: model)
                        screen.updates = content.subscribe(to: SceneEvents.Update.self) { _ in
                            MainActor.assumeIsolated {
                                screen.tick()
                            }
                        }
                    } update: { _ in
                        // Put the picture on the glass, 1 mm in front so it does not z-fight.
                        screen.root.position = SIMD3<Float>(0, 0, -depthM / 2 + DusklightStereoScreenEntity.glassLift)
                        screen.updateGeometry(width: widthM, height: heightM, curveAmount: curve)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .frame(depth: PlayLayout.sceneDepth)
                    // Curved or flat, this RealityView is the game picture the player looks at:
                    // ask for gamepad input through the Game Controller framework (as nxnative-avp does).
                    .handlesGameControllerEvents(matching: .gamepad)
                }
            } else {
                // Lightweight deterministic fallback for -UITesting or MockDusklightGuest
                LinearGradient(
                    colors: [
                        Color(red: 0.05, green: 0.08, blue: 0.14),
                        Color(red: 0.09, green: 0.15, blue: 0.20),
                        Color(red: 0.04, green: 0.06, blue: 0.10)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }

            // Sleek bottom status / disc-import bar when no disc image is loaded yet
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    // Status pills stay hidden while the game is running and appear together while paused.
                    if model.showsStatusPills {
                        Label(model.renderMode.title, systemImage: model.stereoEnabled ? "cube.transparent.fill" : "display")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())

                        if model.curved {
                            Label("Curved \(Int(model.curveAmount * 100))%", systemImage: "rectangle.portrait.and.arrow.right")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.ultraThinMaterial, in: Capsule())
                        }

                        Label("Paused", systemImage: "pause.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())

                        if let disc = model.discInfo {
                            Label(disc.fileName, systemImage: "opticaldisc.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                    }

                    if model.isImportingDisc {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Copying disc…")
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .accessibilityIdentifier("canvas.copyingDisc")
                    } else if model.discInfo == nil {
                        Button {
                            model.openDiscSetup()
                        } label: {
                            Label("Import Twilight Princess Disc (.iso / .rvz)", systemImage: "opticaldisc.fill")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityIdentifier("canvas.importDisc")
                    }
                }

                if let toast = model.statusToast {
                    Text(toast)
                        .font(.caption)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(.thinMaterial, in: Capsule())
                        .transition(.opacity)
                }
            }
            .padding(.bottom, 18)
            .animation(.easeInOut(duration: 0.25), value: model.statusToast)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .frame(depth: PlayLayout.sceneDepth, alignment: .back)
            .offset(z: overlayZ)
        }
        .frame(depth: PlayLayout.sceneDepth, alignment: .back)
    }
}

@MainActor
private final class DusklightStereoScreenEntity {
    let root = Entity()
    let picture = ModelEntity()
    var updates: EventSubscription?

    private weak var guest: NativeDusklightGuest?
    private weak var model: PlayerModel?
    private var commandQueue: MTLCommandQueue?

    private var leftLowLevel: LowLevelTexture?
    private var rightLowLevel: LowLevelTexture?
    private var materialInstalled = false
    private var installingMaterial = false

    private var lastWidth: Float = 0
    private var lastHeight: Float = 0
    private var lastCurve: Float = -1

    /// The FPS badge is refreshed about once a second, not on every frame.
    private var lastFpsPublish: CFTimeInterval = 0
    private var lastPublishedFps: Int = -1

    /// How far the flat picture stands in front of the window glass, in metres.
    static let glassLift: Float = 0.001

    init() {
        root.addChild(picture)
    }

    func attach(guest: NativeDusklightGuest, model: PlayerModel) {
        self.guest = guest
        self.model = model
        self.commandQueue = guest.device?.makeCommandQueue()
        if !materialInstalled && !installingMaterial {
            installingMaterial = true
            let w = max(guest.textureWidth, 64)
            let h = max(guest.textureHeight, 64)
            Task { @MainActor [weak self] in
                await self?.installStereoMaterial(width: w, height: h)
            }
        }
    }

    func updateGeometry(width: Float, height: Float, curveAmount: Float) {
        guard abs(width - lastWidth) > 0.002 || abs(height - lastHeight) > 0.002 || abs(curveAmount - lastCurve) > 0.002 else {
            return
        }
        lastWidth = width
        lastHeight = height
        lastCurve = curveAmount

        let mesh = Self.buildScreenMesh(width: width, height: height, curveAmount: curveAmount)
        if var comp = picture.model {
            comp.mesh = mesh
            picture.model = comp
        } else {
            picture.model = ModelComponent(mesh: mesh, materials: [UnlitMaterial(color: .black)])
        }
    }

    func tick() {
        guard let guest, let model, model.renderMode != .immersivePortal, !model.portalRendererActive else { return }
        guest.renderFrame()
        let now = CACurrentMediaTime()
        if now - lastFpsPublish >= 1.0 {
            lastFpsPublish = now
            let fps = guest.currentFps
            if Int(fps) != lastPublishedFps {
                lastPublishedFps = Int(fps)
                model.fps = fps
            }
        }
        guard materialInstalled,
              let leftLowLevel,
              let rightLowLevel,
              let srcL = guest.eyeTexture(0),
              let srcR = guest.eyeTexture(1),
              let cmdBuf = commandQueue?.makeCommandBuffer() else {
            return
        }

        // GPU-side wait until the bridge blit into the eye textures has finished.
        dusk_vision_bridge_encode_consumer_wait(guest.bridgeHandle, Unmanaged.passUnretained(cmdBuf).toOpaque())
        let dstL = leftLowLevel.replace(using: cmdBuf)
        let dstR = rightLowLevel.replace(using: cmdBuf)
        if let blit = cmdBuf.makeBlitCommandEncoder() {
            let wL = min(srcL.width, dstL.width)
            let hL = min(srcL.height, dstL.height)
            blit.copy(
                from: srcL, sourceSlice: 0, sourceLevel: 0,
                sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: wL, height: hL, depth: 1),
                to: dstL, destinationSlice: 0, destinationLevel: 0,
                destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
            )
            let wR = min(srcR.width, dstR.width)
            let hR = min(srcR.height, dstR.height)
            blit.copy(
                from: srcR, sourceSlice: 0, sourceLevel: 0,
                sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: wR, height: hR, depth: 1),
                to: dstR, destinationSlice: 0, destinationLevel: 0,
                destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
            )
            blit.endEncoding()
        }
        cmdBuf.commit()
    }

    private func installStereoMaterial(width: Int, height: Int) async {
        defer { installingMaterial = false }
        do {
            let usdaURL = try Self.ensureStereoUSDA()
            var material = try await ShaderGraphMaterial(named: "/DusklightStereo/Display", from: usdaURL)
            let desc = LowLevelTexture.Descriptor(
                pixelFormat: .rgba16Float,
                width: width,
                height: height,
                textureUsage: [.shaderRead, .shaderWrite]
            )
            let left = try LowLevelTexture(descriptor: desc)
            let right = try LowLevelTexture(descriptor: desc)
            let leftRes = try await TextureResource(from: left)
            let rightRes = try await TextureResource(from: right)

            try material.setParameter(name: "leftEye", value: .textureResource(leftRes))
            try material.setParameter(name: "rightEye", value: .textureResource(rightRes))
            material.faceCulling = .none

            self.leftLowLevel = left
            self.rightLowLevel = right
            self.materialInstalled = true

            if var comp = picture.model {
                comp.materials = [material]
                picture.model = comp
            } else {
                let mesh = Self.buildScreenMesh(width: max(lastWidth, 1.0), height: max(lastHeight, 0.56), curveAmount: max(lastCurve, 0))
                picture.model = ModelComponent(mesh: mesh, materials: [material])
            }
        } catch {
            NSLog("[DusklightStereoScreen] Failed to install stereo ShaderGraphMaterial: \(error)")
        }
    }

    private static func buildScreenMesh(width: Float, height: Float, curveAmount: Float) -> MeshResource {
        let cols = curveAmount > 0.001 ? 32 : 2
        let rows = 2
        var positions: [SIMD3<Float>] = []
        var uvs: [SIMD2<Float>] = []
        var indices: [UInt32] = []

        let radiusOpt = CurvedScreenGeometry.radius(width: CGFloat(width), curveAmount: CGFloat(curveAmount))
        let radius = radiusOpt.map { Float($0) }

        for r in 0...rows {
            let v = Float(r) / Float(rows)
            let y = (v - 0.5) * height
            for c in 0...cols {
                let u = Float(c) / Float(cols)
                let x: Float
                let z: Float
                if let R = radius, R > 0.001 {
                    let halfArc = (width / R) * 0.5
                    let angle = (u - 0.5) * 2.0 * halfArc
                    x = R * sin(angle)
                    z = R * (1.0 - cos(angle))
                } else {
                    x = (u - 0.5) * width
                    z = 0
                }
                positions.append(SIMD3<Float>(x, y, z))
                // Flip V for Metal top-left origin -> RealityKit bottom-left UV
                uvs.append(SIMD2<Float>(u, v))
            }
        }

        let stride = UInt32(cols + 1)
        for r in 0..<rows {
            for c in 0..<cols {
                let i0 = UInt32(r) * stride + UInt32(c)
                let i1 = i0 + 1
                let i2 = i0 + stride
                let i3 = i2 + 1
                indices.append(contentsOf: [i0, i1, i3, i0, i3, i2])
            }
        }

        var descr = MeshDescriptor(name: "dusklight.screen")
        descr.positions = MeshBuffer(positions)
        descr.textureCoordinates = MeshBuffer(uvs)
        descr.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [descr])) ?? .generatePlane(width: width, height: height)
    }

    private static func ensureStereoUSDA() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dusklight-stereo", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pngURL = dir.appendingPathComponent("Placeholder.png")
        if !FileManager.default.fileExists(atPath: pngURL.path) {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2))
            let img = renderer.image { ctx in
                UIColor.black.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
            }
            if let data = img.pngData() {
                try data.write(to: pngURL, options: .atomic)
            }
        }
        let usdaURL = dir.appendingPathComponent("DusklightStereo.usda")
        if !FileManager.default.fileExists(atPath: usdaURL.path) {
            try Self.stereoUSDA.write(to: usdaURL, atomically: true, encoding: .utf8)
        }
        return usdaURL
    }

    private static let stereoUSDA = """
    #usda 1.0
    (
        defaultPrim = "DusklightStereo"
        metersPerUnit = 1
        upAxis = "Y"
    )
    def Xform "DusklightStereo"
    {
        def Material "Display"
        {
            asset inputs:leftEye = @Placeholder.png@
            asset inputs:rightEye = @Placeholder.png@
            token outputs:mtlx:surface.connect = </DusklightStereo/Display/Unlit.outputs:out>

            def Shader "Left"
            {
                uniform token info:id = "ND_UsdUVTexture"
                asset inputs:file.connect = </DusklightStereo/Display.inputs:leftEye>
                color3f outputs:rgb
            }
            def Shader "Right"
            {
                uniform token info:id = "ND_UsdUVTexture"
                asset inputs:file.connect = </DusklightStereo/Display.inputs:rightEye>
                color3f outputs:rgb
            }
            def Shader "Eye"
            {
                uniform token info:id = "ND_realitykit_geometry_switch_cameraindex_color3"
                color3f inputs:left.connect = </DusklightStereo/Display/Left.outputs:rgb>
                color3f inputs:right.connect = </DusklightStereo/Display/Right.outputs:rgb>
                color3f inputs:mono.connect = </DusklightStereo/Display/Left.outputs:rgb>
                color3f outputs:out
            }
            def Shader "Unlit"
            {
                uniform token info:id = "ND_realitykit_unlit_surfaceshader"
                color3f inputs:color.connect = </DusklightStereo/Display/Eye.outputs:out>
                bool inputs:applyPostProcessToneMap = false
                token outputs:out
            }
        }
    }
    """
}
