#include "dusk/vision_stereo.hpp"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <mutex>

namespace dusk::vision {
namespace {

std::atomic<int32_t> g_stereoMode{static_cast<int32_t>(StereoMode::Window2D)};
std::atomic<float> g_stereoDepth{0.1575f};
std::atomic<float> g_convergenceUnits{360.0f};
std::atomic<int> g_currentEye{0};
std::atomic<bool> g_skyboxNoZWrite{false};

std::mutex g_portalMutex;
bool g_hasPortalEye[2] = {false, false};
PortalEyeParams g_portalEye[2] = {};
bool g_hasLatchedPortalEye[2] = {false, false};
PortalEyeParams g_latchedPortalEye[2] = {};
bool g_portalPairLatched = false;
// TEMP: Squash world-scale mode (latched with the eye pair so both eyes agree).
bool g_portalSquash = false;
float g_portalSquashScale = 1.0f;
bool g_latchedPortalSquash = false;
float g_latchedPortalSquashScale = 1.0f;

std::mutex g_callbackMutex;
EyeCallback g_onBeginEye = nullptr;
EyeCallback g_onEndEye = nullptr;
void* g_callbackUserData = nullptr;

float g_baseViewMtx[3][4] = {};
float g_baseProjMtx[4][4] = {};
float g_eyeViewMtx[2][3][4] = {};
float g_eyeProjMtx[2][4][4] = {};
bool g_haveEyeMatrices[2] = {false, false};

void remember_eye_matrices(int eye, const float baseView[3][4], const float baseProj[4][4], const EyeMatrices& out) noexcept {
    std::memcpy(g_baseViewMtx, baseView, sizeof(g_baseViewMtx));
    std::memcpy(g_baseProjMtx, baseProj, sizeof(g_baseProjMtx));
    if (eye == 0 || eye == 1) {
        std::memcpy(g_eyeViewMtx[eye], out.viewMtx, sizeof(out.viewMtx));
        std::memcpy(g_eyeProjMtx[eye], out.projMtx, sizeof(out.projMtx));
        g_haveEyeMatrices[eye] = true;
    }
}

thread_local bool g_hasActiveEyeProjViewMtx = false;
thread_local float g_activeEyeProjViewMtx[4][4] = {};

// Strict behind-the-glass 3D Window disparity budget (half-disparity in NDC at infinity when depth = 1.0).
// Full disparity at infinity = 2 * kMaxWindowHalfDisparityNdc = 0.090 NDC (4.5% of screen width,
// comfortably within human IPD fusion limits on a 1.3-1.6 m window).
constexpr float kMaxWindowHalfDisparityNdc = 0.045f;
constexpr float kWindowConvergenceUnits = 110.0f;
constexpr float kMinPortalRefDistanceUnits = 100.0f;
constexpr float kFallbackNearPlaneUnits = 5.0f;
constexpr float kFallbackFarPlaneUnits = 100000.0f;
constexpr float kMinConvergenceUnits = 80.0f;
constexpr float kMaxConvergenceUnits = 1200.0f;
constexpr float kMinPortalEyeZUnits = 5.0f;

// Extract positive near clip distance from a GameCube/Dolphin C_MTXPerspective matrix:
//   proj[2][2] = -n / (f - n)
//   proj[2][3] = -f * n / (f - n)
// => proj[2][2] - 1 = -f / (f - n)  =>  n = proj[2][3] / (proj[2][2] - 1).
float extract_near_plane(const float baseProj[4][4]) noexcept {
    const float denom = baseProj[2][2] - 1.0f;
    if (std::isfinite(denom) && std::isfinite(baseProj[2][3]) && denom < -1e-6f) {
        const float n = baseProj[2][3] / denom;
        if (std::isfinite(n) && n > 1e-3f) {
            return n;
        }
    }
    return kFallbackNearPlaneUnits;
}

// Extract positive far clip distance from a GameCube/Dolphin C_MTXPerspective matrix:
//   proj[2][3] / proj[2][2] = (-f * n / (f - n)) / (-n / (f - n)) = f.
float extract_far_plane(const float baseProj[4][4], float nearDist) noexcept {
    if (std::isfinite(baseProj[2][2]) && std::isfinite(baseProj[2][3]) && baseProj[2][2] < -1e-7f) {
        const float f = baseProj[2][3] / baseProj[2][2];
        if (std::isfinite(f) && f > nearDist + 1.0f) {
            return f;
        }
    }
    return std::max(kFallbackFarPlaneUnits, nearDist + 1000.0f);
}

// Write Dolphin/GX [-1, 0] depth projection row 2 (C_MTXPerspective / C_MTXFrustum).
void write_gx_depth_row(float projMtx[4][4], float nearZ, float farZ) noexcept {
    const float safeNear = std::max(nearZ, 1e-3f);
    const float safeFar = std::max(farZ, safeNear + 1.0f);
    const float invNF = 1.0f / (safeFar - safeNear);
    projMtx[2][2] = -safeNear * invNF;
    projMtx[2][3] = -(safeFar * safeNear) * invNF;
    projMtx[3][2] = -1.0f;
}

} // namespace

void set_stereo_mode(StereoMode mode) noexcept {
    g_stereoMode.store(static_cast<int32_t>(mode), std::memory_order_release);
}

StereoMode get_stereo_mode() noexcept {
    return static_cast<StereoMode>(g_stereoMode.load(std::memory_order_acquire));
}

void set_stereo_depth(float depth) noexcept {
    g_stereoDepth.store(std::clamp(depth, 0.0f, 1.0f), std::memory_order_release);
}

float get_stereo_depth() noexcept {
    return g_stereoDepth.load(std::memory_order_acquire);
}

void set_convergence_distance(float convergenceUnits) noexcept {
    if (!std::isfinite(convergenceUnits)) return;
    g_convergenceUnits.store(std::clamp(convergenceUnits, kMinConvergenceUnits, kMaxConvergenceUnits),
                             std::memory_order_release);
}

float get_convergence_distance() noexcept {
    return g_convergenceUnits.load(std::memory_order_acquire);
}

bool is_stereo_active() noexcept {
    return get_stereo_mode() != StereoMode::Window2D;
}

bool is_portal_active() noexcept {
    return get_stereo_mode() == StereoMode::ImmersivePortal;
}

int eye_count() noexcept {
    return is_stereo_active() ? 2 : 1;
}

void set_skybox_no_zwrite(bool enabled) noexcept {
    g_skyboxNoZWrite.store(enabled, std::memory_order_release);
}

bool is_skybox_no_zwrite() noexcept {
    return g_skyboxNoZWrite.load(std::memory_order_acquire);
}

void set_portal_eye_params(int eye, const PortalEyeParams& params) noexcept {
    if (eye < 0 || eye > 1) {
        return;
    }
    if (!std::isfinite(params.ex) || !std::isfinite(params.ey) || !std::isfinite(params.ez) ||
        !std::isfinite(params.halfW) || !std::isfinite(params.halfH) || !std::isfinite(params.refDistance)) {
        return;
    }
    std::scoped_lock lock(g_portalMutex);
    g_portalEye[eye] = params;
    g_hasPortalEye[eye] = true;
}

static bool is_valid_portal_eye(const PortalEyeParams& params) noexcept {
    return std::isfinite(params.ex) && std::isfinite(params.ey) && std::isfinite(params.ez) &&
           std::isfinite(params.halfW) && std::isfinite(params.halfH) && std::isfinite(params.refDistance);
}

void set_portal_eye_pair(const PortalEyeParams& left, const PortalEyeParams& right) noexcept {
    if (!is_valid_portal_eye(left) || !is_valid_portal_eye(right)) {
        return;
    }
    std::scoped_lock lock(g_portalMutex);
    g_portalEye[0] = left;
    g_portalEye[1] = right;
    g_hasPortalEye[0] = true;
    g_hasPortalEye[1] = true;
}

void set_portal_squash(bool enabled, float scale) noexcept {
    std::scoped_lock lock(g_portalMutex);
    g_portalSquash = enabled && std::isfinite(scale) && scale > 1e-3f;
    g_portalSquashScale = g_portalSquash ? scale : 1.0f;
}

void latch_portal_eye_pair() noexcept {
    std::scoped_lock lock(g_portalMutex);
    g_latchedPortalSquash = g_portalSquash;
    g_latchedPortalSquashScale = g_portalSquashScale;
    g_latchedPortalEye[0] = g_portalEye[0];
    g_latchedPortalEye[1] = g_portalEye[1];
    g_hasLatchedPortalEye[0] = g_hasPortalEye[0];
    g_hasLatchedPortalEye[1] = g_hasPortalEye[1];
    g_portalPairLatched = g_hasLatchedPortalEye[0] && g_hasLatchedPortalEye[1];
}

void clear_portal_eye_params() noexcept {
    std::scoped_lock lock(g_portalMutex);
    g_hasPortalEye[0] = false;
    g_hasPortalEye[1] = false;
    g_hasLatchedPortalEye[0] = false;
    g_hasLatchedPortalEye[1] = false;
    g_portalPairLatched = false;
    g_portalSquash = false;
    g_portalSquashScale = 1.0f;
    g_latchedPortalSquash = false;
    g_latchedPortalSquashScale = 1.0f;
}

EyeMatrices compute_eye_matrices(int eye, const float baseView[3][4], const float baseProj[4][4]) noexcept {
    EyeMatrices out{};
    std::memcpy(out.viewMtx, baseView, sizeof(out.viewMtx));
    std::memcpy(out.projMtx, baseProj, sizeof(out.projMtx));

    const auto mode = get_stereo_mode();
    if (mode == StereoMode::Window2D || (eye != 0 && eye != 1)) {
        remember_eye_matrices(eye, baseView, baseProj, out);
        return out;
    }

    const float nearDist = extract_near_plane(baseProj);
    const float farDist = extract_far_plane(baseProj, nearDist);

    if (mode == StereoMode::ImmersivePortal) {
        PortalEyeParams p{};
        bool hasPortal = false;
        {
            std::scoped_lock lock(g_portalMutex);
            if (g_portalPairLatched && g_hasLatchedPortalEye[eye]) {
                hasPortal = true;
                p = g_latchedPortalEye[eye];
            } else {
                hasPortal = g_hasPortalEye[eye];
                if (hasPortal) {
                    p = g_portalEye[eye];
                }
            }
        }
        bool squash = false;
        float squashScale = 1.0f;
        if (hasPortal) {
            std::scoped_lock lock(g_portalMutex);
            squash = g_portalPairLatched ? g_latchedPortalSquash : g_portalSquash;
            squashScale = g_portalPairLatched ? g_latchedPortalSquashScale : g_portalSquashScale;
        }
        if (hasPortal) {
            const float halfW = std::max(p.halfW, 1.0f);
            const float halfH = std::max(p.halfH, 1.0f);
            const float ez = std::max(p.ez, kMinPortalEyeZUnits);

            // Keep the portal glass at its reference distance (default 150 u) instead of
            // collapsing it onto TP's near plane. Head lean still shifts Z by ez - refDistance.
            // GX near clip stays at TP's original near plane so close tunnel walls are not sliced.
            const float effectiveRefDist = std::max(p.refDistance, kMinPortalRefDistanceUnits);
            const float zShift = ez - effectiveRefDist;
            if (squash && std::abs(squashScale - 1.0f) > 1e-6f) {
                // TEMP Squash mode: scale the world uniformly by k about the glass centre
                // (0, 0, -G) in TP base camera space, where G = effectiveRefDist:
                //   x' = k x,  y' = k y,  z' = k z + G (k - 1)
                // Points on the glass plane stay on it and move toward its centre by k, so the
                // glass stays the zero-disparity plane and the eye stays anchored (zShift = 0).
                const float k = squashScale;
                const float glassZ = effectiveRefDist;
                for (int c = 0; c < 4; ++c) {
                    out.viewMtx[0][c] = k * baseView[0][c];
                    out.viewMtx[1][c] = k * baseView[1][c];
                    out.viewMtx[2][c] = k * baseView[2][c];
                }
                out.viewMtx[2][3] += glassZ * (k - 1.0f);
            }
            out.viewMtx[0][3] = out.viewMtx[0][3] - p.ex;
            out.viewMtx[1][3] = out.viewMtx[1][3] - p.ey;
            out.viewMtx[2][3] = out.viewMtx[2][3] - zShift;

            const float portalFar = std::max(ez + 10.0f, farDist + std::max(0.0f, zShift));
            std::memset(out.projMtx, 0, sizeof(out.projMtx));
            out.projMtx[0][0] = ez / halfW;
            out.projMtx[0][2] = -p.ex / halfW;
            out.projMtx[1][1] = ez / halfH;
            out.projMtx[1][2] = -p.ey / halfH;
            write_gx_depth_row(out.projMtx, nearDist, portalFar);
            remember_eye_matrices(eye, baseView, baseProj, out);
            return out;
        }
    }

    // 3D Window: keep TP's camera, FOV, and near/far planes (zShift = 0) so narrow
    // crawlspaces are not sliced by a pulled-back near plane. Zero parallax is anchored
    // at convergence C = 110 u. Left eye sign is +1 and the shear is added, matching the
    // existing convention that x_R - x_L >= 0 means behind the glass:
    //   x_R - x_L = 2 * halfDispNdc * (1 - C / d)
    // Geometry closer than C sits slightly in front of the glass; everything beyond C
    // (Link, dialogue, scenery, horizon) stays behind it.
    const float depth = get_stereo_depth();
    const float focalX = baseProj[0][0];
    if (depth > 0.0f && std::isfinite(focalX) && std::abs(focalX) > 1e-5f) {
        const float convergence = kWindowConvergenceUnits;
        const float eyeSign = (eye == 0) ? 1.0f : -1.0f;
        const float halfDispNdc = kMaxWindowHalfDisparityNdc * depth;
        const float halfIpd = (halfDispNdc * convergence) / std::abs(focalX);

        out.viewMtx[0][3] += eyeSign * halfIpd;
        out.projMtx[0][2] += eyeSign * (halfIpd * focalX) / convergence;
    }
    (void)farDist;

    remember_eye_matrices(eye, baseView, baseProj, out);
    return out;
}

void set_active_eye_proj_view_mtx(const float mtx[4][4]) noexcept {
    if (mtx == nullptr) {
        g_hasActiveEyeProjViewMtx = false;
        return;
    }
    std::memcpy(g_activeEyeProjViewMtx, mtx, sizeof(g_activeEyeProjViewMtx));
    g_hasActiveEyeProjViewMtx = true;
}

void clear_active_eye_proj_view_mtx() noexcept {
    g_hasActiveEyeProjViewMtx = false;
}

bool get_active_eye_proj_view_mtx(float out[4][4]) noexcept {
    if (!g_hasActiveEyeProjViewMtx || out == nullptr) {
        return false;
    }
    std::memcpy(out, g_activeEyeProjViewMtx, sizeof(g_activeEyeProjViewMtx));
    return true;
}

void begin_eye_pass(int eye) noexcept {
    g_currentEye.store(eye, std::memory_order_release);
    EyeCallback cb = nullptr;
    void* ud = nullptr;
    {
        std::scoped_lock lock(g_callbackMutex);
        cb = g_onBeginEye;
        ud = g_callbackUserData;
    }
    if (cb != nullptr) {
        cb(eye, ud);
    }
}

void end_eye_pass(int eye) noexcept {
    EyeCallback cb = nullptr;
    void* ud = nullptr;
    {
        std::scoped_lock lock(g_callbackMutex);
        cb = g_onEndEye;
        ud = g_callbackUserData;
    }
    if (cb != nullptr) {
        cb(eye, ud);
    }
}

int current_eye() noexcept {
    return g_currentEye.load(std::memory_order_acquire);
}

void set_eye_callbacks(EyeCallback onBegin, EyeCallback onEnd, void* userData) noexcept {
    std::scoped_lock lock(g_callbackMutex);
    g_onBeginEye = onBegin;
    g_onEndEye = onEnd;
    g_callbackUserData = userData;
}


namespace {

bool invert4(const float m[4][4], float out[4][4]) noexcept {
    float a[4][8];
    for (int r = 0; r < 4; ++r) {
        for (int c = 0; c < 4; ++c) {
            a[r][c] = m[r][c];
            a[r][c + 4] = (r == c) ? 1.0f : 0.0f;
        }
    }
    for (int col = 0; col < 4; ++col) {
        int pivot = col;
        for (int r = col + 1; r < 4; ++r) {
            if (std::fabs(a[r][col]) > std::fabs(a[pivot][col])) pivot = r;
        }
        if (std::fabs(a[pivot][col]) < 1e-8f) return false;
        if (pivot != col) {
            for (int c = 0; c < 8; ++c) std::swap(a[pivot][c], a[col][c]);
        }
        const float div = a[col][col];
        for (int c = 0; c < 8; ++c) a[col][c] /= div;
        for (int r = 0; r < 4; ++r) {
            if (r == col) continue;
            const float f = a[r][col];
            for (int c = 0; c < 8; ++c) a[r][c] -= f * a[col][c];
        }
    }
    for (int r = 0; r < 4; ++r) {
        for (int c = 0; c < 4; ++c) out[r][c] = a[r][c + 4];
    }
    return true;
}

void mul4x3(const float a[4][4], const float b[4][4], float out[4][4]) noexcept {
    float tmp[4][4];
    for (int r = 0; r < 4; ++r) {
        for (int c = 0; c < 4; ++c) {
            tmp[r][c] = a[r][0]*b[0][c] + a[r][1]*b[1][c] + a[r][2]*b[2][c] + a[r][3]*b[3][c];
        }
    }
    std::memcpy(out, tmp, sizeof(tmp));
}

void prefix_times_effect(const float prefix[3][4], const float effect[4][4], float out[4][4]) noexcept {
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 4; ++j) {
            out[i][j] = prefix[i][0]*effect[0][j] + prefix[i][1]*effect[1][j] + prefix[i][2]*effect[2][j] + prefix[i][3]*effect[3][j];
        }
    }
    out[3][0] = 0.0f;
    out[3][1] = 0.0f;
    out[3][2] = 0.0f;
    out[3][3] = 1.0f;
}

} // namespace

