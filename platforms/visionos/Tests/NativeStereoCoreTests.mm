#import <XCTest/XCTest.h>

#include "DusklightVisionBridge.h"
#include "dusk/vision_stereo.hpp"
#include "dusk/game_clock.h"
#include "dusk/interp/user_interface.h"

#include <cmath>
#include <cstring>

namespace aurora::window {
void set_vision_active_eye(int eye) noexcept;
int vision_active_eye() noexcept;
void set_vision_write_slot(int slot) noexcept;
int vision_write_slot() noexcept;
}

extern "C" int32_t aurora_vision_get_face_button_layout(void);

namespace {

// Build a standard Dolphin/GX perspective projection matrix (C_MTXPerspective, GX [-1, 0] depth).
void makeGXPerspective(float fovYDeg, float aspect, float nearZ, float farZ, float out[4][4]) {
    std::memset(out, 0, sizeof(float) * 16);
    const float rad = fovYDeg * (float)M_PI / 180.0f;
    const float cot = 1.0f / std::tanf(rad * 0.5f);
    const float invNF = 1.0f / (farZ - nearZ);
    out[0][0] = cot / aspect;
    out[1][1] = cot;
    out[2][2] = -nearZ * invNF;
    out[2][3] = -(farZ * nearZ) * invNF;
    out[3][2] = -1.0f;
}

void makeIdentityView(float out[3][4]) {
    std::memset(out, 0, sizeof(float) * 12);
    out[0][0] = 1.0f;
    out[1][1] = 1.0f;
    out[2][2] = 1.0f;
}

struct ProjectedNDC {
    float x;
    float y;
    float z;
};

ProjectedNDC projectPoint(const dusk::vision::EyeMatrices& m, float wx, float wy, float wz) {
    const float vx = m.viewMtx[0][0] * wx + m.viewMtx[0][1] * wy + m.viewMtx[0][2] * wz + m.viewMtx[0][3];
    const float vy = m.viewMtx[1][0] * wx + m.viewMtx[1][1] * wy + m.viewMtx[1][2] * wz + m.viewMtx[1][3];
    const float vz = m.viewMtx[2][0] * wx + m.viewMtx[2][1] * wy + m.viewMtx[2][2] * wz + m.viewMtx[2][3];

    const float cx = m.projMtx[0][0] * vx + m.projMtx[0][1] * vy + m.projMtx[0][2] * vz + m.projMtx[0][3];
    const float cy = m.projMtx[1][0] * vx + m.projMtx[1][1] * vy + m.projMtx[1][2] * vz + m.projMtx[1][3];
    const float cz = m.projMtx[2][0] * vx + m.projMtx[2][1] * vy + m.projMtx[2][2] * vz + m.projMtx[2][3];
    const float cw = m.projMtx[3][0] * vx + m.projMtx[3][1] * vy + m.projMtx[3][2] * vz + m.projMtx[3][3];
    return {cx / cw, cy / cw, cz / cw};
}

} // namespace

@interface NativeStereoCoreTests : XCTestCase
@end

@implementation NativeStereoCoreTests

- (void)tearDown {
    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::Window2D);
    dusk::vision::set_stereo_depth(0.1575f);
    dusk::vision::set_convergence_distance(360.0f);
    dusk::vision::clear_portal_eye_params();
    dusk::vision::begin_eye_pass(0);
    aurora::window::set_vision_active_eye(0);
    aurora::window::set_vision_write_slot(0);
    dusk_vision_bridge_set_face_button_layout(0);
    [super tearDown];
}

// MARK: - Direct C++ vision_stereo.cpp 3D Window tests

- (void)testWindow2DReturnsUnmodifiedBaseMatrices {
    float baseView[3][4], baseProj[4][4];
    makeIdentityView(baseView);
    makeGXPerspective(55.0f, 16.0f / 9.0f, 5.0f, 100000.0f, baseProj);

    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::Window2D);
    const auto m0 = dusk::vision::compute_eye_matrices(0, baseView, baseProj);
    const auto m1 = dusk::vision::compute_eye_matrices(1, baseView, baseProj);

    XCTAssertEqual(std::memcmp(m0.viewMtx, baseView, sizeof(baseView)), 0);
    XCTAssertEqual(std::memcmp(m0.projMtx, baseProj, sizeof(baseProj)), 0);
    XCTAssertEqual(std::memcmp(m1.viewMtx, baseView, sizeof(baseView)), 0);
    XCTAssertEqual(std::memcmp(m1.projMtx, baseProj, sizeof(baseProj)), 0);
}

