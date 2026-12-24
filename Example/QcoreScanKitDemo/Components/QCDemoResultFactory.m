//
//  QCDemoResultFactory.m
//  QcoreScanKitDemo
//
//  解码结果转换与连续扫描去重辅助实现。
//

#import "QCDemoResultFactory.h"

/// 空间连续性校验：中心点偏移不超过两码平均长边的 35%。
static const CGFloat kQCDemoContinuousCenterTolerance = 0.35;
/// 空间连续性校验：同一码再次出现时尺寸长边比例不超过 1.4。
static const CGFloat kQCDemoContinuousScaleTolerance = 1.4;

/// 将 UIImage 按当前方向整理为 CGImage；返回对象由调用方 CGImageRelease。
/// @param image 输入图片。
/// @return 返回 CGImageRef；失败返回 NULL。
CGImageRef QCDemoCreateCGImageWithOrientation(UIImage *image) {
    if (!image) {
        return NULL;
    }
    if (image.imageOrientation == UIImageOrientationUp && image.CGImage != NULL) {
        return CGImageRetain(image.CGImage);
    }
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = image.scale;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:image.size
                                                                              format:format];
    UIImage *normalized = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
        [image drawInRect:CGRectMake(0.0, 0.0, image.size.width, image.size.height)];
    }];
    return normalized.CGImage != NULL ? CGImageRetain(normalized.CGImage) : NULL;
}

/// 返回一维码码制的可读名称。
/// @param symbology 码制枚举。
/// @return 返回展示名称。
static NSString *QCDemoOneDSymbologyName(QC1DBarcodeType symbology) {
    switch (symbology) {
        case QC1DBarcodeTypeEAN13: return @"EAN-13";
        case QC1DBarcodeTypeUPCA: return @"UPC-A";
        case QC1DBarcodeTypeCode128: return @"Code 128";
        case QC1DBarcodeTypeCode39: return @"Code 39";
        case QC1DBarcodeTypeITF: return @"ITF";
        case QC1DBarcodeTypeCodabar: return @"Codabar";
        default: return @"未知";
    }
}

/// 返回二维码码制的可读名称。
/// @param symbology 码制枚举。
/// @return 返回展示名称。
static NSString *QCDemoTwoDSymbologyName(QC2DBarcodeType symbology) {
    switch (symbology) {
        case QC2DBarcodeTypePDF417: return @"PDF417";
        case QC2DBarcodeTypeDataMatrix: return @"Data Matrix";
        case QC2DBarcodeTypeAztec: return @"Aztec";
        default: return @"未知";
    }
}

/// 由四个角点计算包围盒；无效或退化包围盒返回 CGRectNull。
static CGRect QCDemoBoundingRectFromPoints(CGPoint p0, CGPoint p1, CGPoint p2, CGPoint p3) {
    CGFloat minX = MIN(MIN(p0.x, p1.x), MIN(p2.x, p3.x));
    CGFloat maxX = MAX(MAX(p0.x, p1.x), MAX(p2.x, p3.x));
    CGFloat minY = MIN(MIN(p0.y, p1.y), MIN(p2.y, p3.y));
    CGFloat maxY = MAX(MAX(p0.y, p1.y), MAX(p2.y, p3.y));
    if (maxX <= minX || maxY <= minY) {
        return CGRectNull;
    }
    return CGRectMake(minX, minY, maxX - minX, maxY - minY);
}

/// 计算 QR 角点包围盒。
CGRect QCDemoBoundingRectFromQRQuad(QCQuad quad) {
    return QCDemoBoundingRectFromPoints(CGPointMake(quad.p[0].x, quad.p[0].y),
                                        CGPointMake(quad.p[1].x, quad.p[1].y),
                                        CGPointMake(quad.p[2].x, quad.p[2].y),
                                        CGPointMake(quad.p[3].x, quad.p[3].y));
}

