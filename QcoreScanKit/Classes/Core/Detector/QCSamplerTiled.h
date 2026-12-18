//
//  QCSamplerTiled.h
//  QCore
//
//  Tier 2 分片单应采样解码（使用版本 >= 2 的 NxN 对齐图案中心）。
//

#import "QCSamplerInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// QCSampleTiledWithAlign：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param brAlign 参数 brAlign，用于控制当前方法的处理逻辑。
/// @param brAlignFound 参数 brAlignFound，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleTiledWithAlign(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                   QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                   int dim, QCTransform baseH, QCPoint brAlign,
                                                                   BOOL brAlignFound, QCQuad *_Nullable outQuad);

/// QCSampleTiled：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleTiled(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                          QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                          int dim, QCTransform baseH, QCQuad *_Nullable outQuad);

NS_ASSUME_NONNULL_END
