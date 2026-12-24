#import "DusklightVisionBridge.h"

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <simd/simd.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

namespace {

struct Vertex3D {
    simd_float3 position;
    simd_float3 normal;
    simd_float4 color;
};

struct FrameUniforms {
    simd_float4x4 viewProj;
    simd_float4x4 model;
    simd_float4 lightDir;
    simd_float4 timeAndMode; // x=time, y=eyeIndex, z=mode, w=flatHud
};

static NSString* const kSceneShaderSource = @R"(
#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float3 position [[attribute(0)]];
    float3 normal   [[attribute(1)]];
    float4 color    [[attribute(2)]];
};

struct FrameUniforms {
    float4x4 viewProj;
    float4x4 model;
    float4   lightDir;
    float4   timeAndMode;
};

struct VertexOut {
    float4 position [[position]];
    float3 worldNormal;
    float3 worldPos;
    float4 color;
};

vertex VertexOut dusk_scene_vs(VertexIn in [[stage_in]],
                               constant FrameUniforms& u [[buffer(1)]]) {
    VertexOut out;
    float4 wp = u.model * float4(in.position, 1.0);
    out.worldPos = wp.xyz;
    out.worldNormal = normalize((u.model * float4(in.normal, 0.0)).xyz);
    out.position = u.viewProj * wp;
    out.color = in.color;
    return out;
}

fragment float4 dusk_scene_fs(VertexOut in [[stage_in]],
                              constant FrameUniforms& u [[buffer(1)]]) {
    float3 N = normalize(in.worldNormal);
    float3 L = normalize(u.lightDir.xyz);
    float ndl = max(dot(N, L), 0.0);
    float rim = pow(1.0 - max(dot(N, float3(0.0, 0.0, 1.0)), 0.0), 2.5);
    float3 ambient = in.color.rgb * 0.28;
    float3 diffuse = in.color.rgb * ndl * 0.85;
    float3 twilightRim = float3(0.18, 0.82, 0.78) * rim * 0.35;
    // Subtle distance twilight fog
    float dist = clamp(fabs(in.worldPos.z) / 14.0, 0.0, 1.0);
    float3 fogColor = float3(0.05, 0.10, 0.16);
    float3 lit = mix(ambient + diffuse + twilightRim, fogColor, dist * 0.45);
    return float4(lit, in.color.a);
}

struct HudVertex {
    float2 pos;
    float4 color;
};

struct HudOut {
    float4 position [[position]];
    float4 color;
};

vertex HudOut dusk_hud_vs(const device HudVertex* verts [[buffer(0)]],
                          uint vid [[vertex_id]]) {
    HudOut out;
    out.position = float4(verts[vid].pos, 0.0, 1.0);
    out.color = verts[vid].color;
    return out;
}

fragment float4 dusk_hud_fs(HudOut in [[stage_in]]) {
    return in.color;
}
)";

static simd_float4x4 makePerspectiveOffAxis(float fovY, float aspect, float nearZ, float farZ, float eyeOffsetX, float convergence) {
    float top = nearZ * tanf(fovY * 0.5f);
    float bottom = -top;
    float right = top * aspect;
    float left = -right;

    // Off-axis frustum shift for true stereo convergence at z = -convergence
    float frustumShift = -(eyeOffsetX * nearZ) / convergence;
    left += frustumShift;
    right += frustumShift;

    float sx = (2.0f * nearZ) / (right - left);
    float sy = (2.0f * nearZ) / (top - bottom);
    float a = (right + left) / (right - left);
    float b = (top + bottom) / (top - bottom);
    float c = -farZ / (farZ - nearZ);
    float d = -(farZ * nearZ) / (farZ - nearZ);

    simd_float4x4 m = {
        simd_make_float4(sx, 0,  0,  0),
        simd_make_float4(0,  sy, 0,  0),
        simd_make_float4(a,  b,  c, -1),
        simd_make_float4(0,  0,  d,  0)
    };
    return m;
}

static simd_float4x4 makeTranslation(float x, float y, float z) {
    simd_float4x4 m = matrix_identity_float4x4;
    m.columns[3] = simd_make_float4(x, y, z, 1.0f);
    return m;
}

static simd_float4x4 makeRotationY(float rad) {
    float c = cosf(rad), s = sinf(rad);
    simd_float4x4 m = matrix_identity_float4x4;
    m.columns[0] = simd_make_float4(c, 0, -s, 0);
    m.columns[2] = simd_make_float4(s, 0,  c, 0);
    return m;
}