/// 计算一维码角点包围盒。
CGRect QCDemoBoundingRectFromOneDQuad(QC1DQuad quad) {
    return QCDemoBoundingRectFromPoints(CGPointMake(quad.topLeft.x, quad.topLeft.y),
                                        CGPointMake(quad.topRight.x, quad.topRight.y),
                                        CGPointMake(quad.bottomRight.x, quad.bottomRight.y),
                                        CGPointMake(quad.bottomLeft.x, quad.bottomLeft.y));
}

/// 计算二维矩阵码角点包围盒。
CGRect QCDemoBoundingRectFromTwoDQuad(QC2DQuad quad) {
    return QCDemoBoundingRectFromPoints(CGPointMake(quad.topLeft.x, quad.topLeft.y),
                                        CGPointMake(quad.topRight.x, quad.topRight.y),
                                        CGPointMake(quad.bottomRight.x, quad.bottomRight.y),
                                        CGPointMake(quad.bottomLeft.x, quad.bottomLeft.y));
}

/// 计算 MaxiCode 角点包围盒。
CGRect QCDemoBoundingRectFromMaxiQuad(QCMaxiCodeQuad quad) {
    return QCDemoBoundingRectFromPoints(CGPointMake(quad.topLeft.x, quad.topLeft.y),
                                        CGPointMake(quad.topRight.x, quad.topRight.y),
                                        CGPointMake(quad.bottomRight.x, quad.bottomRight.y),
                                        CGPointMake(quad.bottomLeft.x, quad.bottomLeft.y));
}

/// 计算混合扫码结果的角点包围盒；水印或未知原始结果返回 CGRectNull。
CGRect QCDemoBoundingRectFromMixedResult(QCMixedScanResult *result) {
    id raw = result.rawResult;
    if (result.kind == QCMixedScanCodeKindQRCode && [raw isKindOfClass:[QCQRResult class]]) {
        return QCDemoBoundingRectFromQRQuad(((QCQRResult *)raw).quad);
    }
    if (result.kind == QCMixedScanCodeKindOneD && [raw isKindOfClass:[QC1DResult class]]) {
        return QCDemoBoundingRectFromOneDQuad(((QC1DResult *)raw).quad);
    }
    if (result.kind == QCMixedScanCodeKindTwoD && [raw isKindOfClass:[QC2DResult class]]) {
        return QCDemoBoundingRectFromTwoDQuad(((QC2DResult *)raw).quad);
    }
    if (result.kind == QCMixedScanCodeKindMaxiCode && [raw isKindOfClass:[QCMaxiCodeResult class]]) {
        return QCDemoBoundingRectFromMaxiQuad(((QCMaxiCodeResult *)raw).quad);
    }
    return CGRectNull;
}

/// 判断两个角点包围盒是否属于画面中同一位置、相近尺寸的码，用于空间连续性校验。
BOOL QCDemoBoundsAreSpatiallyContinuous(CGRect previous, CGRect current) {
    if (CGRectIsNull(previous) || CGRectIsNull(current)) {
        return YES; // 无几何信息时回退为仅按码身份与时间窗口去重。
    }
    CGFloat previousWidth = CGRectGetWidth(previous);
    CGFloat previousHeight = CGRectGetHeight(previous);
    CGFloat currentWidth = CGRectGetWidth(current);
    CGFloat currentHeight = CGRectGetHeight(current);
    if (previousWidth <= 0.0 || previousHeight <= 0.0 || currentWidth <= 0.0 || currentHeight <= 0.0) {
        return YES;
    }
    CGFloat previousLongSide = MAX(previousWidth, previousHeight);
    CGFloat currentLongSide = MAX(currentWidth, currentHeight);
    CGFloat averageLongSide = (previousLongSide + currentLongSide) * 0.5;
    CGPoint previousCenter = CGPointMake(CGRectGetMidX(previous), CGRectGetMidY(previous));
    CGPoint currentCenter = CGPointMake(CGRectGetMidX(current), CGRectGetMidY(current));
    if (hypot(currentCenter.x - previousCenter.x, currentCenter.y - previousCenter.y) >
        averageLongSide * kQCDemoContinuousCenterTolerance) {
        return NO;
    }
    CGFloat scaleRatio = MAX(previousLongSide, currentLongSide) / MIN(previousLongSide, currentLongSide);
    return scaleRatio <= kQCDemoContinuousScaleTolerance;
}

