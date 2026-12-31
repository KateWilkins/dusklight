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
void dusk_vision_stereo_set_portal_squash(int32_t enabled, float scale);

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
};

struct FrameUniforms {
    simd_float4x4 viewProj;
    simd_float4x4 model;
    simd_float4 lightDir;    // xyz = direction towards the key light (world)
    simd_float4 cameraPos;   // xyz = eye position (world)
    simd_float4 params;      // x = roughness, y = env mip count, z = exposure, w = frontal fill
};

static NSString* const kSceneShaderSource = @R"(
#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float3 position [[attribute(0)]];
    float3 normal   [[attribute(1)]];
};

struct FrameUniforms {
    float4x4 viewProj;
    float4x4 model;
    float4   lightDir;
    float4   cameraPos;
    float4   params;
};

struct VertexOut {
    float4 position [[position]];
    float3 worldNormal;
    float3 worldPos;
    float3 objectPos;     // before the model transform: stable under rotation
    float3 objectNormal;
};

vertex VertexOut dusk_scene_vs(VertexIn in [[stage_in]],
                               constant FrameUniforms& u [[buffer(1)]]) {
    VertexOut out;
    float4 wp = u.model * float4(in.position, 1.0);
    out.worldPos = wp.xyz;
    out.worldNormal = normalize((u.model * float4(in.normal, 0.0)).xyz);
    out.position = u.viewProj * wp;
    out.objectPos = in.position;
    out.objectNormal = in.normal;
    return out;
}

// Gold, metallic = 1: base reflectance (F0) of gold.
constant float3 kGoldF0 = float3(1.0, 0.766, 0.336);
constant float kPi = 3.14159265;

static float dusk_ggx(float ndh, float a) {
    float a2 = a * a;
    float d = ndh * ndh * (a2 - 1.0) + 1.0;
    return a2 / max(kPi * d * d, 1e-6);
}

static float dusk_smith_g1(float ndx, float a) {
    float k = a * 0.5;
    return ndx / max(ndx * (1.0 - k) + k, 1e-5);
}

