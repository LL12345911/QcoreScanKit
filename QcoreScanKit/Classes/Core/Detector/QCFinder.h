//
//  QCFinder.h
//  QCore
//
//  定位图案扫描（1:1:3:1:1 同心圆环）、亚像素中心细化、7x7 外角提取。
//

#import "QCDetectorInternal.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"

#pragma mark - 图案数组

/// QCPatternBufferInit：二维码检测相关计算。
/// @param buf 缓冲区指针。
void QCPatternBufferInit(QCPatternBuffer *buf) {
    buf->items = NULL;
    buf->count = 0;
    buf->cap = 0;
}

/// QCPatternBufferFree：二维码检测相关计算。
/// @param buf 缓冲区指针。
void QCPatternBufferFree(QCPatternBuffer *buf) {
    free(buf->items);
    buf->items = NULL;
    buf->count = 0;
    buf->cap = 0;
}

/// QCPatternBufferAppendRaw：二维码检测相关计算。
/// @param buf 缓冲区指针。
/// @param pat 检测到的同心图案数据。
static inline void QCPatternBufferAppendRaw(QCPatternBuffer *buf, QCConcentricPattern pat) {
    if (buf->count >= buf->cap) {
        int newCap = buf->cap == 0 ? 16 : buf->cap * 2;
        QCConcentricPattern *newItems = (QCConcentricPattern *)realloc(buf->items, (size_t)newCap * sizeof(QCConcentricPattern));
        if (newItems == NULL) { return; }
        buf->items = newItems;
        buf->cap = newCap;
    }
    buf->items[buf->count++] = pat;
}

/// QCPatternBufferAppendDedup：二维码检测相关计算。
/// @param buf 缓冲区指针。
/// @param pat 检测到的同心图案数据。
void QCPatternBufferAppendDedup(QCPatternBuffer *buf, QCConcentricPattern pat) {
    for (int i = 0; i < buf->count; i++) {
        QCConcentricPattern *old = &buf->items[i];
        double mergeDist = fmax(4.0, old->size * 0.5);
        if (QCDist(pat.center, old->center) <= mergeDist &&
            fabs(pat.size - old->size) <= fmax(pat.size, old->size) * 0.55) {
            double totalScore = old->score + pat.score;
            if (totalScore > 0) {
                old->center.x = (old->center.x * old->score + pat.center.x * pat.score) / totalScore;
                old->center.y = (old->center.y * old->score + pat.center.y * pat.score) / totalScore;
                old->size = (old->size * old->score + pat.size * pat.score) / totalScore;
                old->moduleSize = old->size / 7.0;
            }
            if (pat.score > old->score) {
                old->score = pat.score;
                if (pat.hasCorners) {
                    memcpy(old->corners, pat.corners, sizeof(old->corners));
                    old->hasCorners = YES;
                }
            } else if (!old->hasCorners && pat.hasCorners) {
                memcpy(old->corners, pat.corners, sizeof(old->corners));
                old->hasCorners = YES;
            }
            return;
        }
    }
    QCPatternBufferAppendRaw(buf, pat);
}

#pragma mark - 比例匹配

/// QCLimitOuterRuns：二维码检测相关计算。
/// @param c 列索引或计数。
void QCLimitOuterRuns(int *c) {
    int width = (c[1] + c[3] + 1) / 2;
    c[0] = c[0] < width ? c[0] : width;
    c[4] = c[4] < width ? c[4] : width;
}