static inline simd_float3 v3(float x, float y, float z) { return simd_make_float3(x, y, z); }
static inline simd_float4 v4(float x, float y, float z, float w) { return simd_make_float4(x, y, z, w); }
static inline simd_float2 v2(float x, float y) { return simd_make_float2(x, y); }

static void pushQuad(std::vector<Vertex3D>& v, simd_float3 a, simd_float3 b, simd_float3 c, simd_float3 d, simd_float3 n, simd_float4 col) {
    v.push_back({a, n, col});
    v.push_back({b, n, col});
    v.push_back({c, n, col});
    v.push_back({a, n, col});
    v.push_back({c, n, col});
    v.push_back({d, n, col});
}

static void pushBox(std::vector<Vertex3D>& v, simd_float3 center, simd_float3 halfExt, simd_float4 col) {
    float x0 = center.x - halfExt.x, x1 = center.x + halfExt.x;
    float y0 = center.y - halfExt.y, y1 = center.y + halfExt.y;
    float z0 = center.z - halfExt.z, z1 = center.z + halfExt.z;

    pushQuad(v, v3(x0,y0,z1), v3(x1,y0,z1), v3(x1,y1,z1), v3(x0,y1,z1), v3(0,0,1), col);
    pushQuad(v, v3(x1,y0,z0), v3(x0,y0,z0), v3(x0,y1,z0), v3(x1,y1,z0), v3(0,0,-1), col);
    pushQuad(v, v3(x0,y0,z0), v3(x0,y0,z1), v3(x0,y1,z1), v3(x0,y1,z0), v3(-1,0,0), col);
    pushQuad(v, v3(x1,y0,z1), v3(x1,y0,z0), v3(x1,y1,z0), v3(x1,y1,z1), v3(1,0,0), col);
    pushQuad(v, v3(x0,y1,z1), v3(x1,y1,z1), v3(x1,y1,z0), v3(x0,y1,z0), v3(0,1,0), col);
    pushQuad(v, v3(x0,y0,z0), v3(x1,y0,z0), v3(x1,y0,z1), v3(x0,y0,z1), v3(0,-1,0), col);
}

static void pushTriPrism(std::vector<Vertex3D>& v, simd_float3 center, float size, float depth, simd_float4 col) {
    float h = size * 0.866f;
    float zF = center.z + depth * 0.5f;
    float zB = center.z - depth * 0.5f;
    simd_float3 t0 = v3(center.x, center.y + h * 0.6f, zF);
    simd_float3 t1 = v3(center.x - size * 0.5f, center.y - h * 0.4f, zF);
    simd_float3 t2 = v3(center.x + size * 0.5f, center.y - h * 0.4f, zF);

    simd_float3 b0 = v3(t0.x, t0.y, zB);
    simd_float3 b1 = v3(t1.x, t1.y, zB);
    simd_float3 b2 = v3(t2.x, t2.y, zB);

    v.push_back({t0, v3(0,0,1), col}); v.push_back({t1, v3(0,0,1), col}); v.push_back({t2, v3(0,0,1), col});
    v.push_back({b0, v3(0,0,-1), col}); v.push_back({b2, v3(0,0,-1), col}); v.push_back({b1, v3(0,0,-1), col});

    simd_float4 sideCol = v4(col.x * 0.82f, col.y * 0.82f, col.z * 0.82f, col.w);
    pushQuad(v, t0, b0, b1, t1, simd_normalize(v3(-0.866f, 0.5f, 0)), sideCol);
    pushQuad(v, t1, b1, b2, t2, v3(0, -1, 0), sideCol);
    pushQuad(v, t2, b2, b0, t0, simd_normalize(v3(0.866f, 0.5f, 0)), sideCol);
}

