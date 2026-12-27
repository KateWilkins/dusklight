#include "DusklightVisionBridge.h"

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOSurface/IOSurfaceRef.h>
#import <CoreVideo/CoreVideo.h>
#include <pthread.h>

#if defined(DUSK_HAS_NATIVE_ENGINE)
extern "C" {
typedef void (*AuroraVisionFrameCallback)(int eye, uint64_t frameIndex, void* userData);
void aurora_vision_configure_offscreen(void* leftIOSurface, void* rightIOSurface, uint32_t width, uint32_t height,
                                       AuroraVisionFrameCallback onFrameReady, void* userData);
void aurora_vision_set_active_eye(int eye);
void aurora_vision_set_paused(bool paused);
void aurora_vision_set_slot_surfaces(int slot, void* leftIOSurface, void* rightIOSurface);
void aurora_vision_sync_render_worker(void);
bool aurora_vision_get_completion_fence(void** outSharedEvent, uint64_t* outValue);

void aurora_vision_set_face_button_layout(int32_t mode);
void dusk_vision_stereo_set_mode(int32_t mode);
int32_t dusk_vision_stereo_get_mode(void);
void dusk_vision_stereo_set_depth(float depth);
void dusk_vision_stereo_set_convergence(float convergenceUnits);
void dusk_vision_stereo_set_portal_eye_params(int32_t eye, float ex, float ey, float ez, float halfW, float halfH, float refDistance);
void dusk_vision_stereo_set_portal_eye_pair(
    float lEx, float lEy, float lEz, float lHalfW, float lHalfH, float lRefDistance,
    float rEx, float rEy, float rEz, float rHalfW, float rHalfH, float rRefDistance);
void dusk_vision_stereo_clear_portal_eyes(void);

int dusklight_vision_run(const char* isoPath, const char* userDir);
void dusklight_vision_request_stop(void);
}
#endif
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <simd/simd.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <mutex>
#include <condition_variable>
#include <chrono>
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
    simd_float4 timeAndMode; // x=time, y=eyeIndex, z=mode, w=unused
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

struct BlitOut {
    float4 position [[position]];
    float2 uv;
};

vertex BlitOut dusk_aurora_blit_vs(uint vid [[vertex_id]]) {
    constexpr float2 pos[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0),
    };
    constexpr float2 uv[3] = {
        float2(0.0, 1.0),
        float2(2.0, 1.0),
        float2(0.0, -1.0),
    };
    BlitOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    out.uv = uv[vid];
    return out;
}

fragment float4 dusk_aurora_blit_fs(BlitOut in [[stage_in]],
                                    texture2d<float> srcTex [[texture(0)]]) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float4 c = srcTex.sample(s, in.uv);
    return float4(c.rgb, 1.0);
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