bool adjust_view_projmap_tex_mtx(const float baked[3][4], const float effectMtx[4][4],
                                 const float prefix[3][4], int texMtxMode, float out[3][4]) noexcept {
    std::memcpy(out, baked, sizeof(float) * 12);
    if (!is_stereo_active() || baked == nullptr || effectMtx == nullptr || prefix == nullptr || out == nullptr) {
        return false;
    }
    if (texMtxMode != 3 && texMtxMode != 9) {
        return false;
    }
    if (std::fabs(effectMtx[2][2] - (-1.0f)) > 1e-3f || std::fabs(effectMtx[2][3]) > 1e-3f) {
        return false;
    }
    const int eye = current_eye();
    if ((eye != 0 && eye != 1) || !g_haveEyeMatrices[eye]) {
        return false;
    }

    float effectEye[4][4];
    std::memcpy(effectEye, effectMtx, sizeof(effectEye));
    const float baseFx = g_baseProjMtx[0][0];
    const float baseFy = g_baseProjMtx[1][1];
    if (std::fabs(baseFx) > 1e-6f) {
        effectEye[0][2] += (effectMtx[0][0] / baseFx) * (g_eyeProjMtx[eye][0][2] - g_baseProjMtx[0][2]);
    }
    if (std::fabs(baseFy) > 1e-6f) {
        effectEye[1][2] += (effectMtx[1][1] / baseFy) * (g_eyeProjMtx[eye][1][2] - g_baseProjMtx[1][2]);
    }

    float aBase[4][4];
    float aEye[4][4];
    prefix_times_effect(prefix, effectMtx, aBase);
    prefix_times_effect(prefix, effectEye, aEye);
    float invA[4][4];
    if (!invert4(aBase, invA)) {
        return false;
    }

    float baked4[4][4] = {};
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 4; ++c) baked4[r][c] = baked[r][c];
    }
    baked4[3][3] = 1.0f;
    float input[4][4];
    mul4x3(invA, baked4, input);
    for (int r = 0; r < 3; ++r) {
        input[r][3] += g_eyeViewMtx[eye][r][3] - g_baseViewMtx[r][3];
    }
    float result[4][4];
    mul4x3(aEye, input, result);
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 4; ++c) out[r][c] = result[r][c];
    }
    return true;
}

