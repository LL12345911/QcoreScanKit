//
//  QCSamplerDeform.h
//  QCore
//
//  Tier 4 参数化形变与折叠 / 折痕分段反演采样解码声明（实现见 QCSamplerDeform.m）。
//

#import "QCSamplerInternal.h"
#import "QCAlignment.h"
#import "QCFinder.h"
#import "QCGroup.h"


/// Tier 4 参数化形变采样：在基准单应上叠加参数化曲面/透视形变模型，网格搜索后采样并解码。
/// @param gray 可选灰度图，用于亚像素与置信度采样；与 bm 至少提供一个非 nil。
/// @param bm 可选二值位矩阵，用于模块黑白采样；与 gray 至少提供一个非 nil。
/// @param integ 可选积分图，用于局部阈值判断；可为 NULL。
/// @param set 定位图案三元组（TL/TR/BL 中心、模块尺寸与得分）。
/// @param dim 待采样的模块矩阵边长（21..177）。
/// @param baseH 由前序 Tier 提供的基准平面单应变换。
/// @param brAlignFound 是否存在可信的右下角对齐图案（用于约束形变参数搜索）。
/// @param outQuad 可选输出，解码成功时写入图像坐标系下估计的二维码四角。
/// @return 解码成功返回 QCDecodeResult 对象；未识别或参数无效返回 nil。
FOUNDATION_EXPORT QCDecodeResult * QCSampleParametricDeform(QCGrayImage * gray,
                                                                     QCBitMatrix * bm,
                                                                     QCIntegralImage * integ,
                                                                     QCFinderPatternSet set,
                                                                     int dim,
                                                                     QCTransform baseH,
                                                                     BOOL brAlignFound,
                                                                     QCQuad * outQuad);

/// Tier 5 折叠 / 折痕分段反演采样：将二维码按折痕划分为多个平面分段，分别反演后拼接采样并解码。
/// @param gray 可选灰度图，用于亚像素与置信度采样；与 bm 至少提供一个非 nil。
/// @param bm 可选二值位矩阵，用于模块黑白采样；与 gray 至少提供一个非 nil。
/// @param integ 可选积分图，用于局部阈值判断；可为 NULL。
/// @param set 定位图案三元组（TL/TR/BL 中心、模块尺寸与得分）。
/// @param dim 待采样的模块矩阵边长（21..177）。
/// @param outQuad 可选输出，解码成功时写入图像坐标系下估计的二维码四角。
/// @return 解码成功返回 QCDecodeResult 对象；未识别或参数无效返回 nil。
FOUNDATION_EXPORT QCDecodeResult * QCSampleFoldedPiecewise(QCGrayImage * gray,
                                                                    QCBitMatrix * bm,
                                                                    QCIntegralImage * integ,
                                                                    QCFinderPatternSet set,
                                                                    int dim,
                                                                    QCQuad * outQuad);


// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

typedef QCPoint (^QCUnwarpFn)(QCPoint p);

#pragma mark - 反形变维度估计

/// QCEstimateUnwarpedDims：二维码检测相关计算。
/// @param unwarp 反畸变投影函数块。
/// @param set 查找器图案集合体。
/// @param fallbackDim 回退矩阵维度。
/// @param outDims 候选维度数组输出指针。
/// @param outCount 输出结果数量指针。
static inline void QCEstimateUnwarpedDims(QCUnwarpFn unwarp, QCFinderPatternSet set, int fallbackDim,
                                   int *outDims, int *outCount) {
    double (^unwarpMS)(QCConcentricPattern) = ^double(QCConcentricPattern p) {
        if (p.hasCorners) {
            QCPoint uc[4];
            for (int i = 0; i < 4; i++) { uc[i] = unwarp(p.corners[i]); }
            double perim = QCDist(uc[0], uc[1]) + QCDist(uc[1], uc[2]) + QCDist(uc[2], uc[3]) + QCDist(uc[3], uc[0]);
            if (perim > 0) { return (perim * 0.25) / 7.0; }
        }
        double h = 3.5 * p.moduleSize;
        QCPoint c = unwarp(p.center);
        (void)c;
        QCPoint dxA = unwarp(QCPointMake(p.center.x - h, p.center.y));
        QCPoint dxB = unwarp(QCPointMake(p.center.x + h, p.center.y));
        double dx = QCDist(dxA, dxB);
        double dy = QCDist(unwarp(QCPointMake(p.center.x, p.center.y - h)),
                           unwarp(QCPointMake(p.center.x, p.center.y + h)));
        return ((dx + dy) * 0.5) / 7.0;
    };

    QCPoint uTL = unwarp(set.tl.center);
    QCPoint uTR = unwarp(set.tr.center);
    QCPoint uBL = unwarp(set.bl.center);
    double msTL = unwarpMS(set.tl);
    double msTR = unwarpMS(set.tr);
    double msBL = unwarpMS(set.bl);

    int dims[8];
    int n = 0;
    BOOL seen[178];
    memset(seen, 0, sizeof(seen));
    #define ADD_UDIM_(dv) do { \
        int _d = (dv); \
        if (_d >= 21 && _d <= 177 && (_d - 21) % 4 == 0 && !seen[_d]) { \
            seen[_d] = YES; \
            if (n < 8) { dims[n++] = _d; } \
        } \
    } while (0)

    if (msTL > 0 && msTR > 0 && msBL > 0) {
        double rawTop = QCDist(uTL, uTR) / sqrt(msTL * msTR) + 7.0;
        double rawLeft = QCDist(uTL, uBL) / sqrt(msTL * msBL) + 7.0;
        double avg = (rawTop + rawLeft) * 0.5;
        int v = (int)round((avg - 17.0) / 4.0);
        if (v < 1) { v = 1; }
        else if (v > 40) { v = 40; }
        int est = 17 + 4 * v;
        ADD_UDIM_(est);
        if (fabs(avg - (double)est) > 1.0) {
            if (avg < (double)est) {
                ADD_UDIM_(est - 4);
            } else {
                ADD_UDIM_(est + 4);
            }
        }
    }
    ADD_UDIM_(fallbackDim);
    #undef ADD_UDIM_

    for (int i = 0; i < n; i++) { outDims[i] = dims[i]; }
    *outCount = n;
}

