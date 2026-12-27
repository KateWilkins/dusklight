#include "JSystem/JSystem.h" // IWYU pragma: keep

#include "JSystem/J3DGraphBase/J3DPacket.h"
#if TARGET_PC
#include "dusk/vision_stereo.hpp"
#endif
#include "JSystem/J3DGraphAnimator/J3DModel.h"
#include "JSystem/J3DGraphBase/J3DDrawBuffer.h"
#include "JSystem/J3DGraphBase/J3DMaterial.h"
#include "JSystem/J3DGraphBase/J3DTransform.h"
#include "JSystem/J3DGraphBase/J3DTexture.h"
#include "JSystem/J3DGraphBase/J3DMatBlock.h"
#include "JSystem/J3DGraphBase/J3DShapeMtx.h"
#include "JSystem/JKernel/JKRHeap.h"
#include <os.h>
#include <cstring>
#include "global.h"

#if TARGET_PC
#include <tracy/Tracy.hpp>
#endif

J3DError J3DDisplayListObj::newDisplayList(u32 maxSize) {
    mMaxSize = ALIGN_NEXT(maxSize, 0x20);
    mpDisplayList[0] = JKR_NEW_ARRAY_ARGS(char, mMaxSize, 0x20);
    mpDisplayList[1] = JKR_NEW_ARRAY_ARGS(char, mMaxSize, 0x20);
    mSize = 0;

    if (mpDisplayList[0] == NULL || mpDisplayList[1] == NULL)
        return kJ3DError_Alloc;

    return kJ3DError_Success;
}

J3DError J3DDisplayListObj::newSingleDisplayList(u32 maxSize) {
    mMaxSize = ALIGN_NEXT(maxSize, 0x20);
    mpDisplayList[0] = JKR_NEW_ARRAY_ARGS(char, mMaxSize, 0x20);
    mpDisplayList[1] = mpDisplayList[0];
    mSize = 0;

    if (mpDisplayList[0] == NULL)
        return kJ3DError_Alloc;

    return kJ3DError_Success;
}

int J3DDisplayListObj::single_To_Double() {
    if (mpDisplayList[0] == mpDisplayList[1]) {
        mpDisplayList[1] = JKR_NEW_ARRAY_ARGS(char, mMaxSize, 0x20);

        if (mpDisplayList[1] == NULL)
            return kJ3DError_Alloc;

        memcpy(mpDisplayList[1], mpDisplayList[0], mMaxSize);
        DCStoreRange(mpDisplayList[1], mMaxSize);
    }

    return kJ3DError_Success;
}

void J3DDisplayListObj::setSingleDisplayList(void* pDLData, u32 size) {
    J3D_ASSERT_NULLPTR(148, pDLData != NULL);

    mMaxSize = ALIGN_NEXT(size, 0x20);
    mpDisplayList[0] = pDLData;
    mpDisplayList[1] = mpDisplayList[0];
    mSize = size;
}

void J3DDisplayListObj::swapBuffer() {
    void* pTmp = mpDisplayList[0];
    mpDisplayList[0] = mpDisplayList[1];
    mpDisplayList[1] = pTmp;
}

void J3DDisplayListObj::callDL() const {
    GXCallDisplayList(mpDisplayList[0], mSize);
}

DUSK_GAME_DATA GDLObj J3DDisplayListObj::sGDLObj;

DUSK_GAME_DATA s32 J3DDisplayListObj::sInterruptFlag;

void J3DDisplayListObj::beginDL() {
    swapBuffer();
    sInterruptFlag = OSDisableInterrupts();
    GDInitGDLObj(&sGDLObj, (u8*)mpDisplayList[0], mMaxSize);
    GDSetCurrent(&sGDLObj);
}

u32 J3DDisplayListObj::endDL() {
    GDPadCurr32();
    OSRestoreInterrupts(sInterruptFlag);
    mSize = GDGetGDLObjOffset(&sGDLObj);
    GDFlushCurrToMem();
    GDSetCurrent(NULL);
    return mSize;
}

void J3DDisplayListObj::beginPatch() {
    beginDL();
}

u32 J3DDisplayListObj::endPatch() {
    OSRestoreInterrupts(sInterruptFlag);
    GDSetCurrent(NULL);
    return mSize;
}

int J3DPacket::entry(J3DDrawBuffer* pBuffer) {
    J3D_ASSERT_NULLPTR(290, pBuffer != NULL);
    return 1;
}

void J3DPacket::addChildPacket(J3DPacket* pPacket) {
    J3D_ASSERT_NULLPTR(304, pPacket != NULL);

    if (mpFirstChild == NULL) {
        mpFirstChild = pPacket;
    } else {
        pPacket->setNextPacket(mpFirstChild);
        mpFirstChild = pPacket;
    }
}

static u32 sDifferedRegister[8] = {
    J3DDiffFlag_AmbColor,
    J3DDiffFlag_MatColor,
    J3DDiffFlag_ColorChan,
    J3DDiffFlag_TevReg,
    J3DDiffFlag_Fog,
    J3DDiffFlag_Blend,
    J3DDiffFlag_KonstColor,
    J3DDiffFlag_TevStageIndirect,
};

static s32 sSizeOfDiffered[8] = {
    13,
    13,
    21,
    120,
    55,
    15,
    19,
    45,
};

J3DDrawPacket::J3DDrawPacket() {
    mFlags = 0;
    mpDisplayListObj = NULL;
    mpTexMtxObj = NULL;
}

J3DDrawPacket::~J3DDrawPacket() {}