- (void)testStereoWindowStrictBehindTheGlassInvariant {
    float baseView[3][4], baseProj[4][4];
    makeIdentityView(baseView);

    const float nearPlanes[] = {1.0f, 5.0f, 25.0f};
    const float farZ = 100000.0f;
    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::StereoWindow);
    dusk::vision::set_stereo_depth(0.525f);
    // Even if a caller passes a deep convergence distance, 3D Window must NEVER pop geometry in front of the glass.
    dusk::vision::set_convergence_distance(360.0f);

    for (float nearZ : nearPlanes) {
        makeGXPerspective(55.0f, 16.0f / 9.0f, nearZ, farZ, baseProj);

        const auto left = dusk::vision::compute_eye_matrices(0, baseView, baseProj);
        const auto right = dusk::vision::compute_eye_matrices(1, baseView, baseProj);

        // 1. Asymmetric shear must be equal and opposite.
        XCTAssertEqualWithAccuracy(left.projMtx[0][2], -right.projMtx[0][2], 1e-6f);
        XCTAssertGreaterThan(std::fabs(left.projMtx[0][2]), 1e-4f);

        // 2. Exact zero horizontal and vertical disparity at the near plane (glass plane).
        const auto atNearL = projectPoint(left, 2.0f, -1.0f, -nearZ);
        const auto atNearR = projectPoint(right, 2.0f, -1.0f, -nearZ);
        XCTAssertEqualWithAccuracy(atNearL.x, atNearR.x, 1e-5f, @"Zero disparity required at near plane");
        XCTAssertEqualWithAccuracy(atNearL.y, atNearR.y, 1e-5f, @"Zero vertical parallax required");

        // 3. Strictly behind-the-glass invariant for EVERY depth from nearZ to farZ:
        //    x_ndc_right - x_ndc_left >= 0 (never crossed / never popping in front of the glass).
        const float depths[] = {nearZ, nearZ * 1.5f, nearZ * 2.0f, nearZ * 4.0f, nearZ * 16.0f, 1000.0f, 10000.0f, farZ};
        float prevDisp = -1.0f;
        for (float d : depths) {
            if (d < nearZ) continue;
            const auto pL = projectPoint(left, 0.0f, 0.0f, -d);
            const auto pR = projectPoint(right, 0.0f, 0.0f, -d);
            const float disp = pR.x - pL.x;
            XCTAssertGreaterThanOrEqual(disp, -1e-5f, @"Depth %.1f popped in front of glass (crossed disparity)", d);
            XCTAssertEqualWithAccuracy(pL.y, pR.y, 1e-5f, @"Vertical parallax must be zero");
            XCTAssertLessThanOrEqual(disp, 0.10f, @"Disparity at depth %.1f exceeded comfortable IPD budget", d);
            if (prevDisp >= 0.0f && d > nearZ) {
                XCTAssertGreaterThanOrEqual(disp, prevDisp - 1e-5f, @"Disparity must be monotonic with depth");
            }
            prevDisp = disp;
        }
        // Meaningful foreground-to-horizon depth separation (Link at 350 u vs horizon at 10000 u)
        // ensures 3D Window is NOT crushed into a flat recessed cutout.
        const auto linkL = projectPoint(left, 0.0f, 0.0f, -350.0f);
        const auto linkR = projectPoint(right, 0.0f, 0.0f, -350.0f);
        const auto horizonL = projectPoint(left, 0.0f, 0.0f, -10000.0f);
        const auto horizonR = projectPoint(right, 0.0f, 0.0f, -10000.0f);
        const float linkDisp = linkR.x - linkL.x;
        const float horizonDisp = horizonR.x - horizonL.x;
        XCTAssertGreaterThan(horizonDisp - linkDisp, 0.01f,
                             @"3D Window depth separation between Link (350 u) and horizon (10000 u) must be >= 0.01 NDC");

        // 4. GX [-1, 0] depth convention preserved (Near = -1, Far = 0).
        const auto ndcNear = projectPoint(left, 0.0f, 0.0f, -nearZ);
        const auto ndcFar = projectPoint(left, 0.0f, 0.0f, -farZ);
        XCTAssertEqualWithAccuracy(ndcNear.z, -1.0f, 1e-4f);
        XCTAssertEqualWithAccuracy(ndcFar.z, 0.0f, 1e-4f);

        // 5. Vertices in front of the glass (z_base > -nearZ, including behind TP's camera)
        //    must clip strictly outside GX [-1, 0] depth so nothing can ever pop out.
        const float inFrontZ[] = {0.0f, 50.0f, 100.0f};
        for (float zBase : inFrontZ) {
            const auto clipL = projectPoint(left, 0.0f, 0.0f, zBase);
            const auto clipR = projectPoint(right, 0.0f, 0.0f, zBase);
            XCTAssertTrue(clipL.z < -1.0f || clipL.z > 0.0f,
                          @"Left eye vertex at z_base=%.1f must clip outside GX [-1, 0] (got %.4f)", zBase, clipL.z);
            XCTAssertTrue(clipR.z < -1.0f || clipR.z > 0.0f,
                          @"Right eye vertex at z_base=%.1f must clip outside GX [-1, 0] (got %.4f)", zBase, clipR.z);
        }
    }
}