#pragma mark - 正弦波估计

/// QCWaveCollectEdgeDevs：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param horizontal 是否沿水平边采集偏差。
/// @param baseH 基础单应性变换矩阵。
/// @param ms 模块尺寸（像素）。
/// @param d 当前模块尺度对应的跨度。
/// @param coords 边偏差采样位置数组。
/// @param devs 边偏差值数组。
/// @return 返回计算结果。
static inline int QCWaveCollectEdgeDevs(QCBitMatrix *bm, BOOL horizontal, QCTransform baseH, double ms, double d,
                                 double *coords, double *devs) {
    const int numSamples = 13;
    double maxSag = fmax(5.0, d * ms * 0.15);
    int n = 0;
    for (int i = 1; i < numSamples - 1; i++) {
        double t = (double)i / (double)(numSamples - 1);
        double u, v, nu, nv;
        if (horizontal) {
            u = t * d; v = 0;
            nu = 0; nv = -1;
        } else {
            u = 0; v = t * d;
            nu = -1; nv = 0;
        }
        QCPoint pNom = QCTransformProject(baseH, u, v);
        QCPoint outDir = QCNormalizePoint(QCPointSub(QCTransformProject(baseH, u + nu, v + nv), pNom));
        if (QCPointLenSq(outDir) == 0) { continue; }
        QCPoint tanDir = QCPointMake(-outDir.y, outDir.x);
        double bestOff = 0.0;
        BOOL foundEdge = NO;
        double dts[5] = { 0, -ms, ms, -2.0 * ms, 2.0 * ms };
        for (int k = 0; k < 5; k++) {
            QCPoint probe = QCPointAdd(pNom, QCPointMul(tanDir, dts[k]));
            double off = 0;
            if (QCFindOuterEdgeOffset(bm, probe, outDir, maxSag, ms, &off)) {
                if (!foundEdge || off > bestOff) {
                    bestOff = off;
                    foundEdge = YES;
                }
            }
        }
        if (foundEdge) {
            if (horizontal) {
                coords[n] = pNom.x;
                devs[n] = bestOff * outDir.y;
            } else {
                coords[n] = pNom.y;
                devs[n] = bestOff * outDir.x;
            }
            n++;
        }
    }
    return n;
}

/// QCFitSinusoid：二维码检测相关计算。
/// @param coords 采样位置数组。
/// @param devs 偏差值数组。
/// @param cnt 采样点数量。
/// @param span 拟合区间跨度。
/// @param outAmp 拟合正弦波振幅输出指针。
/// @param outFreq 拟合正弦波频率输出指针。
/// @param outPhase 拟合正弦波相位输出指针。
static inline void QCFitSinusoid(const double *coords, const double *devs, int cnt, double span,
                          double *outAmp, double *outFreq, double *outPhase) {
    *outAmp = 0; *outFreq = 0; *outPhase = 0;
    if (cnt < 5 || span <= 0) { return; }
    double n = (double)cnt;
    double sx = 0, sy = 0, sxx = 0, sxy = 0;
    for (int i = 0; i < cnt; i++) {
        double x = coords[i];
        double y = devs[i];
        sx += x; sy += y; sxx += x * x; sxy += x * y;
    }
    double mx = sx / n, my = sy / n;
    double denom = sxx - n * mx * mx;
    double slope = 0.0;
    if (fabs(denom) > 1e-9) {
        slope = (sxy - n * mx * my) / denom;
    }
    double detrended[16];
    for (int i = 0; i < cnt; i++) {
        detrended[i] = devs[i] - (my + slope * (coords[i] - mx));
    }

    double bestSSE = DBL_MAX;
    double amp = 0, freq = 0, phase = 0;
    for (double cycles = 0.5; cycles <= 3.0; cycles += 0.1) {
        double f = 2.0 * M_PI * cycles / span;
        double sSS = 0, sCC = 0, sSC = 0, sS = 0, sC = 0, sYS = 0, sYC = 0, sY = 0;
        for (int i = 0; i < cnt; i++) {
            double x = coords[i];
            double y = detrended[i];
            double sv = sin(f * x), cv = cos(f * x);
            sSS += sv * sv;
            sCC += cv * cv;
            sSC += sv * cv;
            sS += sv;
            sC += cv;
            sYS += y * sv;
            sYC += y * cv;
            sY += y;
        }
        sSS -= sS * sS / n;
        sCC -= sC * sC / n;
        sSC -= sS * sC / n;
        sYS -= sY * sS / n;
        sYC -= sY * sC / n;
        double det = sSS * sCC - sSC * sSC;
        if (fabs(det) < 1e-9) { continue; }
        double a = (sYS * sCC - sYC * sSC) / det;
        double b = (sSS * sYC - sSC * sYS) / det;
        double c = (sY - a * sS - b * sC) / n;

        double sse = 0;
        for (int i = 0; i < cnt; i++) {
            double x = coords[i];
            double pred = a * sin(f * x) + b * cos(f * x) + c;
            double err = detrended[i] - pred;
            sse += err * err;
        }
        if (sse < bestSSE) {
            bestSSE = sse;
            amp = hypot(a, b);
            freq = f;
            phase = atan2(b, a);
        }
    }
    *outAmp = amp;
    *outFreq = freq;
    *outPhase = phase;
}

