//
//  QCDetectorPatterns.h
//  QCore
//
//  detector 图案集处理与轻量畸变证据：候选定位图案集三元组生成、Tier 采样顺序、
//  曲面/形变/折叠兜底门控与结果合并。
//

#import "QCDetectorSupport.h"
#import "QCFinder.h"
#import "QCGroup.h"
#import "QCAlignment.h"
#import "QCSamplerPlanar.h"
#import "QCSamplerTiled.h"
#import "QCSamplerCurved.h"
#import "QCSamplerDeform.h"

// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

#pragma mark - 图案集动态数组

typedef struct {
    QCFinderPatternSet *items;
    int count;
    int cap;
} QCSets;

/// QCSetsAppend：二维码检测相关计算。
/// @param s 目标图案集容器。
/// @param v 要追加的查找器图案集合。
static void QCSetsAppend(QCSets *s, QCFinderPatternSet v) {
    if (s->count >= s->cap) {
        int nc = s->cap == 0 ? 32 : s->cap * 2;
        QCFinderPatternSet *ni = (QCFinderPatternSet *)realloc(s->items, (size_t)nc * sizeof(QCFinderPatternSet));
        if (!ni) { return; }
        s->items = ni;
        s->cap = nc;
    }
    s->items[s->count++] = v;
}

/// QCSetsAppendDedup：二维码检测相关计算。
/// @param base 接收去重结果的基础集合容器。
/// @param extra 待追加的图案集数组。
/// @param n 元素数量或迭代次数。
static void QCSetsAppendDedup(QCSets *base, const QCFinderPatternSet *extra, int n) {
    for (int i = 0; i < n; i++) {
        QCFinderPatternSet e = extra[i];
        BOOL dup = NO;
        for (int j = 0; j < base->count; j++) {
            QCFinderPatternSet b = base->items[j];
            if (QCDistSq(b.tl.center, e.tl.center) < 4.0 &&
                QCDistSq(b.tr.center, e.tr.center) < 4.0 &&
                QCDistSq(b.bl.center, e.bl.center) < 4.0) {
                dup = YES;
                break;
            }
        }
        if (!dup) { QCSetsAppend(base, e); }
    }
}

#pragma mark - 图案集处理（核心）

/// QCDecodedFinderCenters：由已解码结果的四角与版本反推三个定位图案中心（原始图像坐标）。
/// 定位图案中心位于码外角沿两条边各向内 3.5 个模块处。
/// @param r 已解码结果；quad 顶点顺序为左上、右上、右下、左下。
/// @param centers 输出数组，依次写入左上、右上、左下三个定位图案中心。
static void QCDecodedFinderCenters(QCDetectorResult *r, QCPoint centers[3]) {
    double dim = (double)(17 + 4 * r.version);
    double t = dim > 0 ? 3.5 / dim : 0.0;
    QCPoint p0 = r.quad.p[0], p1 = r.quad.p[1], p2 = r.quad.p[2], p3 = r.quad.p[3];
    centers[0] = QCPointAdd(p0, QCPointAdd(QCPointMul(QCPointSub(p1, p0), t), QCPointMul(QCPointSub(p3, p0), t)));
    centers[1] = QCPointAdd(p1, QCPointAdd(QCPointMul(QCPointSub(p0, p1), t), QCPointMul(QCPointSub(p2, p1), t)));
    centers[2] = QCPointAdd(p3, QCPointAdd(QCPointMul(QCPointSub(p0, p3), t), QCPointMul(QCPointSub(p2, p3), t)));
}

