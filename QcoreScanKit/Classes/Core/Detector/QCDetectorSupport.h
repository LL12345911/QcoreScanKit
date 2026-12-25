//
//  QCDetectorSupport.h
//  QCore
//
//  detector 模块内部共享运行时与基础辅助声明：线程局部时间预算、结果裁剪/合并/去重、
//  坐标映射与图案任务输出结构。实现见 QCDetectorSupport.m。
//

#import "QCDetectorInternal.h"
#import <stdatomic.h>
#import "QCFinder.h"
#import <time.h>


/// 当前检测线程的截止时间（纳秒）；0 表示不限制。仅由 QCDetectAndDecodeGray 顶层入口设置与恢复。
extern _Thread_local uint64_t QCDetectorDeadlineNanos;

/// 读取单调时钟纳秒时间戳，用于检测时间预算计算。
/// @return 返回当前单调时钟时间（纳秒），不受系统时间调整影响。
FOUNDATION_EXPORT uint64_t QCDetectorNowNanos(void);

/// 判断当前检测线程是否已超过时间预算（QCDetectorDeadlineNanos 非 0 且已到期）。
/// @return 已超时返回 YES；未设置预算或未超时返回 NO。
FOUNDATION_EXPORT BOOL QCDetectorTimedOut(void);

/// 统一判断取消标记与时间预算，供采样/波前/救援循环复用。
/// @param abort 可选原子取消标记指针；为 NULL 时仅检查时间预算。
/// @return 已超时或取消标记被置位时返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCDetectorShouldAbort(_Atomic BOOL * abort);

/// 计算二维码四角（TL -> TR 边）的方向角。
/// @param q 图像坐标系下的二维码四角（0=TL, 1=TR, 2=BR, 3=BL）。
/// @return 返回 TL -> TR 边的方向角，单位度，范围 (-180, 180]。
FOUNDATION_EXPORT double QCQuadOrientationDeg(QCQuad q);

/// 判断检测结果数组中是否包含至少一个成功解码的结果。
/// @param results 检测结果数组，可为 nil。
/// @return 存在 decoded == YES 的结果返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCHasDecoded(NSArray<QCDetectorResult *> * results);

/// 统计检测结果数组中成功解码的结果数量。
/// @param results 检测结果数组，可为 nil。
/// @return 返回 decoded == YES 的结果个数。
FOUNDATION_EXPORT int QCCountDecoded(NSArray<QCDetectorResult *> * results);

/// 按检测选项裁剪结果数组：maxResults > 0 时仅保留前 maxResults 项。
/// @param results 原始结果数组。
/// @param opts 检测与解码选项；maxResults <= 0 时不裁剪。
/// @return 返回裁剪后的结果数组（可能为原数组）。
FOUNDATION_EXPORT NSArray<QCDetectorResult *> *QCTrimResults(NSArray<QCDetectorResult *> *results,
                                                              QCDetectorOptions opts);

/// 将缩放并加白边后的检测坐标映射回原始图像坐标（x / scaleX - padOffset）。
/// @param p 缩放/加边坐标系下的点。
/// @param scaleX 检测时采用的横向缩放比例（> 0；<= 0 时按 1 处理）。
/// @param scaleY 检测时采用的纵向缩放比例（> 0；<= 0 时按 1 处理）。
/// @param padOffset 检测时为图像追加的白边宽度（已按原图尺度折算）。
/// @return 返回映射后的原始图像坐标点。
FOUNDATION_EXPORT QCPoint QCMapPointToOrig(QCPoint p, double scaleX, double scaleY, double padOffset);

/// 将缩放并加白边后的四边形四角映射回原始图像坐标。
/// @param q 缩放/加边坐标系下的四边形。
/// @param scaleX 检测时采用的横向缩放比例（> 0；<= 0 时按 1 处理）。
/// @param scaleY 检测时采用的纵向缩放比例（> 0；<= 0 时按 1 处理）。
/// @param padOffset 检测时为图像追加的白边宽度（已按原图尺度折算）。
/// @return 返回映射后的原始图像坐标四边形（顶点顺序保持不变）。
FOUNDATION_EXPORT QCQuad QCMapQuadToOrig(QCQuad q, double scaleX, double scaleY, double padOffset);