// MARK: - Direct C++ vision_stereo.cpp 3D Portal (Kooima) tests

- (void)testPortalKooimaStrictBehindTheGlassInvariant {
    float baseView[3][4], baseProj[4][4];
    makeIdentityView(baseView);
    const float nearZ = 5.0f;
    const float farZ = 100000.0f;
    makeGXPerspective(55.0f, 16.0f / 9.0f, nearZ, farZ, baseProj);

    const float ez = 150.0f;
    const float halfW = 82.0f;
    const float halfH = 46.0f;
    // Even if caller passes refDistance = 150.0 (inside the scene), vision_stereo clamps
    // effectiveRefDist <= nearZ so ALL 3D geometry sits strictly behind the portal glass.
    const dusk::vision::PortalEyeParams eyeL{-3.2f, 5.0f, ez, halfW, halfH, 150.0f};
    const dusk::vision::PortalEyeParams eyeR{ 3.2f, 5.0f, ez, halfW, halfH, 150.0f};

    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::ImmersivePortal);
    dusk::vision::set_portal_eye_pair(eyeL, eyeR);
    dusk::vision::latch_portal_eye_pair();

    const auto mL = dusk::vision::compute_eye_matrices(0, baseView, baseProj);
    const auto mR = dusk::vision::compute_eye_matrices(1, baseView, baseProj);

    // 1. All 4 portal corners on the glass (z = -nearZ) map to (+-1, +-1) for BOTH eyes with 0 disparity.
    const float corners[5][4] = {
        {-halfW, -halfH, -1.0f, -1.0f},
        { halfW, -halfH,  1.0f, -1.0f},
        { halfW,  halfH,  1.0f,  1.0f},
        {-halfW,  halfH, -1.0f,  1.0f},
        {  0.0f,   0.0f,  0.0f,  0.0f},
    };
    for (int i = 0; i < 5; ++i) {
        const auto pL = projectPoint(mL, corners[i][0], corners[i][1], -nearZ);
        const auto pR = projectPoint(mR, corners[i][0], corners[i][1], -nearZ);
        XCTAssertEqualWithAccuracy(pL.x, corners[i][2], 1e-5f);
        XCTAssertEqualWithAccuracy(pL.y, corners[i][3], 1e-5f);
        XCTAssertEqualWithAccuracy(pR.x, corners[i][2], 1e-5f);
        XCTAssertEqualWithAccuracy(pR.y, corners[i][3], 1e-5f);
    }

    // 2. Strictly behind-the-glass invariant for EVERY depth from nearZ to farZ (zero pop-out!):
    const float depths[] = {nearZ, 10.0f, 50.0f, 75.0f, 150.0f, 400.0f, 2000.0f, 50000.0f};
    float prevDisp = -1.0f;
    for (float d : depths) {
        const auto pL = projectPoint(mL, 0.0f, 0.0f, -d);
        const auto pR = projectPoint(mR, 0.0f, 0.0f, -d);
        const float disp = pR.x - pL.x;
        XCTAssertGreaterThanOrEqual(disp, -1e-5f, @"Portal depth %.1f popped in front of glass", d);
        if (prevDisp >= 0.0f) {
            XCTAssertGreaterThanOrEqual(disp, prevDisp - 1e-5f);
        }
        prevDisp = disp;
    }
    const auto closeL = projectPoint(mL, 0.0f, 0.0f, -75.0f);
    const auto closeR = projectPoint(mR, 0.0f, 0.0f, -75.0f);
    const auto behindL = projectPoint(mL, 0.0f, 0.0f, -400.0f);
    const auto behindR = projectPoint(mR, 0.0f, 0.0f, -400.0f);
    XCTAssertGreaterThan(closeR.x - closeL.x, 1e-3f, @"Close-up subject must sit behind portal glass");
    XCTAssertGreaterThan(behindR.x - behindL.x, closeR.x - closeL.x, @"Farther subject must sit deeper behind glass");

    // Near clip plane must sit at the portal glass (z_base = -nearZ -> z_ndc = -1.0) so any
    // geometry in front of the glass or behind TP's camera clips outside GX [-1, 0] depth.
    const auto portalNearL = projectPoint(mL, 0.0f, 0.0f, -nearZ);
    const auto portalNearR = projectPoint(mR, 0.0f, 0.0f, -nearZ);
    XCTAssertEqualWithAccuracy(portalNearL.z, -1.0f, 1e-4f);
    XCTAssertEqualWithAccuracy(portalNearR.z, -1.0f, 1e-4f);

    const float behindCameraZ[] = {0.0f, 50.0f, 100.0f};
    for (float zBase : behindCameraZ) {
        const auto clipL = projectPoint(mL, 0.0f, 0.0f, zBase);
        const auto clipR = projectPoint(mR, 0.0f, 0.0f, zBase);
        XCTAssertTrue(clipL.z < -1.0f || clipL.z > 0.0f,
                      @"Portal left eye vertex at z_base=%.1f must clip outside GX [-1, 0] (got %.4f)", zBase, clipL.z);
        XCTAssertTrue(clipR.z < -1.0f || clipR.z > 0.0f,
                      @"Portal right eye vertex at z_base=%.1f must clip outside GX [-1, 0] (got %.4f)", zBase, clipR.z);
    }
}

