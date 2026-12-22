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


/// 平滑多项式边界兜底：沿每条边以高密度站采样最外侧黑色边界，并用非对称鲁棒
/// 多项式拟合抑制“外排为白模块”造成的向内凹陷，适配强波浪/纸张弯曲等平滑曲面。
/// 仅在常规 9/17 站点 Coons 均失败后调用，不改变既有成功路径。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图。
/// @param set 定位图案集合。
/// @param dim 模块矩阵边长。
/// @param baseH 基准单应。
/// @param outQuad 输出二维码四角；可为 NULL。
/// @return 解码成功返回结果，失败返回 nil。
static QCDecodeResult *QCSampleCurvedSmoothPolyWithRef(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                                       QCFinderPatternSet set, int dim, QCTransform baseH,
                                                       QCQuad *outQuad) {
    if (!QCTransformIsValid(baseH)) { return nil; }
    double d = (double)dim;
    double avgMS = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;
    if (avgMS <= 0.0) { return nil; }
    double maxSag = fmax(8.0, d * avgMS * 0.26);
    enum { N = 49, COEF = 11, outStations = 33 };
    if (bm == nil || bm.bits == NULL) { return nil; }
    const uint8_t *bits = bm.bits;
    const int bw = bm.width;
    const int bh = bm.height;

    // 按图像轴向扫描四条边，避免基准单应在大曲面下把法线方向带偏。
    // top/left 取最小坐标（外侧为上/左），bottom/right 取最大坐标。
    typedef BOOL (^ScanEdge)(int kind, double alongA, double alongB,
                             double axisA, double axisB,
                             double *outT, double *outVal, int *outCnt);
    ScanEdge scanEdge = ^BOOL(int kind, double alongA, double alongB,
                              double axisA, double axisB,
                              double *outT, double *outVal, int *outCnt) {
        int cnt = 0;
        double axisMin = fmin(axisA, axisB);
        double axisMax = fmax(axisA, axisB);
        for (int i = 0; i < N; i++) {
            double t = (double)(i + 1) / (double)(N + 1);
            double along = alongA + t * (alongB - alongA);
            int ix = (int)llround(along);
            BOOL found = NO;
            double hit = 0.0;
            if (kind == 0) { // top: 从外向上（y 小）向内扫描
                int y0 = (int)floor(axisMin - maxSag);
                int y1 = (int)ceil(axisMax + maxSag);
                for (int y = y0; y <= y1; y++) {
                    if ((uint32_t)ix < (uint32_t)bw && (uint32_t)y < (uint32_t)bh && bits[(size_t)y * bw + ix]) { hit = (double)y; found = YES; break; }
                }
            } else if (kind == 1) { // bottom: 从下方向上扫描
                int y0 = (int)ceil(axisMax + maxSag);
                int y1 = (int)floor(axisMin - maxSag);
                for (int y = y0; y >= y1; y--) {
                    if ((uint32_t)ix < (uint32_t)bw && (uint32_t)y < (uint32_t)bh && bits[(size_t)y * bw + ix]) { hit = (double)y; found = YES; break; }
                }
            } else if (kind == 2) { // left: 从左向右扫描
                int x0 = (int)floor(axisMin - maxSag);
                int x1 = (int)ceil(axisMax + maxSag);
                for (int x = x0; x <= x1; x++) {
                    if ((uint32_t)x < (uint32_t)bw && (uint32_t)ix < (uint32_t)bh && bits[(size_t)ix * bw + x]) { hit = (double)x; found = YES; break; }
                }
            } else { // right: 从右向左扫描
                int x0 = (int)ceil(axisMax + maxSag);
                int x1 = (int)floor(axisMin - maxSag);
                for (int x = x0; x >= x1; x--) {
                    if ((uint32_t)x < (uint32_t)bw && (uint32_t)ix < (uint32_t)bh && bits[(size_t)ix * bw + x]) { hit = (double)x; found = YES; break; }
                }
            }
            if (found) {
                outT[cnt] = t;
                // 统一为“越靠外越小”的符号，交给下层包络拟合。
                outVal[cnt] = (kind == 0 || kind == 2) ? hit : -hit;
                cnt++;
            }
        }
        *outCnt = cnt;
        return cnt >= N / 2;
    };

    typedef BOOL (^FitPoly)(const double *ts, const double *zs, int cnt, int ncoef, double *outCoef);
    FitPoly fitPoly = ^BOOL(const double *ts, const double *zs, int cnt, int ncoef, double *outCoef) {
        double wts[N];
        for (int i = 0; i < cnt; i++) { wts[i] = 1.0; }
        for (int iter = 0; iter < 6; iter++) {
            double A[COEF][COEF + 1];
            memset(A, 0, sizeof(A));
            for (int i = 0; i < cnt; i++) {
                double pw[COEF];
                double cx = 2.0 * ts[i] - 1.0;
                pw[0] = 1.0; pw[1] = cx;
                for (int k = 2; k < ncoef; k++) { pw[k] = 2.0 * cx * pw[k - 1] - pw[k - 2]; }
                double w = wts[i];
                for (int r = 0; r < ncoef; r++) {
                    for (int c = 0; c < ncoef; c++) { A[r][c] += w * pw[r] * pw[c]; }
                    A[r][ncoef] += w * pw[r] * zs[i];
                }
            }
            for (int r = 0; r < ncoef; r++) { A[r][r] += 1e-9; }
            BOOL ok = YES;
            for (int col = 0; col < ncoef; col++) {
                int pivot = col;
                double pv = fabs(A[col][col]);
                for (int r = col + 1; r < ncoef; r++) {
                    if (fabs(A[r][col]) > pv) { pv = fabs(A[r][col]); pivot = r; }
                }
                if (pv < 1e-12) { ok = NO; break; }
                if (pivot != col) {
                    for (int c = col; c <= ncoef; c++) {
                        double tmp = A[col][c]; A[col][c] = A[pivot][c]; A[pivot][c] = tmp;
                    }
                }
                double div = A[col][col];
                for (int c = col; c <= ncoef; c++) { A[col][c] /= div; }
                for (int r = 0; r < ncoef; r++) {
                    if (r == col) { continue; }
                    double f = A[r][col];
                    if (f == 0.0) { continue; }
                    for (int c = col; c <= ncoef; c++) { A[r][c] -= f * A[col][c]; }
                }
            }
            if (!ok) { return NO; }
            for (int r = 0; r < ncoef; r++) { outCoef[r] = A[r][ncoef]; }
            for (int i = 0; i < cnt; i++) {
                double pw[COEF];
                double cx = 2.0 * ts[i] - 1.0;
                pw[0] = 1.0; pw[1] = cx;
                for (int k = 2; k < ncoef; k++) { pw[k] = 2.0 * cx * pw[k - 1] - pw[k - 2]; }
                double p = 0.0;
                for (int k = 0; k < ncoef; k++) { p += outCoef[k] * pw[k]; }
                double res = zs[i] - p;
                if (res < -0.25 * avgMS) { wts[i] = 1.5; }
                else if (res > 0.25 * avgMS) { wts[i] = 0.002; }
                else { wts[i] = 1.0; }
            }
        }
        return YES;
    };

    // 大曲面下 baseH 的四角投影会被剪切带偏；改用三定位图案中心局部外推四角，
    // 只用于确定四条边的扫描范围与参数轴，不假设边为直线。
    double span = d - 7.0;
    {
        // 候选 dim 与定位图案模块尺寸必须基本吻合，避免在不匹配的 dim 上执行高代价兜底。
        QCPoint dU = QCPointSub(set.tr.center, set.tl.center);
        QCPoint dV = QCPointSub(set.bl.center, set.tl.center);
        double edgeW = sqrt(dU.x * dU.x + dU.y * dU.y) * d / span;
        double edgeH = sqrt(dV.x * dV.x + dV.y * dV.y) * d / span;
        double mEdge = fmax(edgeW, edgeH), nEdge = fmin(edgeW, edgeH);
        if (nEdge <= 0.0 || mEdge > 1.35 * nEdge) { return nil; }
    }
    QCPoint eU = QCPointMul(QCPointSub(set.tr.center, set.tl.center), 1.0 / span);
    QCPoint eV = QCPointMul(QCPointSub(set.bl.center, set.tl.center), 1.0 / span);
    QCPoint cTL = QCPointSub(QCPointSub(set.tl.center, QCPointMul(eU, 3.5)), QCPointMul(eV, 3.5));
    QCPoint cTR = QCPointAdd(QCPointAdd(set.tr.center, QCPointMul(eU, 3.5)), QCPointMul(eV, -3.5));
    QCPoint cBL = QCPointAdd(QCPointAdd(set.bl.center, QCPointMul(eU, -3.5)), QCPointMul(eV, 3.5));

    // 三个定位图案的外边缘就是二维码的真实外边界。
    // 强曲面下用定位中心按平均模块尺寸外推 3.5 个模块会大幅偏离实际边界，
    // 直接从位矩阵中读取定位图案外边缘，可将四边参数范围精确对齐到二维码外轮廓。
    double finderHalf = 4.2 * avgMS;
    double qrLeftX = cTL.x, qrRightX = cTR.x, qrTopY = cTL.y, qrBottomY = cBL.y;
    {
        double fs[3] = { set.tl.moduleSize, set.tr.moduleSize, set.bl.moduleSize };
        QCPoint cs[3] = { set.tl.center, set.tr.center, set.bl.center };
        int minXs[3], maxXs[3], minYs[3], maxYs[3];
        for (int k = 0; k < 3; k++) {
            double r = finderHalf * (fs[k] / avgMS);
            int cx = (int)llround(cs[k].x), cy = (int)llround(cs[k].y);
            int rad = (int)llround(r);
            int x0 = cx, x1 = cx, y0 = cy, y1 = cy;
            for (int x = cx - rad; x <= cx; x++) {
                if ((uint32_t)x < (uint32_t)bw && (uint32_t)cy < (uint32_t)bh && bits[(size_t)cy * bw + x]) { x0 = x; break; }
            }
            for (int x = cx + rad; x >= cx; x--) {
                if ((uint32_t)x < (uint32_t)bw && (uint32_t)cy < (uint32_t)bh && bits[(size_t)cy * bw + x]) { x1 = x; break; }
            }
            for (int y = cy - rad; y <= cy; y++) {
                if ((uint32_t)cx < (uint32_t)bw && (uint32_t)y < (uint32_t)bh && bits[(size_t)y * bw + cx]) { y0 = y; break; }
            }
            for (int y = cy + rad; y >= cy; y--) {
                if ((uint32_t)cx < (uint32_t)bw && (uint32_t)y < (uint32_t)bh && bits[(size_t)y * bw + cx]) { y1 = y; break; }
            }
            minXs[k] = x0; maxXs[k] = x1; minYs[k] = y0; maxYs[k] = y1;
        }
        qrLeftX = minXs[0];
        qrRightX = maxXs[1];
        qrTopY = fmin(minYs[0], minYs[1]);
        qrBottomY = maxYs[2];
    }

    double ts[N], vs[N], coef[COEF];
    int cnt = 0;
    QCPoint top[33], bottom[33], left[33], right[33];

    // 上边
    if (!scanEdge(0, qrLeftX, qrRightX, qrTopY, qrTopY, ts, vs, &cnt)) { return nil; }
    if (!fitPoly(ts, vs, cnt, 7, coef)) { return nil; }
    for (int i = 0; i < outStations; i++) {
        double t = (double)i / (double)(outStations - 1);
        double pw[COEF];
        double cx = 2.0 * t - 1.0;
        pw[0] = 1.0; pw[1] = cx;
        for (int k = 2; k < 7; k++) { pw[k] = 2.0 * cx * pw[k - 1] - pw[k - 2]; }
        double p = 0.0;
        for (int k = 0; k < 7; k++) { p += coef[k] * pw[k]; }
        top[i] = QCPointMake(qrLeftX + t * (qrRightX - qrLeftX), p);
    }
    // 下边
    if (!scanEdge(1, qrLeftX, qrRightX, qrBottomY, qrBottomY, ts, vs, &cnt)) { return nil; }
    if (!fitPoly(ts, vs, cnt, 7, coef)) { return nil; }
    for (int i = 0; i < outStations; i++) {
        double t = (double)i / (double)(outStations - 1);
        double pw[COEF];
        double cx = 2.0 * t - 1.0;
        pw[0] = 1.0; pw[1] = cx;
        for (int k = 2; k < 7; k++) { pw[k] = 2.0 * cx * pw[k - 1] - pw[k - 2]; }
        double p = 0.0;
        for (int k = 0; k < 7; k++) { p += coef[k] * pw[k]; }
        bottom[i] = QCPointMake(qrLeftX + t * (qrRightX - qrLeftX), -p);
    }
    // 左右边界的纵向参数范围必须以已拟合的上下边角点为基准，
    // 否则基准单应剪切会让左右边 y 与上下边错位，Coons 插值会把内部整体扭偏。
    double lTopY = top[0].y, lBotY = bottom[0].y;
    double rTopY = top[outStations - 1].y, rBotY = bottom[outStations - 1].y;
    // 左边
    if (!scanEdge(2, lTopY, lBotY, top[0].x, bottom[0].x, ts, vs, &cnt)) { return nil; }
    if (!fitPoly(ts, vs, cnt, 7, coef)) { return nil; }
    for (int i = 0; i < outStations; i++) {
        double t = (double)i / (double)(outStations - 1);
        double pw[COEF];
        double cx = 2.0 * t - 1.0;
        pw[0] = 1.0; pw[1] = cx;
        for (int k = 2; k < 7; k++) { pw[k] = 2.0 * cx * pw[k - 1] - pw[k - 2]; }
        double p = 0.0;
        for (int k = 0; k < 7; k++) { p += coef[k] * pw[k]; }
        left[i] = QCPointMake(p, lTopY + t * (lBotY - lTopY));
    }
    // 右边
    if (!scanEdge(3, rTopY, rBotY, top[outStations - 1].x, bottom[outStations - 1].x, ts, vs, &cnt)) { return nil; }
    if (!fitPoly(ts, vs, cnt, 7, coef)) { return nil; }
    for (int i = 0; i < outStations; i++) {
        double t = (double)i / (double)(outStations - 1);
        double pw[COEF];
        double cx = 2.0 * t - 1.0;
        pw[0] = 1.0; pw[1] = cx;
        for (int k = 2; k < 7; k++) { pw[k] = 2.0 * cx * pw[k - 1] - pw[k - 2]; }
        double p = 0.0;
        for (int k = 0; k < 7; k++) { p += coef[k] * pw[k]; }
        right[i] = QCPointMake(-p, rTopY + t * (rBotY - rTopY));
    }

    // 以拟合更可靠的上下边端点为四角，左右边界只贡献中间形状，避免角点抖动扭曲 Coons 内部。
    left[0] = top[0];
    left[outStations - 1] = bottom[0];
    right[0] = top[outStations - 1];
    right[outStations - 1] = bottom[outStations - 1];

    QCDecodeResult *rr = QCTryCurvedCoonsGrid(gray, bm, integ, dim, top, bottom, left, right, outStations, outQuad);
    if (rr == nil) {
        // 可分离残差投影：上下边残差只沿水平参数传播、左右边残差只沿垂直参数传播，
        // 适配波浪/抛物面等双向剪切曲面（标准 Coons 会把残差随另一轴衰减）。
        typedef struct { QCPoint top[33]; QCPoint bottom[33]; QCPoint left[33]; QCPoint right[33]; } QCSepData;
        QCSepData sepData;
        memcpy(sepData.top, top, sizeof(sepData.top));
        memcpy(sepData.bottom, bottom, sizeof(sepData.bottom));
        memcpy(sepData.left, left, sizeof(sepData.left));
        memcpy(sepData.right, right, sizeof(sepData.right));
        QCSepData *sd = &sepData;
        double dNorm = (double)dim;
        QCProjection projSep = ^QCPoint(double u, double v) {
            double su = u / dNorm, sv = v / dNorm;
            if (su < 0) su = 0; if (su > 1) su = 1;
            if (sv < 0) sv = 0; if (sv > 1) sv = 1;
            // 基准双线性坐标（以四角为基准）。
            double x0 = (sd->top[0].x * (1 - su) + sd->top[32].x * su) * (1 - sv)
                      + (sd->bottom[0].x * (1 - su) + sd->bottom[32].x * su) * sv;
            double y0 = (sd->top[0].y * (1 - su) + sd->top[32].y * su) * (1 - sv)
                      + (sd->bottom[0].y * (1 - su) + sd->bottom[32].y * su) * sv;
            double x = x0, y = y0;
            const int n = 33;
            for (int it = 0; it < 4; it++) {
                double qx = (x - sd->top[0].x) / (sd->top[n - 1].x - sd->top[0].x);
                if (qx < 0) qx = 0; if (qx > 1) qx = 1;
                double fi = qx * (n - 1);
                int i0 = (int)floor(fi); if (i0 < 0) i0 = 0; if (i0 > n - 2) i0 = n - 2;
                double fu = fi - i0;
                double ty = sd->top[i0].y + (sd->top[i0 + 1].y - sd->top[i0].y) * fu;
                double by = sd->bottom[i0].y + (sd->bottom[i0 + 1].y - sd->bottom[i0].y) * fu;
                double tbase = sd->top[0].y + (sd->top[n - 1].y - sd->top[0].y) * qx;
                double bbase = sd->bottom[0].y + (sd->bottom[n - 1].y - sd->bottom[0].y) * qx;
                double dy = 0.5 * ((ty - tbase) + (by - bbase));
                y = y0 + dy;
                double qy = (y - sd->left[0].y) / (sd->left[n - 1].y - sd->left[0].y);
                if (qy < 0) qy = 0; if (qy > 1) qy = 1;
                double fj = qy * (n - 1);
                int j0 = (int)floor(fj); if (j0 < 0) j0 = 0; if (j0 > n - 2) j0 = n - 2;
                double fv = fj - j0;
                double lx = sd->left[j0].x + (sd->left[j0 + 1].x - sd->left[j0].x) * fv;
                double rx = sd->right[j0].x + (sd->right[j0 + 1].x - sd->right[j0].x) * fv;
                double lbase = sd->left[0].x + (sd->left[n - 1].x - sd->left[0].x) * qy;
                double rbase = sd->right[0].x + (sd->right[n - 1].x - sd->right[0].x) * qy;
                double dx = 0.5 * ((lx - lbase) + (rx - rbase));
                x = x0 + dx;
            }
            return QCPointMake(x, y);
        };
        rr = QCSampleAndDecode(gray, bm, integ, dim, projSep, outQuad);
    }
    return rr;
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
        if (res == nil) {
            res = QCSampleCurvedSmoothPolyWithRef(gray, bm, integ, set, dim, refs[i], &quad);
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