/// 判断点是否落在任一已解码结果的四边形内。
/// @param p 图像坐标系下的点。
/// @param results 检测结果数组，可为 nil；仅检查 decoded == YES 的结果。
/// @return 点位于某个已解码码区内返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCPointInsideAnyDecoded(QCPoint p, NSArray<QCDetectorResult *> * results);

/// 判断四边形是否与任一已解码结果重叠（IoU > 0.30 或互相包含中心）。
/// @param q 图像坐标系下的待检查四边形。
/// @param results 检测结果数组，可为 nil；仅检查 decoded == YES 的结果。
/// @return 存在重叠的已解码结果返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCOverlapsAnyDecoded(QCQuad q, NSArray<QCDetectorResult *> * results);

/// 由解码结果与二维码四角构造已解码的检测结果对象（方向角由四角自动计算）。
/// @param dec 矩阵解码得到的 QCDecodeResult 对象。
/// @param quad 图像坐标系下的二维码四角（0=TL, 1=TR, 2=BR, 3=BL）。
/// @return 返回新构造的 QCDetectorResult 对象，decoded 为 YES。
FOUNDATION_EXPORT QCDetectorResult *QCMakeDecodedResult(QCDecodeResult *dec, QCQuad quad);

/// 由定位图案三元组估计二维码四角：以三中心张成单应并外扩约 3.5 个模块覆盖码边界。
/// @param set 定位图案三元组（TL/TR/BL 中心、模块尺寸与得分）。
/// @return 返回估计的二维码四角（TL, TR, BR, BL）；单应无效时退化为平行四边形估计。
FOUNDATION_EXPORT QCQuad QCEstimateFinderSetQuad(QCFinderPatternSet set);

/// 将新一批检测结果合并到目标数组，按空间重叠与文本去重后追加。
/// @param dst 目标结果数组（原地追加）。
/// @param extra 待合并的新结果数组，可为 nil；与已解码结果同区域且（文本相同或 IoU > 0.50）时视为重复。
/// @param opts 检测与解码选项；multi 为 NO 时相同文本在不同区域也视为重复。
FOUNDATION_EXPORT void QCMergeResults(NSMutableArray<QCDetectorResult *> *dst,
                                      NSArray<QCDetectorResult *> * extra,
                                      QCDetectorOptions opts);

/// 对未解码检测结果按空间重叠（IoU > 0.30 或包含中心）去重，并按 maxResults 裁剪。
/// @param in 未解码检测结果数组。
/// @param opts 检测与解码选项（使用 maxResults 裁剪）。
/// @return 返回去重裁剪后的新结果数组。
FOUNDATION_EXPORT NSArray<QCDetectorResult *> *QCDedupUnreadable(NSArray<QCDetectorResult *> *in,
                                                                  QCDetectorOptions opts);

/// 判断四边形是否与任一已解码结果重叠（IoU > 0.30 或包含其中心）。
/// @param q 图像坐标系下的待检查四边形。
/// @param results 检测结果数组，可为 nil；仅检查 decoded == YES 的结果。
/// @return 存在重叠的已解码结果返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCQuadOverlapsAnyDecoded(QCQuad q, NSArray<QCDetectorResult *> * results);

/// 扫描二值矩阵中的定位图案（允许外圈开放），返回由 malloc 分配的数组。
/// @param bm 二值位矩阵。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param allowTiny 是否允许极小尺寸的定位图案。
/// @param openOuter 是否允许外圈开放匹配。
/// @param outCount 输出参数，接收图案数量。
/// @return 返回由 malloc 分配的同心图案数组，调用方负责 free；无结果时为 NULL。
FOUNDATION_EXPORT QCConcentricPattern *QCFindPatternsEx(QCBitMatrix *bm, BOOL tryHarder, BOOL allowTiny,
                                                         BOOL openOuter, int *outCount);

