//
//  QCSamplerDeform.h
//  QCore
//
//  Tier 4 参数化形变反演采样解码。
//

#import "QCSamplerInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// QCSampleParametricDeform：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param brAlignFound 参数 brAlignFound，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleParametricDeform(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                     QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                     int dim, QCTransform baseH, BOOL brAlignFound,
                                                                     QCQuad *_Nullable outQuad);


/// QCSampleFoldedPiecewise：折叠 / 折痕分段压缩二维码反演采样解码。
/// 将折痕一侧视为沿法向按 k 压缩的平面，搜索折痕位置、压缩尺度与被压缩侧，
/// 展开定位图案后重新拟合单应，按内部固定图案得分筛选候选并解码。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图，用于局部阈值。
/// @param set 候选定位图案集合。
/// @param dim 二维码模块矩阵边长（模块数，作为维度估计回退值）。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回解码结果；失败或不存在时返回 nil。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleFoldedPiecewise(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                     QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                     int dim, QCQuad *_Nullable outQuad);

NS_ASSUME_NONNULL_END
