//
//  QCSamplerCurved.m
//  QCore
//
//  Tier 3：Coons 曲面片曲线边界采样解码。
//  由 Go 版 qcore/internal/detector/sampler.go（SampleCurvedCoons / sampleCurvedCoonsWithRef）等价迁移。
//

#import "QCSamplerCurved.h"

/// QCTraceOuterBoundary：二维码检测相关计算。
/// @param refH 参数 refH，用于控制当前方法的处理逻辑。
/// @param bm 二值位矩阵。
/// @param d 参数 d（几何点、图形或标量输入）。
/// @param avgMS 参数 avgMS，用于控制当前方法的处理逻辑。
/// @param maxSag 边界参数 maxSag。
/// @param u0 参数 u0，用于控制当前方法的处理逻辑。
/// @param v0 参数 v0，用于控制当前方法的处理逻辑。
/// @param u1 参数 u1，用于控制当前方法的处理逻辑。
/// @param v1 参数 v1，用于控制当前方法的处理逻辑。
/// @param nu 参数 nu，用于控制当前方法的处理逻辑。
/// @param nv 参数 nv，用于控制当前方法的处理逻辑。
/// @param stations 参数 stations，用于控制当前方法的处理逻辑。
/// @param poly 参数 poly，用于控制当前方法的处理逻辑。
/// @param found 参数 found，用于控制当前方法的处理逻辑。
static void QCTraceOuterBoundary(QCTransform refH, QCBitMatrix *bm, double d, double avgMS, double maxSag,
                                 double u0, double v0, double u1, double v1, double nu, double nv,
                                 int stations, QCPoint *poly, BOOL *found) {
    for (int i = 0; i < stations; i++) {
        poly[i] = QCPointZero();
        found[i] = NO;
    }
    QCPoint cStart = QCTransformProject(refH, u0, v0);
    QCPoint cEnd = QCTransformProject(refH, u1, v1);
    poly[0] = cStart;
    poly[stations - 1] = cEnd;

    QCPoint outVec = QCPointSub(QCTransformProject(refH, (u0 + u1) * 0.5 + nu, (v0 + v1) * 0.5 + nv),
                                QCTransformProject(refH, (u0 + u1) * 0.5, (v0 + v1) * 0.5));
    QCPoint outDir = QCPointNormalize(outVec);
    if (QCPointLenSq(outDir) == 0) {
        for (int i = 1; i < stations - 1; i++) {
            double t = (double)i / (double)(stations - 1);
            poly[i] = QCPointAdd(QCPointMul(cStart, 1.0 - t), QCPointMul(cEnd, t));
        }
        return;
    }
    QCPoint tanDir = QCPointMake(-outDir.y, outDir.x);

    double offs[16];
    memset(offs, 0, sizeof(offs));
    for (int i = 1; i < stations - 1; i++) {
        double t = (double)i / (double)(stations - 1);
        double u = u0 + t * (u1 - u0);
        double v = v0 + t * (v1 - v0);
        QCPoint pNom = QCTransformProject(refH, u, v);

        if (QCIsFinderEdgePoint(u, v, d)) {
            double dts[3] = { 0, -0.4 * avgMS, 0.4 * avgMS };
            for (int k = 0; k < 3; k++) {
                QCPoint probe = QCPointAdd(pNom, QCPointMul(tanDir, dts[k]));
                double off = 0;
                if (QCFindOuterEdgeOffset(bm, probe, outDir, maxSag, avgMS, &off)) {
                    offs[i] = off;
                    found[i] = YES;
                    break;
                }
            }
            continue;
        }

        double bestOffset = 0.0;
        BOOL foundEdge = NO;
        double dts[5] = { 0, -avgMS, avgMS, -2 * avgMS, 2 * avgMS };
        for (int k = 0; k < 5; k++) {
            QCPoint probe = QCPointAdd(pNom, QCPointMul(tanDir, dts[k]));
            double off = 0;
            if (QCFindOuterEdgeOffset(bm, probe, outDir, maxSag, avgMS, &off)) {
                if (!foundEdge || off > bestOffset) {
                    bestOffset = off;
                    foundEdge = YES;
                }
            }
        }
        if (foundEdge) {
            offs[i] = bestOffset;
            found[i] = YES;
        }
    }

    // 抑制数据边连续白模块造成的向内凹陷
    for (int pass = 0; pass < 2; pass++) {
        for (int i = 1; i < stations - 1; i++) {
            if (!found[i]) { continue; }
            if (found[i - 1] && found[i + 1]) {
                double avgNbr = 0.5 * (offs[i - 1] + offs[i + 1]);
                if (offs[i] < avgNbr - 0.65 * avgMS) {
                    offs[i] = avgNbr;
                }
            }
        }
    }
    // 保护非定位端站点
    if (stations >= 5 && found[stations - 2] && found[stations - 3] && found[stations - 4]) {
        double uEnd = u0 + (double)(stations - 2) / (double)(stations - 1) * (u1 - u0);
        double vEnd = v0 + (double)(stations - 2) / (double)(stations - 1) * (v1 - v0);
        if (!QCIsFinderEdgePoint(uEnd, vEnd, d)) {
            double pred = 2.0 * offs[stations - 3] - offs[stations - 4];
            if (offs[stations - 2] < pred - 0.65 * avgMS) {
                offs[stations - 2] = 0.5 * (offs[stations - 3] + pred);
            }
        }
    }

    for (int i = 1; i < stations - 1; i++) {
        double t = (double)i / (double)(stations - 1);
        QCPoint pNom = QCTransformProject(refH, u0 + t * (u1 - u0), v0 + t * (v1 - v0));
        if (found[i]) {
            poly[i] = QCPointAdd(pNom, QCPointMul(outDir, offs[i]));
        } else {
            poly[i] = pNom;
        }
    }
}

