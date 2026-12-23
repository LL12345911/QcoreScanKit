//
//  QCDetector.m
//  QCore
//
//  QR 检测/解码多级流水线（对应 Go 版 qcore/internal/detector/detector.go）：
//  快速路径 -> 降采样金字塔 -> 低对比度/反色波前 -> 放大金字塔 -> 逐图案剥离与多码去重。
//

#import "QCSamplerInternal.h"
#import "QCAlignment.h"
#import "QCFinder.h"
#import "QCGroup.h"
#import "QCSamplerPlanar.h"
#import "QCSamplerTiled.h"
#import "QCSamplerCurved.h"
#import "QCSamplerDeform.h"
#import <stdatomic.h>
#import <time.h>

/// 当前检测线程的截止时间（纳秒）；0 表示不限制。仅由 QCDetectAndDecodeGray 顶层入口设置与恢复。
static _Thread_local uint64_t QCDetectorDeadlineNanos = 0;

/// 读取单调时钟纳秒时间戳，用于检测时间预算。
/// @return 当前单调时钟纳秒数。
static inline uint64_t QCDetectorNowNanos(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

/// 判断当前检测是否已超过时间预算。
/// @return YES 表示预算已耗尽。
static inline BOOL QCDetectorTimedOut(void) {
    uint64_t deadline = QCDetectorDeadlineNanos;
    return deadline != 0 && QCDetectorNowNanos() >= deadline;
}

/// 统一判断取消标记与时间预算，供采样/波前/救援循环复用以避免重复截止检查。
/// @param abort 可选的原子取消标记。
/// @return YES 表示应中止当前循环或任务。
static inline BOOL QCDetectorShouldAbort(_Atomic BOOL *abort) {
    if (QCDetectorTimedOut()) { return YES; }
    return abort != NULL && atomic_load(abort);
}

#pragma mark - 结果类型

@interface QCDetectorResult ()
@property (nonatomic, readwrite, copy) NSString *text;
@property (nonatomic, readwrite, copy, nullable) NSData *rawBytes;
@property (nonatomic, readwrite) QCQuad quad;
@property (nonatomic, readwrite) int version;
@property (nonatomic, readwrite, copy) NSString *ecLevel;
@property (nonatomic, readwrite) double orientation;
@property (nonatomic, readwrite) BOOL decoded;
@end

@implementation QCDetectorResult
/// 使用指定参数初始化对象实例。
/// @param text 输入文本。
/// @param rawBytes 原始字节数据。
/// @param quad 二维码四角坐标。
/// @param version 二维码版本号（1..40）。
/// @param ecLevel 纠错等级。
/// @param orientation 方向角（度）。
/// @param decoded 是否已成功解码。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *)rawBytes
                        quad:(QCQuad)quad
                     version:(int)version
                     ecLevel:(NSString *)ecLevel
                 orientation:(double)orientation
                     decoded:(BOOL)decoded {
    self = [super init];
    if (self) {
        _text = [text copy];
        _rawBytes = [rawBytes copy];
        _quad = quad;
        _version = version;
        _ecLevel = [ecLevel copy];
        _orientation = orientation;
        _decoded = decoded;
    }
    return self;
}
@end

@implementation NSValue (QCDetector)
/// 执行 qc_valueWithConcentricPattern: 对应的业务逻辑。
/// @param pattern 同心图案数据。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
+ (NSValue *)qc_valueWithConcentricPattern:(QCConcentricPattern)pattern {
    return [NSValue valueWithBytes:&pattern objCType:@encode(QCConcentricPattern)];
}
/// 执行 qc_concentricPatternValue 对应的业务逻辑。
/// @return 返回计算结果结构体。
- (QCConcentricPattern)qc_concentricPatternValue {
    QCConcentricPattern p;
    [self getValue:&p size:sizeof(p)];
    return p;
}
/// 执行 qc_valueWithFinderPatternSet: 对应的业务逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
+ (NSValue *)qc_valueWithFinderPatternSet:(QCFinderPatternSet)set {
    return [NSValue valueWithBytes:&set objCType:@encode(QCFinderPatternSet)];
}
/// 执行 qc_finderPatternSetValue 对应的业务逻辑。
/// @return 返回计算结果结构体。
- (QCFinderPatternSet)qc_finderPatternSetValue {
    QCFinderPatternSet s;
    [self getValue:&s size:sizeof(s)];
    return s;
}
@end

#pragma mark - 基础辅助

/// QCQuadOrientationDeg：二维码检测相关计算。
/// @param q 四边形顶点数据。
/// @return 返回计算结果。
static double QCQuadOrientationDeg(QCQuad q) {
    double dx = q.p[1].x - q.p[0].x;
    double dy = q.p[1].y - q.p[0].y;
    return atan2(dy, dx) * 180.0 / M_PI;
}

/// QCHasDecoded：二维码检测相关计算。
/// @param results 相册选择结果数组。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static BOOL QCHasDecoded(NSArray<QCDetectorResult *> *results) {
    for (QCDetectorResult *r in results) {
        if (r.decoded) { return YES; }
    }
    return NO;
}