/// 扫描二值矩阵中的定位图案（不允许外圈开放），返回由 malloc 分配的数组。
/// @param bm 二值位矩阵。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param allowTiny 是否允许极小尺寸的定位图案。
/// @param outCount 输出参数，接收图案数量。
/// @return 返回由 malloc 分配的同心图案数组，调用方负责 free；无结果时为 NULL。
FOUNDATION_EXPORT QCConcentricPattern *QCFindPatterns(QCBitMatrix *bm, BOOL tryHarder, BOOL allowTiny,
                                                       int *outCount);

/// 检查图案数组中是否存在两个位于已解码区域之外、尺度相容且间距合理的定位图案候选对。
/// @param pats 同心定位图案数组（坐标位于当前检测尺度）。
/// @param count 图案数量。
/// @param scaleX 当前检测横向缩放比例。
/// @param scaleY 当前检测纵向缩放比例。
/// @param padOffset 检测时追加的白边宽度。
/// @param results 已解码结果数组，可为 nil；位于其中的候选会被跳过。
/// @return 存在可信的未归属候选对返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCHasPlausibleOutsidePair(const QCConcentricPattern *pats, int count,
                                                 double scaleX, double scaleY,
                                                 double padOffset,
                                                 NSArray<QCDetectorResult *> * results);

/// 细节处理输出：单次图案集处理的解码结果、未解码残余定位图案及统计。
typedef struct {
    NSArray<QCDetectorResult *> *decoded;     ///< 本次处理得到的已解码结果数组。
    NSArray<QCDetectorResult *> *unreadable;  ///< 本次处理得到的未解码检测结果数组（按选项生成）。
    int rem;                                  ///< 仍在已解码区域之外的候选定位图案数量（经可信度过滤）。
    int patCount;                             ///< 输入候选定位图案总数。
    double minMS;                             ///< 输入图案中最小的模块尺寸（像素，当前检测尺度）。
    double maxMS;                             ///< 输入图案中最大的模块尺寸（像素，当前检测尺度）。
    QCPoint *remOrig;                         ///< 残余定位图案中心（原始图像坐标），malloc 内存，调用方 free。
    int remCount;                             ///< 残余定位图案中心数量（与 rem 一致）。
} QCTaskOut;

/// 构造字段清零的空 QCTaskOut（decoded/unreadable 为空数组，remOrig 为 NULL）。
/// @return 返回初始化后的任务输出结构体。
FOUNDATION_EXPORT QCTaskOut QCTaskOutEmpty(void);

/// 级联状态：跨并行恢复任务共享结果、定位图案统计与折叠反演预算。
typedef struct {
    QCDetectorOptions opts;                  ///< 本次检测使用的选项。
    NSMutableArray<QCDetectorResult *> *results;     ///< 已解码结果集合（跨任务累积）。
    NSMutableArray<QCDetectorResult *> *unreadable;  ///< 未解码检测结果集合。
    int maxPatFound;                         ///< 已观察到的最大定位图案数量（用于判断是否仍值得恢复）。
    double minMSFound;                       ///< 已发现定位图案的最小模块尺寸。
    double maxMSFound;                       ///< 已发现定位图案的最大模块尺寸。
    double decodedMinMS;                     ///< 已解码码区对应的最小模块尺寸。
    _Atomic int foldBudget;                  ///< 折叠反演总调用预算（跨并行恢复任务共享，限制失败路径额外耗时）。
} QCCascadeState;