static DuskVisionBridge* g_activeBridge = nullptr;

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
    id<MTLRenderPipelineState> auroraBlitPipeline = nil;
    static constexpr int kSlots = 3;
    IOSurfaceRef auroraSurface[kSlots][2] = {};
    id<MTLTexture> auroraEyeTex[kSlots][2] = {};
    // Slot ownership. A slot is free when it is not being written by the engine,
    // not the latest published pair, and not being read by a display command buffer.
    std::mutex slotMutex;
    std::condition_variable slotCv;
    bool slotWriting[kSlots] = {};
    int slotReaders[kSlots] = {};
    int latestSlot = -1;
    uint64_t latestPairIndex = 0;
    bool latestStereo = false;
    id<MTLSharedEvent> latestFenceEvent = nil;
    uint64_t latestFenceValue = 0;
    // Signalled by the bridge queue after each blit into eyeColor, so consumers on other
    // queues can wait on the GPU timeline instead of blocking the CPU.
    id<MTLSharedEvent> blitDoneEvent = nil;
    uint64_t blitDoneValue = 0;
    uint64_t blitCompletedValue = 0;
    // Engine pair rate (new finished left/right pairs per second).
    std::atomic<double> engineFps{0.0};
    double pairRateWindowStart = 0.0;
    uint64_t pairRateWindowCount = 0;
    std::atomic<bool> nativeEngineStarted{false};
    std::atomic<bool> nativeEngineExited{false};
    std::atomic<uint64_t> nativeFrameCount{0};
    std::atomic<uint64_t> nativeEyeFrameCount[2] = {{0}, {0}};
    pthread_t nativeThread{};
    bool hasNativeThread = false;

    uint32_t width = 1280;
    uint32_t height = 720;

    std::atomic<int32_t> renderMode{DUSK_VISION_MODE_2D};
    std::atomic<float> stereoDepth{0.525f};
    std::atomic<float> convergenceUnits{360.0f};
    std::atomic<bool> paused{false};
    std::atomic<bool> stopRequested{false};
    std::atomic<uint64_t> frameIndex{0};
    std::atomic<double> fps{60.0};

    double lastTime = 0.0;
    double animTime = 0.0;

    std::mutex mutex;
    std::string discPath;
    struct PortalEye {
        float ex = 0.0f;
        float ey = 0.0f;
        float ez = 145.0f;
        float halfW = 64.0f;
        float halfH = 36.0f;
        float refDistance = 145.0f;
    };
    bool hasPortalEye[2] = {false, false};
    PortalEye portalEye[2] = {};

    bool setupMetal() {
        queue = [device newCommandQueue];
        if (!queue) return false;
        blitDoneEvent = [device newSharedEvent];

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

        MTLRenderPipelineDescriptor* bpd = [[MTLRenderPipelineDescriptor alloc] init];
        bpd.vertexFunction = [lib newFunctionWithName:@"dusk_aurora_blit_vs"];
        bpd.fragmentFunction = [lib newFunctionWithName:@"dusk_aurora_blit_fs"];
        bpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
        auroraBlitPipeline = [device newRenderPipelineStateWithDescriptor:bpd error:&err];
        if (!auroraBlitPipeline) {
            NSLog(@"[DusklightVisionBridge] Aurora blit PSO error: %@", err);
            return false;
        }

        const size_t bpr = ((size_t)width * 4 + 63) & ~((size_t)63);
        MTLTextureDescriptor* auroraDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                              width:width
                                                                                             height:height
                                                                                          mipmapped:NO];
        auroraDesc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        auroraDesc.storageMode = MTLStorageModeShared;

        for (int i = 0; i < 2; ++i) {
            eyeColor[i] = [device newTextureWithDescriptor:colorDesc];
            eyeDepth[i] = [device newTextureWithDescriptor:depthDesc];
            if (!eyeColor[i] || !eyeDepth[i]) return false;

            NSDictionary* surfProps = @{
                (id)kIOSurfaceWidth: @(width),
                (id)kIOSurfaceHeight: @(height),
                (id)kIOSurfaceBytesPerElement: @(4),
                (id)kIOSurfaceBytesPerRow: @(bpr),
                (id)kIOSurfaceAllocSize: @(bpr * height),
                (id)kIOSurfacePixelFormat: @(kCVPixelFormatType_32BGRA),
            };
          for (int slot = 0; slot < kSlots; ++slot) {
            auroraSurface[slot][i] = IOSurfaceCreate((__bridge CFDictionaryRef)surfProps);
            if (!auroraSurface[slot][i]) {
                NSLog(@"[DusklightVisionBridge] Failed to create IOSurface %d", i);
                return false;
            }
            auroraEyeTex[slot][i] = [device newTextureWithDescriptor:auroraDesc iosurface:auroraSurface[slot][i] plane:0];
            if (!auroraEyeTex[slot][i]) {
                NSLog(@"[DusklightVisionBridge] Failed to create IOSurface MTLTexture %d", i);
                return false;
            }
          }
        }
        return true;
    }

    void renderEyePass(id<MTLCommandBuffer> cmdBuf, int eye, simd_float4x4 viewMtx, simd_float4x4 projMtx) {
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
        uEnv.timeAndMode = simd_make_float4((float)animTime, (float)eye, (float)renderMode.load(), 1.0f);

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

        if (hudPipeline && hudVertexBuffer && hudVertexCount > 0) {
            [enc setRenderPipelineState:hudPipeline];
            [enc setDepthStencilState:hudDepthState];
            [enc setVertexBuffer:hudVertexBuffer offset:0 atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:hudVertexCount];
        }

        [enc endEncoding];
    }

    void blitAuroraToEye(id<MTLCommandBuffer> cmdBuf, int slot, int srcEye, int dstEye) {
        if (!auroraBlitPipeline || slot < 0 || !auroraEyeTex[slot][srcEye] || !eyeColor[dstEye]) return;
        MTLRenderPassDescriptor* rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = eyeColor[dstEye];
        rpd.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc = [cmdBuf renderCommandEncoderWithDescriptor:rpd];
        if (!enc) return;
        [enc setRenderPipelineState:auroraBlitPipeline];
        [enc setFragmentTexture:auroraEyeTex[slot][srcEye] atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
    }

    ~DuskVisionBridge() {
#if defined(DUSK_HAS_NATIVE_ENGINE)
        if (nativeEngineStarted.load(std::memory_order_acquire)) {
            dusklight_vision_request_stop();
        }
#endif
        for (int slot = 0; slot < kSlots; ++slot) {
            for (int i = 0; i < 2; ++i) {
                if (auroraSurface[slot][i]) {
                    CFRelease(auroraSurface[slot][i]);
                    auroraSurface[slot][i] = nullptr;
                }
            }
        }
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
    g_activeBridge = b;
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
    if (g_activeBridge == bridge) g_activeBridge = nullptr;
    delete bridge;
}

void dusk_vision_bridge_encode_consumer_wait(DuskVisionBridgeRef bridge, void* mtlCommandBuffer) {
    if (!bridge || !mtlCommandBuffer || !bridge->blitDoneEvent) return;
    id<MTLCommandBuffer> cmdBuf = (__bridge id<MTLCommandBuffer>)mtlCommandBuffer;
    const uint64_t v = bridge->blitDoneValue;
    if (v == 0) return;
    [cmdBuf encodeWaitForEvent:bridge->blitDoneEvent value:v];
}

void* dusk_vision_bridge_make_screenshot_command_buffer(
    DuskVisionBridgeRef bridge,
    void* leftMtlBuffer,
    void* rightMtlBuffer,
    uint32_t bytesPerRow,
    uint32_t byteCount
) {
    if (!bridge || !bridge->queue || !bridge->eyeColor[0] || !leftMtlBuffer) return nullptr;
    id<MTLBuffer> leftBuf = (__bridge id<MTLBuffer>)leftMtlBuffer;
    id<MTLBuffer> rightBuf = rightMtlBuffer ? (__bridge id<MTLBuffer>)rightMtlBuffer : nil;
    if (rightBuf && !bridge->eyeColor[1]) return nullptr;

    id<MTLCommandBuffer> cmdBuf = [bridge->queue commandBuffer];
    if (!cmdBuf) return nullptr;
    id<MTLBlitCommandEncoder> blit = [cmdBuf blitCommandEncoder];
    if (!blit) return nullptr;

    const MTLSize size = MTLSizeMake(bridge->width, bridge->height, 1);
    const MTLOrigin origin = MTLOriginMake(0, 0, 0);
    [blit copyFromTexture:bridge->eyeColor[0]
              sourceSlice:0
              sourceLevel:0
             sourceOrigin:origin
               sourceSize:size
                 toBuffer:leftBuf
        destinationOffset:0
   destinationBytesPerRow:bytesPerRow
 destinationBytesPerImage:byteCount];
    if (rightBuf) {
        [blit copyFromTexture:bridge->eyeColor[1]
                  sourceSlice:0
                  sourceLevel:0
                 sourceOrigin:origin
                   sourceSize:size
                     toBuffer:rightBuf
            destinationOffset:0
       destinationBytesPerRow:bytesPerRow
     destinationBytesPerImage:byteCount];
    }
    [blit endEncoding];
    return (__bridge_retained void*)cmdBuf;
}

void dusk_vision_bridge_set_render_mode(DuskVisionBridgeRef bridge, int32_t mode) {
    if (!bridge) return;
    bridge->renderMode.store(mode, std::memory_order_release);
#if defined(DUSK_HAS_NATIVE_ENGINE)
    dusk_vision_stereo_set_mode(mode);
#endif
}

int32_t dusk_vision_bridge_get_render_mode(DuskVisionBridgeRef bridge) {
    return bridge ? bridge->renderMode.load(std::memory_order_acquire) : DUSK_VISION_MODE_2D;
}

void dusk_vision_bridge_set_stereo_params(DuskVisionBridgeRef bridge, float stereoDepth, float convergenceUnits) {
    if (!bridge) return;
    float clampedDepth = std::clamp(stereoDepth, 0.0f, 1.0f);
    float clampedConv = std::isfinite(convergenceUnits) ? std::clamp(convergenceUnits, 80.0f, 1200.0f) : 360.0f;
    bridge->stereoDepth.store(clampedDepth, std::memory_order_release);
    bridge->convergenceUnits.store(clampedConv, std::memory_order_release);
#if defined(DUSK_HAS_NATIVE_ENGINE)
    dusk_vision_stereo_set_depth(clampedDepth);
    dusk_vision_stereo_set_convergence(clampedConv);
#endif
}

void dusk_vision_bridge_set_paused(DuskVisionBridgeRef bridge, bool paused) {
    if (!bridge) return;
    bridge->paused.store(paused, std::memory_order_release);
#if defined(DUSK_HAS_NATIVE_ENGINE)
    aurora_vision_set_paused(paused);
#endif
}

bool dusk_vision_bridge_is_paused(DuskVisionBridgeRef bridge) {
    return bridge ? bridge->paused.load(std::memory_order_acquire) : false;
}

void dusk_vision_bridge_request_stop(DuskVisionBridgeRef bridge) {
    if (!bridge) return;
    bridge->stopRequested.store(true, std::memory_order_release);
    bridge->paused.store(true, std::memory_order_release);
#if defined(DUSK_HAS_NATIVE_ENGINE)
    dusklight_vision_request_stop();
#endif
}

bool dusk_vision_bridge_is_stop_requested(DuskVisionBridgeRef bridge) {
    return bridge ? bridge->stopRequested.load(std::memory_order_acquire) : false;
}

bool dusk_vision_bridge_is_engine_stopped(DuskVisionBridgeRef bridge) {
    if (!bridge) return true;
    if (!bridge->nativeEngineStarted.load(std::memory_order_acquire)) {
        return true;
    }
    return bridge->nativeEngineExited.load(std::memory_order_acquire);
}

#if defined(DUSK_HAS_NATIVE_ENGINE)
struct NativeThreadLaunchArgs {
    DuskVisionBridge* bridge;
    std::string isoPath;
    std::string userDir;
};

static void onAuroraVisionFrameReady(int eye, uint64_t frameIndex, void* userData) {
    auto* bridge = static_cast<DuskVisionBridge*>(userData);
    if (!bridge) return;
    const int idx = (eye == 1) ? 1 : 0;
    bridge->nativeEyeFrameCount[idx].fetch_add(1, std::memory_order_release);
    // nativeFrameCount (finished pairs) is updated by dusk_vision_bridge_publish_pair.
    (void)frameIndex;
}

static void* duskNativeEngineThreadMain(void* arg) {
    std::unique_ptr<NativeThreadLaunchArgs> args(static_cast<NativeThreadLaunchArgs*>(arg));
    DuskVisionBridge* bridge = args->bridge;
    @autoreleasepool {
        NSLog(@"[DusklightVisionBridge] Starting native Twilight Princess engine with disc: %s", args->isoPath.c_str());
        int rc = dusklight_vision_run(args->isoPath.c_str(), args->userDir.c_str());
        NSLog(@"[DusklightVisionBridge] Native Twilight Princess engine exited with code %d", rc);
    }
    if (bridge) {
        bridge->nativeEngineExited.store(true, std::memory_order_release);
    }
    return nullptr;
}
#endif

bool dusk_vision_bridge_is_engine_started(DuskVisionBridgeRef bridge) {
    return bridge ? bridge->nativeEngineStarted.load(std::memory_order_acquire) : false;
}

bool dusk_vision_bridge_set_disc_path(DuskVisionBridgeRef bridge, const char* path) {
    if (!bridge) {
        NSLog(@"[DusklightVisionBridge] set_disc_path called with a null bridge");
        return false;
    }
    std::string discStr = (path != nullptr) ? std::string(path) : std::string();
    if (discStr.empty()) {
        NSLog(@"[DusklightVisionBridge] set_disc_path called with an empty disc path");
        return false;
    }
    {
        std::scoped_lock lock(bridge->mutex);
        bridge->discPath = discStr;
    }
#if defined(DUSK_HAS_NATIVE_ENGINE)
    if (bridge->nativeEngineStarted.load(std::memory_order_acquire)) {
        // The engine thread is a one-shot per process: the new disc is recorded and loads on relaunch.
        NSLog(@"[DusklightVisionBridge] Native engine already started; disc %s loads on next launch", discStr.c_str());
        return true;
    }
    NSString* nsPath = [NSString stringWithUTF8String:discStr.c_str()];
    if (nsPath == nil || ![[NSFileManager defaultManager] isReadableFileAtPath:nsPath]) {
        NSLog(@"[DusklightVisionBridge] Disc image is missing or not readable, native engine not started: %s", discStr.c_str());
        return false;
    }
    bool expected = false;
    if (!bridge->nativeEngineStarted.compare_exchange_strong(expected, true)) {
        return true;
    }
    for (int slot = 1; slot < DuskVisionBridge::kSlots; ++slot) {
        aurora_vision_set_slot_surfaces(slot, bridge->auroraSurface[slot][0], bridge->auroraSurface[slot][1]);
    }
    aurora_vision_configure_offscreen(
        bridge->auroraSurface[0][0],
        bridge->auroraSurface[0][1],
        bridge->width,
        bridge->height,
        &onAuroraVisionFrameReady,
        bridge
    );
    dusk_vision_stereo_set_mode(bridge->renderMode.load(std::memory_order_acquire));
    dusk_vision_stereo_set_depth(bridge->stereoDepth.load(std::memory_order_acquire));
    dusk_vision_stereo_set_convergence(bridge->convergenceUnits.load(std::memory_order_acquire));

    NSArray<NSURL*>* urls = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask];
    std::string userDir = urls.firstObject ? std::string(urls.firstObject.path.UTF8String) : std::string();

    auto* launchArgs = new NativeThreadLaunchArgs{bridge, discStr, userDir};
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 8 * 1024 * 1024);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    const int rc = pthread_create(&bridge->nativeThread, &attr, &duskNativeEngineThreadMain, launchArgs);
    pthread_attr_destroy(&attr);
    if (rc != 0) {
        delete launchArgs;
        bridge->nativeEngineStarted.store(false, std::memory_order_release);
        NSLog(@"[DusklightVisionBridge] pthread_create for the native engine failed (%d) for disc: %s", rc, discStr.c_str());
        return false;
    }
    bridge->hasNativeThread = true;
    return true;