/// 生成连续扫描去重身份：码类 + 码值（含附加码）。
NSString *QCDemoContinuousIdentity(QCDemoResultItem *item) {
    return [NSString stringWithFormat:@"%@\x1F%@", item.symbology ?: @"", item.value ?: @""];
}

/// 由 QR 解码结果构造结果卡片条目，技术详情包含版本、纠错等级、方向与角点。
/// @param result QR 解码结果。
/// @param source 来源说明，如「QR 图片识别」。
/// @return 结果卡片条目。
QCDemoResultItem *QCDemoResultItemFromQR(QCQRResult *result, NSString *source) {
    NSArray<NSString *> *details = @[
        [NSString stringWithFormat:@"版本 %d", result.version],
        [NSString stringWithFormat:@"纠错 %@", result.ecLevel.length > 0 ? result.ecLevel : @"-"],
        [NSString stringWithFormat:@"方向 %.1f°", result.orientation],
        [NSString stringWithFormat:@"角点 (%.0f, %.0f)~(%.0f, %.0f)",
         result.quad.p[0].x, result.quad.p[0].y, result.quad.p[2].x, result.quad.p[2].y],
    ];
    return [[QCDemoResultItem alloc] initWithValue:result.text ?: @""
                                         symbology:@"QR Code"
                                            source:source
                                       detailLines:details];
}

/// 由一维码解码结果构造结果卡片条目，存在附加码时拼接到码值中展示。
/// @param result 一维码解码结果。
/// @param source 来源说明。
/// @return 结果卡片条目。
QCDemoResultItem *QCDemoResultItemFromOneD(QC1DResult *result, NSString *source) {
    NSString *value = result.addonText.length > 0
        ? [NSString stringWithFormat:@"%@  附加码：%@", result.text ?: @"", result.addonText]
        : (result.text ?: @"");
    NSArray<NSString *> *details = @[
        [NSString stringWithFormat:@"方向 %.1f°", result.orientation],
        [NSString stringWithFormat:@"角点 (%.0f, %.0f)~(%.0f, %.0f)",
         result.quad.topLeft.x, result.quad.topLeft.y, result.quad.bottomRight.x, result.quad.bottomRight.y],
    ];
    return [[QCDemoResultItem alloc] initWithValue:value
                                         symbology:QCDemoOneDSymbologyName(result.symbology)
                                            source:source
                                       detailLines:details];
}

/// 由 PDF417 / Data Matrix / Aztec 解码结果构造结果卡片条目。
/// @param result 二维码解码结果。
/// @param source 来源说明。
/// @return 结果卡片条目。
QCDemoResultItem *QCDemoResultItemFromTwoD(QC2DResult *result, NSString *source) {
    NSArray<NSString *> *details = @[
        [NSString stringWithFormat:@"方向 %.1f°", result.orientation],
        [NSString stringWithFormat:@"角点 (%.0f, %.0f)~(%.0f, %.0f)",
         result.quad.topLeft.x, result.quad.topLeft.y, result.quad.bottomRight.x, result.quad.bottomRight.y],
    ];
    return [[QCDemoResultItem alloc] initWithValue:result.text ?: @""
                                         symbology:QCDemoTwoDSymbologyName(result.symbology)
                                            source:source
                                       detailLines:details];
}

/// 由 MaxiCode 解码结果构造结果卡片条目，技术详情包含模式、方向、纠错码字与邮政信息。
/// @param result MaxiCode 解码结果。
/// @param source 来源说明。
/// @return 结果卡片条目。
QCDemoResultItem *QCDemoResultItemFromMaxiCode(QCMaxiCodeResult *result, NSString *source) {
    NSMutableArray<NSString *> *details = [NSMutableArray arrayWithObjects:
        [NSString stringWithFormat:@"模式 Mode %ld", (long)result.mode],
        [NSString stringWithFormat:@"方向 %.1f°", result.orientation],
        [NSString stringWithFormat:@"纠错码字 %lu", (unsigned long)result.corrections],
        nil];
    if (result.postalCode.length > 0) {
        [details addObject:[NSString stringWithFormat:@"邮编 %@  国家 %ld  服务类 %ld",
                            result.postalCode, (long)result.countryCode, (long)result.serviceClass]];
    }
    return [[QCDemoResultItem alloc] initWithValue:result.text ?: @""
                                         symbology:@"MaxiCode"
                                            source:source
                                       detailLines:details];
}