// Procedural value noise / fbm in object space (stable as the Triforce turns, identical per eye).
static float dusk_hash(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float dusk_noise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = dusk_hash(i);
    float b = dusk_hash(i + float2(1.0, 0.0));
    float c = dusk_hash(i + float2(0.0, 1.0));
    float d = dusk_hash(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static float dusk_fbm(float2 p) {
    float v = 0.0;
    float amp = 0.5;
    for (int i = 0; i < 5; ++i) {
        v += amp * dusk_noise(p);
        p = p * 2.07 + float2(13.1, 7.7);
        amp *= 0.5;
    }
    return v;
}

// Distance from an object-space point (xy) to the nearest edge of the Triforce triangle whose
// centroid is 'c' (side kTriSide). Negative outside.
constant float kTriSide = 0.86;
constant float kTriInRadius = 0.86 * 0.8660254 / 3.0;

static float dusk_tri_edge_distance(float2 p, float2 c) {
    float2 q = p - c;
    // Outward edge normals of an upward equilateral triangle: down, upper-left, upper-right.
    float d0 = kTriInRadius + q.y;
    float d1 = kTriInRadius - dot(q, float2(-0.8660254, 0.5));
    float d2 = kTriInRadius - dot(q, float2( 0.8660254, 0.5));
    return min(d0, min(d1, d2));
}

fragment float4 dusk_scene_fs(VertexOut in [[stage_in]],
                              constant FrameUniforms& u [[buffer(1)]],
                              texturecube<float> env [[texture(0)]]) {
    constexpr sampler envSampler(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float3 N = normalize(in.worldNormal);
    float3 V = normalize(u.cameraPos.xyz - in.worldPos);
    if (dot(N, V) < 0.0) N = -N;
    float3 L = normalize(u.lightDir.xyz);
    float3 H = normalize(L + V);
    float3 R = reflect(-V, N);

    // ---- Procedural worn gold surface, evaluated in object space ----
    float3 op = in.objectPos;
    float3 on = normalize(in.objectNormal);
    float2 p = op.xy;
    // Triangle centroids (must match buildTriforceGeometry).
    float hTri = kTriSide * 0.8660254;
    float dyT = (hTri - kTriSide * 0.03 * 0.8660254) * 0.5; // matches the 3% corner overlap
    float yMid = ((dyT + 2.0 * hTri / 3.0) + (-dyT - hTri / 3.0)) * 0.5;
    float2 cTop = float2(0.0, dyT - yMid);
    float2 cBL = float2(-(kTriSide - kTriSide * 0.03) * 0.5, -dyT - yMid);
    float2 cBR = float2( (kTriSide - kTriSide * 0.03) * 0.5, -dyT - yMid);
    float2 cen = cTop;
    float best = dusk_tri_edge_distance(p, cTop);
    float dBL = dusk_tri_edge_distance(p, cBL);
    float dBR = dusk_tri_edge_distance(p, cBR);
    if (dBL > best) { best = dBL; cen = cBL; }
    if (dBR > best) { best = dBR; cen = cBR; }
    float edgeDist = max(best, 0.0); // metres from the nearest edge of this triangle

    // Mottling: broad patches plus finer grain, slightly stretched like brushed metal.
    float mottle = dusk_fbm(p * 7.0 + float2(3.1, 1.7));
    float grain = dusk_fbm(float2(p.x * 9.0, p.y * 26.0) + 11.0);
    float fine = dusk_noise(float2(p.x * 40.0, p.y * 150.0) + 5.0);
    float patch = clamp((mottle - 0.5) * 2.6 + 0.5, 0.0, 1.0);

    // Wear: concentrated near the edges and on the bevels / side walls, broken up by noise.
    float bevelMask = 1.0 - smoothstep(0.55, 0.92, abs(on.z)); // 0 on front/back faces, 1 on bevels/sides
    float edgeWear = 1.0 - smoothstep(0.0, 0.11, edgeDist);
    float wearNoise = dusk_fbm(p * 16.0 + float2(op.z * 9.0, 4.0));
    float wear = clamp(edgeWear * (0.55 + 1.0 * wearNoise) + bevelMask * (0.45 + 0.7 * wearNoise), 0.0, 1.0);
    // A few darker worn speckles across the faces.
    float speck = smoothstep(0.62, 0.80, dusk_fbm(p * 22.0 + 2.0)) * 0.45;

    float3 goldBright = float3(1.0, 0.80, 0.36);
    float3 goldOchre = float3(0.80, 0.52, 0.16);
    float3 wornTint = float3(0.62, 0.30, 0.10);
    float3 tint = mix(goldOchre, goldBright, patch);
    tint *= 0.92 + 0.22 * (grain - 0.5) + 0.10 * (fine - 0.5);
    tint = mix(tint, wornTint, clamp(wear * 0.8 + speck, 0.0, 0.85));

    float roughness = clamp(u.params.x + (mottle - 0.5) * 0.10 + (grain - 0.5) * 0.06 + wear * 0.18 + speck * 0.1, 0.06, 0.6);
    float a = roughness * roughness;
    float ndl = max(dot(N, L), 0.0);
    float ndv = max(dot(N, V), 1e-3);
    float ndh = max(dot(N, H), 0.0);
    float vdh = max(dot(V, H), 0.0);

    float3 F0 = kGoldF0 * tint;
    float3 F = F0 + (1.0 - F0) * pow(1.0 - vdh, 5.0);
    float D = dusk_ggx(ndh, a);
    float G = dusk_smith_g1(ndl, a) * dusk_smith_g1(ndv, a);
    float3 keySpec = F * (D * G / max(4.0 * ndv * ndl, 1e-4)) * ndl * 3.2;

    // Environment reflection, blurred by roughness through the cube mip chain.
    float lod = roughness * (u.params.y - 1.0);
    float3 envColor = env.sample(envSampler, R, level(lod)).rgb;
    float3 Fr = F0 + (max(float3(1.0 - roughness), F0) - F0) * pow(1.0 - ndv, 5.0);
    float3 reflection = envColor * Fr;

    // Soft fill lights from the front so every front face stays a bright gold at any turn angle.
    float3 L2 = normalize(float3(0.7, -0.2, 0.6));
    float fill = max(dot(N, L2), 0.0) * 0.06;
    float front = max(dot(N, float3(0.0, 0.0, 1.0)), 0.0);
    float3 color = keySpec + reflection + F0 * (fill + front * u.params.w);

    color *= u.params.z;
    // Luminance-preserving Reinhard keeps the gold hue in the highlights. The eye texture is linear,
    // and the compositor applies the display encoding, so no gamma is applied here.
    float lum = dot(color, float3(0.2126, 0.7152, 0.0722));
    color = color / (1.0 + lum);
    return float4(color, 1.0);
}

struct BgOut {
    float4 position [[position]];
    float3 worldPos;
};

vertex BgOut dusk_bg_vs(VertexIn in [[stage_in]],
                        constant FrameUniforms& u [[buffer(1)]]) {
    BgOut out;
    float4 wp = u.model * float4(in.position, 1.0);
    out.worldPos = wp.xyz;
    out.position = u.viewProj * wp;
    return out;
}

// Deep, subtle dark backdrop on a far plane (well behind the convergence plane, so it has
// uncrossed stereo parallax): a soft blue-violet glow behind the Triforce fading to near-black,
// with faint, far-away vertical bands of light.
fragment float4 dusk_bg_fs(BgOut in [[stage_in]]) {
    // Plane is centred at the origin in x/y; map metres to an approximate 0..1 frame.
    float2 p = float2(in.worldPos.x / 16.0 + 0.5, 0.5 - in.worldPos.y / 9.0);
    float2 c = (p - float2(0.5, 0.5)) * float2(1.78, 1.0);
    float r = length(c);
    float3 edge = float3(0.006, 0.007, 0.012);
    float3 centre = float3(0.040, 0.036, 0.070);
    float3 col = mix(centre, edge, smoothstep(0.05, 0.95, r));
    float bands = 0.5 + 0.5 * sin(in.worldPos.x * 6.2831853 / 2.3 + 0.8);
    bands = pow(bands, 6.0);
    float bandFade = smoothstep(0.0, 0.35, r) * (1.0 - smoothstep(0.6, 1.1, r));
    col += float3(0.034, 0.036, 0.052) * bands * bandFade;
    return float4(col, 1.0);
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

static simd_float4x4 makeScale(float s) {
    simd_float4x4 m = matrix_identity_float4x4;
    m.columns[0].x = s;
    m.columns[1].y = s;
    m.columns[2].z = s;
    return m;
}

static simd_float4x4 makeRotationY(float rad) {
    float c = cosf(rad), s = sinf(rad);
    simd_float4x4 m = matrix_identity_float4x4;
    m.columns[0] = simd_make_float4(c, 0, -s, 0);
    m.columns[2] = simd_make_float4(s, 0,  c, 0);
    return m;
}

static constexpr float kTriforceZ = -3.35f;
static constexpr float kBackgroundZ = -16.0f;
static constexpr float kTriforceY = 0.16f;
static constexpr float kTriforceScale = 1.5f;

static inline simd_float3 v3(float x, float y, float z) { return simd_make_float3(x, y, z); }
static inline simd_float4 v4(float x, float y, float z, float w) { return simd_make_float4(x, y, z, w); }
static inline simd_float2 v2(float x, float y) { return simd_make_float2(x, y); }

static void pushTri(std::vector<Vertex3D>& v, simd_float3 a, simd_float3 b, simd_float3 c, simd_float3 n) {
    v.push_back({a, n});
    v.push_back({b, n});
    v.push_back({c, n});
}

// Quad a-b-c-d (in order around the face) with a flat normal.
static void pushQuadN(std::vector<Vertex3D>& v, simd_float3 a, simd_float3 b, simd_float3 c, simd_float3 d, simd_float3 n) {
    pushTri(v, a, b, c, n);
    pushTri(v, a, c, d, n);
}

// One solid upward equilateral triangle of the Triforce: a prism with a small flat bevel
// around the front and back rims. 'centre' is the triangle centroid. Flat per-face normals.
// 'zOffset' shifts the whole triangle in z so overlapping corners of neighbouring triangles never share a plane.
static void pushBevelledTriPrism(std::vector<Vertex3D>& v, simd_float2 centre, float side, float thickness, float bevel, float zOffset) {
    const float h = side * 0.8660254f;
    const float inRadius = h / 3.0f;
    // CCW as seen from the front (+Z): top, bottom-left, bottom-right.
    simd_float2 outer[3] = {
        simd_make_float2(centre.x, centre.y + 2.0f * h / 3.0f),
        simd_make_float2(centre.x - side * 0.5f, centre.y - h / 3.0f),
        simd_make_float2(centre.x + side * 0.5f, centre.y - h / 3.0f),
    };
    const float insetScale = std::max(0.05f, (inRadius - bevel) / inRadius);
    simd_float2 inner[3];
    for (int i = 0; i < 3; ++i) inner[i] = centre + (outer[i] - centre) * insetScale;

    const float zF = thickness * 0.5f;
    const float zB = -thickness * 0.5f;
    const float zFR = zF - bevel;
    const float zBR = zB + bevel;
    auto P = [zOffset](simd_float2 p, float z) { return v3(p.x, p.y, z + zOffset); };

    pushTri(v, P(inner[0], zF), P(inner[1], zF), P(inner[2], zF), v3(0, 0, 1));
    pushTri(v, P(inner[0], zB), P(inner[2], zB), P(inner[1], zB), v3(0, 0, -1));

    for (int i = 0; i < 3; ++i) {
        int j = (i + 1) % 3;
        // Outward side normal of edge i->j for a CCW triangle: rotate the edge by -90 degrees.
        simd_float2 e = outer[j] - outer[i];
        simd_float2 n2 = simd_normalize(simd_make_float2(e.y, -e.x));
        simd_float3 sideN = v3(n2.x, n2.y, 0.0f);

        pushQuadN(v, P(outer[i], zFR), P(outer[j], zFR), P(outer[j], zBR), P(outer[i], zBR), sideN);
        simd_float3 fbN = simd_normalize(sideN + v3(0, 0, 1));
        pushQuadN(v, P(inner[i], zF), P(inner[j], zF), P(outer[j], zFR), P(outer[i], zFR), fbN);
        simd_float3 bbN = simd_normalize(sideN + v3(0, 0, -1));
        pushQuadN(v, P(outer[i], zBR), P(outer[j], zBR), P(inner[j], zB), P(inner[i], zB), bbN);
    }
}

// The classic Triforce: three upward equilateral triangles (top, bottom-left, bottom-right)
// whose corners overlap slightly (about 3% of an edge length), leaving the central inverted
// triangle open but slightly smaller. Each triangle sits at a slightly different z so the
// overlapping corners cannot z-fight. Centred on the origin.
static std::vector<Vertex3D> buildTriforceGeometry() {
    std::vector<Vertex3D> v;
    v.reserve(256);
    const float s = 0.86f;        // side of each small triangle
    const float overlap = s * 0.03f; // corner overlap, about 3% of the edge length
    const float thickness = 0.17f;
    const float bevel = 0.028f;
    const float h = s * 0.8660254f;
    const float dx = (s - overlap) * 0.5f;
    const float dy = (h - overlap * 0.8660254f) * 0.5f;
    const float zStep = 0.004f;

    const float yMid = ((dy + 2.0f * h / 3.0f) + (-dy - h / 3.0f)) * 0.5f;
    pushBevelledTriPrism(v, simd_make_float2(0.0f,  dy - yMid), s, thickness, bevel, zStep);
    pushBevelledTriPrism(v, simd_make_float2(-dx,  -dy - yMid), s, thickness, bevel, 0.0f);
    pushBevelledTriPrism(v, simd_make_float2( dx,  -dy - yMid), s, thickness, bevel, -zStep);
    return v;
}

// Procedural studio environment for the gold reflections: dark surroundings, a bright warm
// key softbox upper left, a narrow cool strip light on the right, a broad cool fill on the left
// and a warm horizon band. Generated at startup; no image assets.
static simd_float3 studioEnvironment(simd_float3 d) {
    d = simd_normalize(d);
    float y = d.y;
    simd_float3 col = simd_mix(v3(0.05f, 0.04f, 0.03f), v3(0.10f, 0.10f, 0.13f), std::clamp(y * 0.5f + 0.5f, 0.0f, 1.0f));
    float horizon = expf(-y * y * 30.0f);
    col += v3(0.30f, 0.22f, 0.12f) * horizon;

    auto spot = [&](simd_float3 dir, float power, float intensity, simd_float3 tint) {
        float c = std::max(simd_dot(d, simd_normalize(dir)), 0.0f);
        col += tint * (powf(c, power) * intensity);
    };
    spot(v3(-0.30f, 0.45f, 0.85f), 14.0f, 5.0f, v3(1.0f, 0.95f, 0.84f));
    spot(v3(0.05f, 0.05f, 1.0f), 2.5f, 0.9f, v3(1.0f, 0.90f, 0.70f));   // broad frontal fill
    spot(v3(0.80f, 0.10f, 0.55f), 120.0f, 9.0f, v3(0.85f, 0.90f, 1.0f));
    spot(v3(-0.85f, -0.10f, 0.35f), 30.0f, 1.6f, v3(0.55f, 0.65f, 0.95f));
    spot(v3(0.15f, 0.30f, -0.95f), 40.0f, 4.0f, v3(1.0f, 0.80f, 0.50f));
    spot(v3(0.0f, -0.8f, 0.6f), 3.0f, 0.9f, v3(0.9f, 0.72f, 0.42f));
    return col;
}

static simd_float3 cubeDirection(int face, float u, float v) {
    switch (face) {
        case 0: return v3( 1.0f, -v, -u);
        case 1: return v3(-1.0f, -v,  u);
        case 2: return v3( u,  1.0f,  v);
        case 3: return v3( u, -1.0f, -v);
        case 4: return v3( u, -v,  1.0f);
        default: return v3(-u, -v, -1.0f);
    }
}

static uint16_t floatToHalf(float f) {
    __fp16 h = (__fp16)f;
    uint16_t bits;
    memcpy(&bits, &h, sizeof(bits));
    return bits;
}

} // namespace

static DuskVisionBridge* g_activeBridge = nullptr;

struct DuskVisionBridge {
    id<MTLDevice> device = nil;
    id<MTLCommandQueue> queue = nil;
    id<MTLRenderPipelineState> scenePipeline = nil;
    id<MTLRenderPipelineState> backgroundPipeline = nil;
    id<MTLDepthStencilState> depthState = nil;
    id<MTLDepthStencilState> backgroundDepthState = nil;

    id<MTLBuffer> triforceVertexBuffer = nil;
    NSUInteger triforceVertexCount = 0;
    id<MTLBuffer> backgroundVertexBuffer = nil;
    id<MTLTexture> environmentCube = nil;
    float environmentMipCount = 1.0f;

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
    // TEMP: Squash world-scale mode for the no-disc placeholder scene.
    bool portalSquash = false;
    float portalSquashScale = 1.0f;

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

        MTLRenderPipelineDescriptor* bgpd = [[MTLRenderPipelineDescriptor alloc] init];
        bgpd.vertexFunction = [lib newFunctionWithName:@"dusk_bg_vs"];
        bgpd.fragmentFunction = [lib newFunctionWithName:@"dusk_bg_fs"];
        bgpd.vertexDescriptor = vd;
        bgpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
        bgpd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        backgroundPipeline = [device newRenderPipelineStateWithDescriptor:bgpd error:&err];
        if (!backgroundPipeline) {
            NSLog(@"[DusklightVisionBridge] Background PSO error: %@", err);
            return false;
        }

        MTLDepthStencilDescriptor* dsd = [[MTLDepthStencilDescriptor alloc] init];
        dsd.depthCompareFunction = MTLCompareFunctionLess;
        dsd.depthWriteEnabled = YES;
        depthState = [device newDepthStencilStateWithDescriptor:dsd];
        MTLDepthStencilDescriptor* bgdsd = [[MTLDepthStencilDescriptor alloc] init];
        bgdsd.depthCompareFunction = MTLCompareFunctionAlways;
        bgdsd.depthWriteEnabled = NO;
        backgroundDepthState = [device newDepthStencilStateWithDescriptor:bgdsd];

        // Large far plane behind the Triforce.
        {
            const float hw = 60.0f, hh = 40.0f, z = kBackgroundZ;
            const simd_float3 n = v3(0, 0, 1);
            Vertex3D bg[6] = {
                {v3(-hw, -hh, z), n}, {v3(hw, -hh, z), n}, {v3(hw, hh, z), n},
                {v3(-hw, -hh, z), n}, {v3(hw, hh, z), n}, {v3(-hw, hh, z), n},
            };
            backgroundVertexBuffer = [device newBufferWithBytes:bg length:sizeof(bg) options:MTLResourceStorageModeShared];
        }

        auto triVerts = buildTriforceGeometry();
        triforceVertexCount = triVerts.size();
        triforceVertexBuffer = [device newBufferWithBytes:triVerts.data()
                                                   length:triVerts.size() * sizeof(Vertex3D)
                                                  options:MTLResourceStorageModeShared];

        if (!buildEnvironmentCube()) {
            NSLog(@"[DusklightVisionBridge] Failed to build the placeholder environment map");
            return false;
        }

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

    bool buildEnvironmentCube() {
        const NSUInteger size = 128;
        MTLTextureDescriptor* cd = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                         size:size
                                                                                    mipmapped:YES];
        cd.usage = MTLTextureUsageShaderRead;
        cd.storageMode = MTLStorageModeShared;
        environmentCube = [device newTextureWithDescriptor:cd];
        if (!environmentCube) return false;

        std::vector<uint16_t> texels(size * size * 4);
        for (int face = 0; face < 6; ++face) {
            for (NSUInteger y = 0; y < size; ++y) {
                for (NSUInteger x = 0; x < size; ++x) {
                    float u = 2.0f * ((float)x + 0.5f) / (float)size - 1.0f;
                    float v = 2.0f * ((float)y + 0.5f) / (float)size - 1.0f;
                    simd_float3 c = studioEnvironment(cubeDirection(face, u, v));
                    size_t i = (y * size + x) * 4;
                    texels[i + 0] = floatToHalf(c.x);
                    texels[i + 1] = floatToHalf(c.y);
                    texels[i + 2] = floatToHalf(c.z);
                    texels[i + 3] = floatToHalf(1.0f);
                }
            }
            [environmentCube replaceRegion:MTLRegionMake2D(0, 0, size, size)
                               mipmapLevel:0
                                     slice:(NSUInteger)face
                                 withBytes:texels.data()
                               bytesPerRow:size * 4 * sizeof(uint16_t)
                             bytesPerImage:size * size * 4 * sizeof(uint16_t)];
        }
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        [blit generateMipmapsForTexture:environmentCube];
        [blit endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        environmentMipCount = (float)environmentCube.mipmapLevelCount;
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

        // Dark backdrop, drawn in screen space at the far plane.
        [enc setRenderPipelineState:backgroundPipeline];
        [enc setDepthStencilState:backgroundDepthState];
        FrameUniforms uBg{};
        uBg.viewProj = simd_mul(projMtx, viewMtx);
        uBg.model = matrix_identity_float4x4;
        [enc setVertexBuffer:backgroundVertexBuffer offset:0 atIndex:0];
        [enc setVertexBytes:&uBg length:sizeof(uBg) atIndex:1];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];

        [enc setRenderPipelineState:scenePipeline];
        [enc setDepthStencilState:depthState];

        simd_float4x4 vp = simd_mul(projMtx, viewMtx);
        // The placeholder views are pure translations, so the eye position is the negated translation.
        simd_float3 camPos = -viewMtx.columns[3].xyz;

        // Large gold Triforce just behind the convergence plane (z = -3 m), so it sits
        // slightly behind the window glass. Slow yaw oscillation keeps the front face visible.
        const float yaw = sinf((float)animTime * 0.45f) * 0.24f;
        const float bob = sinf((float)animTime * 0.9f) * 0.025f;
        simd_float4x4 triModel = simd_mul(makeTranslation(0.0f, kTriforceY + bob, kTriforceZ),
                                          simd_mul(makeRotationY(yaw), makeScale(kTriforceScale)));
        FrameUniforms uTri{};
        uTri.viewProj = vp;
        uTri.model = triModel;
        uTri.lightDir = simd_make_float4(-0.45f, 0.75f, 0.65f, 0.0f);
        uTri.cameraPos = simd_make_float4(camPos.x, camPos.y, camPos.z, 1.0f);
        uTri.params = simd_make_float4(0.22f, environmentMipCount, 1.0f, 0.22f);
        [enc setVertexBuffer:triforceVertexBuffer offset:0 atIndex:0];
        [enc setVertexBytes:&uTri length:sizeof(uTri) atIndex:1];
        [enc setFragmentBytes:&uTri length:sizeof(uTri) atIndex:1];
        [enc setFragmentTexture:environmentCube atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:triforceVertexCount];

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

void dusk_vision_bridge_set_portal_squash(DuskVisionBridgeRef bridge, int32_t enabled, float scale) {
    if (!bridge) return;
    const bool on = enabled != 0 && std::isfinite(scale) && scale > 1e-3f;
    {
        std::scoped_lock lock(bridge->mutex);
        bridge->portalSquash = on;
        bridge->portalSquashScale = on ? scale : 1.0f;
    }
#if defined(DUSK_HAS_NATIVE_ENGINE)
    dusk_vision_stereo_set_portal_squash(on ? 1 : 0, on ? scale : 1.0f);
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
            bool squash = false;
            float squashScale = 1.0f;
            {
                std::scoped_lock lock(bridge->mutex);
                squash = bridge->portalSquash;
                squashScale = bridge->portalSquashScale;
            }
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
                    if (squash && std::abs(squashScale - 1.0f) > 1e-6f) {
                        // TEMP Squash mode, same maths as vision_stereo.cpp: scale the scene by k
                        // about the glass centre (0, 0, -refDistance * mScale), then apply the eye shift.
                        const float k = squashScale;
                        simd_float4x4 squashMtx = matrix_identity_float4x4;
                        squashMtx.columns[0].x = k;
                        squashMtx.columns[1].y = k;
                        squashMtx.columns[2].z = k;
                        squashMtx.columns[3].z = pe[eye].refDistance * mScale * (k - 1.0f);
                        // Eye shift must come after the squash, so the eye offset is not scaled.
                        view = simd_mul(view, squashMtx);
                    }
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
