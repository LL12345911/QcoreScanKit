//
//  QCFinder.h
//  QCore
//
//  定位图案扫描（1:1:3:1:1 同心圆环）、亚像素中心细化、7x7 外角提取。
//

#import "QCDetectorInternal.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT void QCPatternBufferInit(QCPatternBuffer *buf);
FOUNDATION_EXPORT void QCPatternBufferFree(QCPatternBuffer *buf);
FOUNDATION_EXPORT void QCPatternBufferAppendDedup(QCPatternBuffer *buf, QCConcentricPattern pat);

/// 合并外部黑色游程超过白色环宽的部分。
FOUNDATION_EXPORT void QCLimitOuterRuns(int *_Nonnull c);

/// 1:1:3:1:1 比例匹配，成功返回 YES 并输出 score。
FOUNDATION_EXPORT BOOL QCMatchFinderRatio(const int *_Nonnull counts, BOOL tryHarder, double *_Nullable outScore);

/// 判断 5 段游程 [B,W,B,W,B] 是否近似 1:1:3:1:1（tryHarder 时接受更小尺寸）。
FOUNDATION_EXPORT BOOL QCFindPattern(const int *_Nonnull counts, BOOL tryHarder);

/// 沿 (dx, dy) 从 center 追踪同心图案三层边界转换；ok 为 r1 是否有效。
FOUNDATION_EXPORT BOOL QCTraceConcentricRay(QCBitMatrix *bm, QCPoint center, double dx, double dy,
                                            double step, double maxDist,
                                            QCPoint *outR1, QCPoint *outR2, QCPoint *outR3);

/// 以 center 为圆心、moduleSize 为模块尺寸，通过 8 对反向射线细化同心环亚像素中心。
FOUNDATION_EXPORT BOOL QCCenterOfRing(QCBitMatrix *_Nullable bm, QCPoint center, double moduleSize,
                                      QCPoint *_Nullable outCenter);

/// 提取 7x7 定位图案的 4 个顺时针外角（TL, TR, BR, BL）。
FOUNDATION_EXPORT BOOL QCFindConcentricPatternCorners(QCBitMatrix *_Nullable bm, QCPoint center, double moduleSize,
                                                      QCPoint *_Nonnull outCorners);

/// 在 (cx, cy) 附近做水平 / 垂直 / 对角交叉验证并细化亚像素中心，成功时附带 7x7 外角。
FOUNDATION_EXPORT BOOL QCLocateConcentricPattern(QCBitMatrix *_Nullable bm, double cx, double cy,
                                                 double estimatedModuleSize, BOOL tryHarder,
                                                 QCConcentricPattern *_Nullable outPattern);

/// 扫描定位图案（返回 malloc 内存，调用方 free）。
FOUNDATION_EXPORT void QCFinderScanPatterns(QCBitMatrix *bm, BOOL tryHarder, BOOL allowTiny, BOOL openOuter,
                                            QCConcentricPattern *_Nullable *_Nonnull outPatterns, int *outCount);

NS_ASSUME_NONNULL_END
