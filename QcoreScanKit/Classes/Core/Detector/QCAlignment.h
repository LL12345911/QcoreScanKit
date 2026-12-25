//
//  QCAlignment.h
//  QCore
//
//  对齐图案定位与定位图案边缘回归拟合内部声明（实现见 QCAlignment.m）。
//

#import "QCDetectorInternal.h"
#import "QCFinder.h"


/// 在 estimate 周围按螺旋/方形环搜索 5x5 对齐图案并细化亚像素中心（供 QCLocateAlignmentPattern 调用）。
/// @param bm 二值位矩阵，用于 1:1:1 核心结构校验。
/// @param gray 可选灰度图，用于亚像素细化；可为 NULL。
/// @param moduleSize 单个模块的估计尺寸（像素），需大于 0。
/// @param estimate 对齐图案的初始估计坐标（像素）。
/// @param searchRadius 搜索半径（像素），需大于 0。
/// @param outPoint 可选输出，找到时写入细化后的对齐图案中心坐标。
/// @return 找到可信对齐图案返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCLocateAlignmentPatternImpl(QCBitMatrix *bm, QCGrayImage * gray,
                                                    double moduleSize, QCPoint estimate,
                                                    double searchRadius, QCPoint *outPoint);


// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

#pragma mark - 最近基本方向

/// QCNearestCardinalDir：二维码检测相关计算。
/// @param d 待归类的方向向量。
/// @return 返回计算结果结构体。
static inline QCDirection QCNearestCardinalDir(QCPoint d) {
    if (fabs(d.x) >= fabs(d.y)) {
        return d.x >= 0 ? QCDirRight : QCDirLeft;
    }
    return d.y >= 0 ? QCDirDown : QCDirUp;
}

#pragma mark - 对齐图案 1D 校验

/// QCCheckAlignment1D：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param startX 起始扫描点 X 坐标。
/// @param startY 起始扫描点 Y 坐标。
/// @param dx 方向向量 X 分量。
/// @param dy 方向向量 Y 分量。
/// @param ms 模块尺寸（像素）。
/// @param outCenter 输出中心点指针。
/// @param outScore 输出匹配得分指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static inline BOOL QCCheckAlignment1D(QCBitMatrix *bm, int startX, int startY, int dx, int dy, double ms,
                               double *outCenter, double *outScore) {
    int w = bm.width, h = bm.height;
    if (startX < 0 || startY < 0 || startX >= w || startY >= h) { return NO; }
    const uint8_t *bits = bm.bits;
    if (bits[startY * w + startX] == 0) { return NO; }

    int maxHalf = (int)ceil(ms * 4.5);
    if (maxHalf < 5) { maxHalf = 5; }

    int bCenter = 0, wLeft = 0, wRight = 0, bLeft = 0, bRight = 0;
    int stride = dy * w + dx;

    // 向后走。
    int x = startX, y = startY;
    int idx = startY * w + startX;
    int steps = 0;
    while (x >= 0 && y >= 0 && x < w && y < h && bits[idx] != 0 && steps < maxHalf) {
        bCenter++;
        x -= dx; y -= dy; idx -= stride; steps++;
    }
    if (x < 0 || y < 0 || x >= w || y >= h || bCenter == 0) { return NO; }
    while (x >= 0 && y >= 0 && x < w && y < h && bits[idx] == 0 && steps < maxHalf) {
        wLeft++;
        x -= dx; y -= dy; idx -= stride; steps++;
    }
    if (x < 0 || y < 0 || x >= w || y >= h || wLeft == 0) { return NO; }
    while (x >= 0 && y >= 0 && x < w && y < h && bits[idx] != 0 && steps < maxHalf) {
        bLeft++;
        x -= dx; y -= dy; idx -= stride; steps++;
    }
    if (bLeft == 0) { return NO; }

    // 向前走。
    x = startX + dx;
    y = startY + dy;
    idx = y * w + x;
    steps = 0;
    while (x >= 0 && y >= 0 && x < w && y < h && bits[idx] != 0 && steps < maxHalf) {
        bCenter++;
        x += dx; y += dy; idx += stride; steps++;
    }
    if (x < 0 || y < 0 || x >= w || y >= h) { return NO; }
    while (x >= 0 && y >= 0 && x < w && y < h && bits[idx] == 0 && steps < maxHalf) {
        wRight++;
        x += dx; y += dy; idx += stride; steps++;
    }
    if (x < 0 || y < 0 || x >= w || y >= h || wRight == 0) { return NO; }
    while (x >= 0 && y >= 0 && x < w && y < h && bits[idx] != 0 && steps < maxHalf) {
        bRight++;
        x += dx; y += dy; idx += stride; steps++;
    }
    if (bRight == 0) { return NO; }

    double minW = fmax(0.5, ms * 0.35);
    double maxW = fmax(2.5, ms * 2.3);
    if ((double)bCenter < minW || (double)bCenter > maxW ||
        (double)wLeft < minW || (double)wLeft > maxW ||
        (double)wRight < minW || (double)wRight > maxW ||
        (double)bLeft < minW * 0.8 || (double)bRight < minW * 0.8) {
        return NO;
    }

    double coreTotal = (double)(wLeft + bCenter + wRight);
    double estMS = coreTotal / 3.0;
    if (fabs(estMS - ms) > ms * 0.75) { return NO; }

    double d0 = fabs((double)wLeft - estMS);
    double d1 = fabs((double)bCenter - estMS);
    double d2 = fabs((double)wRight - estMS);
    double errFrac = (d0 + d1 + d2) / (3.0 * estMS);
    if (errFrac > 0.65) { return NO; }

    double offset = (double)bRight + (double)wRight + (double)bCenter * 0.5;
    double centerCoord;
    if (dx != 0) {
        centerCoord = (double)x - (double)dx * offset;
    } else {
        centerCoord = (double)y - (double)dy * offset;
    }
    if (outCenter) { *outCenter = centerCoord; }
    if (outScore) { *outScore = 1.0 - errFrac; }
    return YES;
}

