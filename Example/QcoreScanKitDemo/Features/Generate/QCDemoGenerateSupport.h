//
//  QCDemoGenerateSupport.h
//  QcoreScanKitDemo
//
//  生成码图数据逻辑：码类枚举、QR 参数映射、码图生成与识别验证。
//

#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QcoreScanKit/QcoreScanKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 生成码类索引，顺序与展示的码类按钮一致。
typedef NS_ENUM(NSInteger, QCDemoGenerateSymbology) {
    QCDemoGenerateSymbologyQRCode = 0,
    QCDemoGenerateSymbologyEAN13,
    QCDemoGenerateSymbologyUPCA,
    QCDemoGenerateSymbologyCode128,
    QCDemoGenerateSymbologyCode39,
    QCDemoGenerateSymbologyITF,
    QCDemoGenerateSymbologyCodabar,
    QCDemoGenerateSymbologyPDF417,
    QCDemoGenerateSymbologyDataMatrix,
    QCDemoGenerateSymbologyAztec,
    QCDemoGenerateSymbologyMaxiCode,
    QCDemoGenerateSymbologyWatermark,
};

/// QR 纠错等级分段控件索引对应的纠错等级。
/// @param index 分段索引 0–3（L / M / Q / H），越界按 M 处理。
/// @return 纠错等级。
FOUNDATION_EXPORT QCQRErrorCorrectionLevel QCDemoGenerateQRErrorCorrectionLevelAtIndex(NSInteger index);

/// QR 图片尺寸分段控件索引对应的像素边长。
/// @param index 分段索引 0–4（300 / 600 / 1000 / 1500 / 2000），越界按 600 处理。
/// @return 图片边长像素。
FOUNDATION_EXPORT NSInteger QCDemoGenerateQRPixelSizeAtIndex(NSInteger index);

/// QR 掩码分段控件索引对应的掩码模式。
/// @param index 分段索引 0=自动（-1），1–8 对应掩码 0–7；越界按自动处理。
/// @return 掩码模式。
FOUNDATION_EXPORT NSInteger QCDemoGenerateQRMaskPatternAtIndex(NSInteger index);

/// 按码类生成码图。
/// @param payload 待编码文本。
/// @param symbology 码类。
/// @param ecLevel QR 纠错等级（仅 QR Code 使用）。
/// @param pixelSize QR 图片边长像素（仅 QR Code 使用）。
/// @param error 错误输出。
/// @return 生成成功的图片；失败返回 nil。
FOUNDATION_EXPORT UIImage * _Nullable QCDemoGenerateImageWithPayload(NSString *payload,
                                                                      QCDemoGenerateSymbology symbology,
                                                                      QCQRErrorCorrectionLevel ecLevel,
                                                                      NSInteger pixelSize,
                                                                      NSError * _Nullable * _Nullable error);

/// 按 QR 高级选项生成二维码图片（始终使用 QR Code 码类）。
/// @param payload 待编码文本。
/// @param ecLevel 纠错等级。
/// @param pixelSize 图片边长像素。
/// @param maskPattern 掩码模式（-1 自动，0..7 指定）。
/// @param boostErrorCorrection 是否在版本不变时自动提升纠错等级。
/// @param error 错误输出。
/// @return 生成成功的图片；失败返回 nil。
FOUNDATION_EXPORT UIImage * _Nullable QCDemoGenerateQRImageWithPayload(NSString *payload,
                                                                        QCQRErrorCorrectionLevel ecLevel,
                                                                        NSInteger pixelSize,
                                                                        NSInteger maskPattern,
                                                                        BOOL boostErrorCorrection,
                                                                        NSError * _Nullable * _Nullable error);

/// 按 QR 高级选项与花式样式生成二维码图片（始终使用 QR Code 码类）。
/// @param payload 待编码文本。
/// @param ecLevel 纠错等级（经典样式使用；样式 2–6 由库内强制使用 H 级纠错）。
/// @param pixelSize 图片边长像素。
/// @param maskPattern 掩码模式（-1 自动，0..7 指定）。
/// @param boostErrorCorrection 是否在版本不变时自动提升纠错等级（仅经典样式生效）。
/// @param style 花式样式，取值见 QCQRImageStyle。
/// @param logoImage 样式 2–6 使用的 Logo 图片；传 nil 时使用内置默认 Logo，经典样式忽略该参数。
/// @param error 错误输出。
/// @return 生成成功的图片；失败返回 nil。
FOUNDATION_EXPORT UIImage * _Nullable QCDemoGenerateStyledQRImageWithPayload(NSString *payload,
                                                                              QCQRErrorCorrectionLevel ecLevel,
                                                                              NSInteger pixelSize,
                                                                              NSInteger maskPattern,
                                                                              BOOL boostErrorCorrection,
                                                                              QCQRImageStyle style,
                                                                              UIImage * _Nullable logoImage,
                                                                              NSError * _Nullable * _Nullable error);