static std::vector<Vertex3D> buildEnvironmentGeometry() {
    std::vector<Vertex3D> v;
    v.reserve(2048);

    for (int gz = 0; gz < 9; ++gz) {
        for (int gx = -5; gx <= 5; ++gx) {
            bool accent = ((gx + gz) & 1) == 0;
            simd_float4 tileCol = accent
                ? v4(0.11f, 0.19f, 0.26f, 1.0f)
                : v4(0.07f, 0.13f, 0.19f, 1.0f);
            float x = gx * 0.58f;
            float z = -1.6f - gz * 0.65f;
            pushBox(v, v3(x, -0.88f, z), v3(0.27f, 0.03f, 0.30f), tileCol);
        }
    }

    simd_float4 stone = v4(0.24f, 0.33f, 0.40f, 1.0f);
    simd_float4 cyanRune = v4(0.16f, 0.88f, 0.82f, 1.0f);
    const simd_float3 pillars[] = {
        v3(-1.35f, 0.05f, -2.1f),
        v3( 1.35f, 0.05f, -2.1f),
        v3(-1.80f, 0.15f, -3.6f),
        v3( 1.80f, 0.15f, -3.6f),
        v3(-1.15f, 0.20f, -5.2f),
        v3( 1.15f, 0.20f, -5.2f),
    };
    for (const auto& p : pillars) {
        pushBox(v, p, v3(0.16f, 0.95f, 0.16f), stone);
        pushBox(v, v3(p.x, p.y + 0.25f, p.z), v3(0.18f, 0.06f, 0.18f), cyanRune);
        pushBox(v, v3(p.x, p.y - 0.35f, p.z), v3(0.18f, 0.05f, 0.18f), cyanRune);
    }

    pushBox(v, v3(0.0f, 1.15f, -5.2f), v3(1.35f, 0.12f, 0.18f), stone);
    pushBox(v, v3(0.0f, 1.15f, -5.18f), v3(0.95f, 0.04f, 0.19f), cyanRune);
    return v;
}

static std::vector<Vertex3D> buildTriforceGeometry() {
    std::vector<Vertex3D> v;
    v.reserve(256);
    simd_float4 gold = v4(0.98f, 0.80f, 0.22f, 1.0f);
    float s = 0.42f;
    float h = s * 0.866f;
    pushTriPrism(v, v3( 0.0f,        h * 0.55f, 0.0f), s, 0.11f, gold);
    pushTriPrism(v, v3(-s * 0.52f,  -h * 0.45f, 0.0f), s, 0.11f, gold);
    pushTriPrism(v, v3( s * 0.52f,  -h * 0.45f, 0.0f), s, 0.11f, gold);

    simd_float4 shard = v4(0.22f, 0.92f, 0.88f, 1.0f);
    pushBox(v, v3(-0.75f,  0.30f,  0.35f), v3(0.055f, 0.11f, 0.055f), shard);
    pushBox(v, v3( 0.75f, -0.15f, -0.35f), v3(0.055f, 0.11f, 0.055f), shard);
    pushBox(v, v3( 0.00f,  0.68f, -0.45f), v3(0.055f, 0.11f, 0.055f), shard);
    return v;
}

struct HudVertexCPU {
    simd_float2 pos;
    simd_float4 color;
};

static std::vector<HudVertexCPU> buildHudGeometry() {
    std::vector<HudVertexCPU> v;
    auto addRect = [&](float x0, float y0, float x1, float y1, simd_float4 c) {
        v.push_back({v2(x0, y0), c});
        v.push_back({v2(x1, y0), c});
        v.push_back({v2(x1, y1), c});
        v.push_back({v2(x0, y0), c});
        v.push_back({v2(x1, y1), c});
        v.push_back({v2(x0, y1), c});
    };
    simd_float4 heartRed = v4(0.92f, 0.22f, 0.28f, 0.92f);
    simd_float4 heartBorder = v4(0.10f, 0.12f, 0.16f, 0.72f);
    for (int i = 0; i < 6; ++i) {
        float x = -0.88f + i * 0.052f;
        float y = 0.82f;
        addRect(x - 0.004f, y - 0.006f, x + 0.038f, y + 0.048f, heartBorder);
        addRect(x, y, x + 0.034f, y + 0.042f, heartRed);
    }
    addRect(-0.88f, -0.88f, -0.72f, -0.81f, v4(0.08f, 0.14f, 0.18f, 0.72f));
    addRect(-0.87f, -0.87f, -0.83f, -0.82f, v4(0.18f, 0.88f, 0.45f, 0.95f));
    return v;
}

} // namespace

struct DuskVisionBridge {
    id<MTLDevice> device = nil;
    id<MTLCommandQueue> queue = nil;
    id<MTLRenderPipelineState> scenePipeline = nil;
    id<MTLRenderPipelineState> hudPipeline = nil;
    id<MTLDepthStencilState> depthState = nil;
    id<MTLDepthStencilState> hudDepthState = nil;

    id<MTLBuffer> envVertexBuffer = nil;
    NSUInteger envVertexCount = 0;
    id<MTLBuffer> triforceVertexBuffer = nil;
    NSUInteger triforceVertexCount = 0;
    id<MTLBuffer> hudVertexBuffer = nil;
    NSUInteger hudVertexCount = 0;