#pragma mark - 对齐图案中心细化

/// QCCenterOfAlignmentRing：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param gray 预提取的灰度图像。
/// @param center 中心点坐标。
/// @param ms 模块尺寸（像素）。
/// @param outPoint 输出点坐标指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static inline BOOL QCCenterOfAlignmentRing(QCBitMatrix *bm, QCGrayImage *gray, QCPoint center, double ms, QCPoint *outPoint) {
    const int numDirs = 8;
    double step = fmax(0.2, ms * 0.18);
    double maxDist = ms * 2.8;

    double sumX = 0, sumY = 0, wSum = 0;
    for (int i = 0; i < numDirs; i++) {
        double angle = (double)i * M_PI / (double)numDirs;
        double dx = cos(angle), dy = sin(angle);
        QCPoint pR1, pR2, pR3, nR1, nR2, nR3;
        BOOL okP = QCTraceConcentricRay(bm, center, dx, dy, step, maxDist, &pR1, &pR2, &pR3);
        BOOL okN = QCTraceConcentricRay(bm, center, -dx, -dy, step, maxDist, &nR1, &nR2, &nR3);
        if (okP && okN) {
            sumX += (pR1.x + nR1.x) * 0.5 * 2.0;
            sumY += (pR1.y + nR1.y) * 0.5 * 2.0;
            wSum += 2.0;
            if (pR2.x >= 0 && nR2.x >= 0) {
                sumX += (pR2.x + nR2.x) * 0.5;
                sumY += (pR2.y + nR2.y) * 0.5;
                wSum += 1.0;
            }
        }
    }
    if (wSum < 4.0) {
        *outPoint = center;
        return NO;
    }
    QCPoint refined = QCPointMake(sumX / wSum, sumY / wSum);

    // 提供灰度图时，在中心黑点内做亚像素质心细化。
    if (gray != nil && ms >= 2.0) {
        int rad = (int)fmax(1.0, floor(ms * 0.65));
        int cx = (int)round(refined.x);
        int cy = (int)round(refined.y);
        double maxVal = 0;
        for (int y = cy - rad - 1; y <= cy + rad + 1; y++) {
            for (int x = cx - rad - 1; x <= cx + rad + 1; x++) {
                double v = (double)[gray pixelAtX:x y:y];
                if (v > maxVal) { maxVal = v; }
            }
        }
        double gx = 0, gy = 0, gSum = 0;
        for (int y = cy - rad; y <= cy + rad; y++) {
            for (int x = cx - rad; x <= cx + rad; x++) {
                double w = maxVal - (double)[gray pixelAtX:x y:y];
                if (w > 0) {
                    gx += ((double)x + 0.5) * w;
                    gy += ((double)y + 0.5) * w;
                    gSum += w;
                }
            }
        }
        if (gSum > 0) {
            QCPoint gCenter = QCPointMake(gx / gSum, gy / gSum);
            if (QCDist(gCenter, refined) <= ms * 0.5) {
                refined = QCPointMidpoint(refined, gCenter);
            }
        }
    }
    *outPoint = refined;
    return YES;
}