/// 在给定二值矩阵上处理一批候选定位图案：生成三元组、按 Tier 级联采样解码、补充未解码结果并统计残余图案。
/// @param gray 可选灰度图，用于亚像素与置信度采样；可为 NULL。
/// @param bm 可选二值位矩阵，用于图案生成与采样；可为 NULL。
/// @param integ 可选积分图，用于局部阈值判断；可为 NULL。
/// @param patterns 候选定位图案数组；可为 NULL（patternCount 为 0 时直接返回）。
/// @param patternCount 候选定位图案数量。
/// @param scaleX 该矩阵相对原图的横向缩放比例（用于结果坐标映射）。
/// @param scaleY 该矩阵相对原图的纵向缩放比例（用于结果坐标映射）。
/// @param padOffset 该矩阵对应图像追加的白边宽度（原图尺度）。
/// @param opts 检测与解码选项（multi/effort/maxResults/returnUnreadableDetections 等）。
/// @param existing 已存在的检测结果（避免重复解码同一区域），可为 nil。
/// @param allowRelaxed 是否允许宽松三元组与救援候选。
/// @param allowTier4 是否允许 Tier 4/5/6（参数化形变、折叠、局部 TPS）兜底。
/// @param abort 可选原子取消标记；置位时提前结束。
/// @param parallelSets 是否并行处理三元组（当前实现保留参数以兼容调用方）。
/// @param foldBudget 可选共享折叠反演预算指针；为 NULL 时不限制或禁用折叠路径。
/// @param outDecoded 本次新增的已解码结果数组输出指针。
/// @param outUnreadable 本次新增的未解码检测结果数组输出指针。
/// @param outRem 经可信度过滤后的残余定位图案数量输出指针。
/// @param outTotal 输入候选定位图案总数输出指针。
/// @param outMinMS 参与处理定位图案的最小模块尺寸（像素）输出指针。
/// @param outMaxMS 参与处理定位图案的最大模块尺寸（像素）输出指针。
/// @param outRemOrig 可选输出，接收残余定位图案中心数组（原始图像坐标，malloc 分配，调用方 free）；无残余时为 NULL。
/// @param outRemCount 可选输出，接收残余定位图案中心数量。
FOUNDATION_EXPORT void QCProcessPatternsOnBitMatrixDetailed(
    QCGrayImage * gray, QCBitMatrix * bm, QCIntegralImage * integ,
    QCConcentricPattern * patterns, int patternCount,
    double scaleX, double scaleY, double padOffset,
    QCDetectorOptions opts, NSArray<QCDetectorResult *> * existing,
    BOOL allowRelaxed, BOOL allowTier4,
    _Atomic BOOL * abort, BOOL parallelSets,
    _Atomic int * foldBudget,
    NSArray<QCDetectorResult *> * * outDecoded,
    NSArray<QCDetectorResult *> * * outUnreadable,
    int * outRem, int * outTotal,
    double * outMinMS, double * outMaxMS,
    QCPoint * * outRemOrig, int * outRemCount);

/// 生成四周追加指定宽度白色留白的灰度图副本，避免贴边二维码因静区不足无法检测。
/// @param g 原始灰度图。
/// @param pad 四周追加的白色边界宽度（像素，>= 0）。
/// @return 返回新分配的灰度图副本；参数无效或分配失败返回 nil。
FOUNDATION_EXPORT QCGrayImage *QCPadWhiteBorder(QCGrayImage *g, int pad);

/// 执行 QR 多级检测级联：二值化、定位图案扫描、三元组采样、恢复任务与多码剥离，返回全部结果。
/// @param gray 输入灰度图。
/// @param opts 检测与解码选项（multi/effort/maxResults/timeBudgetMs/returnUnreadableDetections 等）。
/// @param padOffset 输入图像已追加的白边宽度（原图尺度）；无白边时为 0，用于坐标还原。
/// @return 返回检测结果数组（按发现顺序，已按 maxResults 裁剪）；无结果时返回空数组。
FOUNDATION_EXPORT NSArray<QCDetectorResult *> *QCRunCascade(QCGrayImage *gray, QCDetectorOptions opts,
                                                             double padOffset);


// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

#pragma mark - 时间预算

uint64_t _Thread_local QCDetectorDeadlineNanos = 0;

