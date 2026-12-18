//
//  QCFilters.h
//  QCore
//
//  图像增强与滤波：CLAHE、高斯模糊、锐化、中值、双三次放大与区域缩小。
//

#import "QCImageProc.h"

NS_ASSUME_NONNULL_BEGIN

/// QCCLAHE：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param tileGrid 参数 tileGrid，用于控制当前方法的处理逻辑。
/// @param clipLimit 参数 clipLimit，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCCLAHE(QCGrayImage *g, int tileGrid, double clipLimit);
/// QCGaussianBlur3x3：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCGaussianBlur3x3(QCGrayImage *g);
/// QCUnsharpMask：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param amount 参数 amount，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCUnsharpMask(QCGrayImage *g, double amount);
/// QCLaplacianSharpen：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param strength 参数 strength，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCLaplacianSharpen(QCGrayImage *g, double strength);
/// QCMedianFilter3x3：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCMedianFilter3x3(QCGrayImage *g);
/// QCUpscaleBicubic：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param scale 缩放比例。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCUpscaleBicubic(QCGrayImage *g, double scale);
/// QCDownscaleArea：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param scale 缩放比例。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCDownscaleArea(QCGrayImage *g, double scale);

NS_ASSUME_NONNULL_END
