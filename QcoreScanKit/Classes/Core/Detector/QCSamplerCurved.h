//
//  QCSamplerCurved.h
//  QCore
//
//  Tier 3 Coons 曲面片与局部网格 / TPS 采样解码声明（实现见 QCSamplerCurved.m）。
//

#import "QCSamplerInternal.h"
#import "QCAlignment.h"
#import "QCFinder.h"
#import "QCGroup.h"


/// Tier 3 Coons 曲面片采样：以四边边界曲线构造 Coons 曲面片并逆映射采样，适配弯曲/褶皱表面。
/// @param gray 可选灰度图，用于亚像素与置信度采样；与 bm 至少提供一个非 nil。
/// @param bm 可选二值位矩阵，用于模块黑白采样；与 gray 至少提供一个非 nil。
/// @param integ 可选积分图，用于局部阈值判断；可为 NULL。
/// @param set 定位图案三元组（TL/TR/BL 中心、模块尺寸与得分）。
/// @param dim 待采样的模块矩阵边长（21..177）。
/// @param baseH 由前序 Tier 提供的基准平面单应变换。
/// @param outQuad 可选输出，解码成功时写入图像坐标系下估计的二维码四角。
/// @return 解码成功返回 QCDecodeResult 对象；未识别或参数无效返回 nil。
FOUNDATION_EXPORT QCDecodeResult * QCSampleCurvedCoons(QCGrayImage * gray,
                                                                QCBitMatrix * bm,
                                                                QCIntegralImage * integ,
                                                                QCFinderPatternSet set,
                                                                int dim,
                                                                QCTransform baseH,
                                                                QCQuad * outQuad);

/// Tier 3 局部控制网格 + 正则化 TPS 采样：依据对齐残差/曲率证据构造局部网格并做薄板样条逆映射采样。
/// @param gray 可选灰度图，用于亚像素与置信度采样；与 bm 至少提供一个非 nil。
/// @param bm 可选二值位矩阵，用于模块黑白采样；与 gray 至少提供一个非 nil。
/// @param integ 可选积分图，用于局部阈值判断；可为 NULL。
/// @param set 定位图案三元组（TL/TR/BL 中心、模块尺寸与得分）。
/// @param dim 待采样的模块矩阵边长（21..177）。
/// @param baseH 由前序 Tier 提供的基准平面单应变换。
/// @param brAlign 检测到的右下角对齐图案中心坐标（图像坐标系）。
/// @param brAlignFound 右下角对齐图案是否可信；为 NO 时仅使用定位图案约束。
/// @param outQuad 可选输出，解码成功时写入图像坐标系下估计的二维码四角。
/// @return 解码成功返回 QCDecodeResult 对象；未识别或参数无效返回 nil。
FOUNDATION_EXPORT QCDecodeResult * QCSampleCurvedLocalTPS(QCGrayImage * gray,
                                                                   QCBitMatrix * bm,
                                                                   QCIntegralImage * integ,
                                                                   QCFinderPatternSet set,
                                                                   int dim,
                                                                   QCTransform baseH,
                                                                   QCPoint brAlign,
                                                                   BOOL brAlignFound,
                                                                   QCQuad * outQuad);


// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