/// 读取单调时钟纳秒时间戳，用于检测时间预算。
uint64_t QCDetectorNowNanos(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

/// 判断当前检测是否已超过时间预算。
/// @return 已超过截止时间返回 YES，否则返回 NO。
BOOL QCDetectorTimedOut(void) {
    uint64_t deadline = QCDetectorDeadlineNanos;
    return deadline != 0 && QCDetectorNowNanos() >= deadline;
}

/// 统一判断取消标记与时间预算，供采样/波前/救援循环复用以避免重复截止检查。
/// @param abort 取消标记指针（可为 NULL）。
/// @return 已超时或收到取消标记时返回 YES，否则返回 NO。
BOOL QCDetectorShouldAbort(_Atomic BOOL *abort) {
    if (QCDetectorTimedOut()) { return YES; }
    return abort != NULL && atomic_load(abort);
}

/// 创建空的检测任务输出结构体。
/// @return 返回各字段均初始化为空/0 的任务输出结构。
QCTaskOut QCTaskOutEmpty(void) {
    QCTaskOut o;
    o.decoded = @[];
    o.unreadable = @[];
    o.rem = 0;
    o.patCount = 0;
    o.minMS = 0;
    o.maxMS = 0;
    o.remOrig = NULL;
    o.remCount = 0;
    return o;
}

#pragma mark - 基础辅助

#pragma mark - 基础辅助

/// QCQuadOrientationDeg：二维码检测相关计算。
/// @param q 四边形顶点数据。
/// @return 返回计算结果。
double QCQuadOrientationDeg(QCQuad q) {
    double dx = q.p[1].x - q.p[0].x;
    double dy = q.p[1].y - q.p[0].y;
    return atan2(dy, dx) * 180.0 / M_PI;
}

/// QCHasDecoded：二维码检测相关计算。
/// @param results 相册选择结果数组。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCHasDecoded(NSArray<QCDetectorResult *> *results) {
    for (QCDetectorResult *r in results) {
        if (r.decoded) { return YES; }
    }
    return NO;
}

/// QCCountDecoded：二维码检测相关计算。
/// @param results 相册选择结果数组。
/// @return 返回计算结果。
int QCCountDecoded(NSArray<QCDetectorResult *> *results) {
    int n = 0;
    for (QCDetectorResult *r in results) {
        if (r.decoded) { n++; }
    }
    return n;
}

/// QCTrimResults：二维码检测相关计算。
/// @param results 相册选择结果数组。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @return 返回结果数组；失败或为空时返回 nil。
NSArray<QCDetectorResult *> *QCTrimResults(NSArray<QCDetectorResult *> *results, QCDetectorOptions opts) {
    if (opts.maxResults > 0 && (int)results.count > opts.maxResults) {
        return [results subarrayWithRange:NSMakeRange(0, (NSUInteger)opts.maxResults)];
    }
    return results;
}

/// QCMapPointToOrig：二维码检测相关计算。
/// @param p 输入点。
/// @param scaleX 水平缩放比例。
/// @param scaleY 垂直缩放比例。
/// @param padOffset 白边填充偏移量。
/// @return 返回计算结果结构体。
QCPoint QCMapPointToOrig(QCPoint p, double scaleX, double scaleY, double padOffset) {
    return QCPointMake(p.x / scaleX - padOffset, p.y / scaleY - padOffset);
}

/// QCMapQuadToOrig：二维码检测相关计算。
/// @param q 四边形顶点数据。
/// @param scaleX 水平缩放比例。
/// @param scaleY 垂直缩放比例。
/// @param padOffset 白边填充偏移量。
/// @return 返回计算结果结构体。
QCQuad QCMapQuadToOrig(QCQuad q, double scaleX, double scaleY, double padOffset) {
    QCQuad out = {0};
    for (int i = 0; i < 4; i++) {
        out.p[i] = QCMapPointToOrig(q.p[i], scaleX, scaleY, padOffset);
    }
    return out;
}

