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

/// QCPatternBufferInit：二维码检测相关计算。
/// @param buf 缓冲区指针。
FOUNDATION_EXPORT void QCPatternBufferInit(QCPatternBuffer *buf);
/// QCPatternBufferFree：二维码检测相关计算。
/// @param buf 缓冲区指针。
FOUNDATION_EXPORT void QCPatternBufferFree(QCPatternBuffer *buf);
/// QCPatternBufferAppendDedup：二维码检测相关计算。
/// @param buf 缓冲区指针。
/// @param pat 检测到的同心图案数据。
FOUNDATION_EXPORT void QCPatternBufferAppendDedup(QCPatternBuffer *buf, QCConcentricPattern pat);

/// QCDetectorInBounds：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static inline BOOL QCDetectorInBounds(QCBitMatrix *bm, int x, int y) {
    return x >= 0 && y >= 0 && x < bm.width && y < bm.height;
}

/// QCClampInt：二维码检测相关计算。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @param lo 参数 lo，用于控制当前方法的处理逻辑。
/// @param hi 参数 hi，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
static inline int QCClampInt(int v, int lo, int hi) {
    if (v < lo) { return lo; }
    if (v > hi) { return hi; }
    return v;
}

/// QCDist：二维码检测相关计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @return 返回计算结果。
static inline double QCDist(QCPoint a, QCPoint b) {
    return hypot(a.x - b.x, a.y - b.y);
}

/// QCDistSq：二维码检测相关计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @return 返回计算结果。
static inline double QCDistSq(QCPoint a, QCPoint b) {
    double dx = a.x - b.x;
    double dy = a.y - b.y;
    return dx * dx + dy * dy;
}

/// QCNormalizePoint：二维码检测相关计算。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
static inline QCPoint QCNormalizePoint(QCPoint v) {
    double l = hypot(v.x, v.y);
    if (l < 1e-9) { return QCPointZero(); }
    return QCPointMake(v.x / l, v.y / l);
}

/// QCDirection 的单位步长向量。
/// @param d 参数 d（几何点、图形或标量输入）。
/// @param outDX 输出参数 outDX，用于接收处理结果。
/// @param outDY 输出参数 outDY，用于接收处理结果。
static inline void QCDirectionDelta(QCDirection d, int *outDX, int *outDY) {
    switch (d) {
        case QCDirRight: *outDX = 1; *outDY = 0; break;
        case QCDirDown:  *outDX = 0; *outDY = 1; break;
        case QCDirLeft:  *outDX = -1; *outDY = 0; break;
        default:         *outDX = 0; *outDY = -1; break;
    }
}

/// 反向方向（TurnBack）。
/// @param d 参数 d（几何点、图形或标量输入）。
/// @return 返回计算结果结构体。
static inline QCDirection QCDirectionTurnBack(QCDirection d) {
    return (QCDirection)(((int)d + 2) % 4);
}

#pragma mark - finder 内部

/// 扫描定位图案（返回 malloc 内存，调用方 free）。
/// @param bm 二值位矩阵。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param allowTiny 是否允许极小的定位图案。
/// @param openOuter 是否允许外圈开放。
/// @param outPatterns 输出同心图案数组指针。
/// @param outCount 输出结果数量指针。
FOUNDATION_EXPORT void QCFinderScanPatterns(QCBitMatrix *bm, BOOL tryHarder, BOOL allowTiny, BOOL openOuter,
                                            QCConcentricPattern *_Nullable *_Nonnull outPatterns, int *outCount);

/// 沿 (dx, dy) 从 center 追踪同心图案三层边界转换；ok 为 r1 是否有效。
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
FOUNDATION_EXPORT BOOL QCTraceConcentricRay(QCBitMatrix *bm, QCPoint center, double dx, double dy,
                                            double step, double maxDist,
                                            QCPoint *outR1, QCPoint *outR2, QCPoint *outR3);

/// 1:1:3:1:1 比例匹配，成功返回 YES 并输出 score。
/// @param counts 游程长度数组。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param outScore 输出匹配得分指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCMatchFinderRatio(const int *_Nonnull counts, BOOL tryHarder, double *_Nullable outScore);

/// 合并外部黑色游程超过白色环宽的部分。
/// @param c 列索引或计数。
FOUNDATION_EXPORT void QCLimitOuterRuns(int *_Nonnull c);

#pragma mark - group 内部

/// QCGroupGenerateSets：二维码检测相关计算。
/// @param patterns 同心图案数组。
/// @param n 元素数量或迭代次数。
/// @param maxSets 边界参数 maxSets。
/// @param relaxed 参数 relaxed，用于控制当前方法的处理逻辑。
/// @param outCount 输出结果数量指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCFinderPatternSet *_Nullable QCGroupGenerateSets(const QCConcentricPattern *patterns, int n,
                                                           int maxSets, BOOL relaxed, int *outCount);
/// QCGroupSynthesizeSets：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param patterns 同心图案数组。
/// @param n 元素数量或迭代次数。
/// @param outCount 输出结果数量指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCFinderPatternSet *_Nullable QCGroupSynthesizeSets(QCBitMatrix *bm, const QCConcentricPattern *patterns, int n,
                                                            int *outCount);

#pragma mark - alignment 内部

/// 螺旋搜索对齐图案（内部版，无 NSValue 包装）。
/// @param bm 二值位矩阵。
/// @param gray 预提取的灰度图像。
/// @param moduleSize 模块尺寸（像素）。
/// @param estimate 参数 estimate，用于控制当前方法的处理逻辑。
/// @param searchRadius 参数 searchRadius，用于控制当前方法的处理逻辑。
/// @param outPoint 输出参数 outPoint，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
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
/// @param bm 二值位矩阵。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param outCount 输出结果数量指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT int *_Nullable QCGuessCandidateDims(QCBitMatrix *bm, QCFinderPatternSet set, int *outCount);

NS_ASSUME_NONNULL_END