/// 沿参考单应给定的外边界追踪弯曲二维码的实际边界采样点。
/// @param refH 参考单应性变换矩阵。
/// @param bm 二值位矩阵。
/// @param d 二维码矩阵维度。
/// @param avgMS 平均模块尺寸（像素）。
/// @param maxSag 允许的最大弯曲挠度（像素）。
/// @param u0 边界起点 u 坐标。
/// @param v0 边界起点 v 坐标。
/// @param u1 边界终点 u 坐标。
/// @param v1 边界终点 v 坐标。
/// @param nu 外法向 u 方向分量。
/// @param nv 外法向 v 方向分量。
/// @param stations 边界采样站点数量。
/// @param poly 输出边界点数组（长度为 stations）。
/// @param found 输出各站点是否成功找到边界的标记数组（长度为 stations）。
static inline void QCTraceOuterBoundary(QCTransform refH, QCBitMatrix *bm, double d, double avgMS, double maxSag,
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
/// @param a1 第一条边起点。
/// @param a2 第一条边终点。
/// @param b1 第二条边起点。
/// @param b2 第二条边终点。
/// @param nom 名义角点。
/// @param okA1 第一条边起点是否有效。
/// @param okA2 第一条边终点是否有效。
/// @param okB1 第二条边起点是否有效。
/// @param okB2 第二条边终点是否有效。
/// @param maxSag 边界参数 maxSag。
/// @return 返回计算结果结构体。
static inline QCPoint QCIntersectCorner(QCPoint a1, QCPoint a2, QCPoint b1, QCPoint b2, QCPoint nom,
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
/// @param poly 输入多边形顶点数组。
/// @param n 元素数量或迭代次数。
/// @param out 输出结果指针。
static inline void QCSmoothPoly(const QCPoint *poly, int n, QCPoint *out) {
    memcpy(out, poly, (size_t)n * sizeof(QCPoint));
    for (int i = 1; i < n - 1; i++) {
        out[i] = QCPointAdd(QCPointAdd(QCPointMul(poly[i - 1], 0.25), QCPointMul(poly[i], 0.5)),
                            QCPointMul(poly[i + 1], 0.25));
    }
}

/// QCSampleCurvedCoonsWithRef：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图像。
/// @param set 查找器图案集合体。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 基础单应性变换矩阵。
/// @param outQuad 输出四边形指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static inline QCDecodeResult *QCSampleCurvedCoonsWithRef(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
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
static inline QCDecodeResult *QCTryCurvedCoonsGrid(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ, int dim,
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
static inline QCDecodeResult *QCSampleCurvedDenseCoonsWithRef(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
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

/// 轴向扫描 + 鲁棒 Chebyshev 拟合提取强曲面下的四条外边界（33 站点平滑折线）。
/// 不依赖基准单应法线方向，适配波浪/纸张弯曲等平滑曲面；供 Coons 兜底与 TPS 局部网格共用。
/// @param bm 二值位矩阵。
/// @param set 定位图案集合。
/// @param dim 模块矩阵边长。
/// @param top 输出上边界 33 站点。
/// @param bottom 输出下边界 33 站点。
/// @param left 输出左边界 33 站点。
/// @param right 输出右边界 33 站点。
/// @return YES 表示四边均取得足够边界观测并完成拟合。
static inline BOOL QCTraceSmoothCurvedBoundary(QCBitMatrix *bm, QCFinderPatternSet set, int dim,
                                        QCPoint *top, QCPoint *bottom, QCPoint *left, QCPoint *right) {
    if (bm == nil || bm.bits == NULL) { return NO; }
    double d = (double)dim;
    double avgMS = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;
    if (avgMS <= 0.0) { return NO; }
    double maxSag = fmax(8.0, d * avgMS * 0.26);
    enum { N = 49, COEF = 11, outStations = 33 };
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
        if (nEdge <= 0.0 || mEdge > 1.35 * nEdge) { return NO; }
    }
    // 三个定位图案的外边缘就是二维码的真实外边界。
    // 强曲面下用定位中心按平均模块尺寸外推 3.5 个模块会大幅偏离实际边界，
    // 直接从位矩阵中读取定位图案外边缘，可将四边参数范围精确对齐到二维码外轮廓。
    double finderHalf = 4.2 * avgMS;
    double qrLeftX, qrRightX, qrTopY, qrBottomY;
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

    // 上边
    if (!scanEdge(0, qrLeftX, qrRightX, qrTopY, qrTopY, ts, vs, &cnt)) { return NO; }
    if (!fitPoly(ts, vs, cnt, 7, coef)) { return NO; }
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
    if (!scanEdge(1, qrLeftX, qrRightX, qrBottomY, qrBottomY, ts, vs, &cnt)) { return NO; }
    if (!fitPoly(ts, vs, cnt, 7, coef)) { return NO; }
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
    if (!scanEdge(2, lTopY, lBotY, top[0].x, bottom[0].x, ts, vs, &cnt)) { return NO; }
    if (!fitPoly(ts, vs, cnt, 7, coef)) { return NO; }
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
    if (!scanEdge(3, rTopY, rBotY, top[outStations - 1].x, bottom[outStations - 1].x, ts, vs, &cnt)) { return NO; }
    if (!fitPoly(ts, vs, cnt, 7, coef)) { return NO; }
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

    return YES;
}

/// 基于平滑多边形边界的曲面采样与解码（支持 Coons 及可分离残差兜底）。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图像。
/// @param set 查找器图案集合体。
/// @param dim 二维码矩阵维度。
/// @param baseH 基础单应性变换矩阵。
/// @param outQuad 输出四边形指针。
/// @return 返回解码结果；失败或不存在时返回 nil。
static inline QCDecodeResult *QCSampleCurvedSmoothPolyWithRef(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                                       QCFinderPatternSet set, int dim, QCTransform baseH,
                                                       QCQuad *outQuad) {
    if (!QCTransformIsValid(baseH)) { return nil; }
    enum { outStations = 33 };
    QCPoint top[outStations], bottom[outStations], left[outStations], right[outStations];
    if (!QCTraceSmoothCurvedBoundary(bm, set, dim, top, bottom, left, right)) { return nil; }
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

#pragma mark - 局部控制网格 / 正则化 TPS 采样

/// TPS/局部网格控制点与线性系统尺寸上限（固定常量数组，避免 VLA 与堆分配）。
enum {
    QCTPSMaxCtrl = 36,          ///< 最多控制点：四边 9 点网格（共 32 个）+ 对齐点 1 个，留有余量。
    QCTPSMaxDim = 39,           ///< 线性系统阶数：控制点数 + 3 个仿射项。
    QCTPSBoundaryStations = 17, ///< 每条边的边界追踪站点数。
};

/// 薄板样条模型：控制点、径向基权重与仿射系数。
/// 模块坐标统一归一化到 [0,1] 后再求解，避免高版本大 dim 下线性系统病态。
typedef struct {
    int n;                          ///< 控制点数量。
    double cu[QCTPSMaxCtrl];        ///< 控制点 u（归一化模块坐标 0..1）。
    double cv[QCTPSMaxCtrl];        ///< 控制点 v（归一化模块坐标 0..1）。
    double tx[QCTPSMaxCtrl];        ///< 控制点图像 x。
    double ty[QCTPSMaxCtrl];        ///< 控制点图像 y。
    double wx[QCTPSMaxCtrl];        ///< x 方向径向基权重。
    double wy[QCTPSMaxCtrl];        ///< y 方向径向基权重。
    double ax[3];                   ///< x 仿射系数：a0 + au*u + av*v。
    double ay[3];                   ///< y 仿射系数：a0 + au*u + av*v。
} QCTPSModel;

/// TPS 径向基核 φ(r) = r² ln r（r=0 时为 0）；输入为归一化平面内距离平方。
/// @param r2 距离平方。
/// @return 核函数值。
static inline double QCTPSKernel(double r2) {
    if (r2 < 1e-12) {
        return 0.0;
    }
    return 0.5 * r2 * log(r2);
}

/// 求解正则化 TPS 线性系统，得到 x/y 两方向权重与仿射系数。
/// 方程：K w + P a = t，Pᵀ w = 0；对角加入 lambda 抑制控制点噪声。
/// @param model 输入控制点、输出求解结果。
/// @param lambda 正则化强度。
/// @return YES 表示求解成功且系统非奇异。
static inline BOOL QCTPSSolve(QCTPSModel *model, double lambda) {
    int n = model->n;
    int sz = n + 3;
    if (n < 3 || sz > QCTPSMaxDim) {
        return NO;
    }
    double A[QCTPSMaxDim][QCTPSMaxDim + 2];
    memset(A, 0, sizeof(A));

    for (int i = 0; i < n; i++) {
        for (int j = 0; j < n; j++) {
            double du = model->cu[i] - model->cu[j];
            double dv = model->cv[i] - model->cv[j];
            A[i][j] = QCTPSKernel(du * du + dv * dv);
        }
        A[i][i] += lambda;
        A[i][n] = 1.0;
        A[i][n + 1] = model->cu[i];
        A[i][n + 2] = model->cv[i];
        A[i][sz] = model->tx[i];
        A[i][sz + 1] = model->ty[i];
    }
    for (int i = 0; i < n; i++) {
        A[n][i] = 1.0;
        A[n + 1][i] = model->cu[i];
        A[n + 2][i] = model->cv[i];
    }

    for (int col = 0; col < sz; col++) {
        int pivot = col;
        double pv = fabs(A[col][col]);
        for (int r = col + 1; r < sz; r++) {
            double v = fabs(A[r][col]);
            if (v > pv) {
                pv = v;
                pivot = r;
            }
        }
        if (pv < 1e-12) {
            return NO;
        }
        if (pivot != col) {
            for (int c = col; c <= sz + 1; c++) {
                double tmp = A[col][c];
                A[col][c] = A[pivot][c];
                A[pivot][c] = tmp;
            }
        }
        double div = A[col][col];
        for (int c = col; c <= sz + 1; c++) {
            A[col][c] /= div;
        }
        for (int r = 0; r < sz; r++) {
            if (r == col) {
                continue;
            }
            double f = A[r][col];
            if (f == 0.0) {
                continue;
            }
            for (int c = col; c <= sz + 1; c++) {
                A[r][c] -= f * A[col][c];
            }
        }
    }

    for (int i = 0; i < n; i++) {
        model->wx[i] = A[i][sz];
        model->wy[i] = A[i][sz + 1];
    }
    model->ax[0] = A[n][sz];
    model->ax[1] = A[n + 1][sz];
    model->ax[2] = A[n + 2][sz];
    model->ay[0] = A[n][sz + 1];
    model->ay[1] = A[n + 1][sz + 1];
    model->ay[2] = A[n + 2][sz + 1];
    return YES;
}

/// 计算 TPS 模型在归一化模块坐标 (u, v) 处的图像坐标。
/// @param model TPS 模型。
/// @param u 归一化 u 坐标（0..1）。
/// @param v 归一化 v 坐标（0..1）。
/// @return 对应图像坐标。
static inline QCPoint QCTPSEval(const QCTPSModel *model, double u, double v) {
    double x = model->ax[0] + model->ax[1] * u + model->ax[2] * v;
    double y = model->ay[0] + model->ay[1] * u + model->ay[2] * v;
    for (int i = 0; i < model->n; i++) {
        double du = u - model->cu[i];
        double dv = v - model->cv[i];
        double k = QCTPSKernel(du * du + dv * dv);
        x += model->wx[i] * k;
        y += model->wy[i] * k;
    }
    return QCPointMake(x, y);
}

/// 向 TPS 模型追加一个控制点（模块坐标转换为归一化坐标）。
/// @param model TPS 模型。
/// @param dim 模块矩阵边长。
/// @param u 模块坐标 u（0..dim）。
/// @param v 模块坐标 v（0..dim）。
/// @param p 对应图像坐标。
static inline void QCTPSAddCtrl(QCTPSModel *model, int dim, double u, double v, QCPoint p) {
    if (model->n >= QCTPSMaxCtrl || dim <= 0) {
        return;
    }
    int i = model->n++;
    model->cu[i] = u / (double)dim;
    model->cv[i] = v / (double)dim;
    model->tx[i] = p.x;
    model->ty[i] = p.y;
}

/// 用 33 站点平滑边界折线构建局部控制网格并执行正则化 TPS 逆映射采样。
/// 控制点：每条边隔 4 站取 9 个（角点共享，四边共 32 个）+ 可选的右下对齐图案中心（版本 >= 2）。
/// 直接以 TPS 投影按模块中心逆映射到原灰度图，不做整图重采样，避免二次插值损失清晰度。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图。
/// @param dim 模块矩阵边长。
/// @param top 上边界 33 站点。
/// @param bottom 下边界 33 站点。
/// @param left 左边界 33 站点。
/// @param right 右边界 33 站点。
/// @param avgMS 平均模块尺寸（像素）。
/// @param brAlign 右下对齐图案中心。
/// @param brAlignFound 是否找到右下对齐图案。
/// @param useAlign 是否将对齐图案纳入控制点。
/// @param outQuad 输出四角；可为 NULL。
/// @return 解码成功返回结果，失败返回 nil。
static inline QCDecodeResult *QCTryCurvedTPSWithBoundary(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                                  int dim, const QCPoint *top, const QCPoint *bottom,
                                                  const QCPoint *left, const QCPoint *right, double avgMS,
                                                  QCPoint brAlign, BOOL brAlignFound, BOOL useAlign,
                                                  QCQuad *outQuad) {
    if (avgMS <= 0.0 || dim < 21) {
        return nil;
    }
    enum { stations = 33, ctrlPerEdge = 9, ctrlStep = 4 };
    double d = (double)dim;
    QCTPSModel model;
    memset(&model, 0, sizeof(model));

    // 33 站点平滑边界等间隔取 9 个控制点（0,4,...,32），兼顾曲面细节与 TPS 求解/求值开销。
    for (int k = 0; k < ctrlPerEdge; k++) {
        int i = k * ctrlStep;
        double t = (double)i / (double)(stations - 1);
        QCTPSAddCtrl(&model, dim, t * d, 0.0, top[i]);
        QCTPSAddCtrl(&model, dim, t * d, d, bottom[i]);
    }
    for (int k = 1; k < ctrlPerEdge - 1; k++) {
        int i = k * ctrlStep;
        double t = (double)i / (double)(stations - 1);
        QCTPSAddCtrl(&model, dim, 0.0, t * d, left[i]);
        QCTPSAddCtrl(&model, dim, d, t * d, right[i]);
    }

    if (useAlign && brAlignFound && dim >= 25) {
        double minX = top[0].x, maxX = top[stations - 1].x;
        double minY = top[0].y, maxY = bottom[0].y;
        for (int i = 0; i < stations; i++) {
            minX = fmin(minX, fmin(top[i].x, bottom[i].x));
            minX = fmin(minX, fmin(left[i].x, right[i].x));
            maxX = fmax(maxX, fmax(top[i].x, bottom[i].x));
            maxX = fmax(maxX, fmax(left[i].x, right[i].x));
            minY = fmin(minY, fmin(top[i].y, bottom[i].y));
            minY = fmin(minY, fmin(left[i].y, right[i].y));
            maxY = fmax(maxY, fmax(top[i].y, bottom[i].y));
            maxY = fmax(maxY, fmax(left[i].y, right[i].y));
        }
        double margin = 1.5 * avgMS;
        if (brAlign.x >= minX - margin && brAlign.x <= maxX + margin &&
            brAlign.y >= minY - margin && brAlign.y <= maxY + margin) {
            QCTPSAddCtrl(&model, dim, d - 6.5, d - 6.5, brAlign);
        }
    }

    // 归一化坐标下控制点间距约 0.1~1，lambda=1e-4 只平滑极小的观测抖动，不破坏边界贴合。
    if (!QCTPSSolve(&model, 1e-4)) {
        return nil;
    }
    QCPoint corners[4] = {
        QCTPSEval(&model, 0.0, 0.0),
        QCTPSEval(&model, 1.0, 0.0),
        QCTPSEval(&model, 1.0, 1.0),
        QCTPSEval(&model, 0.0, 1.0),
    };
    for (int i = 0; i < 4; i++) {
        if (!isfinite(corners[i].x) || !isfinite(corners[i].y)) {
            return nil;
        }
    }
    QCPoint center = QCTPSEval(&model, 0.5, 0.5);
    if (!isfinite(center.x) || !isfinite(center.y)) {
        return nil;
    }
    const QCTPSModel *evalModel = &model;
    QCProjection proj = ^QCPoint(double u, double v) {
        double un = u / d;
        double vn = v / d;
        if (un < -0.02) { un = -0.02; }
        if (un > 1.02) { un = 1.02; }
        if (vn < -0.02) { vn = -0.02; }
        if (vn > 1.02) { vn = 1.02; }
        return QCTPSEval(evalModel, un, vn);
    };
    return QCSampleAndDecode(gray, bm, integ, dim, proj, outQuad);
}

/// 局部控制网格 / TPS 兜底：用轴向扫描 + 鲁棒多项式拟合得到的 33 站点外边界构建正则化 TPS 逆映射；
/// 先尝试带右下对齐锚点的模型，失败再退回纯边界模型，避免单个对齐点偏差影响整体。
/// 边界提取直接基于位矩阵外边缘，不依赖单应参考，强曲面下比单应外推更稳健。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图。
/// @param set 定位图案集合。
/// @param dim 模块矩阵边长。
/// @param baseH 保留参数以兼容 Tier 3 调用签名（边界提取不依赖该单应）。
/// @param brAlign 右下对齐图案中心。
/// @param brAlignFound 是否找到右下对齐图案。
/// @param outQuad 输出四角；可为 NULL。
/// @return 解码成功返回结果，失败返回 nil。
QCDecodeResult *QCSampleCurvedLocalTPS(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                       QCFinderPatternSet set, int dim, QCTransform baseH,
                                       QCPoint brAlign, BOOL brAlignFound, QCQuad *outQuad) {
    (void)baseH;
    if (dim < 21 || bm == nil || bm.bits == NULL || gray == nil) {
        return nil;
    }
    double avgMS = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;
    if (avgMS <= 0.0) {
        return nil;
    }
    enum { stations = 33 };
    QCPoint top[stations], bottom[stations], left[stations], right[stations];
    if (!QCTraceSmoothCurvedBoundary(bm, set, dim, top, bottom, left, right)) {
        return nil;
    }
    QCQuad q;
    QCDecodeResult *res = QCTryCurvedTPSWithBoundary(gray, bm, integ, dim, top, bottom, left, right,
                                                     avgMS, brAlign, brAlignFound, YES, &q);
    if (res == nil && brAlignFound) {
        res = QCTryCurvedTPSWithBoundary(gray, bm, integ, dim, top, bottom, left, right,
                                         avgMS, brAlign, brAlignFound, NO, &q);
    }
    if (res != nil && outQuad) {
        *outQuad = q;
    }
    return res;
}

/// QCSampleCurvedCoons：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图像。
/// @param set 查找器图案集合体。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 基础单应性变换矩阵。
/// @param outQuad 输出四边形指针。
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
