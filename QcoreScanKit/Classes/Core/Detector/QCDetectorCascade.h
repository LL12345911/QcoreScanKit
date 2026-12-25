//
//  QCDetectorCascade.h
//  QCore
//
//  detector 多级级联：快速路径、降采样/二值化波前、放大与 ROI/TPS 救援、多码剥离与去重。
//

#import "QCDetectorSupport.h"
#import "QCFinder.h"
#import "QCGroup.h"
#import "QCAlignment.h"
#import <stdatomic.h>

// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

#pragma mark - 级联状态与包装

/// QCCascadeDone：二维码检测相关计算。
/// @param st 级联处理状态。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static BOOL QCCascadeDone(QCCascadeState *st) {
    if (!st->opts.multi && QCHasDecoded(st->results)) { return YES; }
    if (st->opts.maxResults > 0 && QCCountDecoded(st->results) >= st->opts.maxResults) { return YES; }
    return NO;
}

/// QCHasOppositePolarityCandidate：多码模式正向码提前结束时，快速检查反色图中是否还有
/// 位于已解码码区之外的定位图案候选；仅用于决定是否继续进入 Pass 2 反色/恢复任务，
/// 避免单张正常码场景因强制跑完全部恢复任务而明显变慢。
/// @param gray 原始灰度图。
/// @param decoded 已解码结果集合。
/// @return YES 表示反色图存在至少 3 个未归属定位图案候选。
static BOOL QCHasOppositePolarityCandidate(QCGrayImage *gray, NSArray<QCDetectorResult *> *decoded) {
    if (gray == nil || QCDetectorTimedOut()) { return NO; }
    QCGrayImage *invGray = [gray invertedImage];
    QCBitMatrix *bmInv = QCHybridBinarizer(invGray, 16);
    int pc = 0;
    QCConcentricPattern *pats = QCFindPatterns(bmInv, NO, NO, &pc);
    int outside = 0;
    if (pats != NULL) {
        for (int i = 0; i < pc; i++) {
            if (!QCPointInsideAnyDecoded(pats[i].center, decoded)) { outside++; }
        }
    }
    free(pats);
    return outside >= 3;
}

/// QCShouldContinueMultiAfterResidual：多码无结果数上限时，判断是否因可能存在反色/低对比度码
/// 而继续执行后续恢复任务。
/// @param gray 原始灰度图。
/// @param st 当前级联状态。
/// @param rem 当前正向定位图案剩余数。
/// @return YES 表示应继续，NO 表示允许按原逻辑提前返回。
static BOOL QCShouldContinueMultiAfterResidual(QCGrayImage *gray, QCCascadeState *st, int rem) {
    if (!(st->opts.multi && st->opts.maxResults <= 0)) { return NO; }
    if (rem > 1 || QCCountDecoded(st->results) < 1) { return NO; }
    return QCHasOppositePolarityCandidate(gray, st->results);
}

/// QCRecordDecoded：二维码检测相关计算。
/// @param st 级联处理状态。
/// @param dec 解码结果。
static void QCRecordDecoded(QCCascadeState *st, NSArray<QCDetectorResult *> *dec) {
    for (QCDetectorResult *r in dec) {
        if (!r.decoded || r.version < 1) { continue; }
        double dim = (double)(17 + 4 * r.version);
        QCQuad q = r.quad;
        double perim = QCDist(q.p[0], q.p[1]) + QCDist(q.p[1], q.p[2]) +
                       QCDist(q.p[2], q.p[3]) + QCDist(q.p[3], q.p[0]);
        double ms = (perim * 0.25) / dim;
        if (ms > 0 && ms < st->decodedMinMS) {
            st->decodedMinMS = ms;
        }
    }
}

/// processBitMatrixWithAbortDetail 封装：先找定位图案再处理。
/// @param st 级联处理状态。
/// @param g 灰度图像。
/// @param bm 二值位矩阵。
/// @param ii 积分图像。
/// @param scaleX 水平缩放比例。
/// @param scaleY 垂直缩放比例。
/// @param padOffset 白边填充偏移量。
/// @param existing 已存在的检测结果数组。
/// @param allowRelaxed 是否允许使用放宽条件候选。
/// @param allowTier4 是否允许启用第 4 级兜底采样。
/// @param tryHarderScan 是否启用更强力扫描模式。
/// @param allowTiny 是否允许极小的定位图案。
/// @param abort 取消标志指针。
/// @param parallelSets 并行候选图案集数组。
/// @param openOuter 是否放宽外缘检测条件。
/// @return 返回计算结果结构体。
static QCTaskOut QCProcessBitMatrixWithAbortDetailEx(QCCascadeState *st, QCGrayImage *g, QCBitMatrix *bm,
                                                     QCIntegralImage *ii, double scaleX, double scaleY,
                                                     double padOffset, NSArray<QCDetectorResult *> *existing,
                                                     BOOL allowRelaxed, BOOL allowTier4,
                                                     BOOL tryHarderScan, BOOL allowTiny, BOOL openOuter,
                                                     _Atomic BOOL *abort, BOOL parallelSets) {
    QCTaskOut o = QCTaskOutEmpty();
    if (QCDetectorShouldAbort(abort)) { return o; }
    int pc = 0;
    QCConcentricPattern *pats = QCFindPatternsEx(bm, tryHarderScan, allowTiny, openOuter, &pc);
    NSArray *dec = nil, *un = nil;
    int rem = 0, total = 0, remCount = 0;
    double minMS = 0, maxMS = 0;
    QCPoint *remOrig = NULL;
    QCProcessPatternsOnBitMatrixDetailed(g, bm, ii, pats, pc, scaleX, scaleY, padOffset, st->opts, existing,
                                         allowRelaxed, allowTier4, abort, parallelSets, &st->foldBudget,
                                         &dec, &un, &rem, &total, &minMS, &maxMS, &remOrig, &remCount);
    free(pats);
    o.decoded = dec;
    o.unreadable = un;
    o.rem = rem;
    o.patCount = total;
    o.minMS = minMS;
    o.maxMS = maxMS;
    o.remOrig = remOrig;
    o.remCount = remCount;
    return o;
}

