//
//  QCSamplerPlanar.h
//  QCore
//
//  Tier 1 平面单应采样解码声明（实现见 QCSamplerPlanar.m）。
//

#import "QCSamplerInternal.h"
#import "QCAlignment.h"
#import "QCFinder.h"
#import "QCGroup.h"


/// Tier 1 平面单应采样：由定位图案三元组与可选对齐图案估计单应变换，采样模块矩阵并调用 QCDecodeMatrix 解码。
/// @param gray 可选灰度图，用于亚像素与置信度采样；与 bm 至少提供一个非 nil。
/// @param bm 可选二值位矩阵，用于模块黑白采样；与 gray 至少提供一个非 nil。
/// @param integ 可选积分图，用于采样过程中的局部阈值判断；可为 NULL。
/// @param set 定位图案三元组（TL/TR/BL 中心、模块尺寸与得分）。
/// @param outCtx 可选输出，写入本次采样得到的平面上下文（维度、初估单应、右下对齐点与合理性），供 Tier 3/4 复用。
/// @param outQuad 可选输出，解码成功时写入图像坐标系下估计的二维码四角（TL, TR, BR, BL）。
/// @return 解码成功返回 QCDecodeResult 对象；未识别或参数无效返回 nil。
FOUNDATION_EXPORT QCDecodeResult * QCSamplePlanar(QCGrayImage * gray,
                                                           QCBitMatrix * bm,
                                                           QCIntegralImage * integ,
                                                           QCFinderPatternSet set,
                                                           QCPlanarContext * outCtx,
                                                           QCQuad * outQuad);


// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

/// 根据二维码维度返回平面采样允许的最大边偏移搜索次数。
/// @param dim 二维码矩阵维度。
/// @return 返回最大边偏移预算（高版本码收紧为 2，其余为 4）。
static inline int QCSamplerPlanarShiftBudget(int dim) {
    return dim > 57 ? 2 : 4;
}

typedef struct {
    QCGrayImage *gray;
    QCBitMatrix *bm;
    QCIntegralImage *integ;
    QCFinderPatternSet set;
    QCPoint estBR;
    double legLen;
    BOOL hasInter;
    QCPoint brInter;
    BOOL hasAlignInter;
    QCPoint brAlignInter;
    BOOL hasCornerOut;
    QCPoint tlOut;
    QCPoint trOut;
    QCPoint brCornerOut;
    QCPoint blOut;
    BOOL fromFinderVersionBits;
    BOOL dimLocked;
    QCPlanarContext bestCtx;
    BOOL testedDims[256];
} QCPlanarState;

/// QCPlanarMarkPlausible：二维码检测相关计算。
/// @param S 平面采样状态。
/// @param st 网格验证统计结果。
static inline void QCPlanarMarkPlausible(QCPlanarState *S, QCGridValidateStats st) {
    if (st.valid || (st.coreHits >= 2 && (st.rowRatio >= 0.32 || st.colRatio >= 0.32 ||
                                          (st.fmtOK && st.fmtHD <= 2)))) {
        S->bestCtx.plausible = YES;
    }
}

