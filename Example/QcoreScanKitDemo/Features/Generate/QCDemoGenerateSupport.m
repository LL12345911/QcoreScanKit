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

NSInteger QCDemoGenerateQRMaskPatternAtIndex(NSInteger index) {
    if (index <= 0 || index > 8) {
        return -1;
    }
    return index - 1;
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

/// 按 QR 高级选项生成二维码图片。
/// @param payload 待编码文本。
/// @param ecLevel 纠错等级。
/// @param pixelSize 图片边长像素。
/// @param maskPattern 掩码模式（-1 自动，0..7 指定）。
/// @param boostErrorCorrection 是否自动提升纠错等级。
/// @param error 错误输出。
/// @return 生成成功的图片；失败返回 nil。
UIImage * _Nullable QCDemoGenerateQRImageWithPayload(NSString *payload,
                                                      QCQRErrorCorrectionLevel ecLevel,
                                                      NSInteger pixelSize,
                                                      NSInteger maskPattern,
                                                      BOOL boostErrorCorrection,
                                                      NSError * _Nullable * _Nullable error) {
    return QCDemoGenerateStyledQRImageWithPayload(payload, ecLevel, pixelSize, maskPattern,
                                                  boostErrorCorrection, QCQRImageStyleClassic,
                                                  nil, error);
}

/// 创建 Demo 花式二维码默认使用的正方形 Logo 图片。
/// @return 返回 256×256 的默认 Logo 图片。
UIImage *QCDemoGenerateDefaultQRLogoImage(void) {
    static UIImage *defaultLogo = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CGSize size = CGSizeMake(256.0, 256.0);
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
        format.scale = 1.0;
        format.opaque = YES;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
        defaultLogo = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull rendererContext) {
            CGContextRef context = rendererContext.CGContext;
            // 使用深色渐变铺满整张 Logo，保证样式 2/4 用 Logo 替换黑色模块时仍保留足够对比度。
            CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
            CGFloat components[] = {
                0.09, 0.14, 0.30, 1.0,
                0.16, 0.29, 0.55, 1.0,
                0.08, 0.24, 0.25, 1.0,
            };
            CGFloat locations[] = { 0.0, 0.55, 1.0 };
            CGGradientRef gradient = CGGradientCreateWithColorComponents(colorSpace, components, locations, 3);
            CGContextDrawLinearGradient(context, gradient,
                                        CGPointMake(0.0, 0.0), CGPointMake(size.width, size.height),
                                        kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
            CGGradientRelease(gradient);
            CGColorSpaceRelease(colorSpace);

            // 中心绘制白色 Q 标记，作为默认 Logo 的视觉识别元素。
            NSDictionary<NSAttributedStringKey, id> *attributes = @{
                NSFontAttributeName: [UIFont systemFontOfSize:150.0 weight:UIFontWeightHeavy],
                NSForegroundColorAttributeName: [UIColor whiteColor],
            };
            NSString *mark = @"Q";
            CGSize textSize = [mark sizeWithAttributes:attributes];
            CGPoint origin = CGPointMake((size.width - textSize.width) * 0.5,
                                         (size.height - textSize.height) * 0.5);
            [mark drawAtPoint:origin withAttributes:attributes];
        }];
    });
    return defaultLogo;
}