J3DError J3DDrawPacket::newDisplayList(u32 size) {
    mpDisplayListObj = JKR_NEW J3DDisplayListObj();

    if (mpDisplayListObj == NULL)
        return kJ3DError_Alloc;

    J3DError ret = mpDisplayListObj->newDisplayList(size);
    if (ret != kJ3DError_Success)
        return ret;

    return kJ3DError_Success;
}

J3DError J3DDrawPacket::newSingleDisplayList(u32 size) {
    mpDisplayListObj = JKR_NEW J3DDisplayListObj();

    if (mpDisplayListObj == NULL)
        return kJ3DError_Alloc;

    J3DError ret = mpDisplayListObj->newSingleDisplayList(size);
    if (ret != kJ3DError_Success)
        return ret;

    return kJ3DError_Success;
}

void J3DDrawPacket::draw() {
    callDL();
}

J3DMatPacket::J3DMatPacket() {
    mpInitShapePacket = NULL;
    mpShapePacket = NULL;
    mpMaterial = NULL;
    mMaterialID = 0xFFFFFFFF;
    mpTexture = NULL;
    mpMaterialAnm = NULL;
}

J3DMatPacket::~J3DMatPacket() {}

void J3DMatPacket::addShapePacket(J3DShapePacket* pShape) {
    if (mpShapePacket == NULL) {
        mpShapePacket = pShape;
    } else {
        pShape->setNextPacket(mpShapePacket);
        mpShapePacket = pShape;
    }
}

void J3DMatPacket::beginDiff() {
    mpInitShapePacket->beginDL();
}

void J3DMatPacket::endDiff() {
    mpInitShapePacket->endDL();
}

bool J3DMatPacket::isSame(J3DMatPacket* pOther) const {
    J3D_ASSERT_NULLPTR(521, pOther != NULL);
    return mMaterialID == pOther->mMaterialID && (mMaterialID & 0x80000000) == 0;
}


#if TARGET_PC
#include "JSystem/J3DGraphBase/J3DSys.h"
#include "JSystem/J3DGraphAnimator/J3DJoint.h"
#include "dusk/interp/frame_interpolation.h"
#include <dolphin/gx/GXEnum.h>
#include <dolphin/gx/GXTransform.h>

namespace {
float read_be_f32(const u8* p) {
    const u32 bits = (u32(p[0]) << 24) | (u32(p[1]) << 16) | (u32(p[2]) << 8) | u32(p[3]);
    float value;
    std::memcpy(&value, &bits, sizeof(value));
    return value;
}
void write_be_f32(u8* p, float value) {
    u32 bits;
    std::memcpy(&bits, &value, sizeof(bits));
    p[0] = u8(bits >> 24);
    p[1] = u8(bits >> 16);
    p[2] = u8(bits >> 8);
    p[3] = u8(bits);
}
u16 read_be_u16(const u8* p) {
    return u16((u16(p[0]) << 8) | u16(p[1]));
}

void build_view_projmap_prefix(J3DTexMtx* texMtx, Mtx prefix) {
    const J3DTexMtxInfo& info = texMtx->getTexMtxInfo();
    const u32 mode = info.mInfo & 0x3f;
    const u32 maya = u32(info.mInfo & 0x80) >> 7;
    Mtx srt;
    if (mode == 9) {
        if (maya == 0) J3DGetTextureMtx(info.mSRT, info.mCenter, srt);
        else J3DGetTextureMtxMaya(info.mSRT, srt);
        static Mtx qMtx = {
            {0.5f, 0.0f, 0.5f, 0.0f},
            {0.0f, -0.5f, 0.5f, 0.0f},
            {0.0f, 0.0f, 1.0f, 0.0f},
        };
        MTXConcat(srt, qMtx, prefix);
    } else {
        if (maya == 0) J3DGetTextureMtxOld(info.mSRT, info.mCenter, srt);
        else J3DGetTextureMtxMayaOld(info.mSRT, srt);
        MTXCopy(srt, prefix);
    }
}

// Input matrix passed to J3DTexMtx::calc for ViewProjmap modes, with the active eye view.
// Matches J3DTexGenBlockPatched::calc: concat(view, joint) unless skin-position CPU flag is set.
void build_stereo_view_input(J3DMaterial* material, J3DModel* model, Mtx viewInput) {
    MtxP eyeView = j3dSys.getViewMtx();
    if (eyeView == nullptr) {
        MTXIdentity(viewInput);
        return;
    }
    MTXCopy(eyeView, viewInput);
    if (model == nullptr || material == nullptr || material->getJoint() == nullptr) {
        return;
    }
    if (j3dSys.checkFlag(J3DSysFlag_SkinPosCpu)) {
        return;
    }
    MtxP jointMtx = model->getAnmMtx(material->getJoint()->getJntNo());
    if (jointMtx == nullptr) {
        return;
    }
    Mtx presentedJoint;
    if (dusk::interp::is_presentation_active() &&
        dusk::interp::lookup_replacement(jointMtx, presentedJoint))
    {
        jointMtx = presentedJoint;
    }
    Mtx concat;
    MTXConcat(eyeView, jointMtx, concat);
    MTXCopy(concat, viewInput);
}

bool rebuild_tex_mtx_for_eye(J3DTexMtx* texMtx, const Mtx viewInput, Mtx out) {
    const u32 mode = texMtx->getTexMtxInfo().mInfo & 0x3f;
    if (mode != 3 && mode != 9) {
        return false;
    }
    Mtx prefix;
    build_view_projmap_prefix(texMtx, prefix);
    float result[3][4];
    if (!dusk::vision::rebuild_stereo_view_projmap_tex_mtx(
            texMtx->getTexMtxInfo().mEffectMtx, prefix, int(mode), viewInput, result)) {
        return false;
    }
    std::memcpy(out, result, sizeof(float) * 12);
    return true;
}

struct StereoTexMtxRestore {
    static constexpr int kMax = 16;
    u8* ptr[kMax] = {};
    u8 saved[kMax][48] = {};
    int count = 0;
};

void patch_tex_mtx_command(u8* cmd, J3DTexMtx* texMtx, const Mtx viewInput, StereoTexMtxRestore& restore) {
    if (restore.count >= StereoTexMtxRestore::kMax) return;
    Mtx rebuilt;
    if (!rebuild_tex_mtx_for_eye(texMtx, viewInput, rebuilt)) return;
    u8* floats = cmd + 5;
    restore.ptr[restore.count] = floats;
    std::memcpy(restore.saved[restore.count], floats, 48);
    restore.count++;
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 4; ++c) {
            write_be_f32(floats + (r * 4 + c) * 4, rebuilt[r][c]);
        }
    }
}

