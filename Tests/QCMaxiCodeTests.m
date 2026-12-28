//
//  QCMaxiCodeTests.m
//  QCoreTests
//
//  MaxiCode 可选模块测试：生成选项、Mode 2/3/4/5 编解码、PNG/文件输出、180° 旋转与错误语义。
//

#import <XCTest/XCTest.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <string.h>
#import "QCMaxiCode.h"

/// 生成临时 PNG 路径。
/// @param name 文件名。
/// @return 返回临时目录绝对路径。
static NSString *QCMaxiTestTempPath(NSString *name) {
    return [NSTemporaryDirectory() stringByAppendingPathComponent:name];
}

/// 校验 PNG 文件头。
/// @param data PNG 数据。
/// @return 是 PNG 返回 YES。
static BOOL QCMaxiTestIsPNG(NSData *data) {
    static const uint8_t signature[8] = {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A};
    if (data.length < sizeof(signature)) {
        return NO;
    }
    return memcmp(data.bytes, signature, sizeof(signature)) == 0;
}

/// 将图像旋转 180°；调用方释放返回图像。
/// @param image 输入图像。
/// @return 返回旋转后的新图像；失败返回 NULL。
static CGImageRef QCMaxiTestRotate180(CGImageRef image) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    uint8_t *pixels = (uint8_t *)calloc(height, width);
    if (!pixels) {
        return NULL;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(pixels, width, height, 8, width, colorSpace, kCGImageAlphaNone);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(pixels);
        return NULL;
    }
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    CGContextDrawImage(context, CGRectMake(0.0, 0.0, (CGFloat)width, (CGFloat)height), image);
    size_t pixelCount = width * height;
    for (size_t i = 0; i < pixelCount / 2; i++) {
        uint8_t tmp = pixels[i];
        pixels[i] = pixels[pixelCount - 1 - i];
        pixels[pixelCount - 1 - i] = tmp;
    }
    CGImageRef rotated = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    free(pixels);
    return rotated;
}


/// 创建带背景杂项的场景灰度图，模拟相机画面中码位于屏幕中央的情形。
/// @param symbol 符号图像。
/// @param width 场景宽度。
/// @param height 场景高度。
/// @param fraction 符号宽度占场景宽度比例。
/// @param rotationDegrees 顺时针旋转角度（0 / 90 / 180 / 270）。
/// @return 返回待释放的灰度像素缓冲区；失败返回 NULL。
static uint8_t *QCMaxiTestCreateClutteredScene(CGImageRef symbol, int width, int height,
                                                double fraction, double rotationDegrees) {
    uint8_t *pixels = (uint8_t *)calloc((size_t)width * (size_t)height, 1);
    if (!pixels) {
        return NULL;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(pixels, (size_t)width, (size_t)height, 8,
                                                 (size_t)width, colorSpace, kCGImageAlphaNone);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(pixels);
        return NULL;
    }
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    CGContextSetGrayFillColor(context, 235.0 / 255.0, 1.0);
    CGContextFillRect(context, CGRectMake(0.0, 0.0, (CGFloat)width, (CGFloat)height));
    CGContextSetGrayFillColor(context, 30.0 / 255.0, 1.0);
    CGContextFillRect(context, CGRectMake(0.0, 0.0, (CGFloat)width, 18.0));
    CGContextFillRect(context, CGRectMake(0.0, (CGFloat)height - 18.0, (CGFloat)width, 18.0));
    CGFloat symbolWidth = (CGFloat)width * (CGFloat)fraction;
    CGFloat symbolHeight = symbolWidth * (CGFloat)CGImageGetHeight(symbol) / (CGFloat)CGImageGetWidth(symbol);
    CGRect symbolRect = CGRectMake(((CGFloat)width - symbolWidth) * 0.5,
                                   ((CGFloat)height - symbolHeight) * 0.5,
                                   symbolWidth, symbolHeight);
    if (rotationDegrees == 0.0) {
        CGContextDrawImage(context, symbolRect, symbol);
    } else {
        CGContextSaveGState(context);
        CGContextTranslateCTM(context, CGRectGetMidX(symbolRect), CGRectGetMidY(symbolRect));
        CGContextRotateCTM(context, (CGFloat)(rotationDegrees * M_PI / 180.0));
        CGContextDrawImage(context, CGRectMake(-symbolWidth * 0.5, -symbolHeight * 0.5,
                                               symbolWidth, symbolHeight), symbol);
        CGContextRestoreGState(context);
    }
    CGContextRelease(context);
    return pixels;
}

