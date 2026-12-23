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
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL,
                                                               pixels,
                                                               (size_t)width * (size_t)height,
                                                               NULL);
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
    free(pixels);
    return image;
}

@interface QCWatermarkTests : XCTestCase
@end

@implementation QCWatermarkTests

#pragma mark - 配置与结果模型

- (void)testDefaultOptionsAndLimits {
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    XCTAssertEqualWithAccuracy(options.strength, 24.0, 1e-9);
    XCTAssertEqual(QCWatermarkMaxPayloadBytes, 26);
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

#pragma mark - 错误语义

- (void)testGenerateErrors {
    NSError *error = nil;
    XCTAssertNil(QCWatermarkGeneratePNGData(@"", 0, 0, NULL, &error));
    XCTAssertEqual(error.code, QCWatermarkErrorInvalidPayload);
    error = nil;
    XCTAssertNil(QCWatermarkGeneratePNGData(@"一二三四五六七八九", 0, 0, NULL, &error));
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