/// QCIntersectCorner：二维码检测相关计算。
/// @param a1 参数 a1，用于控制当前方法的处理逻辑。
/// @param a2 参数 a2，用于控制当前方法的处理逻辑。
/// @param b1 参数 b1，用于控制当前方法的处理逻辑。
/// @param b2 参数 b2，用于控制当前方法的处理逻辑。
/// @param nom 参数 nom，用于控制当前方法的处理逻辑。
/// @param okA1 参数 okA1，用于控制当前方法的处理逻辑。
/// @param okA2 参数 okA2，用于控制当前方法的处理逻辑。
/// @param okB1 参数 okB1，用于控制当前方法的处理逻辑。
/// @param okB2 参数 okB2，用于控制当前方法的处理逻辑。
/// @param maxSag 边界参数 maxSag。
/// @return 返回计算结果结构体。
static QCPoint QCIntersectCorner(QCPoint a1, QCPoint a2, QCPoint b1, QCPoint b2, QCPoint nom,
                                 BOOL okA1, BOOL okA2, BOOL okB1, BOOL okB2, double maxSag) {
    if (!okA1 || !okA2 || !okB1 || !okB2) { return nom; }
    QCRegressionLine *l1 = [[QCRegressionLine alloc] init];
    QCRegressionLine *l2 = [[QCRegressionLine alloc] init];
    [l1 addPoint:a1];
    [l1 addPoint:a2];
    [l2 addPoint:b1];
    [l2 addPoint:b2];
    if (![l1 evaluateWithMaxDistance:0 trim:NO] || ![l2 evaluateWithMaxDistance:0 trim:NO]) {
        return nom;
    }
    QCPoint inter;
    if (!QCRegressionLineIntersect(l1, l2, &inter) || QCDist(inter, nom) > maxSag * 1.2) {
        return nom;
    }
    return inter;
}