/// QCMatchFinderRatio：二维码检测相关计算。
/// @param counts 游程长度数组。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param outScore 输出匹配得分指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCMatchFinderRatio(const int *counts, BOOL tryHarder, double *outScore) {
    if (tryHarder) {
        if (counts[2] < 2) { return NO; }
    } else {
        if (counts[2] < 3) { return NO; }
    }

    int total = counts[0] + counts[1] + counts[2] + counts[3] + counts[4];
    if (tryHarder) {
        if (total < 6) { return NO; }
    } else {
        if (total < 7) { return NO; }
    }
    for (int i = 0; i < 5; i++) {
        if (counts[i] <= 0) { return NO; }
    }

    double ms = (double)total / 7.0;
    double maxVar;
    if (total < 12) {
        maxVar = ms * 0.75;
    } else if (tryHarder) {
        maxVar = ms * 0.65;
    } else {
        maxVar = ms * 0.55;
    }

    double d0 = fabs(ms - (double)counts[0]);
    double d1 = fabs(ms - (double)counts[1]);
    double d2 = fabs(3.0 * ms - (double)counts[2]);
    double d3 = fabs(ms - (double)counts[3]);
    double d4 = fabs(ms - (double)counts[4]);

    if (d0 >= maxVar || d1 >= maxVar || d2 >= 3.0 * maxVar || d3 >= maxVar || d4 >= maxVar) {
        return NO;
    }
    double errSum = (d0 + d1 + d2 / 3.0 + d3 + d4) / (5.0 * ms);
    double score = 1.0 - errSum;
    if (score < 0.05) { score = 0.05; }
    if (outScore) { *outScore = score; }
    return YES;
}

/// QCFindPattern：二维码检测相关计算。
/// @param counts 游程长度数组。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCFindPattern(const int *counts, BOOL tryHarder) {
    return QCMatchFinderRatio(counts, tryHarder, NULL);
}

#pragma mark - 同心射线追踪

/// QCTraceConcentricRay：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param center 中心点坐标。
/// @param dx 方向向量 X 分量。
/// @param dy 方向向量 Y 分量。
/// @param step 采样步长。
/// @param maxDist 允许的最大距离阈值。
/// @param outR1 第一层边界输出点。
/// @param outR2 第二层边界输出点。
/// @param outR3 第三层边界输出点。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCTraceConcentricRay(QCBitMatrix *bm, QCPoint center, double dx, double dy,
                          double step, double maxDist,
                          QCPoint *outR1, QCPoint *outR2, QCPoint *outR3) {
    QCPoint r1 = QCPointMake(-1, -1);
    QCPoint r2 = QCPointMake(-1, -1);
    QCPoint r3 = QCPointMake(-1, -1);

    int ix = (int)floor(center.x);
    int iy = (int)floor(center.y);
    if (!QCDetectorInBounds(bm, ix, iy) || ![bm getX:ix y:iy]) {
        if (outR1) { *outR1 = r1; }
        if (outR2) { *outR2 = r2; }
        if (outR3) { *outR3 = r3; }
        return NO;
    }

    int state = 0; // 0: 内黑, 1: 白环, 2: 外黑
    QCPoint prevPt = center;
    for (double d = step; d <= maxDist; d += step) {
        double px = center.x + dx * d;
        double py = center.y + dy * d;
        ix = (int)floor(px);
        iy = (int)floor(py);
        if (!QCDetectorInBounds(bm, ix, iy)) { break; }
        BOOL black = [bm getX:ix y:iy];
        QCPoint mid = QCPointMake((prevPt.x + px) * 0.5, (prevPt.y + py) * 0.5);
        if (state == 0) {
            if (!black) {
                r1 = mid;
                state = 1;
            }
        } else if (state == 1) {
            if (black) {
                r2 = mid;
                state = 2;
            }
        } else {
            if (!black) {
                r3 = mid;
                if (outR1) { *outR1 = r1; }
                if (outR2) { *outR2 = r2; }
                if (outR3) { *outR3 = r3; }
                return YES;
            }
        }
        prevPt = QCPointMake(px, py);
    }
    if (outR1) { *outR1 = r1; }
    if (outR2) { *outR2 = r2; }
    if (outR3) { *outR3 = r3; }
    return r1.x >= 0;
}

#pragma mark - 中心细化