/// QCEstimateWaveTransform：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 基础单应性变换矩阵。
/// @param ms 模块尺寸（像素）。
/// @param outOK 输出参数，用于标记计算是否有效。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static inline QCWaveTransform *QCEstimateWaveTransform(QCBitMatrix *bm, int dim, QCTransform baseH, double ms, BOOL *outOK) {
    *outOK = NO;
    double d = (double)dim;

    double xCoords[16], yDevs[16], yCoords[16], xDevs[16];
    int nX = QCWaveCollectEdgeDevs(bm, YES, baseH, ms, d, xCoords, yDevs);
    int nY = QCWaveCollectEdgeDevs(bm, NO, baseH, ms, d, yCoords, xDevs);

    double spanX = QCDist(QCTransformProject(baseH, 0, 0), QCTransformProject(baseH, d, 0));
    double spanY = QCDist(QCTransformProject(baseH, 0, 0), QCTransformProject(baseH, 0, d));

    double ampY, freqY, phaseY, ampX, freqX, phaseX;
    QCFitSinusoid(xCoords, yDevs, nX, spanX, &ampY, &freqY, &phaseY);
    QCFitSinusoid(yCoords, xDevs, nY, spanY, &ampX, &freqX, &phaseX);

    if (ampX < 0.8 && ampY < 0.8) { return nil; }
    if (ampX < 0.8) { ampX = 0; freqX = 0; phaseX = 0; }
    if (ampY < 0.8) { ampY = 0; freqY = 0; phaseY = 0; }
    *outOK = YES;
    return [[QCWaveTransform alloc] initWithAmpX:ampX freqX:freqX phaseX:phaseX
                                            ampY:ampY freqY:freqY phaseY:phaseY];
}

#pragma mark - 参数化形变采样

typedef struct {
    double cx, cy, tiltX;
} QCCylAxis;