/// QCSmoothPoly：二维码检测相关计算。
/// @param poly 参数 poly，用于控制当前方法的处理逻辑。
/// @param n 元素数量或迭代次数。
/// @param out 输出结果指针。
static void QCSmoothPoly(const QCPoint *poly, int n, QCPoint *out) {
    memcpy(out, poly, (size_t)n * sizeof(QCPoint));
    for (int i = 1; i < n - 1; i++) {
        out[i] = QCPointAdd(QCPointAdd(QCPointMul(poly[i - 1], 0.25), QCPointMul(poly[i], 0.5)),
                            QCPointMul(poly[i + 1], 0.25));
    }
}

/// QCSampleCurvedCoonsWithRef：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static QCDecodeResult *QCSampleCurvedCoonsWithRef(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                                  QCFinderPatternSet set, int dim, QCTransform baseH,
                                                  QCQuad *outQuad) {
    if (!QCTransformIsValid(baseH)) { return nil; }

    double d = (double)dim;
    double avgMS = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;
    double maxSag = fmax(6.0, d * avgMS * 0.18);

    const int stations = 9;
    QCPoint top[9], bottom[9], left[9], right[9];
    BOOL topOK[9], botOK[9], leftOK[9], rightOK[9];

    QCTraceOuterBoundary(baseH, bm, d, avgMS, maxSag, 0, 0, d, 0, 0, -1, stations, top, topOK);
    QCTraceOuterBoundary(baseH, bm, d, avgMS, maxSag, 0, d, d, d, 0, 1, stations, bottom, botOK);
    QCTraceOuterBoundary(baseH, bm, d, avgMS, maxSag, 0, 0, 0, d, -1, 0, stations, left, leftOK);
    QCTraceOuterBoundary(baseH, bm, d, avgMS, maxSag, d, 0, d, d, 1, 0, stations, right, rightOK);

    int foundStations = 0;
    for (int i = 1; i < stations - 1; i++) {
        if (topOK[i]) { foundStations++; }
        if (botOK[i]) { foundStations++; }
        if (leftOK[i]) { foundStations++; }
        if (rightOK[i]) { foundStations++; }
    }
    if (foundStations < 10) { return nil; }

    QCPoint c00 = QCIntersectCorner(top[1], top[2], left[1], left[2], top[0],
                                    topOK[1], topOK[2], leftOK[1], leftOK[2], maxSag);
    QCPoint c10 = QCIntersectCorner(top[stations - 3], top[stations - 2], right[1], right[2], top[stations - 1],
                                    topOK[stations - 3], topOK[stations - 2], rightOK[1], rightOK[2], maxSag);
    QCPoint c11 = QCIntersectCorner(bottom[stations - 3], bottom[stations - 2], right[stations - 3], right[stations - 2],
                                    bottom[stations - 1],
                                    botOK[stations - 3], botOK[stations - 2], rightOK[stations - 3], rightOK[stations - 2], maxSag);
    QCPoint c01 = QCIntersectCorner(bottom[1], bottom[2], left[stations - 3], left[stations - 2], bottom[0],
                                    botOK[1], botOK[2], leftOK[stations - 3], leftOK[stations - 2], maxSag);

    double cornerShift = QCDist(c00, top[0]) + QCDist(c10, top[stations - 1]) +
                         QCDist(c11, bottom[stations - 1]) + QCDist(c01, bottom[0]);
    if (cornerShift >= 2.0) {
        QCQuad srcQ = QCQuadMake(QCPointMake(0, 0), QCPointMake(d, 0), QCPointMake(d, d), QCPointMake(0, d));
        QCQuad dstQ = QCQuadMake(c00, c10, c11, c01);
        QCTransform cornerH;
        if (QCTransformGeneral(srcQ, dstQ, &cornerH) && QCTransformIsValid(cornerH)) {
            QCPoint top2[9], bottom2[9], left2[9], right2[9];
            BOOL dummy[9];
            QCTraceOuterBoundary(cornerH, bm, d, avgMS, maxSag, 0, 0, d, 0, 0, -1, stations, top2, dummy);
            QCTraceOuterBoundary(cornerH, bm, d, avgMS, maxSag, 0, d, d, d, 0, 1, stations, bottom2, dummy);
            QCTraceOuterBoundary(cornerH, bm, d, avgMS, maxSag, 0, 0, 0, d, -1, 0, stations, left2, dummy);
            QCTraceOuterBoundary(cornerH, bm, d, avgMS, maxSag, d, 0, d, d, 1, 0, stations, right2, dummy);
            QCPoint sTop[9], sBottom[9], sLeft[9], sRight[9];
            QCSmoothPoly(top2, stations, sTop);
            QCSmoothPoly(bottom2, stations, sBottom);
            QCSmoothPoly(left2, stations, sLeft);
            QCSmoothPoly(right2, stations, sRight);
            QCCoonsPatchGrid *grid2 = [[QCCoonsPatchGrid alloc] initWithDim:dim
                                                                        top:sTop topCount:stations
                                                                     bottom:sBottom bottomCount:stations
                                                                       left:sLeft leftCount:stations
                                                                      right:sRight rightCount:stations];
            QCProjection proj2 = ^QCPoint(double u, double v) {
                return [grid2 projectU:u v:v];
            };
            QCQuad quad2;
            QCDecodeResult *res2 = QCSampleAndDecode(gray, bm, integ, dim, proj2, &quad2);
            if (res2 != nil) {
                if (outQuad) { *outQuad = quad2; }
                return res2;
            }
        }
    }

    top[0] = c00; left[0] = c00;
    top[stations - 1] = c10; right[0] = c10;
    bottom[stations - 1] = c11; right[stations - 1] = c11;
    bottom[0] = c01; left[stations - 1] = c01;

    QCPoint sTop[9], sBottom[9], sLeft[9], sRight[9];
    QCSmoothPoly(top, stations, sTop);
    QCSmoothPoly(bottom, stations, sBottom);
    QCSmoothPoly(left, stations, sLeft);
    QCSmoothPoly(right, stations, sRight);
    QCCoonsPatchGrid *grid = [[QCCoonsPatchGrid alloc] initWithDim:dim
                                                               top:sTop topCount:stations
                                                            bottom:sBottom bottomCount:stations
                                                              left:sLeft leftCount:stations
                                                             right:sRight rightCount:stations];
    QCProjection proj = ^QCPoint(double u, double v) {
        return [grid projectU:u v:v];
    };
    return QCSampleAndDecode(gray, bm, integ, dim, proj, outQuad);
}

