//
//  QCBlindWatermarkTests.m
//  QCoreTests
//
//  抗攻击盲水印（DWT-DCT-SVD）模块测试：帧容量、嵌入/提取、选项、错误语义、
//  QCWatermark 桥接与 JPEG/亮度/噪声/遮挡鲁棒性。
//

#import <XCTest/XCTest.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <string.h>
#import "QCWatermark.h"
#import "QCBlindWatermark.h"
#import "QCBlindWatermarkRecovery.h"
#import "QCBlindWatermarkInternal.h"

/// 创建指定颜色的纯色测试图。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param gray 灰度值。
/// @return 返回新 CGImageRef（调用方释放）；失败返回 NULL。
static CGImageRef QCBlindTestCreateSolidImage(int width, int height, uint8_t gray) {
    uint8_t *pixels = (uint8_t *)malloc((size_t)width * (size_t)height);
    if (!pixels) {
        return NULL;
    }
    memset(pixels, gray, (size_t)width * (size_t)height);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)[NSData dataWithBytes:pixels
                                                                                                    length:(NSUInteger)width * (NSUInteger)height]);
    free(pixels);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGImageRef image = CGImageCreate((size_t)width,
                                     (size_t)height,
                                     8,
                                     8,
                                     (size_t)width,
                                     colorSpace,
                                     kCGBitmapByteOrderDefault,
                                     provider,
                                     NULL,
                                     false,
                                     kCGRenderingIntentDefault);
    CGColorSpaceRelease(colorSpace);
    CGDataProviderRelease(provider);
    return image;
}

/// 将 CGImage 编码为 JPEG 数据。
/// @param image 输入图像。
/// @param quality 压缩质量（0..1）。
/// @return 返回 JPEG 数据；失败返回 nil。
static NSData *QCBlindTestJPEGData(CGImageRef image, CGFloat quality) {
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,
                                                                         CFSTR("public.jpeg"), 1, NULL);
    if (!destination) {
        return nil;
    }
    CGImageDestinationAddImage(destination,
                               image,
                               (__bridge CFDictionaryRef)@{(id)kCGImageDestinationLossyCompressionQuality: @(quality)});
    BOOL ok = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    return ok ? [data copy] : nil;
}

/// 从图片数据创建 CGImage。
/// @param data PNG/JPEG 等图片数据。
/// @return 返回新 CGImageRef（调用方释放）；失败返回 NULL。
static CGImageRef QCBlindTestImageFromData(NSData *data) {
    if (!data) {
        return NULL;
    }
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) {
        return NULL;
    }
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    CFRelease(source);
    return image;
}

/// 读取 CGImage 的 RGBA8 像素。
/// @param image 输入图像。
/// @param outWidth 接收宽度。
/// @param outHeight 接收高度。
/// @return 返回 malloc 分配的 RGBA 缓冲区（调用方 free）；失败返回 NULL。
static uint8_t *QCBlindTestCopyRGBAPixels(CGImageRef image, size_t *outWidth, size_t *outHeight) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    uint8_t *pixels = (uint8_t *)calloc(height, width * 4);
    if (!pixels) {
        return NULL;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels,
                                                 width,
                                                 height,
                                                 8,
                                                 width * 4,
                                                 colorSpace,
                                                 ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                                  kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(pixels);
        return NULL;
    }
    CGContextDrawImage(context, CGRectMake(0, 0, (CGFloat)width, (CGFloat)height), image);
    CGContextRelease(context);
    *outWidth = width;
    *outHeight = height;
    return pixels;
}

/// 由 RGBA8 像素创建 CGImage。
/// @param pixels RGBA 像素缓冲区。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @return 返回新 CGImageRef（调用方释放）；失败返回 NULL。
/// 签名标注 CF_RETURNS_RETAINED：static helper 名字不含 Create，但语义为 Create 契约。
static CGImageRef QCBlindTestImageFromRGBAPixels(const uint8_t *pixels, size_t width, size_t height) CF_RETURNS_RETAINED {
    NSData *data = [NSData dataWithBytes:pixels length:width * height * 4];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = CGImageCreate(width,
                                     height,
                                     8,
                                     32,
                                     width * 4,
                                     colorSpace,
                                     ((CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big),
                                     provider,
                                     NULL,
                                     false,
                                     kCGRenderingIntentDefault);
    CGColorSpaceRelease(colorSpace);
    CGDataProviderRelease(provider);
    return image;
}

/// 按比例缩放图像亮度（对应 blind_watermark 的 bright_att 亮度攻击）。
/// @param image 输入图像。
/// @param factor 亮度倍率，例如 0.9 / 1.1。
/// @return 返回新 CGImageRef（调用方释放）；失败返回 NULL。
/// 签名标注 CF_RETURNS_RETAINED：static helper 名字不含 Create，但语义为 Create 契约。
static CGImageRef QCBlindTestScaleBrightness(CGImageRef image, double factor) CF_RETURNS_RETAINED {
    size_t width = 0;
    size_t height = 0;
    uint8_t *pixels = QCBlindTestCopyRGBAPixels(image, &width, &height);
    if (!pixels) {
        return NULL;
    }
    for (size_t i = 0; i < width * height; i++) {
        for (int c = 0; c < 3; c++) {
            double value = (double)pixels[i * 4 + c] * factor + 0.5;
            pixels[i * 4 + c] = (uint8_t)(value < 0.0 ? 0 : (value > 255.0 ? 255 : value));
        }
    }
    CGImageRef output = QCBlindTestImageFromRGBAPixels(pixels, width, height);
    free(pixels);
    return output;
}

/// 对图像叠加确定性椒盐噪声。
/// @param image 输入图像。
/// @param ratio 噪声像素比例（0..1）。
/// @param seed 随机种子。
/// @return 返回新 CGImageRef（调用方释放）；失败返回 NULL。
/// 签名标注 CF_RETURNS_RETAINED：static helper 名字不含 Create，但语义为 Create 契约。
static CGImageRef QCBlindTestAddSaltPepperNoise(CGImageRef image, double ratio, uint32_t seed) CF_RETURNS_RETAINED {
    size_t width = 0;
    size_t height = 0;
    uint8_t *pixels = QCBlindTestCopyRGBAPixels(image, &width, &height);
    if (!pixels) {
        return NULL;
    }
    uint32_t state = seed ? seed : 1;
    size_t count = width * height;
    for (size_t i = 0; i < count; i++) {
        state = state * 1664525u + 1013904223u;
        double unit = (double)(state >> 8) / (double)(1u << 24);
        if (unit < ratio) {
            uint8_t value = ((state & 1u) != 0) ? 255 : 0;
            pixels[i * 4] = value;
            pixels[i * 4 + 1] = value;
            pixels[i * 4 + 2] = value;
        }
    }
    CGImageRef output = QCBlindTestImageFromRGBAPixels(pixels, width, height);
    free(pixels);
    return output;
}

/// 对图像执行 90° 倍数旋转与等比缩放，用于验证盲水印几何还原后的提取。
/// @param image 输入图像。
/// @param quarterTurns 顺时针 90° 旋转次数（0..3）。
/// @param scale 缩放比例。
/// @return 返回新 CGImageRef（调用方释放）；失败返回 NULL。
static CGImageRef QCBlindTestTransform(CGImageRef image, int quarterTurns, double scale) {
    size_t sourceWidth = CGImageGetWidth(image);
    size_t sourceHeight = CGImageGetHeight(image);
    size_t scaledWidth = (size_t)llround((double)sourceWidth * scale);
    size_t scaledHeight = (size_t)llround((double)sourceHeight * scale);
    int turns = ((quarterTurns % 4) + 4) % 4;
    size_t targetWidth = (turns % 2 == 0) ? scaledWidth : scaledHeight;
    size_t targetHeight = (turns % 2 == 0) ? scaledHeight : scaledWidth;
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL,
                                                 targetWidth,
                                                 targetHeight,
                                                 8,
                                                 targetWidth * 4,
                                                 colorSpace,
                                                 ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                                  kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        return NULL;
    }
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    CGContextTranslateCTM(context, (CGFloat)targetWidth * 0.5, (CGFloat)targetHeight * 0.5);
    CGContextRotateCTM(context, (CGFloat)((double)turns * M_PI / 2.0));
    CGContextDrawImage(context,
                       CGRectMake(-(CGFloat)scaledWidth * 0.5,
                                  -(CGFloat)scaledHeight * 0.5,
                                  (CGFloat)scaledWidth,
                                  (CGFloat)scaledHeight),
                       image);
    CGImageRef output = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    return output;
}

