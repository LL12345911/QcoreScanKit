//
//  QCDemoGenerateSupport.m
//  QcoreScanKitDemo
//
//  生成码图数据逻辑实现：码类映射、码图生成、解码验证与文本一致性判断。
//

#import "QCDemoGenerateSupport.h"

/// QR 图片尺寸候选（像素），顺序与尺寸分段控件一致。
static const NSInteger kQCDemoQRPixelSizes[5] = {300, 600, 1000, 1500, 2000};

/// QR 纠错等级分段控件顺序：L / M / Q / H。
static const NSInteger kQCDemoQRErrorCorrectionLevels[4] = {
    QCQRErrorCorrectionLevelL,
    QCQRErrorCorrectionLevelM,
    QCQRErrorCorrectionLevelQ,
    QCQRErrorCorrectionLevelH,
};

QCQRErrorCorrectionLevel QCDemoGenerateQRErrorCorrectionLevelAtIndex(NSInteger index) {
    if (index < 0 || index >= 4) {
        index = 1;
    }
    return (QCQRErrorCorrectionLevel)kQCDemoQRErrorCorrectionLevels[index];
}

NSInteger QCDemoGenerateQRPixelSizeAtIndex(NSInteger index) {
    if (index < 0 || index >= 5) {
        index = 1;
    }
    return kQCDemoQRPixelSizes[index];
}

/// 用生成的图片调用对应码类的解码接口。
/// @param image 生成的码图位图。
/// @param symbology 生成的码类。
/// @param outText 输出：解码到的第一个非空文本；未解码时为 nil。
/// @param outReason 输出：未解码时的原因说明。
void QCDemoVerifyGeneratedImage(CGImageRef image,
                                QCDemoGenerateSymbology symbology,
                                NSString * _Nullable * _Nullable outText,
                                NSString * _Nullable * _Nullable outReason) {
    NSString *firstText = nil;
    NSString *reason = nil;
    NSError *error = nil;
    if (symbology == QCDemoGenerateSymbologyQRCode) {
        QCQROptions options = QCQROptionsDefault();
        options.multi = NO;
        NSArray<QCQRResult *> *results = QCQRDecodeAll(image, &options, &error);
        for (QCQRResult *item in results) {
            if (item.text.length > 0) {
                firstText = item.text;
                break;
            }
        }
    } else if (symbology >= QCDemoGenerateSymbologyEAN13 && symbology <= QCDemoGenerateSymbologyCodabar) {
        QC1DOptions options = QC1DOptionsDefault();
        NSArray<QC1DResult *> *results = QC1DDecodeAll(image, &options, &error);
        for (QC1DResult *item in results) {
            if (item.text.length > 0) {
                firstText = item.text;
                break;
            }
        }
    } else if (symbology >= QCDemoGenerateSymbologyPDF417 && symbology <= QCDemoGenerateSymbologyAztec) {
        QC2DOptions options = QC2DOptionsDefault();
        NSArray<QC2DResult *> *results = QC2DDecodeAll(image, &options, &error);
        for (QC2DResult *item in results) {
            if (item.text.length > 0) {
                firstText = item.text;
                break;
            }
        }
    } else if (symbology == QCDemoGenerateSymbologyMaxiCode) {
        QCMaxiCodeResult *result = QCMaxiCodeDecode(image, &error);
        if (result.text.length > 0) {
            firstText = result.text;
        }
    } else if (symbology == QCDemoGenerateSymbologyWatermark) {
        QCWatermarkResult *result = QCWatermarkExtract(image, &error);
        if (result.text.length > 0) {
            firstText = result.text;
        }
    }
    if (firstText == nil) {
        reason = error.localizedDescription ?: @"未识别到码值";
    }
    if (outText != NULL) {
        *outText = firstText;
    }
    if (outReason != NULL) {
        *outReason = reason;
    }
}

/// 判断解码文本是否与输入内容一致：完全一致、带校验位 / 起止符的补全（前缀）或包含关系均视为一致。
/// @param decoded 解码文本。
/// @param payload 用户输入内容。
/// @return 一致返回 YES。
BOOL QCDemoDecodedMatchesPayload(NSString * _Nullable decoded, NSString *payload) {
    if (decoded.length == 0 || payload.length == 0) {
        return NO;
    }
    if ([decoded isEqualToString:payload]) {
        return YES;
    }
    if ([decoded hasPrefix:payload] || [payload hasPrefix:decoded]) {
        return YES;
    }
    return [decoded containsString:payload];
}

