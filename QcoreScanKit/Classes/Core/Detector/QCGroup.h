//
//  QCGroup.h
//  QCore
//
//  定位图案三元组生成与缺失定位图案补全内部声明（实现见 QCGroup.m）。
//

#import "QCDetectorInternal.h"
#import "QCFinder.h"


/// 将检测到的同心图案分组成合法 QR 定位三元组（BL, TL, TR），按得分降序输出前若干组。
/// @param patterns 同心定位图案数组（长度至少 n）。
/// @param n 同心图案数量；少于 3 时无法成组并返回 NULL。
/// @param maxSets 候选三元组数量上限；大于 0 时生效（内部会按图案规模调整并截断到 400）。
/// @param relaxed 是否放宽尺寸比、边长比与夹角余弦阈值以容纳畸变/透视场景。
/// @param outCount 输出参数，接收实际返回的三元组数量（可能为 0）。
/// @return 返回由 malloc 分配的 QCFinderPatternSet 数组，调用方负责 free；无合法三元组时返回 NULL。
FOUNDATION_EXPORT QCFinderPatternSet * QCGroupGenerateSets(const QCConcentricPattern *patterns, int n,
                                                                    int maxSets, BOOL relaxed, int *outCount);

/// 由两个带 7x7 外角的定位图案预测缺失的第三个定位图案，生成补充三元组（最多 8 个）。
/// @param bm 二值位矩阵，用于校验预测角点的黑白结构。
/// @param patterns 同心定位图案数组。
/// @param n 同心图案数量；少于 2 或带外角图案不足 2 个时返回 NULL。
/// @param outCount 输出参数，接收实际生成的补充三元组数量（可能为 0）。
/// @return 返回由 malloc 分配的 QCFinderPatternSet 数组，调用方负责 free；无补充结果时返回 NULL。
FOUNDATION_EXPORT QCFinderPatternSet * QCGroupSynthesizeSets(QCBitMatrix *bm,
                                                                      const QCConcentricPattern *patterns, int n,
                                                                      int *outCount);


// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

#pragma mark - 动态数组辅助

typedef struct {
    int *items;
    int count;
    int cap;
} QCIntVec;

/// QCIntVecAppend：二维码检测相关计算。
/// @param v 目标整型向量。
/// @param x 横坐标。
static inline void QCIntVecAppend(QCIntVec *v, int x) {
    if (v->count >= v->cap) {
        int newCap = v->cap == 0 ? 16 : v->cap * 2;
        int *ni = (int *)realloc(v->items, (size_t)newCap * sizeof(int));
        if (!ni) { return; }
        v->items = ni;
        v->cap = newCap;
    }
    v->items[v->count++] = x;
}

/// QCIntVecFree：二维码检测相关计算。
/// @param v 待释放的整型向量。
static inline void QCIntVecFree(QCIntVec *v) {
    free(v->items);
    v->items = NULL;
    v->count = 0;
    v->cap = 0;
}

typedef struct {
    QCFinderPatternSet *items;
    int count;
    int cap;
} QCSetVec;

/// QCSetVecAppend：二维码检测相关计算。
/// @param v 目标图案集向量。
/// @param s 目标图案集向量。
static inline void QCSetVecAppend(QCSetVec *v, QCFinderPatternSet s) {
    if (v->count >= v->cap) {
        int newCap = v->cap == 0 ? 32 : v->cap * 2;
        QCFinderPatternSet *ni = (QCFinderPatternSet *)realloc(v->items, (size_t)newCap * sizeof(QCFinderPatternSet));
        if (!ni) { return; }
        v->items = ni;
        v->cap = newCap;
    }
    v->items[v->count++] = s;
}

typedef struct {
    int i0, i1, i2;
    QCFinderPatternSet set;
} QCIndexedSet;

typedef struct {
    QCIndexedSet *items;
    int count;
    int cap;
} QCIndexedVec;

/// QCIndexedVecAppend：二维码检测相关计算。
/// @param v 目标带索引图案集向量。
/// @param s 目标带索引图案集向量。
static inline void QCIndexedVecAppend(QCIndexedVec *v, QCIndexedSet s) {
    if (v->count >= v->cap) {
        int newCap = v->cap == 0 ? 64 : v->cap * 2;
        QCIndexedSet *ni = (QCIndexedSet *)realloc(v->items, (size_t)newCap * sizeof(QCIndexedSet));
        if (!ni) { return; }
        v->items = ni;
        v->cap = newCap;
    }
    v->items[v->count++] = s;
}

#pragma mark - 排序