#else
    NSLog(@"[DusklightVisionBridge] Built without the native engine; cannot start disc: %s", discStr.c_str());
    return false;
#endif
}

bool dusk_vision_bridge_has_disc(DuskVisionBridgeRef bridge) {
    if (!bridge) return false;
    std::scoped_lock lock(bridge->mutex);
    return !bridge->discPath.empty();
}

bool dusk_vision_bridge_is_native_game_running(DuskVisionBridgeRef bridge) {
    return bridge ? bridge->nativeEngineStarted.load(std::memory_order_acquire) : false;
}

uint64_t dusk_vision_bridge_get_native_frame_count(DuskVisionBridgeRef bridge) {
    return bridge ? bridge->nativeFrameCount.load(std::memory_order_acquire) : 0;
}

void dusk_vision_bridge_set_portal_eye_params(
    DuskVisionBridgeRef bridge,
    int32_t eye,
    float ex,
    float ey,
    float ez,
    float halfW,
    float halfH,
    float refDistance
) {
    if (!bridge || eye < 0 || eye > 1) return;
    {
        std::scoped_lock lock(bridge->mutex);
        bridge->portalEye[eye] = DuskVisionBridge::PortalEye{ex, ey, ez, halfW, halfH, refDistance};
        bridge->hasPortalEye[eye] = true;
    }
#if defined(DUSK_HAS_NATIVE_ENGINE)
    dusk_vision_stereo_set_portal_eye_params(eye, ex, ey, ez, halfW, halfH, refDistance);
#endif
}