/// QCProcessBitMatrixWithAbortDetail：常规定位扫描入口（不启用开放外圈）。
/// @param st 级联处理状态。
/// @param g 灰度图像。
/// @param bm 二值位矩阵。
/// @param ii 积分图像。
/// @param scaleX 水平缩放比例。
/// @param scaleY 垂直缩放比例。
/// @param padOffset 白边填充偏移量。
/// @param existing 已存在的检测结果数组。
/// @param allowRelaxed 是否允许使用放宽条件候选。
/// @param allowTier4 是否允许启用第 4 级兜底采样。
/// @param tryHarderScan 是否启用更强力扫描模式。
/// @param allowTiny 是否允许极小的定位图案。
/// @param abort 取消标志指针。
/// @param parallelSets 并行候选图案集数组。
/// @return 返回计算结果结构体。
static QCTaskOut QCProcessBitMatrixWithAbortDetail(QCCascadeState *st, QCGrayImage *g, QCBitMatrix *bm,
                                                   QCIntegralImage *ii, double scaleX, double scaleY,
                                                   double padOffset, NSArray<QCDetectorResult *> *existing,
                                                   BOOL allowRelaxed, BOOL allowTier4,
                                                   BOOL tryHarderScan, BOOL allowTiny,
                                                   _Atomic BOOL *abort, BOOL parallelSets) {
    return QCProcessBitMatrixWithAbortDetailEx(st, g, bm, ii, scaleX, scaleY, padOffset, existing,
                                               allowRelaxed, allowTier4, tryHarderScan, allowTiny, NO,
                                               abort, parallelSets);
}

/// QCTryPass：二维码检测相关计算。
/// @param st 级联处理状态。
/// @param g 灰度图像。
/// @param ii 积分图像。
/// @param bm 二值位矩阵。
/// @param sx 水平缩放比例。
/// @param sy 垂直缩放比例。
/// @param padOffset 白边填充偏移量。
/// @param allowRelaxed 是否允许使用放宽条件候选。
/// @param allowTier4 是否允许启用第 4 级兜底采样。
/// @param tryHarderScan 是否启用更强力扫描模式。
/// @return 返回计算结果。
static int QCTryPass(QCCascadeState *st, QCGrayImage *g, QCIntegralImage *ii, QCBitMatrix *bm,
                     double sx, double sy, double padOffset,
                     BOOL allowRelaxed, BOOL allowTier4, BOOL tryHarderScan) {
    if (bm == nil || QCCascadeDone(st)) { return 0; }
    BOOL allowTiny = tryHarderScan && sx >= 0.99;
    int pc = 0;
    QCConcentricPattern *pats = QCFindPatterns(bm, tryHarderScan, allowTiny, &pc);
    NSArray *dec = nil, *un = nil;
    int rem = 0, total = 0, remCount = 0;
    double minMS = 0, maxMS = 0;
    QCPoint *remOrig = NULL;
    QCProcessPatternsOnBitMatrixDetailed(g, bm, ii, pats, pc, sx, sy, padOffset, st->opts, st->results,
                                         allowRelaxed, allowTier4, NULL, YES, &st->foldBudget,
                                         &dec, &un, &rem, &total, &minMS, &maxMS, &remOrig, &remCount);
    free(pats);
    free(remOrig);
    if (total > st->maxPatFound) { st->maxPatFound = total; }
    if (minMS > 0 && minMS < st->minMSFound) { st->minMSFound = minMS; }
    if (maxMS > st->maxMSFound) { st->maxMSFound = maxMS; }
    QCRecordDecoded(st, dec);
    QCMergeResults(st->results, dec, st->opts);
    [st->unreadable addObjectsFromArray:un];
    return rem;
}

/// QCPadWhiteBorder：二维码检测相关计算。
/// @param g 灰度图像。
/// @param pad 四周填充白边像素数。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCGrayImage *QCPadWhiteBorder(QCGrayImage *g, int pad) {
    int nw = g.width + 2 * pad;
    int nh = g.height + 2 * pad;
    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:nw height:nh];
    uint8_t *dst = out.mutablePix;
    if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    memset(dst, 255, (size_t)(nw * nh));
    for (int y = 0; y < g.height; y++) {
        memcpy(dst + (size_t)((y + pad) * nw + pad),
               g.pix + (size_t)(y * g.width),
               (size_t)g.width);
    }
    return out;
}

/// 将 ROI 坐标系中的检测结果四角映射回原图坐标。
/// @param r 原始检测结果。
/// @param scale ROI 上采样倍率。
/// @param originX ROI 在原图中的左边界（未缩放像素）。
/// @param originY ROI 在原图中的上边界（未缩放像素）。
/// @param padOffset 原图 padding 偏移（纯条码模式使用）。
/// @return 返回重映射后的结果对象。
static QCDetectorResult *QCRemapROIResult(QCDetectorResult *r, double scale, double originX, double originY, double padOffset) {
    QCQuad q = r.quad;
    // 零初始化避免部分编译器在循环赋值后仍报 -Wconditional-uninitialized。
    QCQuad out = {0};
    for (int i = 0; i < 4; i++) {
        double x = q.p[i].x / scale + originX - padOffset;
        double y = q.p[i].y / scale + originY - padOffset;
        out.p[i] = QCPointMake(x, y);
    }
    return [[QCDetectorResult alloc] initWithText:r.text
                                         rawBytes:r.rawBytes
                                             quad:out
                                          version:r.version
                                          ecLevel:r.ecLevel
                                      orientation:QCQuadOrientationDeg(out)
                                          decoded:r.decoded];
}