/// 对场景施加水平方向不均匀光照与对比度压缩，模拟屏幕反光/阴影。
/// @param pixels 灰度像素。
/// @param width 宽度。
/// @param height 高度。
static void QCMaxiTestApplyUnevenLighting(uint8_t *pixels, int width, int height) {
    if (!pixels || width <= 1 || height <= 0) {
        return;
    }
    for (int y = 0; y < height; y++) {
        uint8_t *row = pixels + (size_t)y * (size_t)width;
        for (int x = 0; x < width; x++) {
            double t = (double)x / (double)(width - 1);
            double darkLevel = 30.0 + 150.0 * t;
            double whiteLevel = 140.0 + 110.0 * t;
            double v = (double)row[x] / 255.0;
            double mapped = darkLevel + v * (whiteLevel - darkLevel);
            row[x] = (uint8_t)MAX(0.0, MIN(255.0, round(mapped)));
        }
    }
}

@interface QCMaxiCodeTests : XCTestCase
@end

@implementation QCMaxiCodeTests

#pragma mark - 基础配置

- (void)testDefaultOptions {
    QCMaxiCodeGenerateOptions options = QCMaxiCodeGenerateOptionsDefault();
    XCTAssertEqual(options.mode, QCMaxiCodeMode4);
    XCTAssertEqual(options.scale, 8);
    XCTAssertEqual(options.quietZone, 2);
    XCTAssertTrue(options.postalCode == NULL);
    XCTAssertEqual(options.countryCode, 0);
    XCTAssertEqual(options.serviceClass, 0);
}

- (void)testErrorDomain {
    XCTAssertEqualObjects(QCMaxiCodeErrorDomain, @"com.qcore.maxicode.error");
}

#pragma mark - 生成与回读

- (void)testMode4RoundTrip {
    NSError *error = nil;
    QCMaxiCodeGenerateOptions options = QCMaxiCodeGenerateOptionsDefault();
    CGImageRef image = QCMaxiCodeCreateImage(@"HELLO-MAXICODE-2026", &options, &error);
    XCTAssertTrue(image != NULL, @"生成失败：%@", error);
    XCTAssertNil(error);
    XCTAssertEqual(CGImageGetWidth(image), (size_t)276);
    XCTAssertEqual(CGImageGetHeight(image), (size_t)263);
    QCMaxiCodeResult *result = QCMaxiCodeDecode(image, &error);
    XCTAssertNotNil(result, @"解码失败：%@", error);
    XCTAssertEqualObjects(result.text, @"HELLO-MAXICODE-2026");
    XCTAssertEqual(result.mode, QCMaxiCodeMode4);
    XCTAssertTrue(result.decoded);
    XCTAssertEqual(result.corrections, (NSUInteger)0);
    XCTAssertNil(result.postalCode);
    NSDictionary<NSString *, id> *json = [result jsonDictionary];
    XCTAssertEqualObjects(json[@"text"], @"HELLO-MAXICODE-2026");
    XCTAssertEqualObjects(json[@"mode"], @4);
    XCTAssertEqual([(NSArray *)json[@"points"] count], (NSUInteger)4);
    CGImageRelease(image);
}

- (void)testMode5RoundTrip {
    NSError *error = nil;
    QCMaxiCodeGenerateOptions options = QCMaxiCodeGenerateOptionsDefault();
    options.mode = QCMaxiCodeMode5;
    options.scale = 6;
    NSString *text = @"THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG 0123456789";
    CGImageRef image = QCMaxiCodeCreateImage(text, &options, &error);
    XCTAssertTrue(image != NULL, @"生成失败：%@", error);
    QCMaxiCodeResult *result = QCMaxiCodeDecode(image, &error);
    XCTAssertNotNil(result, @"解码失败：%@", error);
    XCTAssertEqualObjects(result.text, text);
    XCTAssertEqual(result.mode, QCMaxiCodeMode5);
    CGImageRelease(image);
}