/// QCPointInsideAnyDecoded：二维码检测相关计算。
/// @param p 输入点。
/// @param results 相册选择结果数组。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCPointInsideAnyDecoded(QCPoint p, NSArray<QCDetectorResult *> *results) {
    if (results == nil) { return NO; }
    for (QCDetectorResult *r in results) {
        if (r.decoded && QCQuadContainsPoint(r.quad, p)) { return YES; }
    }
    return NO;
}

/// QCOverlapsAnyDecoded：二维码检测相关计算。
/// @param q 四边形顶点数据。
/// @param results 相册选择结果数组。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCOverlapsAnyDecoded(QCQuad q, NSArray<QCDetectorResult *> *results) {
    QCPoint c = QCQuadCenter(q);
    if (results == nil) { return NO; }
    for (QCDetectorResult *r in results) {
        if (!r.decoded) { continue; }
        if (QCQuadPolygonIoU(q, r.quad) > 0.30 || QCQuadContainsPoint(r.quad, c) ||
            QCQuadContainsPoint(q, QCQuadCenter(r.quad))) {
            return YES;
        }
    }
    return NO;
}

/// QCMakeDecodedResult：二维码检测相关计算。
/// @param dec 底层解码结果。
/// @param quad 二维码四角坐标。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCDetectorResult *QCMakeDecodedResult(QCDecodeResult *dec, QCQuad quad) {
    return [[QCDetectorResult alloc] initWithText:dec.text
                                         rawBytes:dec.rawBytes
                                             quad:quad
                                          version:dec.version
                                          ecLevel:dec.ecLevel
                                      orientation:QCQuadOrientationDeg(quad)
                                          decoded:YES];
}

/// QCEstimateFinderSetQuad：二维码检测相关计算。
/// @param set 查找器图案集合体。
/// @return 返回计算结果结构体。
QCQuad QCEstimateFinderSetQuad(QCFinderPatternSet set) {
    QCPoint estBR = QCPointAdd(QCPointSub(set.tr.center, set.tl.center), set.bl.center);
    QCTransform h = QCTransformSquareToQuadrilateral(set.tl.center, set.tr.center, estBR, set.bl.center);
    if (!QCTransformIsValid(h)) {
        return QCQuadMake(set.tl.center, set.tr.center, estBR, set.bl.center);
    }
    double d = QCDist(set.tl.center, set.tr.center);
    double ms = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;
    if (d <= 0 || ms <= 0) {
        return QCQuadMake(set.tl.center, set.tr.center, estBR, set.bl.center);
    }
    double pad = 3.5 * ms / d;
    return QCQuadMake(QCTransformProject(h, -pad, -pad), QCTransformProject(h, 1 + pad, -pad),
                      QCTransformProject(h, 1 + pad, 1 + pad), QCTransformProject(h, -pad, 1 + pad));
}

/// QCMergeResults：二维码检测相关计算。
/// @param dst 输出缓冲区或目标数组。
/// @param incoming 待合并的新检测结果数组。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
void QCMergeResults(NSMutableArray<QCDetectorResult *> *dst,
                           NSArray<QCDetectorResult *> *incoming, QCDetectorOptions opts) {
    for (QCDetectorResult *cand in incoming) {
        BOOL dup = NO;
        for (QCDetectorResult *ex in dst) {
            if (!ex.decoded || !cand.decoded) { continue; }
            double iou = QCQuadPolygonIoU(ex.quad, cand.quad);
            BOOL sameRegion = iou > 0.30 || QCQuadContainsPoint(ex.quad, QCQuadCenter(cand.quad)) ||
                              QCQuadContainsPoint(cand.quad, QCQuadCenter(ex.quad));
            if (sameRegion && ([ex.text isEqualToString:cand.text] || iou > 0.50)) {
                dup = YES;
                break;
            }
            if (!opts.multi && [ex.text isEqualToString:cand.text]) {
                dup = YES;
                break;
            }
        }
        if (!dup) { [dst addObject:cand]; }
    }
}