/// QCCenterOfRing：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param center 中心点坐标。
/// @param moduleSize 模块尺寸（像素）。
/// @param outCenter 输出中心点指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCCenterOfRing(QCBitMatrix *bm, QCPoint center, double moduleSize, QCPoint *outCenter) {
    if (moduleSize < 0.5) { moduleSize = 0.5; }
    const int numDirs = 8;
    double step = fmax(0.2, moduleSize * 0.18);
    double maxDist = moduleSize * 5.2;

    double sumX = 0, sumY = 0, weightSum = 0;
    for (int i = 0; i < numDirs; i++) {
        double angle = (double)i * M_PI / (double)numDirs;
        double dx = cos(angle), dy = sin(angle);
        QCPoint pR1, pR2, pR3, nR1, nR2, nR3;
        BOOL okPos = QCTraceConcentricRay(bm, center, dx, dy, step, maxDist, &pR1, &pR2, &pR3);
        BOOL okNeg = QCTraceConcentricRay(bm, center, -dx, -dy, step, maxDist, &nR1, &nR2, &nR3);
        if (okPos && okNeg) {
            sumX += (pR1.x + nR1.x) * 0.5 * 2.0;
            sumY += (pR1.y + nR1.y) * 0.5 * 2.0;
            weightSum += 2.0;
            if (pR2.x >= 0 && nR2.x >= 0) {
                sumX += (pR2.x + nR2.x) * 0.5;
                sumY += (pR2.y + nR2.y) * 0.5;
                weightSum += 1.0;
            }
            if (pR3.x >= 0 && nR3.x >= 0) {
                sumX += (pR3.x + nR3.x) * 0.5;
                sumY += (pR3.y + nR3.y) * 0.5;
                weightSum += 1.0;
            }
        }
    }
    if (weightSum < 4.0) {
        if (outCenter) { *outCenter = center; }
        return NO;
    }
    if (outCenter) { *outCenter = QCPointMake(sumX / weightSum, sumY / weightSum); }
    return YES;
}

#pragma mark - 外角提取

/// QCCompareInt4：二维码检测相关计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @return 返回计算结果。
static inline int QCCompareInt4(const void *a, const void *b) {
    int x = *(const int *)a;
    int y = *(const int *)b;
    return (x > y) - (x < y);
}