/// 按可配置二维码样式生成图片（对应草料式样式编辑器：预设模板、形状、渐变、码眼配色、背景、Logo、静区与版本）。
/// @param payload 待编码文本。
/// @param ecLevel 纠错等级。
/// @param pixelSize 图片边长像素。
/// @param quietZone 四周静区宽度（模块数，0..64）。
/// @param version 强制版本 1..40；0 表示自动。
/// @param maskPattern 掩码模式（-1 自动，0..7 指定）。
/// @param boostErrorCorrection 是否自动提升纠错等级。
/// @param style 可配置样式结构体。
/// @param logoImage 中心 Logo 图片，传 nil 时使用内置默认 Logo；style.logoScale <= 0 时不绘制 Logo。
/// @param error 错误输出。
/// @return 生成成功的图片；失败返回 nil。
FOUNDATION_EXPORT UIImage * _Nullable QCDemoGenerateConfiguredQRImageWithPayload(NSString *payload,
                                                                                 QCQRErrorCorrectionLevel ecLevel,
                                                                                 NSInteger pixelSize,
                                                                                 NSInteger quietZone,
                                                                                 NSInteger version,
                                                                                 NSInteger maskPattern,
                                                                                 BOOL boostErrorCorrection,
                                                                                 QCQRCodeStyle style,
                                                                                 UIImage * _Nullable logoImage,
                                                                                 NSError * _Nullable * _Nullable error);

/// 按可配置二维码样式与自定义填充图片生成图片。
/// @param payload 待编码文本。
/// @param ecLevel 纠错等级。
/// @param pixelSize 图片边长像素。
/// @param quietZone 四周静区宽度（模块数，0..64）。
/// @param version 强制版本 1..40；0 表示自动。
/// @param maskPattern 掩码模式（-1 自动，0..7 指定）。
/// @param boostErrorCorrection 是否自动提升纠错等级。
/// @param style 可配置样式结构体。
/// @param logoImage 中心 Logo 图片，传 nil 时使用内置默认 Logo；style.logoScale <= 0 时不绘制 Logo。
/// @param foregroundImage 自定义前景图（style.dotFill 为前景图模式且未选择内置图案时使用）。
/// @param backgroundImage 自定义背景图（style.backgroundFill 为前景图模式且未选择内置图案时使用）。
/// @param error 错误输出。
/// @return 生成成功的图片；失败返回 nil。
FOUNDATION_EXPORT UIImage * _Nullable QCDemoGenerateConfiguredQRImageWithPayloadAndFillImages(
    NSString *payload,
    QCQRErrorCorrectionLevel ecLevel,
    NSInteger pixelSize,
    NSInteger quietZone,
    NSInteger version,
    NSInteger maskPattern,
    BOOL boostErrorCorrection,
    QCQRCodeStyle style,
    UIImage * _Nullable logoImage,
    UIImage * _Nullable foregroundImage,
    UIImage * _Nullable backgroundImage,
    NSError * _Nullable * _Nullable error);

/// 创建 Demo 花式二维码默认使用的正方形 Logo 图片（不透明深色渐变底 + 白色 Q 标识）。
/// @return 返回 256×256 的默认 Logo 图片。
FOUNDATION_EXPORT UIImage *QCDemoGenerateDefaultQRLogoImage(void);

/// 用生成的图片调用对应码类的解码接口。
/// @param image 生成的码图位图。
/// @param symbology 生成的码类。
/// @param outText 输出：解码到的第一个非空文本；未解码时为 nil。
/// @param outReason 输出：未解码时的原因说明。
FOUNDATION_EXPORT void QCDemoVerifyGeneratedImage(CGImageRef image,
                                                  QCDemoGenerateSymbology symbology,
                                                  NSString * _Nullable * _Nullable outText,
                                                  NSString * _Nullable * _Nullable outReason);

/// 判断解码文本是否与输入内容一致。
/// @param decoded 解码文本。
/// @param payload 用户输入内容。
/// @return 一致返回 YES。
FOUNDATION_EXPORT BOOL QCDemoDecodedMatchesPayload(NSString * _Nullable decoded, NSString *payload);

NS_ASSUME_NONNULL_END