- (void)testLatchPortalEyePairStaysConstantBetweenEye0AndEye1 {
    float baseView[3][4], baseProj[4][4];
    makeIdentityView(baseView);
    makeGXPerspective(55.0f, 16.0f / 9.0f, 5.0f, 100000.0f, baseProj);

    const dusk::vision::PortalEyeParams pairAL{-3.0f, 0.0f, 150.0f, 80.0f, 45.0f, 150.0f};
    const dusk::vision::PortalEyeParams pairAR{ 3.0f, 0.0f, 150.0f, 80.0f, 45.0f, 150.0f};
    const dusk::vision::PortalEyeParams pairBL{25.0f, 10.0f, 120.0f, 80.0f, 45.0f, 150.0f};
    const dusk::vision::PortalEyeParams pairBR{31.0f, 10.0f, 120.0f, 80.0f, 45.0f, 150.0f};

    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::ImmersivePortal);
    dusk::vision::set_portal_eye_pair(pairAL, pairAR);
    dusk::vision::latch_portal_eye_pair();

    // Render Eye 0 from latched Pair A.
    const auto eye0 = dusk::vision::compute_eye_matrices(0, baseView, baseProj);

    // Simulate display thread publishing Pair B mid-frame BEFORE Eye 1 renders.
    dusk::vision::set_portal_eye_pair(pairBL, pairBR);

    // Eye 1 MUST still see Pair A (ex = +3.0, NOT +31.0) until next latch_portal_eye_pair().
    const auto eye1SameFrame = dusk::vision::compute_eye_matrices(1, baseView, baseProj);
    XCTAssertEqualWithAccuracy(eye0.viewMtx[0][3],  3.0f, 1e-5f);
    XCTAssertEqualWithAccuracy(eye1SameFrame.viewMtx[0][3], -3.0f, 1e-5f);

    // After next latch, both eyes advance to Pair B.
    dusk::vision::latch_portal_eye_pair();
    const auto eye1NextFrame = dusk::vision::compute_eye_matrices(1, baseView, baseProj);
    XCTAssertEqualWithAccuracy(eye1NextFrame.viewMtx[0][3], -31.0f, 1e-5f);
}

// MARK: - Draw-time dialogue / UI animation Eye-1 idempotence (dusk::vdt)