/// QCDedupUnreadable：二维码检测相关计算。
/// @param in 输入数据。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @return 返回结果数组；失败或为空时返回 nil。
NSArray<QCDetectorResult *> *QCDedupUnreadable(NSArray<QCDetectorResult *> *in, QCDetectorOptions opts) {
    NSMutableArray<QCDetectorResult *> *out = [NSMutableArray array];
    for (QCDetectorResult *cand in in) {
        BOOL dup = NO;
        for (QCDetectorResult *ex in out) {
            if (QCQuadPolygonIoU(ex.quad, cand.quad) > 0.30 || QCQuadContainsPoint(ex.quad, QCQuadCenter(cand.quad))) {
                dup = YES;
                break;
            }
        }
        if (!dup) { [out addObject:cand]; }
    }
    return QCTrimResults(out, opts);
}

/// QCQuadOverlapsAnyDecoded：二维码检测相关计算。
/// @param q 四边形顶点数据。
/// @param results 相册选择结果数组。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCQuadOverlapsAnyDecoded(QCQuad q, NSArray<QCDetectorResult *> *results) {
    if (results == nil) { return NO; }
    for (QCDetectorResult *r in results) {
        if (!r.decoded) { continue; }
        if (QCQuadPolygonIoU(q, r.quad) > 0.30 || QCQuadContainsPoint(r.quad, QCQuadCenter(q))) {
            return YES;
        }
    }
    return NO;
}

/// QCFindPatternsEx：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param allowTiny 是否允许极小的定位图案。
/// @param openOuter 是否允许外圈开放。
/// @param outCount 输出结果数量指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCConcentricPattern *QCFindPatternsEx(QCBitMatrix *bm, BOOL tryHarder, BOOL allowTiny, BOOL openOuter, int *outCount) {
    QCConcentricPattern *p = NULL;
    int n = 0;
    QCFinderScanPatterns(bm, tryHarder, allowTiny, openOuter, &p, &n);
    *outCount = n;
    return p;
}

/// QCFindPatterns：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param allowTiny 是否允许极小的定位图案。
/// @param outCount 输出结果数量指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCConcentricPattern *QCFindPatterns(QCBitMatrix *bm, BOOL tryHarder, BOOL allowTiny, int *outCount) {
    return QCFindPatternsEx(bm, tryHarder, allowTiny, NO, outCount);
}

/// QCHasPlausibleOutsidePair：二维码检测相关计算。
/// @param pats 同心图案数组。
/// @param count 数量。
/// @param scaleX 水平缩放比例。
/// @param scaleY 垂直缩放比例。
/// @param padOffset 白边填充偏移量。
/// @param results 相册选择结果数组。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCHasPlausibleOutsidePair(const QCConcentricPattern *pats, int count, double scaleX, double scaleY,
                                      double padOffset, NSArray<QCDetectorResult *> *results) {
    if (count <= 0) { return NO; }
    QCPoint *outPts = (QCPoint *)malloc((size_t)count * sizeof(QCPoint));
    double *outMS = (double *)malloc((size_t)count * sizeof(double));
    int outCount = 0;
    double invSX = 1.0;
    if (scaleX > 0) { invSX = 1.0 / scaleX; }
    BOOL result = NO;
    for (int i = 0; i < count && !result; i++) {
        QCConcentricPattern p = pats[i];
        QCPoint origPt = QCMapPointToOrig(p.center, scaleX, scaleY, padOffset);
        if (QCPointInsideAnyDecoded(origPt, results)) { continue; }
        double ms = p.moduleSize * invSX;
        for (int j = 0; j < outCount; j++) {
            double minM = fmin(ms, outMS[j]);
            double maxM = fmax(ms, outMS[j]);
            if (minM > 0 && maxM <= minM * 2.6) {
                double d = QCDist(origPt, outPts[j]);
                if (d >= minM * 10.0 && d <= maxM * 250.0) {
                    result = YES;
                    break;
                }
            }
        }
        outPts[outCount] = origPt;
        outMS[outCount] = ms;
        outCount++;
    }
    free(outPts);
    free(outMS);
    return result;
}