bool texgen_loads_matrix(J3DTexGenBlock* block, u32 i, bool skipIdentity) {
    if (block->getTexMtx(i) == nullptr) return false;
    if (skipIdentity) {
        J3DTexCoord* coord = block->getTexCoord(i);
        if (coord != nullptr && coord->getTexGenMtx() == GX_IDENTITY) return false;
    }
    return true;
}

// Material display lists: tex matrix loads start at mTexMtxOffset, one command per loaded slot.
void patch_material_display_list(J3DMaterial* material, J3DDisplayListObj* dl, const Mtx viewInput,
                                 StereoTexMtxRestore& restore) {
    if (material == nullptr || dl == nullptr) return;
    J3DTexGenBlock* block = material->getTexGenBlock();
    if (block == nullptr) return;
    const u32 type = block->getType();
    if (type != 'TGPT' && type != 'TGBC' && type != 'TGB4') return;
    // J3DTexGenBlockPatched::patch loads every non-null tex matrix.
    // J3DTexGenBlockBasic/4::load skip null matrices and GX_IDENTITY generators.
    const bool skipIdentity = type != 'TGPT';
    const u32 slotCount = type == 'TGB4' ? 4 : 8;
    u8* list = dl->getDisplayList(0);
    if (list == nullptr) return;
    const u32 size = dl->getDisplayListSize();
    u32 cursor = block->getTexMtxOffset();
    if (cursor >= size) return;

    for (u32 i = 0; i < slotCount; ++i) {
        if (!texgen_loads_matrix(block, i, skipIdentity)) continue;
        if (cursor + 5 > size || list[cursor] != 0x10) break;
        const u32 len = u32(read_be_u16(list + cursor + 1)) + 1;
        const u32 cmdSize = 5 + len * 4;
        if (cursor + cmdSize > size) break;
        if (len == 12) {
            patch_tex_mtx_command(list + cursor, block->getTexMtx(i), viewInput, restore);
        }
        cursor += cmdSize;
    }
}

// Differed shape display lists reload tex matrices after the material DL.
// J3DTexGenBlockPatched::diffTexMtx loads every non-null tex matrix (no GX_IDENTITY skip).
// Walk the list by command so XF loads are matched by their texture-matrix address.
void patch_shape_display_list(J3DMaterial* material, J3DDisplayListObj* dl, const Mtx viewInput,
                              StereoTexMtxRestore& restore) {
    if (material == nullptr || dl == nullptr) return;
    J3DTexGenBlock* block = material->getTexGenBlock();
    if (block == nullptr) return;
    const u32 type = block->getType();
    if (type != 'TGPT' && type != 'TGBC' && type != 'TGB4') return;
    u8* list = dl->getDisplayList(0);
    if (list == nullptr) return;
    const u32 size = dl->getDisplayListSize();
    u32 cursor = 0;
    while (cursor < size) {
        const u8 opcode = list[cursor] & 0xf8;
        u32 cmdSize = 0;
        if (list[cursor] == 0x00 || list[cursor] == 0x48) {
            cmdSize = 1;
        } else if (list[cursor] == 0x61) {
            cmdSize = 5;
        } else if (list[cursor] == 0x08) {
            cmdSize = 6;
        } else if (list[cursor] >= 0x20 && list[cursor] <= 0x38 && (list[cursor] & 0x07) == 0) {
            cmdSize = 5;
        } else if (list[cursor] == 0x40) {
            cmdSize = 9;
        } else if (list[cursor] == 0x10) {
            if (cursor + 5 > size) break;
            const u32 len = u32(read_be_u16(list + cursor + 1)) + 1;
            cmdSize = 5 + len * 4;
            if (cursor + cmdSize > size) break;
            const u16 addr = read_be_u16(list + cursor + 3);
            if (len == 12 && addr >= 120 && ((addr - 120) % 12) == 0) {
                const u32 index = (addr - 120) / 12;
                if (index < 8 && block->getTexMtx(index) != nullptr) {
                    patch_tex_mtx_command(list + cursor, block->getTexMtx(index), viewInput, restore);
                }
            }
            cursor += cmdSize;
            continue;
        } else {
            break;
        }
        (void)opcode;
        if (cursor + cmdSize > size) break;
        cursor += cmdSize;
    }
}

void restore_stereo_view_projmap(StereoTexMtxRestore& restore) {
    for (int i = 0; i < restore.count; ++i) {
        std::memcpy(restore.ptr[i], restore.saved[i], 48);
    }
    restore.count = 0;
}

bool stereo_view_projmap_candidate(J3DMaterial* material) {
    if (material == nullptr || !dusk::vision::is_stereo_active()) return false;
    if (j3dSys.checkFlag(J3DSysFlag_PostTexMtx)) return false;
    J3DTexGenBlock* block = material->getTexGenBlock();
    if (block == nullptr) return false;
    const u32 type = block->getType();
    return type == 'TGPT' || type == 'TGBC' || type == 'TGB4';
}
} // namespace