/// QCSetSpansDecodedFinder：判断候选集合的完整码区域是否包住了某个已解码二维码的定位图案中心。
/// 真实二维码内部不可能再容纳另一个可解码二维码的 7x7 定位图案，因此命中的候选必然是由多个码的
/// 定位图案跨码拼接而成的伪候选，可以安全跳过后续整网格采样。
/// 判定使用向内收缩 2 个模块的四边形，避免紧邻码（静区很窄）的定位图案落在外扩 3.5 模块的边缘带内被误判；
/// 同时排除候选自身的三个定位图案（同一码被重复枚举的情况交给原有的重叠判定处理）。
/// @param quad 候选集合的完整码四边形（已含 3.5 模块外扩），原始图像坐标。
/// @param set 候选集合。
/// @param scaleX 横向缩放比例，用于把模块尺寸换算到原始坐标。
/// @param scaleY 纵向缩放比例。
/// @param padOffset 边缘补白偏移量（原始像素）。
/// @param results 已解码结果数组。
/// @return YES 表示候选包住了已解码码的定位图案，应跳过。
static BOOL QCSetSpansDecodedFinder(QCQuad quad, QCFinderPatternSet set, double scaleX, double scaleY,
                                    double padOffset, NSArray<QCDetectorResult *> *results) {
    if (results.count == 0) { return NO; }
    double ms = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;
    if (scaleX > 0) { ms /= scaleX; }
    if (ms <= 0) { return NO; }
    QCPoint c = QCQuadCenter(quad);
    double side = (QCDist(quad.p[0], quad.p[1]) + QCDist(quad.p[1], quad.p[2])) * 0.5;
    if (side <= 4.0 * ms) { return NO; }
    double k = 1.0 - 4.0 * ms / side;
    QCQuad inner = QCQuadZero();
    for (int i = 0; i < 4; i++) {
        inner.p[i] = QCPointAdd(c, QCPointMul(QCPointSub(quad.p[i], c), k));
    }
    QCPoint own[3] = { set.tl.center, set.tr.center, set.bl.center };
    int ownMatch[3] = { -1, -1, -1 };
    for (QCDetectorResult *r in results) {
        if (!r.decoded || r.version < 1) { continue; }
        QCPoint centers[3];
        QCDecodedFinderCenters(r, centers);
        for (int i = 0; i < 3; i++) {
            if (!QCQuadContainsPoint(inner, centers[i])) { continue; }
            BOOL isOwn = NO;
            for (int j = 0; j < 3; j++) {
                QCPoint o = QCMapPointToOrig(own[j], scaleX, scaleY, padOffset);
                if (QCDist(o, centers[i]) <= 1.5 * ms) { isOwn = YES; break; }
            }
            if (!isOwn) { return YES; }
        }
        for (int j = 0; j < 3; j++) {
            if (ownMatch[j] >= 0) { continue; }
            QCPoint o = QCMapPointToOrig(own[j], scaleX, scaleY, padOffset);
            for (int i = 0; i < 3; i++) {
                if (QCDist(o, centers[i]) <= 1.5 * ms) { ownMatch[j] = (int)[results indexOfObjectIdenticalTo:r]; break; }
            }
        }
    }
    // 三个定位图案分别属于两个及以上不同已解码码：候选区域只覆盖码间留白，不会包住任何定位图案，
    // 但同样不可能是独立可解码的码，直接按跨码伪候选跳过。
    if (ownMatch[0] >= 0 && ownMatch[1] >= 0 && ownMatch[2] >= 0 &&
        (ownMatch[0] != ownMatch[1] || ownMatch[1] != ownMatch[2])) {
        return YES;
    }
    return NO;
}

/// QCTimingAlternationRatio：沿时序图案（水平为第 6 行、垂直为第 6 列）逐模块采样，返回相邻模块的翻转比例。
/// 真实二维码的时序图案严格按 1:1 明暗交替，翻转比例接近 1；候选区域若落在留白或其他码上则接近 0。
/// 阈值取该行采样值的最小值与最大值中点，兼容低对比度与反色图像。
/// @param gray 灰度图。
/// @param h 模块坐标到图像坐标的单应变换。
/// @param dim 模块矩阵边长。
/// @param horizontal YES 采样水平时序线，NO 采样垂直时序线。
/// @return 返回 0~1 的翻转比例；采样点越界时返回 0。
static double QCTimingAlternationRatio(QCGrayImage *gray, QCTransform h, int dim, BOOL horizontal) {
    const int lo = 8, hi = dim - 9;
    int n = hi - lo + 1;
    if (gray.pix == NULL || n < 4) { return 0; }
    double vals[256];
    if (n > 256) { n = 256; }
    int w = gray.width, hh = gray.height;
    double vmin = 255, vmax = 0;
    for (int i = 0; i < n; i++) {
        int u = lo + i;
        QCPoint p = horizontal ? QCTransformProject(h, u + 0.5, 6.5) : QCTransformProject(h, 6.5, u + 0.5);
        double x = p.x, y = p.y;
        if (x < 0 || y < 0 || x > w - 1.001 || y > hh - 1.001) { return 0; }
        int x0 = (int)x, y0 = (int)y;
        double fx = x - x0, fy = y - y0;
        const uint8_t *r0 = gray.pix + y0 * w + x0;
        const uint8_t *r1 = r0 + w;
        double v = (r0[0] * (1 - fx) + r0[1] * fx) * (1 - fy) + (r1[0] * (1 - fx) + r1[1] * fx) * fy;
        vals[i] = v;
        if (v < vmin) { vmin = v; }
        if (v > vmax) { vmax = v; }
    }
    if (vmax - vmin < 20) { return 0; }
    double mid = (vmin + vmax) * 0.5;
    int trans = 0;
    for (int i = 1; i < n; i++) {
        if ((vals[i] < mid) != (vals[i - 1] < mid)) { trans++; }
    }
    return (double)trans / (double)(n - 1);
}

