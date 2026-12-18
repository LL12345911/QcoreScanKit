//
//  QCFinder.h
//  QCore
//
//  定位图案扫描（1:1:3:1:1 同心圆环）、亚像素中心细化、7x7 外角提取。
//

#import "QCDetectorInternal.h"

NS_ASSUME_NONNULL_BEGIN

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

/// 合并外部黑色游程超过白色环宽的部分。
/// @param c 列索引或计数。
FOUNDATION_EXPORT void QCLimitOuterRuns(int *_Nonnull c);

/// 1:1:3:1:1 比例匹配，成功返回 YES 并输出 score。
/// @param counts 游程长度数组。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param outScore 输出匹配得分指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCMatchFinderRatio(const int *_Nonnull counts, BOOL tryHarder, double *_Nullable outScore);

/// 判断 5 段游程 [B,W,B,W,B] 是否近似 1:1:3:1:1（tryHarder 时接受更小尺寸）。
/// @param counts 游程长度数组。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCFindPattern(const int *_Nonnull counts, BOOL tryHarder);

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

/// 以 center 为圆心、moduleSize 为模块尺寸，通过 8 对反向射线细化同心环亚像素中心。
/// @param bm 二值位矩阵。
/// @param center 中心点坐标。
/// @param moduleSize 模块尺寸（像素）。
/// @param outCenter 输出中心点指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCenterOfRing(QCBitMatrix *_Nullable bm, QCPoint center, double moduleSize,
                                      QCPoint *_Nullable outCenter);

/// 提取 7x7 定位图案的 4 个顺时针外角（TL, TR, BR, BL）。
/// @param bm 二值位矩阵。
/// @param center 中心点坐标。
/// @param moduleSize 模块尺寸（像素）。
/// @param outCorners 输出四个外角点数组。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCFindConcentricPatternCorners(QCBitMatrix *_Nullable bm, QCPoint center, double moduleSize,
                                                      QCPoint *_Nonnull outCorners);

/// 在 (cx, cy) 附近做水平 / 垂直 / 对角交叉验证并细化亚像素中心，成功时附带 7x7 外角。
/// @param bm 二值位矩阵。
/// @param cx 中心横坐标。
/// @param cy 中心纵坐标。
/// @param estimatedModuleSize 估计模块尺寸（像素）。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param outPattern 输出同心图案指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCLocateConcentricPattern(QCBitMatrix *_Nullable bm, double cx, double cy,
                                                 double estimatedModuleSize, BOOL tryHarder,
                                                 QCConcentricPattern *_Nullable outPattern);

/// 扫描定位图案（返回 malloc 内存，调用方 free）。
/// @param bm 二值位矩阵。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param allowTiny 是否允许极小的定位图案。
/// @param openOuter 是否允许外圈开放。
/// @param outPatterns 输出同心图案数组指针。
/// @param outCount 输出结果数量指针。
FOUNDATION_EXPORT void QCFinderScanPatterns(QCBitMatrix *bm, BOOL tryHarder, BOOL allowTiny, BOOL openOuter,
                                            QCConcentricPattern *_Nullable *_Nonnull outPatterns, int *outCount);

NS_ASSUME_NONNULL_END