/// 使用给定四条边界折线构造 Coons 网格并尝试采样解码。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图。
/// @param dim 模块矩阵边长。
/// @param top 上边界折线。
/// @param bottom 下边界折线。
/// @param left 左边界折线。
/// @param right 右边界折线。
/// @param stations 每条边界的站点数。
/// @param outQuad 输出二维码四角；可为 NULL。
/// @return 解码成功返回结果，失败返回 nil。
static QCDecodeResult *QCTryCurvedCoonsGrid(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ, int dim,
                                            const QCPoint *top, const QCPoint *bottom,
                                            const QCPoint *left, const QCPoint *right,
                                            int stations, QCQuad *outQuad) {
    QCCoonsPatchGrid *grid = [[QCCoonsPatchGrid alloc] initWithDim:dim
                                                               top:top topCount:stations
                                                            bottom:bottom bottomCount:stations
                                                              left:left leftCount:stations
                                                             right:right rightCount:stations];
    QCProjection proj = ^QCPoint(double u, double v) {
        return [grid projectU:u v:v];
    };
    QCQuad quad;
    QCDecodeResult *res = QCSampleAndDecode(gray, bm, integ, dim, proj, &quad);
    if (res != nil && outQuad != NULL) { *outQuad = quad; }
    return res;
}

/// 高密度外边 Coons 尝试：17 个站点并保留未平滑折线，专门处理纸张褶皱/折痕造成的
/// 非平滑弯曲；原有 9 站点平滑路径保持为第一优先，本函数仅在前者失败后兜底。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图。
/// @param set 定位图案集合。
/// @param dim 模块矩阵边长。
/// @param baseH 基准单应。
/// @param outQuad 输出二维码四角；可为 NULL。
/// @return 解码成功返回结果，失败返回 nil。
static QCDecodeResult *QCSampleCurvedDenseCoonsWithRef(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                                       QCFinderPatternSet set, int dim, QCTransform baseH,
                                                       QCQuad *outQuad) {
    if (!QCTransformIsValid(baseH)) { return nil; }
    double d = (double)dim;
    double avgMS = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;
    double maxSag = fmax(6.0, d * avgMS * 0.18);
    const int stations = 17;
    QCPoint top[17], bottom[17], left[17], right[17];
    BOOL topOK[17], botOK[17], leftOK[17], rightOK[17];

    QCTraceOuterBoundary(baseH, bm, d, avgMS, maxSag, 0, 0, d, 0, 0, -1, stations, top, topOK);
    QCTraceOuterBoundary(baseH, bm, d, avgMS, maxSag, 0, d, d, d, 0, 1, stations, bottom, botOK);
    QCTraceOuterBoundary(baseH, bm, d, avgMS, maxSag, 0, 0, 0, d, -1, 0, stations, left, leftOK);
    QCTraceOuterBoundary(baseH, bm, d, avgMS, maxSag, d, 0, d, d, 1, 0, stations, right, rightOK);

    int foundStations = 0;
    for (int i = 1; i < stations - 1; i++) {
        if (topOK[i]) { foundStations++; }
        if (botOK[i]) { foundStations++; }
        if (leftOK[i]) { foundStations++; }
        if (rightOK[i]) { foundStations++; }
    }
    if (foundStations < 12) { return nil; }

    QCPoint c00 = QCIntersectCorner(top[1], top[2], left[1], left[2], top[0],
                                    topOK[1], topOK[2], leftOK[1], leftOK[2], maxSag);
    QCPoint c10 = QCIntersectCorner(top[stations - 3], top[stations - 2], right[1], right[2], top[stations - 1],
                                    topOK[stations - 3], topOK[stations - 2], rightOK[1], rightOK[2], maxSag);
    QCPoint c11 = QCIntersectCorner(bottom[stations - 3], bottom[stations - 2], right[stations - 3], right[stations - 2],
                                    bottom[stations - 1],
                                    botOK[stations - 3], botOK[stations - 2], rightOK[stations - 3], rightOK[stations - 2], maxSag);
    QCPoint c01 = QCIntersectCorner(bottom[1], bottom[2], left[stations - 3], left[stations - 2], bottom[0],
                                    botOK[1], botOK[2], leftOK[stations - 3], leftOK[stations - 2], maxSag);

    QCPoint sTop[17], sBottom[17], sLeft[17], sRight[17];
    double cornerShift = QCDist(c00, top[0]) + QCDist(c10, top[stations - 1]) +
                         QCDist(c11, bottom[stations - 1]) + QCDist(c01, bottom[0]);

    // 先尝试以交点修正后的基准单应重新追踪边界，再尝试未平滑原始折线（保留折痕拐点）。
    if (cornerShift >= 2.0) {
        QCQuad srcQ = QCQuadMake(QCPointMake(0, 0), QCPointMake(d, 0), QCPointMake(d, d), QCPointMake(0, d));
        QCQuad dstQ = QCQuadMake(c00, c10, c11, c01);
        QCTransform cornerH;
        if (QCTransformGeneral(srcQ, dstQ, &cornerH) && QCTransformIsValid(cornerH)) {
            QCPoint top2[17], bottom2[17], left2[17], right2[17];
            BOOL dummy[17];
            QCTraceOuterBoundary(cornerH, bm, d, avgMS, maxSag, 0, 0, d, 0, 0, -1, stations, top2, dummy);
            QCTraceOuterBoundary(cornerH, bm, d, avgMS, maxSag, 0, d, d, d, 0, 1, stations, bottom2, dummy);
            QCTraceOuterBoundary(cornerH, bm, d, avgMS, maxSag, 0, 0, 0, d, -1, 0, stations, left2, dummy);
            QCTraceOuterBoundary(cornerH, bm, d, avgMS, maxSag, d, 0, d, d, 1, 0, stations, right2, dummy);
            QCDecodeResult *res = QCTryCurvedCoonsGrid(gray, bm, integ, dim, top2, bottom2, left2, right2, stations, outQuad);
            if (res != nil) { return res; }
            QCSmoothPoly(top2, stations, sTop);
            QCSmoothPoly(bottom2, stations, sBottom);
            QCSmoothPoly(left2, stations, sLeft);
            QCSmoothPoly(right2, stations, sRight);
            res = QCTryCurvedCoonsGrid(gray, bm, integ, dim, sTop, sBottom, sLeft, sRight, stations, outQuad);
            if (res != nil) { return res; }
        }
    }

    top[0] = c00; left[0] = c00;
    top[stations - 1] = c10; right[0] = c10;
    bottom[stations - 1] = c11; right[stations - 1] = c11;
    bottom[0] = c01; left[stations - 1] = c01;

    QCDecodeResult *res = QCTryCurvedCoonsGrid(gray, bm, integ, dim, top, bottom, left, right, stations, outQuad);
    if (res != nil) { return res; }
    QCSmoothPoly(top, stations, sTop);
    QCSmoothPoly(bottom, stations, sBottom);
    QCSmoothPoly(left, stations, sLeft);
    QCSmoothPoly(right, stations, sRight);
    return QCTryCurvedCoonsGrid(gray, bm, integ, dim, sTop, sBottom, sLeft, sRight, stations, outQuad);
}

