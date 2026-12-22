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
/// 高斯大半径非锐化掩模：通过 sigma 控制模糊半径，恢复强失焦二维码的模块边缘对比。
/// @param g 输入灰度图。
/// @param sigma 高斯核标准差（像素），自动钳制到 0.8..12。
/// @param amount 锐化强度。
/// @return 锐化后的新灰度图；失败返回 nil。
FOUNDATION_EXPORT QCGrayImage *QCUnsharpMaskGaussian(QCGrayImage *g, double sigma, double amount);
/// QCLaplacianSharpen：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param strength 参数 strength，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCLaplacianSharpen(QCGrayImage *g, double strength);
/// QCMedianFilter3x3：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCMedianFilter3x3(QCGrayImage *g);
/// 5x5 中值滤波（边界复制），用于去除直径 1~3 像素的灰尘、斑点等污渍噪声。
/// @param g 输入灰度图像；为空或空图时返回空图。
/// @return 返回滤波后的新灰度图；调用方持有对象。
FOUNDATION_EXPORT QCGrayImage *QCMedianFilter5x5(QCGrayImage *g);
/// 背景照度归一化：用大窗口局部均值估计背景并做中心化拉伸，压平阴影与明暗渐变。
/// @param g 输入灰度图像；为空或空图时返回空图。
/// @param windowSize 背景估计窗口边长（像素）；< 9 时取 9，自动钳制到图像边长并取奇数。
/// @return 返回归一化后的新灰度图；灰度以 128 为中心，范围 0..255。
FOUNDATION_EXPORT QCGrayImage *QCBackgroundNormalize(QCGrayImage *g, int windowSize);
/// 高光感知局部对比归一化：识别接近饱和的高光像素，用非高光邻域均值估计背景并拉伸局部对比，
/// 恢复反光标强光周边被洗白的黑白模块对比。
/// @param g 输入灰度图像；为空或空图时返回空图。
/// @param windowSize 背景估计窗口边长（像素）；< 9 时取 9，自动钳制到图像边长并取奇数。
/// @return 返回归一化后的新灰度图，范围 0..255。
FOUNDATION_EXPORT QCGrayImage *QCGlareNormalize(QCGrayImage *g, int windowSize);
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
