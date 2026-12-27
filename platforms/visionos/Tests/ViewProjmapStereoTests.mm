#import <XCTest/XCTest.h>

#include "dusk/vision_stereo.hpp"

#include <cmath>
#include <cstring>

namespace {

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

void lightPerspective(float fovYDeg, float aspect, float scaleS, float scaleT, float transS, float transT, float out[4][4]) {
    std::memset(out, 0, sizeof(float) * 16);
    const float cot = 1.0f / std::tanf(fovYDeg * (float)M_PI / 360.0f);
    out[0][0] = scaleS * (cot / aspect);
    out[0][2] = -transS;
    out[1][1] = cot * scaleT;
    out[1][2] = -transT;
    out[2][2] = -1.0f;
    out[3][3] = 1.0f;
}

void identity3(float out[3][4]) {
    std::memset(out, 0, sizeof(float) * 12);
    out[0][0] = 1.0f;
    out[1][1] = 1.0f;
    out[2][2] = 1.0f;
}

void qPrefix(float out[3][4]) {
    std::memset(out, 0, sizeof(float) * 12);
    out[0][0] = 0.5f;
    out[0][2] = 0.5f;
    out[1][1] = -0.5f;
    out[1][2] = 0.5f;
    out[2][2] = 1.0f;
}

void mul3x4(const float a[3][4], const float b[3][4], float out[3][4]) {
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 3; ++c) {
            out[r][c] = a[r][0] * b[0][c] + a[r][1] * b[1][c] + a[r][2] * b[2][c];
        }
        out[r][3] = a[r][0] * b[0][3] + a[r][1] * b[1][3] + a[r][2] * b[2][3] + a[r][3];
    }
}

void prefixTimesEffect(const float prefix[3][4], const float effect[4][4], float out[3][4]) {
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 4; ++j) {
            out[i][j] = prefix[i][0] * effect[0][j] + prefix[i][1] * effect[1][j] +
                        prefix[i][2] * effect[2][j] + prefix[i][3] * effect[3][j];
        }
    }
}

void applyTex(const float m[3][4], float x, float y, float z, float& u, float& v) {
    const float s = m[0][0] * x + m[0][1] * y + m[0][2] * z + m[0][3];
    const float t = m[1][0] * x + m[1][1] * y + m[1][2] * z + m[1][3];
    const float q = m[2][0] * x + m[2][1] * y + m[2][2] * z + m[2][3];
    u = s / q;
    v = t / q;
}

void projectEye(const dusk::vision::EyeMatrices& m, float x, float y, float z, float& ndcX, float& ndcY) {
    const float vx = m.viewMtx[0][0] * x + m.viewMtx[0][1] * y + m.viewMtx[0][2] * z + m.viewMtx[0][3];
    const float vy = m.viewMtx[1][0] * x + m.viewMtx[1][1] * y + m.viewMtx[1][2] * z + m.viewMtx[1][3];
    const float vz = m.viewMtx[2][0] * x + m.viewMtx[2][1] * y + m.viewMtx[2][2] * z + m.viewMtx[2][3];
    const float cx = m.projMtx[0][0] * vx + m.projMtx[0][2] * vz;
    const float cy = m.projMtx[1][1] * vy + m.projMtx[1][2] * vz;
    const float cw = -vz;
    ndcX = cx / cw;
    ndcY = cy / cw;
}

} // namespace

@interface ViewProjmapStereoTests : XCTestCase
@end

extern "C" int dusk_vision_test_view_projmap_packets(char* message, int messageSize);

@interface ViewProjmapPacketTests : XCTestCase
@end

@implementation ViewProjmapPacketTests

- (void)testPacketPatcherCoversBMDBlocksDifferedShapeListsAndBakeView {
    char message[512] = {};
    const int failures = dusk_vision_test_view_projmap_packets(message, (int)sizeof(message));
    XCTAssertEqual(failures, 0, @"%s", message);
}

@end

@implementation ViewProjmapStereoTests

- (void)tearDown {
    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::Window2D);
    dusk::vision::begin_eye_pass(0);
    [super tearDown];
}