bool rebuild_stereo_view_projmap_tex_mtx(const float effectMtx[4][4], const float prefix[3][4],
                                        int texMtxMode, const float viewInput[3][4], float out[3][4]) noexcept {
    if (!is_stereo_active() || effectMtx == nullptr || prefix == nullptr || viewInput == nullptr || out == nullptr) {
        return false;
    }
    if (texMtxMode != 3 && texMtxMode != 9) {
        return false;
    }
    // C_MTXLightPerspective signature used by TP water: row 2 is (0, 0, -1, 0).
    if (std::fabs(effectMtx[2][2] - (-1.0f)) > 1e-3f || std::fabs(effectMtx[2][3]) > 1e-3f) {
        return false;
    }
    const int eye = current_eye();
    if ((eye != 0 && eye != 1) || !g_haveEyeMatrices[eye]) {
        return false;
    }

    float effectEye[4][4];
    std::memcpy(effectEye, effectMtx, sizeof(effectEye));
    const float baseFx = g_baseProjMtx[0][0];
    const float baseFy = g_baseProjMtx[1][1];
    if (std::fabs(baseFx) > 1e-6f) {
        effectEye[0][2] += (effectMtx[0][0] / baseFx) * (g_eyeProjMtx[eye][0][2] - g_baseProjMtx[0][2]);
    }
    if (std::fabs(baseFy) > 1e-6f) {
        effectEye[1][2] += (effectMtx[1][1] / baseFy) * (g_eyeProjMtx[eye][1][2] - g_baseProjMtx[1][2]);
    }

    // J3DTexMtx::calcTexMtx: J3DMtxProjConcat(prefix, effect) then MTXConcat(..., viewInput).
    float projected[3][4];
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 4; ++j) {
            projected[i][j] = prefix[i][0] * effectEye[0][j] + prefix[i][1] * effectEye[1][j] +
                              prefix[i][2] * effectEye[2][j] + prefix[i][3] * effectEye[3][j];
        }
    }
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 3; ++c) {
            out[r][c] = projected[r][0] * viewInput[0][c] + projected[r][1] * viewInput[1][c] +
                        projected[r][2] * viewInput[2][c];
        }
        out[r][3] = projected[r][0] * viewInput[0][3] + projected[r][1] * viewInput[1][3] +
                    projected[r][2] * viewInput[2][3] + projected[r][3];
    }
    return true;
}

} // namespace dusk::vision

