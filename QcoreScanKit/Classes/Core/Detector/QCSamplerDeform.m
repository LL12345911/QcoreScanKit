//
//  QCSamplerDeform.m
//  QCore
//
//  Tier 4：参数化形变反演（径向畸变 / 柱面曲率 / 正弦波位移 / BR 角点微调）采样解码。
//  由 Go 版 qcore/internal/detector/sampler.go（SampleParametricDeform 等）等价迁移。
//

#import "QCSamplerDeform.h"

typedef QCPoint (^QCUnwarpFn)(QCPoint p);

#pragma mark - 反形变维度估计

/// QCEstimateUnwarpedDims：二维码检测相关计算。
/// @param unwarp 参数 unwarp，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param fallbackDim 参数 fallbackDim，用于控制当前方法的处理逻辑。
/// @param outDims 输出参数 outDims，用于接收处理结果。
/// @param outCount 输出结果数量指针。
static void QCEstimateUnwarpedDims(QCUnwarpFn unwarp, QCFinderPatternSet set, int fallbackDim,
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
/// @param horizontal 参数 horizontal，用于控制当前方法的处理逻辑。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param ms 参数 ms，用于控制当前方法的处理逻辑。
/// @param d 参数 d（几何点、图形或标量输入）。
/// @param coords 参数 coords，用于控制当前方法的处理逻辑。
/// @param devs 参数 devs，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
static int QCWaveCollectEdgeDevs(QCBitMatrix *bm, BOOL horizontal, QCTransform baseH, double ms, double d,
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
/// @param coords 参数 coords，用于控制当前方法的处理逻辑。
/// @param devs 参数 devs，用于控制当前方法的处理逻辑。
/// @param cnt 参数 cnt，用于控制当前方法的处理逻辑。
/// @param span 参数 span，用于控制当前方法的处理逻辑。
/// @param outAmp 输出参数 outAmp，用于接收处理结果。
/// @param outFreq 输出参数 outFreq，用于接收处理结果。
/// @param outPhase 输出参数 outPhase，用于接收处理结果。
static void QCFitSinusoid(const double *coords, const double *devs, int cnt, double span,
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
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param ms 参数 ms，用于控制当前方法的处理逻辑。
/// @param outOK 输出参数，用于标记计算是否有效。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static QCWaveTransform *_Nullable QCEstimateWaveTransform(QCBitMatrix *bm, int dim, QCTransform baseH, double ms, BOOL *outOK) {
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
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param brAlignFound 参数 brAlignFound，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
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