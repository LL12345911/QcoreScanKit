//
//  QCDemoResultFactory.h
//  QcoreScanKitDemo
//
//  解码结果转换与连续扫描去重辅助：各类解码结果转结果卡片条目、角点包围盒与空间连续性判断。
//

#import <UIKit/UIKit.h>
#import <QcoreScanKit/QcoreScanKit.h>
#import "QCDemoResultCardView.h"

NS_ASSUME_NONNULL_BEGIN

/// 将 UIImage 按当前方向整理为 CGImage；返回对象由调用方 CGImageRelease。
/// @param image 输入图片，可为 nil。
/// @return 返回 CGImageRef；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCDemoCreateCGImageWithOrientation(UIImage * _Nullable image);

/// 由 QR 解码结果构造结果卡片条目，技术详情包含版本、纠错等级、方向与角点。
/// @param result QR 解码结果。
/// @param source 来源说明，如「QR 图片识别」。
/// @return 结果卡片条目。
FOUNDATION_EXPORT QCDemoResultItem *QCDemoResultItemFromQR(QCQRResult *result, NSString *source);

/// 由一维码解码结果构造结果卡片条目，存在附加码时拼接到码值中展示。
/// @param result 一维码解码结果。
/// @param source 来源说明。
/// @return 结果卡片条目。
FOUNDATION_EXPORT QCDemoResultItem *QCDemoResultItemFromOneD(QC1DResult *result, NSString *source);

/// 由 PDF417 / Data Matrix / Aztec 解码结果构造结果卡片条目。
/// @param result 二维码解码结果。
/// @param source 来源说明。
/// @return 结果卡片条目。
FOUNDATION_EXPORT QCDemoResultItem *QCDemoResultItemFromTwoD(QC2DResult *result, NSString *source);

/// 由 MaxiCode 解码结果构造结果卡片条目，技术详情包含模式、方向、纠错码字与邮政信息。
/// @param result MaxiCode 解码结果。
/// @param source 来源说明。
/// @return 结果卡片条目。
FOUNDATION_EXPORT QCDemoResultItem *QCDemoResultItemFromMaxiCode(QCMaxiCodeResult *result, NSString *source);

/// 由混合扫码统一结果构造结果卡片条目，按码类生成对应技术详情。
/// @param result 混合扫码统一结果。
/// @param source 来源说明。
/// @return 结果卡片条目。
FOUNDATION_EXPORT QCDemoResultItem *QCDemoResultItemFromMixed(QCMixedScanResult *result, NSString *source);

/// 计算 QR 角点包围盒。
FOUNDATION_EXPORT CGRect QCDemoBoundingRectFromQRQuad(QCQuad quad);
/// 计算一维码角点包围盒。
FOUNDATION_EXPORT CGRect QCDemoBoundingRectFromOneDQuad(QC1DQuad quad);
/// 计算二维矩阵码角点包围盒。
FOUNDATION_EXPORT CGRect QCDemoBoundingRectFromTwoDQuad(QC2DQuad quad);
/// 计算 MaxiCode 角点包围盒。
FOUNDATION_EXPORT CGRect QCDemoBoundingRectFromMaxiQuad(QCMaxiCodeQuad quad);

/// 计算混合扫码结果的角点包围盒；水印或未知原始结果返回 CGRectNull。
FOUNDATION_EXPORT CGRect QCDemoBoundingRectFromMixedResult(QCMixedScanResult *result);

/// 判断两个角点包围盒是否属于画面中同一位置、相近尺寸的码，用于空间连续性校验。
FOUNDATION_EXPORT BOOL QCDemoBoundsAreSpatiallyContinuous(CGRect previous, CGRect current);

/// 生成连续扫描去重身份：码类 + 码值（含附加码）。
FOUNDATION_EXPORT NSString *QCDemoContinuousIdentity(QCDemoResultItem *item);

NS_ASSUME_NONNULL_END