extern "C" {
void dusk_vision_stereo_set_mode(int32_t mode) {
    dusk::vision::set_stereo_mode(static_cast<dusk::vision::StereoMode>(mode));
}

int32_t dusk_vision_stereo_get_mode(void) {
    return static_cast<int32_t>(dusk::vision::get_stereo_mode());
}

void dusk_vision_stereo_set_depth(float depth) {
    dusk::vision::set_stereo_depth(depth);
}

void dusk_vision_stereo_set_convergence(float convergenceUnits) {
    dusk::vision::set_convergence_distance(convergenceUnits);
}

void dusk_vision_stereo_set_portal_eye_params(int32_t eye, float ex, float ey, float ez, float halfW, float halfH, float refDistance) {
    dusk::vision::set_portal_eye_params(eye, dusk::vision::PortalEyeParams{ex, ey, ez, halfW, halfH, refDistance});
}

void dusk_vision_stereo_set_portal_eye_pair(
    float lEx, float lEy, float lEz, float lHalfW, float lHalfH, float lRefDistance,
    float rEx, float rEy, float rEz, float rHalfW, float rHalfH, float rRefDistance) {
    dusk::vision::set_portal_eye_pair(
        dusk::vision::PortalEyeParams{lEx, lEy, lEz, lHalfW, lHalfH, lRefDistance},
        dusk::vision::PortalEyeParams{rEx, rEy, rEz, rHalfW, rHalfH, rRefDistance});
}

void dusk_vision_stereo_set_portal_squash(int32_t enabled, float scale) {
    dusk::vision::set_portal_squash(enabled != 0, scale);
}

void dusk_vision_stereo_clear_portal_eyes(void) {
    dusk::vision::clear_portal_eye_params();
}
}