/// QCSampleParametricDeform：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图像。
/// @param set 查找器图案集合体。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 基础单应性变换矩阵。
/// @param brAlignFound 是否成功找到右下对齐图案。
/// @param outQuad 输出四边形指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCDecodeResult *QCSampleParametricDeform(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                         QCFinderPatternSet set, int dim, QCTransform baseH, BOOL brAlignFound,
                                         QCQuad *outQuad) {
    if (dim < 21 || bm == nil) { return nil; }

    double avgMS = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;
    QCPoint estBR = QCPointAdd(QCPointSub(set.tr.center, set.tl.center), set.bl.center);
    if (QCTransformIsValid(baseH)) {
        estBR = QCTransformProject(baseH, (double)dim - 3.5, (double)dim - 3.5);
    }

    // 1) BR 角点微调（未确认 BR 对齐图案时）
    if (!brAlignFound) {
        double offDx[32], offDy[32];
        int offCount = 0;
        for (int r = 1; r <= 2; r++) {
            for (int dy = -2; dy <= 2; dy++) {
                for (int dx = -2; dx <= 2; dx++) {
                    if (dx == 0 && dy == 0) { continue; }
                    if (abs(dx) + abs(dy) == r && offCount < 32) {
                        offDx[offCount] = (double)dx * avgMS;
                        offDy[offCount] = (double)dy * avgMS;
                        offCount++;
                    }
                }
            }
        }
        for (int k = 0; k < offCount; k++) {
            QCPoint nudgedBR = QCPointMake(estBR.x + offDx[k], estBR.y + offDy[k]);
            QCTransform hNudge;
            if (QCMakeFinderTransform(dim, set.tl.center, set.tr.center, nudgedBR, set.bl.center, NO, &hNudge)) {
                QCProjection proj = ^QCPoint(double u, double v) {
                    return QCTransformProject(hNudge, u, v);
                };
                QCQuad quad;
                QCDecodeResult *res = QCSampleAndDecode(gray, bm, integ, dim, proj, &quad);
                if (res != nil) {
                    if (outQuad) { *outQuad = quad; }
                    return res;
                }
            }
        }
    }

    // 2) 径向去畸变（桶形 / 枕形镜头畸变）
    double k1Values[7] = { -0.45, -0.3, -0.15, 0.15, 0.3, 0.45, -0.6 };
    QCPoint imgCenter = QCPointMake((double)bm.width * 0.5, (double)bm.height * 0.5);
    double imgNorm = fmax((double)bm.width, (double)bm.height) * 0.5;
    QCPoint qrCenter = QCPointMul(QCPointAdd(QCPointAdd(QCPointAdd(set.tl.center, set.tr.center), set.bl.center), estBR), 0.25);
    double qrNorm = fmax(QCDist(set.tl.center, set.tr.center), QCDist(set.tl.center, set.bl.center)) * 0.75;

    QCPoint originC[2];
    double originNorm[2];
    int originCount = 1;
    originC[0] = imgCenter;
    originNorm[0] = imgNorm;
    if (QCDist(qrCenter, imgCenter) > imgNorm * 0.15 && qrNorm > 0) {
        originC[1] = qrCenter;
        originNorm[1] = qrNorm;
        originCount = 2;
    }

    for (int oi = 0; oi < originCount; oi++) {
        if (originNorm[oi] <= 0) { continue; }
        for (int ki = 0; ki < 7; ki++) {
            double k1 = k1Values[ki];
            QCRadialTransform *rt = [[QCRadialTransform alloc] initWithCx:originC[oi].x cy:originC[oi].y
                                                                     normW:originNorm[oi] normH:originNorm[oi]
                                                                        k1:k1 k2:0];
            QCPoint uTL = [rt inverse:set.tl.center];
            QCPoint uTR = [rt inverse:set.tr.center];
            QCPoint uBL = [rt inverse:set.bl.center];
            QCPoint uBR = QCPointAdd(QCPointSub(uTR, uTL), uBL);

            int radDims[8];
            int radCount = 0;
            QCUnwarpFn invFn = ^QCPoint(QCPoint p) {
                return [rt inverse:p];
            };
            QCEstimateUnwarpedDims(invFn, set, dim, radDims, &radCount);

            for (int di = 0; di < radCount; di++) {
                int rDim = radDims[di];
                QCTransform hUndist;
                if (!QCMakeFinderTransform(rDim, uTL, uTR, uBR, uBL, NO, &hUndist)) { continue; }
                QCProjection projUndist = ^QCPoint(double u, double v) {
                    return [rt forward:QCTransformProject(hUndist, u, v)];
                };
                if (!QCQuickValidateGrid(gray, bm, integ, rDim, projUndist)) { continue; }
                if (rDim > 21) {
                    QCPoint estA = [rt forward:QCTransformProject(hUndist, (double)rDim - 6.5, (double)rDim - 6.5)];
                    QCPoint brA;
                    if (QCLocateAlignmentPatternImpl(bm, gray, avgMS, estA, avgMS * 4.0, &brA)) {
                        QCPoint uAlign = [rt inverse:brA];
                        QCTransform hA;
                        if (QCMakeAlignTransform(rDim, uTL, uTR, uAlign, uBL, &hA)) {
                            QCProjection projA = ^QCPoint(double u, double v) {
                                return [rt forward:QCTransformProject(hA, u, v)];
                            };
                            QCQuad quad;
                            QCDecodeResult *res = QCSampleAndDecode(gray, bm, integ, rDim, projA, &quad);
                            if (res != nil) {
                                if (outQuad) { *outQuad = quad; }
                                return res;
                            }
                        }
                    }
                }
                QCQuad quad;
                QCDecodeResult *res = QCSampleAndDecode(gray, bm, integ, rDim, projUndist, &quad);
                if (res != nil) {
                    if (outQuad) { *outQuad = quad; }
                    return res;
                }
            }
        }
    }

    // 3) 柱面去弯曲（竖直 / 水平柱轴）
    double radii[6] = { 250, 300, 350, 400, 500, 700 };
    double localCX = (set.tl.center.x + set.tr.center.x + set.bl.center.x + estBR.x) * 0.25;
    double localCY = (set.tl.center.y + set.tr.center.y + set.bl.center.y + estBR.y) * 0.25;

    QCCylAxis axes[4];
    int axisCount = 2;
    axes[0] = (QCCylAxis){ imgCenter.x, imgCenter.y, 0 };
    axes[1] = (QCCylAxis){ imgCenter.x, imgCenter.y, M_PI * 0.5 };
    if (hypot(localCX - imgCenter.x, localCY - imgCenter.y) > 35.0) {
        axes[2] = (QCCylAxis){ localCX, localCY, 0 };
        axes[3] = (QCCylAxis){ localCX, localCY, M_PI * 0.5 };
        axisCount = 4;
    }

    for (int ai = 0; ai < axisCount; ai++) {
        for (int ri = 0; ri < 6; ri++) {
            QCCylAxis ax = axes[ai];
            double rad = radii[ri];
            QCCylindricalTransform *ct = [[QCCylindricalTransform alloc] initWithCx:ax.cx cy:ax.cy radius:rad
                                                                               tiltX:ax.tiltX tiltY:0];
            QCPoint uTL, uTR, uBL;
            BOOL ok1 = [ct inverse:set.tl.center result:&uTL];
            BOOL ok2 = [ct inverse:set.tr.center result:&uTR];
            BOOL ok3 = [ct inverse:set.bl.center result:&uBL];
            if (!ok1 || !ok2 || !ok3) { continue; }

            QCPoint v1 = QCPointSub(uTR, uTL);
            QCPoint v2 = QCPointSub(uBL, uTL);
            double l1 = QCPointLen(v1), l2 = QCPointLen(v2);
            if (l1 < 10 || l2 < 10 || l1 > l2 * 3.2 || l2 > l1 * 3.2) { continue; }
            double cosU = (v1.x * v2.x + v1.y * v2.y) / (l1 * l2);
            if (cosU < -0.75 || cosU > 0.75) { continue; }

            QCPoint uBR = QCPointAdd(QCPointSub(uTR, uTL), uBL);
            QCPoint fBR = [ct forward:uBR];
            double margin = avgMS * 6.0;
            if (fBR.x < -margin || fBR.y < -margin || fBR.x > (double)bm.width + margin || fBR.y > (double)bm.height + margin) {
                continue;
            }

            int cylDims[8];
            int cylCount = 0;
            QCUnwarpFn invFn = ^QCPoint(QCPoint p) {
                QCPoint q;
                if (![ct inverse:p result:&q]) { return p; }
                return q;
            };
            QCEstimateUnwarpedDims(invFn, set, dim, cylDims, &cylCount);

            for (int di = 0; di < cylCount; di++) {
                int cDim = cylDims[di];
                QCTransform hFlat;
                if (QCMakeFinderTransform(cDim, uTL, uTR, uBR, uBL, NO, &hFlat)) {
                    QCProjection projCyl = ^QCPoint(double u, double v) {
                        return [ct forward:QCTransformProject(hFlat, u, v)];
                    };
                    QCQuad quad;
                    QCDecodeResult *res = QCSampleAndDecode(gray, bm, integ, cDim, projCyl, &quad);
                    if (res != nil) {
                        if (outQuad) { *outQuad = quad; }
                        return res;
                    }
                }
                QCPoint uBR2;
                if ([ct inverse:estBR result:&uBR2] && QCDist(uBR2, uBR) >= 2.5) {
                    QCTransform hFlat2;
                    if (QCMakeFinderTransform(cDim, uTL, uTR, uBR2, uBL, NO, &hFlat2)) {
                        QCProjection projCyl2 = ^QCPoint(double u, double v) {
                            return [ct forward:QCTransformProject(hFlat2, u, v)];
                        };
                        QCQuad quad;
                        QCDecodeResult *res = QCSampleAndDecode(gray, bm, integ, cDim, projCyl2, &quad);
                        if (res != nil) {
                            if (outQuad) { *outQuad = quad; }
                            return res;
                        }
                    }
                }
            }
        }
    }

    // 4) 正弦波位移反演
    if (QCTransformIsValid(baseH)) {
        BOOL okW = NO;
        QCWaveTransform *wt = QCEstimateWaveTransform(bm, dim, baseH, avgMS, &okW);
        if (okW && wt != nil) {
            QCPoint uTL = [wt inverse:set.tl.center];
            QCPoint uTR = [wt inverse:set.tr.center];
            QCPoint uBL = [wt inverse:set.bl.center];
            QCPoint uBR = [wt inverse:estBR];
            QCTransform hWave;
            if (QCMakeFinderTransform(dim, uTL, uTR, uBR, uBL, NO, &hWave)) {
                QCProjection projWave = ^QCPoint(double u, double v) {
                    return [wt forward:QCTransformProject(hWave, u, v)];
                };
                QCQuad quad;
                QCDecodeResult *res = QCSampleAndDecode(gray, bm, integ, dim, projWave, &quad);
                if (res != nil) {
                    if (outQuad) { *outQuad = quad; }
                    return res;
                }
            }
        }
    }
    return nil;
}