/// QCFindConcentricPatternCorners：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param center 中心点坐标。
/// @param moduleSize 模块尺寸（像素）。
/// @param outCorners 输出四个外角点数组。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCFindConcentricPatternCorners(QCBitMatrix *bm, QCPoint center, double moduleSize, QCPoint *outCorners) {
    QCPoint zero[4] = { QCPointZero(), QCPointZero(), QCPointZero(), QCPointZero() };
    if (moduleSize < 1.0) {
        memcpy(outCorners, zero, sizeof(zero));
        return NO;
    }

    const int numRays = 48;
    double step = fmax(0.25, moduleSize * 0.2);
    double maxDist = moduleSize * 6.2;

    QCPoint outerPts[48];
    int outerCount = 0;
    for (int i = 0; i < numRays; i++) {
        double angle = (double)i * (2.0 * M_PI / (double)numRays);
        double dx = cos(angle), dy = sin(angle);
        QCPoint r1, r2, r3;
        BOOL ok = QCTraceConcentricRay(bm, center, dx, dy, step, maxDist, &r1, &r2, &r3);
        if (!ok || r3.x < 0) { continue; }
        double d = QCDist(center, r3);
        if (d >= 2.3 * moduleSize && d <= 5.8 * moduleSize) {
            outerPts[outerCount++] = r3;
        }
    }
    if (outerCount < 16) {
        memcpy(outCorners, zero, sizeof(zero));
        return NO;
    }

    int idx0 = 0;
    double maxD0 = -1.0;
    for (int i = 0; i < outerCount; i++) {
        double d = QCDistSq(center, outerPts[i]);
        if (d > maxD0) {
            maxD0 = d;
            idx0 = i;
        }
    }
    QCPoint p0 = outerPts[idx0];

    int idx2 = 0;
    double maxD2 = -1.0;
    for (int i = 0; i < outerCount; i++) {
        double d = QCDistSq(p0, outerPts[i]);
        if (d > maxD2) {
            maxD2 = d;
            idx2 = i;
        }
    }
    QCPoint p2 = outerPts[idx2];

    double diagX = p2.x - p0.x;
    double diagY = p2.y - p0.y;
    double diagLen = hypot(diagX, diagY);
    if (diagLen < 4.0 * moduleSize) {
        memcpy(outCorners, zero, sizeof(zero));
        return NO;
    }

    int idx1 = -1, idx3 = -1;
    double maxPos = 0.0, maxNeg = 0.0;
    for (int i = 0; i < outerCount; i++) {
        QCPoint p = outerPts[i];
        double cross = diagX * (p.y - p0.y) - diagY * (p.x - p0.x);
        if (cross > maxPos) {
            maxPos = cross;
            idx1 = i;
        } else if (cross < maxNeg) {
            maxNeg = cross;
            idx3 = i;
        }
    }
    if (idx1 < 0 || idx3 < 0) {
        memcpy(outCorners, zero, sizeof(zero));
        return NO;
    }

    int cornerIdxs[4] = { idx0, idx1, idx2, idx3 };
    qsort(cornerIdxs, 4, sizeof(int), QCCompareInt4);

    QCRegressionLine *lines[4];
    int n = outerCount;
    QCPoint sidePts[48];
    for (int side = 0; side < 4; side++) {
        int a = cornerIdxs[side];
        int b = cornerIdxs[(side + 1) % 4];
        int sideCount = 0;
        for (int k = 1; k < n; k++) {
            int idx = (a + k) % n;
            if (idx == b) { break; }
            sidePts[sideCount++] = outerPts[idx];
        }
        // 裁掉靠近角点 15% 的点，避免圆角偏差。
        if (sideCount >= 5) {
            int trim = sideCount / 6;
            if (trim >= 1) {
                for (int t = 0; t < sideCount - 2 * trim; t++) {
                    sidePts[t] = sidePts[t + trim];
                }
                sideCount -= 2 * trim;
            }
        }
        if (sideCount < 2) {
            memcpy(outCorners, zero, sizeof(zero));
            return NO;
        }
        QCRegressionLine *line = [[QCRegressionLine alloc] init];
        for (int t = 0; t < sideCount; t++) {
            [line addPoint:sidePts[t]];
        }
        if (![line evaluateWithMaxDistance:fmax(1.0, moduleSize * 0.6) trim:YES]) {
            memcpy(outCorners, zero, sizeof(zero));
            return NO;
        }
        lines[side] = line;
    }

    QCPoint rawCorners[4];
    for (int side = 0; side < 4; side++) {
        QCPoint inter;
        if (!QCRegressionLineIntersect(lines[side], lines[(side + 1) % 4], &inter)) {
            memcpy(outCorners, zero, sizeof(zero));
            return NO;
        }
        double d = QCDist(center, inter);
        if (d < 2.8 * moduleSize || d > 7.0 * moduleSize) {
            memcpy(outCorners, zero, sizeof(zero));
            return NO;
        }
        rawCorners[side] = inter;
    }

    QCQuad ordered = QCQuadOrderCornersClockwise(rawCorners);
    for (int i = 0; i < 4; i++) {
        double sideLen = QCDist(ordered.p[i], ordered.p[(i + 1) % 4]);
        if (sideLen < 4.0 * moduleSize || sideLen > 10.5 * moduleSize) {
            memcpy(outCorners, zero, sizeof(zero));
            return NO;
        }
    }

    for (int i = 0; i < 4; i++) { outCorners[i] = ordered.p[i]; }
    return YES;
}

#pragma mark - 轴交叉验证与核心定位

typedef struct {
    double centerCoord;
    double totalLen;
    double score;
    BOOL ok;
} QCCrossCheckResult;