// Test entry points: run the same display-list patcher J3DMatPacket::draw uses.
extern "C" int dusk_vision_test_patch_material_dl(J3DMaterial* material, J3DDisplayListObj* dl,
                                                 J3DModel* model, void* restoreStorage) {
    auto* restore = static_cast<StereoTexMtxRestore*>(restoreStorage);
    restore->count = 0;
    if (!stereo_view_projmap_candidate(material)) return 0;
    Mtx viewInput;
    build_stereo_view_input(material, model, viewInput);
    patch_material_display_list(material, dl, viewInput, *restore);
    return restore->count;
}

extern "C" int dusk_vision_test_patch_shape_dl(J3DMaterial* material, J3DDisplayListObj* dl,
                                               J3DModel* model, void* restoreStorage) {
    auto* restore = static_cast<StereoTexMtxRestore*>(restoreStorage);
    restore->count = 0;
    if (!stereo_view_projmap_candidate(material)) return 0;
    Mtx viewInput;
    build_stereo_view_input(material, model, viewInput);
    patch_shape_display_list(material, dl, viewInput, *restore);
    return restore->count;
}

extern "C" void dusk_vision_test_restore_dl(void* restoreStorage) {
    restore_stereo_view_projmap(*static_cast<StereoTexMtxRestore*>(restoreStorage));
}

extern "C" u32 dusk_vision_test_restore_storage_size() {
    return u32(sizeof(StereoTexMtxRestore));
}
#endif


void J3DMatPacket::draw() {
    ZoneScoped;
#if TARGET_PC 
    j3dSys.setTexture(mpTexture);
#endif
    mpMaterial->load();

#if DEBUG && TARGET_PC
    if (mpMaterial->mMaterialName != nullptr) {
        char buf[64];
        snprintf(buf, sizeof(buf), "Mat: %s", mpMaterial->mMaterialName);
        GXPushDebugGroup(buf);
    }
#endif

#if TARGET_PC
    StereoTexMtxRestore stereoTexRestore;
    Mtx stereoViewInput;
    const bool stereoTexCandidate = stereo_view_projmap_candidate(mpMaterial);
    if (stereoTexCandidate) {
        J3DShapePacket* modelPacket = getShapePacket();
        J3DModel* stereoModel = modelPacket != nullptr ? modelPacket->getModel() : nullptr;
        build_stereo_view_input(mpMaterial, stereoModel, stereoViewInput);
        patch_material_display_list(mpMaterial, mpDisplayListObj, stereoViewInput, stereoTexRestore);
    }
#endif
#if TARGET_PC
    if (mpDisplayListObj == NULL) {
        // No pre-baked material display list: load the active-eye texture matrices directly.
        if (stereoTexCandidate) {
            J3DTexGenBlock* block = mpMaterial->getTexGenBlock();
            const u32 type = block->getType();
            const bool skipIdentity = type != 'TGPT';
            const u32 slotCount = type == 'TGB4' ? 4 : 8;
            for (u32 i = 0; i < slotCount; ++i) {
                if (!texgen_loads_matrix(block, i, skipIdentity)) continue;
                J3DTexMtx* texMtx = block->getTexMtx(i);
                Mtx rebuilt;
                if (rebuild_tex_mtx_for_eye(texMtx, stereoViewInput, rebuilt)) {
                    GXLoadTexMtxImm(rebuilt, i * 3 + GX_TEXMTX0, GX_MTX3x4);
                }
            }
        }
    } else
#endif
    {
        callDL();
    }
#if TARGET_PC
    restore_stereo_view_projmap(stereoTexRestore);
#endif

    J3DShapePacket* packet = getShapePacket();
#if TARGET_PC
    packet->mpModel->getVertexBuffer()->setArray();
#endif
    packet->getShape()->loadPreDrawSetting();

    while (packet != NULL) {
        if (packet->getDisplayListObj() != NULL) {
#if TARGET_PC
            StereoTexMtxRestore stereoShapeRestore;
            if (stereoTexCandidate) {
                patch_shape_display_list(mpMaterial, packet->getDisplayListObj(), stereoViewInput, stereoShapeRestore);
            }
#endif
            packet->getDisplayListObj()->callDL();
#if TARGET_PC
            restore_stereo_view_projmap(stereoShapeRestore);
#endif
        }

        packet->drawFast();
        packet = (J3DShapePacket*)packet->getNextPacket();
    }

    J3DShape::resetVcdVatCache();

#if DEBUG && TARGET_PC
    if (mpMaterial->mMaterialName != nullptr) {
        GXPopDebugGroup();
    }
#endif
}

J3DShapePacket::J3DShapePacket() {
    mpShape = NULL;
    mpMtxBuffer = NULL;
    mpBaseMtxPtr = NULL;
    mDiffFlag = 0;
    mpModel = NULL;
}

J3DShapePacket::~J3DShapePacket() {}