- (void)checkMode:(int)mode scaleS:(float)scaleS scaleT:(float)scaleT transS:(float)transS transT:(float)transT screenSpace:(BOOL)screenSpace {
    float baseView[3][4], baseProj[4][4];
    makeIdentityView(baseView);
    makeGXPerspective(55.0f, 16.0f / 9.0f, 5.0f, 100000.0f, baseProj);

    float effect[4][4];
    lightPerspective(55.0f, 16.0f / 9.0f, scaleS, scaleT, transS, transT, effect);
    float effectCopy[4][4];
    std::memcpy(effectCopy, effect, sizeof(effect));

    float prefix[3][4];
    if (mode == 9) qPrefix(prefix);
    else identity3(prefix);

    float combined[3][4];
    prefixTimesEffect(prefix, effect, combined);
    float baked[3][4];
    mul3x4(combined, baseView, baked);
    float bakedCopy[3][4];
    std::memcpy(bakedCopy, baked, sizeof(baked));

    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::StereoWindow);
    const auto left = dusk::vision::compute_eye_matrices(0, baseView, baseProj);
    const auto right = dusk::vision::compute_eye_matrices(1, baseView, baseProj);

    const float points[][3] = {
        {0.0f, 0.0f, -200.0f},
        {40.0f, -15.0f, -350.0f},
        {-25.0f, 10.0f, -160.0f},
        {80.0f, 30.0f, -800.0f},
    };

    for (int eye = 0; eye < 2; ++eye) {
        dusk::vision::begin_eye_pass(eye);
        const auto& mats = eye == 0 ? left : right;
        float adjusted[3][4];
        const bool changed = dusk::vision::adjust_view_projmap_tex_mtx(baked, effect, prefix, mode, adjusted);
        XCTAssertTrue(changed);
        XCTAssertEqual(std::memcmp(effect, effectCopy, sizeof(effect)), 0, @"effect matrix must stay untouched");
        XCTAssertEqual(std::memcmp(baked, bakedCopy, sizeof(baked)), 0, @"baked matrix must stay untouched");

        for (const auto& pt : points) {
            // Texgen reads the model-space position. The baked matrix includes the view,
            // so evaluate the adjusted matrix on the model-space point, which is the same
            // as the identity-view world point.
            float u = 0, v = 0;
            applyTex(adjusted, pt[0], pt[1], pt[2], u, v);
            float ndcX = 0, ndcY = 0;
            projectEye(mats, pt[0], pt[1], pt[2], ndcX, ndcY);
            const float expectedU = mode == 9 ? (0.5f + 0.5f * transS + 0.5f * scaleS * ndcX)
                                              : (transS + scaleS * ndcX);
            const float expectedV = mode == 9 ? (0.5f - 0.5f * transT - 0.5f * scaleT * ndcY)
                                              : (transT + scaleT * ndcY);
            XCTAssertEqualWithAccuracy(u, expectedU, 1e-4f, @"eye %d u", eye);
            XCTAssertEqualWithAccuracy(v, expectedV, 1e-4f, @"eye %d v", eye);
            if (screenSpace) {
                XCTAssertEqualWithAccuracy(u, 0.5f + 0.5f * ndcX, 1e-4f);
                XCTAssertEqualWithAccuracy(v, 0.5f - 0.5f * ndcY, 1e-4f);
            }
        }
    }
}

- (void)testViewProjmapMatchesScreenUVForBothEyes {
    // MA02 reflection: mode 9, scale 1, trans -0.01 / 0. Not exactly 0.5+0.5*ndc because of the -0.01 offset,
    // so check the material mapping. A unit screen mapping is checked separately.
    [self checkMode:9 scaleS:1.0f scaleT:1.0f transS:-0.01f transT:0.0f screenSpace:NO];
    [self checkMode:9 scaleS:1.0f scaleT:1.0f transS:0.0f transT:0.0f screenSpace:YES];
    // MA10 refraction: scale 0.49 / -0.49, trans 0.5.
    [self checkMode:9 scaleS:0.49f scaleT:-0.49f transS:0.5f transT:0.5f screenSpace:NO];
    [self checkMode:3 scaleS:0.5f scaleT:-0.5f transS:0.5f transT:0.5f screenSpace:YES];
}

- (void)testNonPerspectiveEffectMatrixIsNotSheared {
    float baseView[3][4], baseProj[4][4];
    makeIdentityView(baseView);
    makeGXPerspective(55.0f, 16.0f / 9.0f, 5.0f, 100000.0f, baseProj);
    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::StereoWindow);
    dusk::vision::compute_eye_matrices(0, baseView, baseProj);
    dusk::vision::begin_eye_pass(0);

    float effect[4][4] = {};
    effect[0][0] = 1.0f;
    effect[1][1] = 1.0f;
    effect[2][2] = 1.0f;
    effect[3][3] = 1.0f;
    float prefix[3][4];
    identity3(prefix);
    float baked[3][4];
    identity3(baked);
    float out[3][4];
    const bool changed = dusk::vision::adjust_view_projmap_tex_mtx(baked, effect, prefix, 9, out);
    XCTAssertFalse(changed);
    XCTAssertEqual(std::memcmp(out, baked, sizeof(baked)), 0);
}

- (void)testTwoDModeLeavesMatrixUntouched {
    float baseView[3][4], baseProj[4][4];
    makeIdentityView(baseView);
    makeGXPerspective(55.0f, 16.0f / 9.0f, 5.0f, 100000.0f, baseProj);
    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::Window2D);
    dusk::vision::compute_eye_matrices(0, baseView, baseProj);
    dusk::vision::begin_eye_pass(0);

    float effect[4][4];
    lightPerspective(55.0f, 16.0f / 9.0f, 0.5f, -0.5f, 0.5f, 0.5f, effect);
    float prefix[3][4];
    identity3(prefix);
    float baked[3][4];
    identity3(baked);
    baked[0][2] = 0.25f;
    float out[3][4];
    XCTAssertFalse(dusk::vision::adjust_view_projmap_tex_mtx(baked, effect, prefix, 3, out));
    XCTAssertEqual(std::memcmp(out, baked, sizeof(baked)), 0);
}

@end
