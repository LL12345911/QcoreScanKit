//
//  QCFilters.h
//  QCore
//
//  图像增强与滤波：CLAHE、高斯模糊、锐化、中值、双三次放大与区域缩小。
//

#import "QCImageProc.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT QCGrayImage *QCCLAHE(QCGrayImage *g, int tileGrid, double clipLimit);
FOUNDATION_EXPORT QCGrayImage *QCGaussianBlur3x3(QCGrayImage *g);
FOUNDATION_EXPORT QCGrayImage *QCUnsharpMask(QCGrayImage *g, double amount);
FOUNDATION_EXPORT QCGrayImage *QCLaplacianSharpen(QCGrayImage *g, double strength);
FOUNDATION_EXPORT QCGrayImage *QCMedianFilter3x3(QCGrayImage *g);
FOUNDATION_EXPORT QCGrayImage *QCUpscaleBicubic(QCGrayImage *g, double scale);
FOUNDATION_EXPORT QCGrayImage *QCDownscaleArea(QCGrayImage *g, double scale);

NS_ASSUME_NONNULL_END