/// QCSampleCurvedCoons：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCDecodeResult *QCSampleCurvedCoons(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                    QCFinderPatternSet set, int dim, QCTransform baseH, QCQuad *outQuad) {
    if (dim < 21 || bm == nil) { return nil; }

    QCPoint estBR = QCPointAdd(QCPointSub(set.tr.center, set.tl.center), set.bl.center);
    QCTransform hFinder;
    BOOL okFinder = QCMakeFinderTransform(dim, set.tl.center, set.tr.center, estBR, set.bl.center, NO, &hFinder);

    QCTransform refs[2];
    int refCount = 0;
    if (okFinder) {
        refs[refCount++] = hFinder;
    }
    if (QCTransformIsValid(baseH)) {
        if (!okFinder ||
            QCDist(QCTransformProject(hFinder, (double)dim, (double)dim),
                   QCTransformProject(baseH, (double)dim, (double)dim)) >= 2.5) {
            if (refCount < 2) { refs[refCount++] = baseH; }
        }
    }

    QCDecodeResult *bestFallbackRes = nil;
    QCQuad bestFallbackQuad = QCQuadZero();
    for (int i = 0; i < refCount; i++) {
        QCQuad quad;
        QCDecodeResult *res = QCSampleCurvedCoonsWithRef(gray, bm, integ, set, dim, refs[i], &quad);
        if (res == nil) {
            res = QCSampleCurvedDenseCoonsWithRef(gray, bm, integ, set, dim, refs[i], &quad);
        }
        if (res != nil) {
            if (!res.mirrored || res.bitErrors <= 10) {
                if (outQuad) { *outQuad = quad; }
                return res;
            }
            if (bestFallbackRes == nil || res.bitErrors < bestFallbackRes.bitErrors) {
                bestFallbackRes = res;
                bestFallbackQuad = quad;
            }
        }
    }
    if (bestFallbackRes != nil) {
        if (outQuad) { *outQuad = bestFallbackQuad; }
        return bestFallbackRes;
    }
    return nil;
}