/// 将相册选择的 Logo 图片按方向归一化并限制最大边长，避免 EXIF 方向导致 Logo 旋转或超大原图占用内存。
/// @param logoImage 原始 Logo 图片。
/// @return 归一化后的 Logo 图片；输入为空时返回 nil。
static UIImage * _Nullable QCDemoNormalizedLogoImage(UIImage * _Nullable logoImage) {
    if (logoImage == nil) {
        return nil;
    }
    CGSize pixelSize = CGSizeMake(logoImage.size.width * logoImage.scale,
                                  logoImage.size.height * logoImage.scale);
    if (pixelSize.width <= 0.0 || pixelSize.height <= 0.0) {
        return logoImage;
    }
    const CGFloat maxSide = 1024.0;
    CGFloat longest = MAX(pixelSize.width, pixelSize.height);
    BOOL needsResize = (longest > maxSide);
    if (logoImage.imageOrientation == UIImageOrientationUp && !needsResize) {
        return logoImage;
    }
    CGFloat factor = needsResize ? (maxSide / longest) : 1.0;
    CGSize targetSize = CGSizeMake(MAX(1.0, floor(pixelSize.width * factor)),
                                   MAX(1.0, floor(pixelSize.height * factor)));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:targetSize format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull rendererContext) {
        (void)rendererContext;
        [logoImage drawInRect:CGRectMake(0.0, 0.0, targetSize.width, targetSize.height)];
    }];
}

/// 按 QR 高级选项与花式样式生成二维码图片。
/// @param payload 待编码文本。
/// @param ecLevel 纠错等级（经典样式使用；样式 2–6 由库内强制使用 H 级纠错）。
/// @param pixelSize 图片边长像素。
/// @param maskPattern 掩码模式（-1 自动，0..7 指定）。
/// @param boostErrorCorrection 是否在版本不变时自动提升纠错等级（仅经典样式生效）。
/// @param style 花式样式，取值见 QCQRImageStyle。
/// @param logoImage 样式 2–6 使用的 Logo 图片；传 nil 时使用内置默认 Logo，经典样式忽略该参数。
/// @param error 错误输出。
/// @return 生成成功的图片；失败返回 nil。
UIImage * _Nullable QCDemoGenerateStyledQRImageWithPayload(NSString *payload,
                                                            QCQRErrorCorrectionLevel ecLevel,
                                                            NSInteger pixelSize,
                                                            NSInteger maskPattern,
                                                            BOOL boostErrorCorrection,
                                                            QCQRImageStyle style,
                                                            UIImage * _Nullable logoImage,
                                                            NSError * _Nullable * _Nullable error) {
    QCQRGenerateOptions options = QCQRGenerateOptionsDefault();
    options.errorCorrectionLevel = ecLevel;
    options.pixelSize = (int)pixelSize;
    options.quietZone = 4;
    options.maskPattern = (int)maskPattern;
    options.boostErrorCorrection = boostErrorCorrection;
    CGImageRef logoCGImage = NULL;
    if (style != QCQRImageStyleClassic) {
        UIImage *resolvedLogo = logoImage ?: QCDemoGenerateDefaultQRLogoImage();
        UIImage *normalizedLogo = QCDemoNormalizedLogoImage(resolvedLogo);
        CGImageRef rawLogoImage = normalizedLogo.CGImage;
        if (rawLogoImage == NULL) {
            if (error) {
                *error = [NSError errorWithDomain:@"QcoreScanKitDemoGenerate"
                                             code:3
                                         userInfo:@{NSLocalizedDescriptionKey: @"Logo 图片没有可用的位图数据"}];
            }
            return nil;
        }
        // ARC 下强引用局部 UIImage 可能在最后一次使用后被提前释放，这里显式持有 CGImage 直到生成结束。
        logoCGImage = CGImageRetain(rawLogoImage);
    }
    CGImageRef cgImage = QCQRCreateStyleImage(payload, &options, style, logoCGImage, error);
    if (logoCGImage != NULL) {
        CGImageRelease(logoCGImage);
    }
    if (cgImage == NULL) {
        return nil;
    }
    UIImage *image = [[UIImage alloc] initWithCGImage:cgImage scale:1.0 orientation:UIImageOrientationUp];
    CGImageRelease(cgImage);
    return image;
}