- (void)testMode2StructuredRoundTrip {
    NSError *error = nil;
    QCMaxiCodeGenerateOptions options = QCMaxiCodeGenerateOptionsDefault();
    options.mode = QCMaxiCodeMode2;
    options.postalCode = "152382802";
    options.countryCode = 840;
    options.serviceClass = 1;
    CGImageRef image = QCMaxiCodeCreateImage(@"Mode2 payload 123", &options, &error);
    XCTAssertTrue(image != NULL, @"生成失败：%@", error);
    QCMaxiCodeResult *result = QCMaxiCodeDecode(image, &error);
    XCTAssertNotNil(result, @"解码失败：%@", error);
    XCTAssertEqualObjects(result.text, @"Mode2 payload 123");
    XCTAssertEqual(result.mode, QCMaxiCodeMode2);
    XCTAssertEqualObjects(result.postalCode, @"152382802");
    XCTAssertEqual(result.countryCode, 840);
    XCTAssertEqual(result.serviceClass, 1);
    CGImageRelease(image);
}

- (void)testMode3StructuredRoundTrip {
    NSError *error = nil;
    QCMaxiCodeGenerateOptions options = QCMaxiCodeGenerateOptionsDefault();
    options.mode = QCMaxiCodeMode3;
    options.postalCode = "B1050";
    options.countryCode = 56;
    options.serviceClass = 999;
    CGImageRef image = QCMaxiCodeCreateImage(@"Mode3 payload", &options, &error);
    XCTAssertTrue(image != NULL, @"生成失败：%@", error);
    QCMaxiCodeResult *result = QCMaxiCodeDecode(image, &error);
    XCTAssertNotNil(result, @"解码失败：%@", error);
    XCTAssertEqualObjects(result.text, @"Mode3 payload");
    XCTAssertEqual(result.mode, QCMaxiCodeMode3);
    XCTAssertEqualObjects(result.postalCode, @"B1050");
    XCTAssertEqual(result.countryCode, 56);
    XCTAssertEqual(result.serviceClass, 999);
    CGImageRelease(image);
}