- (void)testDrawTimeUIAnimationsAdvanceOnlyOnEye0 {
    const auto savedTiming = dusk::game_clock::g_frameTiming;
    dusk::game_clock::g_frameTiming.dt = dusk::game_clock::kSimPeriod;
    dusk::game_clock::g_frameTiming.interpolating = false;

    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::StereoWindow);

    // Eye 0: draw-time animations MUST advance.
    dusk::vision::begin_eye_pass(0);
    XCTAssertTrue(dusk::vdt::should_advance_draw_anim());

    f32 toward = 0.0f;
    dusk::vdt::advance_toward_frame(toward, 10.0f, 1.0f);
    XCTAssertGreaterThan(toward, 0.0f, @"Eye 0 must advance advance_toward_frame");

    f32 looping = 0.0f;
    dusk::vdt::advance_looping_frame(looping, 1.0f, 10.0f);
    XCTAssertGreaterThan(looping, 0.0f, @"Eye 0 must advance advance_looping_frame");

    f32 calcVal = 0.0f;
    dusk::vdt::present_addCalc(&calcVal, 10.0f, 0.5f, 5.0f, 0.5f);
    XCTAssertGreaterThan(calcVal, 0.0f, @"Eye 0 must advance present_addCalc");

    // Eye 1: draw-time animations MUST NOT mutate state at all.
    dusk::vision::begin_eye_pass(1);
    XCTAssertFalse(dusk::vdt::should_advance_draw_anim());

    const f32 towardAfterEye0 = toward;
    const f32 loopingAfterEye0 = looping;
    const f32 calcAfterEye0 = calcVal;

    dusk::vdt::advance_toward_frame(toward, 10.0f, 1.0f);
    dusk::vdt::advance_looping_frame(looping, 1.0f, 10.0f);
    dusk::vdt::present_addCalc(&calcVal, 10.0f, 0.5f, 5.0f, 0.5f);

    XCTAssertEqual(toward, towardAfterEye0, @"Eye 1 must not mutate advance_toward_frame");
    XCTAssertEqual(looping, loopingAfterEye0, @"Eye 1 must not mutate advance_looping_frame");
    XCTAssertEqual(calcVal, calcAfterEye0, @"Eye 1 must not mutate present_addCalc");

    dusk::game_clock::g_frameTiming = savedTiming;
}

// MARK: - Bridge -> Aurora face button layout & slot/eye state

- (void)testFaceButtonLayoutBridgePropagationAndClamping {
    dusk_vision_bridge_set_face_button_layout(0);
    XCTAssertEqual(aurora_vision_get_face_button_layout(), 0);

    dusk_vision_bridge_set_face_button_layout(1);
    XCTAssertEqual(aurora_vision_get_face_button_layout(), 1);

    dusk_vision_bridge_set_face_button_layout(2);
    XCTAssertEqual(aurora_vision_get_face_button_layout(), 2);

    // Out-of-range values must clamp back to Automatic (0).
    dusk_vision_bridge_set_face_button_layout(-1);
    XCTAssertEqual(aurora_vision_get_face_button_layout(), 0);

    dusk_vision_bridge_set_face_button_layout(99);
    XCTAssertEqual(aurora_vision_get_face_button_layout(), 0);
}

- (void)testAuroraVisionActiveEyeAndWriteSlotNormalization {
    aurora::window::set_vision_active_eye(0);
    XCTAssertEqual(aurora::window::vision_active_eye(), 0);

    aurora::window::set_vision_active_eye(1);
    XCTAssertEqual(aurora::window::vision_active_eye(), 1);

    // Any value != 1 normalizes to Eye 0.
    aurora::window::set_vision_active_eye(2);
    XCTAssertEqual(aurora::window::vision_active_eye(), 0);
    aurora::window::set_vision_active_eye(-5);
    XCTAssertEqual(aurora::window::vision_active_eye(), 0);

    // Write slot clamps negative values to 0 and preserves valid slot indices.
    aurora::window::set_vision_write_slot(2);
    XCTAssertEqual(aurora::window::vision_write_slot(), 2);
    aurora::window::set_vision_write_slot(0);
    XCTAssertEqual(aurora::window::vision_write_slot(), 0);
    aurora::window::set_vision_write_slot(-3);
    XCTAssertEqual(aurora::window::vision_write_slot(), 0);
}


- (void)testBridgeRequestStopMarksStoppedAndHaltsRendering {
    DuskVisionBridgeRef bridge = dusk_vision_bridge_create(nullptr, 320, 180);
    XCTAssertNotEqual(bridge, nullptr);
    XCTAssertFalse(dusk_vision_bridge_is_stop_requested(bridge));
    XCTAssertTrue(dusk_vision_bridge_render_frame(bridge, 1.0));

    dusk_vision_bridge_request_stop(bridge);
    XCTAssertTrue(dusk_vision_bridge_is_stop_requested(bridge));
    XCTAssertTrue(dusk_vision_bridge_is_paused(bridge));
    // Engine was never started in this headless bridge test, so is_engine_stopped reports true immediately.
    XCTAssertTrue(dusk_vision_bridge_is_engine_stopped(bridge));
    XCTAssertFalse(dusk_vision_bridge_render_frame(bridge, 2.0));

    dusk_vision_bridge_destroy(bridge);
}

- (void)testSkyboxNoZWriteFlagTogglesCleanly {
    XCTAssertFalse(dusk::vision::is_skybox_no_zwrite());
    dusk::vision::set_skybox_no_zwrite(true);
    XCTAssertTrue(dusk::vision::is_skybox_no_zwrite());
    dusk::vision::set_skybox_no_zwrite(false);
    XCTAssertFalse(dusk::vision::is_skybox_no_zwrite());
}

@end