    id<MTLTexture> eyeColor[2] = {nil, nil};
    id<MTLTexture> eyeDepth[2] = {nil, nil};

    uint32_t width = 1280;
    uint32_t height = 720;

    std::atomic<int32_t> renderMode{DUSK_VISION_MODE_2D};
    std::atomic<float> stereoDepth{0.5f};
    std::atomic<bool> flatHud{true};
    std::atomic<bool> paused{false};
    std::atomic<uint64_t> frameIndex{0};
    std::atomic<double> fps{60.0};

    double lastTime = 0.0;
    double animTime = 0.0;

    std::mutex mutex;
    std::string discPath;
    bool hasPortalMatrix[2] = {false, false};
    simd_float4x4 portalView[2] = {matrix_identity_float4x4, matrix_identity_float4x4};
    simd_float4x4 portalProj[2] = {matrix_identity_float4x4, matrix_identity_float4x4};

    bool setupMetal() {
        queue = [device newCommandQueue];
        if (!queue) return false;

        NSError* err = nil;
        id<MTLLibrary> lib = [device newLibraryWithSource:kSceneShaderSource options:nil error:&err];
        if (!lib) {
            NSLog(@"[DusklightVisionBridge] Shader compile error: %@", err);
            return false;
        }

        MTLVertexDescriptor* vd = [[MTLVertexDescriptor alloc] init];
        vd.attributes[0].format = MTLVertexFormatFloat3;
        vd.attributes[0].offset = offsetof(Vertex3D, position);
        vd.attributes[0].bufferIndex = 0;
        vd.attributes[1].format = MTLVertexFormatFloat3;
        vd.attributes[1].offset = offsetof(Vertex3D, normal);
        vd.attributes[1].bufferIndex = 0;
        vd.attributes[2].format = MTLVertexFormatFloat4;
        vd.attributes[2].offset = offsetof(Vertex3D, color);
        vd.attributes[2].bufferIndex = 0;
        vd.layouts[0].stride = sizeof(Vertex3D);

        MTLRenderPipelineDescriptor* pd = [[MTLRenderPipelineDescriptor alloc] init];
        pd.vertexFunction = [lib newFunctionWithName:@"dusk_scene_vs"];
        pd.fragmentFunction = [lib newFunctionWithName:@"dusk_scene_fs"];
        pd.vertexDescriptor = vd;
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
        pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        scenePipeline = [device newRenderPipelineStateWithDescriptor:pd error:&err];
        if (!scenePipeline) {
            NSLog(@"[DusklightVisionBridge] Scene PSO error: %@", err);
            return false;
        }

        MTLRenderPipelineDescriptor* hpd = [[MTLRenderPipelineDescriptor alloc] init];
        hpd.vertexFunction = [lib newFunctionWithName:@"dusk_hud_vs"];
        hpd.fragmentFunction = [lib newFunctionWithName:@"dusk_hud_fs"];
        hpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
        hpd.colorAttachments[0].blendingEnabled = YES;
        hpd.colorAttachments[0].rgbBlendOperation = MTLBlendOperationAdd;
        hpd.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;
        hpd.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        hpd.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        hpd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        hudPipeline = [device newRenderPipelineStateWithDescriptor:hpd error:&err];
        if (!hudPipeline) {
            NSLog(@"[DusklightVisionBridge] HUD PSO error: %@", err);
            return false;
        }

        MTLDepthStencilDescriptor* dsd = [[MTLDepthStencilDescriptor alloc] init];
        dsd.depthCompareFunction = MTLCompareFunctionLess;
        dsd.depthWriteEnabled = YES;
        depthState = [device newDepthStencilStateWithDescriptor:dsd];
        MTLDepthStencilDescriptor* hdsd = [[MTLDepthStencilDescriptor alloc] init];
        hdsd.depthCompareFunction = MTLCompareFunctionAlways;
        hdsd.depthWriteEnabled = NO;
        hudDepthState = [device newDepthStencilStateWithDescriptor:hdsd];

        auto envVerts = buildEnvironmentGeometry();
        envVertexCount = envVerts.size();
        envVertexBuffer = [device newBufferWithBytes:envVerts.data()
                                              length:envVerts.size() * sizeof(Vertex3D)
                                             options:MTLResourceStorageModeShared];

        auto triVerts = buildTriforceGeometry();
        triforceVertexCount = triVerts.size();
        triforceVertexBuffer = [device newBufferWithBytes:triVerts.data()
                                                   length:triVerts.size() * sizeof(Vertex3D)
                                                  options:MTLResourceStorageModeShared];

        auto hudVerts = buildHudGeometry();
        hudVertexCount = hudVerts.size();
        hudVertexBuffer = [device newBufferWithBytes:hudVerts.data()
                                              length:hudVerts.size() * sizeof(HudVertexCPU)
                                             options:MTLResourceStorageModeShared];

        MTLTextureDescriptor* colorDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                             width:width
                                                                                            height:height
                                                                                         mipmapped:NO];
        colorDesc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        colorDesc.storageMode = MTLStorageModeShared;

