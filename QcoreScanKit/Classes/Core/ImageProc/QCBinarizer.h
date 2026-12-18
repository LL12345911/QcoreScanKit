//
//  QCBinarizer.h
//  QCore
//
//  二值化：Hybrid / 自适应均值 / Sauvola / 全局 Otsu 与局部阈值。
//

#import "QCImageProc.h"

NS_ASSUME_NONNULL_BEGIN

/// Hybrid 局部阈值二值化。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param minDynamicRange 边界参数 minDynamicRange。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCBitMatrix *QCHybridBinarizer(QCGrayImage *g, int minDynamicRange);

/// 自适应均值二值化。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param windowSize 尺寸参数 windowSize。
/// @param bias 参数 bias，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCBitMatrix *QCAdaptiveMeanBinarizer(QCGrayImage *g, QCIntegralImage *_Nullable integ, int windowSize, double bias);

/// Sauvola 二值化。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param windowSize 尺寸参数 windowSize。
/// @param k 索引值。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCBitMatrix *QCSauvolaBinarizer(QCGrayImage *g, QCIntegralImage *_Nullable integ, int windowSize, double k);

/// 全局 Otsu 二值化。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCBitMatrix *QCGlobalOtsuBinarizer(QCGrayImage *g);

/// 计算 (x, y) 附近的局部阈值。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @param windowSize 尺寸参数 windowSize。
/// @return 返回计算结果。
FOUNDATION_EXPORT double QCLocalThresholdAt(QCGrayImage *g, QCIntegralImage *_Nullable integ, double x, double y, int windowSize);

NS_ASSUME_NONNULL_END