#pragma mark - 折叠 / 折痕分段压缩反演

/// 折叠几何：图像域折痕线一侧沿法向按 k 压缩，另一侧保持不变。
typedef struct {
    QCPoint p0;     ///< 折痕线上一点
    QCPoint n;      ///< 单位法向
    int side;       ///< 被压缩一侧：dot(q - p0, n) * side > 0
    double k;       ///< 压缩侧法向尺度（0 < k < 1）
} QCFoldGeom;

/// 将观察坐标展开回展开平面（压缩侧法向距离除以 k）。
/// @param g 折痕几何参数。
/// @param q 观察图像坐标点。
/// @return 返回展开平面中的坐标点。
static inline QCPoint QCFoldUnfoldPoint(const QCFoldGeom *g, QCPoint q) {
    double dx = q.x - g->p0.x;
    double dy = q.y - g->p0.y;
    double d = dx * g->n.x + dy * g->n.y;
    if (d * (double)g->side <= 0.0) { return q; }
    double du = d / g->k;
    double delta = du - d;
    return QCPointMake(q.x + delta * g->n.x, q.y + delta * g->n.y);
}

/// 将展开平面坐标投影回观察图像（压缩侧法向距离乘以 k）。
/// @param g 折痕几何参数。
/// @param q 展开平面坐标点。
/// @return 返回观察图像中的坐标点。
static inline QCPoint QCFoldFoldPoint(const QCFoldGeom *g, QCPoint q) {
    double dx = q.x - g->p0.x;
    double dy = q.y - g->p0.y;
    double d = dx * g->n.x + dy * g->n.y;
    if (d * (double)g->side <= 0.0) { return q; }
    double du = d * g->k;
    double delta = du - d;
    return QCPointMake(q.x + delta * g->n.x, q.y + delta * g->n.y);
}

/// 折叠参数候选：折痕线由候选集合四边形两条对边上的交点参数描述。
typedef struct {
    int family;     ///< 0：连接左右边（近水平折痕）；1：连接上下边（近竖直折痕）
    double t1;      ///< 第一条边上的交点参数
    double t2;      ///< 第二条边上的交点参数
    double k;       ///< 压缩侧法向尺度
    int side;       ///< 被压缩一侧
    int dim;        ///< 候选维度
    double score;   ///< 时序 + 对齐图案匹配得分
} QCFoldCandidate;

/// 由候选参数构造折痕几何。
/// @param set 查找器图案集合体。
/// @param family 折痕方向族（0：连接左右边；1：连接上下边）。
/// @param t1 第一条边上的交点参数（0..1）。
/// @param t2 第二条边上的交点参数（0..1）。
/// @param side 被压缩一侧标记。
/// @param k 压缩侧法向尺度（0 < k < 1）。
/// @return 返回构造的折痕几何。
static inline QCFoldGeom QCFoldMakeGeom(QCFinderPatternSet set, int family, double t1, double t2, int side, double k) {
    QCPoint tl = set.tl.center;
    QCPoint tr = set.tr.center;
    QCPoint bl = set.bl.center;
    QCPoint br = QCPointAdd(QCPointSub(tr, tl), bl);
    QCPoint a0, a1, b0, b1;
    if (family == 0) {
        a0 = tl; a1 = bl; b0 = tr; b1 = br;
    } else {
        a0 = tl; a1 = tr; b0 = bl; b1 = br;
    }
    QCPoint p = QCPointAdd(a0, QCPointMul(QCPointSub(a1, a0), t1));
    QCPoint q = QCPointAdd(b0, QCPointMul(QCPointSub(b1, b0), t2));
    QCPoint dir = QCPointSub(q, p);
    double len = hypot(dir.x, dir.y);
    if (len < 1e-6) {
        len = 1.0;
        dir = QCPointMake(1.0, 0.0);
    }
    QCPoint n = QCPointMake(-dir.y / len, dir.x / len);
    QCFoldGeom g;
    g.p0 = p;
    g.n = n;
    g.side = side;
    g.k = k;
    return g;
}

