#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct DuskVisionBridge* DuskVisionBridgeRef;

typedef enum DuskVisionRenderMode {
    DUSK_VISION_MODE_2D = 0,
    DUSK_VISION_MODE_STEREO_WINDOW = 1,
    DUSK_VISION_MODE_IMMERSIVE_PORTAL = 2,
} DuskVisionRenderMode;

// Create/destroy bridge backed by an MTLDevice (__bridge void*)
DuskVisionBridgeRef dusk_vision_bridge_create(void* mtlDevice, uint32_t width, uint32_t height);
void dusk_vision_bridge_destroy(DuskVisionBridgeRef bridge);

// Stereo / render mode controls
void dusk_vision_bridge_set_render_mode(DuskVisionBridgeRef bridge, int32_t mode);
int32_t dusk_vision_bridge_get_render_mode(DuskVisionBridgeRef bridge);
void dusk_vision_bridge_set_stereo_params(DuskVisionBridgeRef bridge, float stereoDepth, float convergenceUnits);

// Pause/resume without losing frame
void dusk_vision_bridge_set_paused(DuskVisionBridgeRef bridge, bool paused);
bool dusk_vision_bridge_is_paused(DuskVisionBridgeRef bridge);

// Request clean shutdown of the native Twilight Princess game loop and stop frame rendering.
void dusk_vision_bridge_request_stop(DuskVisionBridgeRef bridge);
bool dusk_vision_bridge_is_stop_requested(DuskVisionBridgeRef bridge);
// True once the native engine thread has exited (or if it was never started).
bool dusk_vision_bridge_is_engine_stopped(DuskVisionBridgeRef bridge);

// Disc path & native Twilight Princess engine lifecycle
// Sets the disc path and starts the native engine thread on the first readable disc.
// Returns true if the engine is running (started now, or already started earlier in this
// process: a replacement disc is recorded but only loads on the next launch).
// Returns false if the bridge is null, the path is empty, the file is missing or not
// readable, or the engine thread could not be created. Failures are logged with NSLog.
bool dusk_vision_bridge_set_disc_path(DuskVisionBridgeRef bridge, const char* path);
// True once the native engine thread has been started in this process (one-shot latch).
bool dusk_vision_bridge_is_engine_started(DuskVisionBridgeRef bridge);
bool dusk_vision_bridge_has_disc(DuskVisionBridgeRef bridge);
bool dusk_vision_bridge_is_native_game_running(DuskVisionBridgeRef bridge);
uint64_t dusk_vision_bridge_get_native_frame_count(DuskVisionBridgeRef bridge);

// Supply head-tracked per-eye portal parameters (in TP game units) for Kooima off-axis projection.
void dusk_vision_bridge_set_portal_eye_params(
    DuskVisionBridgeRef bridge,
    int32_t eye,
    float ex,
    float ey,
    float ez,
    float halfW,
    float halfH,
    float refDistance
);
void dusk_vision_bridge_set_portal_eye_pair(
    DuskVisionBridgeRef bridge,
    float lEx, float lEy, float lEz, float lHalfW, float lHalfH, float lRefDistance,
    float rEx, float rEy, float rEz, float rHalfW, float rHalfH, float rRefDistance
);
void dusk_vision_bridge_clear_portal_eye_params(DuskVisionBridgeRef bridge);
// TEMP: Squash world-scale mode (enabled != 0 scales the world by `scale` about the glass centre).
void dusk_vision_bridge_set_portal_squash(DuskVisionBridgeRef bridge, int32_t enabled, float scale);

// Render one frame into the offscreen Left and Right eye Metal textures.
// Returns true if a new frame was rendered.
bool dusk_vision_bridge_render_frame(DuskVisionBridgeRef bridge, double timeSeconds);

// Returns an unretained (__bridge void*) id<MTLTexture> for eye 0 (Left) or 1 (Right).
void* dusk_vision_bridge_get_eye_texture(DuskVisionBridgeRef bridge, int32_t eye);
uint32_t dusk_vision_bridge_get_width(DuskVisionBridgeRef bridge);
uint32_t dusk_vision_bridge_get_height(DuskVisionBridgeRef bridge);
uint64_t dusk_vision_bridge_get_frame_index(DuskVisionBridgeRef bridge);
// New finished engine frame pairs per second (native engine), not display refreshes.
double dusk_vision_bridge_get_fps(DuskVisionBridgeRef bridge);

// Encode a GPU-side wait on commandBuffer (id<MTLCommandBuffer>) until the latest blit
// into the eye textures has finished. Does not block the calling thread.
void dusk_vision_bridge_encode_consumer_wait(DuskVisionBridgeRef bridge, void* mtlCommandBuffer);