/// QCCompareByWeightedScore：二维码检测相关计算。
/// @param a 参与比较的第一个元素指针。
/// @param b 参与比较的第二个元素指针。
/// @return 返回计算结果。
static inline int QCCompareByWeightedScore(const void *a, const void *b) {
    const QCConcentricPattern *pa = (const QCConcentricPattern *)a;
    const QCConcentricPattern *pb = (const QCConcentricPattern *)b;
    double sa = pa->score + (pa->hasCorners ? 0.15 : 0.0);
    double sb = pb->score + (pb->hasCorners ? 0.15 : 0.0);
    if (sa != sb) { return sa > sb ? -1 : 1; }
    if (pa->size != pb->size) { return pa->size > pb->size ? -1 : 1; }
    return 0;
}

/// QCCompareBySizeThenScore：二维码检测相关计算。
/// @param a 参与比较的第一个元素指针。
/// @param b 参与比较的第二个元素指针。
/// @return 返回计算结果。
static inline int QCCompareBySizeThenScore(const void *a, const void *b) {
    const QCConcentricPattern *pa = (const QCConcentricPattern *)a;
    const QCConcentricPattern *pb = (const QCConcentricPattern *)b;
    if (pa->size != pb->size) { return pa->size > pb->size ? -1 : 1; }
    if (pa->score != pb->score) { return pa->score > pb->score ? -1 : 1; }
    return 0;
}

/// QCCompareIndexedSetScore：二维码检测相关计算。
/// @param a 参与比较的第一个元素指针。
/// @param b 参与比较的第二个元素指针。
/// @return 返回计算结果。
static inline int QCCompareIndexedSetScore(const void *a, const void *b) {
    const QCIndexedSet *sa = (const QCIndexedSet *)a;
    const QCIndexedSet *sb = (const QCIndexedSet *)b;
    if (sa->set.score != sb->set.score) { return sa->set.score > sb->set.score ? -1 : 1; }
    return 0;
}

/// QCCompareSetScore：二维码检测相关计算。
/// @param a 参与比较的第一个元素指针。
/// @param b 参与比较的第二个元素指针。
/// @return 返回计算结果。
static inline int QCCompareSetScore(const void *a, const void *b) {
    const QCFinderPatternSet *sa = (const QCFinderPatternSet *)a;
    const QCFinderPatternSet *sb = (const QCFinderPatternSet *)b;
    if (sa->score != sb->score) { return sa->score > sb->score ? -1 : 1; }
    return 0;
}

#pragma mark - 多样候选

/// QCSelectDiverseCandidates：二维码检测相关计算。
/// @param pi 枢轴同心图案。
/// @param sorted 按评分排序后的候选数组。
/// @param cands 候选索引数组。
/// @param m 候选数量。
/// @param topScoreN 按评分选取的候选数量。
/// @param nearestN 按邻近度选取的候选数量。
/// @param out 输出结果指针。
static inline void QCSelectDiverseCandidates(QCConcentricPattern pi, const QCConcentricPattern *sorted,
                                      const int *cands, int m, int topScoreN, int nearestN, QCIntVec *out) {
    if (topScoreN > m) { topScoreN = m; }
    BOOL *picked = (BOOL *)calloc((size_t)(m > 0 ? m : 1), sizeof(BOOL));

    for (int k = 0; k < topScoreN; k++) {
        int bestPos = -1;
        double bestScore = -1.0;
        for (int j = 0; j < m; j++) {
            if (picked[j]) { continue; }
            QCConcentricPattern p = sorted[cands[j]];
            double s = p.score;
            if (p.hasCorners) { s += 0.12; }
            if (s > bestScore) {
                bestScore = s;
                bestPos = j;
            }
        }
        if (bestPos < 0) { break; }
        picked[bestPos] = YES;
        QCIntVecAppend(out, cands[bestPos]);
    }

    double *dists = (double *)calloc((size_t)(m > 0 ? m : 1), sizeof(double));
    for (int j = 0; j < m; j++) {
        dists[j] = QCDistSq(pi.center, sorted[cands[j]].center);
    }
    for (int k = 0; k < nearestN; k++) {
        int bestPos = -1;
        double bestDist = DBL_MAX;
        for (int j = 0; j < m; j++) {
            if (picked[j]) { continue; }
            if (dists[j] < bestDist) {
                bestDist = dists[j];
                bestPos = j;
            }
        }
        if (bestPos < 0) { break; }
        picked[bestPos] = YES;
        QCIntVecAppend(out, cands[bestPos]);
    }
    free(picked);
    free(dists);
}

#pragma mark - 三元组评估