/// 展开后的定位图案模块尺寸估计（优先使用外角四点，退化为中心十字探针）。
/// @param g 折痕几何参数。
/// @param p 同心定位图案。
/// @return 返回展开后的模块尺寸（像素）。
static inline double QCFoldUnwarpedModuleSize(const QCFoldGeom *g, QCConcentricPattern p) {
    if (p.hasCorners) {
        QCPoint uc[4];
        for (int i = 0; i < 4; i++) { uc[i] = QCFoldUnfoldPoint(g, p.corners[i]); }
        double perim = QCDist(uc[0], uc[1]) + QCDist(uc[1], uc[2]) + QCDist(uc[2], uc[3]) + QCDist(uc[3], uc[0]);
        if (perim > 0.0) { return (perim * 0.25) / 7.0; }
    }
    double h = 3.5 * p.moduleSize;
    QCPoint a = QCFoldUnfoldPoint(g, QCPointMake(p.center.x - h, p.center.y));
    QCPoint b = QCFoldUnfoldPoint(g, QCPointMake(p.center.x + h, p.center.y));
    QCPoint c = QCFoldUnfoldPoint(g, QCPointMake(p.center.x, p.center.y - h));
    QCPoint d = QCFoldUnfoldPoint(g, QCPointMake(p.center.x, p.center.y + h));
    return ((QCDist(a, b) + QCDist(c, d)) * 0.5) / 7.0;
}

/// 根据展开后的定位图案间距估计候选维度（返回值最多 3 个）。
/// @param g 折痕几何参数。
/// @param set 查找器图案集合体。
/// @param fallbackDim 回退矩阵维度。
/// @param outDims 输出候选维度数组（至少可容纳 4 个元素）。
/// @return 返回写入 outDims 的候选维度数量。
static inline int QCFoldCandidateDims(const QCFoldGeom *g, QCFinderPatternSet set, int fallbackDim, int *outDims) {
    QCPoint uTL = QCFoldUnfoldPoint(g, set.tl.center);
    QCPoint uTR = QCFoldUnfoldPoint(g, set.tr.center);
    QCPoint uBL = QCFoldUnfoldPoint(g, set.bl.center);
    double msTL = QCFoldUnwarpedModuleSize(g, set.tl);
    double msTR = QCFoldUnwarpedModuleSize(g, set.tr);
    double msBL = QCFoldUnwarpedModuleSize(g, set.bl);
    int dims[4];
    int n = 0;
    BOOL seen[178];
    memset(seen, 0, sizeof(seen));
    #define QCFOLD_ADD_DIM_(dv) do { \
        int _d = (dv); \
        if (_d >= 21 && _d <= 177 && (_d - 21) % 4 == 0 && !seen[_d]) { \
            seen[_d] = YES; \
            if (n < 4) { dims[n++] = _d; } \
        } \
    } while (0)
    if (msTL > 0.0 && msTR > 0.0 && msBL > 0.0) {
        double rawTop = QCDist(uTL, uTR) / sqrt(msTL * msTR) + 7.0;
        double rawLeft = QCDist(uTL, uBL) / sqrt(msTL * msBL) + 7.0;
        double avg = (rawTop + rawLeft) * 0.5;
        int v = (int)lrint((avg - 17.0) / 4.0);
        if (v < 1) { v = 1; } else if (v > 40) { v = 40; }
        int est = 17 + 4 * v;
        QCFOLD_ADD_DIM_(est);
        if (fabs(avg - (double)est) > 1.0) {
            QCFOLD_ADD_DIM_(avg < (double)est ? est - 4 : est + 4);
        }
    }
    QCFOLD_ADD_DIM_(fallbackDim);
    #undef QCFOLD_ADD_DIM_
    for (int i = 0; i < n; i++) { outDims[i] = dims[i]; }
    return n;
}

/// 用折叠模型构造基础单应（模块展开坐标 → 未折叠平面坐标）。
/// @param g 折痕几何参数。
/// @param set 查找器图案集合体。
/// @param dim 二维码矩阵维度。
/// @param outH 输出单应性变换矩阵指针。
/// @return 成功返回 YES，失败返回 NO。
static inline BOOL QCFoldBuildTransform(const QCFoldGeom *g, QCFinderPatternSet set, int dim, QCTransform *outH) {
    QCPoint uTL = QCFoldUnfoldPoint(g, set.tl.center);
    QCPoint uTR = QCFoldUnfoldPoint(g, set.tr.center);
    QCPoint uBL = QCFoldUnfoldPoint(g, set.bl.center);
    QCPoint uBR = QCPointAdd(QCPointSub(uTR, uTL), uBL);
    return QCMakeFinderTransform(dim, uTL, uTR, uBR, uBL, NO, outH);
}