// Encode a blit copy of eyeColor[0] (and eyeColor[1] when rightMtlBuffer != NULL) onto the
// bridge's own MTLCommandQueue so GPU ordering with render_frame is strictly FIFO (zero cross-queue hazard).
// Returns a retained (__bridge_retained void*) id<MTLCommandBuffer> that the caller commits.
void* dusk_vision_bridge_make_screenshot_command_buffer(
    DuskVisionBridgeRef bridge,
    void* leftMtlBuffer,
    void* rightMtlBuffer,
    uint32_t bytesPerRow,
    uint32_t byteCount
);

// Save current rendered frame as PNG (mono or side-by-side stereo).
bool dusk_vision_bridge_save_screenshot(DuskVisionBridgeRef bridge, const char* filePath, bool spatialSideBySide);

// Compute mean absolute RGB difference [0..1] between Left and Right eye textures
// on a downsampled grid (proves true per-eye stereo disparity > 0 in 3D, == 0 in 2D).
float dusk_vision_bridge_compare_eyes_l1(DuskVisionBridgeRef bridge);

// Face Button Layout for Nintendo controllers (Switch Pro, Joy-Con pair):
// 0 = Automatic, 1 = Nintendo Labels (printed letter), 2 = Positional.
// Applies immediately to connected controllers and to controllers connected later.
void dusk_vision_bridge_set_face_button_layout(int32_t mode);

// Ensure Dusklight ConfigPath-compatible directories exist under documentsPath:
// texture_replacements/, mods/, Disc/, Screenshots/
bool dusk_vision_bridge_ensure_mod_dirs(const char* documentsPath);


// ---------------------------------------------------------------------------
// Mod and texture pack management.
//
// dusk::texture_replacements::reload() and ModLoader enable/disable touch engine state that
// is only safe to modify on the engine thread (the dusk wrapper's replacement group is not
// locked, and config/ModLoader state has no mutex). While the engine runs, requests are queued
// here and executed by dusk_vision_bridge_pump_engine_commands() on the engine thread, which
// runs once per loop iteration (including while paused). The calling thread blocks until the
// engine thread has run the command, so call these from a background thread, never the main
// thread. When the engine is not running, texture reload is unnecessary (the next launch loads
// the folders) and mod enable state is persisted directly in config.json.

typedef enum DuskVisionEngineCommandResult {
    DUSK_VISION_CMD_OK = 0,
    // The engine is not running (never started, or already stopped).
    DUSK_VISION_CMD_ENGINE_NOT_RUNNING = 1,
    // The engine did not process the command within the timeout.
    DUSK_VISION_CMD_TIMEOUT = 2,
    DUSK_VISION_CMD_FAILED = 3,
} DuskVisionEngineCommandResult;

// True when the native engine thread is running and processing queued commands.
bool dusk_vision_bridge_engine_commands_available(void);

// Reloads Documents/texture_replacements on the engine thread.
// outRegistrationCount receives the number of user registrations after the reload.
// outEnabledInSettings receives whether game.enableTextureReplacements is on.
DuskVisionEngineCommandResult dusk_vision_bridge_reload_texture_replacements(
    uint64_t* outRegistrationCount, bool* outEnabledInSettings, double timeoutSeconds);

// Reads the current user registration count without reloading (engine thread).
DuskVisionEngineCommandResult dusk_vision_bridge_texture_replacement_count(
    uint64_t* outRegistrationCount, bool* outEnabledInSettings, double timeoutSeconds);

typedef struct DuskVisionModState {
    // The mod id is loaded by ModLoader in this session.
    bool loaded;
    // Configured enabled state (mod.<escaped_id>.enabled, default true).
    bool enabled;
    // Currently active in the engine (loaded, enabled and not blocked by dependencies).
    bool active;
} DuskVisionModState;

// Sets mod.<escaped_id>.enabled. If the mod is loaded, goes through ModLoader
// request_enable/request_disable on the engine thread (lifecycle applies on the next tick and
// the config is saved by the engine). If it is not loaded, the key is persisted in config.json
// on the engine thread so the engine's own saves keep it. outState receives the state after.
DuskVisionEngineCommandResult dusk_vision_bridge_set_mod_enabled(
    const char* modId, bool enabled, DuskVisionModState* outState, double timeoutSeconds);

// Reads a mod's state on the engine thread.
DuskVisionEngineCommandResult dusk_vision_bridge_get_mod_state(
    const char* modId, DuskVisionModState* outState, double timeoutSeconds);

#ifdef __cplusplus
}
#endif