/// QCCrossCheckAxis：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param startX 参数 startX，用于控制当前方法的处理逻辑。
/// @param startY 参数 startY，用于控制当前方法的处理逻辑。
/// @param dx 方向向量 X 分量。
/// @param dy 方向向量 Y 分量。
/// @param maxCount 数量参数 maxCount。
/// @param estTotalOrMS 参数 estTotalOrMS，用于控制当前方法的处理逻辑。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param openOuter 是否允许外圈开放。
/// @return 返回计算结果结构体。
static inline QCCrossCheckResult QCCrossCheckAxis(QCBitMatrix *bm, int startX, int startY, int dx, int dy,
                                           int maxCount, double estTotalOrMS, BOOL tryHarder, BOOL openOuter) {
    QCCrossCheckResult res = {0, 0, 0, NO};
    if (![bm getX:startX y:startY]) { return res; }

    int counts[5] = {0, 0, 0, 0, 0};

    // 从起点向 (-dx, -dy) 回走。
    int x = startX, y = startY;
    int steps = 0;
    while (QCDetectorInBounds(bm, x, y) && [bm getX:x y:y] && steps < maxCount) {
        counts[2]++;
        x -= dx;
        y -= dy;
        steps++;
    }
    if (!QCDetectorInBounds(bm, x, y) || counts[2] == 0) { return res; }
    while (QCDetectorInBounds(bm, x, y) && ![bm getX:x y:y] && steps < maxCount) {
        counts[1]++;
        x -= dx;
        y -= dy;
        steps++;
    }
    if (!QCDetectorInBounds(bm, x, y) || counts[1] == 0) { return res; }
    while (QCDetectorInBounds(bm, x, y) && [bm getX:x y:y] && steps < maxCount) {
        counts[0]++;
        x -= dx;
        y -= dy;
        steps++;
    }
    if (counts[0] == 0) { return res; }

    // 从起点向 (+dx, +dy) 前进。
    x = startX + dx;
    y = startY + dy;
    steps = 0;
    while (QCDetectorInBounds(bm, x, y) && [bm getX:x y:y] && steps < maxCount) {
        counts[2]++;
        x += dx;
        y += dy;
        steps++;
    }
    if (!QCDetectorInBounds(bm, x, y)) { return res; }
    while (QCDetectorInBounds(bm, x, y) && ![bm getX:x y:y] && steps < maxCount) {
        counts[3]++;
        x += dx;
        y += dy;
        steps++;
    }
    if (!QCDetectorInBounds(bm, x, y) || counts[3] == 0) { return res; }
    while (QCDetectorInBounds(bm, x, y) && [bm getX:x y:y] && steps < maxCount) {
        counts[4]++;
        x += dx;
        y += dy;
        steps++;
    }
    if (counts[4] == 0) { return res; }

    int physicalOuter = counts[4];
    if (openOuter) {
        QCLimitOuterRuns(counts);
    }
    double score = 0;
    if (!QCMatchFinderRatio(counts, tryHarder, &score)) { return res; }

    double totalSteps = (double)(counts[0] + counts[1] + counts[2] + counts[3] + counts[4]);
    double stepLen = hypot((double)dx, (double)dy);
    double totalLen = totalSteps * stepLen;

    double estTotal = estTotalOrMS * 7.0;
    if (estTotal > 0 && fabs(totalLen - estTotal) > 0.65 * estTotal) { return res; }

    double centerCoord;
    int endX = x, endY = y;
    double centerStepOffset = (double)(physicalOuter + counts[3]) + (double)counts[2] * 0.5;
    if (dx != 0) {
        centerCoord = (double)endX - (double)dx * centerStepOffset;
    } else {
        centerCoord = (double)endY - (double)dy * centerStepOffset;
    }
    res.centerCoord = centerCoord;
    res.totalLen = totalLen;
    res.score = score;
    res.ok = YES;
    return res;
}

