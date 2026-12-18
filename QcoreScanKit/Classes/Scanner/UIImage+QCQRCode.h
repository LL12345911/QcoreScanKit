//
//  UIImage+QCQRCode.h
//  QcoreScanKit
//
//  UIImage 便捷分类：直接生成 QR Code 图片与从 UIImage 解码二维码。
//

#import <UIKit/UIKit.h>
#import "QCQRCodec.h"

NS_ASSUME_NONNULL_BEGIN

/// UIImage 二维码生成与解码便捷接口。
@interface UIImage (QCQRCode)

/// 使用默认选项（M 级纠错、300x300 像素、4 模块静区）生成 QR Code 图片。
/// @param text 待编码文本，不能为空。
/// @param error 失败时写入错误对象。
/// @return 生成的二维码图片；失败返回 nil。
+ (nullable UIImage *)qc_imageWithQRText:(NSString *)text error:(NSError *_Nullable *_Nullable)error;

/// 使用自定义配置生成 QR Code 图片（可设置版本、纠错等级、静区与输出边长）。
/// @param text 待编码文本，不能为空。
/// @param options 生成选项；为 NULL 时使用默认选项。
/// @param error 失败时写入错误对象。
/// @return 生成的二维码图片；失败返回 nil。
+ (nullable UIImage *)qc_imageWithQRText:(NSString *)text
                                 options:(const QCQRGenerateOptions *_Nullable)options
                                   error:(NSError *_Nullable *_Nullable)error;

/// 将当前 UIImage 以 PNG 格式原子写入指定路径（已存在的同名文件会被覆盖）。
/// @param filePath 输出 PNG 文件路径，不能为空。
/// @param error 失败时写入 QCoreErrorInvalidArgument 或 QCoreErrorImageWrite。
/// @return 保存成功返回 YES；失败返回 NO。
- (BOOL)qc_writePNGToFile:(NSString *)filePath error:(NSError *_Nullable *_Nullable)error;

/// 指定纠错等级与边长生成 QR Code 图片，版本自动选择、静区固定 4 模块。
/// @param text 待编码文本，不能为空。
/// @param level 纠错等级 L/M/Q/H。
/// @param size 目标输出边长（像素）；内部按整数倍率缩放模块，最小有效边长受模块总数限制。
/// @param error 失败时写入错误对象。
/// @return 生成的二维码图片；失败返回 nil。
+ (nullable UIImage *)qc_imageWithQRText:(NSString *)text
                         correctionLevel:(QCQRErrorCorrectionLevel)level
                                    size:(CGFloat)size
                                   error:(NSError *_Nullable *_Nullable)error;

/// 从当前 UIImage 解码全部可读二维码（自动按 imageOrientation 归一化方向）。
/// @param error 图片无法读取或参数失败时写入错误对象；未找到二维码时返回空数组。
/// @return 解码结果数组；读取失败返回 nil。
- (nullable NSArray<QCQRResult *> *)qc_decodeQRCodeResultsWithError:(NSError *_Nullable *_Nullable)error;

/// 从当前 UIImage 解码第一个可读二维码（自动按 imageOrientation 归一化方向）。
/// @param error 未找到二维码或读取失败时写入错误对象。
/// @return 第一个成功解码的结果；失败返回 nil。
- (nullable QCQRResult *)qc_decodeQRCodeWithError:(NSError *_Nullable *_Nullable)error;

@end

NS_ASSUME_NONNULL_END
