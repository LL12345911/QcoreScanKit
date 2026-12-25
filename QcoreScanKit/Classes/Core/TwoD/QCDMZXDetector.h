//
//  QCDMZXDetector.h
//  QcoreScanKit
//
//  ZXing Data Matrix 检测算法原生移植（Apache-2.0）：
//  - common/detector/WhiteRectangleDetector.java：定位条码白色矩形边界
//  - datamatrix/detector/Detector.java：定位 L 形实边并估算行列模块数
//
// 仅用于 Vision 未识别到 Data Matrix 时的几何校正兜底：本模块只输出校正后的图像与坐标变换，
// 不直接产出码值，最终结果仍由 Vision 校验，避免引入新的误识别。
//

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 图像像素坐标点（原点左上）。
typedef struct {
    double x;
    double y;
} QCDMZXPoint;

/// 3x3 透视变换矩阵，按行优先排列。
typedef struct {
    double m[9];
} QCDMZXTransform;

/// Data Matrix 检测结果。
typedef struct {
    /// 原始图像像素坐标的四个角点：左上、左下、右下、右上。
    QCDMZXPoint corners[4];
    /// 检测到的模块列数（水平方向）。
    int moduleColumns;
    /// 检测到的模块行数（垂直方向）。
    int moduleRows;
    /// 校正图每模块像素数。
    int modulePixelSize;
    /// 校正图四周白色静区模块数。
    int quietZoneModules;
    /// 校正图像素坐标到原图像素坐标的透视变换。
    QCDMZXTransform rectifiedToSource;
} QCDMZXDataMatrixDetection;

/// 在灰度图像中定位 Data Matrix 码的四个角点与模块尺寸。
/// 移植自 ZXing Data Matrix Detector；无法定位或尺寸非法时返回 NO。
/// @param image 输入图像（内部转为灰度并做 Hybrid 二值化）。
/// @param outDetection 输出检测结果，可为 NULL。
/// @return 检测成功返回 YES。
FOUNDATION_EXPORT BOOL QCDMZXDetectDataMatrix(CGImageRef image,
                                              QCDMZXDataMatrixDetection *_Nullable outDetection);

/// 根据检测结果透视校正 Data Matrix 图像，并在四周补充白色静区。
/// @param image 输入图像。
/// @param outDetection 输出检测结果与变换矩阵，可为 NULL。
/// @return 新创建的灰度 CGImageRef（调用方负责 CGImageRelease）；检测失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCDMZXCreateRectifiedDataMatrixImage(
    CGImageRef image,
    QCDMZXDataMatrixDetection *_Nullable outDetection) CF_RETURNS_RETAINED;

/// 将校正图像素坐标映射回原始图像坐标。
/// @param point 校正图像素坐标。
/// @param detection 检测结果。
/// @return 原始图像像素坐标。
FOUNDATION_EXPORT QCDMZXPoint QCDMZXRectifiedPointToSource(CGPoint point,
                                                           const QCDMZXDataMatrixDetection *detection);

NS_ASSUME_NONNULL_END
