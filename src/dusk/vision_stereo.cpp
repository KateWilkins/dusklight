#include "dusk/vision_stereo.hpp"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <mutex>

namespace dusk::vision {
namespace {

std::atomic<int32_t> g_stereoMode{static_cast<int32_t>(StereoMode::Window2D)};
std::atomic<float> g_stereoDepth{0.5f};
std::atomic<bool> g_flatHud{true};
std::atomic<int> g_currentEye{0};

std::mutex g_portalMutex;
bool g_hasPortalEye[2] = {false, false};
EyeMatrices g_portalEye[2] = {};

std::mutex g_callbackMutex;
EyeCallback g_onBeginEye = nullptr;
EyeCallback g_onEndEye = nullptr;
void* g_callbackUserData = nullptr;

// Baseline IPD in Twilight Princess world units (cm-ish; Link is ~160 units tall).
// Scaled by stereoDepth [0, 1] so stereoDepth=0.5 gives comfortable stereo separation.
constexpr float kBaseEyeSeparationUnits = 16.0f;
constexpr float kDefaultConvergenceUnits = 320.0f;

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

void set_flat_hud(bool flatHud) noexcept {
    g_flatHud.store(flatHud, std::memory_order_release);
}

bool get_flat_hud() noexcept {
    return g_flatHud.load(std::memory_order_acquire);
}

bool is_stereo_active() noexcept {
    return get_stereo_mode() != StereoMode::Window2D;
}

int eye_count() noexcept {
    return is_stereo_active() ? 2 : 1;
}

void set_portal_eye_matrices(int eye, const float view3x4[12], const float proj4x4[16]) noexcept {
    if (eye < 0 || eye > 1 || view3x4 == nullptr || proj4x4 == nullptr) {
        return;
    }
    std::scoped_lock lock(g_portalMutex);
    std::memcpy(g_portalEye[eye].viewMtx, view3x4, sizeof(g_portalEye[eye].viewMtx));
    std::memcpy(g_portalEye[eye].projMtx, proj4x4, sizeof(g_portalEye[eye].projMtx));
    g_hasPortalEye[eye] = true;
}

void clear_portal_eye_matrices() noexcept {
    std::scoped_lock lock(g_portalMutex);
    g_hasPortalEye[0] = false;
    g_hasPortalEye[1] = false;
}

EyeMatrices compute_eye_matrices(int eye, const float baseView[3][4], const float baseProj[4][4]) noexcept {
    EyeMatrices out{};
    std::memcpy(out.viewMtx, baseView, sizeof(out.viewMtx));
    std::memcpy(out.projMtx, baseProj, sizeof(out.projMtx));

    const auto mode = get_stereo_mode();
    if (mode == StereoMode::Window2D || (eye != 0 && eye != 1)) {
        return out;
    }

    if (mode == StereoMode::ImmersivePortal) {
        std::scoped_lock lock(g_portalMutex);
        if (g_hasPortalEye[eye]) {
            // Compose portal head-tracked eye view offset with game camera view,
            // and use the true off-axis asymmetric frustum projection from PortalProjectionMath.
            const auto& p = g_portalEye[eye];
            for (int r = 0; r < 3; ++r) {
                for (int c = 0; c < 4; ++c) {
                    float sum = 0.0f;
                    for (int k = 0; k < 3; ++k) {
                        sum += p.viewMtx[r][k] * baseView[k][c];
                    }
                    if (c == 3) {
                        sum += p.viewMtx[r][3];
                    }
                    out.viewMtx[r][c] = sum;
                }
            }
            std::memcpy(out.projMtx, p.projMtx, sizeof(out.projMtx));
            return out;
        }
    }

    // True off-axis stereo frustum for 3D Window (Per-Eye) mode:
    // Shift camera horizontally in view space (+halfIpd for left eye, -halfIpd for right eye)
    // and apply the matching asymmetric frustum shear in projMtx[0][2] so objects at
    // kDefaultConvergenceUnits sit cleanly on the window glass with zero vertical parallax.
    const float depth = get_stereo_depth();
    const float halfIpd = 0.5f * kBaseEyeSeparationUnits * (depth * 2.0f);
    const float eyeSign = (eye == 0) ? 1.0f : -1.0f;

    out.viewMtx[0][3] += eyeSign * halfIpd;

    // In Dolphin's perspective matrix, x_ndc = (proj[0][0]*x_v + proj[0][2]*z_v) / (-z_v).
    // Shifting view x by +eyeSign*halfIpd requires shifting proj[0][2] by +eyeSign*halfIpd*proj[0][0]/convergence
    // so that z_v = -convergence maps to the exact same screen x for both eyes.
    const float focalX = baseProj[0][0];
    if (std::isfinite(focalX) && std::abs(focalX) > 1e-5f) {
        out.projMtx[0][2] += eyeSign * (halfIpd * focalX) / kDefaultConvergenceUnits;
    }

    return out;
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

void dusk_vision_stereo_set_flat_hud(int32_t flatHud) {
    dusk::vision::set_flat_hud(flatHud != 0);
}

void dusk_vision_stereo_set_portal_eye(int32_t eye, const float* view3x4, const float* proj4x4) {
    dusk::vision::set_portal_eye_matrices(eye, view3x4, proj4x4);
}

void dusk_vision_stereo_clear_portal_eyes(void) {
    dusk::vision::clear_portal_eye_matrices();
}
}
