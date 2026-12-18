//
//  QCSamplerCommon.h
//  QCore
//
//  采样公共逻辑：单点采样、网格校验、解码、版本信息读取与单应构造。
//

#import "QCSamplerInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// QCSampleModule：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param pt 参数 pt，用于控制当前方法的处理逻辑。
/// @param outConf 输出参数 outConf，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCSampleModule(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                      QCIntegralImage *_Nullable integ, QCPoint pt, uint8_t *outConf);

/// QCSampleBitFast：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param pt 参数 pt，用于控制当前方法的处理逻辑。
/// @param outBit 输出参数 outBit，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCSampleBitFast(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                       QCIntegralImage *_Nullable integ, QCPoint pt, BOOL *outBit);

/// QCQuickValidateGridStats：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCGridValidateStats QCQuickValidateGridStats(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                               QCIntegralImage *_Nullable integ, int dim, QCProjection proj);

/// QCQuickValidateGrid：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCQuickValidateGrid(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                           QCIntegralImage *_Nullable integ, int dim, QCProjection proj);

/// QCSampleAndDecodeValidated：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleAndDecodeValidated(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                       QCIntegralImage *_Nullable integ, int dim,
                                                                       QCProjection proj, QCQuad *_Nullable outQuad);

/// QCSampleAndDecode：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleAndDecode(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                              QCIntegralImage *_Nullable integ, int dim,
                                                              QCProjection proj, QCQuad *_Nullable outQuad);

/// QCSampleAndDecodeWithStats：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @param outStats 输出参数 outStats，用于接收处理结果。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleAndDecodeWithStats(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                       QCIntegralImage *_Nullable integ, int dim,
                                                                       QCProjection proj, QCGridValidateStats *_Nullable outStats,
                                                                       QCQuad *_Nullable outQuad);

/// QCEstimateModuleSizeAlongRay：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @param fallbackMS 参数 fallbackMS，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
FOUNDATION_EXPORT double QCEstimateModuleSizeAlongRay(QCBitMatrix *_Nullable bm, QCPoint a, QCPoint b, double fallbackMS);

/// QCReadVersionBits：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param h 高度。
/// @param outVersion 输出参数 outVersion，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCReadVersionBits(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                         QCIntegralImage *_Nullable integ, int dim, QCTransform h, int *outVersion);

/// QCFinderCornerTransform：二维码检测相关计算。
/// @param p 输入点。
/// @param uVec 参数 uVec，用于控制当前方法的处理逻辑。
/// @param vVec 参数 vVec，用于控制当前方法的处理逻辑。
/// @param outH 输出参数 outH，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCFinderCornerTransform(QCConcentricPattern p, QCPoint uVec, QCPoint vVec, QCTransform *outH);

/// QCReadVersionBitsFromFinders：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param outVersion 输出参数 outVersion，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCReadVersionBitsFromFinders(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                    QCIntegralImage *_Nullable integ, QCFinderPatternSet set, int *outVersion);

/// QCMakeFinderTransform：二维码检测相关计算。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param tl 参数 tl，用于控制当前方法的处理逻辑。
/// @param tr 参数 tr，用于控制当前方法的处理逻辑。
/// @param br 参数 br，用于控制当前方法的处理逻辑。
/// @param bl 参数 bl，用于控制当前方法的处理逻辑。
/// @param brIsOuterCorner 参数 brIsOuterCorner，用于控制当前方法的处理逻辑。
/// @param outH 输出参数 outH，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCMakeFinderTransform(int dim, QCPoint tl, QCPoint tr, QCPoint br, QCPoint bl,
                                             BOOL brIsOuterCorner, QCTransform *outH);

/// QCMakeAlignTransform：二维码检测相关计算。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param tl 参数 tl，用于控制当前方法的处理逻辑。
/// @param tr 参数 tr，用于控制当前方法的处理逻辑。
/// @param brAlign 参数 brAlign，用于控制当前方法的处理逻辑。
/// @param bl 参数 bl，用于控制当前方法的处理逻辑。
/// @param outH 输出参数 outH，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCMakeAlignTransform(int dim, QCPoint tl, QCPoint tr, QCPoint brAlign, QCPoint bl, QCTransform *outH);

/// QCInterpolateMissingNode：二维码检测相关计算。
/// @param centers 参数 centers，用于控制当前方法的处理逻辑。
/// @param m 参数 m，用于控制当前方法的处理逻辑。
/// @param apP 参数 apP，用于控制当前方法的处理逻辑。
/// @param valid 参数 valid，用于控制当前方法的处理逻辑。
/// @param r 半径或行索引。
/// @param c 列索引或计数。
/// @param outPoint 输出参数 outPoint，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCInterpolateMissingNode(const int *centers, int m, const QCPoint *apP, const BOOL *valid,
                                                int r, int c, QCPoint *outPoint);

/// QCFindOuterEdgeOffset：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param pNom 参数 pNom，用于控制当前方法的处理逻辑。
/// @param outDir 输出参数 outDir，用于接收处理结果。
/// @param maxSag 边界参数 maxSag。
/// @param ms 参数 ms，用于控制当前方法的处理逻辑。
/// @param outOffset 输出参数 outOffset，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCFindOuterEdgeOffset(QCBitMatrix *bm, QCPoint pNom, QCPoint outDir, double maxSag, double ms,
                                             double *outOffset);

/// QCIsFinderEdgePoint：二维码检测相关计算。
/// @param u 参数 u，用于控制当前方法的处理逻辑。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @param d 参数 d（几何点、图形或标量输入）。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCIsFinderEdgePoint(double u, double v, double d);

/// 从定位三元组射线测量并估算候选 QR 维度（返回 malloc 数组，调用方 free）。
/// @param bm 二值位矩阵。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param outCount 输出结果数量指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT int *_Nullable QCGuessCandidateDims(QCBitMatrix *bm, QCFinderPatternSet set, int *outCount);

NS_ASSUME_NONNULL_END