        MTLTextureDescriptor* depthDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                                             width:width
                                                                                            height:height
                                                                                         mipmapped:NO];
        depthDesc.usage = MTLTextureUsageRenderTarget;
        depthDesc.storageMode = MTLStorageModePrivate;

        for (int i = 0; i < 2; ++i) {
            eyeColor[i] = [device newTextureWithDescriptor:colorDesc];
            eyeDepth[i] = [device newTextureWithDescriptor:depthDesc];
            if (!eyeColor[i] || !eyeDepth[i]) return false;
        }
        return true;
    }

    void renderEyePass(id<MTLCommandBuffer> cmdBuf, int eye, simd_float4x4 viewMtx, simd_float4x4 projMtx, bool drawFlatHud) {
        MTLRenderPassDescriptor* rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = eyeColor[eye];
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.035, 0.065, 0.115, 1.0);
        rpd.depthAttachment.texture = eyeDepth[eye];
        rpd.depthAttachment.loadAction = MTLLoadActionClear;
        rpd.depthAttachment.storeAction = MTLStoreActionDontCare;
        rpd.depthAttachment.clearDepth = 1.0;

        id<MTLRenderCommandEncoder> enc = [cmdBuf renderCommandEncoderWithDescriptor:rpd];
        if (!enc) return;

        [enc setRenderPipelineState:scenePipeline];
        [enc setDepthStencilState:depthState];

        simd_float4x4 vp = simd_mul(projMtx, viewMtx);
        FrameUniforms uEnv{};
        uEnv.viewProj = vp;
        uEnv.model = matrix_identity_float4x4;
        uEnv.lightDir = simd_make_float4(0.45f, 0.85f, 0.65f, 0.0f);
        uEnv.timeAndMode = simd_make_float4((float)animTime, (float)eye, (float)renderMode.load(), flatHud.load() ? 1.0f : 0.0f);

        [enc setVertexBuffer:envVertexBuffer offset:0 atIndex:0];
        [enc setVertexBytes:&uEnv length:sizeof(uEnv) atIndex:1];
        [enc setFragmentBytes:&uEnv length:sizeof(uEnv) atIndex:1];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:envVertexCount];

        // Rotating floating Triforce at z = -3.0 m
        float bob = sinf((float)animTime * 1.8f) * 0.08f;
        simd_float4x4 triModel = simd_mul(makeTranslation(0.0f, 0.12f + bob, -3.0f), makeRotationY((float)animTime * 0.85f));
        FrameUniforms uTri = uEnv;
        uTri.model = triModel;
        [enc setVertexBuffer:triforceVertexBuffer offset:0 atIndex:0];
        [enc setVertexBytes:&uTri length:sizeof(uTri) atIndex:1];
        [enc setFragmentBytes:&uTri length:sizeof(uTri) atIndex:1];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:triforceVertexCount];

        if (drawFlatHud && hudPipeline && hudVertexBuffer && hudVertexCount > 0) {
            [enc setRenderPipelineState:hudPipeline];
            [enc setDepthStencilState:hudDepthState];
            [enc setVertexBuffer:hudVertexBuffer offset:0 atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:hudVertexCount];
        }

        [enc endEncoding];
    }
};

