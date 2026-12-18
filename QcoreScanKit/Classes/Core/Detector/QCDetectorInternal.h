//
//  QCDetectorInternal.h
//  QCore
//
//  detector 模块内部共享声明。
//

#import "QCDetector.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 通用辅助

/// 投影函数块：模块坐标 (u, v) -> 图像坐标。
typedef QCPoint (^QCProjection)(double u, double v);

/// 动态图案数组（含去重合并语义，对应 addPatternDeduplicated）。
typedef struct {
    QCConcentricPattern * _Nullable items;
    int count;
    int cap;
} QCPatternBuffer;

FOUNDATION_EXPORT void QCPatternBufferInit(QCPatternBuffer *buf);
FOUNDATION_EXPORT void QCPatternBufferFree(QCPatternBuffer *buf);
FOUNDATION_EXPORT void QCPatternBufferAppendDedup(QCPatternBuffer *buf, QCConcentricPattern pat);

static inline BOOL QCDetectorInBounds(QCBitMatrix *bm, int x, int y) {
    return x >= 0 && y >= 0 && x < bm.width && y < bm.height;
}

static inline int QCClampInt(int v, int lo, int hi) {
    if (v < lo) { return lo; }
    if (v > hi) { return hi; }
    return v;
}

static inline double QCDist(QCPoint a, QCPoint b) {
    return hypot(a.x - b.x, a.y - b.y);
}

static inline double QCDistSq(QCPoint a, QCPoint b) {
    double dx = a.x - b.x;
    double dy = a.y - b.y;
    return dx * dx + dy * dy;
}

static inline QCPoint QCNormalizePoint(QCPoint v) {
    double l = hypot(v.x, v.y);
    if (l < 1e-9) { return QCPointZero(); }
    return QCPointMake(v.x / l, v.y / l);
}

/// QCDirection 的单位步长向量。
static inline void QCDirectionDelta(QCDirection d, int *outDX, int *outDY) {
    switch (d) {
        case QCDirRight: *outDX = 1; *outDY = 0; break;
        case QCDirDown:  *outDX = 0; *outDY = 1; break;
        case QCDirLeft:  *outDX = -1; *outDY = 0; break;
        default:         *outDX = 0; *outDY = -1; break;
    }
}

/// 反向方向（TurnBack）。
static inline QCDirection QCDirectionTurnBack(QCDirection d) {
    return (QCDirection)(((int)d + 2) % 4);
}

#pragma mark - finder 内部

/// 扫描定位图案（返回 malloc 内存，调用方 free）。
FOUNDATION_EXPORT void QCFinderScanPatterns(QCBitMatrix *bm, BOOL tryHarder, BOOL allowTiny, BOOL openOuter,
                                            QCConcentricPattern *_Nullable *_Nonnull outPatterns, int *outCount);

/// 沿 (dx, dy) 从 center 追踪同心图案三层边界转换；ok 为 r1 是否有效。
FOUNDATION_EXPORT BOOL QCTraceConcentricRay(QCBitMatrix *bm, QCPoint center, double dx, double dy,
                                            double step, double maxDist,
                                            QCPoint *outR1, QCPoint *outR2, QCPoint *outR3);

/// 1:1:3:1:1 比例匹配，成功返回 YES 并输出 score。
FOUNDATION_EXPORT BOOL QCMatchFinderRatio(const int *_Nonnull counts, BOOL tryHarder, double *_Nullable outScore);

/// 合并外部黑色游程超过白色环宽的部分。
FOUNDATION_EXPORT void QCLimitOuterRuns(int *_Nonnull c);

#pragma mark - group 内部

FOUNDATION_EXPORT QCFinderPatternSet *_Nullable QCGroupGenerateSets(const QCConcentricPattern *patterns, int n,
                                                           int maxSets, BOOL relaxed, int *outCount);
FOUNDATION_EXPORT QCFinderPatternSet *_Nullable QCGroupSynthesizeSets(QCBitMatrix *bm, const QCConcentricPattern *patterns, int n,
                                                            int *outCount);

#pragma mark - alignment 内部

/// 螺旋搜索对齐图案（内部版，无 NSValue 包装）。
FOUNDATION_EXPORT BOOL QCLocateAlignmentPatternImpl(QCBitMatrix *bm, QCGrayImage *_Nullable gray, double moduleSize,
                                                    QCPoint estimate, double searchRadius, QCPoint *outPoint);

#pragma mark - sampler 内部

typedef struct {
    BOOL valid;
    int coreHits;
    double rowRatio;
    double colRatio;
    BOOL fmtOK;
    int fmtHD;
    BOOL verMatched;
} QCGridValidateStats;

/// 从定位三元组射线测量并估算候选 QR 维度（返回 malloc 数组，调用方 free）。
FOUNDATION_EXPORT int *_Nullable QCGuessCandidateDims(QCBitMatrix *bm, QCFinderPatternSet set, int *outCount);

NS_ASSUME_NONNULL_END