u32 J3DShapePacket::calcDifferedBufferSize(u32 diffFlags) {
    u32 bufferSize = 0;

    for (u32 i = 0; i < 8; i++) {
        if ((diffFlags & sDifferedRegister[i]) != 0) {
            bufferSize += sSizeOfDiffered[i];
        }
    }

    u32 lightObjNum = getDiffFlag_LightObjNum(diffFlags);
    bufferSize += lightObjNum * 0x48;

    u32 texGenNum = getDiffFlag_TexGenNum(diffFlags);
    if (texGenNum != 0) {
        u32 mat_texGenNum = mpShape->getMaterial()->getTexGenNum();
        u32 sp30 = texGenNum > mat_texGenNum ? texGenNum : mat_texGenNum;

        if (diffFlags & J3DDiffFlag_TexGen) {
            bufferSize += calcDifferedBufferSize_TexGenSize(sp30);
        } else {
            bufferSize += calcDifferedBufferSize_TexMtxSize(sp30);
        }
    }

    u32 texNoNum = getDiffFlag_TexNoNum(diffFlags);
    if (texNoNum != 0) {
        u8 sp9;
        if (mpShape->getMaterial()->getTevStageNum() > 8) {
            sp9 = 8;
        } else {
            sp9 = mpShape->getMaterial()->getTevStageNum();
        }

        u32 mat_texNoNum = sp9;
        u32 sp24 = texNoNum > mat_texNoNum ? texNoNum : mat_texNoNum;

        if (diffFlags & J3DDiffFlag_TexCoordScale) {
            bufferSize += calcDifferedBufferSize_TexNoAndTexCoordScaleSize(sp24);
        } else {
            bufferSize += calcDifferedBufferSize_TexNoSize(sp24);
        }
    }

    u32 tevStageNum = getDiffFlag_TevStageNum(diffFlags);
    if (tevStageNum != 0) {
        u8 sp8;
        if (mpShape->getMaterial()->getTevStageNum() > 8) {
            sp8 = 8;
        } else {
            sp8 = mpShape->getMaterial()->getTevStageNum();
        }

        u32 mat_tevStageNum = sp8;
        u32 sp18 = tevStageNum > mat_tevStageNum ? tevStageNum : mat_tevStageNum;

        bufferSize += calcDifferedBufferSize_TevStageSize(sp18);
        if (diffFlags & J3DDiffFlag_TevStageIndirect) {
            bufferSize += calcDifferedBufferSize_TevStageDirectSize(sp18);
        }
    }

    return OSRoundUp32B(bufferSize);
}

int J3DShapePacket::newDifferedDisplayList(u32 diffFlags) {
    mDiffFlag = diffFlags;

    u32 bufSize = calcDifferedBufferSize(diffFlags);
    int ret = newDisplayList(bufSize);
    if (ret != kJ3DError_Success) {
        return ret;
    }

    J3DDisplayListObj* dlobj = getDisplayListObj();
    setDisplayListObj(dlobj);
    return kJ3DError_Success;
}

void J3DShapePacket::prepareDraw() const {
    mpModel->getVertexBuffer()->setArray();
    j3dSys.setModel(mpModel);
#if TARGET_PC
    if (mpModel->getMtxCalcMode() == 2) {
        mpModel->prepare_presentation_view();
    } else if (dusk::vision::is_stereo_active()) {
        mpModel->prepare_stereo_view();
    }
#endif
    j3dSys.setShapePacket((J3DShapePacket*)this);

    J3DShapeMtx::setLODFlag(mpModel->checkFlag(J3DMdlFlag_EnableLOD) != 0);

    if (mpModel->checkFlag(J3DMdlFlag_SkinPosCpu)) {
        mpShape->onFlag(J3DShpFlag_SkinPosCpu);
    } else {
        mpShape->offFlag(J3DShpFlag_SkinPosCpu);
    }

    if (mpModel->checkFlag(J3DMdlFlag_SkinNrmCpu) &&
        mpShape->checkFlag(J3DShpFlag_EnableLod) == false)
    {
        mpShape->onFlag(J3DShpFlag_SkinNrmCpu);
    } else {
        mpShape->offFlag(J3DShpFlag_SkinNrmCpu);
    }

    mpShape->setCurrentViewNoPtr(mpMtxBuffer->getCurrentViewNoPtr());
    mpShape->setScaleFlagArray(mpMtxBuffer->getScaleFlagArray());
    mpShape->setDrawMtx(mpMtxBuffer->getDrawMtxPtrPtr());

    if (!mpShape->getNBTFlag()) {
        mpShape->setNrmMtx(mpMtxBuffer->getNrmMtxPtrPtr());
    } else {
        mpShape->setNrmMtx(mpMtxBuffer->mpBumpMtxArr[1][mpShape->getBumpMtxOffset()]);
    }

    mpModel->getModelData()->syncJ3DSysFlags();
}

void J3DShapePacket::draw() {
    if (!checkFlag(J3DShpFlag_Hidden) && mpShape != NULL) {
        prepareDraw();

        if (mpTexMtxObj != NULL) {
            J3DDifferedTexMtx::sTexGenBlock = mpShape->getMaterial()->getTexGenBlock();
            J3DDifferedTexMtx::sTexMtxObj = getTexMtxObj();
        } else {
            J3DDifferedTexMtx::sTexGenBlock = NULL;
        }

        if (mpDisplayListObj != NULL) {
            mpDisplayListObj->callDL();
        }

#if TARGET_PC
        if (dusk::vision::is_skybox_no_zwrite()) {
            GXSetZMode(GX_FALSE, GX_ALWAYS, GX_FALSE);
        }
#endif
        mpShape->draw();
    }
}

void J3DShapePacket::drawFast() {
    ZoneScoped;
    if (!checkFlag(J3DShpFlag_Hidden) && mpShape != NULL) {
        prepareDraw();

        if (mpTexMtxObj != NULL) {
            J3DDifferedTexMtx::sTexGenBlock = mpShape->getMaterial()->getTexGenBlock();
            J3DDifferedTexMtx::sTexMtxObj = getTexMtxObj();
        } else {
            J3DDifferedTexMtx::sTexGenBlock = NULL;
        }

#if TARGET_PC
        if (dusk::vision::is_skybox_no_zwrite()) {
            GXSetZMode(GX_FALSE, GX_ALWAYS, GX_FALSE);
        }
#endif
        mpShape->drawFast();
    }
}

void J3DPacket::draw() {}