/// 对指定 ROI 进行裁剪、白边补齐、放大和检测，将成功结果重映射回原图并合并。
/// @param st 级联状态。
/// @param gray 原灰度图（可能是已 pad 的图像）。
/// @param x0 ROI 左边界。
/// @param y0 ROI 上边界。
/// @param x1 ROI 右边界（不含）。
/// @param y1 ROI 下边界（不含）。
/// @param scale 放大倍率。
/// @param padOrig 裁剪后四周补白像素数（原图尺度）。
/// @param padOffset 原图 padding 偏移。
/// @param deep 是否启用 Deep 额外二值化候选。
/// @return 找到并合并了解码结果返回 YES。
static BOOL QCDecodeROIRegion(QCCascadeState *st, QCGrayImage *gray,
                              int x0, int y0, int x1, int y1, double scale, int padOrig,
                              double padOffset, BOOL deep) {
    if (x0 < 0) { x0 = 0; }
    if (y0 < 0) { y0 = 0; }
    if (x1 > gray.width) { x1 = gray.width; }
    if (y1 > gray.height) { y1 = gray.height; }
    if (x1 - x0 < 12 || y1 - y0 < 12) { return NO; }
    if (QCDetectorTimedOut()) { return NO; }
    QCGrayImage *crop = [gray cropX0:x0 y0:y0 x1:x1 y1:y1];
    if (crop == nil || crop.width <= 0 || crop.height <= 0) { return NO; }
    QCGrayImage *padded = padOrig > 0 ? QCPadWhiteBorder(crop, padOrig) : crop;
    QCGrayImage *up = QCUpscaleBicubic(padded, scale);
    if (up == nil || up.width <= 0 || up.height <= 0) { return NO; }
    QCGrayImage *sharp = QCUnsharpMask(up, deep ? 1.4 : 1.2);
    QCIntegralImage *integ = [[QCIntegralImage alloc] initWithGrayImage:sharp];
    QCDetectorOptions roiOpts = st->opts;
    QCCascadeState tmp;
    tmp.opts = roiOpts;
    tmp.results = [NSMutableArray array];
    tmp.unreadable = [NSMutableArray array];
    tmp.maxPatFound = 0;
    tmp.minMSFound = 1e9;
    tmp.maxMSFound = 0;
    tmp.decodedMinMS = 1e9;
    atomic_init(&tmp.foldBudget, 2);

    QCBitMatrix *bm = QCHybridBinarizer(sharp, 10);
    // 先用不带穷举扫描的快速路径，成功时避免 ROI 内大量候选带来的耗时。
    QCTryPass(&tmp, sharp, integ, bm, 1.0, 1.0, 0.0, YES, NO, NO);
    if (!QCHasDecoded(tmp.results) && !QCCascadeDone(&tmp) && !QCDetectorTimedOut()) {
        // 放大后的 ROI 模块尺寸较大，补充常规窗口 Hybrid 阈值，修复部分极小码在
        // 小窗口阈值下定位图案被抹平的问题。
        QCBitMatrix *bm24 = QCHybridBinarizer(sharp, 24);
        QCTryPass(&tmp, sharp, integ, bm24, 1.0, 1.0, 0.0, YES, NO, NO);
        if (!QCHasDecoded(tmp.results) && !QCCascadeDone(&tmp) && !QCDetectorTimedOut()) {
            QCTryPass(&tmp, sharp, integ, bm, 1.0, 1.0, 0.0, YES, NO, YES);
        }
    }
    if (!QCHasDecoded(tmp.results) && deep && !QCCascadeDone(&tmp) && !QCDetectorTimedOut()) {
        int roiWin = QCClampInt((sharp.width < sharp.height ? sharp.width : sharp.height) / 8, 21, 91) | 1;
        QCBitMatrix *bm2 = QCAdaptiveMeanBinarizer(sharp, integ, roiWin, 0.04);
        QCTryPass(&tmp, sharp, integ, bm2, 1.0, 1.0, 0.0, YES, NO, YES);
    }
    BOOL added = NO;
    double originX = (double)(x0 - padOrig);
    double originY = (double)(y0 - padOrig);
    for (QCDetectorResult *r in tmp.results) {
        if (!r.decoded) { continue; }
        QCDetectorResult *mapped = QCRemapROIResult(r, scale, originX, originY, padOffset);
        QCMergeResults(st->results, @[ mapped ], st->opts);
        QCRecordDecoded(st, @[ mapped ]);
        added = YES;
    }
    return added;
}

/// 从给定定位图案生成候选 ROI 并尝试放大解码；适用于远距离小码与单码模式。
/// @param st 级联状态。
/// @param gray 原灰度图。
/// @param bm 原图二值位矩阵。
/// @param padOffset 原图 padding 偏移。
/// @param maxRegions 最多尝试的 ROI 数。
/// @param deep 是否启用 Deep 候选。
/// @return 有任何 ROI 解码成功返回 YES。
static BOOL QCTryPatternROIRescue(QCCascadeState *st, QCGrayImage *gray, QCBitMatrix *bm,
                                  double padOffset, int maxRegions, BOOL deep) {
    if (bm == nil || QCCascadeDone(st)) { return NO; }
    int pc = 0;
    QCConcentricPattern *pats = QCFindPatterns(bm, YES, YES, &pc);
    if (pc < 3) { free(pats); return NO; }
    int nSets = 0;
    QCFinderPatternSet *sets = QCGroupGenerateSets(pats, pc, 12, NO, &nSets);
    if (sets == NULL || nSets == 0) {
        free(sets);
        sets = QCGroupGenerateSets(pats, pc, 12, YES, &nSets);
    }
    if ((sets == NULL || nSets == 0)) {
        free(sets);
        int synthN = 0;
        sets = QCGroupSynthesizeSets(bm, pats, pc, &synthN);
        nSets = synthN;
    }
    free(pats);
    if (sets == NULL || nSets <= 0) { free(sets); return NO; }

    BOOL added = NO;
    int tried = 0;
    for (int i = 0; i < nSets && tried < maxRegions; i++) {
        if (QCDetectorTimedOut()) { break; }
        QCFinderPatternSet set = sets[i];
        double avgMS = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;
        if (avgMS <= 0.0) { continue; }
        QCQuad q = QCEstimateFinderSetQuad(set);
        double minX = q.p[0].x, maxX = q.p[0].x, minY = q.p[0].y, maxY = q.p[0].y;
        for (int k = 1; k < 4; k++) {
            minX = fmin(minX, q.p[k].x); maxX = fmax(maxX, q.p[k].x);
            minY = fmin(minY, q.p[k].y); maxY = fmax(maxY, q.p[k].y);
        }
        double span = fmax(maxX - minX, maxY - minY);
        if (span < 12.0 || span > 1600.0) { continue; }
        double margin = fmax(6.0, span * 0.28);
        int x0 = (int)floor(minX - margin), y0 = (int)floor(minY - margin);
        int x1 = (int)ceil(maxX + margin), y1 = (int)ceil(maxY + margin);
        int rw = x1 - x0, rh = y1 - y0;
        if (rw < 12 || rh < 12) { continue; }
        // 目标模块尺寸约 4px；同时限制放大后的 ROI 最大边长，避免大图耗时失控。
        int wantScale = (int)ceil(4.0 / (avgMS > 0.5 ? avgMS : 0.5));
        if (wantScale < 2) { wantScale = 2; }
        if (wantScale > (deep ? 4 : 3)) { wantScale = deep ? 4 : 3; }
        int maxSide = rw > rh ? rw : rh;
        if (maxSide * wantScale > 2600) {
            wantScale = 2600 / maxSide;
            if (wantScale < 2) { continue; }
        }
        int padOrig = (int)fmax(4.0, fmin(24.0, floor(avgMS * 1.5)));
        tried++;
        if (QCDecodeROIRegion(st, gray, x0, y0, x1, y1, (double)wantScale, padOrig, padOffset, deep)) {
            added = YES;
            if (!st->opts.multi || (st->opts.maxResults > 0 && QCCountDecoded(st->results) >= st->opts.maxResults)) {
                break;
            }
        }
    }
    free(sets);
    return added;
}

