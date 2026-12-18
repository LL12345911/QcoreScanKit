//
//  QCBinarizer.h
//  QCore
//
//  二值化：Hybrid / 自适应均值 / Sauvola / 全局 Otsu 与局部阈值。
//

#import "QCImageProc.h"

NS_ASSUME_NONNULL_BEGIN

/// Hybrid 局部阈值二值化。
FOUNDATION_EXPORT QCBitMatrix *QCHybridBinarizer(QCGrayImage *g, int minDynamicRange);

/// 自适应均值二值化。
FOUNDATION_EXPORT QCBitMatrix *QCAdaptiveMeanBinarizer(QCGrayImage *g, QCIntegralImage *_Nullable integ, int windowSize, double bias);

/// Sauvola 二值化。
FOUNDATION_EXPORT QCBitMatrix *QCSauvolaBinarizer(QCGrayImage *g, QCIntegralImage *_Nullable integ, int windowSize, double k);

/// 全局 Otsu 二值化。
FOUNDATION_EXPORT QCBitMatrix *QCGlobalOtsuBinarizer(QCGrayImage *g);

/// 计算 (x, y) 附近的局部阈值。
FOUNDATION_EXPORT double QCLocalThresholdAt(QCGrayImage *g, QCIntegralImage *_Nullable integ, double x, double y, int windowSize);

NS_ASSUME_NONNULL_END
