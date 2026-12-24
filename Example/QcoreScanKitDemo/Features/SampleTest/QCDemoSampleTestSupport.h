//
//  QCDemoSampleTestSupport.h
//  QcoreScanKitDemo
//
//  样本测试支撑：样本定义、内置样本列表、样本图片加载与解码，以及样本结果行视图。
//

#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// 样本对应的解码引擎。
typedef NS_ENUM(NSInteger, QCDemoSampleDecoder) {
    /// 标准 QR Code，调用 QCQRDecodeAll（Deep 增强）。
    QCDemoSampleDecoderQR = 0,
    /// 一维码，调用 QC1DDecodeAll。
    QCDemoSampleDecoderOneD = 1,
    /// PDF417 / Data Matrix / Aztec，调用 QC2DDecodeAll。
    QCDemoSampleDecoderTwoD = 2,
    /// MaxiCode，调用 QCMaxiCodeDecode。
    QCDemoSampleDecoderMaxiCode = 3,
};

/// 单条内置样本的定义。
@interface QCDemoSampleCase : NSObject
/// 行标题，如「透视倾斜 · QR Code」。
@property (nonatomic, copy) NSString *title;
/// 资源文件名（含扩展名），如 sample_qr_14_perspective.png。
@property (nonatomic, copy) NSString *resourceName;
/// 使用的解码引擎。
@property (nonatomic, assign) QCDemoSampleDecoder decoder;
/// 判定通过所需的最少命中数量。
@property (nonatomic, assign) NSUInteger expectedMinCount;
@end

/// 内置的 18 张代表性样本列表。
/// @return 样本定义列表。
FOUNDATION_EXPORT NSArray<QCDemoSampleCase *> *QCDemoSampleCases(void);

/// 在 App 资源中查找内置样本图路径：优先 Samples 子目录，其次资源根目录。
/// @param resourceName 资源文件名（含扩展名）。
/// @return 样本图路径；找不到时返回 nil。
FOUNDATION_EXPORT NSString * _Nullable QCDemoSamplePathForResource(NSString *resourceName);

/// 加载样本图片为 CGImageRef；返回对象由调用方 CGImageRelease。
/// @param path 图片文件路径。
/// @return 返回 CGImageRef；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCDemoSampleCreateImage(NSString *path);

/// 对单张样本执行对应引擎解码，只统计解码文本非空的结果。
/// @param sample 样本定义。
/// @param image 样本图片。
/// @param outCount 输出：非空文本的结果数量。
/// @param outFirstText 输出：第一条非空文本，便于核对解码值。
FOUNDATION_EXPORT void QCDemoSampleDecode(QCDemoSampleCase *sample,
                                          CGImageRef image,
                                          NSUInteger *outCount,
                                          NSString * _Nullable * _Nullable outFirstText);

/// 样本结果行：左侧标题与明细，右侧通过状态。
@interface QCDemoSampleRowView : UIView
/// 以样本定义初始化行视图，初始状态为「待测试」。
/// @param title 行标题。
- (instancetype)initWithTitle:(NSString *)title;
/// 刷新行状态与明细。
/// @param status 状态文案。
/// @param color 状态颜色。
/// @param detail 明细文案。
- (void)applyStatus:(NSString *)status color:(UIColor *)color detail:(NSString *)detail;
@end

NS_ASSUME_NONNULL_END
