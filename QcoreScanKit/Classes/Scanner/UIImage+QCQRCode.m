//
//  UIImage+QCQRCode.m
//  QcoreScanKit
//
//  UIImage 二维码生成与解码便捷实现。
//

#import "UIImage+QCQRCode.h"

@implementation UIImage (QCQRCode)

/// 使用默认选项生成 QR Code 图片。
/// @param text 待编码文本。
/// @param error 失败时写入错误对象。
/// @return 生成的二维码图片；失败返回 nil。
+ (UIImage *)qc_imageWithQRText:(NSString *)text error:(NSError **)error {
    return [self qc_imageWithQRText:text
                    correctionLevel:QCQRErrorCorrectionLevelM
                               size:300.0
                              error:error];
}

/// 使用自定义配置生成 QR Code 图片。
/// @param text 待编码文本。
/// @param options 生成选项；为 NULL 使用默认选项。
/// @param error 失败时写入错误对象。
/// @return 生成的二维码图片；失败返回 nil。
+ (UIImage *)qc_imageWithQRText:(NSString *)text
                        options:(const QCQRGenerateOptions *)options
                          error:(NSError **)error {
    CGImageRef cgImage = QCQRCreateImage(text, options, error);
    if (cgImage == NULL) { return nil; }
    UIImage *image = [[UIImage alloc] initWithCGImage:cgImage scale:1.0 orientation:UIImageOrientationUp];
    CGImageRelease(cgImage);
    return image;
}

/// 指定纠错等级与边长生成 QR Code 图片。
/// @param text 待编码文本。
/// @param level 纠错等级。
/// @param size 目标输出边长（像素）。
/// @param error 失败时写入错误对象。
/// @return 生成的二维码图片；失败返回 nil。
+ (UIImage *)qc_imageWithQRText:(NSString *)text
                correctionLevel:(QCQRErrorCorrectionLevel)level
                           size:(CGFloat)size
                          error:(NSError **)error {
    QCQRGenerateOptions options = QCQRGenerateOptionsDefault();
    options.errorCorrectionLevel = level;
    int pixelSize = (int)lround(size);
    if (pixelSize < 1) { pixelSize = 1; }
    if (pixelSize > 8192) { pixelSize = 8192; }
    options.pixelSize = pixelSize;
    return [self qc_imageWithQRText:text options:&options error:error];
}

/// 将当前 UIImage 以 PNG 格式原子写入指定路径。
/// @param filePath 输出 PNG 文件路径。
/// @param error 失败时写入错误对象。
/// @return 保存成功返回 YES；失败返回 NO。
- (BOOL)qc_writePNGToFile:(NSString *)filePath error:(NSError **)error {
    if (filePath == nil || filePath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:QCoreErrorDomain
                                         code:QCoreErrorInvalidArgument
                                     userInfo:@{NSLocalizedDescriptionKey: @"qore: file path must not be empty"}];
        }
        return NO;
    }
    NSData *pngData = UIImagePNGRepresentation(self);
    if (pngData == nil) {
        if (error) {
            *error = [NSError errorWithDomain:QCoreErrorDomain
                                         code:QCoreErrorImageWrite
                                     userInfo:@{NSLocalizedDescriptionKey: @"qore: failed to encode UIImage as PNG"}];
        }
        return NO;
    }
    NSError *writeError = nil;
    BOOL success = [pngData writeToFile:filePath options:NSDataWritingAtomic error:&writeError];
    if (!success) {
        if (error) {
            NSString *message = writeError.localizedDescription ?: @"qore: failed to write PNG file";
            NSMutableDictionary *info = [NSMutableDictionary dictionary];
            info[NSLocalizedDescriptionKey] = message;
            if (writeError != nil) { info[NSUnderlyingErrorKey] = writeError; }
            *error = [NSError errorWithDomain:QCoreErrorDomain
                                         code:QCoreErrorImageWrite
                                     userInfo:info];
        }
        return NO;
    }
    return YES;
}

/// 将当前图片按 imageOrientation 归一化为正向像素图，再提取 CGImage。
/// @param image 待归一化的图片。
/// @return 正向 CGImage；失败返回 NULL。
static CGImageRef _Nullable QCQRNormalizedCGImage(UIImage *image) {
    if (image == nil || image.size.width <= 0 || image.size.height <= 0) { return NULL; }
    if (image.imageOrientation == UIImageOrientationUp) {
        return CGImageRetain(image.CGImage);
    }
    CGSize pixelSize = CGSizeMake(image.size.width * image.scale, image.size.height * image.scale);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:pixelSize format:format];
    UIImage *normalized = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [image drawInRect:CGRectMake(0, 0, pixelSize.width, pixelSize.height)];
    }];
    if (normalized.CGImage == NULL) { return NULL; }
    return CGImageRetain(normalized.CGImage);
}

/// 从当前 UIImage 解码全部可读二维码。
/// @param error 失败时写入错误对象。
/// @return 解码结果数组；读取失败返回 nil。
- (NSArray<QCQRResult *> *)qc_decodeQRCodeResultsWithError:(NSError **)error {
    CGImageRef cgImage = QCQRNormalizedCGImage(self);
    if (cgImage == NULL) {
        if (error) {
            *error = [NSError errorWithDomain:QCoreErrorDomain
                                         code:QCoreErrorImageRead
                                     userInfo:@{NSLocalizedDescriptionKey: @"qore: invalid UIImage"}];
        }
        return nil;
    }
    NSArray<QCQRResult *> *results = QCQRDecodeAll(cgImage, NULL, error);
    CGImageRelease(cgImage);
    return results;
}

/// 从当前 UIImage 解码第一个可读二维码。
/// @param error 失败时写入错误对象。
/// @return 第一个成功解码的结果；失败返回 nil。
- (QCQRResult *)qc_decodeQRCodeWithError:(NSError **)error {
    CGImageRef cgImage = QCQRNormalizedCGImage(self);
    if (cgImage == NULL) {
        if (error) {
            *error = [NSError errorWithDomain:QCoreErrorDomain
                                         code:QCoreErrorImageRead
                                     userInfo:@{NSLocalizedDescriptionKey: @"qore: invalid UIImage"}];
        }
        return nil;
    }
    QCQRResult *result = QCQRDecode(cgImage, NULL, error);
    CGImageRelease(cgImage);
    return result;
}

@end