/// 采样时序图案与对齐图案，评估候选网格与真实二维码模块网格的一致程度。
/// 定位图案中心在任意候选中都被锚定，因此只校验内部固定图案：两条时序线 + 对齐图案（最多 8 个）。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图像。
/// @param g 折痕几何参数。
/// @param h 候选单应性变换矩阵。
/// @param dim 二维码矩阵维度。
/// @param timingOnly 为 YES 时只采样两条时序线（用于粗搜索，降低候选评估成本）。
/// @return 返回匹配命中的采样点比例（0..1）。
static inline double QCFoldScoreTransform(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                   const QCFoldGeom *g, QCTransform h, int dim, BOOL timingOnly) {
    int hits = 0;
    int total = 0;
    for (int c = 8; c <= dim - 9; c++) {
        BOOL bit = NO;
        QCPoint pt = QCFoldFoldPoint(g, QCTransformProject(h, (double)c + 0.5, 6.5));
        BOOL ok = QCSampleBitFast(gray, bm, integ, pt, &bit);
        BOOL expect = ((c & 1) == 0);
        if (ok && bit == expect) { hits++; }
        total++;
    }
    for (int r = 8; r <= dim - 9; r++) {
        BOOL bit = NO;
        QCPoint pt = QCFoldFoldPoint(g, QCTransformProject(h, 6.5, (double)r + 0.5));
        BOOL ok = QCSampleBitFast(gray, bm, integ, pt, &bit);
        BOOL expect = ((r & 1) == 0);
        if (ok && bit == expect) { hits++; }
        total++;
    }
    if (!timingOnly) {
        int version = (dim - 17) / 4;
        int m = 0;
        const int *centers = QCAlignmentPatternCenters(version, &m);
        if (centers != NULL && m > 0) {
            int used = 0;
            for (int rj = 0; rj < m && used < 8; rj++) {
                for (int ci = 0; ci < m && used < 8; ci++) {
                    // 三个角与定位图案重叠，不含独立对齐图案。
                    if ((rj == 0 && ci == 0) || (rj == 0 && ci == m - 1) || (rj == m - 1 && ci == 0)) { continue; }
                    used++;
                    double cu = (double)centers[ci] + 0.5;
                    double cv = (double)centers[rj] + 0.5;
                    for (int dy = -2; dy <= 2; dy++) {
                        for (int dx = -2; dx <= 2; dx++) {
                            BOOL bit = NO;
                            QCPoint pt = QCFoldFoldPoint(g, QCTransformProject(h, cu + (double)dx, cv + (double)dy));
                            BOOL ok = QCSampleBitFast(gray, bm, integ, pt, &bit);
                            BOOL expect = ((abs(dx) == 2 || abs(dy) == 2) || (dx == 0 && dy == 0));
                            if (ok && bit == expect) { hits++; }
                            total++;
                        }
                    }
                }
            }
        }
    }
    if (total <= 0) { return 0.0; }
    return (double)hits / (double)total;
}

/// 固定维度评估单个折叠候选的得分。
/// @param g 折痕几何参数。
/// @param set 查找器图案集合体。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图像。
/// @param dim 二维码矩阵维度。
/// @param timingOnly 是否仅用时序图案粗评分。
/// @return 返回候选评分（0..1），无法构造变换时返回 0。
static inline double QCFoldEvaluateFixedDim(const QCFoldGeom *g, QCFinderPatternSet set, QCGrayImage *gray,
                                     QCBitMatrix *bm, QCIntegralImage *integ, int dim, BOOL timingOnly) {
    QCTransform h;
    if (!QCFoldBuildTransform(g, set, dim, &h)) { return 0.0; }
    return QCFoldScoreTransform(gray, bm, integ, g, h, dim, timingOnly);
}

/// 评估单个折叠候选：粗搜索只尝试首选估计维度并只用时序图案评分；
/// 精修阶段尝试全部候选维度并叠加对齐图案评分。
/// @param g 折痕几何参数。
/// @param set 查找器图案集合体。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图像。
/// @param fallbackDim 回退矩阵维度。
/// @param fullScore 是否执行完整评分（包含对齐图案）。
/// @param outDim 输出最佳候选维度指针（可为 NULL）。
/// @return 返回最佳候选评分（0..1）。
static inline double QCFoldEvaluateCandidate(const QCFoldGeom *g, QCFinderPatternSet set, QCGrayImage *gray,
                                      QCBitMatrix *bm, QCIntegralImage *integ, int fallbackDim,
                                      BOOL fullScore, int *outDim) {
    int dims[4];
    int n = QCFoldCandidateDims(g, set, fallbackDim, dims);
    if (n <= 0) {
        dims[0] = fallbackDim;
        n = 1;
    }
    if (!fullScore) { n = 1; }
    else if (n > 2) { n = 2; }
    double best = 0.0;
    int bestDim = 0;
    for (int i = 0; i < n; i++) {
        double sc = QCFoldEvaluateFixedDim(g, set, gray, bm, integ, dims[i], !fullScore);
        if (sc > best) {
            best = sc;
            bestDim = dims[i];
        }
    }
    if (outDim != NULL) { *outDim = bestDim; }
    return best;
}

/// 候选排序插入：保留得分最高的前 maxCount 个。
/// @param list 候选数组（按得分降序维护）。
/// @param maxCount 数组最大容量。
/// @param count 当前候选数量指针，插入后会更新。
/// @param cand 待插入的候选。
static inline void QCFoldInsertCandidate(QCFoldCandidate *list, int maxCount, int *count, QCFoldCandidate cand) {
    if (cand.score <= 0.0) { return; }
    int pos = *count;
    if (pos >= maxCount) {
        if (cand.score <= list[maxCount - 1].score) { return; }
        pos = maxCount - 1;
    } else {
        (*count)++;
    }
    while (pos > 0 && list[pos - 1].score < cand.score) {
        list[pos] = list[pos - 1];
        pos--;
    }
    list[pos] = cand;
}