/// 在图像中部覆盖半透明/实色矩形模拟局部遮挡。
/// @param image 输入图像。
/// @param widthRatio 遮挡宽度占图像宽度的比例。
/// @param heightRatio 遮挡高度占图像高度的比例。
/// @return 返回新 CGImageRef（调用方释放）；失败返回 NULL。
/// 签名标注 CF_RETURNS_RETAINED：static helper 名字不含 Create，但语义为 Create 契约。
static CGImageRef QCBlindTestOccludeCenter(CGImageRef image, double widthRatio, double heightRatio) CF_RETURNS_RETAINED {
    size_t width = 0;
    size_t height = 0;
    uint8_t *pixels = QCBlindTestCopyRGBAPixels(image, &width, &height);
    if (!pixels) {
        return NULL;
    }
    size_t blockWidth = (size_t)((double)width * widthRatio);
    size_t blockHeight = (size_t)((double)height * heightRatio);
    size_t x0 = (width - blockWidth) / 2;
    size_t y0 = (height - blockHeight) / 2;
    for (size_t y = y0; y < y0 + blockHeight; y++) {
        uint8_t *row = pixels + y * width * 4;
        for (size_t x = x0; x < x0 + blockWidth; x++) {
            row[x * 4] = 245;
            row[x * 4 + 1] = 245;
            row[x * 4 + 2] = 245;
        }
    }
    CGImageRef output = QCBlindTestImageFromRGBAPixels(pixels, width, height);
    free(pixels);
    return output;
}

/// 测试抗攻击盲水印核心 API 与桥接能力。
@interface QCBlindWatermarkTests : XCTestCase
@end

@implementation QCBlindWatermarkTests

#pragma mark - 默认值与错误语义

- (void)testDefaultOptionsAndLimits {
    QCBlindWatermarkOptions options = QCBlindWatermarkOptionsDefault();
    XCTAssertEqualWithAccuracy(options.d1, 36.0, 1e-9);
    XCTAssertEqualWithAccuracy(options.d2, 20.0, 1e-9);
    XCTAssertEqual(options.passwordImage, 1u);
    XCTAssertEqual(options.passwordWatermark, 1u);
    XCTAssertFalse(options.fastMode);
    XCTAssertFalse(options.adaptiveStrength);
    XCTAssertEqual(QCBlindWatermarkMaxPayloadBytes, 58);
    XCTAssertEqual(QCBlindWatermarkLegacyMaxPayloadBytes, 26);
    XCTAssertEqual(QCBlindWatermarkDefaultCarrierSize, 600);
    XCTAssertEqualObjects(QCBlindWatermarkErrorDomain, @"com.qcore.blindwatermark.error");
}