void dusk_vision_bridge_set_portal_eye_pair(
    DuskVisionBridgeRef bridge,
    float lEx, float lEy, float lEz, float lHalfW, float lHalfH, float lRefDistance,
    float rEx, float rEy, float rEz, float rHalfW, float rHalfH, float rRefDistance
) {
    if (!bridge) return;
    {
        std::scoped_lock lock(bridge->mutex);
        bridge->portalEye[0] = DuskVisionBridge::PortalEye{lEx, lEy, lEz, lHalfW, lHalfH, lRefDistance};
        bridge->portalEye[1] = DuskVisionBridge::PortalEye{rEx, rEy, rEz, rHalfW, rHalfH, rRefDistance};
        bridge->hasPortalEye[0] = true;
        bridge->hasPortalEye[1] = true;
    }
#if defined(DUSK_HAS_NATIVE_ENGINE)
    dusk_vision_stereo_set_portal_eye_pair(
        lEx, lEy, lEz, lHalfW, lHalfH, lRefDistance,
        rEx, rEy, rEz, rHalfW, rHalfH, rRefDistance
    );
#endif
}

void dusk_vision_bridge_clear_portal_eye_params(DuskVisionBridgeRef bridge) {
    if (!bridge) return;
    {
        std::scoped_lock lock(bridge->mutex);
        bridge->hasPortalEye[0] = false;
        bridge->hasPortalEye[1] = false;
    }
#if defined(DUSK_HAS_NATIVE_ENGINE)
    dusk_vision_stereo_clear_portal_eyes();
#endif
}


