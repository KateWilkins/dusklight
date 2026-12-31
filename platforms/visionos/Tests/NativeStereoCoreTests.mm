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

- (void)testStereoWindowConvergenceKeepsOriginalNearPlane {
    float baseView[3][4], baseProj[4][4];
    makeIdentityView(baseView);
    const float nearPlanes[] = {1.0f, 5.0f, 25.0f};
    const float farZ = 100000.0f;
    const float convergence = 110.0f;
    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::StereoWindow);
    dusk::vision::set_stereo_depth(1.0f);

    for (float nearZ : nearPlanes) {
        makeGXPerspective(55.0f, 16.0f / 9.0f, nearZ, farZ, baseProj);
        const auto left = dusk::vision::compute_eye_matrices(0, baseView, baseProj);
        const auto right = dusk::vision::compute_eye_matrices(1, baseView, baseProj);

        // zShift is gone: view Z translation and focal lengths stay at the base camera.
        XCTAssertEqualWithAccuracy(left.viewMtx[2][3], baseView[2][3], 1e-5f);
        XCTAssertEqualWithAccuracy(right.viewMtx[2][3], baseView[2][3], 1e-5f);
        XCTAssertEqualWithAccuracy(left.projMtx[0][0], baseProj[0][0], 1e-6f);
        XCTAssertEqualWithAccuracy(left.projMtx[1][1], baseProj[1][1], 1e-6f);
        XCTAssertEqualWithAccuracy(left.projMtx[2][2], baseProj[2][2], 1e-6f);
        XCTAssertEqualWithAccuracy(left.projMtx[2][3], baseProj[2][3], 1e-6f);

        const auto atNearL = projectPoint(left, 0.0f, 0.0f, -nearZ);
        const auto atNearR = projectPoint(right, 0.0f, 0.0f, -nearZ);
        XCTAssertEqualWithAccuracy(atNearL.z, -1.0f, 1e-4f, @"Original near plane must stay the near clip");
        XCTAssertEqualWithAccuracy(atNearR.z, -1.0f, 1e-4f);
        const auto atFar = projectPoint(left, 0.0f, 0.0f, -farZ);
        XCTAssertEqualWithAccuracy(atFar.z, 0.0f, 1e-4f);

        // Close tunnel walls remain inside the original near plane.
        for (float d : {20.0f, 50.0f}) {
            if (d <= nearZ) continue;
            const auto wallL = projectPoint(left, 0.0f, 0.0f, -d);
            const auto wallR = projectPoint(right, 0.0f, 0.0f, -d);
            XCTAssertGreaterThan(wallL.z, -1.0f);
            XCTAssertLessThan(wallL.z, 0.0f);
            XCTAssertGreaterThan(wallR.z, -1.0f);
            XCTAssertLessThan(wallR.z, 0.0f);
        }

        const auto cL = projectPoint(left, 1.0f, -0.5f, -convergence);
        const auto cR = projectPoint(right, 1.0f, -0.5f, -convergence);
        XCTAssertEqualWithAccuracy(cL.x, cR.x, 1e-4f, @"Zero disparity at C = 110 u");
        XCTAssertEqualWithAccuracy(cL.y, cR.y, 1e-5f);

        for (float d : {160.0f, 350.0f, 10000.0f}) {
            const auto pL = projectPoint(left, 0.0f, 0.0f, -d);
            const auto pR = projectPoint(right, 0.0f, 0.0f, -d);
            XCTAssertGreaterThan(pR.x - pL.x, 0.0f, @"Depth %.1f must stay behind the glass (x_R > x_L)", d);
        }
        if (nearZ < convergence) {
            const auto closeL = projectPoint(left, 0.0f, 0.0f, -20.0f);
            const auto closeR = projectPoint(right, 0.0f, 0.0f, -20.0f);
            if (20.0f > nearZ) {
                XCTAssertLessThan(closeR.x - closeL.x, 0.0f, @"Geometry closer than C may sit in front of the glass");
            }
        }
    }
}