/// QCCornerAxisAlignment：二维码检测相关计算。
/// @param corners 四个角点数组。
/// @param tr 右上角点。
/// @param bl 左下角点。
/// @param tl 左上角点。
/// @return 返回计算结果。
static inline double QCCornerAxisAlignment(const QCPoint corners[4], QCPoint tr, QCPoint bl, QCPoint tl) {
    QCPoint u1 = QCNormalizePoint(QCPointMake(tr.x - tl.x, tr.y - tl.y));
    QCPoint u2 = QCNormalizePoint(QCPointMake(bl.x - tl.x, bl.y - tl.y));
    double bestSum = 0;
    for (int i = 0; i < 4; i++) {
        QCPoint e = QCNormalizePoint(QCPointMake(corners[(i + 1) % 4].x - corners[i].x,
                                                 corners[(i + 1) % 4].y - corners[i].y));
        double a1 = fabs(e.x * u1.x + e.y * u1.y);
        double a2 = fabs(e.x * u2.x + e.y * u2.y);
        if (a1 > bestSum) { bestSum += a1 * 0.25; }
        if (a2 > bestSum) { bestSum += a2 * 0.25; }
    }
    if (bestSum > 1.0) { bestSum = 1.0; }
    return bestSum;
}

/// QCEvaluateTriple：二维码检测相关计算。
/// @param p0 第一个同心图案。
/// @param p1 第二个同心图案。
/// @param p2 第三个同心图案。
/// @param legRatioMax 两腰长度比上限。
/// @param cosMax 夹角余弦上限。
/// @param relaxed 是否启用放宽条件模式。
/// @param denseScene 是否高密度码场景。
/// @param outSet 生成的查找器图案集合输出指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static inline BOOL QCEvaluateTriple(QCConcentricPattern p0, QCConcentricPattern p1, QCConcentricPattern p2,
                             double legRatioMax, double cosMax, BOOL relaxed, BOOL denseScene,
                             QCFinderPatternSet *outSet) {
    QCConcentricPattern pts[3] = { p0, p1, p2 };
    QCFinderPatternSet best;
    memset(&best, 0, sizeof(best));
    BOOL found = NO;

    for (int tlIdx = 0; tlIdx < 3; tlIdx++) {
        QCConcentricPattern tl = pts[tlIdx];
        QCConcentricPattern c1 = pts[(tlIdx + 1) % 3];
        QCConcentricPattern c2 = pts[(tlIdx + 2) % 3];

        double d1Sq = QCDistSq(tl.center, c1.center);
        double d2Sq = QCDistSq(tl.center, c2.center);
        if (d1Sq < 25.0 || d2Sq < 25.0) { continue; }
        double d1 = sqrt(d1Sq);
        double d2 = sqrt(d2Sq);

        // 透视补偿距离：DistSq(a,b) * b.Size / a.Size
        double comp1 = sqrt(d1Sq * c1.size / tl.size);
        double comp2 = sqrt(d2Sq * c2.size / tl.size);
        double legRatio = fmax(comp1, comp2) / fmin(comp1, comp2);
        if (legRatio > legRatioMax) {
            double rawRatio = fmax(d1, d2) / fmin(d1, d2);
            if (!relaxed || rawRatio > legRatioMax) { continue; }
            legRatio = rawRatio;
        }

        double v1x = c1.center.x - tl.center.x, v1y = c1.center.y - tl.center.y;
        double v2x = c2.center.x - tl.center.x, v2y = c2.center.y - tl.center.y;
        double cosTheta = (v1x * v2x + v1y * v2y) / (d1 * d2);
        if (cosTheta < -cosMax || cosTheta > cosMax) { continue; }

        double ms1 = sqrt(tl.moduleSize * c1.moduleSize);
        double ms2 = sqrt(tl.moduleSize * c2.moduleSize);
        double estDim1 = d1 / ms1 + 7.0;
        double estDim2 = d2 / ms2 + 7.0;
        double hyp = QCDist(c1.center, c2.center);
        double msHyp = sqrt(c1.moduleSize * c2.moduleSize);
        double hypMods = hyp / msHyp;

        if (estDim1 < 18.0 || estDim1 > 265.0 || estDim2 < 18.0 || estDim2 > 265.0) { continue; }
        if (hypMods < 18.0 || hypMods > 265.0) { continue; }

        QCConcentricPattern tr = c1, bl = c2;
        double cross = (tr.center.x - tl.center.x) * (bl.center.y - tl.center.y) -
                       (tr.center.y - tl.center.y) * (bl.center.x - tl.center.x);
        if (cross < 0) {
            QCConcentricPattern tmp = tr;
            tr = bl;
            bl = tmp;
        } else if (fabs(cross) < 1e-3) {
            continue;
        }

        double patScore = (tl.score + tr.score + bl.score) / 3.0;
        double angleScore = 1.0 - fabs(cosTheta);
        double ratioScore = 1.0 / legRatio;
        double dimDiff = fabs(estDim1 - estDim2) / fmax(estDim1, estDim2);
        double dimScore = fmax(0.0, 1.0 - dimDiff * 2.0);

        double cornerAlign = 0.0;
        if (tl.hasCorners) {
            cornerAlign = QCCornerAxisAlignment(tl.corners, tr.center, bl.center, tl.center);
        }
        double cornersBonus = 0.0;
        if (tl.hasCorners) { cornersBonus += 0.07; }
        if (tr.hasCorners) { cornersBonus += 0.07; }
        if (bl.hasCorners) { cornersBonus += 0.07; }

        double compactBonus = 0.0;
        if (denseScene && tl.moduleSize >= 1.5 && tr.moduleSize >= 1.5 && bl.moduleSize >= 1.5) {
            double avgDim = (estDim1 + estDim2) * 0.5;
            compactBonus = 0.14 / (1.0 + avgDim / 25.0);
        }
        double noisePenalty = 0.0;
        if (denseScene && (tl.moduleSize < 1.5 || tr.moduleSize < 1.5 || bl.moduleSize < 1.5)) {
            noisePenalty = 0.10;
        }

        double totalScore = patScore * 0.40 + angleScore * 0.25 + ratioScore * 0.20 + dimScore * 0.15 +
                            cornerAlign * 0.15 + cornersBonus + compactBonus - noisePenalty;
        if (!found || totalScore > best.score) {
            best.bl = bl;
            best.tl = tl;
            best.tr = tr;
            best.score = totalScore;
            found = YES;
        }
    }
    if (found) { *outSet = best; }
    return found;
}