/// QCLocateConcentricCore：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param cx 中心横坐标。
/// @param cy 中心纵坐标。
/// @param estimatedModuleSize 估计模块尺寸（像素）。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param openOuter 是否允许外圈开放。
/// @param outOK 输出参数，用于标记计算是否有效。
/// @return 返回计算结果结构体。
static inline QCConcentricPattern QCLocateConcentricCore(QCBitMatrix *bm, double cx, double cy,
                                                  double estimatedModuleSize, BOOL tryHarder, BOOL openOuter,
                                                  BOOL *outOK) {
    QCConcentricPattern zero = { {0, 0}, 0, 0, {{0, 0}, {0, 0}, {0, 0}, {0, 0}}, NO, 0 };
    *outOK = NO;

    int ix = QCClampInt((int)floor(cx), 0, bm.width - 1);
    int iy = QCClampInt((int)floor(cy), 0, bm.height - 1);
    if (![bm getX:ix y:iy]) { return zero; }

    int maxScan = (int)ceil(estimatedModuleSize * 6.5);
    if (maxScan < 10) { maxScan = 10; }

    // 垂直交叉验证。
    QCCrossCheckResult v = QCCrossCheckAxis(bm, ix, iy, 0, 1, maxScan, estimatedModuleSize, tryHarder, openOuter);
    if (!v.ok) { return zero; }
    int iyRef = QCClampInt((int)floor(v.centerCoord), 0, bm.height - 1);

    // 在细化后的 Y 上做水平交叉验证。
    QCCrossCheckResult h = QCCrossCheckAxis(bm, ix, iyRef, 1, 0, maxScan, estimatedModuleSize, tryHarder, openOuter);
    if (!h.ok) { return zero; }
    int ixRef = QCClampInt((int)floor(h.centerCoord), 0, bm.width - 1);

    // 在细化后的 X 上重新验证垂直方向。
    if (ixRef != ix) {
        QCCrossCheckResult v2 = QCCrossCheckAxis(bm, ixRef, iyRef, 0, 1, maxScan, estimatedModuleSize, tryHarder, openOuter);
        if (v2.ok) { v = v2; }
    }

    // 水平与垂直尺寸一致性。
    if (fabs(h.totalLen - v.totalLen) > fmax(h.totalLen, v.totalLen) * 0.55) {
        return zero;
    }

    // 对角验证 (+1,+1) 与 (+1,-1)；estTotalOrMS 传 0 以兼容 45 度旋转定位块。
    int diagMaxScan = (int)ceil((double)maxScan * 1.45);
    QCCrossCheckResult d1 = QCCrossCheckAxis(bm, ixRef, iyRef, 1, 1, diagMaxScan, 0, tryHarder, openOuter);
    QCCrossCheckResult d2 = QCCrossCheckAxis(bm, ixRef, iyRef, 1, -1, diagMaxScan, 0, tryHarder, openOuter);

    double hvAvg = (h.totalLen + v.totalLen) * 0.5;
    BOOL ok1 = d1.ok;
    BOOL ok2 = d2.ok;
    if (ok1 && (d1.totalLen < 0.35 * hvAvg || d1.totalLen > 1.95 * hvAvg)) { ok1 = NO; }
    if (ok2 && (d2.totalLen < 0.35 * hvAvg || d2.totalLen > 1.95 * hvAvg)) { ok2 = NO; }

    if (!ok1 && !ok2) { return zero; }
    // 只有一条对角线通过时，除非 tryHarder，要求 HV 质量足够高。
    if ((!ok1 || !ok2) && !tryHarder) {
        if (h.score < 0.45 || v.score < 0.45) { return zero; }
    }

    double size = (h.totalLen + v.totalLen) * 0.5;
    double diagCount = 0.0;
    double diagScore = 0.0;
    if (ok1) {
        diagCount += 1.0;
        diagScore += d1.score;
        size = (size * 2.0 + d1.totalLen / sqrt(2.0)) / 3.0;
    }
    if (ok2) {
        diagCount += 1.0;
        diagScore += d2.score;
        if (ok1) {
            size = (h.totalLen + v.totalLen + (d1.totalLen + d2.totalLen) / sqrt(2.0)) / 4.0;
        } else {
            size = (size * 2.0 + d2.totalLen / sqrt(2.0)) / 3.0;
        }
    }

    double ms = size / 7.0;
    QCPoint center = QCPointMake(h.centerCoord, v.centerCoord);

    // 同心环细化亚像素中心。
    QCPoint refined;
    if (QCCenterOfRing(bm, center, ms, &refined)) {
        if (QCDist(refined, center) <= ms * 1.2) {
            center = refined;
        }
    }

    double score = (h.score + v.score + diagScore) / (2.0 + diagCount);
    if (ok1 && ok2) { score += 0.1; }

    QCConcentricPattern pat;
    pat.center = center;
    pat.size = size;
    pat.moduleSize = ms;
    pat.corners[0] = pat.corners[1] = pat.corners[2] = pat.corners[3] = QCPointZero();
    pat.hasCorners = NO;
    pat.score = score;
    *outOK = YES;
    return pat;
}