int J3DMatPacket::entry(J3DDrawBuffer* pBuffer) {
    J3DDrawBuffer::sortFunc func = J3DDrawBuffer::sortFuncTable[pBuffer->getSortMode()];
    return (pBuffer->*func)(this);
}

#if TARGET_PC
#include <cmath>
#include <cstdio>

namespace {
void test_write_be16(u8* p, u16 v) {
    p[0] = u8(v >> 8);
    p[1] = u8(v);
}
void test_write_be_f32(u8* p, float value) {
    u32 bits;
    std::memcpy(&bits, &value, sizeof(bits));
    p[0] = u8(bits >> 24);
    p[1] = u8(bits >> 16);
    p[2] = u8(bits >> 8);
    p[3] = u8(bits);
}
float test_read_be_f32(const u8* p) {
    const u32 bits = (u32(p[0]) << 24) | (u32(p[1]) << 16) | (u32(p[2]) << 8) | u32(p[3]);
    float value;
    std::memcpy(&value, &bits, sizeof(value));
    return value;
}
u32 test_append_tex_mtx(u8* dl, u32 cursor, u32 index, const float m[3][4]) {
    dl[cursor] = 0x10;
    test_write_be16(dl + cursor + 1, 11);
    test_write_be16(dl + cursor + 3, u16((index * 3 + 30) * 4));
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 4; ++c) {
            test_write_be_f32(dl + cursor + 5 + (r * 4 + c) * 4, m[r][c]);
        }
    }
    return cursor + 53;
}
void test_read_tex_mtx(const u8* dl, u32 cursor, float out[3][4]) {
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 4; ++c) {
            out[r][c] = test_read_be_f32(dl + cursor + 5 + (r * 4 + c) * 4);
        }
    }
}
void test_light_perspective(float fovYDeg, float aspect, float scaleS, float scaleT, float transS, float transT, float out[4][4]) {
    std::memset(out, 0, sizeof(float) * 16);
    const float cot = 1.0f / std::tan(fovYDeg * 3.14159265358979323846f / 360.0f);
    out[0][0] = scaleS * (cot / aspect);
    out[0][2] = -transS;
    out[1][1] = cot * scaleT;
    out[1][2] = -transT;
    out[2][2] = -1.0f;
    out[3][3] = 1.0f;
}
void test_prefix(int mode, float out[3][4]) {
    std::memset(out, 0, sizeof(float) * 12);
    if (mode == 9) {
        out[0][0] = 0.5f;
        out[0][2] = 0.5f;
        out[1][1] = -0.5f;
        out[1][2] = 0.5f;
        out[2][2] = 1.0f;
    } else {
        out[0][0] = 1.0f;
        out[1][1] = 1.0f;
        out[2][2] = 1.0f;
    }
}
void test_mul3x4(const float a[3][4], const float b[3][4], float out[3][4]) {
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 3; ++c) {
            out[r][c] = a[r][0] * b[0][c] + a[r][1] * b[1][c] + a[r][2] * b[2][c];
        }
        out[r][3] = a[r][0] * b[0][3] + a[r][1] * b[1][3] + a[r][2] * b[2][3] + a[r][3];
    }
}
void test_bake(int mode, const float effect[4][4], const float view[3][4], float out[3][4]) {
    float prefix[3][4];
    test_prefix(mode, prefix);
    float projected[3][4];
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 4; ++j) {
            projected[i][j] = prefix[i][0] * effect[0][j] + prefix[i][1] * effect[1][j] +
                              prefix[i][2] * effect[2][j] + prefix[i][3] * effect[3][j];
        }
    }
    test_mul3x4(projected, view, out);
}
void test_apply(const float m[3][4], const float p[3], float& u, float& v) {
    const float s = m[0][0] * p[0] + m[0][1] * p[1] + m[0][2] * p[2] + m[0][3];
    const float t = m[1][0] * p[0] + m[1][1] * p[1] + m[1][2] * p[2] + m[1][3];
    const float q = m[2][0] * p[0] + m[2][1] * p[1] + m[2][2] * p[2] + m[2][3];
    u = s / q;
    v = t / q;
}
void test_project(const dusk::vision::EyeMatrices& m, const float p[3], float& ndcX, float& ndcY) {
    const float vx = m.viewMtx[0][0] * p[0] + m.viewMtx[0][1] * p[1] + m.viewMtx[0][2] * p[2] + m.viewMtx[0][3];
    const float vy = m.viewMtx[1][0] * p[0] + m.viewMtx[1][1] * p[1] + m.viewMtx[1][2] * p[2] + m.viewMtx[1][3];
    const float vz = m.viewMtx[2][0] * p[0] + m.viewMtx[2][1] * p[1] + m.viewMtx[2][2] * p[2] + m.viewMtx[2][3];
    ndcX = (m.projMtx[0][0] * vx + m.projMtx[0][2] * vz) / -vz;
    ndcY = (m.projMtx[1][1] * vy + m.projMtx[1][2] * vz) / -vz;
}

struct TestNote {
    char* message;
    int size;
    int failures = 0;
    void fail(const char* text) {
        failures++;
        if (message != nullptr && size > 0 && message[0] == '\0') {
            std::snprintf(message, size_t(size), "%s", text);
        }
    }
};
} // namespace