/// 大图分块放大兜底：定位图案在 1x 未检出时，将大图拆为 2x2 重叠块并 2x 放大检索。
/// @param st 级联状态。
/// @param gray 原灰度图。
/// @param padOffset 原图 padding 偏移。
/// @return 找到并合并了解码结果返回 YES。
static BOOL QCTryTiledUpscaleRescue(QCCascadeState *st, QCGrayImage *gray, double padOffset) {
    int w = gray.width, h = gray.height;
    if (w < 600 || h < 600) { return NO; }
    int overlapX = w / 5, overlapY = h / 5;
    int halfW = (w + 1) / 2, halfH = (h + 1) / 2;
    int xs[2] = { 0, halfW - overlapX / 2 };
    int xe[2] = { halfW + overlapX / 2, w };
    int ys[2] = { 0, halfH - overlapY / 2 };
    int ye[2] = { halfH + overlapY / 2, h };
    BOOL added = NO;
    for (int ty = 0; ty < 2; ty++) {
        for (int tx = 0; tx < 2; tx++) {
            if (QCCascadeDone(st) || QCDetectorTimedOut()) { return added; }
            int x0 = xs[tx], y0 = ys[ty], x1 = xe[tx], y1 = ye[ty];
            if (x1 - x0 < 16 || y1 - y0 < 16) { continue; }
            int maxSide = (x1 - x0) > (y1 - y0) ? (x1 - x0) : (y1 - y0);
            if (maxSide * 2 > 2800) { continue; }
            if (QCDecodeROIRegion(st, gray, x0, y0, x1, y1, 2.0, 8, padOffset, YES)) {
                added = YES;
            }
        }
    }
    return added;
}


/// 远距离极小码显著性放大兜底：按 48x48 分块统计水平/垂直强边缘密度，选取最可能
/// 包含二维码的若干块，裁出 240x240 邻域并 4 倍放大后解码。仅在单码模式、
/// Pass 1 未解出且定位图案很少时使用，避免大图整图放大带来的高耗时。
/// @param st 级联状态。
/// @param gray 原灰度图。
/// @param padOffset 原图 padding 偏移。
/// @param deep 是否 Deep 档（允许更多候选与自适应阈值）。
/// @return 解出并合并结果返回 YES。
static BOOL QCTrySaliencyUpscaleRescue(QCCascadeState *st, QCGrayImage *gray, double padOffset, BOOL deep) {
    if (gray == nil || QCCascadeDone(st) || gray.pix == NULL) { return NO; }
    int w = gray.width, h = gray.height;
    if (w < 800 || h < 400) { return NO; }
    const int BS = 48;
    int bw = w / BS, bh = h / BS;
    if (bw < 4 || bh < 4) { return NO; }
    int nBlocks = bw * bh;
    int *scores = (int *)calloc((size_t)nBlocks, sizeof(int));
    if (!scores) { return NO; }
    const uint8_t *pix = gray.pix;
    for (int by = 0; by < bh; by++) {
        for (int bx = 0; bx < bw; bx++) {
            int x0 = bx * BS, y0 = by * BS;
            int sc = 0;
            for (int y = y0; y < y0 + BS; y += 2) {
                for (int x = x0; x < x0 + BS; x += 2) {
                    int p = pix[(size_t)y * (size_t)w + x];
                    if (x >= 2 && abs(p - (int)pix[(size_t)y * (size_t)w + (x - 2)]) > 32) { sc++; }
                    if (y >= 2 && abs(p - (int)pix[(size_t)(y - 2) * (size_t)w + x]) > 32) { sc++; }
                }
            }
            scores[by * bw + bx] = sc;
        }
    }
    int maxK = deep ? 4 : 2;
    int cxList[4], cyList[4], nCand = 0;
    for (int k = 0; k < maxK && nCand < maxK; k++) {
        int bestIdx = -1, bestScore = 0;
        for (int i = 0; i < nBlocks; i++) {
            if (scores[i] > bestScore) { bestScore = scores[i]; bestIdx = i; }
        }
        if (bestIdx < 0 || bestScore < 24) { break; }
        int bx = bestIdx % bw, by = bestIdx / bw;
        int cx = bx * BS + BS / 2, cy = by * BS + BS / 2;
        scores[bestIdx] = 0;
        // 抑制与已有候选过近的块，避免重复尝试同一区域。
        for (int j = 0; j < nBlocks; j++) {
            int jx = j % bw, jy = j / bw;
            int dx = (jx * BS + BS / 2) - cx, dy = (jy * BS + BS / 2) - cy;
            if (dx * dx + dy * dy < 96 * 96) { scores[j] = 0; }
        }
        BOOL dup = NO;
        for (int c = 0; c < nCand; c++) {
            int dx = cxList[c] - cx, dy = cyList[c] - cy;
            if (dx * dx + dy * dy < 64 * 64) { dup = YES; break; }
        }
        if (dup) { continue; }
        cxList[nCand] = cx;
        cyList[nCand] = cy;
        nCand++;
    }
    free(scores);
    if (nCand == 0) { return NO; }

    QCCascadeState tmp;
    tmp.opts = st->opts;
    tmp.results = [NSMutableArray array];
    tmp.unreadable = [NSMutableArray array];
    tmp.maxPatFound = 0;
    tmp.minMSFound = 1e9;
    tmp.maxMSFound = 0.0;
    tmp.decodedMinMS = 1e9;
    atomic_init(&tmp.foldBudget, 2);

    const int half = 120;
    BOOL added = NO;
    for (int i = 0; i < nCand; i++) {
        if (QCCascadeDone(st) || QCDetectorTimedOut()) { break; }
        int x0 = cxList[i] - half, y0 = cyList[i] - half;
        int x1 = cxList[i] + half, y1 = cyList[i] + half;
        if (x0 < 0) { x0 = 0; }
        if (y0 < 0) { y0 = 0; }
        if (x1 > w) { x1 = w; }
        if (y1 > h) { y1 = h; }
        if (x1 - x0 < 48 || y1 - y0 < 48) { continue; }
        BOOL okRoi = QCDecodeROIRegion(&tmp, gray, x0, y0, x1, y1, 4.0, 8, padOffset, deep);
        if (okRoi) {
            added = YES;
            if (!st->opts.multi || (st->opts.maxResults > 0 && QCCountDecoded(tmp.results) >= st->opts.maxResults)) {
                break;
            }
        }
    }
    if (!added) { return NO; }
    NSMutableArray<QCDetectorResult *> *dec = [NSMutableArray array];
    for (QCDetectorResult *r in tmp.results) {
        if (r.decoded) { [dec addObject:r]; }
    }
    QCMergeResults(st->results, dec, st->opts);
    QCRecordDecoded(st, dec);
    return YES;
}

#pragma mark - 级联主流程