#if defined(DUSK_HAS_NATIVE_ENGINE)
extern "C" int dusk_vision_bridge_acquire_write_slot(void) {
    DuskVisionBridge* b = g_activeBridge;
    if (!b) return 0;
    std::unique_lock lock(b->slotMutex);
    auto isFree = [&](int i) {
        return !b->slotWriting[i] && b->slotReaders[i] == 0 && i != b->latestSlot;
    };
    auto findFree = [&]() -> int {
        for (int i = 0; i < DuskVisionBridge::kSlots; ++i) {
            if (isFree(i)) return i;
        }
        return -1;
    };
    int slot = findFree();
    if (slot < 0) {
        b->slotCv.wait_for(lock, std::chrono::milliseconds(100), [&] { return findFree() >= 0; });
        slot = findFree();
    }
    if (slot >= 0) b->slotWriting[slot] = true;
    return slot;
}

extern "C" void dusk_vision_bridge_publish_pair(int slot, int stereo) {
    DuskVisionBridge* b = g_activeBridge;
    if (!b || slot < 0 || slot >= DuskVisionBridge::kSlots) return;
    // Make sure Dawn's render worker has executed the presents (and EndAccess, which
    // records the completion fence) before reading the fence.
    aurora_vision_sync_render_worker();
    void* ev = nullptr;
    uint64_t val = 0;
    aurora_vision_get_completion_fence(&ev, &val);
    const double now = std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
    {
        std::unique_lock lock(b->slotMutex);
        b->slotWriting[slot] = false;
        if (stereo < 0) {
            // Frame skipped: free the slot without publishing.
            lock.unlock();
            b->slotCv.notify_all();
            return;
        }
        b->latestSlot = slot;
        b->latestStereo = stereo != 0;
        b->latestPairIndex++;
        b->latestFenceEvent = ev ? (__bridge id<MTLSharedEvent>)ev : nil;
        b->latestFenceValue = val;
        b->nativeFrameCount.store(b->latestPairIndex, std::memory_order_release);
        if (b->pairRateWindowStart == 0.0) {
            b->pairRateWindowStart = now;
            b->pairRateWindowCount = 0;
        } else {
            b->pairRateWindowCount++;
            const double elapsed = now - b->pairRateWindowStart;
            if (elapsed >= 0.5) {
                b->engineFps.store((double)b->pairRateWindowCount / elapsed, std::memory_order_release);
                b->pairRateWindowStart = now;
                b->pairRateWindowCount = 0;
            }
        }
    }
    b->slotCv.notify_all();
}
#endif

