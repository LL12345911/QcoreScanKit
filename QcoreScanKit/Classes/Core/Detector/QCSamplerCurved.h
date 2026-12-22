//
//  QCSamplerCurved.h
//  QCore
//
//  Tier 3 Coons 曲面片曲线边界采样解码。
//

#import "QCSamplerInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// QCSampleCurvedCoons：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleCurvedCoons(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                int dim, QCTransform baseH, QCQuad *_Nullable outQuad);

/// 局部控制网格 + 正则化薄板样条（TPS）逆映射采样：在强曲面/非可分离扭曲下，
/// 以边界控制点（含可选的右下对齐图案）构建光滑曲面映射并直接逆映射采样，不改写原图。
/// 仅在常规 Coons/多项式路径失败且存在畸变证据时作为后级兜底，不替代既有成功路径。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图。
/// @param set 定位图案集合。
/// @param dim 模块矩阵边长。
/// @param baseH 基准单应，用于边界追踪参考。
/// @param brAlign 右下对齐图案中心（图像坐标），brAlignFound 为 NO 时忽略。
/// @param brAlignFound 是否找到右下对齐图案。
/// @param outQuad 输出二维码四角；可为 NULL。
/// @return 解码成功返回结果，失败返回 nil。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleCurvedLocalTPS(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                    QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                    int dim, QCTransform baseH, QCPoint brAlign,
                                                                    BOOL brAlignFound, QCQuad *_Nullable outQuad);

NS_ASSUME_NONNULL_END
