//
//  QCWatermarkTests.m
//  QCoreTests
//
//  隐藏式数字水印模块测试：生成、PNG/JPEG 提取、已有图片嵌入、文件写出与错误语义。
//

#import <XCTest/XCTest.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <string.h>
#import "QCWatermark.h"
#import "QCBlindWatermark.h"

/// 校验 PNG 文件头。
/// @param data PNG 数据。
/// @return 是 PNG 返回 YES。
static BOOL QCWatermarkTestIsPNG(NSData *data) {
    static const uint8_t signature[8] = {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A};
    if (data.length < sizeof(signature)) {
        return NO;
    }
    return memcmp(data.bytes, signature, sizeof(signature)) == 0;
}

/// 将图片编码为 JPEG 数据。
/// @param image 输入图片。
/// @param quality 压缩质量。
/// @return 返回 JPEG 数据。
static NSData *QCWatermarkTestJPEGData(CGImageRef image, CGFloat quality) {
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

/// 将图片编码为 HEIC 数据（模拟相册/系统保存后的有损重编码）。
/// @param image 输入图片。
/// @param quality 压缩质量。
/// @return 返回 HEIC 数据；编码失败返回 nil。
static NSData *QCWatermarkTestHEICData(CGImageRef image, CGFloat quality) {
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,
                                                                         CFSTR("public.heic"), 1, NULL);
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
/// @param data 图片数据。
/// @return 返回新图像；调用方释放。
static CGImageRef QCWatermarkTestImageFromData(NSData *data) {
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

/// 创建指定颜色的纯色测试图。
/// @param width 宽度。
/// @param height 高度。
/// @param gray 灰度值。
/// @return 返回新图像；调用方释放。
static CGImageRef QCWatermarkTestCreateSolidImage(int width, int height, uint8_t gray) {
    uint8_t *pixels = (uint8_t *)malloc((size_t)width * (size_t)height);
    if (!pixels) {
        return NULL;
    }
    memset(pixels, gray, (size_t)width * (size_t)height);
    NSData *data = [NSData dataWithBytes:pixels length:(NSUInteger)width * (NSUInteger)height];
    free(pixels);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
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

/// 对图像执行 90° 倍数旋转与等比缩放，用于验证水印鲁棒回退。
/// @param image 输入图像。
/// @param quarterTurns 顺时针 90° 旋转次数（0..3）。
/// @param scale 缩放比例。
/// @return 返回新图像；调用方释放。
static CGImageRef QCWatermarkTestTransform(CGImageRef image, int quarterTurns, double scale) {
    if (!image) {
        return NULL;
    }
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
                                                 ((CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big));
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

@interface QCWatermarkTests : XCTestCase
@end

@implementation QCWatermarkTests

#pragma mark - 配置与结果模型

- (void)testDefaultOptionsAndLimits {
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    XCTAssertEqualWithAccuracy(options.strength, 24.0, 1e-9);
    XCTAssertEqual(QCWatermarkMaxPayloadBytes, 58);
    XCTAssertEqual(QCWatermarkLegacyMaxPayloadBytes, 26);
    XCTAssertEqual(QCWatermarkDefaultCarrierSize, 600);
    XCTAssertEqualObjects(QCWatermarkErrorDomain, @"com.qcore.watermark.error");
}

- (void)testResultJsonDictionary {
    NSError *error = nil;
    NSData *pngData = QCWatermarkGeneratePNGData(@"watermark-2026", 0, 0, NULL, &error);
    XCTAssertNotNil(pngData, @"%@", error);
    CGImageRef image = QCWatermarkTestImageFromData(pngData);
    XCTAssertTrue(image != NULL);
    QCWatermarkResult *result = QCWatermarkExtract(image, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertTrue(result.valid);
    XCTAssertGreaterThan(result.confidence, 0.95);
    XCTAssertGreaterThanOrEqual(result.blockCount, (NSUInteger)5625);
    NSDictionary<NSString *, id> *json = [result jsonDictionary];
    XCTAssertEqualObjects(json[@"text"], @"watermark-2026");
    XCTAssertEqualObjects(json[@"valid"], @YES);
    XCTAssertNotNil(json[@"confidence"]);
    XCTAssertNotNil(json[@"block_count"]);
    XCTAssertEqual(result.algorithm, QCWatermarkAlgorithmDCTDifferential);
    XCTAssertEqual(result.frameBits, (NSUInteger)256);
    XCTAssertEqualObjects(json[@"algorithm"], @(QCWatermarkAlgorithmDCTDifferential));
    XCTAssertEqualObjects(json[@"frame_bits"], @256);
    CGImageRelease(image);
}

#pragma mark - 生成与提取

- (void)testCarrierImageChinesePayload {
    NSError *error = nil;
    NSString *payload = @"桥管巡检-2026";
    NSData *pngData = QCWatermarkGeneratePNGData(payload, 0, 0, NULL, &error);
    XCTAssertNotNil(pngData, @"%@", error);
    XCTAssertTrue(QCWatermarkTestIsPNG(pngData));
    CGImageRef image = QCWatermarkTestImageFromData(pngData);
    XCTAssertEqual(CGImageGetWidth(image), (size_t)600);
    XCTAssertEqual(CGImageGetHeight(image), (size_t)600);
    QCWatermarkResult *result = QCWatermarkExtract(image, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqualObjects(result.text, payload);
    CGImageRelease(image);
}

- (void)testExpandedPayloadMaxLength {
    NSString *payload = @"1234567890123456789012345678901234567890123456789012345678"; // 58 UTF-8 字节
    XCTAssertEqual([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding], (NSUInteger)58);
    NSError *error = nil;
    NSData *pngData = QCWatermarkGeneratePNGData(payload, 0, 0, NULL, &error);
    XCTAssertNotNil(pngData, @"%@", error);
    CGImageRef image = QCWatermarkTestImageFromData(pngData);
    XCTAssertTrue(image != NULL);
    QCWatermarkResult *result = QCWatermarkExtract(image, &error);
    XCTAssertNotNil(result, @"扩容载荷提取失败：%@", error);
    XCTAssertEqualObjects(result.text, payload);
    XCTAssertEqual(result.algorithm, QCWatermarkAlgorithmDCTDifferential);
    XCTAssertEqual(result.frameBits, (NSUInteger)512);
    CGImageRelease(image);
}

- (void)testExpandedPayloadChineseAndJPEGRoundTrip {
    NSString *payload = @"桥管巡检记录-2026年12月-上海浦东新区"; // 约 45 字节，走 512-bit 扩容帧
    XCTAssertGreaterThan([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding], (NSUInteger)26);
    NSError *error = nil;
    NSData *pngData = QCWatermarkGeneratePNGData(payload, 0, 0, NULL, &error);
    XCTAssertNotNil(pngData, @"%@", error);
    CGImageRef image = QCWatermarkTestImageFromData(pngData);
    XCTAssertTrue(image != NULL);
    NSData *jpegData = QCWatermarkTestJPEGData(image, 0.8);
    CGImageRelease(image);
    XCTAssertNotNil(jpegData);
    CGImageRef jpegImage = QCWatermarkTestImageFromData(jpegData);
    XCTAssertTrue(jpegImage != NULL);
    QCWatermarkResult *result = QCWatermarkExtract(jpegImage, &error);
    XCTAssertNotNil(result, @"扩容载荷 JPEG 提取失败：%@", error);
    XCTAssertEqualObjects(result.text, payload);
    CGImageRelease(jpegImage);
}

- (void)testExpandedPayloadRotationAndScaleFallback {
    NSString *payload = @"桥管巡检记录-2026年12月-上海浦东新区";
    NSError *error = nil;
    NSData *pngData = QCWatermarkGeneratePNGData(payload, 0, 0, NULL, &error);
    XCTAssertNotNil(pngData, @"%@", error);
    CGImageRef base = QCWatermarkTestImageFromData(pngData);
    XCTAssertTrue(base != NULL);
    CGImageRef rotated = QCWatermarkTestTransform(base, 1, 1.0);
    XCTAssertTrue(rotated != NULL);
    QCWatermarkResult *rotatedResult = QCWatermarkExtract(rotated, &error);
    XCTAssertNotNil(rotatedResult, @"扩容载荷 90° 旋转提取失败：%@", error);
    XCTAssertEqualObjects(rotatedResult.text, payload);
    CGImageRelease(rotated);
    CGImageRef scaled = QCWatermarkTestTransform(base, 0, 0.75);
    XCTAssertTrue(scaled != NULL);
    error = nil;
    QCWatermarkResult *scaledResult = QCWatermarkExtract(scaled, &error);
    XCTAssertNotNil(scaledResult, @"扩容载荷 0.75x 缩放提取失败：%@", error);
    XCTAssertEqualObjects(scaledResult.text, payload);
    CGImageRelease(scaled);
    CGImageRelease(base);
}

- (void)testExpandedPayloadRequiresEnoughBlocks {
    NSString *payload = @"expanded-payload-needs-512-blocks-123456"; // 42 字节，走 512-bit 帧
    XCTAssertGreaterThan([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding], (NSUInteger)26);
    NSError *error = nil;
    // 200×160 仅 500 个 8×8 分块，容纳不了 512-bit 扩容帧。
    XCTAssertNil(QCWatermarkGeneratePNGData(payload, 200, 160, NULL, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorImageTooSmall);
    error = nil;
    // 192×192 共 576 个分块，刚好满足扩容帧要求。
    NSData *pngData = QCWatermarkGeneratePNGData(payload, 192, 192, NULL, &error);
    XCTAssertNotNil(pngData, @"%@", error);
    CGImageRef image = QCWatermarkTestImageFromData(pngData);
    XCTAssertTrue(image != NULL);
    QCWatermarkResult *result = QCWatermarkExtract(image, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqualObjects(result.text, payload);
    CGImageRelease(image);
}

- (void)testJPEGCompressionRoundTrip {
    NSError *error = nil;
    NSString *payload = @"bridge-check-2026";
    NSData *pngData = QCWatermarkGeneratePNGData(payload, 0, 0, NULL, &error);
    CGImageRef image = QCWatermarkTestImageFromData(pngData);
    XCTAssertTrue(image != NULL);
    NSData *jpegData = QCWatermarkTestJPEGData(image, 0.8);
    CGImageRelease(image);
    XCTAssertNotNil(jpegData);
    CGImageRef jpegImage = QCWatermarkTestImageFromData(jpegData);
    XCTAssertTrue(jpegImage != NULL);
    QCWatermarkResult *result = QCWatermarkExtract(jpegImage, &error);
    XCTAssertNotNil(result, @"JPEG 提取失败：%@", error);
    XCTAssertEqualObjects(result.text, payload);
    CGImageRelease(jpegImage);
}

- (void)testEmbedIntoExistingImage {
    CGImageRef source = QCWatermarkTestCreateSolidImage(200, 160, 210);
    XCTAssertTrue(source != NULL);
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(source, @"EMBED-EXISTING", NULL, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    XCTAssertEqual(CGImageGetWidth(embedded), (size_t)200);
    XCTAssertEqual(CGImageGetHeight(embedded), (size_t)160);
    QCWatermarkResult *result = QCWatermarkExtract(embedded, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqualObjects(result.text, @"EMBED-EXISTING");
    CGImageRelease(embedded);
    CGImageRelease(source);
}

- (void)testWritePNGToFile {
    NSError *error = nil;
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"qcore_watermark_test.png"];
    XCTAssertTrue(QCWatermarkWritePNGDataToFile(@"FILE-WATERMARK", path, 0, 0, NULL, &error), @"%@", error);
    NSData *data = [NSData dataWithContentsOfFile:path];
    XCTAssertTrue(QCWatermarkTestIsPNG(data));
    CGImageRef image = QCWatermarkTestImageFromData(data);
    QCWatermarkResult *result = QCWatermarkExtract(image, &error);
    XCTAssertEqualObjects(result.text, @"FILE-WATERMARK");
    CGImageRelease(image);
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

- (void)testDefaultPagePayloadRoundTripBothAlgorithms {
    NSString *payload = @"QcoreScanKit-2026";
    XCTAssertEqual([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding], (NSUInteger)17);
    for (NSNumber *algorithmValue in @[@(QCWatermarkAlgorithmDCTDifferential), @(QCWatermarkAlgorithmBlindDWT)]) {
        QCWatermarkOptions options = QCWatermarkOptionsDefault();
        options.algorithm = (QCWatermarkAlgorithm)algorithmValue.integerValue;
        NSError *error = nil;
        NSData *png = QCWatermarkGeneratePNGData(payload, 0, 0, &options, &error);
        XCTAssertNotNil(png, @"payload=%@ algorithm=%@ error=%@", payload, algorithmValue, error);
        CGImageRef image = QCWatermarkTestImageFromData(png);
        XCTAssertTrue(image != NULL);
        QCWatermarkResult *result = QCWatermarkExtract(image, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqualObjects(result.text, payload);
        XCTAssertEqual(result.algorithm, (QCWatermarkAlgorithm)algorithmValue.integerValue);
        XCTAssertEqual(result.frameBits, (NSUInteger)256);
        CGImageRelease(image);
    }
}

- (void)testBlindEmbedIntoExistingImage {
    NSString *payload = @"QcoreScanKit-2026";
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    CGImageRef source = QCWatermarkTestCreateSolidImage(600, 600, 200);
    XCTAssertTrue(source != NULL);
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(source, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        XCTAssertEqual(CGImageGetWidth(embedded), (size_t)600);
        XCTAssertEqual(CGImageGetHeight(embedded), (size_t)600);
        QCWatermarkResult *result = QCWatermarkExtract(embedded, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqualObjects(result.text, payload);
        XCTAssertEqual(result.algorithm, QCWatermarkAlgorithmBlindDWT);
        XCTAssertFalse(result.extended);
        CGImageRelease(embedded);
    }
    CGImageRelease(source);
}

- (void)testExtendedBlindEmbedIntoExistingImage {
    NSString *payload = [@"" stringByPaddingToLength:300 withString:@"C" startingAtIndex:0];
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    CGImageRef solid = QCWatermarkTestCreateSolidImage(600, 600, 140);
    XCTAssertTrue(solid != NULL);
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(solid, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        QCWatermarkResult *result = QCWatermarkExtract(embedded, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqualObjects(result.text, payload);
        XCTAssertTrue(result.extended);
        XCTAssertEqual(result.algorithm, QCWatermarkAlgorithmBlindDWT);
        CGImageRelease(embedded);
    }
    CGImageRelease(solid);
}

- (void)testExtendedBlindPayloadCapacityAndRoundTrip {
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(0, 0), (NSUInteger)600);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(600, 600), (NSUInteger)600);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(1080, 1920), (NSUInteger)3530);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(2000, 2000), (NSUInteger)6813);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(64, 64), (NSUInteger)0);

    NSMutableString *payload = [NSMutableString string];
    for (int i = 0; i < 18; i++) {
        [payload appendString:@"水印容量扩展测试-2026-"]; // 每个汉字 3 字节，总长度远超 58 字节
    }
    NSUInteger payloadBytes = [payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    XCTAssertGreaterThan(payloadBytes, (NSUInteger)58);
    XCTAssertLessThanOrEqual(payloadBytes, (NSUInteger)600);

    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    NSError *error = nil;
    NSData *png = QCWatermarkGeneratePNGData(payload, 0, 0, &options, &error);
    XCTAssertNotNil(png, @"%@", error);
    CGImageRef image = QCWatermarkTestImageFromData(png);
    XCTAssertTrue(image != NULL);
    QCWatermarkResult *result = QCWatermarkExtract(image, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqualObjects(result.text, payload);
    XCTAssertEqual(result.algorithm, QCWatermarkAlgorithmBlindDWT);
    XCTAssertTrue(result.extended);
    XCTAssertEqual(result.frameBits, (7u + payloadBytes) * 8u);
    XCTAssertEqual(result.blockCount, 75u * 75u * 3u);
    XCTAssertEqualObjects(result.jsonDictionary[@"extended"], @YES);

    CGImageRef rotated = QCWatermarkTestTransform(image, 1, 1.0);
    XCTAssertTrue(rotated != NULL);
    error = nil;
    QCWatermarkResult *rotatedResult = QCWatermarkExtract(rotated, &error);
    XCTAssertNotNil(rotatedResult, @"%@", error);
    XCTAssertEqualObjects(rotatedResult.text, payload);
    XCTAssertTrue(rotatedResult.extended);
    CGImageRelease(rotated);

    NSData *jpegData = QCWatermarkTestJPEGData(image, 0.85);
    XCTAssertNotNil(jpegData);
    CGImageRef jpegImage = QCWatermarkTestImageFromData(jpegData);
    XCTAssertTrue(jpegImage != NULL);
    error = nil;
    QCWatermarkResult *jpegResult = QCWatermarkExtract(jpegImage, &error);
    XCTAssertNotNil(jpegResult, @"JPEG 扩展提取失败：%@", error);
    XCTAssertEqualObjects(jpegResult.text, payload);
    XCTAssertTrue(jpegResult.extended);
    CGImageRelease(jpegImage);
    CGImageRelease(image);

    NSString *maxPayload = [@"" stringByPaddingToLength:600 withString:@"A" startingAtIndex:0];
    error = nil;
    NSData *maxPNG = QCWatermarkGeneratePNGData(maxPayload, 0, 0, &options, &error);
    XCTAssertNotNil(maxPNG, @"%@", error);
    CGImageRef maxImage = QCWatermarkTestImageFromData(maxPNG);
    XCTAssertTrue(maxImage != NULL);
    QCWatermarkResult *maxResult = QCWatermarkExtract(maxImage, &error);
    XCTAssertNotNil(maxResult, @"%@", error);
    XCTAssertEqualObjects(maxResult.text, maxPayload);
    XCTAssertTrue(maxResult.extended);
    CGImageRelease(maxImage);

    NSString *tooLong = [@"" stringByPaddingToLength:601 withString:@"B" startingAtIndex:0];
    error = nil;
    XCTAssertNil(QCWatermarkGeneratePNGData(tooLong, 0, 0, &options, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorInvalidPayload);
    XCTAssertTrue([error.localizedDescription containsString:@"601"]);
    XCTAssertTrue([error.localizedDescription containsString:@"600"]);

    QCWatermarkOptions dct = QCWatermarkOptionsDefault();
    error = nil;
    XCTAssertNil(QCWatermarkGeneratePNGData(tooLong, 0, 0, &dct, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorInvalidPayload);
    XCTAssertTrue([error.localizedDescription containsString:@"标准 DCT 最多 58 字节"]);
}

- (void)testExtendedBlindWideImageOver4096RoundTrip {
    // 扩展模式与盲水印攻击/恢复模块保持一致：单边最大 16384、总像素不超过 200,000,000（2 亿像素）。
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(5000, 400), (NSUInteger)3387);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(8000, 6000), (NSUInteger)65535);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(8064, 6048), (NSUInteger)65535);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(8192, 7812), (NSUInteger)65535);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(12000, 9000), (NSUInteger)65535);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(16384, 12207), (NSUInteger)65535);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(16384, 12208), (NSUInteger)0);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(16385, 100), (NSUInteger)0);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(100, 16385), (NSUInteger)0);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(9000, 9000), (NSUInteger)65535);

    // 宽 4200 超过旧 4096 上限，验证扩展嵌入与提取链路实际可用。
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(4200, 100), (NSUInteger)652);
    NSString *payload = [@"" stringByPaddingToLength:120 withString:@"Wide-2026-" startingAtIndex:0];
    CGImageRef source = QCWatermarkTestCreateSolidImage(4200, 100, 140);
    XCTAssertTrue(source != NULL);
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(source, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        XCTAssertEqual(CGImageGetWidth(embedded), (size_t)4200);
        XCTAssertEqual(CGImageGetHeight(embedded), (size_t)100);
        error = nil;
        QCWatermarkResult *result = QCWatermarkExtract(embedded, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqualObjects(result.text, payload);
        XCTAssertEqual(result.algorithm, QCWatermarkAlgorithmBlindDWT);
        XCTAssertTrue(result.extended);
        XCTAssertEqual(result.blockCount, 525u * 12u * 3u);
        CGImageRelease(embedded);
    }
    CGImageRelease(source);

    // 宽 9000、高 101（奇数高度）超过旧 8192 单边上限，同时覆盖条带读取的奇数/尾部边界。
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(9000, 101), (NSUInteger)1456);
    CGImageRef wideSource = QCWatermarkTestCreateSolidImage(9000, 101, 150);
    XCTAssertTrue(wideSource != NULL);
    error = nil;
    CGImageRef wideEmbedded = QCWatermarkEmbedImage(wideSource, payload, &options, &error);
    XCTAssertTrue(wideEmbedded != NULL, @"%@", error);
    if (wideEmbedded) {
        XCTAssertEqual(CGImageGetWidth(wideEmbedded), (size_t)9000);
        XCTAssertEqual(CGImageGetHeight(wideEmbedded), (size_t)101);
        error = nil;
        QCWatermarkResult *wideResult = QCWatermarkExtract(wideEmbedded, &error);
        XCTAssertNotNil(wideResult, @"%@", error);
        XCTAssertEqualObjects(wideResult.text, payload);
        XCTAssertEqual(wideResult.algorithm, QCWatermarkAlgorithmBlindDWT);
        XCTAssertTrue(wideResult.extended);
        XCTAssertEqual(wideResult.blockCount, 1125u * 12u * 3u);
        CGImageRelease(wideEmbedded);
    }
    // 固定帧（512-bit 抗攻击盲水印）同样支持超过旧 8192 单边上限的图片。
    QCBlindWatermarkOptions blindOptions = QCBlindWatermarkOptionsDefault();
    error = nil;
    CGImageRef fixedEmbedded = QCBlindWatermarkEmbedImage(wideSource, @"wide-fixed-2026", &blindOptions, &error);
    XCTAssertTrue(fixedEmbedded != NULL, @"%@", error);
    if (fixedEmbedded) {
        error = nil;
        QCBlindWatermarkResult *fixedResult = QCBlindWatermarkExtract(fixedEmbedded, &blindOptions, &error);
        XCTAssertNotNil(fixedResult, @"%@", error);
        XCTAssertEqualObjects(fixedResult.text, @"wide-fixed-2026");
        CGImageRelease(fixedEmbedded);
    }
    CGImageRelease(wideSource);
}

- (void)testExtendedBlindLargeCapacityOver65535RoundTrip {
    // 7000×6000（4200 万像素）的单通道分块数超过 524,280，扩展帧字节数超过旧解析器的 65535 上限；
    // 验证大容量载体可正常嵌入与提取，且载荷长度受 16 位长度字段限制最多 65535 字节。
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(6000, 6000), (NSUInteger)61473);
    XCTAssertEqual(QCWatermarkExtendedMaxPayloadBytes(7000, 6000), (NSUInteger)65535);

    CGImageRef source = QCWatermarkTestCreateSolidImage(7000, 6000, 150);
    XCTAssertTrue(source != NULL);
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    NSError *error = nil;

    NSString *tooLong = [@"" stringByPaddingToLength:65536 withString:@"A" startingAtIndex:0];
    CGImageRef rejected = QCWatermarkEmbedImage(source, tooLong, &options, &error);
    XCTAssertTrue(rejected == NULL, @"超过 65535 字节的载荷应被拒绝");
    XCTAssertNotNil(error);

    NSString *payload = [@"" stringByPaddingToLength:65535 withString:@"A" startingAtIndex:0];
    error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(source, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        XCTAssertEqual(CGImageGetWidth(embedded), (size_t)7000);
        XCTAssertEqual(CGImageGetHeight(embedded), (size_t)6000);
        error = nil;
        QCWatermarkResult *result = QCWatermarkExtract(embedded, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqual(result.text.length, payload.length);
        XCTAssertTrue([result.text isEqualToString:payload]);
        XCTAssertTrue(result.extended);
        XCTAssertEqual(result.algorithm, QCWatermarkAlgorithmBlindDWT);
        CGImageRelease(embedded);
    }
    CGImageRelease(source);
}

- (void)testBlindFixedLargeRotatedExtraction {
    // 超过约 420 万像素的固定帧盲水印图旋转 90° 后仍应通过四方向旋转回退提取（保持既有 64MP 内能力）。
    CGImageRef source = QCWatermarkTestCreateSolidImage(2500, 2000, 140);
    XCTAssertTrue(source != NULL);
    QCBlindWatermarkOptions blindOptions = QCBlindWatermarkOptionsDefault();
    NSString *payload = @"rot-large-2026";
    NSError *error = nil;
    CGImageRef embedded = QCBlindWatermarkEmbedImage(source, payload, &blindOptions, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        CGImageRef rotated = QCWatermarkTestTransform(embedded, 1, 1.0);
        XCTAssertTrue(rotated != NULL);
        error = nil;
        QCWatermarkResult *result = QCWatermarkExtract(rotated, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqualObjects(result.text, payload);
        XCTAssertEqual(result.algorithm, QCWatermarkAlgorithmBlindDWT);
        XCTAssertFalse(result.extended);
        CGImageRelease(rotated);
        CGImageRelease(embedded);
    }
    CGImageRelease(source);
}

- (void)testStandardDCTLargeBandedExtract {
    // 超过 1600 万像素时应通过逐条带标准 DCT 原尺寸对齐提取，避免整图 RGBA 缓冲区且不丢失标准 DCT 能力。
    CGImageRef source = QCWatermarkTestCreateSolidImage(4200, 4000, 130);
    XCTAssertTrue(source != NULL);
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    NSString *payload = @"std-large-2026";
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(source, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        error = nil;
        QCWatermarkResult *result = QCWatermarkExtract(embedded, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqualObjects(result.text, payload);
        XCTAssertEqual(result.algorithm, QCWatermarkAlgorithmDCTDifferential);
        XCTAssertFalse(result.extended);
        XCTAssertEqual(result.blockCount, 525u * 500u);
        CGImageRelease(embedded);
    }
    CGImageRelease(source);
}

- (void)testExtendedBlindHEICRoundTrip {
    // 模拟相册选图生成后系统按 HEIC 有损保存：扩展自由水印应通过抗重编码强度 + RS 纠错完整恢复。
    NSString *payload = [@"" stringByPaddingToLength:300 withString:@"QcoreScanKit-HEIC-2026-" startingAtIndex:0];
    payload = [payload substringToIndex:300];
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    NSError *error = nil;
    NSData *png = QCWatermarkGeneratePNGData(payload, 0, 0, &options, &error);
    XCTAssertNotNil(png, @"%@", error);
    CGImageRef image = QCWatermarkTestImageFromData(png);
    XCTAssertTrue(image != NULL);
    NSData *heicData = QCWatermarkTestHEICData(image, 0.85);
    XCTAssertNotNil(heicData);
    CGImageRef heicImage = QCWatermarkTestImageFromData(heicData);
    XCTAssertTrue(heicImage != NULL);
    error = nil;
    QCWatermarkResult *result = QCWatermarkExtract(heicImage, &error);
    XCTAssertNotNil(result, @"HEIC 扩展提取失败：%@", error);
    XCTAssertEqualObjects(result.text, payload);
    XCTAssertTrue(result.extended);
    XCTAssertEqual(result.frameBits, (7u + [payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) * 8u);
    CGImageRelease(heicImage);

    // 载体图嵌入后 HEIC 保存同样可恢复（相册选图生成场景）。
    CGImageRef solid = QCWatermarkTestCreateSolidImage(600, 600, 140);
    XCTAssertTrue(solid != NULL);
    error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(solid, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        NSData *embeddedHEIC = QCWatermarkTestHEICData(embedded, 0.85);
        XCTAssertNotNil(embeddedHEIC);
        CGImageRef decoded = QCWatermarkTestImageFromData(embeddedHEIC);
        XCTAssertTrue(decoded != NULL);
        error = nil;
        QCWatermarkResult *embeddedResult = QCWatermarkExtract(decoded, &error);
        XCTAssertNotNil(embeddedResult, @"相册嵌入 HEIC 提取失败：%@", error);
        XCTAssertEqualObjects(embeddedResult.text, payload);
        XCTAssertTrue(embeddedResult.extended);
        CGImageRelease(decoded);
        CGImageRelease(embedded);
    }
    CGImageRelease(solid);

    // 最大载荷 + HEIC 保存仍应完整恢复。
    NSString *maxPayload = [@"" stringByPaddingToLength:600 withString:@"A" startingAtIndex:0];
    error = nil;
    NSData *maxPNG = QCWatermarkGeneratePNGData(maxPayload, 0, 0, &options, &error);
    XCTAssertNotNil(maxPNG, @"%@", error);
    CGImageRef maxImage = QCWatermarkTestImageFromData(maxPNG);
    XCTAssertTrue(maxImage != NULL);
    NSData *maxHEIC = QCWatermarkTestHEICData(maxImage, 0.85);
    XCTAssertNotNil(maxHEIC);
    CGImageRef maxHEICImage = QCWatermarkTestImageFromData(maxHEIC);
    XCTAssertTrue(maxHEICImage != NULL);
    error = nil;
    QCWatermarkResult *maxResult = QCWatermarkExtract(maxHEICImage, &error);
    XCTAssertNotNil(maxResult, @"最大载荷 HEIC 提取失败：%@", error);
    XCTAssertEqualObjects(maxResult.text, maxPayload);
    XCTAssertTrue(maxResult.extended);
    CGImageRelease(maxHEICImage);
    CGImageRelease(maxImage);
    CGImageRelease(image);
}

#pragma mark - 错误语义

- (void)testGenerateErrors {
    NSError *error = nil;
    XCTAssertNil(QCWatermarkGeneratePNGData(@"", 0, 0, NULL, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorInvalidPayload);
    error = nil;
    XCTAssertNil(QCWatermarkGeneratePNGData(@"一二三四五六七八九十甲乙丙丁戊己庚辛壬癸", 0, 0, NULL, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorInvalidPayload);
    XCTAssertTrue([error.localizedDescription containsString:@"60 字节"]);
    XCTAssertTrue([error.localizedDescription containsString:@"58 字节"]);
    error = nil;
    XCTAssertNil(QCWatermarkGeneratePNGData(@"payload-payload-payload-payload-payload-payload-payload-1234567890", 0, 0, NULL, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorInvalidPayload);
    error = nil;
    XCTAssertNil(QCWatermarkGeneratePNGData(@"payload", 64, 64, NULL, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorImageTooSmall);
    error = nil;
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.strength = 2.0;
    XCTAssertNil(QCWatermarkGeneratePNGData(@"payload", 0, 0, &options, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorInvalidArgument);
    error = nil;
    XCTAssertFalse(QCWatermarkWritePNGDataToFile(@"payload", @"", 0, 0, NULL, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorInvalidArgument);
    error = nil;
    XCTAssertFalse(QCWatermarkWritePNGDataToFile(@"payload",
                                                 @"/tmp/nonexistent-dir-qcore-watermark/out.png",
                                                 0, 0, NULL, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorImageWrite);
}

- (void)testExtractRotatedAndScaledCarrier {
    NSString *payload = @"watermark-2026";
    NSError *error = nil;
    NSData *pngData = QCWatermarkGeneratePNGData(payload, 0, 0, NULL, &error);
    XCTAssertNotNil(pngData, @"%@", error);
    CGImageRef base = QCWatermarkTestImageFromData(pngData);
    XCTAssertTrue(base != NULL);
    for (int turns = 1; turns < 4; turns++) {
        CGImageRef rotated = QCWatermarkTestTransform(base, turns, 1.0);
        XCTAssertTrue(rotated != NULL);
        error = nil;
        QCWatermarkResult *result = QCWatermarkExtract(rotated, &error);
        XCTAssertNotNil(result, @"turns=%d error=%@", turns * 90, error);
        XCTAssertEqualObjects(result.text, payload);
        CGImageRelease(rotated);
    }
    const double scales[] = {1.5, 0.75};
    for (size_t i = 0; i < sizeof(scales) / sizeof(scales[0]); i++) {
        CGImageRef scaled = QCWatermarkTestTransform(base, 0, scales[i]);
        XCTAssertTrue(scaled != NULL);
        error = nil;
        QCWatermarkResult *result = QCWatermarkExtract(scaled, &error);
        XCTAssertNotNil(result, @"scale=%.2f error=%@", scales[i], error);
        XCTAssertEqualObjects(result.text, payload);
        CGImageRelease(scaled);
    }
    CGImageRelease(base);
}

- (void)testExtractErrors {
    NSError *error = nil;
    CGImageRef nilImage = NULL;
    XCTAssertNil(QCWatermarkExtract(nilImage, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorNilImage);
    error = nil;
    CGImageRef small = QCWatermarkTestCreateSolidImage(64, 64, 200);
    XCTAssertNil(QCWatermarkExtract(small, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorImageTooSmall);
    CGImageRelease(small);
    error = nil;
    CGImageRef plain = QCWatermarkTestCreateSolidImage(160, 160, 128);
    XCTAssertNil(QCWatermarkExtract(plain, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorNotDetected);
    CGImageRelease(plain);
    error = nil;
    CGImageRef source = QCWatermarkTestCreateSolidImage(160, 160, 200);
    XCTAssertTrue(QCWatermarkEmbedImage(source, @"", NULL, &error) == NULL);
    XCTAssertEqual(error.code, QCWatermarkErrorInvalidPayload);
    CGImageRelease(source);
}

@end