/// QCSetLooksLikeQR：对候选集合按候选版本做一次时序图案交替校验（仅逐模块单点采样，成本远低于整网格采样）。
/// 命中说明候选的模块网格与真实二维码一致，用于多码模式下把真实码排到伪候选之前，
/// 使有限时间预算内先得到有效结果；未命中只影响处理顺序，不会淘汰任何候选。
/// @param bm 二值位矩阵。
/// @param gray 灰度图。
/// @param set 候选集合。
/// @return YES 表示水平与垂直时序图案均呈交替明暗。
static BOOL QCSetLooksLikeQR(QCBitMatrix *bm, QCGrayImage *gray, QCFinderPatternSet set) {
    int dimCount = 0;
    int *dims = QCGuessCandidateDims(bm, set, &dimCount);
    if (dims == NULL) { return NO; }
    if (dimCount > 3) { dimCount = 3; }
    BOOL ok = NO;
    QCPoint br = QCPointAdd(QCPointSub(set.tr.center, set.tl.center), set.bl.center);
    for (int i = 0; i < dimCount && !ok; i++) {
        int dim = dims[i];
        if (dim < 21 || dim > 177) { continue; }
        QCTransform h;
        if (!QCMakeFinderTransform(dim, set.tl.center, set.tr.center, br, set.bl.center, NO, &h)) { continue; }
        ok = (QCTimingAlternationRatio(gray, h, dim, YES) >= 0.80 &&
              QCTimingAlternationRatio(gray, h, dim, NO) >= 0.80);
    }
    free(dims);
    return ok;
}

#pragma mark - 轻量畸变证据（仅用于 Tier 排序与软先验）

/// 畸变证据：由定位图案角点朝向一致性、定位中心三角形形态、右下对齐点残差等低成本几何量组成。
/// 只用于候选内部的 Tier 尝试顺序与 TPS/局部网格兜底门控，不做硬分类，也不削弱既有路径。
typedef struct {
    double curvature;          ///< 曲率/非刚性弯曲证据，0..1。
    double perspective;        ///< 透视/投影变形证据，0..1。
    double alignmentResidual;  ///< 右下对齐点相对三定位外推的残差（模块数）。
    double score;              ///< 综合畸变强度，0..1。
    BOOL preferCurved;         ///< 是否优先曲面类尝试。
    BOOL needLocalMesh;        ///< 是否允许局部网格/TPS 兜底。
} QCDistortionEvidence;

/// 提取单个定位图案的局部朝向轴、对边偏差与长宽比；无角点时返回 NO。
/// @param p 定位图案。
/// @param axis1 输出第一局部轴（单位向量）。
/// @param axis2 输出第二局部轴（单位向量）。
/// @param skew 输出对边长度相对偏差之和（0 表示对边等长）。
/// @param aspect 输出平均边长长短比（>=1）。
/// @return YES 表示角点有效并成功提取几何量。
static BOOL QCPatternLocalGeometry(const QCConcentricPattern *p, QCPoint *axis1, QCPoint *axis2,
                                   double *skew, double *aspect) {
    if (!p->hasCorners) {
        return NO;
    }
    QCPoint edge[4];
    double len[4];
    for (int i = 0; i < 4; i++) {
        edge[i] = QCPointSub(p->corners[(i + 1) % 4], p->corners[i]);
        len[i] = hypot(edge[i].x, edge[i].y);
        if (len[i] < 1e-6) {
            return NO;
        }
    }
    QCPoint a = QCPointAdd(edge[0], edge[2]);
    QCPoint b = QCPointAdd(edge[1], edge[3]);
    if (QCPointLenSq(a) < 1e-12 || QCPointLenSq(b) < 1e-12) {
        return NO;
    }
    *axis1 = QCPointNormalize(a);
    *axis2 = QCPointNormalize(b);
    double s = fabs(len[0] - len[2]) / (len[0] + len[2]) + fabs(len[1] - len[3]) / (len[1] + len[3]);
    double sideA = 0.5 * (len[0] + len[2]);
    double sideB = 0.5 * (len[1] + len[3]);
    *skew = s;
    *aspect = fmax(sideA, sideB) / fmax(1e-6, fmin(sideA, sideB));
    return YES;
}

/// 计算两组正交局部轴之间的朝向正弦差异（0 表示朝向一致）。
/// @param a1 第一组轴 1。
/// @param a2 第一组轴 2。
/// @param b1 第二组轴 1。
/// @param b2 第二组轴 2。
/// @return 朝向差异，范围 0..1。
static double QCAxisOrientationDiff(QCPoint a1, QCPoint a2, QCPoint b1, QCPoint b2) {
    double d = fabs(a1.x * b1.x + a1.y * b1.y);
    d = fmax(d, fabs(a1.x * b2.x + a1.y * b2.y));
    d = fmax(d, fabs(a2.x * b1.x + a2.y * b1.y));
    d = fmax(d, fabs(a2.x * b2.x + a2.y * b2.y));
    if (d > 1.0) {
        d = 1.0;
    }
    return sqrt(fmax(0.0, 1.0 - d * d));
}

