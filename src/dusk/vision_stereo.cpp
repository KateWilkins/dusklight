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

std::mutex g_portalMutex;
bool g_hasPortalEye[2] = {false, false};
PortalEyeParams g_portalEye[2] = {};
bool g_hasLatchedPortalEye[2] = {false, false};
PortalEyeParams g_latchedPortalEye[2] = {};
bool g_portalPairLatched = false;

std::mutex g_callbackMutex;
EyeCallback g_onBeginEye = nullptr;
EyeCallback g_onEndEye = nullptr;
void* g_callbackUserData = nullptr;

thread_local bool g_hasActiveEyeProjViewMtx = false;
thread_local float g_activeEyeProjViewMtx[4][4] = {};

// Strict behind-the-glass 3D Window disparity budget (half-disparity in NDC at infinity when depth = 1.0).
// Full disparity at infinity = 2 * kMaxWindowHalfDisparityNdc = 0.090 NDC (4.5% of screen width,
// comfortably within human IPD fusion limits on a 1.3-1.6 m window).
constexpr float kMaxWindowHalfDisparityNdc = 0.045f;
constexpr float kFallbackNearPlaneUnits = 5.0f;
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

void latch_portal_eye_pair() noexcept {
    std::scoped_lock lock(g_portalMutex);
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
}

EyeMatrices compute_eye_matrices(int eye, const float baseView[3][4], const float baseProj[4][4]) noexcept {
    EyeMatrices out{};
    std::memcpy(out.viewMtx, baseView, sizeof(out.viewMtx));
    std::memcpy(out.projMtx, baseProj, sizeof(out.projMtx));

    const auto mode = get_stereo_mode();
    if (mode == StereoMode::Window2D || (eye != 0 && eye != 1)) {
        return out;
    }

    const float nearDist = extract_near_plane(baseProj);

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
        if (hasPortal) {
            const float halfW = std::max(p.halfW, 1.0f);
            const float halfH = std::max(p.halfH, 1.0f);
            const float ez = std::max(p.ez, kMinPortalEyeZUnits);

            // Strictly behind-the-glass invariant: never allow the portal glass plane to sit
            // deeper into the scene than the camera's near clip plane (effectiveRefDist <= nearDist).
            // For any visible vertex (z_view = -d <= -nearDist), d - effectiveRefDist >= 0, so
            // disparity is strictly uncrossed (behind the glass, zero pop-out).
            const float effectiveRefDist = std::min(p.refDistance, nearDist);
            out.viewMtx[0][3] = baseView[0][3] - p.ex;
            out.viewMtx[1][3] = baseView[1][3] - p.ey;
            out.viewMtx[2][3] = baseView[2][3] - (ez - effectiveRefDist);

            // Pure 6-parameter Kooima off-axis frustum for the portal rectangle
            // [-halfW - ex, +halfW - ex] x [-halfH - ey, +halfH - ey] at distance ez,
            // formatted in GX [-1, 0] depth (preserving TP's exact near/far planes in row 2
            // so Aurora's UseReversedZ negation yields [+1, 0] reversed-Z and all 5 GXSetProjection
            // calls in m_Do_graphic.cpp preserve the frustum cleanly).
            std::memset(out.projMtx, 0, sizeof(out.projMtx));
            out.projMtx[0][0] = ez / halfW;
            out.projMtx[0][2] = -p.ex / halfW;
            out.projMtx[1][1] = ez / halfH;
            out.projMtx[1][2] = -p.ey / halfH;
            out.projMtx[2][2] = baseProj[2][2];
            out.projMtx[2][3] = baseProj[2][3];
            out.projMtx[3][2] = -1.0f;
            return out;
        }
    }

    // Strict behind-the-glass off-axis stereo frustum for 3D Window (Per-Eye) mode:
    // Anchor zero-parallax at the camera's near clip plane (zeroParallaxDist = nearDist) so
    // every visible vertex (z_v = -d <= -nearDist) satisfies:
    //   x_ndc_right - x_ndc_left = 2 * halfDispNdc * (1 - nearDist / d) >= 0.
    // All 3D geometry sits strictly behind the window glass (zero pop-out), while 2D HUD and
    // dialogue boxes sit cleanly on the glass at 0 px disparity with zero occlusion conflict.
    const float depth = get_stereo_depth();
    const float focalX = baseProj[0][0];
    if (depth > 0.0f && std::isfinite(focalX) && std::abs(focalX) > 1e-5f) {
        const float eyeSign = (eye == 0) ? 1.0f : -1.0f;
        const float halfDispNdc = kMaxWindowHalfDisparityNdc * depth;
        const float halfIpd = (halfDispNdc * nearDist) / std::abs(focalX);
        out.viewMtx[0][3] += eyeSign * halfIpd;
        out.projMtx[0][2] += eyeSign * (halfIpd * focalX) / nearDist;
    }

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

void dusk_vision_stereo_clear_portal_eyes(void) {
    dusk::vision::clear_portal_eye_params();
}
}