#pragma mark - 对齐图案定位

typedef struct {
    QCBitMatrix *bm;
    QCGrayImage *gray;
    double moduleSize;
    QCPoint estimate;
    double searchRadius;
    double bestDistSq;
    double bestScore;
    QCPoint bestPt;
} QCAlignSearchCtx;

/// QCCheckAlignmentCandidate：二维码检测相关计算。
/// @param ctx 对齐图案搜索上下文。
/// @param x 横坐标。
/// @param y 纵坐标。
static inline void QCCheckAlignmentCandidate(QCAlignSearchCtx *ctx, int x, int y) {
    QCBitMatrix *bm = ctx->bm;
    int bmW = bm.width, bmH = bm.height;
    const uint8_t *bmBits = bm.bits;
    if (x < 0 || y < 0 || x >= bmW || y >= bmH || bmBits[y * bmW + x] == 0) { return; }
    double dx = (double)x - ctx->estimate.x;
    double dy = (double)y - ctx->estimate.y;
    if (dx * dx + dy * dy > ctx->searchRadius * ctx->searchRadius) { return; }
    double hCenter = 0, hScore = 0;
    if (!QCCheckAlignment1D(bm, x, y, 1, 0, ctx->moduleSize, &hCenter, &hScore)) { return; }
    double vCenter = 0, vScore = 0;
    if (!QCCheckAlignment1D(bm, (int)round(hCenter), y, 0, 1, ctx->moduleSize, &vCenter, &vScore)) { return; }
    if ((int)round(vCenter) != y) {
        double hc2 = 0, hs2 = 0;
        if (QCCheckAlignment1D(bm, (int)round(hCenter), (int)round(vCenter), 1, 0, ctx->moduleSize, &hc2, &hs2)) {
            hCenter = hc2;
            hScore = hs2;
        }
    }

    QCPoint cand = QCPointMake(hCenter, vCenter);
    QCPoint refined;
    if (QCCenterOfAlignmentRing(bm, ctx->gray, cand, ctx->moduleSize, &refined)) {
        if (QCDist(refined, cand) <= ctx->moduleSize * 1.0) {
            cand = refined;
        }
    }
    if (QCDist(cand, ctx->estimate) > ctx->searchRadius + ctx->moduleSize) { return; }

    double score = (hScore + vScore) * 0.5;
    double dSq = QCDistSq(cand, ctx->estimate);
    if (score > ctx->bestScore + 0.15 || (fabs(score - ctx->bestScore) <= 0.15 && dSq < ctx->bestDistSq)) {
        ctx->bestScore = score;
        ctx->bestDistSq = dSq;
        ctx->bestPt = cand;
    }
}