/// 评估候选集合的轻量畸变证据（不访问灰度图，开销仅几十次浮点运算）。
/// @param set 定位图案三元组。
/// @param ctx 平面采样上下文，可提供右下对齐点与 dim；可为 NULL。
/// @return 畸变证据结构体。
static QCDistortionEvidence QCAssessDistortionEvidence(QCFinderPatternSet set, const QCPlanarContext *ctx) {
    QCDistortionEvidence ev;
    memset(&ev, 0, sizeof(ev));
    double avgMS = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;
    if (avgMS <= 0.0) {
        avgMS = 1.0;
    }

    // 1) 三定位中心三角形：直角偏离与两腿比例反映透视/非均匀缩放。
    QCPoint v1 = QCPointSub(set.tr.center, set.tl.center);
    QCPoint v2 = QCPointSub(set.bl.center, set.tl.center);
    double l1 = hypot(v1.x, v1.y);
    double l2 = hypot(v2.x, v2.y);
    double cosTheta = 0.0;
    if (l1 > 1e-6 && l2 > 1e-6) {
        cosTheta = (v1.x * v2.x + v1.y * v2.y) / (l1 * l2);
    }
    double legRatio = fmax(l1, l2) / fmax(1e-6, fmin(l1, l2));
    double legRatioScore = fmin(1.0, fmax(0.0, legRatio - 1.0) * 0.8);

    // 2) 三个定位图案的局部朝向一致性：弯曲/扭转会使各定位图案的局部轴向发生相对旋转。
    QCPoint ax1[3], ax2[3];
    double skews[3] = { 0, 0, 0 };
    double aspects[3] = { 1, 1, 1 };
    BOOL ok[3] = {
        QCPatternLocalGeometry(&set.tl, &ax1[0], &ax2[0], &skews[0], &aspects[0]),
        QCPatternLocalGeometry(&set.tr, &ax1[1], &ax2[1], &skews[1], &aspects[1]),
        QCPatternLocalGeometry(&set.bl, &ax1[2], &ax2[2], &skews[2], &aspects[2]),
    };
    double rotSum = 0.0;
    int rotCount = 0;
    if (ok[0]) {
        if (ok[1]) {
            rotSum += QCAxisOrientationDiff(ax1[0], ax2[0], ax1[1], ax2[1]);
            rotCount++;
        }
        if (ok[2]) {
            rotSum += QCAxisOrientationDiff(ax1[0], ax2[0], ax1[2], ax2[2]);
            rotCount++;
        }
    }
    double rotAvg = rotCount > 0 ? rotSum / (double)rotCount : 0.0;
    double skewSum = 0.0;
    int skewCount = 0;
    double aspectMax = 1.0;
    for (int i = 0; i < 3; i++) {
        if (ok[i]) {
            skewSum += fmin(1.0, skews[i] * 1.5);
            skewCount++;
            aspectMax = fmax(aspectMax, aspects[i]);
        }
    }
    double skewAvg = skewCount > 0 ? skewSum / (double)skewCount : 0.0;
    double aspectScore = fmin(1.0, fmax(0.0, aspectMax - 1.0) * 0.6);

    // 3) 定位图案尺寸差异：近大远小或卷曲压缩会放大三者模块尺寸差异。
    double sizes[3] = { set.tl.moduleSize, set.tr.moduleSize, set.bl.moduleSize };
    double minSize = fmax(1e-6, fmin(sizes[0], fmin(sizes[1], sizes[2])));
    double maxSize = fmax(sizes[0], fmax(sizes[1], sizes[2]));
    double sizeDiffScore = fmin(1.0, fmax(0.0, maxSize / minSize - 1.0) * 1.2);

    // 4) 右下对齐点相对三定位平行四边形外推的残差（模块数）：强曲面包裹时最直接的非线性证据。
    double alignResidual = 0.0;
    if (ctx != NULL && ctx->brAlignFound && ctx->dim >= 25) {
        QCPoint estBR = QCPointAdd(QCPointSub(set.tr.center, set.tl.center), set.bl.center);
        QCTransform hFinder;
        if (QCMakeFinderTransform(ctx->dim, set.tl.center, set.tr.center, estBR, set.bl.center, NO, &hFinder)) {
            QCPoint pred = QCTransformProject(hFinder, (double)ctx->dim - 6.5, (double)ctx->dim - 6.5);
            alignResidual = QCDist(pred, ctx->brAlign) / avgMS;
        } else if (QCTransformIsValid(ctx->baseH)) {
            QCPoint pred = QCTransformProject(ctx->baseH, (double)ctx->dim - 6.5, (double)ctx->dim - 6.5);
            alignResidual = QCDist(pred, ctx->brAlign) / avgMS;
        }
    }
    double alignScore = fmin(1.0, fmax(0.0, alignResidual / 3.0));

    ev.alignmentResidual = alignResidual;
    ev.curvature = 0.65 * fmin(1.0, rotAvg * 1.6) + 0.35 * alignScore + 0.15 * skewAvg;
    ev.perspective = 0.45 * fmin(1.0, fabs(cosTheta) * 2.0) + 0.35 * legRatioScore +
                     0.35 * aspectScore + 0.25 * sizeDiffScore + 0.15 * skewAvg;
    if (ev.curvature > 1.0) { ev.curvature = 1.0; }
    if (ev.perspective > 1.0) { ev.perspective = 1.0; }
    ev.score = 0.55 * ev.curvature + 0.45 * ev.perspective;
    ev.preferCurved = (ev.curvature >= 0.20);
    ev.needLocalMesh = (ev.curvature >= 0.34 || alignResidual >= 0.9);
    return ev;
}