extern "C" int dusk_vision_test_view_projmap_packets(char* message, int messageSize) {
    TestNote note{message, messageSize};
    if (message != nullptr && messageSize > 0) message[0] = '\0';

    float baseView[3][4] = {};
    baseView[0][0] = baseView[1][1] = baseView[2][2] = 1.0f;
    baseView[0][3] = 12.0f;
    float baseProj[4][4] = {};
    const float cot = 1.0f / std::tan(55.0f * 3.14159265358979323846f / 360.0f);
    const float nearZ = 5.0f;
    const float farZ = 100000.0f;
    const float invNF = 1.0f / (farZ - nearZ);
    baseProj[0][0] = cot / (16.0f / 9.0f);
    baseProj[1][1] = cot;
    baseProj[2][2] = -nearZ * invNF;
    baseProj[2][3] = -(farZ * nearZ) * invNF;
    baseProj[3][2] = -1.0f;

    float effect[4][4];
    test_light_perspective(55.0f, 16.0f / 9.0f, 0.49f, -0.49f, 0.5f, 0.5f, effect);

    const float points[][3] = {
        {0.0f, 0.0f, -200.0f},
        {40.0f, -15.0f, -350.0f},
        {-25.0f, 10.0f, -160.0f},
    };

    const u32 types[3] = {'TGBC', 'TGB4', 'TGPT'};
    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::StereoWindow);
    const auto left = dusk::vision::compute_eye_matrices(0, baseView, baseProj);
    const auto right = dusk::vision::compute_eye_matrices(1, baseView, baseProj);

    alignas(8) u8 restoreStorage[1024];
    if (dusk_vision_test_restore_storage_size() > sizeof(restoreStorage)) {
        note.fail("restore storage too small");
        return note.failures;
    }

    for (u32 type : types) {
        for (int eyeBaked = 0; eyeBaked < 2; ++eyeBaked) {
            for (int eye = 0; eye < 2; ++eye) {
                dusk::vision::begin_eye_pass(eye);
                const auto& mats = eye == 0 ? left : right;
                Mtx eyeView;
                std::memcpy(eyeView, mats.viewMtx, sizeof(Mtx));
                j3dSys.setViewMtx(eyeView);

                J3DTexGenBlock* block = nullptr;
                if (type == 'TGBC') block = new J3DTexGenBlockBasic();
                else if (type == 'TGB4') block = new J3DTexGenBlock4();
                else block = new J3DTexGenBlockPatched();

                J3DMaterial material;
                material.mTexGenBlock = block;
                J3DTexMtx texMtx;
                J3DTexMtxInfo& info = texMtx.getTexMtxInfo();
                info.mInfo = 9;
                info.mProjection = GX_MTX3x4;
                info.mSRT.mScaleX = 1.0f;
                info.mSRT.mScaleY = 1.0f;
                info.mSRT.mRotation = 0;
                info.mSRT.mTranslationX = 0.0f;
                info.mSRT.mTranslationY = 0.0f;
                std::memcpy(info.mEffectMtx, effect, sizeof(Mtx44));
                block->setTexMtx(0, &texMtx);
                block->getTexCoord(0)->setTexGenMtx(GX_TEXMTX0);

                J3DMatPacket packet;
                packet.setMaterial(&material);

                float baked[3][4];
                test_bake(9, effect, eyeBaked ? mats.viewMtx : baseView, baked);

                alignas(32) u8 materialBytes[128] = {};
                materialBytes[0] = 0x61;
                const u32 materialCmd = 5;
                test_append_tex_mtx(materialBytes, materialCmd, 0, baked);
                J3DDisplayListObj materialDL;
                materialDL.setSingleDisplayList(materialBytes, materialCmd + 53);
                block->setTexMtxOffset(materialCmd);
                packet.setDisplayListObj(&materialDL);

                alignas(32) u8 shapeBytes[160] = {};
                shapeBytes[0] = 0x61;
                const u32 shapeCmd = 5;
                const u32 shapeEnd = test_append_tex_mtx(shapeBytes, shapeCmd, 0, baked);
                shapeBytes[shapeEnd] = 0x08;
                J3DDisplayListObj shapeDL;
                shapeDL.setSingleDisplayList(shapeBytes, shapeEnd + 6);

                u8 materialBefore[128];
                u8 shapeBefore[160];
                std::memcpy(materialBefore, materialBytes, sizeof(materialBefore));
                std::memcpy(shapeBefore, shapeBytes, sizeof(shapeBefore));

                const int patched = dusk_vision_test_patch_material_dl(packet.getMaterial(), packet.getDisplayListObj(), nullptr, restoreStorage);
                if (patched != 1) note.fail("material display list was not patched");
                float got[3][4];
                test_read_tex_mtx(materialBytes, materialCmd, got);
                for (const auto& pt : points) {
                    float u = 0, v = 0, ndcX = 0, ndcY = 0;
                    test_apply(got, pt, u, v);
                    test_project(mats, pt, ndcX, ndcY);
                    const float expectedU = 0.5f + 0.5f * 0.5f + 0.5f * 0.49f * ndcX;
                    const float expectedV = 0.5f - 0.5f * 0.5f - 0.5f * (-0.49f) * ndcY;
                    if (std::fabs(u - expectedU) > 1e-4f || std::fabs(v - expectedV) > 1e-4f) {
                        note.fail("material display list UV does not match the active eye");
                    }
                }
                dusk_vision_test_restore_dl(restoreStorage);
                if (std::memcmp(materialBefore, materialBytes, sizeof(materialBefore)) != 0) {
                    note.fail("material display list was not restored");
                }

                const int shapePatched = dusk_vision_test_patch_shape_dl(packet.getMaterial(), &shapeDL, nullptr, restoreStorage);
                if (shapePatched != 1) note.fail("differed shape display list was not patched");
                test_read_tex_mtx(shapeBytes, shapeCmd, got);
                for (const auto& pt : points) {
                    float u = 0, v = 0, ndcX = 0, ndcY = 0;
                    test_apply(got, pt, u, v);
                    test_project(mats, pt, ndcX, ndcY);
                    const float expectedU = 0.5f + 0.5f * 0.5f + 0.5f * 0.49f * ndcX;
                    const float expectedV = 0.5f - 0.5f * 0.5f - 0.5f * (-0.49f) * ndcY;
                    if (std::fabs(u - expectedU) > 1e-4f || std::fabs(v - expectedV) > 1e-4f) {
                        note.fail("differed shape display list UV does not match the active eye");
                    }
                }
                dusk_vision_test_restore_dl(restoreStorage);
                if (std::memcmp(shapeBefore, shapeBytes, sizeof(shapeBefore)) != 0) {
                    note.fail("differed shape display list was not restored");
                }
                if (std::memcmp(texMtx.getTexMtxInfo().mEffectMtx, effect, sizeof(Mtx44)) != 0) {
                    note.fail("effect matrix was mutated");
                }
                delete block;
            }
        }
    }

    // Base-view bake and eye-view bake must produce the same active-eye matrix.
    {
        dusk::vision::begin_eye_pass(0);
        Mtx eyeView;
        std::memcpy(eyeView, left.viewMtx, sizeof(Mtx));
        j3dSys.setViewMtx(eyeView);
        float results[2][3][4];
        for (int i = 0; i < 2; ++i) {
            J3DTexGenBlockBasic block;
            J3DMaterial material;
            material.mTexGenBlock = &block;
            J3DTexMtx texMtx;
            J3DTexMtxInfo& info = texMtx.getTexMtxInfo();
            info.mInfo = 9;
            info.mSRT.mScaleX = 1.0f;
            info.mSRT.mScaleY = 1.0f;
            std::memcpy(info.mEffectMtx, effect, sizeof(Mtx44));
            block.setTexMtx(0, &texMtx);
            block.getTexCoord(0)->setTexGenMtx(GX_TEXMTX0);
            float baked[3][4];
            test_bake(9, effect, i == 0 ? baseView : left.viewMtx, baked);
            alignas(32) u8 bytes[128] = {};
            test_append_tex_mtx(bytes, 0, 0, baked);
            J3DDisplayListObj dl;
            dl.setSingleDisplayList(bytes, 53);
            block.setTexMtxOffset(0);
            if (dusk_vision_test_patch_material_dl(&material, &dl, nullptr, restoreStorage) != 1) {
                note.fail("bake-view comparison did not patch");
            }
            test_read_tex_mtx(bytes, 0, results[i]);
            dusk_vision_test_restore_dl(restoreStorage);
        }
        if (std::memcmp(results[0], results[1], sizeof(results[0])) != 0) {
            note.fail("base-view bake and eye-view bake produced different active-eye matrices");
        }
    }

    // Non-perspective effect matrix and 2D mode leave both display lists untouched.
    {
        float ortho[4][4] = {};
        ortho[0][0] = ortho[1][1] = ortho[2][2] = ortho[3][3] = 1.0f;
        float baked[3][4] = {};
        baked[0][0] = baked[1][1] = baked[2][2] = 1.0f;
        baked[0][2] = 0.25f;

        auto checkUntouched = [&](u32 type, const float* effectMtx, const char* label) {
            J3DTexGenBlock* block = type == 'TGB4' ? static_cast<J3DTexGenBlock*>(new J3DTexGenBlock4())
                                                   : static_cast<J3DTexGenBlock*>(new J3DTexGenBlockBasic());
            J3DMaterial material;
            material.mTexGenBlock = block;
            J3DTexMtx texMtx;
            texMtx.getTexMtxInfo().mInfo = 9;
            texMtx.getTexMtxInfo().mSRT.mScaleX = 1.0f;
            texMtx.getTexMtxInfo().mSRT.mScaleY = 1.0f;
            std::memcpy(texMtx.getTexMtxInfo().mEffectMtx, effectMtx, sizeof(Mtx44));
            block->setTexMtx(0, &texMtx);
            block->getTexCoord(0)->setTexGenMtx(GX_TEXMTX0);
            alignas(32) u8 bytes[128] = {};
            test_append_tex_mtx(bytes, 0, 0, baked);
            u8 before[128];
            std::memcpy(before, bytes, sizeof(before));
            J3DDisplayListObj dl;
            dl.setSingleDisplayList(bytes, 53);
            block->setTexMtxOffset(0);
            alignas(32) u8 shape[128] = {};
            test_append_tex_mtx(shape, 0, 0, baked);
            u8 shapeBefore[128];
            std::memcpy(shapeBefore, shape, sizeof(shapeBefore));
            J3DDisplayListObj shapeDL;
            shapeDL.setSingleDisplayList(shape, 53);
            if (dusk_vision_test_patch_material_dl(&material, &dl, nullptr, restoreStorage) != 0 ||
                dusk_vision_test_patch_shape_dl(&material, &shapeDL, nullptr, restoreStorage) != 0 ||
                std::memcmp(before, bytes, sizeof(before)) != 0 ||
                std::memcmp(shapeBefore, shape, sizeof(shapeBefore)) != 0) {
                note.fail(label);
            }
            delete block;
        };

        dusk::vision::set_stereo_mode(dusk::vision::StereoMode::StereoWindow);
        dusk::vision::compute_eye_matrices(0, baseView, baseProj);
        dusk::vision::begin_eye_pass(0);
        checkUntouched('TGBC', &ortho[0][0], "non-perspective effect matrix was modified");

        dusk::vision::set_stereo_mode(dusk::vision::StereoMode::Window2D);
        dusk::vision::compute_eye_matrices(0, baseView, baseProj);
        dusk::vision::begin_eye_pass(0);
        checkUntouched('TGB4', &effect[0][0], "2D mode modified a display list");
    }

    dusk::vision::set_stereo_mode(dusk::vision::StereoMode::Window2D);
    dusk::vision::begin_eye_pass(0);
    return note.failures;
}
#endif