#pragma mark - 三元组生成

/// QCGroupGenerateSets：二维码检测相关计算。
/// @param patterns 同心图案数组。
/// @param n 元素数量或迭代次数。
/// @param maxSets 边界参数 maxSets。
/// @param relaxed 是否启用放宽条件模式。
/// @param outCount 输出结果数量指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCFinderPatternSet *QCGroupGenerateSets(const QCConcentricPattern *patterns, int n, int maxSets, BOOL relaxed, int *outCount) {
    *outCount = 0;
    if (n < 3) { return NULL; }

    QCConcentricPattern *sorted = (QCConcentricPattern *)malloc((size_t)n * sizeof(QCConcentricPattern));
    memcpy(sorted, patterns, (size_t)n * sizeof(QCConcentricPattern));
    if (n > 260) {
        qsort(sorted, (size_t)n, sizeof(QCConcentricPattern), QCCompareByWeightedScore);
        n = 260;
    }
    qsort(sorted, (size_t)n, sizeof(QCConcentricPattern), QCCompareBySizeThenScore);

    double sizeRatioMax = 2.2;
    double legRatioMax = 2.0;
    double cosMax = 0.50;
    if (relaxed) {
        sizeRatioMax = 3.5;
        legRatioMax = 3.5;
        cosMax = 0.70;
    }

    // 空间分桶（对应 Go map[[2]int][]int）
    BOOL useGrid = n > 32;
    double cellSize = 0.0;
    typedef struct {
        int gx, gy;
        QCIntVec list;
    } QCGridCell;
    QCGridCell *cells = NULL;
    int cellCount = 0;
    if (useGrid) {
        double medianSize = sorted[n / 2].size;
        cellSize = fmax(40.0, medianSize * 16.0);
        cells = (QCGridCell *)calloc((size_t)n, sizeof(QCGridCell));
        for (int idx = 0; idx < n; idx++) {
            int cx = (int)floor(sorted[idx].center.x / cellSize);
            int cy = (int)floor(sorted[idx].center.y / cellSize);
            int found = -1;
            for (int c = 0; c < cellCount; c++) {
                if (cells[c].gx == cx && cells[c].gy == cy) {
                    found = c;
                    break;
                }
            }
            if (found < 0) {
                found = cellCount++;
                cells[found].gx = cx;
                cells[found].gy = cy;
                cells[found].list.items = NULL;
                cells[found].list.count = 0;
                cells[found].list.cap = 0;
            }
            QCIntVecAppend(&cells[found].list, idx);
        }
    }

    QCIndexedVec rawSets = { NULL, 0, 0 };
    QCIntVec cands = { NULL, 0, 0 };

    for (int i = 0; i < n - 2; i++) {
        QCConcentricPattern pi = sorted[i];
        if (pi.moduleSize <= 0) { continue; }
        double maxDist = 270.0 * pi.moduleSize;
        double minSize = pi.size / sizeRatioMax;

        cands.count = 0;
        if (useGrid) {
            int gx0 = (int)floor((pi.center.x - maxDist) / cellSize);
            int gx1 = (int)floor((pi.center.x + maxDist) / cellSize);
            int gy0 = (int)floor((pi.center.y - maxDist) / cellSize);
            int gy1 = (int)floor((pi.center.y + maxDist) / cellSize);
            int numCells = (gx1 - gx0 + 1) * (gy1 - gy0 + 1);
            if (numCells < n) {
                for (int gy = gy0; gy <= gy1; gy++) {
                    for (int gx = gx0; gx <= gx1; gx++) {
                        for (int c = 0; c < cellCount; c++) {
                            if (cells[c].gx != gx || cells[c].gy != gy) { continue; }
                            for (int k = 0; k < cells[c].list.count; k++) {
                                int idx = cells[c].list.items[k];
                                if (idx <= i) { continue; }
                                if (sorted[idx].size < minSize) { continue; }
                                if (QCDist(pi.center, sorted[idx].center) <= maxDist) {
                                    QCIntVecAppend(&cands, idx);
                                }
                            }
                            break;
                        }
                    }
                }
            }
        }
        if (cands.count == 0) {
            for (int j = i + 1; j < n; j++) {
                if (sorted[j].size < minSize) {
                    // sorted 按 Size 降序，后续元素只会更小。
                    break;
                }
                if (QCDist(pi.center, sorted[j].center) <= maxDist) {
                    QCIntVecAppend(&cands, j);
                }
            }
        }
        if (cands.count > 24) {
            QCIntVec tmp = { NULL, 0, 0 };
            if (n >= 60) {
                QCSelectDiverseCandidates(pi, sorted, cands.items, cands.count, 4, 20, &tmp);
            } else {
                QCSelectDiverseCandidates(pi, sorted, cands.items, cands.count, 12, 16, &tmp);
            }
            QCIntVecFree(&cands);
            cands = tmp;
        }

        int ccount = cands.count;
        double *dFromI = (double *)malloc((size_t)(ccount > 0 ? ccount : 1) * sizeof(double));
        for (int k = 0; k < ccount; k++) {
            dFromI[k] = QCDist(pi.center, sorted[cands.items[k]].center);
        }
        BOOL denseScene = n >= 60;
        double maxLegFudge = legRatioMax * sizeRatioMax * 1.15;

        for (int a = 0; a < ccount - 1; a++) {
            QCConcentricPattern pa = sorted[cands.items[a]];
            double da = dFromI[a];
            for (int b = a + 1; b < ccount; b++) {
                QCConcentricPattern pb = sorted[cands.items[b]];
                if (fmax(pa.size, pb.size) / fmin(pa.size, pb.size) > sizeRatioMax) { continue; }
                double db = dFromI[b];
                double hi = da, lo = db;
                if (db > da) {
                    hi = db;
                    lo = da;
                }
                if (hi > lo * maxLegFudge) {
                    double dabSq = QCDistSq(pa.center, pb.center);
                    if (dabSq < (hi / maxLegFudge) * (hi / maxLegFudge)) { continue; }
                }
                QCFinderPatternSet set;
                if (QCEvaluateTriple(pi, pa, pb, legRatioMax, cosMax, relaxed, denseScene, &set)) {
                    QCIndexedSet iset;
                    iset.set = set;
                    iset.i0 = i;
                    iset.i1 = cands.items[a];
                    iset.i2 = cands.items[b];
                    QCIndexedVecAppend(&rawSets, iset);
                }
            }
        }
        free(dFromI);
    }

    free(cands.items);
    if (useGrid) {
        for (int c = 0; c < cellCount; c++) { QCIntVecFree(&cells[c].list); }
        free(cells);
    }

    if (rawSets.count > 0) {
        qsort(rawSets.items, (size_t)rawSets.count, sizeof(QCIndexedSet), QCCompareIndexedSetScore);
    }

    int effectiveMax = maxSets;
    if (effectiveMax > 0 && n * 2 > effectiveMax) { effectiveMax = n * 2; }
    if (effectiveMax > 400) { effectiveMax = 400; }

    QCFinderPatternSet *out = NULL;
    int finalCount = 0;
    if (effectiveMax > 0 && rawSets.count > effectiveMax && n >= 60) {
        // 密集多码网格：跨码三元组会按分数挤占前列，优先覆盖尚未占用的图案。
        QCSetVec sets = { NULL, 0, 0 };
        BOOL *picked = (BOOL *)calloc((size_t)rawSets.count, sizeof(BOOL));
        int *used = (int *)calloc((size_t)n, sizeof(int));
        BOOL full = NO;

        // Pass 0a：高分（>= 1.02）两两不重叠三元组
        for (int k = 0; k < rawSets.count; k++) {
            QCIndexedSet item = rawSets.items[k];
            if (item.set.score < 1.02) { break; }
            if (used[item.i0] == 0 && used[item.i1] == 0 && used[item.i2] == 0) {
                picked[k] = YES;
                used[item.i0]++; used[item.i1]++; used[item.i2]++;
                QCSetVecAppend(&sets, item.set);
                if (sets.count >= effectiveMax) { full = YES; break; }
            }
        }
        // Pass 1a：高分且至多 1 个已占用图案
        if (!full) {
            for (int k = 0; k < rawSets.count; k++) {
                QCIndexedSet item = rawSets.items[k];
                if (item.set.score < 1.02) { break; }
                if (picked[k]) { continue; }
                int uc = 0;
                if (used[item.i0] > 0) { uc++; }
                if (used[item.i1] > 0) { uc++; }
                if (used[item.i2] > 0) { uc++; }
                if (uc <= 1) {
                    picked[k] = YES;
                    used[item.i0]++; used[item.i1]++; used[item.i2]++;
                    QCSetVecAppend(&sets, item.set);
                    if (sets.count >= effectiveMax) { full = YES; break; }
                }
            }
        }
        // Pass 0b：其余两两不重叠三元组
        if (!full) {
            for (int k = 0; k < rawSets.count; k++) {
                QCIndexedSet item = rawSets.items[k];
                if (picked[k]) { continue; }
                if (used[item.i0] == 0 && used[item.i1] == 0 && used[item.i2] == 0) {
                    picked[k] = YES;
                    used[item.i0]++; used[item.i1]++; used[item.i2]++;
                    QCSetVecAppend(&sets, item.set);
                    if (sets.count >= effectiveMax) { full = YES; break; }
                }
            }
        }
        // Pass 1：至多 1 个已占用图案
        if (!full) {
            for (int k = 0; k < rawSets.count; k++) {
                QCIndexedSet item = rawSets.items[k];
                if (picked[k]) { continue; }
                int uc = 0;
                if (used[item.i0] > 0) { uc++; }
                if (used[item.i1] > 0) { uc++; }
                if (used[item.i2] > 0) { uc++; }
                if (uc <= 1) {
                    picked[k] = YES;
                    used[item.i0]++; used[item.i1]++; used[item.i2]++;
                    QCSetVecAppend(&sets, item.set);
                    if (sets.count >= effectiveMax) { full = YES; break; }
                }
            }
        }
        // Pass 2：至少 1 个新图案
        if (!full) {
            for (int k = 0; k < rawSets.count; k++) {
                QCIndexedSet item = rawSets.items[k];
                if (picked[k]) { continue; }
                if (used[item.i0] == 0 || used[item.i1] == 0 || used[item.i2] == 0) {
                    picked[k] = YES;
                    used[item.i0]++; used[item.i1]++; used[item.i2]++;
                    QCSetVecAppend(&sets, item.set);
                    if (sets.count >= effectiveMax) { full = YES; break; }
                }
            }
        }
        // Pass 3：按分数补齐
        if (!full) {
            for (int k = 0; k < rawSets.count; k++) {
                if (picked[k]) { continue; }
                QCSetVecAppend(&sets, rawSets.items[k].set);
                if (sets.count >= effectiveMax) { break; }
            }
        }
        free(picked);
        free(used);
        free(rawSets.items);
        free(sorted);
        *outCount = sets.count;
        return sets.items;
    }

    int limit = rawSets.count;
    if (effectiveMax > 0 && limit > effectiveMax) { limit = effectiveMax; }
    if (limit > 0) {
        out = (QCFinderPatternSet *)malloc((size_t)limit * sizeof(QCFinderPatternSet));
        for (int i = 0; i < limit; i++) {
            out[i] = rawSets.items[i].set;
        }
    }
    finalCount = limit;
    free(rawSets.items);
    free(sorted);
    *outCount = finalCount;
    return out;
}