- (void)testPortalKeepsReferenceDistanceAndOriginalNearClip {
    float baseView[3][4], baseProj[4][4];
    makeIdentityView(baseView);
    const float nearZ = 5.0f;
    const float farZ = 100000.0f;
    makeGXPerspective(55.0f, 16.0f / 9.0f, nearZ, farZ, baseProj);

    const float ez = 150.0f;
    const float halfW = 82.0f;
    const float halfH = 46.0f;
    const float glass = 150.0f;
    const dusk::vision::PortalEyeParams eyeL{-3.2f, 5.0f, ez, halfW, halfH, glass};
    const dusk::vision::PortalEyeParams eyeR{ 3.2f, 5.0f, ez, halfW, halfH, glass};

    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::ImmersivePortal);
    dusk::vision::set_portal_eye_pair(eyeL, eyeR);
    dusk::vision::latch_portal_eye_pair();

    const auto mL = dusk::vision::compute_eye_matrices(0, baseView, baseProj);
    const auto mR = dusk::vision::compute_eye_matrices(1, baseView, baseProj);

    // Neutral ez == refDistance, so the camera is not pulled back.
    XCTAssertEqualWithAccuracy(mL.viewMtx[2][3], baseView[2][3], 1e-4f);
    XCTAssertEqualWithAccuracy(mR.viewMtx[2][3], baseView[2][3], 1e-4f);

    const float corners[4][4] = {
        {-halfW, -halfH, -1.0f, -1.0f},
        { halfW, -halfH,  1.0f, -1.0f},
        { halfW,  halfH,  1.0f,  1.0f},
        {-halfW,  halfH, -1.0f,  1.0f},
    };
    for (int i = 0; i < 4; ++i) {
        const auto pL = projectPoint(mL, corners[i][0], corners[i][1], -glass);
        const auto pR = projectPoint(mR, corners[i][0], corners[i][1], -glass);
        XCTAssertEqualWithAccuracy(pL.x, corners[i][2], 1e-4f);
        XCTAssertEqualWithAccuracy(pL.y, corners[i][3], 1e-4f);
        XCTAssertEqualWithAccuracy(pR.x, corners[i][2], 1e-4f);
        XCTAssertEqualWithAccuracy(pR.y, corners[i][3], 1e-4f);
    }

    const auto nearL = projectPoint(mL, 0.0f, 0.0f, -nearZ);
    const auto nearR = projectPoint(mR, 0.0f, 0.0f, -nearZ);
    XCTAssertEqualWithAccuracy(nearL.z, -1.0f, 1e-4f, @"Portal near clip must stay at TP nearDist, not ez");
    XCTAssertEqualWithAccuracy(nearR.z, -1.0f, 1e-4f);

    for (float d : {20.0f, 50.0f}) {
        const auto wallL = projectPoint(mL, 0.0f, 0.0f, -d);
        const auto wallR = projectPoint(mR, 0.0f, 0.0f, -d);
        XCTAssertGreaterThan(wallL.z, -1.0f, @"Tunnel wall at %.1f must not be near-clipped", d);
        XCTAssertLessThan(wallL.z, 0.0f);
        XCTAssertGreaterThan(wallR.z, -1.0f);
        XCTAssertLessThan(wallR.z, 0.0f);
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

// TEMP: Squash world-scale mode scales the world about the glass centre in the engine matrices.
- (void)testPortalSquashScalesWorldAboutGlassCentreAndKeepsGlassZeroDisparity {
    float baseView[3][4], baseProj[4][4];
    makeIdentityView(baseView);
    makeGXPerspective(55.0f, 16.0f / 9.0f, 5.0f, 100000.0f, baseProj);
    const float glass = 150.0f;
    const float halfW = 82.76f;
    const dusk::vision::PortalEyeParams eyeL{-3.26f, 0.0f, glass, halfW, 46.55f, glass};
    const dusk::vision::PortalEyeParams eyeR{ 3.26f, 0.0f, glass, halfW, 46.55f, glass};
    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::ImmersivePortal);
    dusk::vision::set_portal_eye_pair(eyeL, eyeR);

    dusk::vision::set_portal_squash(false, 1.0f);
    dusk::vision::latch_portal_eye_pair();
    const auto plainL = dusk::vision::compute_eye_matrices(0, baseView, baseProj);

    const float k = 0.0015f / (1.45f / 150.0f); // Diorama end, about 0.155
    dusk::vision::set_portal_squash(true, k);
    // Not latched yet: the latched frame keeps the previous (plain) state.
    const auto beforeLatch = dusk::vision::compute_eye_matrices(0, baseView, baseProj);
    XCTAssertEqualWithAccuracy(beforeLatch.viewMtx[0][0], plainL.viewMtx[0][0], 1e-5f);
    dusk::vision::latch_portal_eye_pair();
    const auto sqL = dusk::vision::compute_eye_matrices(0, baseView, baseProj);
    const auto sqR = dusk::vision::compute_eye_matrices(1, baseView, baseProj);

    // Eye stays anchored: zShift = 0.
    // zShift stays 0: the only Z translation is the squash's own G (k - 1) about the glass,
    // and the glass plane itself stays at -glass in eye space.
    XCTAssertEqualWithAccuracy(sqL.viewMtx[2][3], glass * (k - 1.0f), 1e-3f);
    XCTAssertEqualWithAccuracy(sqL.viewMtx[2][2], k, 1e-5f);

    // A 20 u feature on the glass shrinks by k.
    const auto a0 = projectPoint(plainL, -10.0f, 0.0f, -glass);
    const auto b0 = projectPoint(plainL, 10.0f, 0.0f, -glass);
    const auto a1 = projectPoint(sqL, -10.0f, 0.0f, -glass);
    const auto b1 = projectPoint(sqL, 10.0f, 0.0f, -glass);
    XCTAssertEqualWithAccuracy((b1.x - a1.x) / (b0.x - a0.x), k, 1e-3f);

    // Glass stays zero disparity; behind the glass the eyes still differ.
    const auto gL = projectPoint(sqL, 30.0f, 5.0f, -glass);
    const auto gR = projectPoint(sqR, 30.0f, 5.0f, -glass);
    XCTAssertEqualWithAccuracy(gL.x, gR.x, 1e-4f);
    const auto fL = projectPoint(sqL, 0.0f, 0.0f, -900.0f);
    const auto fR = projectPoint(sqR, 0.0f, 0.0f, -900.0f);
    XCTAssertGreaterThan(fR.x - fL.x, 1e-3f);

    dusk::vision::set_portal_squash(false, 1.0f);
    dusk::vision::latch_portal_eye_pair();
    const auto restored = dusk::vision::compute_eye_matrices(0, baseView, baseProj);
    XCTAssertEqualWithAccuracy(restored.viewMtx[0][0], plainL.viewMtx[0][0], 1e-5f);
    dusk::vision::clear_portal_eye_params();
}

@end