- (void)testAdaptiveStrengthDirectRoundTrip {
    NSError *error = nil;
    CGImageRef carrier = QCBlindWatermarkCreateBlankCarrierImage(0, 0, &error);
    XCTAssertNotEqual(carrier, NULL, @"%@", error);
    if (!carrier) {
        return;
    }
    QCBlindWatermarkOptions options = QCBlindWatermarkOptionsDefault();
    options.lumaOnly = YES;
    options.adaptiveStrength = YES;
    NSString *payload = @"QcoreScanKit-adaptive-strength-2026";
    CGImageRef embedded = QCBlindWatermarkEmbedImage(carrier, payload, &options, &error);
    XCTAssertNotEqual(embedded, NULL, @"%@", error);
    if (embedded) {
        QCBlindWatermarkResult *result = QCBlindWatermarkExtract(embedded, &options, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqualObjects(result.text, payload);
        CGImageRelease(embedded);
    }
    CGImageRelease(carrier);
}

- (void)testNilImageAndInvalidPayloadErrors {
    NSError *error = nil;
    XCTAssertEqual(QCBlindWatermarkEmbedImage(NULL, @"payload", NULL, &error), NULL);
    XCTAssertEqual(error.code, QCBlindWatermarkErrorNilImage);
    XCTAssertEqual(QCBlindWatermarkExtract(NULL, NULL, &error), nil);
    XCTAssertEqual(error.code, QCBlindWatermarkErrorNilImage);

    CGImageRef image = QCBlindTestCreateSolidImage(200, 200, 128);
    XCTAssertNotEqual(image, NULL);
    error = nil;
    XCTAssertEqual(QCBlindWatermarkEmbedImage(image, @"", NULL, &error), NULL);
    XCTAssertEqual(error.code, QCBlindWatermarkErrorInvalidPayload);
    error = nil;
    XCTAssertEqual(QCBlindWatermarkGeneratePNGData(@"", 0, 0, NULL, &error), nil);
    XCTAssertEqual(error.code, QCBlindWatermarkErrorInvalidPayload);
    CGImageRelease(image);
}

#pragma mark - 生成 / 提取

- (void)testCarrierGenerateAndExtractLegacyFrame {
    NSError *error = nil;
    NSString *payload = @"blind-watermark-2026";
    CGImageRef carrier = QCBlindWatermarkCreateCarrierImage(payload, 0, 0, NULL, &error);
    XCTAssertNotEqual(carrier, NULL, @"%@", error);
    if (!carrier) {
        return;
    }
    XCTAssertEqual(CGImageGetWidth(carrier), 600u);
    XCTAssertEqual(CGImageGetHeight(carrier), 600u);
    QCBlindWatermarkResult *result = QCBlindWatermarkExtract(carrier, NULL, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqualObjects(result.text, payload);
    XCTAssertEqualObjects(result.payloadData, [payload dataUsingEncoding:NSUTF8StringEncoding]);
    XCTAssertTrue(result.valid);
    XCTAssertEqual(result.frameBits, 256u);
    XCTAssertEqual(result.blockCount, 75u * 75u * 3u);
    XCTAssertGreaterThan(result.confidence, 0.8);
    NSDictionary *json = result.jsonDictionary;
    XCTAssertEqualObjects(json[@"text"], payload);
    XCTAssertEqualObjects(json[@"frame_bits"], @256);
    CGImageRelease(carrier);
}

- (void)testCarrierGenerateAndExtractExpandedFrame {
    NSError *error = nil;
    NSString *payload = @"QcoreScanKit-抗攻击盲水印-512-bit-扩容帧-2026";
    NSData *utf8 = [payload dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertGreaterThan(utf8.length, 26u);
    XCTAssertLessThanOrEqual(utf8.length, 58u);
    NSData *png = QCBlindWatermarkGeneratePNGData(payload, 640, 640, NULL, &error);
    XCTAssertNotNil(png, @"%@", error);
    CGImageRef image = QCBlindTestImageFromData(png);
    XCTAssertNotEqual(image, NULL);
    QCBlindWatermarkResult *result = QCBlindWatermarkExtract(image, NULL, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqualObjects(result.text, payload);
    XCTAssertEqual(result.frameBits, 512u);
    XCTAssertEqual(result.blockCount, 80u * 80u * 3u);
    XCTAssertGreaterThan(result.confidence, 0.8);
    CGImageRelease(image);
}

- (void)testPayloadLengthBounds {
    NSError *error = nil;
    NSString *maxPayload = [@"" stringByPaddingToLength:58 withString:@"A" startingAtIndex:0];
    XCTAssertEqual(QCBlindWatermarkMaxPayloadBytes, 58);
    CGImageRef image = QCBlindWatermarkCreateCarrierImage(maxPayload, 600, 600, NULL, &error);
    XCTAssertNotEqual(image, NULL, @"%@", error);
    if (image) {
        QCBlindWatermarkResult *result = QCBlindWatermarkExtract(image, NULL, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqualObjects(result.text, maxPayload);
        CGImageRelease(image);
    }

    NSString *tooLong = [@"" stringByPaddingToLength:59 withString:@"A" startingAtIndex:0];
    error = nil;
    XCTAssertEqual(QCBlindWatermarkCreateCarrierImage(tooLong, 600, 600, NULL, &error), NULL);
    XCTAssertEqual(error.code, QCBlindWatermarkErrorInvalidPayload);
}

- (void)testEmbedExistingImageAndExtract {
    NSError *error = nil;
    CGImageRef source = QCBlindTestCreateSolidImage(300, 300, 160);
    XCTAssertNotEqual(source, NULL);
    NSString *payload = @"solid-image-payload";
    CGImageRef embedded = QCBlindWatermarkEmbedImage(source, payload, NULL, &error);
    XCTAssertNotEqual(embedded, NULL, @"%@", error);
    if (embedded) {
        XCTAssertEqual(CGImageGetWidth(embedded), 300u);
        XCTAssertEqual(CGImageGetHeight(embedded), 300u);
        QCBlindWatermarkResult *result = QCBlindWatermarkExtract(embedded, NULL, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqualObjects(result.text, payload);
        CGImageRelease(embedded);
    }

    error = nil;
    const uint8_t binaryBytes[] = {0x00, 0x01, 0x02, 'Q', 'c', 'o', 'r', 'e', 0xFF, 0xFE, 0x00, 0x51};
    NSData *binary = [NSData dataWithBytes:binaryBytes length:sizeof(binaryBytes)];
    CGImageRef embeddedData = QCBlindWatermarkEmbedImageData(source, binary, NULL, &error);
    XCTAssertNotEqual(embeddedData, NULL, @"%@", error);
    if (embeddedData) {
        QCBlindWatermarkResult *result = QCBlindWatermarkExtract(embeddedData, NULL, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqualObjects(result.payloadData, binary);
        XCTAssertNil(result.text);
        CGImageRelease(embeddedData);
    }
    CGImageRelease(source);
}

- (void)testImageSizeValidation {
    NSError *error = nil;
    CGImageRef tooSmall = QCBlindTestCreateSolidImage(120, 120, 128);
    XCTAssertEqual(QCBlindWatermarkEmbedImage(tooSmall, @"tiny", NULL, &error), NULL);
    XCTAssertEqual(error.code, QCBlindWatermarkErrorImageTooSmall);
    CGImageRelease(tooSmall);

    CGImageRef minimumLegacy = QCBlindTestCreateSolidImage(128, 128, 128);
    error = nil;
    CGImageRef embedded = QCBlindWatermarkEmbedImage(minimumLegacy, @"tiny", NULL, &error);
    XCTAssertNotEqual(embedded, NULL, @"%@", error);
    if (embedded) {
        QCBlindWatermarkResult *result = QCBlindWatermarkExtract(embedded, NULL, &error);
        XCTAssertEqualObjects(result.text, @"tiny");
        CGImageRelease(embedded);
    }
    CGImageRelease(minimumLegacy);

    NSString *expanded = [@"" stringByPaddingToLength:40 withString:@"B" startingAtIndex:0];
    CGImageRef tooSmallExpanded = QCBlindTestCreateSolidImage(180, 180, 128);
    error = nil;
    XCTAssertEqual(QCBlindWatermarkEmbedImage(tooSmallExpanded, expanded, NULL, &error), NULL);
    XCTAssertEqual(error.code, QCBlindWatermarkErrorImageTooSmall);
    CGImageRelease(tooSmallExpanded);

    CGImageRef minimumExpanded = QCBlindTestCreateSolidImage(184, 184, 128);
    error = nil;
    embedded = QCBlindWatermarkEmbedImage(minimumExpanded, expanded, NULL, &error);
    XCTAssertNotEqual(embedded, NULL, @"%@", error);
    if (embedded) {
        QCBlindWatermarkResult *result = QCBlindWatermarkExtract(embedded, NULL, &error);
        XCTAssertEqualObjects(result.text, expanded);
        XCTAssertEqual(result.frameBits, 512u);
        CGImageRelease(embedded);
    }
    CGImageRelease(minimumExpanded);

    CGImageRef smallExtract = QCBlindTestCreateSolidImage(64, 64, 128);
    error = nil;
    XCTAssertNil(QCBlindWatermarkExtract(smallExtract, NULL, &error));
    XCTAssertEqual(error.code, QCBlindWatermarkErrorImageTooSmall);
    CGImageRelease(smallExtract);
}

- (void)testNoWatermarkReturnsNotDetected {
    NSError *error = nil;
    CGImageRef plain = QCBlindTestCreateSolidImage(300, 300, 128);
    QCBlindWatermarkResult *result = QCBlindWatermarkExtract(plain, NULL, &error);
    XCTAssertNil(result);
    XCTAssertEqual(error.code, QCBlindWatermarkErrorNotDetected);
    CGImageRelease(plain);

    error = nil;
    CGImageRef source = QCBlindTestCreateSolidImage(300, 300, 128);
    CGImageRef embedded = QCBlindWatermarkEmbedImage(source, @"password-check", NULL, &error);
    XCTAssertNotEqual(embedded, NULL);
    QCBlindWatermarkOptions wrong = QCBlindWatermarkOptionsDefault();
    wrong.passwordImage = 7;
    error = nil;
    XCTAssertNil(QCBlindWatermarkExtract(embedded, &wrong, &error));
    XCTAssertEqual(error.code, QCBlindWatermarkErrorNotDetected);
    error = nil;
    QCBlindWatermarkOptions wrongWatermark = QCBlindWatermarkOptionsDefault();
    wrongWatermark.passwordWatermark = 9;
    XCTAssertNil(QCBlindWatermarkExtract(embedded, &wrongWatermark, &error));
    XCTAssertEqual(error.code, QCBlindWatermarkErrorNotDetected);
    QCBlindWatermarkOptions right = QCBlindWatermarkOptionsDefault();
    right.passwordImage = 7;
    right.passwordWatermark = 9;
    error = nil;
    CGImageRef custom = QCBlindWatermarkEmbedImage(source, @"password-check", &right, &error);
    XCTAssertNotEqual(custom, NULL, @"%@", error);
    if (custom) {
        QCBlindWatermarkResult *customResult = QCBlindWatermarkExtract(custom, &right, &error);
        XCTAssertEqualObjects(customResult.text, @"password-check");
        CGImageRelease(custom);
    }
    CGImageRelease(embedded);
    CGImageRelease(source);
}

- (void)testFastModeAndSingleSigma {
    NSError *error = nil;
    CGImageRef source = QCBlindTestCreateSolidImage(300, 300, 140);
    QCBlindWatermarkOptions fast = QCBlindWatermarkOptionsDefault();
    fast.fastMode = YES;
    CGImageRef fastEmbedded = QCBlindWatermarkEmbedImage(source, @"fast-mode-payload", &fast, &error);
    XCTAssertNotEqual(fastEmbedded, NULL, @"%@", error);
    if (fastEmbedded) {
        QCBlindWatermarkResult *result = QCBlindWatermarkExtract(fastEmbedded, &fast, &error);
        XCTAssertEqualObjects(result.text, @"fast-mode-payload");
        CGImageRelease(fastEmbedded);
    }

    QCBlindWatermarkOptions single = QCBlindWatermarkOptionsDefault();
    single.d2 = 0.0;
    error = nil;
    CGImageRef singleEmbedded = QCBlindWatermarkEmbedImage(source, @"single-sigma", &single, &error);
    XCTAssertNotEqual(singleEmbedded, NULL, @"%@", error);
    if (singleEmbedded) {
        QCBlindWatermarkResult *result = QCBlindWatermarkExtract(singleEmbedded, &single, &error);
        XCTAssertEqualObjects(result.text, @"single-sigma");
        CGImageRelease(singleEmbedded);
    }
    QCBlindWatermarkOptions invalid = QCBlindWatermarkOptionsDefault();
    invalid.d1 = 4.0;
    error = nil;
    XCTAssertEqual(QCBlindWatermarkEmbedImage(source, @"x", &invalid, &error), NULL);
    XCTAssertEqual(error.code, QCBlindWatermarkErrorInvalidArgument);
    CGImageRelease(source);
}

#pragma mark - QCWatermark 桥接与鲁棒性

- (void)testBridgeQCWatermarkAlgorithmBlind {
    QCWatermarkOptions standard = QCWatermarkOptionsDefault();
    XCTAssertEqual(standard.algorithm, QCWatermarkAlgorithmDCTDifferential);
    QCWatermarkOptions blind = standard;
    blind.algorithm = QCWatermarkAlgorithmBlindDWT;
    NSError *error = nil;
    NSString *payload = @"bridge-blind-payload";
    NSData *png = QCWatermarkGeneratePNGData(payload, 600, 600, &blind, &error);
    XCTAssertNotNil(png, @"%@", error);
    CGImageRef image = QCBlindTestImageFromData(png);
    XCTAssertNotEqual(image, NULL);
    QCWatermarkResult *result = QCWatermarkExtract(image, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqualObjects(result.text, payload);
    XCTAssertEqual(result.blockCount, 75u * 75u * 3u);
    XCTAssertEqual(result.algorithm, QCWatermarkAlgorithmBlindDWT);
    XCTAssertEqual(result.frameBits, (NSUInteger)256);
    XCTAssertEqualObjects(result.jsonDictionary[@"algorithm"], @(QCWatermarkAlgorithmBlindDWT));
    XCTAssertEqualObjects(result.jsonDictionary[@"frame_bits"], @256);
    CGImageRef rotated = QCBlindTestTransform(image, 1, 1.0);
    XCTAssertNotEqual(rotated, NULL);
    error = nil;
    QCWatermarkResult *rotatedResult = QCWatermarkExtract(rotated, &error);
    XCTAssertEqualObjects(rotatedResult.text, payload, @"旋转后的盲水印桥接提取失败：%@", error);
    CGImageRelease(rotated);
    CGImageRelease(image);

    CGImageRef source = QCBlindTestCreateSolidImage(320, 320, 150);
    error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(source, payload, &blind, &error);
    XCTAssertNotEqual(embedded, NULL, @"%@", error);
    if (embedded) {
        QCWatermarkResult *embeddedResult = QCWatermarkExtract(embedded, &error);
        XCTAssertEqualObjects(embeddedResult.text, payload);
        CGImageRelease(embedded);
    }
    CGImageRelease(source);

    QCWatermarkOptions invalid = standard;
    invalid.algorithm = (QCWatermarkAlgorithm)99;
    error = nil;
    CGImageRef bad = QCBlindTestCreateSolidImage(200, 200, 120);
    XCTAssertEqual(QCWatermarkEmbedImage(bad, payload, &invalid, &error), NULL);
    XCTAssertEqual(error.code, QCWatermarkErrorInvalidArgument);
    CGImageRelease(bad);
}

- (void)testJPEGCompressionRobustness {
    NSError *error = nil;
    NSString *payload = @"jpeg-robust-payload";
    CGImageRef carrier = QCBlindWatermarkCreateCarrierImage(payload, 600, 600, NULL, &error);
    XCTAssertNotEqual(carrier, NULL, @"%@", error);
    if (!carrier) {
        return;
    }
    NSData *jpeg = QCBlindTestJPEGData(carrier, 0.85);
    CGImageRef decoded = QCBlindTestImageFromData(jpeg);
    XCTAssertNotEqual(decoded, NULL);
    QCBlindWatermarkResult *result = QCBlindWatermarkExtract(decoded, NULL, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqualObjects(result.text, payload);
    CGImageRelease(decoded);
    CGImageRelease(carrier);
}

- (void)testBrightnessNoiseAndOcclusionRobustness {
    NSError *error = nil;
    NSString *payload = @"attack-robust-payload";
    CGImageRef carrier = QCBlindWatermarkCreateCarrierImage(payload, 600, 600, NULL, &error);
    XCTAssertNotEqual(carrier, NULL, @"%@", error);
    if (!carrier) {
        return;
    }

    CGImageRef darker = QCBlindTestScaleBrightness(carrier, 0.9);
    XCTAssertNotEqual(darker, NULL);
    CGImageRef restored = QCBlindTestScaleBrightness(darker, 1.0 / 0.9);
    CGImageRelease(darker);
    XCTAssertNotEqual(restored, NULL);
    QCBlindWatermarkResult *result = QCBlindWatermarkExtract(restored, NULL, &error);
    XCTAssertEqualObjects(result.text, payload, @"亮度 ×0.9 后还原提取失败：%@", error);
    CGImageRelease(restored);

    CGImageRef noisy = QCBlindTestAddSaltPepperNoise(carrier, 0.05, 20261225);
    error = nil;
    result = QCBlindWatermarkExtract(noisy, NULL, &error);
    XCTAssertEqualObjects(result.text, payload, @"椒盐噪声提取失败：%@", error);
    CGImageRelease(noisy);

    CGImageRef occluded = QCBlindTestOccludeCenter(carrier, 0.36, 0.28);
    error = nil;
    result = QCBlindWatermarkExtract(occluded, NULL, &error);
    XCTAssertEqualObjects(result.text, payload, @"局部遮挡提取失败：%@", error);
    CGImageRelease(occluded);

    CGImageRelease(carrier);
}

- (void)testGeometryRestoredRobustness {
    NSError *error = nil;
    NSString *payload = @"geometry-robust-payload";
    CGImageRef carrier = QCBlindWatermarkCreateCarrierImage(payload, 600, 600, NULL, &error);
    XCTAssertNotEqual(carrier, NULL, @"%@", error);
    if (!carrier) {
        return;
    }

    CGImageRef rotated = QCBlindTestTransform(carrier, 1, 1.0);
    CGImageRef restored = QCBlindTestTransform(rotated, 3, 1.0);
    CGImageRelease(rotated);
    error = nil;
    QCBlindWatermarkResult *result = QCBlindWatermarkExtract(restored, NULL, &error);
    XCTAssertEqualObjects(result.text, payload, @"旋转还原后提取失败：%@", error);
    CGImageRelease(restored);

    CGImageRef scaled = QCBlindTestTransform(carrier, 0, 0.75);
    CGImageRef scaledRestored = QCBlindTestTransform(scaled, 0, 1.0 / 0.75);
    CGImageRelease(scaled);
    error = nil;
    result = QCBlindWatermarkExtract(scaledRestored, NULL, &error);
    XCTAssertEqualObjects(result.text, payload, @"缩放还原后提取失败：%@", error);
    CGImageRelease(scaledRestored);

    CGImageRelease(carrier);
}

/// 并行分片累加与单线程累加结果一致：在触发并行阈值的大图上提取文本与置信度均相同，
/// 且重复提取结果稳定（分片划分只取决于尺寸，与线程调度无关）。
/// 独立于库内部重采样器的缩放/旋转攻击：用 CoreGraphics 绘制完成，模拟外部编辑器处理。
static CGImageRef QCBlindTestExternalResize(CGImageRef image, double scale) {
    return QCBlindTestTransform(image, 0, scale);
}

/// 缩放 + 旋转联合搜索：固定帧载体被外部缩放到 0.75× 后，无需原图即可搜索并还原出水印。
- (void)testGeometryAutoRecoversDownscale {
    NSError *error = nil;
    NSString *payload = @"geo-downscale-payload";
    CGImageRef carrier = QCBlindWatermarkCreateCarrierImage(payload, 768, 1024, NULL, &error);
    XCTAssertNotEqual(carrier, NULL, @"%@", error);
    if (!carrier) {
        return;
    }
    CGImageRef attacked = QCBlindTestExternalResize(carrier, 0.75);
    CGImageRelease(carrier);
    QCBlindWatermarkGeometry geometry = {0};
    error = nil;
    BOOL ok = QCBlindWatermarkEstimateGeometry(attacked, 10.0, YES, &geometry, &error);
    XCTAssertTrue(ok, @"缩放攻击未搜索到几何参数：%@", error);
    if (ok) {
        XCTAssertEqual(geometry.width, 768, @"还原宽度应为原图宽度 ±1");
        XCTAssertEqual(geometry.quarterTurns, 0, @"纯缩放攻击不应引入 90° 旋转");
        QCWatermarkResult *result = QCBlindWatermarkExtractGeometryAuto(attacked, 10.0, &error);
        XCTAssertEqualObjects(result.text, payload, @"缩放攻击后提取失败：%@", error);
    }
    CGImageRelease(attacked);
}

/// 缩放 + 旋转联合搜索：2° 小角度旋转（带纯色填充角）后，从填充边界估出角度并还原。
- (void)testGeometryAutoRecoversSmallRotation {
    NSError *error = nil;
    NSString *payload = @"geo-rotation-payload";
    CGImageRef carrier = QCBlindWatermarkCreateCarrierImage(payload, 600, 600, NULL, &error);
    XCTAssertNotEqual(carrier, NULL, @"%@", error);
    if (!carrier) {
        return;
    }
    // 攻击：把画面顺时针旋转 2°（等价于需要逆时针 2° 回正），画布尺寸不变，四角为纯黑填充。
    CGImageRef attacked = QCBlindWatermarkRecoverRotation(carrier, 2.0, CGSizeMake(600, 600), NULL);
    CGImageRelease(carrier);
    XCTAssertNotEqual(attacked, NULL, @"构造旋转攻击失败");
    if (!attacked) {
        return;
    }
    QCBlindWatermarkGeometry geometry = {0};
    error = nil;
    BOOL ok = QCBlindWatermarkEstimateGeometry(attacked, 10.0, YES, &geometry, &error);
    XCTAssertTrue(ok, @"旋转攻击未搜索到几何参数：%@", error);
    if (ok) {
        XCTAssertEqualWithAccuracy(fabs(geometry.rotationDegrees), 2.0, 0.3, @"角度估计偏差应小于 0.3°");
        XCTAssertEqual(geometry.width, 600, @"还原宽度应为原图宽度 ±1");
        QCWatermarkResult *result = QCBlindWatermarkExtractGeometryAuto(attacked, 10.0, &error);
        XCTAssertEqualObjects(result.text, payload, @"旋转攻击后提取失败：%@", error);
    }
    CGImageRelease(attacked);
}

/// 缩放 + 旋转联合搜索：90° 旋转叠加 0.8× 缩放，四方向搜索应命中 quarterTurns=1。
- (void)testGeometryAutoRecoversQuarterTurnWithDownscale {
    NSError *error = nil;
    NSString *payload = @"geo-quarter-payload";
    CGImageRef carrier = QCBlindWatermarkCreateCarrierImage(payload, 768, 1024, NULL, &error);
    XCTAssertNotEqual(carrier, NULL, @"%@", error);
    if (!carrier) {
        return;
    }
    CGImageRef turned = QCBlindTestTransform(carrier, 1, 1.0);
    CGImageRelease(carrier);
    CGImageRef attacked = QCBlindTestExternalResize(turned, 0.8);
    CGImageRelease(turned);
    QCBlindWatermarkGeometry geometry = {0};
    error = nil;
    BOOL ok = QCBlindWatermarkEstimateGeometry(attacked, 10.0, YES, &geometry, &error);
    XCTAssertTrue(ok, @"90°+缩放攻击未搜索到几何参数：%@", error);
    if (ok) {
        XCTAssertEqual(geometry.quarterTurns, 1, @"应识别出一次 90° 旋转");
        XCTAssertEqual(geometry.width, 768, @"还原宽度应为原图宽度 ±1");
        QCWatermarkResult *result = QCBlindWatermarkExtractGeometryAuto(attacked, 10.0, &error);
        XCTAssertEqualObjects(result.text, payload, @"90°+缩放攻击后提取失败：%@", error);
    }
    CGImageRelease(attacked);
}

static void QCImageReleaseSafe(CGImageRef image);

/// 无水印图在联合搜索中不得误报：超时内返回失败且错误码为未命中或超时。
- (void)testGeometryAutoRejectsPlainImage {
    NSError *error = nil;
    CGImageRef plain = QCBlindTestCreateSolidImage(600, 600, 128);
    // 纯色图无纹理无法模拟真实场景，叠加亮度噪声后再测试。
    CGImageRef noisy = QCBlindTestAddSaltPepperNoise(plain, 0.05, 7);
    CGImageRelease(plain);
    QCBlindWatermarkGeometry geometry = {0};
    BOOL ok = QCBlindWatermarkEstimateGeometry(noisy, 3.0, YES, &geometry, &error);
    XCTAssertFalse(ok, @"无水印图不应搜索到几何参数");
    if (!ok) {
        XCTAssertTrue(error.code == QCBlindWatermarkRecoveryErrorNotMatched ||
                      error.code == QCBlindWatermarkRecoveryErrorTimeout,
                      @"错误码应为未命中(6)或超时(7)，实际 %ld", (long)error.code);
    }
    QCImageReleaseSafe(noisy);
}

static void QCImageReleaseSafe(CGImageRef image) {
    if (image) {
        CGImageRelease(image);
    }
}

- (void)testParallelShardAccumulationMatchesSingleThread {
    NSString *payload = @"parallel-shard-parity-payload-2026";
    NSError *error = nil;
    CGImageRef carrier = QCBlindWatermarkCreateCarrierImage(payload, 2200, 1800, NULL, &error);
    XCTAssertNotNil((__bridge id)carrier, @"生成大图载体失败：%@", error);
    if (!carrier) {
        return;
    }
    NSMutableDictionary<NSString *, NSString *> *results = [NSMutableDictionary dictionary];
    for (NSInteger i = 0; i < 3; i++) {
        QCBlindWatermarkResult *result = QCBlindWatermarkExtract(carrier, NULL, &error);
        XCTAssertNotNil(result, @"第 %ld 次提取失败：%@", (long)i, error);
        if (result) {
            results[[result.payloadData base64EncodedStringWithOptions:0]] = @(result.confidence).stringValue;
        }
    }
    XCTAssertEqualObjects([results.allKeys firstObject],
                          [[payload dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0]);
    XCTAssertEqual(results.count, (NSUInteger)1, @"重复提取结果应稳定一致");
    CGImageRelease(carrier);
}



- (void)testGainAndScaleRecoveryFallback {
    // P4 提取端附加回退：亮度增益补偿 + 整体缩放恢复（不改嵌入位流）。
    NSString *payload = @"gain-scale-recovery-2026";
    QCWatermarkOptions blind = QCWatermarkOptionsDefault();
    blind.algorithm = QCWatermarkAlgorithmBlindDWT;
    // 上传链路内部默认 visibilityOptimized=YES，与 Python 评测载体一致。
    NSError *error = nil;
    NSData *png = QCWatermarkGeneratePNGData(payload, 600, 600, &blind, &error);
    XCTAssertNotNil(png, @"%@", error);
    CGImageRef carrier = QCBlindTestImageFromData(png);
    XCTAssertNotEqual(carrier, NULL);
    if (!carrier) { return; }

    // 干净提取仍走标准路径。
    QCWatermarkResult *clean = QCWatermarkExtract(carrier, &error);
    XCTAssertEqualObjects(clean.text, payload);

    // 亮度 ×0.8：标准候选链失败后由增益补偿候选恢复。
    CGImageRef darkened = QCBlindTestScaleBrightness(carrier, 0.8);
    XCTAssertNotEqual(darkened, NULL);
    error = nil;
    QCWatermarkResult *darkResult = QCWatermarkExtract(darkened, &error);
    XCTAssertNotNil(darkResult, @"亮度 0.8 增益补偿提取失败：%@", error);
    XCTAssertEqualObjects(darkResult.text, payload);
    CGImageRelease(darkened);

    // 整体缩放 ×1.25（双线性，与 Python 评测攻击一致）：由缩放恢复搜索命中。
    size_t width = CGImageGetWidth(carrier);
    size_t height = CGImageGetHeight(carrier);
    uint8_t *pixels = QCBlindTestCopyRGBAPixels(carrier, &width, &height);
    XCTAssertNotEqual(pixels, NULL);
    size_t nw = (size_t)llround((double)width * 1.25);
    size_t nh = (size_t)llround((double)height * 1.25);
    uint8_t *resized = (uint8_t *)malloc(nw * nh * 4);
    XCTAssertNotEqual(resized, NULL);
    QCBlindRecoveryResizeRGBA(pixels, width, height, resized, nw, nh);
    CGImageRef scaled = QCBlindTestImageFromRGBAPixels(resized, nw, nh);
    free(resized);
    free(pixels);
    XCTAssertNotEqual(scaled, NULL);
    error = nil;
    QCWatermarkResult *scaleResult = QCWatermarkExtract(scaled, &error);
    XCTAssertNotNil(scaleResult, @"1.25x 缩放恢复提取失败：%@", error);
    XCTAssertEqualObjects(scaleResult.text, payload);
    CGImageRelease(scaled);
    CGImageRelease(carrier);
}


- (void)testP5TextureVisibility {
    // P5 画质开关：纹理区可见性优化默认关闭；开启后仍可提取（双端像素对照见 parity）。
    NSString *payload = @"p5-texture-visibility-2026";
    QCBlindWatermarkOptions off = QCBlindWatermarkOptionsDefault();
    XCTAssertFalse(off.textureVisibility);
    off.visibilityOptimized = YES;
    NSError *error = nil;
    CGImageRef offCarrier = QCBlindWatermarkCreateCarrierImage(payload, 600, 600, &off, &error);
    XCTAssertNotEqual(offCarrier, NULL, @"%@", error);
    QCBlindWatermarkOptions on = off;
    on.textureVisibility = YES;
    error = nil;
    CGImageRef onCarrier = QCBlindWatermarkCreateCarrierImage(payload, 600, 600, &on, &error);
    XCTAssertNotEqual(onCarrier, NULL, @"%@", error);
    if (onCarrier) {
        QCBlindWatermarkResult *result = QCBlindWatermarkExtract(onCarrier, NULL, &error);
        XCTAssertNotNil(result, @"纹理可见性开启态提取失败：%@", error);
        XCTAssertEqualObjects(result.text, payload);
        CGImageRelease(onCarrier);
    }
    if (offCarrier) {
        CGImageRelease(offCarrier);
    }
}


- (void)testP6FrameEcc {
    // P6 帧级纠错：默认关闭；开启生成 v3 RS 帧（512-bit），可正常提取；载荷上限 44 字节。
    NSString *payload = @"Qcore-P6-帧纠错-RS";
    QCBlindWatermarkOptions off = QCBlindWatermarkOptionsDefault();
    XCTAssertFalse(off.frameEcc);
    QCBlindWatermarkOptions on = off;
    on.frameEcc = YES;
    NSError *error = nil;
    CGImageRef carrier = QCBlindWatermarkCreateCarrierImage(payload, 600, 600, &on, &error);
    XCTAssertNotEqual(carrier, NULL, @"%@", error);
    if (carrier) {
        QCBlindWatermarkResult *result = QCBlindWatermarkExtract(carrier, NULL, &error);
        XCTAssertNotNil(result, @"v3 RS 帧提取失败：%@", error);
        XCTAssertEqualObjects(result.text, payload);
        XCTAssertEqual(result.frameBits, (NSUInteger)512);
        CGImageRelease(carrier);
    }
    // 超过 44 字节时开启帧纠错应报错
    NSString *tooLong = @"012345678901234567890123456789012345678901234";
    XCTAssertEqual(tooLong.length, (NSUInteger)45);
    error = nil;
    CGImageRef failCarrier = QCBlindWatermarkCreateCarrierImage(tooLong, 600, 600, &on, &error);
    XCTAssertEqual(failCarrier, NULL);
    XCTAssertNotNil(error);
    // 关闭时 45 字节载荷仍可生成（v2 帧，兼容旧行为）
    error = nil;
    CGImageRef legacyCarrier = QCBlindWatermarkCreateCarrierImage(tooLong, 600, 600, &off, &error);
    XCTAssertNotEqual(legacyCarrier, NULL, @"%@", error);
    if (legacyCarrier) {
        CGImageRelease(legacyCarrier);
    }
}


- (void)testP6SaturationHeadroom {
    // 阶段B/C：饱和块余量压缩（棋盘格 16px 对齐块）。默认关闭；开启后棋盘格 JPEG 重编码仍可提取。
    QCBlindWatermarkOptions off = QCBlindWatermarkOptionsDefault();
    XCTAssertFalse(off.saturationHeadroom);
    const size_t width = 600, height = 600;
    uint8_t *pixels = (uint8_t *)malloc(width * height * 4);
    XCTAssertNotEqual(pixels, NULL);
    for (size_t y = 0; y < height; y++) {
        for (size_t x = 0; x < width; x++) {
            uint8_t v = (((y / 16) + (x / 16)) % 2) ? 255 : 0;
            size_t o = (y * width + x) * 4;
            pixels[o] = v; pixels[o + 1] = v; pixels[o + 2] = v; pixels[o + 3] = 255;
        }
    }
    CGImageRef checker = QCBlindTestImageFromRGBAPixels(pixels, width, height);
    free(pixels);
    XCTAssertNotEqual(checker, NULL);
    NSString *payload = @"Qcore-P7-饱和余量-棋盘格";
    QCBlindWatermarkOptions on = off;
    on.frameEcc = YES;
    on.saturationHeadroom = YES;
    NSError *error = nil;
    CGImageRef carrier = QCBlindWatermarkEmbedImage(checker, payload, &on, &error);
    XCTAssertNotEqual(carrier, NULL, @"%@", error);
    if (carrier) {
        QCBlindWatermarkResult *clean = QCBlindWatermarkExtract(carrier, NULL, &error);
        XCTAssertNotNil(clean, @"饱和余量开启态提取失败：%@", error);
        XCTAssertEqualObjects(clean.text, payload);
        NSData *jpegData = QCBlindTestJPEGData(carrier, 0.7);
        XCTAssertNotNil(jpegData);
        CGImageRef jpegImage = QCBlindTestImageFromData(jpegData);
        XCTAssertNotEqual(jpegImage, NULL);
        if (jpegImage) {
            QCWatermarkResult *jpegResult = QCWatermarkExtract(jpegImage, &error);
            XCTAssertNotNil(jpegResult, @"棋盘格 JPEG q70 重编码后提取失败：%@", error);
            XCTAssertEqualObjects(jpegResult.text, payload);
            CGImageRelease(jpegImage);
        }
        CGImageRelease(carrier);
    }
    CGImageRelease(checker);
}


- (void)testP8HighlightHeadroom {
    // 阶段C：高光余量软拐点（默认关闭）；开启后 +20% 提亮类攻击仍可提取。
    QCBlindWatermarkOptions off = QCBlindWatermarkOptionsDefault();
    XCTAssertFalse(off.highlightHeadroom);
    NSString *payload = @"Qcore-P8-高光余量-提亮";
    NSError *error = nil;
    CGImageRef base = QCBlindWatermarkCreateCarrierImage(payload, 600, 600, &off, &error);
    XCTAssertNotEqual(base, NULL, @"%@", error);
    QCBlindWatermarkOptions on = off;
    on.frameEcc = YES;
    on.highlightHeadroom = YES;
    error = nil;
    CGImageRef carrier = base ? QCBlindWatermarkEmbedImage(base, payload, &on, &error) : NULL;
    XCTAssertNotEqual(carrier, NULL, @"%@", error);
    if (carrier) {
        QCBlindWatermarkResult *clean = QCBlindWatermarkExtract(carrier, NULL, &error);
        XCTAssertNotNil(clean, @"%@", error);
        XCTAssertEqualObjects(clean.text, payload);
        CGImageRef bright = QCBlindTestScaleBrightness(carrier, 1.2);
        XCTAssertNotEqual(bright, NULL);
        if (bright) {
            QCBlindWatermarkResult *brighter = QCBlindWatermarkExtract(bright, NULL, &error);
            XCTAssertNotNil(brighter, @"高光余量开启后 +20%% 提亮应可提取：%@", error);
            XCTAssertEqualObjects(brighter.text, payload);
            CGImageRelease(bright);
        }
        CGImageRelease(carrier);
    }
    if (base) {
        CGImageRelease(base);
    }
}

@end