bool dusk_vision_bridge_render_frame(DuskVisionBridgeRef bridge, double timeSeconds) {
    if (!bridge || !bridge->queue) return false;
    if (bridge->stopRequested.load(std::memory_order_acquire)) return false;

    double dt = (bridge->lastTime > 0.0) ? (timeSeconds - bridge->lastTime) : (1.0 / 60.0);
    bridge->lastTime = timeSeconds;
    if (!bridge->paused.load(std::memory_order_acquire)) {
        bridge->animTime += std::clamp(dt, 0.0, 0.1);
    }

    @autoreleasepool {
        id<MTLCommandBuffer> cmdBuf = [bridge->queue commandBuffer];
        if (!cmdBuf) return false;

        const int32_t mode = bridge->renderMode.load(std::memory_order_acquire);
        if (bridge->nativeEngineStarted.load(std::memory_order_acquire) &&
            bridge->nativeFrameCount.load(std::memory_order_acquire) > 0) {
            int slot;
            bool pairStereo;
            {
                std::scoped_lock lock(bridge->slotMutex);
                slot = bridge->latestSlot;
                pairStereo = bridge->latestStereo;
            }
            if (slot < 0) return false;
            id<MTLSharedEvent> fenceEvent = nil;
            uint64_t fenceValue = 0;
            uint64_t pairIndex = 0;
            {
                std::scoped_lock lock(bridge->slotMutex);
                bridge->slotReaders[slot]++;
                fenceEvent = bridge->latestFenceEvent;
                fenceValue = bridge->latestFenceValue;
                pairIndex = bridge->latestPairIndex;
            }
            if (fenceEvent) {
                // GPU wait: do not read the slot until Dawn has finished writing this pair.
                [cmdBuf encodeWaitForEvent:fenceEvent value:fenceValue];
            }
            (void)pairIndex;
            bridge->blitAuroraToEye(cmdBuf, slot, 0, 0);
            const bool stereoHasRight = (mode != DUSK_VISION_MODE_2D) && pairStereo;
            bridge->blitAuroraToEye(cmdBuf, slot, stereoHasRight ? 1 : 0, 1);
            const uint64_t signalValue = ++bridge->blitDoneValue;
            if (bridge->blitDoneEvent) {
                [cmdBuf encodeSignalEvent:bridge->blitDoneEvent value:signalValue];
            }
            {
                DuskVisionBridge* b = bridge;
                const int heldSlot = slot;
                [cmdBuf addCompletedHandler:^(id<MTLCommandBuffer> _Nonnull) {
                    std::scoped_lock lock(b->slotMutex);
                    b->slotReaders[heldSlot]--;
                    if (signalValue > b->blitCompletedValue) b->blitCompletedValue = signalValue;
                    b->slotCv.notify_all();
                }];
            }
            [cmdBuf commit];
            // No waitUntilCompleted on the display path. The blit signals blitDoneEvent, and
            // consumers on their own queues encode a GPU wait on it before sampling eyeColor.
            uint64_t fidx = bridge->frameIndex.fetch_add(1, std::memory_order_release) + 1;
            if (false && stereoHasRight && (fidx == 360 || fidx == 750 || fidx == 1100)) {
                float l1 = dusk_vision_bridge_compare_eyes_l1(bridge);
                NSLog(@"[DusklightVisionBridge] Live Twilight Princess stereo proof frame=%llu L1=%.6f leftFrames=%llu rightFrames=%llu",
                      (unsigned long long)fidx, l1,
                      (unsigned long long)bridge->nativeEyeFrameCount[0].load(),
                      (unsigned long long)bridge->nativeEyeFrameCount[1].load());
                const char* dumpPath = getenv("DUSKLIGHT_DUMP_STEREO_PNG");
                if (dumpPath && dumpPath[0] != '\0') {
                    bool saved = dusk_vision_bridge_save_screenshot(bridge, dumpPath, true);
                    NSLog(@"[DusklightVisionBridge] Saved live stereo SBS PNG to %s (ok=%d)", dumpPath, saved ? 1 : 0);
                }
            }
            return true;
        }
        const float aspect = (float)bridge->width / (float)bridge->height;
        const float fovY = 52.0f * (float)M_PI / 180.0f;
        const float nearZ = 0.1f;
        const float farZ = 40.0f;
        const float convergence = 3.0f;

        if (mode == DUSK_VISION_MODE_2D) {
            simd_float4x4 view = makeTranslation(0.0f, -0.05f, 0.0f);
            simd_float4x4 proj = makePerspectiveOffAxis(fovY, aspect, nearZ, farZ, 0.0f, convergence);
            bridge->renderEyePass(cmdBuf, 0, view, proj);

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
            DuskVisionBridge::PortalEye pe[2];
            bool hasCustom[2];
            {
                std::scoped_lock lock(bridge->mutex);
                hasCustom[0] = bridge->hasPortalEye[0];
                hasCustom[1] = bridge->hasPortalEye[1];
                pe[0] = bridge->portalEye[0];
                pe[1] = bridge->portalEye[1];
            }
            const float halfIpd = 0.032f * (0.5f + bridge->stereoDepth.load(std::memory_order_acquire));
            for (int eye = 0; eye < 2; ++eye) {
                if (hasCustom[eye]) {
                    // Fallback Metal scene is in metres (~1/100 TP units), standard Metal [0,1] depth.
                    const float hw = std::max(pe[eye].halfW, 1.0f);
                    const float hh = std::max(pe[eye].halfH, 1.0f);
                    const float ez = std::max(pe[eye].ez, 5.0f);
                    const float mScale = 0.01f;
                    simd_float4x4 view = makeTranslation(
                        -pe[eye].ex * mScale,
                        -0.05f - pe[eye].ey * mScale,
                        -(ez - pe[eye].refDistance) * mScale
                    );
                    simd_float4x4 proj{};
                    proj.columns[0] = simd_make_float4(ez / hw, 0, 0, 0);
                    proj.columns[1] = simd_make_float4(0, ez / hh, 0, 0);
                    proj.columns[2] = simd_make_float4(-pe[eye].ex / hw, -pe[eye].ey / hh, farZ / (nearZ - farZ), -1.0f);
                    proj.columns[3] = simd_make_float4(0, 0, (farZ * nearZ) / (nearZ - farZ), 0);
                    bridge->renderEyePass(cmdBuf, eye, view, proj);
                } else {
                    float eyeX = (eye == 0) ? -halfIpd : halfIpd;
                    simd_float4x4 view = makeTranslation(-eyeX, -0.05f, 0.0f);
                    simd_float4x4 proj = makePerspectiveOffAxis(fovY, aspect, nearZ, farZ, eyeX, convergence);
                    bridge->renderEyePass(cmdBuf, eye, view, proj);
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
                bridge->renderEyePass(cmdBuf, eye, view, proj);
            }
        }

        const uint64_t signalValue = ++bridge->blitDoneValue;
        if (bridge->blitDoneEvent) {
            [cmdBuf encodeSignalEvent:bridge->blitDoneEvent value:signalValue];
        }
        [cmdBuf commit];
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
    if (!bridge) return 0.0;
    if (bridge->nativeEngineStarted.load(std::memory_order_acquire)) {
        // New finished engine frame pairs per second, not display refresh ticks.
        return bridge->engineFps.load(std::memory_order_acquire);
    }
    return bridge->fps.load(std::memory_order_acquire);
}

float dusk_vision_bridge_compare_eyes_l1(DuskVisionBridgeRef bridge) {
    if (!bridge || !bridge->eyeColor[0] || !bridge->eyeColor[1]) return 0.0f;

    // Synchronize with all prior GPU writes on bridge->queue before CPU texture readback.
    @autoreleasepool {
        if (bridge->queue) {
            id<MTLCommandBuffer> syncBuf = [bridge->queue commandBuffer];
            if (syncBuf) {
                [syncBuf commit];
                [syncBuf waitUntilCompleted];
            }
        }
    }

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

    @autoreleasepool {
        if (bridge->queue) {
            id<MTLCommandBuffer> syncBuf = [bridge->queue commandBuffer];
            if (syncBuf) {
                [syncBuf commit];
                [syncBuf waitUntilCompleted];
            }
        }
    }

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

void dusk_vision_bridge_set_face_button_layout(int32_t mode) {
#if defined(DUSK_HAS_NATIVE_ENGINE)
    aurora_vision_set_face_button_layout(mode);
#else
    (void)mode;
#endif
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