/// QCSamplePlanarTryDim：二维码检测相关计算。
/// @param S 平面采样状态。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param outQuad 输出四边形指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static inline QCDecodeResult *QCSamplePlanarTryDim(QCPlanarState *S, int dim, QCQuad *outQuad) {
    if (S->testedDims[dim] || dim < 21 || dim > 177 || (dim - 21) % 4 != 0) {
        return nil;
    }
    S->testedDims[dim] = YES;

    QCGrayImage *gray = S->gray;
    QCBitMatrix *bm = S->bm;
    QCIntegralImage *integ = S->integ;
    QCFinderPatternSet set = S->set;

    QCTransform hExtrap, hInter, hCornerOut, initH;
    memset(&hExtrap, 0, sizeof(hExtrap));
    memset(&hInter, 0, sizeof(hInter));
    memset(&hCornerOut, 0, sizeof(hCornerOut));

    BOOL okExtrap = QCMakeFinderTransform(dim, set.tl.center, set.tr.center, S->estBR, set.bl.center, NO, &hExtrap);
    hInter = hExtrap;
    BOOL okInter = NO;
    if (S->hasInter) {
        okInter = QCMakeFinderTransform(dim, set.tl.center, set.tr.center, S->brInter, set.bl.center, YES, &hInter);
    }
    BOOL okCornerH = NO;
    if (S->hasCornerOut) {
        double d = (double)dim;
        QCQuad src = QCQuadMake(QCPointMake(0, 0), QCPointMake(d, 0), QCPointMake(d, d), QCPointMake(0, d));
        QCQuad dst = QCQuadMake(S->tlOut, S->trOut, S->brCornerOut, S->blOut);
        okCornerH = QCTransformGeneral(src, dst, &hCornerOut);
    }

    initH = hExtrap;
    BOOL okInit = okExtrap;
    BOOL hasPerspectiveBR = NO;
    if (okCornerH) {
        initH = hCornerOut;
        okInit = YES;
        hasPerspectiveBR = YES;
    } else if (okInter) {
        initH = hInter;
        okInit = YES;
        hasPerspectiveBR = YES;
    } else if (S->hasAlignInter && dim > 21) {
        QCTransform hA;
        if (QCMakeAlignTransform(dim, set.tl.center, set.tr.center, S->brAlignInter, set.bl.center, &hA)) {
            initH = hA;
            okInit = YES;
            hasPerspectiveBR = YES;
        }
    }
    if (!okInit) { return nil; }

    if (S->bestCtx.dim == 0) {
        S->bestCtx.dim = dim;
        S->bestCtx.baseH = initH;
        S->bestCtx.brAlign = QCPointZero();
        S->bestCtx.brAlignFound = NO;
        S->bestCtx.plausible = NO;
    }

    // 版本信息校验（dim >= 45 即 Version >= 7）
    if (dim >= 45 && !S->fromFinderVersionBits && hasPerspectiveBR) {
        int ver = 0;
        if (QCReadVersionBits(gray, bm, integ, dim, initH, &ver)) {
            int verDim = 17 + 4 * ver;
            if (verDim != dim && !S->testedDims[verDim]) {
                if (okCornerH) {
                    double dV = (double)verDim;
                    QCTransform hV;
                    QCQuad src = QCQuadMake(QCPointMake(0, 0), QCPointMake(dV, 0), QCPointMake(dV, dV), QCPointMake(0, dV));
                    QCQuad dst = QCQuadMake(S->tlOut, S->trOut, S->brCornerOut, S->blOut);
                    if (QCTransformGeneral(src, dst, &hV)) {
                        dim = verDim;
                        initH = hV;
                        hCornerOut = hV;
                        S->testedDims[dim] = YES;
                        S->bestCtx.dim = dim;
                        S->bestCtx.baseH = initH;
                        S->bestCtx.plausible = YES;
                        S->dimLocked = YES;
                    }
                } else if (okInter) {
                    QCTransform hV;
                    if (QCMakeFinderTransform(verDim, set.tl.center, set.tr.center, S->brInter, set.bl.center, YES, &hV)) {
                        dim = verDim;
                        initH = hV;
                        S->testedDims[dim] = YES;
                        S->bestCtx.dim = dim;
                        S->bestCtx.baseH = initH;
                        S->bestCtx.plausible = YES;
                        S->dimLocked = YES;
                    }
                }
            } else if (verDim == dim) {
                S->bestCtx.plausible = YES;
                S->dimLocked = YES;
            }
        }
    }

    QCGridValidateStats initStats;
    memset(&initStats, 0, sizeof(initStats));
    BOOL hasInitStats = NO;
    BOOL skipInit = NO;

    double avgMS = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;

    if (dim > 21) {
        QCProjection initProj = ^QCPoint(double u, double v) {
            return QCTransformProject(initH, u, v);
        };
        initStats = QCQuickValidateGridStats(gray, bm, integ, dim, initProj);
        hasInitStats = YES;
        QCPlanarMarkPlausible(S, initStats);
        if (initStats.verMatched) { S->dimLocked = YES; }
        if (initStats.coreHits == 0 && !S->hasAlignInter) { return nil; }
        if (dim > 45 && !S->fromFinderVersionBits && !S->hasAlignInter &&
            initStats.coreHits < 3 && initStats.rowRatio < 0.25 && initStats.colRatio < 0.25) {
            return nil;
        }

        double maxMS = fmax(set.tl.moduleSize, fmax(set.tr.moduleSize, set.bl.moduleSize));
        double minMS = fmin(set.tl.moduleSize, fmin(set.tr.moduleSize, set.bl.moduleSize));
        double brMS = avgMS;
        if (maxMS > minMS * 1.20) {
            double estBRMS = set.tr.moduleSize + set.bl.moduleSize - set.tl.moduleSize;
            if (estBRMS < minMS * 0.7) {
                estBRMS = minMS * 0.7;
            } else if (estBRMS > maxMS * 1.5) {
                estBRMS = maxMS * 1.5;
            }
            brMS = estBRMS;
        }
        double searchR = fmax(8.0, avgMS * 5.5);
        if (maxMS > minMS * 1.25) {
            searchR = fmax(searchR, maxMS * 6.5);
        }
        QCPoint estAlign = QCTransformProject(initH, (double)dim - 6.5, (double)dim - 6.5);
        QCPoint brCandidates[3];
        int nCand = 0;
        #define ADD_BR_CAND_(ptv) do { \
            QCPoint _pt = (ptv); \
            BOOL _dup = NO; \
            for (int _i = 0; _i < nCand; _i++) { if (QCDist(_pt, brCandidates[_i]) < searchR * 0.4) { _dup = YES; break; } } \
            if (!_dup && nCand < 3) { brCandidates[nCand++] = _pt; } \
        } while (0)
        if (okCornerH) { ADD_BR_CAND_(estAlign); }
        if (S->hasAlignInter) { ADD_BR_CAND_(S->brAlignInter); }
        if (!okCornerH) { ADD_BR_CAND_(estAlign); }
        if (okInter && okCornerH) {
            ADD_BR_CAND_(QCTransformProject(hInter, (double)dim - 6.5, (double)dim - 6.5));
        }
        #undef ADD_BR_CAND_

        QCPoint brAlign = QCPointZero();
        BOOL okA = NO;
        for (int ci = 0; ci < nCand; ci++) {
            QCPoint candAlign;
            BOOL okCand = QCLocateAlignmentPatternImpl(bm, gray, brMS, brCandidates[ci], searchR, &candAlign);
            if (!okCand && fabs(brMS - avgMS) > avgMS * 0.12) {
                okCand = QCLocateAlignmentPatternImpl(bm, gray, avgMS, brCandidates[ci], searchR, &candAlign);
            }
            if (!okCand) { continue; }
            if (!okA) {
                brAlign = candAlign;
                okA = YES;
            }
            QCTransform hAlign;
            if (QCMakeAlignTransform(dim, set.tl.center, set.tr.center, candAlign, set.bl.center, &hAlign)) {
                BOOL wasPlausible = S->bestCtx.plausible;
                if (ci == 0 || !S->bestCtx.brAlignFound) {
                    S->bestCtx.dim = dim;
                    S->bestCtx.baseH = hAlign;
                    S->bestCtx.brAlign = candAlign;
                    S->bestCtx.brAlignFound = YES;
                    S->bestCtx.plausible = wasPlausible;
                }
                QCProjection alignProj = ^QCPoint(double u, double v) {
                    return QCTransformProject(hAlign, u, v);
                };
                QCGridValidateStats stAlign;
                QCQuad quad;
                QCDecodeResult *res = QCSampleAndDecodeWithStatsShifts(gray, bm, integ, dim, alignProj, &stAlign, &quad, QCSamplerPlanarShiftBudget(dim));
                if (res != nil) {
                    if (outQuad) { *outQuad = quad; }
                    return res;
                }
                QCPlanarMarkPlausible(S, stAlign);
                if (wasPlausible) { S->bestCtx.plausible = YES; }
                if (stAlign.verMatched) { S->dimLocked = YES; }
                if (ci == 0 && QCDist(candAlign, estAlign) < 0.15) {
                    skipInit = YES;
                }
            }
        }
        if (S->hasAlignInter && (!okA || QCDist(brAlign, S->brAlignInter) > 0.75)) {
            QCTransform hAlignInt;
            if (QCMakeAlignTransform(dim, set.tl.center, set.tr.center, S->brAlignInter, set.bl.center, &hAlignInt)) {
                QCProjection aiProj = ^QCPoint(double u, double v) {
                    return QCTransformProject(hAlignInt, u, v);
                };
                QCGridValidateStats stAI;
                QCQuad quad;
                QCDecodeResult *res = QCSampleAndDecodeWithStatsShifts(gray, bm, integ, dim, aiProj, &stAI, &quad, QCSamplerPlanarShiftBudget(dim));
                if (res != nil) {
                    if (outQuad) { *outQuad = quad; }
                    return res;
                }
                QCPlanarMarkPlausible(S, stAI);
                if (stAI.verMatched) { S->dimLocked = YES; }
            }
        }
    }

    if (!skipInit) {
        if (hasInitStats) {
            if (initStats.valid) {
                QCProjection initProj = ^QCPoint(double u, double v) {
                    return QCTransformProject(initH, u, v);
                };
                QCQuad quad;
                QCDecodeResult *res = QCSampleAndDecodeWithStatsShifts(gray, bm, integ, dim, initProj, NULL, &quad, QCSamplerPlanarShiftBudget(dim));
                if (res != nil) {
                    if (outQuad) { *outQuad = quad; }
                    return res;
                }
            }
        } else {
            QCProjection initProj = ^QCPoint(double u, double v) {
                return QCTransformProject(initH, u, v);
            };
            QCGridValidateStats stInit;
            QCQuad quad;
            QCDecodeResult *res = QCSampleAndDecodeWithStatsShifts(gray, bm, integ, dim, initProj, &stInit, &quad, QCSamplerPlanarShiftBudget(dim));
            if (res != nil) {
                if (outQuad) { *outQuad = quad; }
                return res;
            }
            QCPlanarMarkPlausible(S, stInit);
            if (stInit.fmtOK && stInit.fmtHD <= 1 && stInit.rowRatio >= 0.85 && stInit.colRatio >= 0.85) {
                S->dimLocked = YES;
            }
        }
    }

    if (okCornerH && okInter && QCDist(S->brCornerOut, S->brInter) >= 0.35) {
        QCProjection interProj = ^QCPoint(double u, double v) {
            return QCTransformProject(hInter, u, v);
        };
        QCGridValidateStats stInt;
        QCQuad quad;
        QCDecodeResult *res = QCSampleAndDecodeWithStatsShifts(gray, bm, integ, dim, interProj, &stInt, &quad, QCSamplerPlanarShiftBudget(dim));
        if (res != nil) {
            if (outQuad) { *outQuad = quad; }
            return res;
        }
        QCPlanarMarkPlausible(S, stInt);
    }

    if ((okCornerH || okInter) && okExtrap &&
        (!okCornerH || QCDist(S->brCornerOut, S->estBR) >= 0.35) &&
        (!okInter || QCDist(S->brInter, S->estBR) >= 0.35)) {
        QCProjection extrapProj = ^QCPoint(double u, double v) {
            return QCTransformProject(hExtrap, u, v);
        };
        QCGridValidateStats stExt;
        QCQuad quad;
        QCDecodeResult *res = QCSampleAndDecodeWithStatsShifts(gray, bm, integ, dim, extrapProj, &stExt, &quad, QCSamplerPlanarShiftBudget(dim));
        if (res != nil) {
            if (outQuad) { *outQuad = quad; }
            return res;
        }
        QCPlanarMarkPlausible(S, stExt);
    }
    return nil;
}