/// QCProcessPatternsOnBitMatrixDetailed：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图像。
/// @param patterns 同心图案数组。
/// @param patternCount 同心图案数量。
/// @param scaleX 水平缩放比例。
/// @param scaleY 垂直缩放比例。
/// @param padOffset 白边填充偏移量。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param existing 已存在的检测结果数组。
/// @param allowRelaxed 是否允许使用放宽条件候选。
/// @param allowTier4 是否允许启用第 4 级兜底采样。
/// @param abort 取消标志指针。
/// @param parallelSets 并行候选图案集数组。
/// @param foldBudget 折叠候选预算（原子计数指针）。
/// @param outDecoded 本次新增的已解码结果数组输出指针。
/// @param outUnreadable 本次新增的未解码检测结果数组输出指针。
/// @param outRem 经可信度过滤后的残余定位图案数量输出指针。
/// @param outTotal 输入候选定位图案总数输出指针。
/// @param outMinMS 参与处理定位图案的最小模块尺寸（像素）输出指针。
/// @param outMaxMS 参与处理定位图案的最大模块尺寸（像素）输出指针。
/// @param outRemOrig 过滤后残余定位图案原始数组输出指针。
/// @param outRemCount 残余定位图案数量输出指针。
void QCProcessPatternsOnBitMatrixDetailed(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                                 QCConcentricPattern *patterns, int patternCount,
                                                 double scaleX, double scaleY, double padOffset,
                                                 QCDetectorOptions opts, NSArray<QCDetectorResult *> *existing,
                                                 BOOL allowRelaxed, BOOL allowTier4,
                                                 _Atomic BOOL *abort, BOOL parallelSets,
                                                 _Atomic int *foldBudget,
                                                 NSArray<QCDetectorResult *> * * outDecoded,
                                                 NSArray<QCDetectorResult *> * * outUnreadable,
                                                 int *outRem, int *outTotal, double *outMinMS, double *outMaxMS,
                                                 QCPoint * * outRemOrig, int *outRemCount) {
    (void)parallelSets;
    *outDecoded = @[];
    *outUnreadable = @[];
    *outRem = 0;
    *outTotal = patternCount;
    *outMinMS = 0;
    *outMaxMS = 0;
    if (outRemOrig) { *outRemOrig = NULL; }
    if (outRemCount) { *outRemCount = 0; }

    if (patternCount == 0 || patterns == NULL) { return; }

    double minMS = patterns[0].moduleSize;
    double maxMS = patterns[0].moduleSize;
    int topCheck = patternCount > 6 ? 6 : patternCount;
    for (int i = 1; i < topCheck; i++) {
        if (patterns[i].moduleSize < minMS) { minMS = patterns[i].moduleSize; }
        if (patterns[i].moduleSize > maxMS) { maxMS = patterns[i].moduleSize; }
    }
    if (scaleX > 0) {
        minMS /= scaleX;
        maxMS /= scaleX;
    }
    *outMinMS = minMS;
    *outMaxMS = maxMS;

    // 拷贝出可变图案数组
    QCConcentricPattern *pats = (QCConcentricPattern *)malloc((size_t)patternCount * sizeof(QCConcentricPattern));
    memcpy(pats, patterns, (size_t)patternCount * sizeof(QCConcentricPattern));
    int patCount = patternCount;

    // 过滤掉已经位于已解码 QR 四边形内的定位图案
    if (existing.count > 0) {
        int keep = 0;
        for (int i = 0; i < patCount; i++) {
            QCPoint origPt = QCMapPointToOrig(pats[i].center, scaleX, scaleY, padOffset);
            if (!QCPointInsideAnyDecoded(origPt, existing)) {
                pats[keep++] = pats[i];
            }
        }
        patCount = keep;
    }

    if (patCount < 2) {
        QCPoint *remOrig = NULL;
        if (patCount > 0) {
            remOrig = (QCPoint *)malloc((size_t)patCount * sizeof(QCPoint));
            for (int i = 0; i < patCount; i++) {
                remOrig[i] = QCMapPointToOrig(pats[i].center, scaleX, scaleY, padOffset);
            }
        }
        free(pats);
        *outRem = patCount;
        if (outRemOrig) { *outRemOrig = remOrig; } else { free(remOrig); }
        if (outRemCount) { *outRemCount = patCount; }
        *outDecoded = @[];
        *outUnreadable = @[];
        return;
    }

    NSMutableArray<QCDetectorResult *> *decoded = [NSMutableArray array];
    NSMutableArray<QCDetectorResult *> *unreadable = [NSMutableArray array];

    int maxTier3 = opts.multi ? 6 : 3;
    int maxTier4 = existing.count > 0 ? 1 : 2;
    int maxTPS = opts.multi ? 3 : 2;
    if (opts.effort == QCDetectorEffortFast) {
        maxTPS = opts.multi ? 1 : 1;
    }
    int tier3Tried = 0;
    int tier4Tried = 0;
    int tpsTried = 0;

    const int batchUnused = 0;
    (void)batchUnused;

    for (int peelRound = 0; peelRound < 4; peelRound++) {
        if (QCDetectorTimedOut()) { break; }
        NSUInteger decodedBefore = decoded.count;

        int strictLimit = 64;
        if (opts.multi) {
            strictLimit = patCount * 2;
            if (strictLimit < 120) { strictLimit = 120; }
            if (strictLimit > 400) { strictLimit = 400; }
        }
        QCSets sets = { NULL, 0, 0 };
        {
            int n = 0;
            QCFinderPatternSet *raw = QCGroupGenerateSets(pats, patCount, strictLimit, NO, &n);
            for (int i = 0; i < n; i++) { QCSetsAppend(&sets, raw[i]); }
            free(raw);
        }
        if (allowRelaxed && peelRound == 0 &&
            (!opts.multi || patCount < 60 || sets.count < patCount / 3)) {
            int relaxedLimit = opts.multi ? 96 : 48;
            int n = 0;
            QCFinderPatternSet *raw = QCGroupGenerateSets(pats, patCount, relaxedLimit, YES, &n);
            QCSetsAppendDedup(&sets, raw, n);
            free(raw);
        }
        if (peelRound == 0 && sets.count == 0) {
            int n = 0;
            QCFinderPatternSet *raw = QCGroupSynthesizeSets(bm, pats, patCount, &n);
            QCSetsAppendDedup(&sets, raw, n);
            free(raw);
        }

        int maxRunSets = 10;
        if (opts.multi) {
            maxRunSets = patCount * 2;
            if (maxRunSets < 120) { maxRunSets = 120; }
            if (maxRunSets > 400) { maxRunSets = 400; }
            if (allowRelaxed && patCount > 100) {
                int capNoise = QCCountDecoded(existing) > 0 ? 72 : 96;
                if (maxRunSets > capNoise) { maxRunSets = capNoise; }
            }
        }
        if (sets.count > maxRunSets) { sets.count = maxRunSets; }

        if (opts.multi && sets.count > 36) {
            int cutoff = sets.count;
            int lowCount = 0;
            int maxLow = allowRelaxed ? 36 : 48;
            double minKeepScore = allowRelaxed ? 0.95 : 0.90;
            for (int i = 0; i < sets.count; i++) {
                if (sets.items[i].score < minKeepScore) {
                    lowCount++;
                    if (lowCount > maxLow) {
                        cutoff = i;
                        break;
                    }
                }
            }
            sets.count = cutoff;
        }

        // 多码模式：时序图案交替校验通过的候选（模块网格与真实码一致）稳定排到前面，
        // 让跨码拼接的伪候选排在后面，有限时间预算内优先解码出真实码；未命中的候选仍会按原顺序处理。
        if (opts.multi && sets.count > 1) {
            int n = (int)sets.count;
            uint8_t *plaus = (uint8_t *)calloc((size_t)n, sizeof(uint8_t));
            if (plaus != NULL) {
                for (int i = 0; i < n; i++) {
                    plaus[i] = QCSetLooksLikeQR(bm, gray, sets.items[i]) ? 1 : 0;
                }
                QCFinderPatternSet *ordered = (QCFinderPatternSet *)malloc((size_t)n * sizeof(QCFinderPatternSet));
                if (ordered != NULL) {
                    int k = 0;
                    for (int i = 0; i < n; i++) { if (plaus[i]) { ordered[k++] = sets.items[i]; } }
                    for (int i = 0; i < n; i++) { if (!plaus[i]) { ordered[k++] = sets.items[i]; } }
                    memcpy(sets.items, ordered, (size_t)n * sizeof(QCFinderPatternSet));
                    free(ordered);
                }
                free(plaus);
            }
        }

        for (int si = 0; si < sets.count; si++) {
            if (QCDetectorShouldAbort(abort)) { break; }
            if (!opts.multi && decoded.count > 0) { break; }
            if (opts.maxResults > 0 && QCCountDecoded(existing) + (int)decoded.count >= opts.maxResults) { break; }

            QCFinderPatternSet set = sets.items[si];
            QCQuad estQuad = QCMapQuadToOrig(QCEstimateFinderSetQuad(set), scaleX, scaleY, padOffset);
            if (QCOverlapsAnyDecoded(estQuad, existing) || QCOverlapsAnyDecoded(estQuad, decoded)) {
                continue;
            }
            // 多码模式下跳过包住已解码码定位图案的跨码伪候选，避免每个伪候选都做整网格采样。
            if (opts.multi && (QCSetSpansDecodedFinder(estQuad, set, scaleX, scaleY, padOffset, existing) ||
                               QCSetSpansDecodedFinder(estQuad, set, scaleX, scaleY, padOffset, decoded))) {
                continue;
            }

            // Tier 1 + 2
            QCPlanarContext ctx;
            QCQuad quad = QCQuadZero();
            QCDecodeResult *res = QCSamplePlanar(gray, bm, integ, set, &ctx, &quad);
            QCQuad tier12Quad = quad;
            BOOL tier12OK = (res != nil);
            if (!tier12OK && ctx.dim >= 25 && QCTransformIsValid(ctx.baseH) && ctx.plausible) {
                QCQuad quad2 = QCQuadZero();
                QCDecodeResult *res2 = QCSampleTiledWithAlign(gray, bm, integ, set, ctx.dim, ctx.baseH,
                                                              ctx.brAlign, ctx.brAlignFound, &quad2);
                if (res2 != nil) {
                    res = res2;
                    tier12Quad = quad2;
                    tier12OK = YES;
                }
            }
            if (tier12OK) {
                QCDetectorResult *r = QCMakeDecodedResult(res, QCMapQuadToOrig(tier12Quad, scaleX, scaleY, padOffset));
                QCMergeResults(decoded, @[ r ], opts);
                continue;
            }

            // 轻量畸变证据：只调整当前候选内部 Tier 尝试顺序与 TPS 兜底门控，不做硬分类，
            // 所有既有 Tier 条件与预算保持不变，确保不削弱任何原有识别路径。
            QCDistortionEvidence evidence = QCAssessDistortionEvidence(set, &ctx);
            enum { QCTierCurved = 3, QCTierDeform = 4, QCTierFold = 5, QCTierTPS = 6 };
            int tierOrder[4] = { QCTierCurved, QCTierDeform, QCTierFold, QCTierTPS };
            if (evidence.perspective > evidence.curvature + 0.10 && evidence.perspective >= 0.30) {
                // 透视/投影变形证据更强：先尝试参数化形变反演，再回到曲面采样。
                tierOrder[0] = QCTierDeform;
                tierOrder[1] = QCTierCurved;
            } else if (evidence.curvature >= 0.30 || evidence.alignmentResidual >= 0.9) {
                // 曲率/非刚性证据更强：Coons 之后先补局部网格/TPS，再尝试形变与折叠。
                tierOrder[0] = QCTierCurved;
                tierOrder[1] = QCTierTPS;
                tierOrder[2] = QCTierDeform;
                tierOrder[3] = QCTierFold;
            }

            BOOL decodedThisSet = NO;
            for (int oi = 0; oi < 4 && !decodedThisSet; oi++) {
                int tier = tierOrder[oi];
                if (tier == QCTierCurved) {
                    // Tier 3
                    if (ctx.dim >= 21 && QCTransformIsValid(ctx.baseH) &&
                        (ctx.plausible || set.score >= 0.88) && set.score >= 0.72 && tier3Tried < maxTier3) {
                        tier3Tried++;
                        QCQuad q3 = QCQuadZero();
                        QCDecodeResult *res3 = QCSampleCurvedCoons(gray, bm, integ, set, ctx.dim, ctx.baseH, &q3);
                        if (res3 != nil) {
                            QCDetectorResult *r = QCMakeDecodedResult(res3, QCMapQuadToOrig(q3, scaleX, scaleY, padOffset));
                            QCMergeResults(decoded, @[ r ], opts);
                            decodedThisSet = YES;
                        }
                    }
                } else if (tier == QCTierDeform) {
                    // Tier 4
                    if (allowTier4 && ctx.dim >= 21 && ctx.plausible && set.score >= 0.78 && tier4Tried < maxTier4) {
                        tier4Tried++;
                        QCQuad q4 = QCQuadZero();
                        QCDecodeResult *res4 = QCSampleParametricDeform(gray, bm, integ, set, ctx.dim, ctx.baseH,
                                                                        ctx.brAlignFound, &q4);
                        if (res4 != nil) {
                            QCDetectorResult *r = QCMakeDecodedResult(res4, QCMapQuadToOrig(q4, scaleX, scaleY, padOffset));
                            QCMergeResults(decoded, @[ r ], opts);
                            decodedThisSet = YES;
                        }
                    }
                } else if (tier == QCTierFold) {
                    // Tier 5：折叠 / 折痕分段压缩反演（Balanced/Deep 生效，Fast 不增加耗时）
                    if (opts.effort >= QCDetectorEffortBalanced && ctx.dim >= 21 &&
                        set.score >= 0.72 && foldBudget != NULL && atomic_load(foldBudget) > 0 &&
                        atomic_fetch_sub(foldBudget, 1) > 0) {
                        QCQuad qf = QCQuadZero();
                        QCDecodeResult *resF = QCSampleFoldedPiecewise(gray, bm, integ, set, ctx.dim, &qf);
                        if (resF != nil) {
                            QCDetectorResult *r = QCMakeDecodedResult(resF, QCMapQuadToOrig(qf, scaleX, scaleY, padOffset));
                            QCMergeResults(decoded, @[ r ], opts);
                            decodedThisSet = YES;
                        }
                    }
                } else if (tier == QCTierTPS) {
                    // Tier 6：局部控制网格 + 正则化 TPS 强曲面兜底。
                    // 仅在存在畸变证据（或曲率/对齐残差明显）且未超时的情况下追加，不改变既有路径成本；
                    // Fast 档最多 1 次且要求更高分数，避免影响实时首帧延迟。
                    BOOL effortAllowed = (opts.effort >= QCDetectorEffortBalanced) ||
                                         (evidence.curvature >= 0.50 || evidence.alignmentResidual >= 1.5);
                    if (ctx.dim >= 21 && set.score >= 0.74 && (ctx.plausible || set.score >= 0.88) &&
                        evidence.needLocalMesh && effortAllowed &&
                        tpsTried < maxTPS && !QCDetectorTimedOut()) {
                        tpsTried++;
                        QCQuad qt = QCQuadZero();
                        QCDecodeResult *resT = QCSampleCurvedLocalTPS(gray, bm, integ, set, ctx.dim, ctx.baseH,
                                                                       ctx.brAlign, ctx.brAlignFound, &qt);
                        if (resT != nil) {
                            QCDetectorResult *r = QCMakeDecodedResult(resT, QCMapQuadToOrig(qt, scaleX, scaleY, padOffset));
                            QCMergeResults(decoded, @[ r ], opts);
                            decodedThisSet = YES;
                        }
                    }
                }
            }
            if (decodedThisSet) {
                continue;
            }

            if (opts.returnUnreadableDetections) {
                QCDetectorResult *u = [[QCDetectorResult alloc] initWithText:@""
                                                                    rawBytes:nil
                                                                        quad:estQuad
                                                                     version:0
                                                                     ecLevel:@""
                                                                 orientation:QCQuadOrientationDeg(estQuad)
                                                                     decoded:NO];
                [unreadable addObject:u];
            }
        }
        free(sets.items);
        sets.items = NULL;

        if (!opts.multi || (int)decoded.count == (int)decodedBefore || patCount < 24 ||
            (opts.maxResults > 0 && QCCountDecoded(existing) + (int)decoded.count >= opts.maxResults)) {
            break;
        }
        int beforePats = patCount;
        int keep = 0;
        for (int i = 0; i < patCount; i++) {
            QCPoint origPt = QCMapPointToOrig(pats[i].center, scaleX, scaleY, padOffset);
            if (!QCPointInsideAnyDecoded(origPt, decoded)) {
                pats[keep++] = pats[i];
            }
        }
        patCount = keep;
        if (patCount < 3 || patCount >= beforePats) { break; }
        [unreadable removeAllObjects];
    }

    // 剩余未归属定位图案
    QCPoint *remOrig = NULL;
    int remCount = 0;
    QCConcentricPattern *remPats = NULL;
    int remPatCount = 0;
    if (patCount > 0) {
        remPats = (QCConcentricPattern *)malloc((size_t)patCount * sizeof(QCConcentricPattern));
        remOrig = (QCPoint *)malloc((size_t)patCount * sizeof(QCPoint));
        for (int i = 0; i < patCount; i++) {
            QCPoint origPt = QCMapPointToOrig(pats[i].center, scaleX, scaleY, padOffset);
            if (!QCPointInsideAnyDecoded(origPt, existing) && !QCPointInsideAnyDecoded(origPt, decoded)) {
                remOrig[remCount++] = origPt;
                remPats[remPatCount++] = pats[i];
            }
        }
    }
    int rc = remCount;
    if (rc >= 2 && !QCHasPlausibleOutsidePair(remPats, remPatCount, scaleX, scaleY, padOffset, nil)) {
        rc = 0;
        free(remOrig);
        remOrig = NULL;
    }
    free(remPats);
    free(pats);

    *outDecoded = [decoded copy];
    *outUnreadable = [unreadable copy];
    *outRem = rc;
    *outTotal = patternCount;
    if (outRemOrig) {
        *outRemOrig = remOrig;
    } else {
        free(remOrig);
    }
    if (outRemCount) { *outRemCount = rc; }
}
