//
//  QCSamplerPlanar.h
//  QCore
//
//  Tier 1 平面单应采样解码。
//

#import "QCSamplerInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// QCSamplePlanar：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param outCtx 输出参数 outCtx，用于接收处理结果。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSamplePlanar(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                           QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                           QCPlanarContext *_Nullable outCtx, QCQuad *_Nullable outQuad);

NS_ASSUME_NONNULL_END