- (void)testMixedCodeSetRoundTrip {
    NSArray<NSString *> *payloads = @[@"Abc/123+Test~OK", @"code-128_test!", @"A1b2C3.D4_E5-F6"];
    for (NSString *payload in payloads) {
        NSError *error = nil;
        CGImageRef image = QCMaxiCodeCreateImage(payload, NULL, &error);
        XCTAssertTrue(image != NULL, @"%@", error);
        error = nil;
        QCMaxiCodeResult *result = QCMaxiCodeDecode(image, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqualObjects(result.text, payload);
        CGImageRelease(image);
    }
}

- (void)testRotated180Decode {
    NSError *error = nil;
    QCMaxiCodeGenerateOptions options = QCMaxiCodeGenerateOptionsDefault();
    CGImageRef image = QCMaxiCodeCreateImage(@"ROTATE-180", &options, &error);
    XCTAssertTrue(image != NULL);
    CGImageRef rotated = QCMaxiTestRotate180(image);
    XCTAssertTrue(rotated != NULL);
    QCMaxiCodeResult *result = QCMaxiCodeDecode(rotated, &error);
    XCTAssertNotNil(result, @"倒置识别失败：%@", error);
    XCTAssertEqualObjects(result.text, @"ROTATE-180");
    CGImageRelease(rotated);
    CGImageRelease(image);
}

- (void)testPNGDataAndWriteToFile {
    NSError *error = nil;
    QCMaxiCodeGenerateOptions options = QCMaxiCodeGenerateOptionsDefault();
    NSData *pngData = QCMaxiCodeGeneratePNGData(@"PNG-DATA", &options, &error);
    XCTAssertNotNil(pngData, @"%@", error);
    XCTAssertTrue(QCMaxiTestIsPNG(pngData));
    NSString *path = QCMaxiTestTempPath(@"qcore_maxicode_test.png");
    XCTAssertTrue(QCMaxiCodeWritePNGDataToFile(@"FILE-MAXICODE", path, &options, &error), @"%@", error);
    NSData *fileData = [NSData dataWithContentsOfFile:path];
    XCTAssertTrue(QCMaxiTestIsPNG(fileData));
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    XCTAssertTrue(source != NULL);
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    CFRelease(source);
    XCTAssertTrue(image != NULL);
    QCMaxiCodeResult *result = QCMaxiCodeDecode(image, &error);
    XCTAssertEqualObjects(result.text, @"FILE-MAXICODE");
    CGImageRelease(image);
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

#pragma mark - 场景识别

- (void)testDecodeGrayFindsSymbolInClutteredScene {
    NSError *error = nil;
    CGImageRef symbol = QCMaxiCodeCreateImage(@"SCENE-MAXICODE-2026", NULL, &error);
    XCTAssertTrue(symbol != NULL, @"%@", error);
    uint8_t *scene = QCMaxiTestCreateClutteredScene(symbol, 720, 1280, 0.34, 0.0);
    XCTAssertTrue(scene != NULL);
    QCMaxiCodeResult *result = QCMaxiCodeDecodeGray(scene, 720, 1280, 720, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqualObjects(result.text, @"SCENE-MAXICODE-2026");
    free(scene);
    CGImageRelease(symbol);
}

- (void)testDecodeGrayFindsQuarterTurnSymbolInScene {
    NSError *error = nil;
    CGImageRef symbol = QCMaxiCodeCreateImage(@"ROTATED-SCENE-MAXICODE", NULL, &error);
    XCTAssertTrue(symbol != NULL, @"%@", error);
    uint8_t *scene = QCMaxiTestCreateClutteredScene(symbol, 720, 1280, 0.34, 90.0);
    XCTAssertTrue(scene != NULL);
    QCMaxiCodeResult *result = QCMaxiCodeDecodeGray(scene, 720, 1280, 720, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqualObjects(result.text, @"ROTATED-SCENE-MAXICODE");
    free(scene);
    CGImageRelease(symbol);
}

- (void)testDecodeGrayHandlesTiltedScene {
    NSError *error = nil;
    CGImageRef symbol = QCMaxiCodeCreateImage(@"TILT-SCENE-MAXICODE", NULL, &error);
    XCTAssertTrue(symbol != NULL, @"%@", error);
    const double angles[] = {-12.0, 12.0};
    for (size_t i = 0; i < sizeof(angles) / sizeof(angles[0]); i++) {
        uint8_t *scene = QCMaxiTestCreateClutteredScene(symbol, 720, 1280, 0.34, angles[i]);
        XCTAssertTrue(scene != NULL);
        error = nil;
        QCMaxiCodeResult *result = QCMaxiCodeDecodeGray(scene, 720, 1280, 720, &error);
        XCTAssertNotNil(result, @"angle=%.0f error=%@", angles[i], error);
        XCTAssertEqualObjects(result.text, @"TILT-SCENE-MAXICODE");
        free(scene);
    }
    CGImageRelease(symbol);
}

- (void)testDecodeGrayHandlesSlightShearScene {
    NSError *error = nil;
    CGImageRef symbol = QCMaxiCodeCreateImage(@"SHEAR-SCENE-MAXICODE", NULL, &error);
    XCTAssertTrue(symbol != NULL, @"%@", error);
    const int width = 720;
    const int height = 1280;
    uint8_t *scene = QCMaxiTestCreateClutteredScene(symbol, width, height, 0.34, 0.0);
    XCTAssertTrue(scene != NULL);
    uint8_t *sheared = (uint8_t *)malloc((size_t)width * (size_t)height);
    XCTAssertTrue(sheared != NULL);
    memset(sheared, 235, (size_t)width * (size_t)height);
    for (int y = 0; y < height; y++) {
        int shift = (int)lrint(0.08 * ((double)y - (double)height * 0.5));
        for (int x = 0; x < width; x++) {
            int sourceX = x - shift;
            if (sourceX >= 0 && sourceX < width) {
                sheared[(size_t)y * (size_t)width + (size_t)x] =
                    scene[(size_t)y * (size_t)width + (size_t)sourceX];
            }
        }
    }
    free(scene);
    error = nil;
    QCMaxiCodeResult *result = QCMaxiCodeDecodeGray(sheared, width, height, width, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqualObjects(result.text, @"SHEAR-SCENE-MAXICODE");
    free(sheared);
    CGImageRelease(symbol);
}

- (void)testDecodeGrayHandlesUnevenLighting {
    NSError *error = nil;
    CGImageRef symbol = QCMaxiCodeCreateImage(@"LIGHTING-MAXICODE-2026", NULL, &error);
    XCTAssertTrue(symbol != NULL, @"%@", error);
    uint8_t *scene = QCMaxiTestCreateClutteredScene(symbol, 720, 1280, 0.34, 0.0);
    XCTAssertTrue(scene != NULL);
    QCMaxiTestApplyUnevenLighting(scene, 720, 1280);
    error = nil;
    QCMaxiCodeResult *result = QCMaxiCodeDecodeGray(scene, 720, 1280, 720, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqualObjects(result.text, @"LIGHTING-MAXICODE-2026");
    free(scene);
    CGImageRelease(symbol);
}

#pragma mark - 错误语义

- (void)testEncodeErrors {
    NSError *error = nil;
    // Create 语义返回值即使断言预期为 NULL，也必须走统一接收 + 释放，避免静态泄漏告警。
    CGImageRef emptyImage = QCMaxiCodeCreateImage(@"", NULL, &error);
    XCTAssertTrue(emptyImage == NULL);
    CGImageRelease(emptyImage);
    XCTAssertEqual(error.code, QCMaxiCodeErrorEncodeInvalidText);
    error = nil;
    CGImageRef cjkImage = QCMaxiCodeCreateImage(@"中文", NULL, &error);
    XCTAssertTrue(cjkImage == NULL);
    CGImageRelease(cjkImage);
    XCTAssertEqual(error.code, QCMaxiCodeErrorEncodeInvalidText);
    error = nil;
    NSMutableString *longText = [NSMutableString string];
    while (longText.length < 240) {
        [longText appendString:@"A"];
    }
    CGImageRef tooLongImage = QCMaxiCodeCreateImage(longText, NULL, &error);
    XCTAssertTrue(tooLongImage == NULL);
    CGImageRelease(tooLongImage);
    XCTAssertEqual(error.code, QCMaxiCodeErrorEncodeTooLong);
    error = nil;
    QCMaxiCodeGenerateOptions options = QCMaxiCodeGenerateOptionsDefault();
    options.mode = QCMaxiCodeMode2;
    options.postalCode = "ABC";
    CGImageRef badPostalImage = QCMaxiCodeCreateImage(@"payload", &options, &error);
    XCTAssertTrue(badPostalImage == NULL);
    CGImageRelease(badPostalImage);
    XCTAssertEqual(error.code, QCMaxiCodeErrorInvalidArgument);
    error = nil;
    options = QCMaxiCodeGenerateOptionsDefault();
    options.scale = 0;
    CGImageRef zeroScaleImage = QCMaxiCodeCreateImage(@"payload", &options, &error);
    XCTAssertTrue(zeroScaleImage == NULL);
    CGImageRelease(zeroScaleImage);
    XCTAssertEqual(error.code, QCMaxiCodeErrorInvalidArgument);
    error = nil;
    XCTAssertTrue(QCMaxiCodeGeneratePNGData(@"payload", NULL, &error) != nil);
    error = nil;
    XCTAssertFalse(QCMaxiCodeWritePNGDataToFile(@"payload", @"", NULL, &error));
    XCTAssertEqual(error.code, QCMaxiCodeErrorInvalidArgument);
}

- (void)testDecodeErrors {
    NSError *error = nil;
    XCTAssertNil(QCMaxiCodeDecode(NULL, &error));
    XCTAssertEqual(error.code, QCMaxiCodeErrorNilImage);
    error = nil;
    XCTAssertNil(QCMaxiCodeDecodeGray(NULL, 10, 10, 10, &error));
    XCTAssertEqual(error.code, QCMaxiCodeErrorNilImage);
    error = nil;
    uint8_t gray[16] = {0};
    XCTAssertNil(QCMaxiCodeDecodeGray(gray, 0, 4, 4, &error));
    XCTAssertEqual(error.code, QCMaxiCodeErrorInvalidArgument);
    error = nil;
    uint8_t blank[100 * 100];
    memset(blank, 255, sizeof(blank));
    XCTAssertNil(QCMaxiCodeDecodeGray(blank, 100, 100, 100, &error));
    XCTAssertEqual(error.code, QCMaxiCodeErrorNotFound);
}

@end