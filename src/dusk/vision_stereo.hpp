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

// Portal-local eye position and portal rectangle dimensions, all in TP game units.
struct PortalEyeParams {
    float ex;          // eye X in portal-local frame (right = +X)
    float ey;          // eye Y in portal-local frame (up = +Y)
    float ez;          // eye Z in front of portal glass (> 0)
    float halfW;       // portal half-width
    float halfH;       // portal half-height
    float refDistance; // portal glass depth in TP camera space (game units, default 150 u)
};

// Configure stereo mode and parameters (thread-safe).
void set_stereo_mode(StereoMode mode) noexcept;
StereoMode get_stereo_mode() noexcept;

void set_stereo_depth(float depth) noexcept;
float get_stereo_depth() noexcept;

void set_convergence_distance(float convergenceUnits) noexcept;
float get_convergence_distance() noexcept;

// True when rendering two independent eyes (StereoWindow or ImmersivePortal).
bool is_stereo_active() noexcept;

// True when rendering head-tracked ImmersivePortal mode.
bool is_portal_active() noexcept;

// Number of eyes to render for the current frame (1 for 2D, 2 for stereo/portal).
int eye_count() noexcept;

// Force GX Z-compare and Z-write disabled across all J3D skybox draws (including cached display lists).
void set_skybox_no_zwrite(bool enabled) noexcept;
bool is_skybox_no_zwrite() noexcept;

// Supply per-eye portal-local coordinates for Kooima off-axis projection (Portal mode).
void set_portal_eye_params(int eye, const PortalEyeParams& params) noexcept;
void set_portal_eye_pair(const PortalEyeParams& left, const PortalEyeParams& right) noexcept;
void latch_portal_eye_pair() noexcept;
void clear_portal_eye_params() noexcept;

// TEMP (Kate, 31 Dec 2026): Squash world-scale mode. When enabled, the portal scales the world
// uniformly by `scale` about the centre of the glass plane (z = -refDistance), leaving the eye
// anchored (zShift = 0). Disabled (scale 1) = Window mode / plain Kooima.
void set_portal_squash(bool enabled, float scale) noexcept;

// Compute per-eye view & projection matrices for eye (0 = left, 1 = right)
// given Twilight Princess's base camera view (3x4) and perspective projection (4x4).
EyeMatrices compute_eye_matrices(int eye, const float baseView[3][4], const float baseProj[4][4]) noexcept;

// Active eye's projViewMtx (4x4) for world-to-screen projections (e.g. mDoLib_project aiming reticles)
// during stereo 2D HUD passes after camera_p->view.projViewMtx is restored.
void set_active_eye_proj_view_mtx(const float mtx[4][4]) noexcept;
void clear_active_eye_proj_view_mtx() noexcept;
bool get_active_eye_proj_view_mtx(float out[4][4]) noexcept;

// Rebuild a baked ViewProjmap / ViewProjmapBasic texture matrix for the active stereo eye.
// prefix is the SRT (and q, for ViewProjmap) matrix that was concatenated in front of effectMtx.
// Returns false and copies baked to out when stereo is inactive, the mode is not 3 or 9,
// or the effect matrix is not a perspective light projection. Does not modify baked or effectMtx.
bool adjust_view_projmap_tex_mtx(const float baked[3][4], const float effectMtx[4][4],
                                 const float prefix[3][4], int texMtxMode, float out[3][4]) noexcept;

// Recompute a ViewProjmap / ViewProjmapBasic (mode 3 or 9) texture matrix from the
// material prefix and effect matrix against viewInput (the active eye view, optionally
// concatenated with the material joint matrix, matching J3DTexMtx::calc).
// The perspective effect matrix is sheared by the active eye projection.
// Returns false and leaves out unchanged when stereo is inactive, the mode is not 3 or 9,
// or the effect matrix is not a perspective light projection. Does not modify effectMtx.
bool rebuild_stereo_view_projmap_tex_mtx(const float effectMtx[4][4], const float prefix[3][4],
                                        int texMtxMode, const float viewInput[3][4], float out[3][4]) noexcept;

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
void dusk_vision_stereo_set_convergence(float convergenceUnits);
void dusk_vision_stereo_set_portal_eye_params(int32_t eye, float ex, float ey, float ez, float halfW, float halfH, float refDistance);
void dusk_vision_stereo_set_portal_eye_pair(
    float lEx, float lEy, float lEz, float lHalfW, float lHalfH, float lRefDistance,
    float rEx, float rEy, float rEz, float rHalfW, float rHalfH, float rRefDistance);
void dusk_vision_stereo_clear_portal_eyes(void);
}