#pragma mark - 缺失定位图案预测

/// QCPointNearImage：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param p 输入点。
/// @param margin 图像边界安全边距。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static inline BOOL QCPointNearImage(QCBitMatrix *bm, QCPoint p, double margin) {
    return p.x >= -margin && p.y >= -margin && p.x <= (double)bm.width + margin && p.y <= (double)bm.height + margin;
}

/// QCHasNearbyPattern：二维码检测相关计算。
/// @param patterns 同心图案数组。
/// @param n 元素数量或迭代次数。
/// @param pt 查询点坐标。
/// @param radius 邻近搜索半径。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static inline BOOL QCHasNearbyPattern(const QCConcentricPattern *patterns, int n, QCPoint pt, double radius) {
    double rSq = radius * radius;
    for (int i = 0; i < n; i++) {
        if (QCDistSq(patterns[i].center, pt) <= rSq) { return YES; }
    }
    return NO;
}

/// QCScoreCandidateRegion：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param c 列索引或计数。
/// @param ms 模块尺寸（像素）。
/// @return 返回计算结果。
static inline double QCScoreCandidateRegion(QCBitMatrix *bm, QCPoint c, double ms) {
    double half = 3.5 * ms;
    double step = fmax(1.0, ms * 0.75);
    int total = 0, black = 0;
    for (double dy = -half; dy <= half; dy += step) {
        for (double dx = -half; dx <= half; dx += step) {
            int ix = (int)round(c.x + dx);
            int iy = (int)round(c.y + dy);
            if (QCDetectorInBounds(bm, ix, iy)) {
                total++;
                if ([bm getX:ix y:iy]) { black++; }
            }
        }
    }
    if (total == 0) { return 0; }
    double frac = (double)black / (double)total;
    double diff = fabs(frac - 0.65);
    return fmax(0, 1.0 - diff * 2.0);
}