/// QCLocateAlignmentPatternImpl：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param gray 预提取的灰度图像。
/// @param moduleSize 模块尺寸（像素）。
/// @param estimate 对齐图案估计中心点。
/// @param searchRadius 搜索半径（像素）。
/// @param outPoint 输出点坐标指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCLocateAlignmentPatternImpl(QCBitMatrix *bm, QCGrayImage *gray, double moduleSize,
                                  QCPoint estimate, double searchRadius, QCPoint *outPoint) {
    if (bm == nil || moduleSize <= 0 || searchRadius <= 0) { return NO; }

    QCAlignSearchCtx ctx;
    ctx.bm = bm;
    ctx.gray = gray;
    ctx.moduleSize = moduleSize;
    ctx.estimate = estimate;
    ctx.searchRadius = searchRadius;
    ctx.bestDistSq = DBL_MAX;
    ctx.bestScore = -1.0;
    ctx.bestPt = QCPointZero();

    int cx = (int)round(estimate.x);
    int cy = (int)round(estimate.y);
    int maxR = (int)ceil(searchRadius);
    if (maxR < 2) { maxR = 2; }

    int step = 1;
    if (maxR > 24 && moduleSize > 4.0) {
        step = (int)fmax(2.0, floor(moduleSize * 0.35));
    }

    QCCheckAlignmentCandidate(&ctx, cx, cy);
    if (ctx.bestScore >= 0.75) {
        if (outPoint) { *outPoint = ctx.bestPt; }
        return YES;
    }

    for (int r = step; r <= maxR; r += step) {
        for (int dx = -r; dx <= r; dx += step) {
            QCCheckAlignmentCandidate(&ctx, cx + dx, cy - r);
            QCCheckAlignmentCandidate(&ctx, cx + dx, cy + r);
        }
        for (int dy = -r + step; dy <= r - step; dy += step) {
            QCCheckAlignmentCandidate(&ctx, cx - r, cy + dy);
            QCCheckAlignmentCandidate(&ctx, cx + r, cy + dy);
        }
        if (ctx.bestScore > 0) {
            if (outPoint) { *outPoint = ctx.bestPt; }
            return YES;
        }
    }
    return NO;
}

/// QCLocateAlignmentPattern：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param gray 预提取的灰度图像。
/// @param moduleSize 模块尺寸（像素）。
/// @param estimate 对齐图案估计中心点。
/// @param searchRadius 搜索半径（像素）。
/// @param outPoint 输出点坐标指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCLocateAlignmentPattern(QCBitMatrix *bm, QCGrayImage *gray, double moduleSize, QCPoint estimate,
                              double searchRadius, QCPoint *outPoint) {
    return QCLocateAlignmentPatternImpl(bm, gray, moduleSize, estimate, searchRadius, outPoint);
}

#pragma mark - 定位图案边缘追踪

/// QCTraceLine：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param p 输入点。
/// @param target 目标对象。
/// @param edge 边缘编号（用于决定追踪方向）。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCRegressionLine *QCTraceLine(QCBitMatrix *bm, QCPoint p, QCPoint target, int edge) {
    QCRegressionLine *line = [[QCRegressionLine alloc] init];
    if (bm == nil || edge == 0) { return line; }

    QCPoint dirVec = QCPointSub(target, p);
    if (QCPointLenSq(dirVec) < 1.0) { return line; }
    QCPoint dir = QCPointNormalize(dirVec);

    QCPoint perp;
    int edgeNum = edge;
    if (edge > 0) {
        perp = QCPointMake(dir.y, -dir.x);
    } else {
        perp = QCPointMake(-dir.y, dir.x);
        edgeNum = -edge;
    }

    int maxWalk = (int)fmin((double)(bm.width + bm.height), fmax(30.0, QCPointLen(dirVec) * 0.5));
    QCCursorF ray = QCCursorFMake(bm, p.x, p.y, perp.x, perp.y);
    int steps = QCCursorFStepToEdge(&ray, edgeNum, maxWalk, YES);
    if (steps == 0) { return line; }

    QCDirection cardDir = QCNearestCardinalDir(dir);
    int cdx = 0, cdy = 0;
    QCDirectionDelta(cardDir, &cdx, &cdy);
    // 确定 CursorI 的哪一侧朝 perp 外侧：EdgeAtLeft 检查 (DY, -DX)，EdgeAtRight 检查 (-DY, DX)。
    int sideDir = 1;
    if ((double)cdy * perp.x + (double)(-cdx) * perp.y > 0) {
        sideDir = -1;
    }

    int startX = (int)floor(ray.x);
    int startY = (int)floor(ray.y);
    if (![bm isInX:startX y:startY]) { return line; }

    int maxEdgeSteps = (int)fmin((double)(bm.width + bm.height), fmax(16.0, (double)steps * 2.8));
    QCPoint offsetToBoundary = QCPointMul(perp, 0.5);

    // 沿 dir 正向追踪。
    QCCursorI fwd = QCCursorIMake(bm, startX, startY, cardDir);
    QCPointI fwdP = { fwd.x, fwd.y };
    [line addPoint:QCPointAdd(QCPointCentered(fwdP), offsetToBoundary)];
    for (int i = 0; i < maxEdgeSteps; i++) {
        if (!QCCursorIStepAlongEdge(&fwd, sideDir, YES)) { break; }
        if ((double)fwd.dx * dir.x + (double)fwd.dy * dir.y < 0.25) { break; }
        QCPointI fp = { fwd.x, fwd.y };
        [line addPoint:QCPointAdd(QCPointCentered(fp), offsetToBoundary)];
    }

    // 从起始边缘像素沿 -dir 反向追踪，覆盖完整 7x7 定位边缘。
    QCCursorI bwd = QCCursorIMake(bm, startX, startY, QCDirectionTurnBack(cardDir));
    int bwdSide = -sideDir;
    for (int i = 0; i < maxEdgeSteps; i++) {
        if (!QCCursorIStepAlongEdge(&bwd, bwdSide, YES)) { break; }
        if ((double)bwd.dx * (-dir.x) + (double)bwd.dy * (-dir.y) < 0.25) { break; }
        QCPointI bp = { bwd.x, bwd.y };
        [line addPoint:QCPointAdd(QCPointCentered(bp), offsetToBoundary)];
    }

    [line setDirectionInward:QCPointNeg(perp)];
    [line evaluateWithMaxDistance:1.5 trim:YES];
    return line;
}