/// QCSampleFoldedPiecewise：折叠 / 折痕分段压缩二维码反演采样。
/// 将折痕一侧视为沿法向按 k 压缩的平面，搜索折痕位置、压缩尺度与被压缩侧，
/// 展开定位图案后重新拟合单应投影，按时序/对齐图案得分筛选候选并尝试解码。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图，用于局部阈值。
/// @param set 参数 set，候选定位图案集合。
/// @param dim 二维码模块矩阵边长（模块数，作为维度估计回退值）。
/// @param outQuad 输出四边形指针。
/// @return 返回解码结果；失败或不存在时返回 nil。
QCDecodeResult *QCSampleFoldedPiecewise(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                        QCFinderPatternSet set, int dim, QCQuad *outQuad) {
    if (bm == nil || dim < 21 || dim > 177) { return nil; }

    static const double tGrid[5] = { 0.20, 0.35, 0.50, 0.65, 0.80 };
    static const double kGrid[4] = { 0.55, 0.70, 0.83, 0.92 };
    enum { QCFOLD_TOP = 8 };
    QCFoldCandidate top[QCFOLD_TOP];
    memset(top, 0, sizeof(top));
    int topCount = 0;

    // 粗搜索：两种折痕方向族 × 5×5 边交点网格 × 4 档压缩尺度 × 2 个压缩侧。
    for (int family = 0; family < 2; family++) {
        for (int i = 0; i < 5; i++) {
            for (int j = 0; j < 5; j++) {
                for (int ki = 0; ki < 4; ki++) {
                    for (int side = -1; side <= 1; side += 2) {
                        QCFoldGeom g = QCFoldMakeGeom(set, family, tGrid[i], tGrid[j], side, kGrid[ki]);
                        int candDim = 0;
                        double sc = QCFoldEvaluateCandidate(&g, set, gray, bm, integ, dim, YES, &candDim);
                        if (sc < 0.72 || candDim < 21) { continue; }
                        QCFoldCandidate cand;
                        cand.family = family;
                        cand.t1 = tGrid[i];
                        cand.t2 = tGrid[j];
                        cand.k = kGrid[ki];
                        cand.side = side;
                        cand.dim = candDim;
                        cand.score = sc;
                        QCFoldInsertCandidate(top, QCFOLD_TOP, &topCount, cand);
                    }
                }
            }
        }
    }
    if (topCount == 0) { return nil; }

    // 局部精修：对折痕位置与压缩尺度做坐标下降，提升网格对齐精度。
    for (int ci = 0; ci < topCount; ci++) {
        QCFoldCandidate c = top[ci];
        double best = c.score;
        for (int round = 0; round < 4; round++) {
            double stepT = 0.075 * pow(0.5, round);
            double stepK = 0.09 * pow(0.5, round);
            BOOL improved = YES;
            int guard = 0;
            while (improved && guard < 4) {
                improved = NO;
                guard++;
                double tries[6][2] = {
                    { c.t1 + stepT, c.t2 }, { c.t1 - stepT, c.t2 },
                    { c.t1, c.t2 + stepT }, { c.t1, c.t2 - stepT },
                    { c.t1, c.t2 }, { c.t1, c.t2 },
                };
                double ks[6] = { c.k, c.k, c.k, c.k, c.k + stepK, c.k - stepK };
                for (int ti = 0; ti < 6; ti++) {
                    double nt1 = tries[ti][0];
                    double nt2 = tries[ti][1];
                    double nk = ks[ti];
                    if (nt1 < 0.06 || nt1 > 0.94 || nt2 < 0.06 || nt2 > 0.94) { continue; }
                    if (nk < 0.35 || nk > 0.97) { continue; }
                    QCFoldGeom g = QCFoldMakeGeom(set, c.family, nt1, nt2, c.side, nk);
                    double sc = QCFoldEvaluateFixedDim(&g, set, gray, bm, integ, c.dim, NO);
                    if (sc > best + 1e-6) {
                        best = sc;
                        c.t1 = nt1;
                        c.t2 = nt2;
                        c.k = nk;
                        c.score = sc;
                        improved = YES;
                        break;
                    }
                }
            }
        }
        top[ci] = c;
    }

    // 精修后按得分降序重排。
    for (int i = 0; i < topCount; i++) {
        for (int j = i + 1; j < topCount; j++) {
            if (top[j].score > top[i].score) {
                QCFoldCandidate tmp = top[i];
                top[i] = top[j];
                top[j] = tmp;
            }
        }
    }

    // 依次尝试解码；优先用定位图案拟合的基础单应，失败后再用 BR 对齐图案修正透视。
    double avgMS = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;
    for (int ci = 0; ci < topCount && ci < 3; ci++) {
        QCFoldCandidate c = top[ci];
        if (c.score < 0.88 || c.dim < 21) { continue; }
        if (ci > 0 && c.score < top[0].score - 0.10) { break; }
        QCFoldGeom g = QCFoldMakeGeom(set, c.family, c.t1, c.t2, c.side, c.k);
        QCTransform hBase;
        if (!QCFoldBuildTransform(&g, set, c.dim, &hBase)) { continue; }
        QCFoldGeom ggBase = g;
        QCTransform hhBase = hBase;
        QCProjection proj = ^QCPoint(double u, double v) {
            return QCFoldFoldPoint(&ggBase, QCTransformProject(hhBase, u, v));
        };
        QCQuad quad = QCQuadZero();
        QCDecodeResult *res = QCSampleAndDecode(gray, bm, integ, c.dim, proj, &quad);
        if (res != nil) {
            if (outQuad != NULL) { *outQuad = quad; }
            return res;
        }
        if (c.dim > 21) {
            QCPoint uTL = QCFoldUnfoldPoint(&g, set.tl.center);
            QCPoint uTR = QCFoldUnfoldPoint(&g, set.tr.center);
            QCPoint uBL = QCFoldUnfoldPoint(&g, set.bl.center);
            QCPoint estA = proj((double)c.dim - 6.5, (double)c.dim - 6.5);
            QCPoint brA;
            if (QCLocateAlignmentPatternImpl(bm, gray, avgMS, estA, avgMS * 4.0, &brA)) {
                QCPoint uAlign = QCFoldUnfoldPoint(&g, brA);
                QCTransform hA;
                if (QCMakeAlignTransform(c.dim, uTL, uTR, uAlign, uBL, &hA)) {
                    QCFoldGeom gg = g;
                    QCProjection projA = ^QCPoint(double u, double v) {
                        return QCFoldFoldPoint(&gg, QCTransformProject(hA, u, v));
                    };
                    QCQuad quadA = QCQuadZero();
                    QCDecodeResult *resA = QCSampleAndDecode(gray, bm, integ, c.dim, projA, &quadA);
                    if (resA != nil) {
                        if (outQuad != NULL) { *outQuad = quadA; }
                        return resA;
                    }
                }
            }
        }
    }
    return nil;
}