/// QCGroupSynthesizeSets：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param patterns 同心图案数组。
/// @param n 元素数量或迭代次数。
/// @param outCount 输出结果数量指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCFinderPatternSet *QCGroupSynthesizeSets(QCBitMatrix *bm, const QCConcentricPattern *patterns, int n, int *outCount) {
    *outCount = 0;
    if (bm == nil || n < 2) { return NULL; }

    QCConcentricPattern withCorners[24];
    int wcCount = 0;
    for (int i = 0; i < n; i++) {
        if (patterns[i].hasCorners && patterns[i].moduleSize > 0) {
            if (wcCount < 24) {
                withCorners[wcCount++] = patterns[i];
            }
        }
    }
    if (wcCount < 2) { return NULL; }

    QCSetVec sets = { NULL, 0, 0 };
    for (int i = 0; i < wcCount - 1; i++) {
        QCConcentricPattern p1 = withCorners[i];
        for (int j = i + 1; j < wcCount; j++) {
            QCConcentricPattern p2 = withCorners[j];

            double sizeRatio = fmax(p1.size, p2.size) / fmin(p1.size, p2.size);
            if (sizeRatio > 2.2) { continue; }

            double ms = sqrt(p1.moduleSize * p2.moduleSize);
            double d = QCDist(p1.center, p2.center);
            double mods = d / ms;
            if (mods < 12.0 || mods > 245.0) { continue; }

            QCTransform localToImg1 = QCTransformSquareToQuadrilateral(p1.corners[0], p1.corners[1], p1.corners[2], p1.corners[3]);
            QCTransform inv1 = QCTransformQuadrilateralToSquare(p1.corners[0], p1.corners[1], p1.corners[2], p1.corners[3]);
            if (!QCTransformIsValid(localToImg1) || !QCTransformIsValid(inv1)) { continue; }

            QCPoint q2 = QCTransformProjectPoint(inv1, p2.center);
            double du = (q2.x - 0.5) * 7.0;
            double dv = (q2.y - 0.5) * 7.0;
            double absU = fabs(du), absV = fabs(dv);

            QCTransform inv2 = QCTransformQuadrilateralToSquare(p2.corners[0], p2.corners[1], p2.corners[2], p2.corners[3]);
            if (!QCTransformIsValid(inv2)) { continue; }
            QCPoint q1 = QCTransformProjectPoint(inv2, p1.center);
            double du2 = (q1.x - 0.5) * 7.0;
            double dv2 = (q1.y - 0.5) * 7.0;

            if (fmax(absU, absV) > 2.5 * fmin(absU, absV) + 1.5) {
                // 相邻角：p2 位于 p1 局部坐标某一主轴方向
                QCPoint pred1, pred2;
                if (absU >= absV) {
                    pred1 = QCTransformProject(localToImg1, 0.5, 0.5 + absU / 7.0);
                    pred2 = QCTransformProject(localToImg1, 0.5, 0.5 - absU / 7.0);
                } else {
                    pred1 = QCTransformProject(localToImg1, 0.5 + absV / 7.0, 0.5);
                    pred2 = QCTransformProject(localToImg1, 0.5 - absV / 7.0, 0.5);
                }
                QCPoint preds[2] = { pred1, pred2 };
                for (int ci = 0; ci < 2; ci++) {
                    QCPoint cand = preds[ci];
                    if (!QCPointNearImage(bm, cand, ms * 4.0)) { continue; }
                    if (QCHasNearbyPattern(patterns, n, cand, ms * 3.5)) { continue; }
                    QCConcentricPattern synth;
                    memset(&synth, 0, sizeof(synth));
                    synth.center = cand;
                    synth.size = p1.size;
                    synth.moduleSize = p1.moduleSize;
                    synth.score = (p1.score + p2.score) * 0.35;
                    QCFinderPatternSet set;
                    if (QCEvaluateTriple(p1, p2, synth, 2.2, 0.55, NO, NO, &set)) {
                        set.score += QCScoreCandidateRegion(bm, cand, ms) * 0.25;
                        QCSetVecAppend(&sets, set);
                    }
                }
            } else if (fabs(absU - absV) < 0.45 * fmax(absU, absV) &&
                       fabs(fabs(du2) - fabs(dv2)) < 0.45 * fmax(fabs(du2), fabs(dv2))) {
                // 对角角：TR 与 BL，TL 位于 (0.5 + du/7, 0.5) 或 (0.5, 0.5 + dv/7)
                QCPoint candA = QCTransformProject(localToImg1, q2.x, 0.5);
                QCPoint candB = QCTransformProject(localToImg1, 0.5, q2.y);
                QCPoint cands2[2] = { candA, candB };
                for (int ci = 0; ci < 2; ci++) {
                    QCPoint cand = cands2[ci];
                    if (!QCPointNearImage(bm, cand, ms * 4.0) || QCHasNearbyPattern(patterns, n, cand, ms * 3.5)) {
                        continue;
                    }
                    double avgSize = (p1.size + p2.size) * 0.5;
                    QCConcentricPattern synth;
                    memset(&synth, 0, sizeof(synth));
                    synth.center = cand;
                    synth.size = avgSize;
                    synth.moduleSize = avgSize / 7.0;
                    synth.score = (p1.score + p2.score) * 0.35;
                    QCFinderPatternSet set;
                    if (QCEvaluateTriple(p1, p2, synth, 2.2, 0.55, NO, NO, &set)) {
                        set.score += QCScoreCandidateRegion(bm, cand, ms) * 0.25;
                        QCSetVecAppend(&sets, set);
                    }
                }
            }
        }
    }

    if (sets.count > 0) {
        qsort(sets.items, (size_t)sets.count, sizeof(QCFinderPatternSet), QCCompareSetScore);
    }
    if (sets.count > 8) { sets.count = 8; }
    *outCount = sets.count;
    return sets.items;
}