/// QCRunCascade：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param padOffset 白边填充偏移量。
/// @return 返回结果数组；失败或为空时返回 nil。
NSArray<QCDetectorResult *> *QCRunCascade(QCGrayImage *gray, QCDetectorOptions opts, double padOffset) {
    int w = gray.width, h = gray.height;
    QCIntegralImage *integ = [[QCIntegralImage alloc] initWithGrayImage:gray];

    QCCascadeState st;
    st.opts = opts;
    st.results = [NSMutableArray array];
    st.unreadable = [NSMutableArray array];
    st.maxPatFound = 0;
    st.minMSFound = 1e9;
    st.maxMSFound = 0.0;
    st.decodedMinMS = 1e9;
    atomic_init(&st.foldBudget, opts.multi ? 8 : 4);

    QCGrayImage *down50 = nil;
    QCIntegralImage *integ50 = nil;
    double sx50 = 0, sy50 = 0;
    int rem = 0;

    // Pass 1: HybridBinarizer(24) @1x
    QCBitMatrix *bm1 = QCHybridBinarizer(gray, 24);
    int pats1Count = 0;
    QCConcentricPattern *pats1 = QCFindPatterns(bm1, NO, NO, &pats1Count);
    {
        NSArray *dec = nil, *un = nil;
        int r = 0, total = 0, remCount = 0;
        double minMS = 0, maxMS = 0;
        QCPoint *remOrig = NULL;
        QCProcessPatternsOnBitMatrixDetailed(gray, bm1, integ, pats1, pats1Count, 1.0, 1.0, padOffset, opts,
                                             st.results, NO, YES, NULL, YES, &st.foldBudget,
                                             &dec, &un, &r, &total, &minMS, &maxMS, &remOrig, &remCount);
        free(remOrig);
        if (total > st.maxPatFound) { st.maxPatFound = total; }
        if (minMS > 0 && minMS < st.minMSFound) { st.minMSFound = minMS; }
        if (maxMS > st.maxMSFound) { st.maxMSFound = maxMS; }
        QCRecordDecoded(&st, dec);
        QCMergeResults(st.results, dec, opts);
        [st.unreadable addObjectsFromArray:un];
        rem = r;
    }
    if (QCCascadeDone(&st)) {
        free(pats1);
        return QCTrimResults(st.results, opts);
    }
    if (QCCountDecoded(st.results) >= 1 && rem <= 1) {
        if (opts.multi && QCCountDecoded(st.results) == 1 && bm1.height >= 400) {
            int pcH = 0;
            QCConcentricPattern *pats1H = QCFindPatterns(bm1, YES, (w > h ? w : h) < 2400, &pcH);
            free(pats1);
            pats1 = pats1H;
            pats1Count = pcH;
            NSArray *dec = nil, *un = nil;
            int r = 0, total = 0, remCount = 0;
            double minMS = 0, maxMS = 0;
            QCPoint *remOrig = NULL;
            QCProcessPatternsOnBitMatrixDetailed(gray, bm1, integ, pats1H, pcH, 1.0, 1.0, padOffset, opts,
                                                 st.results, NO, NO, NULL, YES, &st.foldBudget,
                                                 &dec, &un, &r, &total, &minMS, &maxMS, &remOrig, &remCount);
            free(remOrig);
            if (total > st.maxPatFound) { st.maxPatFound = total; }
            if (minMS > 0 && minMS < st.minMSFound) { st.minMSFound = minMS; }
            if (maxMS > st.maxMSFound) { st.maxMSFound = maxMS; }
            QCRecordDecoded(&st, dec);
            QCMergeResults(st.results, dec, opts);
            [st.unreadable addObjectsFromArray:un];
            if (r >= 2 && !QCHasPlausibleOutsidePair(pats1H, pcH, 1.0, 1.0, padOffset, st.results)) {
                r = 0;
            }
            rem = r;
        }
        // 多码模式且未限制结果数时，正向定位图案不足不能证明没有反色/低对比度码，
        // 继续进入 Pass 2 的反色与恢复任务，避免混合极性场景漏检第二张码。
        if (rem <= 1 && !QCShouldContinueMultiAfterResidual(gray, &st, rem)) {
            free(pats1);
            return QCTrimResults(st.results, opts);
        }
    }

    BOOL (^bm1NeedsFullRes)(void) = ^BOOL{
        if (!opts.multi || QCCountDecoded(st.results) >= 8 || st.minMSFound >= 6.0) { return NO; }
        return QCHasPlausibleOutsidePair(pats1, pats1Count, 1.0, 1.0, padOffset, st.results);
    };

    // 大图快速降采样金字塔
    if ((w > h ? w : h) >= 1400) {
        down50 = QCDownscaleArea(gray, 0.5);
        sx50 = (double)down50.width / (double)w;
        sy50 = (double)down50.height / (double)h;
        integ50 = [[QCIntegralImage alloc] initWithGrayImage:down50];
        QCBitMatrix *bmDown50 = QCHybridBinarizer(down50, 20);
        int rem50 = QCTryPass(&st, down50, integ50, bmDown50, sx50, sy50, padOffset, YES, NO, NO);
        if (QCCascadeDone(&st) || (QCCountDecoded(st.results) >= 1 && rem50 <= 1 && !bm1NeedsFullRes() && !QCShouldContinueMultiAfterResidual(gray, &st, rem50))) {
            free(pats1);
            return QCTrimResults(st.results, opts);
        }
        if ((w > h ? w : h) >= 2200 && (st.minMSFound > 1e8 || st.maxMSFound >= 7.0)) {
            QCGrayImage *down25 = QCDownscaleArea(gray, 0.25);
            double sx25 = (double)down25.width / (double)w;
            double sy25 = (double)down25.height / (double)h;
            QCIntegralImage *integ25 = [[QCIntegralImage alloc] initWithGrayImage:down25];
            QCBitMatrix *bmDown25 = QCHybridBinarizer(down25, 20);
            int rem25 = QCTryPass(&st, down25, integ25, bmDown25, sx25, sy25, padOffset, YES, NO, NO);
            if (QCCascadeDone(&st) || (QCCountDecoded(st.results) >= 1 && rem25 <= 1 && !bm1NeedsFullRes() && !QCShouldContinueMultiAfterResidual(gray, &st, rem25))) {
                free(pats1);
                return QCTrimResults(st.results, opts);
            }
        }
    }
    free(pats1);

    // Pass 2: 低对比度/强阴影/反色波前
    int win = QCClampInt((w < h ? w : h) / 10, 31, 181) | 1;
    double (^msForHelperDown50)(void) = ^double{
        if (st.decodedMinMS <= 1e8) { return st.decodedMinMS; }
        return st.minMSFound;
    };

    NSMutableArray<QCTaskOut(^)(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort)> *tasks = [NSMutableArray array];

    [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
        QCBitMatrix *bm = QCAdaptiveMeanBinarizer(gray, integ, win, 0.06);
        QCTaskOut o = QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, gray, bm, integ, 1.0, 1.0, padOffset, snap,
                                                        YES, NO, NO, NO, abort, YES);
        return o;
    }];
    [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
        QCGrayImage *aGray = gray;
        double aSX = 1.0, aSY = 1.0, aWin = (double)win;
        QCIntegralImage *aInteg = integ;
        if ((w > h ? w : h) >= 2400 && down50 != nil && (msForHelperDown50() > 1e8 || msForHelperDown50() >= 8.0)) {
            aGray = down50; aSX = sx50; aSY = sy50; aInteg = integ50;
            aWin = (double)(QCClampInt((down50.width < down50.height ? down50.width : down50.height) / 10, 31, 151) | 1);
        }
        QCBitMatrix *bm = QCAdaptiveMeanBinarizer(aGray, aInteg, (int)aWin, 0.02);
        return QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, aGray, bm, aInteg, aSX, aSY, padOffset, snap,
                                                 YES, NO, NO, NO, abort, YES);
    }];
    [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
        QCGrayImage *hGray = gray;
        double hSX = 1.0, hSY = 1.0;
        QCIntegralImage *hInteg = integ;
        if ((w > h ? w : h) >= 2400 && down50 != nil && (msForHelperDown50() > 1e8 || msForHelperDown50() >= 8.0)) {
            hGray = down50; hSX = sx50; hSY = sy50; hInteg = integ50;
        }
        QCBitMatrix *bm = QCHybridBinarizer(hGray, 6);
        return QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, hGray, bm, hInteg, hSX, hSY, padOffset, snap,
                                                 YES, NO, NO, NO, abort, YES);
    }];
    // 反色码恢复：多码模式保持不变；单码模式在 Balanced/Deep 也启用反色候选，
    // 修复实时扫描 Auto 档升级到 Balanced/Deep 后 dark-on-light 反向极性（暗底亮码）仍无法识别的问题，
    // 同时 Fast 档仍不增加该任务，避免影响首帧延迟。
    if (opts.multi || opts.effort >= QCDetectorEffortBalanced) {
        [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
            QCGrayImage *invGray = [gray invertedImage];
            QCBitMatrix *bmInv = QCHybridBinarizer(invGray, 16);
            return QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, invGray, bmInv, nil, 1.0, 1.0, padOffset, snap,
                                                     YES, NO, NO, NO, abort, YES);
        }];
    }

    // 平衡/深度档位追加低对比度、污渍与阴影候选；原有任务顺序与行为保持不变。
    if (opts.effort >= QCDetectorEffortBalanced) {
        int minwhForRecovery = w < h ? w : h;
        double msEst = st.minMSFound;
        int adaptiveWin = win;
        if (msEst > 0.0 && msEst < 1e8) {
            int est = (int)llround(msEst * 8.0);
            adaptiveWin = QCClampInt(est, 31, 181) | 1;
        }
        if (adaptiveWin != win) {
            int taskWin = adaptiveWin;
            [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
                QCBitMatrix *bm = QCAdaptiveMeanBinarizer(gray, integ, taskWin, 0.03);
                return QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, gray, bm, integ, 1.0, 1.0, padOffset, snap,
                                                         YES, NO, NO, NO, abort, YES);
            }];
        }
        int sauvolaWin = adaptiveWin;
        [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
            QCBitMatrix *bm = QCSauvolaBinarizer(gray, integ, sauvolaWin, 0.2);
            return QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, gray, bm, integ, 1.0, 1.0, padOffset, snap,
                                                     YES, NO, NO, NO, abort, YES);
        }];
        // 小模块（<3px）经 5x5 中值会被抹掉，只有估计模块足够大或尚未估计时启用去斑。
        if (msEst <= 0.0 || msEst >= 3.0) {
            [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
                QCGrayImage *med = QCMedianFilter5x5(gray);
                QCIntegralImage *medInteg = [[QCIntegralImage alloc] initSumOnlyWithGrayImage:med];
                QCBitMatrix *bm = QCHybridBinarizer(med, 16);
                return QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, med, bm, medInteg, 1.0, 1.0, padOffset, snap,
                                                         YES, NO, NO, NO, abort, YES);
            }];
        }
        int normWin = QCClampInt(minwhForRecovery / 3, 31, 201) | 1;
        [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
            QCGrayImage *norm = QCBackgroundNormalize(gray, normWin);
            QCIntegralImage *normInteg = [[QCIntegralImage alloc] initSumOnlyWithGrayImage:norm];
            QCBitMatrix *bm = QCHybridBinarizer(norm, 12);
            return QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, norm, bm, normInteg, 1.0, 1.0, padOffset, snap,
                                                     YES, NO, NO, NO, abort, YES);
        }];
        // 反光标高光恢复：排除近饱和高光后做局部对比归一化，并开放外圈扫描容忍被高光打断的定位图案。
        int glareWin = QCClampInt(minwhForRecovery / 5, 21, 151) | 1;
        [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
            QCGrayImage *gl = QCGlareNormalize(gray, glareWin);
            QCIntegralImage *glInteg = [[QCIntegralImage alloc] initSumOnlyWithGrayImage:gl];
            QCBitMatrix *bm = QCHybridBinarizer(gl, 10);
            return QCProcessBitMatrixWithAbortDetailEx((QCCascadeState *)&st, gl, bm, glInteg, 1.0, 1.0, padOffset, snap,
                                                       YES, NO, NO, NO, YES, abort, YES);
        }];
        if (opts.effort >= QCDetectorEffortDeep) {
            [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
                QCGrayImage *clahe = QCCLAHE(gray, 8, 2.0);
                QCIntegralImage *claheInteg = [[QCIntegralImage alloc] initSumOnlyWithGrayImage:clahe];
                QCBitMatrix *bm = QCAdaptiveMeanBinarizer(clahe, claheInteg, win, 0.04);
                return QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, clahe, bm, claheInteg, 1.0, 1.0, padOffset, snap,
                                                         YES, NO, NO, NO, abort, YES);
            }];
            [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
                QCGrayImage *sharp = QCUnsharpMask(gray, 1.2);
                QCBitMatrix *bm = QCHybridBinarizer(sharp, 12);
                QCIntegralImage *sharpInteg = [[QCIntegralImage alloc] initSumOnlyWithGrayImage:sharp];
                return QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, sharp, bm, sharpInteg, 1.0, 1.0, padOffset, snap,
                                                         YES, NO, NO, NO, abort, YES);
            }];
            // 强失焦模糊：大半径高斯非锐化恢复模块边缘对比，仅在 Deep 档追加以控制耗时。
            [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
                QCGrayImage *sharpBig = QCUnsharpMaskGaussian(gray, 3.0, 1.8);
                QCBitMatrix *bm = QCHybridBinarizer(sharpBig, 16);
                QCIntegralImage *sharpBigInteg = [[QCIntegralImage alloc] initSumOnlyWithGrayImage:sharpBig];
                QCTaskOut o = QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, sharpBig, bm, sharpBigInteg, 1.0, 1.0, padOffset, snap,
                                                                YES, NO, NO, NO, abort, YES);
                if (QCCountDecoded(o.decoded) == 0 && !QCDetectorShouldAbort(abort) && !QCDetectorTimedOut()) {
                    // 大半径锐化后叠加一次小半径锐化，进一步收拢模糊扩散的模块边缘。
                    QCGrayImage *sharpBig2 = QCUnsharpMask(sharpBig, 1.2);
                    QCIntegralImage *integ2 = [[QCIntegralImage alloc] initSumOnlyWithGrayImage:sharpBig2];
                    QCBitMatrix *bm12 = QCHybridBinarizer(sharpBig2, 12);
                    QCTaskOut o2 = QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, sharpBig2, bm12, integ2, 1.0, 1.0, padOffset, snap,
                                                                     YES, NO, NO, NO, abort, YES);
                    if (QCCountDecoded(o2.decoded) > 0) { return o2; }
                    if (!QCDetectorShouldAbort(abort) && !QCDetectorTimedOut()) {
                        int swin = QCClampInt(minwhForRecovery / 8, 25, 91) | 1;
                        QCBitMatrix *bmMean = QCAdaptiveMeanBinarizer(sharpBig2, integ2, swin, 0.05);
                        QCTaskOut o3 = QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, sharpBig2, bmMean, integ2, 1.0, 1.0, padOffset, snap,
                                                                         YES, NO, NO, NO, abort, YES);
                        if (QCCountDecoded(o3.decoded) > 0) { return o3; }
                    }
                }
                return o;
            }];
            int glareDeepWin = QCClampInt(minwhForRecovery / 10, 15, 71) | 1;
            [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
                QCGrayImage *gl = QCGlareNormalize(gray, glareDeepWin);
                QCIntegralImage *glInteg = [[QCIntegralImage alloc] initSumOnlyWithGrayImage:gl];
                QCBitMatrix *bm = QCAdaptiveMeanBinarizer(gl, glInteg, win, 0.05);
                return QCProcessBitMatrixWithAbortDetailEx((QCCascadeState *)&st, gl, bm, glInteg, 1.0, 1.0, padOffset, snap,
                                                           YES, NO, NO, NO, YES, abort, YES);
            }];
            // 折痕阴影带较窄，小窗口方向性背景归一化配合自适应阈值更容易保留模块边缘。
            int creaseWin = QCClampInt(minwhForRecovery / 12, 15, 45) | 1;
            [tasks addObject:^QCTaskOut(NSArray<QCDetectorResult *> *snap, _Atomic BOOL *abort) {
                QCGrayImage *crease = QCBackgroundNormalize(gray, creaseWin);
                QCIntegralImage *creaseInteg = [[QCIntegralImage alloc] initSumOnlyWithGrayImage:crease];
                QCBitMatrix *bm = QCAdaptiveMeanBinarizer(crease, creaseInteg, QCClampInt(creaseWin * 3, 21, 121) | 1, 0.04);
                return QCProcessBitMatrixWithAbortDetail((QCCascadeState *)&st, crease, bm, creaseInteg, 1.0, 1.0, padOffset, snap,
                                                         YES, NO, NO, NO, abort, YES);
            }];
        }
    }

    // runWavefront：独立恢复任务并行执行，结果严格按任务下标顺序合并以保证确定性。
    {
        NSArray<QCDetectorResult *> *snap = [st.results copy];
        int nTasks = (int)tasks.count;
        QCTaskOut *outs = (QCTaskOut *)calloc((size_t)nTasks, sizeof(QCTaskOut));
        if (!outs) { return QCTrimResults(st.results, opts); }
        _Atomic BOOL stopFlag = NO;
        _Atomic BOOL *stopPtr = &stopFlag;
        BOOL useStop = (!opts.multi || opts.maxResults == 1);
        for (int i = 0; i < nTasks; i++) {
            outs[i] = QCTaskOutEmpty();
            outs[i].rem = INT32_MAX;
        }
        uint64_t savedDeadline = QCDetectorDeadlineNanos;
        int cpu = (int)[[NSProcessInfo processInfo] activeProcessorCount];
        int maxConcurrent = cpu > 0 ? cpu - 1 : 1;
        if (maxConcurrent < 1) { maxConcurrent = 1; }
        if (maxConcurrent > 4) { maxConcurrent = 4; }
        // 与调用线程保持 User-initiated QoS，并按 wave 分批提交任务限制并发数：
        // 不使用信号量阻塞工作线程，避免 Xcode Thread Performance Checker 判定
        // “高 QoS 线程等待无 QoS 线程”的 priority inversion 警告，同时控制峰值内存。
        dispatch_queue_attr_t parallelAttr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT,
                                                                                     QOS_CLASS_USER_INITIATED,
                                                                                     0);
        dispatch_queue_t queue = dispatch_queue_create("com.qcore.cascade.parallel", parallelAttr);
        for (int waveStart = 0; waveStart < nTasks; waveStart += maxConcurrent) {
            if (useStop && atomic_load(stopPtr)) {
                break;
            }
            int waveEnd = waveStart + maxConcurrent;
            if (waveEnd > nTasks) { waveEnd = nTasks; }
            dispatch_group_t group = dispatch_group_create();
            for (int i = waveStart; i < waveEnd; i++) {
                int idx = i;
                dispatch_group_async(group, queue, ^{
                    uint64_t previousDeadline = QCDetectorDeadlineNanos;
                    QCDetectorDeadlineNanos = savedDeadline;
                    @autoreleasepool {
                        if (QCDetectorTimedOut() || (useStop && atomic_load(stopPtr))) {
                            outs[idx] = QCTaskOutEmpty();
                            outs[idx].rem = INT32_MAX;
                        } else {
                            QCTaskOut o = tasks[idx](snap, useStop ? stopPtr : NULL);
                            outs[idx] = o;
                            if (useStop && (QCCountDecoded(o.decoded) > 0 || QCDetectorTimedOut())) {
                                atomic_store(stopPtr, YES);
                            }
                        }
                    }
                    QCDetectorDeadlineNanos = previousDeadline;
                });
            }
            dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        }

        int minRem = INT32_MAX;
        for (int i = 0; i < nTasks; i++) {
            QCTaskOut o = outs[i];
            if (o.patCount > st.maxPatFound) { st.maxPatFound = o.patCount; }
            if (o.minMS > 0 && o.minMS < st.minMSFound) { st.minMSFound = o.minMS; }
            if (o.maxMS > st.maxMSFound) { st.maxMSFound = o.maxMS; }
            QCRecordDecoded(&st, o.decoded);
            QCMergeResults(st.results, o.decoded, opts);
            [st.unreadable addObjectsFromArray:o.unreadable];
        }
        for (int i = 0; i < nTasks; i++) {
            QCTaskOut o = outs[i];
            if (o.rem == INT32_MAX) { continue; }
            int rOut = o.rem;
            if (QCCountDecoded(o.decoded) > 0) {
                int actualRem = 0;
                for (int k = 0; k < o.remCount; k++) {
                    if (!QCPointInsideAnyDecoded(o.remOrig[k], st.results)) { actualRem++; }
                }
                rOut = actualRem;
            }
            if (rOut < minRem) { minRem = rOut; }
        }
        for (int i = 0; i < nTasks; i++) {
            free(outs[i].remOrig);
        }
        free(outs);
        if (minRem != INT32_MAX) { rem = minRem; }
    }

    if (QCCascadeDone(&st) || (QCCountDecoded(st.results) >= 1 && rem <= 1 && !QCShouldContinueMultiAfterResidual(gray, &st, rem)) || QCDetectorTimedOut()) {
        return QCTrimResults(st.results, opts);
    }
    // 单码模式在 Balanced 起允许继续进入小码 ROI/放大兜底；Fast 与已解码场景保持原有提前返回。
    if (!opts.multi && (QCCountDecoded(st.results) > 0 || opts.effort < QCDetectorEffortBalanced)) {
        if (opts.returnUnreadableDetections && st.results.count == 0 && st.unreadable.count > 0) {
            return QCDedupUnreadable(st.unreadable, opts);
        }
        return QCTrimResults(st.results, opts);
    }

    int maxwh = w > h ? w : h;
    int minwh = w < h ? w : h;

    // 单码大图极小码快速救援：常规 Pass 1/降采样/Pass 2 均未解出且定位图案很少时，
    // 用显著性定位高边缘密度区域并裁剪放大。放在常规任务之后，避免占用正常码的实时预算。
    if (opts.effort >= QCDetectorEffortBalanced &&
        QCCountDecoded(st.results) == 0 && st.maxPatFound < 3 && !QCDetectorTimedOut()) {
        if (QCTrySaliencyUpscaleRescue(&st, gray, padOffset, opts.effort >= QCDetectorEffortDeep)) {
            if (QCCascadeDone(&st) || (!opts.multi && QCCountDecoded(st.results) >= 1)) {
                return QCTrimResults(st.results, opts);
            }
        }
    }

    // Balanced 起：已定位到定位图案但整图解码失败时，按候选区域裁剪并放大重试，
    // 避免整图放大受分辨率上限限制，同时降低大图耗时。
    if (opts.effort >= QCDetectorEffortBalanced) {
        BOOL deepRescue = (opts.effort >= QCDetectorEffortDeep);
        if (QCTryPatternROIRescue(&st, gray, bm1, padOffset, deepRescue ? 4 : 2, deepRescue)) {
            if (QCCascadeDone(&st) || (QCCountDecoded(st.results) >= 1 && rem <= 1)) {
                return QCTrimResults(st.results, opts);
            }
        }
    }

    BOOL needUpscale = minwh <= 350 ||
        (maxwh <= 1800 && !(st.maxPatFound >= 100 && st.minMSFound <= 1.25 && QCCountDecoded(st.results) == 0) &&
         (st.maxPatFound < 3 || st.minMSFound < 3.2 ||
          (opts.multi && QCCountDecoded(st.results) > 0 && rem >= 2 && st.minMSFound < 4.5)));

    // Pass 3: 小图/缩略图放大金字塔；Balanced 起单码模式也允许放大，修复远距离小码。
    if ((opts.multi || opts.effort >= QCDetectorEffortBalanced) && needUpscale) {
        double upscaleFactors[3];
        int nFactors = 0;
        if (minwh <= 350) {
            upscaleFactors[0] = 3.0; upscaleFactors[1] = 4.0; upscaleFactors[2] = 2.0; nFactors = 3;
        } else {
            upscaleFactors[0] = 2.0; nFactors = 1;
        }
        for (int fi = 0; fi < nFactors; fi++) {
            if (QCDetectorTimedOut()) { return QCTrimResults(st.results, opts); }
            double scale = upscaleFactors[fi];
            if ((double)maxwh * (double)((int)scale) > 3600.0) { continue; }
            QCGrayImage *up = QCUpscaleBicubic(gray, scale);
            QCGrayImage *upSharp = QCUnsharpMask(up, 1.5);
            double sx = (double)upSharp.width / (double)w;
            double sy = (double)upSharp.height / (double)h;
            QCIntegralImage *upInteg = [[QCIntegralImage alloc] initWithGrayImage:upSharp];
            QCBitMatrix *bmUp = QCHybridBinarizer(upSharp, 10);
            rem = QCTryPass(&st, upSharp, upInteg, bmUp, sx, sy, padOffset, YES, NO, YES);
            if (QCCascadeDone(&st) || (QCCountDecoded(st.results) >= 1 && rem <= 1)) {
                return QCTrimResults(st.results, opts);
            }
            int upWin = QCClampInt((upSharp.width < upSharp.height ? upSharp.width : upSharp.height) / 12, 25, 91) | 1;
            QCBitMatrix *bmUpMean = QCAdaptiveMeanBinarizer(upSharp, upInteg, upWin, 0.05);
            rem = QCTryPass(&st, upSharp, upInteg, bmUpMean, sx, sy, padOffset, YES, NO, YES);
            if (QCCascadeDone(&st) || (QCCountDecoded(st.results) >= 1 && rem <= 1)) {
                return QCTrimResults(st.results, opts);
            }
        }
    }

    // Deep 档大图分块放大兜底：1x 完全未定位到图案时拆块 2x 检索远距离极小码。
    if (opts.effort >= QCDetectorEffortDeep && QCCountDecoded(st.results) == 0 && !QCDetectorTimedOut()) {
        if (QCTryTiledUpscaleRescue(&st, gray, padOffset)) {
            return QCTrimResults(st.results, opts);
        }
    }

    if (st.results.count == 0 && opts.returnUnreadableDetections && st.unreadable.count > 0) {
        return QCDedupUnreadable(st.unreadable, opts);
    }
    if (opts.returnUnreadableDetections && opts.multi) {
        for (QCDetectorResult *u in QCDedupUnreadable(st.unreadable, opts)) {
            if (!QCQuadOverlapsAnyDecoded(u.quad, st.results)) {
                [st.results addObject:u];
            }
        }
    }
    return QCTrimResults(st.results, opts);
}