/// QCCountDecoded：二维码检测相关计算。
/// @param results 相册选择结果数组。
/// @return 返回计算结果。
static int QCCountDecoded(NSArray<QCDetectorResult *> *results) {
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
static NSArray<QCDetectorResult *> *QCTrimResults(NSArray<QCDetectorResult *> *results, QCDetectorOptions opts) {
    if (opts.maxResults > 0 && (int)results.count > opts.maxResults) {
        return [results subarrayWithRange:NSMakeRange(0, (NSUInteger)opts.maxResults)];
    }
    return results;
}

/// QCMapPointToOrig：二维码检测相关计算。
/// @param p 输入点。
/// @param scaleX 参数 scaleX，用于控制当前方法的处理逻辑。
/// @param scaleY 参数 scaleY，用于控制当前方法的处理逻辑。
/// @param padOffset 参数 padOffset，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
static QCPoint QCMapPointToOrig(QCPoint p, double scaleX, double scaleY, double padOffset) {
    return QCPointMake(p.x / scaleX - padOffset, p.y / scaleY - padOffset);
}

/// QCMapQuadToOrig：二维码检测相关计算。
/// @param q 四边形顶点数据。
/// @param scaleX 参数 scaleX，用于控制当前方法的处理逻辑。
/// @param scaleY 参数 scaleY，用于控制当前方法的处理逻辑。
/// @param padOffset 参数 padOffset，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
static QCQuad QCMapQuadToOrig(QCQuad q, double scaleX, double scaleY, double padOffset) {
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
static BOOL QCPointInsideAnyDecoded(QCPoint p, NSArray<QCDetectorResult *> *results) {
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
static BOOL QCOverlapsAnyDecoded(QCQuad q, NSArray<QCDetectorResult *> *results) {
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
/// @param dec 参数 dec，用于控制当前方法的处理逻辑。
/// @param quad 二维码四角坐标。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static QCDetectorResult *QCMakeDecodedResult(QCDecodeResult *dec, QCQuad quad) {
    return [[QCDetectorResult alloc] initWithText:dec.text
                                         rawBytes:dec.rawBytes
                                             quad:quad
                                          version:dec.version
                                          ecLevel:dec.ecLevel
                                      orientation:QCQuadOrientationDeg(quad)
                                          decoded:YES];
}

/// QCEstimateFinderSetQuad：二维码检测相关计算。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
static QCQuad QCEstimateFinderSetQuad(QCFinderPatternSet set) {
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
/// @param incoming 参数 incoming，用于控制当前方法的处理逻辑。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
static void QCMergeResults(NSMutableArray<QCDetectorResult *> *dst,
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
static NSArray<QCDetectorResult *> *QCDedupUnreadable(NSArray<QCDetectorResult *> *in, QCDetectorOptions opts) {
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
static BOOL QCQuadOverlapsAnyDecoded(QCQuad q, NSArray<QCDetectorResult *> *results) {
    if (results == nil) { return NO; }
    for (QCDetectorResult *r in results) {
        if (!r.decoded) { continue; }
        if (QCQuadPolygonIoU(q, r.quad) > 0.30 || QCQuadContainsPoint(r.quad, QCQuadCenter(q))) {
            return YES;
        }
    }
    return NO;
}

typedef struct {
    QCFinderPatternSet *items;
    int count;
    int cap;
} QCSets;

/// QCSetsAppend：二维码检测相关计算。
/// @param s 标量系数。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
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
/// @param base 参数 base，用于控制当前方法的处理逻辑。
/// @param extra 参数 extra，用于控制当前方法的处理逻辑。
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

/// QCFindPatternsEx：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param allowTiny 是否允许极小的定位图案。
/// @param openOuter 是否允许外圈开放。
/// @param outCount 输出结果数量指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static QCConcentricPattern *QCFindPatternsEx(QCBitMatrix *bm, BOOL tryHarder, BOOL allowTiny, BOOL openOuter, int *outCount) {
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
static QCConcentricPattern *QCFindPatterns(QCBitMatrix *bm, BOOL tryHarder, BOOL allowTiny, int *outCount) {
    return QCFindPatternsEx(bm, tryHarder, allowTiny, NO, outCount);
}

/// QCHasPlausibleOutsidePair：二维码检测相关计算。
/// @param pats 参数 pats，用于控制当前方法的处理逻辑。
/// @param count 数量。
/// @param scaleX 参数 scaleX，用于控制当前方法的处理逻辑。
/// @param scaleY 参数 scaleY，用于控制当前方法的处理逻辑。
/// @param padOffset 参数 padOffset，用于控制当前方法的处理逻辑。
/// @param results 相册选择结果数组。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static BOOL QCHasPlausibleOutsidePair(const QCConcentricPattern *pats, int count, double scaleX, double scaleY,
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

#pragma mark - 细节处理输出

typedef struct {
    NSArray<QCDetectorResult *> *decoded;
    NSArray<QCDetectorResult *> *unreadable;
    int rem;
    int patCount;
    double minMS;
    double maxMS;
    QCPoint *remOrig; // malloc 内存，调用方 free
    int remCount;
} QCTaskOut;

/// QCTaskOutEmpty：二维码检测相关计算。
/// @return 返回计算结果结构体。
static QCTaskOut QCTaskOutEmpty(void) {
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
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param patterns 同心图案数组。
/// @param patternCount 数量参数 patternCount。
/// @param scaleX 参数 scaleX，用于控制当前方法的处理逻辑。
/// @param scaleY 参数 scaleY，用于控制当前方法的处理逻辑。
/// @param padOffset 参数 padOffset，用于控制当前方法的处理逻辑。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param existing 参数 existing，用于控制当前方法的处理逻辑。
/// @param allowRelaxed 布尔开关 allowRelaxed，控制对应行为是否启用。
/// @param allowTier4 布尔开关 allowTier4，控制对应行为是否启用。
/// @param abort 参数 abort，用于控制当前方法的处理逻辑。
/// @param parallelSets 参数 parallelSets，用于控制当前方法的处理逻辑。
/// @param outDecoded 输出参数 outDecoded，用于接收处理结果。
/// @param outUnreadable 输出参数 outUnreadable，用于接收处理结果。
/// @param outRem 输出参数 outRem，用于接收处理结果。
/// @param outTotal 输出参数 outTotal，用于接收处理结果。
/// @param outMinMS 输出参数 outMinMS，用于接收处理结果。
/// @param outMaxMS 输出参数 outMaxMS，用于接收处理结果。
/// @param outRemOrig 输出参数 outRemOrig，用于接收处理结果。
/// @param outRemCount 输出参数 outRemCount，用于接收处理结果。
static void QCProcessPatternsOnBitMatrixDetailed(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                                 QCConcentricPattern *patterns, int patternCount,
                                                 double scaleX, double scaleY, double padOffset,
                                                 QCDetectorOptions opts, NSArray<QCDetectorResult *> *existing,
                                                 BOOL allowRelaxed, BOOL allowTier4,
                                                 _Atomic BOOL *abort, BOOL parallelSets,
                                                 _Atomic int *foldBudget,
                                                 NSArray<QCDetectorResult *> *_Nullable *_Nonnull outDecoded,
                                                 NSArray<QCDetectorResult *> *_Nullable *_Nonnull outUnreadable,
                                                 int *outRem, int *outTotal, double *outMinMS, double *outMaxMS,
                                                 QCPoint *_Nullable *_Nullable outRemOrig, int *outRemCount) {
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

#pragma mark - 级联状态与包装

typedef struct {
    QCDetectorOptions opts;
    NSMutableArray<QCDetectorResult *> *results;
    NSMutableArray<QCDetectorResult *> *unreadable;
    int maxPatFound;
    double minMSFound;
    double maxMSFound;
    double decodedMinMS;
    _Atomic int foldBudget;     ///< 折叠反演总调用预算（跨并行恢复任务共享，限制失败路径额外耗时）
} QCCascadeState;

/// QCCascadeDone：二维码检测相关计算。
/// @param st 参数 st，用于控制当前方法的处理逻辑。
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
/// @param st 参数 st，用于控制当前方法的处理逻辑。
/// @param dec 参数 dec，用于控制当前方法的处理逻辑。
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
/// @param st 参数 st，用于控制当前方法的处理逻辑。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param bm 二值位矩阵。
/// @param ii 参数 ii，用于控制当前方法的处理逻辑。
/// @param scaleX 参数 scaleX，用于控制当前方法的处理逻辑。
/// @param scaleY 参数 scaleY，用于控制当前方法的处理逻辑。
/// @param padOffset 参数 padOffset，用于控制当前方法的处理逻辑。
/// @param existing 参数 existing，用于控制当前方法的处理逻辑。
/// @param allowRelaxed 布尔开关 allowRelaxed，控制对应行为是否启用。
/// @param allowTier4 布尔开关 allowTier4，控制对应行为是否启用。
/// @param tryHarderScan 参数 tryHarderScan，用于控制当前方法的处理逻辑。
/// @param allowTiny 是否允许极小的定位图案。
/// @param abort 参数 abort，用于控制当前方法的处理逻辑。
/// @param parallelSets 参数 parallelSets，用于控制当前方法的处理逻辑。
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
/// @param st 参数 st，用于控制当前方法的处理逻辑。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param bm 二值位矩阵。
/// @param ii 参数 ii，用于控制当前方法的处理逻辑。
/// @param scaleX 参数 scaleX，用于控制当前方法的处理逻辑。
/// @param scaleY 参数 scaleY，用于控制当前方法的处理逻辑。
/// @param padOffset 参数 padOffset，用于控制当前方法的处理逻辑。
/// @param existing 参数 existing，用于控制当前方法的处理逻辑。
/// @param allowRelaxed 布尔开关 allowRelaxed，控制对应行为是否启用。
/// @param allowTier4 布尔开关 allowTier4，控制对应行为是否启用。
/// @param tryHarderScan 参数 tryHarderScan，用于控制当前方法的处理逻辑。
/// @param allowTiny 是否允许极小的定位图案。
/// @param abort 参数 abort，用于控制当前方法的处理逻辑。
/// @param parallelSets 参数 parallelSets，用于控制当前方法的处理逻辑。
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
/// @param st 参数 st，用于控制当前方法的处理逻辑。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param ii 参数 ii，用于控制当前方法的处理逻辑。
/// @param bm 二值位矩阵。
/// @param sx 参数 sx，用于控制当前方法的处理逻辑。
/// @param sy 参数 sy，用于控制当前方法的处理逻辑。
/// @param padOffset 参数 padOffset，用于控制当前方法的处理逻辑。
/// @param allowRelaxed 布尔开关 allowRelaxed，控制对应行为是否启用。
/// @param allowTier4 布尔开关 allowTier4，控制对应行为是否启用。
/// @param tryHarderScan 参数 tryHarderScan，用于控制当前方法的处理逻辑。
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
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param pad 参数 pad，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static QCGrayImage *QCPadWhiteBorder(QCGrayImage *g, int pad) {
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
/// @param padOffset 参数 padOffset，用于控制当前方法的处理逻辑。
/// @return 返回结果数组；失败或为空时返回 nil。
static NSArray<QCDetectorResult *> *QCRunCascade(QCGrayImage *gray, QCDetectorOptions opts, double padOffset) {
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

#pragma mark - 顶层入口

/// 快速判断输入是否近似均匀随机噪声：相邻像素几乎无平滑区域、平均差分高且直方图平坦。
/// 该预筛只过滤纯噪声类无码画面，避免 Deep 档在随机噪声上执行大量无效定位图案候选。
/// @param gray 输入灰度图。
/// @return YES 表示高度疑似纯噪声，可安全跳过检测。
static BOOL QCDetectorLooksLikePureNoise(QCGrayImage *gray) {
    if (gray == nil || gray.width < 16 || gray.height < 16) {
        return NO;
    }
    int w = gray.width;
    int h = gray.height;
    const int win = 64;
    long bins[16] = {0};
    long total = 0;
    long pairs = 0;
    long smooth = 0;
    double diffSum = 0.0;
    const uint8_t *pix = gray.pix;
    int stride = w;
    // 按 64x64 全分辨率窗口覆盖整图：纯噪声窗口平滑比例均很低；
    // 任一窗口出现明显平滑区域（二维码局部结构、模块块或文字）即不做预筛，避免误杀局部码。
    for (int wy = 0; wy < h; wy += win) {
        int yEnd = (wy + win < h) ? (wy + win) : h;
        for (int wx = 0; wx < w; wx += win) {
            int xEnd = (wx + win < w) ? (wx + win) : w;
            long localPairs = 0;
            long localSmooth = 0;
            for (int y = wy; y < yEnd; y++) {
                const uint8_t *row = pix + (size_t)y * (size_t)stride;
                const uint8_t *nextRow = (y + 1 < yEnd) ? (row + (size_t)stride) : NULL;
                for (int x = wx; x < xEnd; x++) {
                    uint8_t v = row[x];
                    bins[v >> 4]++;
                    total++;
                    if (x + 1 < xEnd) {
                        int d = ABS((int)v - (int)row[x + 1]);
                        diffSum += d;
                        pairs++;
                        localPairs++;
                        if (d <= 8) { smooth++; localSmooth++; }
                    }
                    if (nextRow != NULL) {
                        int d = ABS((int)v - (int)nextRow[x]);
                        diffSum += d;
                        pairs++;
                        localPairs++;
                        if (d <= 8) { smooth++; localSmooth++; }
                    }
                }
            }
            if (localPairs >= 64 && (double)localSmooth / (double)localPairs >= 0.20) {
                return NO;
            }
        }
    }
    if (pairs < 500 || total < 500) {
        return NO;
    }
    long maxBin = 0;
    for (int i = 0; i < 16; i++) {
        if (bins[i] > maxBin) { maxBin = bins[i]; }
    }
    double smoothFrac = (double)smooth / (double)pairs;
    double meanDiff = diffSum / (double)pairs;
    double maxBinFrac = (double)maxBin / (double)total;
    return smoothFrac < 0.12 && meanDiff > 40.0 && maxBinFrac < 0.12;
}

/// QCDetectAndDecodeGray：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @return 返回结果数组；失败或为空时返回 nil。
static NSArray<QCDetectorResult *> *QCDetectAndDecodeGrayUnbudgeted(QCGrayImage *gray, QCDetectorOptions opts) {
    if (QCDetectorLooksLikePureNoise(gray)) {
        return @[];
    }
    if (opts.pureBarcode) {
        int minwh = gray.width < gray.height ? gray.width : gray.height;
        int pad = minwh / 8;
        if (pad < 12) { pad = 12; }
        QCGrayImage *padded = QCPadWhiteBorder(gray, pad);
        NSArray<QCDetectorResult *> *res = QCRunCascade(padded, opts, (double)pad);
        if (res.count > 0 || QCDetectorTimedOut()) { return res; }
    }

    NSArray<QCDetectorResult *> *results = QCRunCascade(gray, opts, 0);
    if (QCHasDecoded(results)) { return results; }
    if (QCDetectorTimedOut()) { return results; }

    // 均匀画面不可能包含定位图案
    BOOL varied = NO;
    const uint8_t *pix = gray.pix;
    int total = gray.width * gray.height;
    if (total > 0) {
        uint8_t p0 = pix[0];
        for (int i = 1; i < total; i++) {
            if (pix[i] != p0) { varied = YES; break; }
        }
    }
    if (!varied) { return results; }

    QCBitMatrix *bm = QCGlobalOtsuBinarizer(gray);
    for (int inv = 0; inv < 2; inv++) {
        if (QCDetectorTimedOut()) { break; }
        BOOL inverted = inv == 1;
        if (inverted) { [bm invertBits]; }
        int patsCount = 0;
        // 与 Go 版一致：Otsu 反色回退扫描启用 openOuter，避免外圈与背景合并导致漏检。
        QCConcentricPattern *pats = QCFindPatternsEx(bm, NO, NO, YES, &patsCount);
        if (patsCount < 3) {
            free(pats);
            continue;
        }
        QCGrayImage *g = inverted ? [gray invertedImage] : gray;
        QCCascadeState st;
        st.opts = opts;
        st.results = [NSMutableArray array];
        st.unreadable = [NSMutableArray array];
        st.maxPatFound = 0;
        st.minMSFound = 1e9;
        st.maxMSFound = 0;
        st.decodedMinMS = 1e9;
        atomic_init(&st.foldBudget, 2);
        NSArray *dec = nil, *un = nil;
        int r = 0, totalP = 0, remCount = 0;
        double minMS = 0, maxMS = 0;
        QCPoint *remOrig = NULL;
        QCProcessPatternsOnBitMatrixDetailed(g, bm, nil, pats, patsCount, 1.0, 1.0, 0, opts, nil,
                                             NO, NO, NULL, YES, &st.foldBudget,
                                             &dec, &un, &r, &totalP, &minMS, &maxMS, &remOrig, &remCount);
        free(remOrig);
        free(pats);
        if (QCHasDecoded(dec)) {
            return QCTrimResults(dec, opts);
        }
    }
    return results;
}

/// QCDetectAndDecodeGray：二维码检测与解码顶层入口；按 opts.timeBudgetMs 设置线程局部截止时间。
/// @param gray 预提取的灰度图像。
/// @param opts 检测与解码选项。
/// @return 返回检测结果数组；无结果返回空数组。
NSArray<QCDetectorResult *> *QCDetectAndDecodeGray(QCGrayImage *gray, QCDetectorOptions opts) {
    if (gray == nil || gray.width <= 0 || gray.height <= 0) { return @[]; }
    uint64_t previousDeadline = QCDetectorDeadlineNanos;
    if (opts.timeBudgetMs > 0.0) {
        double nanos = opts.timeBudgetMs * 1000000.0;
        if (nanos > (double)UINT64_MAX / 2.0) { nanos = (double)(UINT64_MAX / 2); }
        QCDetectorDeadlineNanos = QCDetectorNowNanos() + (uint64_t)nanos;
    } else {
        QCDetectorDeadlineNanos = 0;
    }
    NSArray<QCDetectorResult *> *results = QCDetectAndDecodeGrayUnbudgeted(gray, opts);
    QCDetectorDeadlineNanos = previousDeadline;
    return results;
}

/// QCDetectAndDecodeCGImage：二维码检测相关计算。
/// @param image 输入图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @return 返回结果数组；失败或为空时返回 nil。
NSArray<QCDetectorResult *> *QCDetectAndDecodeCGImage(CGImageRef image, QCDetectorOptions opts) {
    if (image == NULL) { return @[]; }
    QCGrayImage *gray = [QCGrayImage imageFromCGImage:image mode:QCChannelLuma];
    return QCTrimResults(QCDetectAndDecodeGray(gray, opts), opts);
}