/// QCLocateConcentricPattern：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param cx 中心横坐标。
/// @param cy 中心纵坐标。
/// @param estimatedModuleSize 估计模块尺寸（像素）。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param outPattern 输出同心图案指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCLocateConcentricPattern(QCBitMatrix *bm, double cx, double cy, double estimatedModuleSize, BOOL tryHarder,
                               QCConcentricPattern *outPattern) {
    if (bm == nil) { return NO; }
    BOOL ok = NO;
    QCConcentricPattern pat = QCLocateConcentricCore(bm, cx, cy, estimatedModuleSize, tryHarder, NO, &ok);
    if (!ok) { return NO; }
    pat.hasCorners = QCFindConcentricPatternCorners(bm, pat.center, pat.moduleSize, pat.corners);
    if (outPattern) { *outPattern = pat; }
    return YES;
}

#pragma mark - 行/列扫描

/// QCScanLineCheckAndAdd：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param fixedCoord 参数 fixedCoord，用于控制当前方法的处理逻辑。
/// @param horizontal 参数 horizontal，用于控制当前方法的处理逻辑。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param openOuter 是否允许外圈开放。
/// @param counts 游程长度数组。
/// @param endPos 参数 endPos，用于控制当前方法的处理逻辑。
/// @param out 输出结果指针。
static inline void QCScanLineCheckAndAdd(QCBitMatrix *bm, int fixedCoord, BOOL horizontal, BOOL tryHarder, BOOL openOuter,
                                  const int counts[5], int endPos, QCPatternBuffer *out) {
    int minCenter = tryHarder ? 2 : 3;
    if (counts[2] < minCenter) { return; }
    int physicalOuter = counts[4];
    int measured[5] = { counts[0], counts[1], counts[2], counts[3], counts[4] };
    if (openOuter) {
        QCLimitOuterRuns(measured);
    }
    double score = 0;
    if (!QCMatchFinderRatio(measured, tryHarder, &score)) { return; }
    int total = measured[0] + measured[1] + measured[2] + measured[3] + measured[4];
    double centerPos = (double)endPos - (double)(physicalOuter + measured[3]) - (double)measured[2] * 0.5;
    double estMS = (double)total / 7.0;
    double cx = centerPos, cy = (double)fixedCoord + 0.5;
    if (!horizontal) {
        cx = (double)fixedCoord + 0.5;
        cy = centerPos;
    }
    BOOL ok = NO;
    QCConcentricPattern pat = QCLocateConcentricCore(bm, cx, cy, estMS, tryHarder, openOuter, &ok);
    if (ok) {
        if (score > pat.score) {
            pat.score = (pat.score + score) * 0.5;
        }
        QCPatternBufferAppendDedup(out, pat);
    }
}

/// QCScanLineForPatterns：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param fixedCoord 参数 fixedCoord，用于控制当前方法的处理逻辑。
/// @param horizontal 参数 horizontal，用于控制当前方法的处理逻辑。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param openOuter 是否允许外圈开放。
/// @param out 输出结果指针。
static inline void QCScanLineForPatterns(QCBitMatrix *bm, int fixedCoord, BOOL horizontal, BOOL tryHarder, BOOL openOuter,
                                  QCPatternBuffer *out) {
    int length = horizontal ? bm.width : bm.height;
    if (length <= 0 || bm.bits == NULL) { return; }

    int counts[5] = {0, 0, 0, 0, 0};
    int state = 0; // 0:B, 1:W, 2:B(3), 3:W, 4:B
    const uint8_t *bits = bm.bits;
    int base = horizontal ? fixedCoord * bm.width : fixedCoord;
    int stride = horizontal ? 1 : bm.width;

    for (int pos = 0; pos < length; pos++) {
        if (bits[base + pos * stride] != 0) {
            if ((state & 1) == 1) { state++; }
            counts[state]++;
        } else {
            if ((state & 1) == 0) {
                if (state == 4) {
                    QCScanLineCheckAndAdd(bm, fixedCoord, horizontal, tryHarder, openOuter, counts, pos, out);
                    counts[0] = counts[2];
                    counts[1] = counts[3];
                    counts[2] = counts[4];
                    counts[3] = 1;
                    counts[4] = 0;
                    state = 3;
                } else {
                    state++;
                    counts[state]++;
                }
            } else {
                counts[state]++;
            }
        }
    }
    if (state == 4) {
        QCScanLineCheckAndAdd(bm, fixedCoord, horizontal, tryHarder, openOuter, counts, length, out);
    }
}