#pragma mark - 公开包装

/// QCGenerateFinderPatternSets：二维码检测相关计算。
/// @param patterns 同心图案数组。
/// @param count 数量。
/// @param maxSets 边界参数 maxSets。
/// @param relaxed 是否启用放宽条件模式。
/// @return 返回结果数组；失败或为空时返回 nil。
NSArray<NSValue *> *QCGenerateFinderPatternSets(const QCConcentricPattern *patterns, int count, int maxSets, BOOL relaxed) {
    int outCount = 0;
    QCFinderPatternSet *sets = QCGroupGenerateSets(patterns, count, maxSets, relaxed, &outCount);
    NSMutableArray<NSValue *> *arr = [NSMutableArray arrayWithCapacity:(NSUInteger)outCount];
    for (int i = 0; i < outCount; i++) {
        [arr addObject:[NSValue qc_valueWithFinderPatternSet:sets[i]]];
    }
    free(sets);
    return arr;
}

/// QCSynthesizeMissingFinderSets：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param patterns 同心图案数组。
/// @param count 数量。
/// @return 返回结果数组；失败或为空时返回 nil。
NSArray<NSValue *> *QCSynthesizeMissingFinderSets(QCBitMatrix *bm, const QCConcentricPattern *patterns, int count) {
    int outCount = 0;
    QCFinderPatternSet *sets = QCGroupSynthesizeSets(bm, patterns, count, &outCount);
    NSMutableArray<NSValue *> *arr = [NSMutableArray arrayWithCapacity:(NSUInteger)outCount];
    for (int i = 0; i < outCount; i++) {
        [arr addObject:[NSValue qc_valueWithFinderPatternSet:sets[i]]];
    }
    free(sets);
    return arr;
}