/// QCSamplePlanar：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图像。
/// @param set 查找器图案集合体。
/// @param outCtx 平面采样上下文输出指针。
/// @param outQuad 输出四边形指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCDecodeResult *QCSamplePlanar(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                               QCFinderPatternSet set, QCPlanarContext *outCtx, QCQuad *outQuad) {
    QCPlanarContext zeroCtx;
    memset(&zeroCtx, 0, sizeof(zeroCtx));
    if (outCtx) { *outCtx = zeroCtx; }

    int dimCount = 0;
    int *dimsRaw = QCGuessCandidateDims(bm, set, &dimCount);
    if (dimCount == 0 || dimsRaw == NULL) {
        free(dimsRaw);
        return nil;
    }
    int dims[16];
    if (dimCount > 16) { dimCount = 16; }
    memcpy(dims, dimsRaw, (size_t)dimCount * sizeof(int));
    free(dimsRaw);

    double avgMS = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;

    QCPlanarState S;
    S.gray = gray;
    S.bm = bm;
    S.integ = integ;
    S.set = set;
    S.estBR = QCPointAdd(QCPointSub(set.tr.center, set.tl.center), set.bl.center);
    S.legLen = fmax(QCDist(set.tl.center, set.tr.center), QCDist(set.tl.center, set.bl.center));
    S.hasInter = NO;
    S.brInter = QCPointZero();
    S.hasAlignInter = NO;
    S.brAlignInter = QCPointZero();
    S.hasCornerOut = NO;
    S.tlOut = QCPointZero();
    S.trOut = QCPointZero();
    S.brCornerOut = QCPointZero();
    S.blOut = QCPointZero();
    S.fromFinderVersionBits = NO;
    S.dimLocked = NO;
    memset(&S.bestCtx, 0, sizeof(S.bestCtx));
    memset(S.testedDims, 0, sizeof(S.testedDims));

    QCPoint uDir = QCPointNormalize(QCPointSub(set.tr.center, set.tl.center));
    QCPoint vDir = QCPointNormalize(QCPointSub(set.bl.center, set.tl.center));

    // 追踪外侧 QR 边缘（u = dim, v = dim）
    QCRegressionLine *lineRight = QCTraceFinderEdge(bm, set.tr.center, vDir, uDir, set.tr.moduleSize, 3);
    QCRegressionLine *lineBottom = QCTraceFinderEdge(bm, set.bl.center, uDir, vDir, set.bl.moduleSize, 3);
    QCPoint brInter;
    BOOL hasInter = QCRegressionLineIntersect(lineRight, lineBottom, &brInter);
    if (hasInter) {
        if (QCDist(brInter, S.estBR) > S.legLen * 0.75 ||
            (brInter.x - set.tl.center.x) * (S.estBR.x - set.tl.center.x) +
            (brInter.y - set.tl.center.y) * (S.estBR.y - set.tl.center.y) <= 0) {
            hasInter = NO;
        }
    }
    S.hasInter = hasInter;
    S.brInter = brInter;

    // 追踪内侧定位边缘（edge 2 / 3）
    QCRegressionLine *trIn2 = QCTraceFinderEdge(bm, set.tr.center, vDir, QCPointNeg(uDir), set.tr.moduleSize, 2);
    QCRegressionLine *trIn3 = QCTraceFinderEdge(bm, set.tr.center, vDir, QCPointNeg(uDir), set.tr.moduleSize, 3);
    QCRegressionLine *blIn2 = QCTraceFinderEdge(bm, set.bl.center, uDir, QCPointNeg(vDir), set.bl.moduleSize, 2);
    QCRegressionLine *blIn3 = QCTraceFinderEdge(bm, set.bl.center, uDir, QCPointNeg(vDir), set.bl.moduleSize, 3);

    QCPoint p2, p3;
    if (QCRegressionLineIntersect(trIn2, blIn2, &p2) && QCRegressionLineIntersect(trIn3, blIn3, &p3)) {
        QCPoint cand = QCPointMidpoint(p2, p3);
        if (QCDist(cand, S.estBR) <= S.legLen * 0.75 &&
            (cand.x - set.tl.center.x) * (S.estBR.x - set.tl.center.x) +
            (cand.y - set.tl.center.y) * (S.estBR.y - set.tl.center.y) > 0) {
            S.brAlignInter = cand;
            S.hasAlignInter = YES;
        }
    }

    // 由 7x7 定位外角求外侧角点交点
    if (set.tl.hasCorners && set.tr.hasCorners && set.bl.hasCorners) {
        QCPoint uVec = QCPointSub(set.tr.center, set.tl.center);
        QCPoint vVec = QCPointSub(set.bl.center, set.tl.center);
        QCTransform hTL, hTR, hBL;
        BOOL okTL = QCFinderCornerTransform(set.tl, uVec, vVec, &hTL);
        BOOL okTR = QCFinderCornerTransform(set.tr, uVec, vVec, &hTR);
        BOOL okBL = QCFinderCornerTransform(set.bl, uVec, vVec, &hBL);
        if (okTL && okTR && okBL) {
            QCPoint trR0 = QCTransformProject(hTR, 7, 0);
            QCPoint trR1 = QCTransformProject(hTR, 7, 7);
            QCPoint blB0 = QCTransformProject(hBL, 0, 7);
            QCPoint blB1 = QCTransformProject(hBL, 7, 7);
            double a1 = trR1.y - trR0.y, b1 = trR0.x - trR1.x;
            double c1 = a1 * trR0.x + b1 * trR0.y;
            double a2 = blB1.y - blB0.y, b2 = blB0.x - blB1.x;
            double c2 = a2 * blB0.x + b2 * blB0.y;
            double det = a1 * b2 - a2 * b1;
            if (fabs(det) > 1e-6) {
                QCPoint cand = QCPointMake((b2 * c1 - b1 * c2) / det, (a1 * c2 - a2 * c1) / det);
                QCPoint toEst = QCPointSub(S.estBR, set.tl.center);
                QCPoint toCand = QCPointSub(cand, set.tl.center);
                if (QCDist(cand, S.estBR) <= S.legLen * 1.2 && (toCand.x * toEst.x + toCand.y * toEst.y) > 0) {
                    S.tlOut = QCTransformProject(hTL, 0, 0);
                    S.trOut = QCTransformProject(hTR, 7, 0);
                    S.blOut = QCTransformProject(hBL, 0, 7);
                    S.brCornerOut = cand;
                    S.hasCornerOut = YES;
                }
            }
        }
    }

    if (dims[0] >= 41) {
        int ver = 0;
        if (QCReadVersionBitsFromFinders(gray, bm, integ, set, &ver)) {
            int verDim = 17 + 4 * ver;
            if (verDim >= 45 && verDim <= 177) {
                S.fromFinderVersionBits = YES;
                if (verDim != dims[0]) {
                    dims[1] = dims[0];
                    dims[0] = verDim;
                    dimCount = 2;
                } else {
                    dims[0] = verDim;
                    dimCount = 1;
                }
            }
        }
    }

    (void)avgMS;
    for (int i = 0; i < dimCount; i++) {
        int dim = dims[i];
        if (i >= 2 && !S.bestCtx.plausible && set.score < 0.80) { break; }
        QCQuad quad;
        QCDecodeResult *res = QCSamplePlanarTryDim(&S, dim, &quad);
        if (res != nil) {
            if (outCtx) { *outCtx = S.bestCtx; }
            if (outQuad) { *outQuad = quad; }
            return res;
        }
        if (S.dimLocked) { break; }
    }

    if (outCtx) { *outCtx = S.bestCtx; }
    return nil;
}