/// QCTraceFinderEdge：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param center 中心点坐标。
/// @param tangentDir 边缘切线方向向量。
/// @param normalDir 边缘法线方向向量。
/// @param ms 模块尺寸（像素）。
/// @param edgeNum 边缘编号。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCRegressionLine *QCTraceFinderEdge(QCBitMatrix *bm, QCPoint center, QCPoint tangentDir, QCPoint normalDir,
                                    double ms, int edgeNum) {
    QCRegressionLine *line = [[QCRegressionLine alloc] init];
    if (bm == nil || ms <= 0 || edgeNum <= 0) { return line; }
    QCPoint tDir = QCPointNormalize(tangentDir);
    QCPoint nDir = QCPointNormalize(normalDir);
    if ((tDir.x == 0 && tDir.y == 0) || (nDir.x == 0 && nDir.y == 0)) { return line; }

    double step = 0.25;
    double maxDist = fmax(8.0, ms * 6.0);
    const int numStations = 9;
    for (int i = 0; i < numStations; i++) {
        double frac = -1.3 + 2.6 * (double)i / (double)(numStations - 1);
        QCPoint origin = QCPointAdd(center, QCPointMul(tDir, frac * ms));
        int ox = (int)floor(origin.x);
        int oy = (int)floor(origin.y);
        if (![bm isInX:ox y:oy] || ![bm getX:ox y:oy]) { continue; }
        BOOL prevBlack = YES;
        int transitions = 0;
        for (double d = step; d <= maxDist; d += step) {
            double px = origin.x + nDir.x * d;
            double py = origin.y + nDir.y * d;
            int ix = (int)floor(px);
            int iy = (int)floor(py);
            if (![bm isInX:ix y:iy]) { break; }
            BOOL curBlack = [bm getX:ix y:iy];
            if (curBlack != prevBlack) {
                transitions++;
                if (transitions == edgeNum) {
                    // 半步中点，提升亚像素边缘精度。
                    QCPoint edgePt = QCPointMake(px - nDir.x * (step * 0.5),
                                                 py - nDir.y * (step * 0.5));
                    [line addPoint:edgePt];
                    break;
                }
                prevBlack = curBlack;
            }
        }
    }

    if (line.count >= 3) {
        [line setDirectionInward:QCPointNeg(nDir)];
        [line evaluateWithMaxDistance:fmax(1.0, ms * 0.5) trim:YES];
    }
    return line;
}