/// 按码类调用对应的图片生成 API。
/// @param payload 待编码文本。
/// @param symbology 码类。
/// @param ecLevel QR 纠错等级。
/// @param pixelSize QR 图片边长像素。
/// @param error 错误输出。
/// @return 生成成功的图片；失败返回 nil。
UIImage * _Nullable QCDemoGenerateImageWithPayload(NSString *payload,
                                                    QCDemoGenerateSymbology symbology,
                                                    QCQRErrorCorrectionLevel ecLevel,
                                                    NSInteger pixelSize,
                                                    NSError * _Nullable * _Nullable error) {
    if (symbology == QCDemoGenerateSymbologyQRCode) {
        QCQRGenerateOptions options = QCQRGenerateOptionsDefault();
        options.errorCorrectionLevel = ecLevel;
        options.pixelSize = (int)pixelSize;
        options.quietZone = 4;
        return [UIImage qc_imageWithQRText:payload options:&options error:error];
    }
    if (symbology >= QCDemoGenerateSymbologyEAN13 && symbology <= QCDemoGenerateSymbologyCodabar) {
        QC1DBarcodeType type = QC1DBarcodeTypeEAN13;
        switch (symbology) {
            case QCDemoGenerateSymbologyEAN13: type = QC1DBarcodeTypeEAN13; break;
            case QCDemoGenerateSymbologyUPCA: type = QC1DBarcodeTypeUPCA; break;
            case QCDemoGenerateSymbologyCode128: type = QC1DBarcodeTypeCode128; break;
            case QCDemoGenerateSymbologyCode39: type = QC1DBarcodeTypeCode39; break;
            case QCDemoGenerateSymbologyITF: type = QC1DBarcodeTypeITF; break;
            case QCDemoGenerateSymbologyCodabar: type = QC1DBarcodeTypeCodabar; break;
            default: break;
        }
        QC1DGenerateOptions options = QC1DGenerateOptionsDefault();
        options.quietZone = 10;
        options.moduleWidth = 3;
        options.height = 120;
        CGImageRef cgImage = QC1DCreateImage(payload, type, &options, error);
        if (!cgImage) {
            return nil;
        }
        UIImage *image = [UIImage imageWithCGImage:cgImage];
        CGImageRelease(cgImage);
        return image;
    }
    if (symbology >= QCDemoGenerateSymbologyPDF417 && symbology <= QCDemoGenerateSymbologyAztec) {
        QC2DBarcodeType type = QC2DBarcodeTypePDF417;
        if (symbology == QCDemoGenerateSymbologyDataMatrix) {
            type = QC2DBarcodeTypeDataMatrix;
        } else if (symbology == QCDemoGenerateSymbologyAztec) {
            type = QC2DBarcodeTypeAztec;
        }
        QC2DGenerateOptions options = QC2DGenerateOptionsDefault();
        options.scale = 6;
        options.quietZone = 4;
        CGImageRef cgImage = QC2DCreateImage(payload, type, &options, error);
        if (!cgImage) {
            return nil;
        }
        UIImage *image = [UIImage imageWithCGImage:cgImage];
        CGImageRelease(cgImage);
        return image;
    }
    if (symbology == QCDemoGenerateSymbologyMaxiCode) {
        QCMaxiCodeGenerateOptions options = QCMaxiCodeGenerateOptionsDefault();
        options.mode = QCMaxiCodeMode4;
        options.scale = 8;
        options.quietZone = 2;
        CGImageRef cgImage = QCMaxiCodeCreateImage(payload, &options, error);
        if (!cgImage) {
            return nil;
        }
        UIImage *image = [UIImage imageWithCGImage:cgImage];
        CGImageRelease(cgImage);
        return image;
    }
    if (symbology == QCDemoGenerateSymbologyWatermark) {
        NSData *pngData = QCWatermarkGeneratePNGData(payload, 0, 0, NULL, error);
        if (!pngData) {
            return nil;
        }
        UIImage *image = [UIImage imageWithData:pngData];
        if (!image && error) {
            *error = [NSError errorWithDomain:@"QcoreScanKitDemoGenerate"
                                         code:2
                                     userInfo:@{NSLocalizedDescriptionKey: @"水印图片数据解析失败"}];
        }
        return image;
    }
    if (error) {
        *error = [NSError errorWithDomain:@"QcoreScanKitDemoGenerate"
                                     code:1
                                 userInfo:@{NSLocalizedDescriptionKey: @"不支持的码类"}];
    }
    return nil;
}