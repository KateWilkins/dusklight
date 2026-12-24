#pragma once

#include <array>
#include <cstdint>

namespace dusk::vision {

enum class StereoMode : int32_t {
    Window2D = 0,
    StereoWindow = 1,
    ImmersivePortal = 2,
};

struct EyeMatrices {
    // 3x4 GameCube/Dolphin view matrix (row-major)
    float viewMtx[3][4];
    // 4x4 GameCube/Dolphin projection matrix (row-major)
    float projMtx[4][4];
};

// Configure stereo mode and parameters (thread-safe).
void set_stereo_mode(StereoMode mode) noexcept;
StereoMode get_stereo_mode() noexcept;

void set_stereo_depth(float depth) noexcept;
float get_stereo_depth() noexcept;

void set_flat_hud(bool flatHud) noexcept;
bool get_flat_hud() noexcept;

// True when rendering two independent eyes (StereoWindow or ImmersivePortal).
bool is_stereo_active() noexcept;

// Number of eyes to render for the current frame (1 for 2D, 2 for stereo/portal).
int eye_count() noexcept;

// Supply head-tracked per-eye matrices from visionOS CompositorServices (Portal mode).
// view3x4 is row-major 3x4; proj4x4 is row-major 4x4.
void set_portal_eye_matrices(int eye, const float view3x4[12], const float proj4x4[16]) noexcept;
void clear_portal_eye_matrices() noexcept;

// Compute per-eye view & projection matrices for eye (0 = left, 1 = right)
// given Twilight Princess's base camera view (3x4) and perspective projection (4x4).
EyeMatrices compute_eye_matrices(int eye, const float baseView[3][4], const float baseProj[4][4]) noexcept;

// Eye pass lifecycle hooks (called from mDoGph_Painter around each eye's 3D pass).
void begin_eye_pass(int eye) noexcept;
void end_eye_pass(int eye) noexcept;
int current_eye() noexcept;

using EyeCallback = void (*)(int eye, void* userData);
void set_eye_callbacks(EyeCallback onBegin, EyeCallback onEnd, void* userData) noexcept;

} // namespace dusk::vision

extern "C" {
void dusk_vision_stereo_set_mode(int32_t mode);
int32_t dusk_vision_stereo_get_mode(void);
void dusk_vision_stereo_set_depth(float depth);
void dusk_vision_stereo_set_flat_hud(int32_t flatHud);
void dusk_vision_stereo_set_portal_eye(int32_t eye, const float* view3x4, const float* proj4x4);
void dusk_vision_stereo_clear_portal_eyes(void);
}