/// 由混合扫码统一结果构造结果卡片条目，按码类生成对应技术详情。
/// @param result 混合扫码统一结果。
/// @param source 来源说明。
/// @return 结果卡片条目。
QCDemoResultItem *QCDemoResultItemFromMixed(QCMixedScanResult *result, NSString *source) {
    NSString *value = result.addonText.length > 0
        ? [NSString stringWithFormat:@"%@  附加码：%@", result.text ?: @"", result.addonText]
        : (result.text ?: @"");
    NSMutableArray<NSString *> *details = [NSMutableArray array];
    id raw = result.rawResult;
    if (result.kind == QCMixedScanCodeKindQRCode && [raw isKindOfClass:[QCQRResult class]]) {
        QCQRResult *qr = (QCQRResult *)raw;
        [details addObject:[NSString stringWithFormat:@"版本 %d", qr.version]];
        [details addObject:[NSString stringWithFormat:@"纠错 %@", qr.ecLevel.length > 0 ? qr.ecLevel : @"-"]];
        [details addObject:[NSString stringWithFormat:@"方向 %.1f°", qr.orientation]];
        [details addObject:[NSString stringWithFormat:@"角点 (%.0f, %.0f)~(%.0f, %.0f)",
                            qr.quad.p[0].x, qr.quad.p[0].y, qr.quad.p[2].x, qr.quad.p[2].y]];
    } else if (result.kind == QCMixedScanCodeKindOneD && [raw isKindOfClass:[QC1DResult class]]) {
        QC1DResult *oneD = (QC1DResult *)raw;
        [details addObject:[NSString stringWithFormat:@"方向 %.1f°", oneD.orientation]];
        [details addObject:[NSString stringWithFormat:@"角点 (%.0f, %.0f)~(%.0f, %.0f)",
                            oneD.quad.topLeft.x, oneD.quad.topLeft.y,
                            oneD.quad.bottomRight.x, oneD.quad.bottomRight.y]];
    } else if (result.kind == QCMixedScanCodeKindTwoD && [raw isKindOfClass:[QC2DResult class]]) {
        QC2DResult *twoD = (QC2DResult *)raw;
        [details addObject:[NSString stringWithFormat:@"方向 %.1f°", twoD.orientation]];
        [details addObject:[NSString stringWithFormat:@"角点 (%.0f, %.0f)~(%.0f, %.0f)",
                            twoD.quad.topLeft.x, twoD.quad.topLeft.y,
                            twoD.quad.bottomRight.x, twoD.quad.bottomRight.y]];
    } else if (result.kind == QCMixedScanCodeKindMaxiCode && [raw isKindOfClass:[QCMaxiCodeResult class]]) {
        QCMaxiCodeResult *maxi = (QCMaxiCodeResult *)raw;
        [details addObject:[NSString stringWithFormat:@"模式 Mode %ld", (long)maxi.mode]];
        [details addObject:[NSString stringWithFormat:@"方向 %.1f°", maxi.orientation]];
        [details addObject:[NSString stringWithFormat:@"纠错码字 %lu", (unsigned long)maxi.corrections]];
    } else if (result.kind == QCMixedScanCodeKindWatermark && [raw isKindOfClass:[QCWatermarkResult class]]) {
        QCWatermarkResult *watermark = (QCWatermarkResult *)raw;
        [details addObject:[NSString stringWithFormat:@"置信度 %.2f", watermark.confidence]];
        [details addObject:[NSString stringWithFormat:@"分块数 %lu", (unsigned long)watermark.blockCount]];
    }
    return [[QCDemoResultItem alloc] initWithValue:value
                                         symbology:result.symbologyName
                                            source:source
                                       detailLines:details];
}