/// QCComparePatternsForScan：二维码检测相关计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @return 返回计算结果。
static inline int QCComparePatternsForScan(const void *a, const void *b) {
    const QCConcentricPattern *pa = (const QCConcentricPattern *)a;
    const QCConcentricPattern *pb = (const QCConcentricPattern *)b;
    if (pa->score != pb->score) {
        return pa->score > pb->score ? -1 : 1;
    }
    if (pa->size != pb->size) {
        return pa->size > pb->size ? -1 : 1;
    }
    return 0;
}

/// QCFinderScanPatterns：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param allowTiny 是否允许极小的定位图案。
/// @param openOuter 是否允许外圈开放。
/// @param outPatterns 输出同心图案数组指针。
/// @param outCount 输出结果数量指针。
void QCFinderScanPatterns(QCBitMatrix *bm, BOOL tryHarder, BOOL allowTiny, BOOL openOuter,
                          QCConcentricPattern **outPatterns, int *outCount) {
    *outPatterns = NULL;
    *outCount = 0;
    if (bm == nil || bm.width < 7 || bm.height < 7) { return; }

    int skip = 1;
    if (!tryHarder && bm.height >= 400) {
        skip = QCClampInt(bm.height / 450, 2, 3);
    } else if (tryHarder && bm.height >= 2000) {
        skip = 2;
    }

    QCPatternBuffer patterns;
    QCPatternBufferInit(&patterns);

    for (int y = 0; y < bm.height; y += skip) {
        QCScanLineForPatterns(bm, y, YES, allowTiny, openOuter, &patterns);
    }

    if (tryHarder) {
        int colSkip = 1;
        if (bm.width >= 2000) {
            colSkip = 3;
        } else if (bm.width >= 400) {
            colSkip = 2;
        }
        for (int x = 0; x < bm.width; x += colSkip) {
            QCScanLineForPatterns(bm, x, NO, allowTiny, openOuter, &patterns);
        }
    }

    if (patterns.count > 0) {
        qsort(patterns.items, (size_t)patterns.count, sizeof(QCConcentricPattern), QCComparePatternsForScan);
    }

    int cornerLimit = patterns.count;
    if (cornerLimit > 256) { cornerLimit = 256; }
    for (int i = 0; i < cornerLimit; i++) {
        QCPoint corners[4];
        BOOL ok = QCFindConcentricPatternCorners(bm, patterns.items[i].center, patterns.items[i].moduleSize, corners);
        if (ok) {
            memcpy(patterns.items[i].corners, corners, sizeof(corners));
        }
        patterns.items[i].hasCorners = ok;
    }

    *outPatterns = patterns.items;
    *outCount = patterns.count;
}

#pragma mark - 公开包装

/// QCFindFinderPatterns：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @return 返回结果数组；失败或为空时返回 nil。
NSArray<NSValue *> *QCFindFinderPatterns(QCBitMatrix *bm, BOOL tryHarder) {
    QCConcentricPattern *pats = NULL;
    int count = 0;
    QCFinderScanPatterns(bm, tryHarder, tryHarder, NO, &pats, &count);
    NSMutableArray<NSValue *> *arr = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    for (int i = 0; i < count; i++) {
        [arr addObject:[NSValue qc_valueWithConcentricPattern:pats[i]]];
    }
    free(pats);
    return arr;
}

#pragma clang diagnostic pop