extern "C" {

DuskVisionBridgeRef dusk_vision_bridge_create(void* mtlDevice, uint32_t width, uint32_t height) {
    id<MTLDevice> dev = (__bridge id<MTLDevice>)mtlDevice;
    if (!dev) {
        dev = MTLCreateSystemDefaultDevice();
    }
    if (!dev) return nullptr;

    auto* b = new DuskVisionBridge();
    b->device = dev;
    b->width = std::max<uint32_t>(width, 64);
    b->height = std::max<uint32_t>(height, 64);
    if (!b->setupMetal()) {
        delete b;
        return nullptr;
    }
    return b;
}

void dusk_vision_bridge_destroy(DuskVisionBridgeRef bridge) {
    delete bridge;
}

void dusk_vision_bridge_set_render_mode(DuskVisionBridgeRef bridge, int32_t mode) {
    if (!bridge) return;
    bridge->renderMode.store(mode, std::memory_order_release);
}

int32_t dusk_vision_bridge_get_render_mode(DuskVisionBridgeRef bridge) {
    return bridge ? bridge->renderMode.load(std::memory_order_acquire) : DUSK_VISION_MODE_2D;
}

void dusk_vision_bridge_set_stereo_params(DuskVisionBridgeRef bridge, float stereoDepth, bool flatHud) {
    if (!bridge) return;
    bridge->stereoDepth.store(std::clamp(stereoDepth, 0.0f, 1.0f), std::memory_order_release);
    bridge->flatHud.store(flatHud, std::memory_order_release);
}

void dusk_vision_bridge_set_paused(DuskVisionBridgeRef bridge, bool paused) {
    if (!bridge) return;
    bridge->paused.store(paused, std::memory_order_release);
}

bool dusk_vision_bridge_is_paused(DuskVisionBridgeRef bridge) {
    return bridge ? bridge->paused.load(std::memory_order_acquire) : false;
}

void dusk_vision_bridge_set_disc_path(DuskVisionBridgeRef bridge, const char* path) {
    if (!bridge) return;
    std::scoped_lock lock(bridge->mutex);
    bridge->discPath = (path != nullptr) ? std::string(path) : std::string();
}

bool dusk_vision_bridge_has_disc(DuskVisionBridgeRef bridge) {
    if (!bridge) return false;
    std::scoped_lock lock(bridge->mutex);
    return !bridge->discPath.empty();
}

void dusk_vision_bridge_set_portal_eye_matrices(
    DuskVisionBridgeRef bridge,
    int32_t eye,
    const float* viewColMajor16,
    const float* projColMajor16
) {
    if (!bridge || eye < 0 || eye > 1 || !viewColMajor16 || !projColMajor16) return;
    std::scoped_lock lock(bridge->mutex);
    std::memcpy(&bridge->portalView[eye], viewColMajor16, sizeof(simd_float4x4));
    std::memcpy(&bridge->portalProj[eye], projColMajor16, sizeof(simd_float4x4));
    bridge->hasPortalMatrix[eye] = true;
}

void dusk_vision_bridge_clear_portal_eye_matrices(DuskVisionBridgeRef bridge) {
    if (!bridge) return;
    std::scoped_lock lock(bridge->mutex);
    bridge->hasPortalMatrix[0] = false;
    bridge->hasPortalMatrix[1] = false;
}

bool dusk_vision_bridge_render_frame(DuskVisionBridgeRef bridge, double timeSeconds) {
    if (!bridge || !bridge->queue) return false;

    double dt = (bridge->lastTime > 0.0) ? (timeSeconds - bridge->lastTime) : (1.0 / 60.0);
    bridge->lastTime = timeSeconds;
    if (dt > 0.001 && dt < 0.5) {
        double instFps = 1.0 / dt;
        bridge->fps.store(bridge->fps.load() * 0.9 + instFps * 0.1, std::memory_order_release);
    }
    if (!bridge->paused.load(std::memory_order_acquire)) {
        bridge->animTime += std::clamp(dt, 0.0, 0.1);
    }

    @autoreleasepool {
        id<MTLCommandBuffer> cmdBuf = [bridge->queue commandBuffer];
        if (!cmdBuf) return false;

        const int32_t mode = bridge->renderMode.load(std::memory_order_acquire);
        const float aspect = (float)bridge->width / (float)bridge->height;
        const float fovY = 52.0f * (float)M_PI / 180.0f;
        const float nearZ = 0.1f;
        const float farZ = 40.0f;
        const float convergence = 3.0f;
        const bool drawHud = bridge->flatHud.load(std::memory_order_acquire);

        if (mode == DUSK_VISION_MODE_2D) {
            simd_float4x4 view = makeTranslation(0.0f, -0.05f, 0.0f);
            simd_float4x4 proj = makePerspectiveOffAxis(fovY, aspect, nearZ, farZ, 0.0f, convergence);
            bridge->renderEyePass(cmdBuf, 0, view, proj, drawHud);

            // Copy Eye 0 -> Eye 1 so mono 2D mode has identical left & right textures
            id<MTLBlitCommandEncoder> blit = [cmdBuf blitCommandEncoder];
            [blit copyFromTexture:bridge->eyeColor[0]
                      sourceSlice:0
                      sourceLevel:0
                     sourceOrigin:MTLOriginMake(0, 0, 0)
                       sourceSize:MTLSizeMake(bridge->width, bridge->height, 1)
                        toTexture:bridge->eyeColor[1]
                 destinationSlice:0
                 destinationLevel:0
                destinationOrigin:MTLOriginMake(0, 0, 0)];
            [blit endEncoding];
        } else if (mode == DUSK_VISION_MODE_IMMERSIVE_PORTAL) {
            simd_float4x4 v[2], p[2];
            bool hasCustom[2];
            {
                std::scoped_lock lock(bridge->mutex);
                hasCustom[0] = bridge->hasPortalMatrix[0];
                hasCustom[1] = bridge->hasPortalMatrix[1];
                v[0] = bridge->portalView[0];
                v[1] = bridge->portalView[1];
                p[0] = bridge->portalProj[0];
                p[1] = bridge->portalProj[1];
            }
            const float halfIpd = 0.032f * (0.5f + bridge->stereoDepth.load(std::memory_order_acquire));
            for (int eye = 0; eye < 2; ++eye) {
                if (hasCustom[eye]) {
                    bridge->renderEyePass(cmdBuf, eye, v[eye], p[eye], drawHud);
                } else {
                    float eyeX = (eye == 0) ? -halfIpd : halfIpd;
                    simd_float4x4 view = makeTranslation(-eyeX, -0.05f, 0.0f);
                    simd_float4x4 proj = makePerspectiveOffAxis(fovY, aspect, nearZ, farZ, eyeX, convergence);
                    bridge->renderEyePass(cmdBuf, eye, view, proj, drawHud);
                }
            }
        } else {
            // DUSK_VISION_MODE_STEREO_WINDOW: true per-eye off-axis stereo rendering
            const float depth = bridge->stereoDepth.load(std::memory_order_acquire);
            const float halfIpd = 0.065f * std::max(depth, 0.05f);
            for (int eye = 0; eye < 2; ++eye) {
                float eyeX = (eye == 0) ? -halfIpd : halfIpd;
                simd_float4x4 view = makeTranslation(-eyeX, -0.05f, 0.0f);
                simd_float4x4 proj = makePerspectiveOffAxis(fovY, aspect, nearZ, farZ, eyeX, convergence);
                bridge->renderEyePass(cmdBuf, eye, view, proj, drawHud);
            }
        }

        [cmdBuf commit];
        [cmdBuf waitUntilCompleted];
    }

    bridge->frameIndex.fetch_add(1, std::memory_order_release);
    return true;
}

void* dusk_vision_bridge_get_eye_texture(DuskVisionBridgeRef bridge, int32_t eye) {
    if (!bridge || eye < 0 || eye > 1) return nullptr;
    return (__bridge void*)bridge->eyeColor[eye];
}

uint32_t dusk_vision_bridge_get_width(DuskVisionBridgeRef bridge) {
    return bridge ? bridge->width : 0;
}

uint32_t dusk_vision_bridge_get_height(DuskVisionBridgeRef bridge) {
    return bridge ? bridge->height : 0;
}

uint64_t dusk_vision_bridge_get_frame_index(DuskVisionBridgeRef bridge) {
    return bridge ? bridge->frameIndex.load(std::memory_order_acquire) : 0;
}

double dusk_vision_bridge_get_fps(DuskVisionBridgeRef bridge) {
    return bridge ? bridge->fps.load(std::memory_order_acquire) : 0.0;
}

float dusk_vision_bridge_compare_eyes_l1(DuskVisionBridgeRef bridge) {
    if (!bridge || !bridge->eyeColor[0] || !bridge->eyeColor[1]) return 0.0f;

    const uint32_t w = bridge->width;
    const uint32_t h = bridge->height;
    const size_t bytesPerRow = (size_t)w * 8; // RGBA16Float = 8 bytes/pixel
    std::vector<uint16_t> buf0((size_t)w * h * 4);
    std::vector<uint16_t> buf1((size_t)w * h * 4);

    MTLRegion region = MTLRegionMake2D(0, 0, w, h);
    [bridge->eyeColor[0] getBytes:buf0.data() bytesPerRow:bytesPerRow fromRegion:region mipmapLevel:0];
    [bridge->eyeColor[1] getBytes:buf1.data() bytesPerRow:bytesPerRow fromRegion:region mipmapLevel:0];

    auto f16ToF32 = [](uint16_t bits) -> float {
        __fp16 val;
        std::memcpy(&val, &bits, sizeof(bits));
        return (float)val;
    };

    double sumDiff = 0.0;
    uint64_t samples = 0;
    const uint32_t step = 8;
    for (uint32_t y = 0; y < h; y += step) {
        for (uint32_t x = 0; x < w; x += step) {
            size_t idx = ((size_t)y * w + x) * 4;
            for (int c = 0; c < 3; ++c) {
                float a = f16ToF32(buf0[idx + c]);
                float b = f16ToF32(buf1[idx + c]);
                sumDiff += std::fabs(a - b);
            }
            samples += 3;
        }
    }
    return samples > 0 ? (float)(sumDiff / (double)samples) : 0.0f;
}

bool dusk_vision_bridge_save_screenshot(DuskVisionBridgeRef bridge, const char* filePath, bool spatialSideBySide) {
    if (!bridge || !filePath || !bridge->eyeColor[0]) return false;

    const uint32_t w = bridge->width;
    const uint32_t h = bridge->height;
    const uint32_t outW = spatialSideBySide ? (w * 2) : w;
    const size_t srcBytesPerRow = (size_t)w * 8;

    std::vector<uint16_t> eye0((size_t)w * h * 4);
    std::vector<uint16_t> eye1;
    MTLRegion region = MTLRegionMake2D(0, 0, w, h);
    [bridge->eyeColor[0] getBytes:eye0.data() bytesPerRow:srcBytesPerRow fromRegion:region mipmapLevel:0];
    if (spatialSideBySide && bridge->eyeColor[1]) {
        eye1.resize((size_t)w * h * 4);
        [bridge->eyeColor[1] getBytes:eye1.data() bytesPerRow:srcBytesPerRow fromRegion:region mipmapLevel:0];
    }

    auto toByte = [](uint16_t bits) -> uint8_t {
        __fp16 val;
        std::memcpy(&val, &bits, sizeof(bits));
        float f = std::clamp((float)val, 0.0f, 1.0f);
        return (uint8_t)std::lround(f * 255.0f);
    };

    std::vector<uint8_t> rgba((size_t)outW * h * 4);
    for (uint32_t y = 0; y < h; ++y) {
        for (uint32_t x = 0; x < w; ++x) {
            size_t si = ((size_t)y * w + x) * 4;
            size_t di = ((size_t)y * outW + x) * 4;
            rgba[di + 0] = toByte(eye0[si + 0]);
            rgba[di + 1] = toByte(eye0[si + 1]);
            rgba[di + 2] = toByte(eye0[si + 2]);
            rgba[di + 3] = 255;
            if (spatialSideBySide && !eye1.empty()) {
                size_t di2 = ((size_t)y * outW + (w + x)) * 4;
                rgba[di2 + 0] = toByte(eye1[si + 0]);
                rgba[di2 + 1] = toByte(eye1[si + 1]);
                rgba[di2 + 2] = toByte(eye1[si + 2]);
                rgba[di2 + 3] = 255;
            }
        }
    }

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(rgba.data(), outW, h, 8, (size_t)outW * 4, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGImageRef cgImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    if (!cgImg) return false;

    NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:filePath]];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url,
                                                                 (__bridge CFStringRef)UTTypePNG.identifier,
                                                                 1, nil);
    bool ok = false;
    if (dest) {
        CGImageDestinationAddImage(dest, cgImg, nil);
        ok = CGImageDestinationFinalize(dest);
        CFRelease(dest);
    }
    CGImageRelease(cgImg);
    return ok;
}

bool dusk_vision_bridge_ensure_mod_dirs(const char* documentsPath) {
    if (!documentsPath) return false;
    NSString* base = [NSString stringWithUTF8String:documentsPath];
    NSFileManager* fm = [NSFileManager defaultManager];
    NSArray<NSString*>* subdirs = @[@"texture_replacements", @"mods", @"Disc", @"Screenshots"];
    for (NSString* sub in subdirs) {
        NSString* full = [base stringByAppendingPathComponent:sub];
        NSError* err = nil;
        if (![fm createDirectoryAtPath:full withIntermediateDirectories:YES attributes:nil error:&err]) {
            NSLog(@"[DusklightVisionBridge] Failed to create %@: %@", full, err);
            return false;
        }
    }
    return true;
}

} // extern "C"