/// 按可配置二维码样式生成图片；Logo 仅在样式要求显示时归一化并传给核心渲染器。
UIImage * _Nullable QCDemoGenerateConfiguredQRImageWithPayload(NSString *payload,
                                                               QCQRErrorCorrectionLevel ecLevel,
                                                               NSInteger pixelSize,
                                                               NSInteger quietZone,
                                                               NSInteger version,
                                                               NSInteger maskPattern,
                                                               BOOL boostErrorCorrection,
                                                               QCQRCodeStyle style,
                                                               UIImage * _Nullable logoImage,
                                                               NSError * _Nullable * _Nullable error) {
    return QCDemoGenerateConfiguredQRImageWithPayloadAndFillImages(payload, ecLevel, pixelSize,
                                                                   quietZone, version, maskPattern,
                                                                   boostErrorCorrection, style,
                                                                   logoImage, nil, nil, error);
}

/// 按可配置二维码样式与自定义填充图片生成图片。
static UIImage * _Nullable QCDemoGenerateConfiguredQRImageWithFillImagesInternal(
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
    NSError * _Nullable * _Nullable error) {
    QCQRGenerateOptions options = QCQRGenerateOptionsDefault();
    options.errorCorrectionLevel = ecLevel;
    options.pixelSize = (int)MAX(1, pixelSize);
    options.quietZone = (int)MIN(MAX(0, quietZone), 64);
    options.version = (int)MIN(MAX(0, version), 40);
    options.maskPattern = (int)maskPattern;
    options.boostErrorCorrection = boostErrorCorrection;
    CGImageRef logoCGImage = NULL;
    if (style.logoScale > 0.0) {
        UIImage *resolvedLogo = logoImage ?: QCDemoGenerateDefaultQRLogoImage();
        UIImage *normalizedLogo = QCDemoNormalizedLogoImage(resolvedLogo);
        CGImageRef rawLogoImage = normalizedLogo.CGImage;
        if (rawLogoImage == NULL) {
            if (error) {
                *error = [NSError errorWithDomain:@"QcoreScanKitDemoGenerate"
                                             code:3
                                         userInfo:@{NSLocalizedDescriptionKey: @"Logo 图片没有可用的位图数据"}];
            }
            return nil;
        }
        // ARC 下强引用局部 UIImage 可能在最后一次使用后被提前释放，这里显式持有 CGImage 直到生成结束。
        logoCGImage = CGImageRetain(rawLogoImage);
    }
    CGImageRef foregroundCGImage = foregroundImage.CGImage != NULL ? CGImageRetain(foregroundImage.CGImage) : NULL;
    CGImageRef backgroundCGImage = backgroundImage.CGImage != NULL ? CGImageRetain(backgroundImage.CGImage) : NULL;
    CGImageRef cgImage = QCQRCreateConfiguredStyleImageWithFillImages(payload, &options, style, logoCGImage,
                                                                      foregroundCGImage, backgroundCGImage, error);
    if (foregroundCGImage != NULL) {
        CGImageRelease(foregroundCGImage);
    }
    if (backgroundCGImage != NULL) {
        CGImageRelease(backgroundCGImage);
    }
    if (logoCGImage != NULL) {
        CGImageRelease(logoCGImage);
    }
    if (cgImage == NULL) {
        return nil;
    }
    UIImage *image = [[UIImage alloc] initWithCGImage:cgImage scale:1.0 orientation:UIImageOrientationUp];
    CGImageRelease(cgImage);
    return image;
}

UIImage * _Nullable QCDemoGenerateConfiguredQRImageWithPayloadAndFillImages(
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
    NSError * _Nullable * _Nullable error) {
    return QCDemoGenerateConfiguredQRImageWithFillImagesInternal(payload, ecLevel, pixelSize, quietZone,
                                                                 version, maskPattern, boostErrorCorrection,
                                                                 style, logoImage, foregroundImage,
                                                                 backgroundImage, error);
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
        return QCDemoGenerateQRImageWithPayload(payload, ecLevel, pixelSize, -1, NO, error);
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
        QCWatermarkOptions options = QCWatermarkOptionsDefault();
        options.algorithm = QCWatermarkAlgorithmBlindDWT;
        NSData *pngData = QCWatermarkGeneratePNGData(payload, 0, 0, &options, error);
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