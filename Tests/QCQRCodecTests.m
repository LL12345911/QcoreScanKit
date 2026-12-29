//
//  QCQRCodecTests.m
//  QCoreTests
//
//  二维码图片编解码 API 测试：多模式生成、纠错等级、版本、PNG 数据解码与错误处理。
//

#import <XCTest/XCTest.h>
#import <math.h>
#import <stdlib.h>
#import "QCQRCodec.h"

@interface QCQRCodecTests : XCTestCase
@end

@implementation QCQRCodecTests

/// 生成指定文本的图片并解码，返回首个结果。
/// @param text 待编码文本。
/// @param options 生成选项。
/// @return 解码结果；失败返回 nil。
- (QCQRResult *)roundTripText:(NSString *)text options:(const QCQRGenerateOptions *)options {
    NSError *error = nil;
    CGImageRef image = QCQRCreateImage(text, options, &error);
    XCTAssertTrue(image != NULL, @"create image failed: %@", error);
    if (image == NULL) { return nil; }
    NSError *decodeError = nil;
    QCQRResult *result = QCQRDecode(image, NULL, &decodeError);
    CGImageRelease(image);
    XCTAssertNil(decodeError, @"decode failed: %@", decodeError);
    return result;
}

- (void)testGenerateAndDecodeAllModes {
    NSArray<NSString *> *texts = @[
        @"123456789012345",
        @"HELLO WORLD 123",
        @"https://example.com/qcore?x=1&y=2",
        @"你好，QcoreScanKit 二维码!",
        @"Mixed 中文 + ASCII 123",
    ];
    for (NSString *text in texts) {
        QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
        opts.pixelSize = 320;
        QCQRResult *result = [self roundTripText:text options:&opts];
        XCTAssertNotNil(result, @"text=%@", text);
        XCTAssertTrue(result.decoded, @"text=%@", text);
        XCTAssertEqualObjects(result.text, text, @"text=%@", text);
    }
}

- (void)testGenerateAllErrorCorrectionLevels {
    QCQRErrorCorrectionLevel levels[] = {
        QCQRErrorCorrectionLevelL,
        QCQRErrorCorrectionLevelM,
        QCQRErrorCorrectionLevelQ,
        QCQRErrorCorrectionLevelH,
    };
    NSArray<NSString *> *names = @[@"L", @"M", @"Q", @"H"];
    for (NSUInteger i = 0; i < 4; i++) {
        QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
        opts.errorCorrectionLevel = levels[i];
        opts.pixelSize = 320;
        NSString *text = @"https://example.com/ec-level";
        QCQRResult *result = [self roundTripText:text options:&opts];
        XCTAssertNotNil(result, @"level=%@", names[i]);
        XCTAssertEqualObjects(result.text, text, @"level=%@", names[i]);
        XCTAssertEqualObjects(result.ecLevel, names[i], @"level=%@", names[i]);
    }
}

- (void)testGenerateFixedVersions {
    for (int version = 1; version <= 40; version += 13) {
        QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
        opts.version = version;
        opts.errorCorrectionLevel = QCQRErrorCorrectionLevelM;
        opts.pixelSize = version >= 10 ? 640 : 300;
        NSString *text = [NSString stringWithFormat:@"VERSION-%d", version];
        QCQRResult *result = [self roundTripText:text options:&opts];
        XCTAssertNotNil(result, @"version=%d", version);
        XCTAssertEqualObjects(result.text, text, @"version=%d", version);
        XCTAssertEqual(result.version, version, @"version=%d", version);
    }
}

- (void)testGenerateLongTextMultiBlock {
    NSMutableString *text = [NSMutableString string];
    while (text.length < 1200) {
        [text appendString:@"https://example.com/qcore-scan-kit/"];
    }
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.errorCorrectionLevel = QCQRErrorCorrectionLevelQ;
    opts.pixelSize = 800;
    QCQRResult *result = [self roundTripText:text options:&opts];
    XCTAssertNotNil(result);
    XCTAssertEqualObjects(result.text, text);
}

- (void)testPNGDataDecodeAPI {
    NSString *text = @"https://example.com/png-round-trip";
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.pixelSize = 256;
    NSError *error = nil;
    NSData *png = QCQRGeneratePNGData(text, &opts, &error);
    XCTAssertNotNil(png, @"png error: %@", error);
    XCTAssertGreaterThan(png.length, (NSUInteger)100);

    NSError *decodeError = nil;
    QCQRResult *one = QCQRDecodeData(png, NULL, &decodeError);
    XCTAssertNil(decodeError, @"decode error: %@", decodeError);
    XCTAssertNotNil(one);
    XCTAssertEqualObjects(one.text, text);

    QCQROptions multi = QCQROptionsDefault();
    NSError *allError = nil;
    NSArray<QCQRResult *> *all = QCQRDecodeAllData(png, &multi, &allError);
    XCTAssertNil(allError);
    XCTAssertEqual(all.count, (NSUInteger)1);
    XCTAssertEqualObjects(all.firstObject.text, text);
}

- (void)testGeneratedImageSize {
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.pixelSize = 256;
    CGImageRef image = QCQRCreateImage(@"SIZE-TEST", &opts, NULL);
    XCTAssertTrue(image != NULL);
    if (image != NULL) {
        XCTAssertEqual(CGImageGetWidth(image), (size_t)256);
        XCTAssertEqual(CGImageGetHeight(image), (size_t)256);
        CGImageRelease(image);
    }
}

- (void)testInvalidImageDataAndBlankPNG {
    NSError *error = nil;
    XCTAssertNil(QCQRDecodeData([NSData data], NULL, &error));
    XCTAssertEqualObjects(error.domain, QCoreErrorDomain);
    XCTAssertEqual(error.code, QCoreErrorImageRead);

    error = nil;
    NSData *bad = [@"not-an-image" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertNil(QCQRDecodeData(bad, NULL, &error));
    XCTAssertEqualObjects(error.domain, QCoreErrorDomain);
    XCTAssertEqual(error.code, QCoreErrorImageRead);

    error = nil;
    XCTAssertNil(QCQRDecodeAllData(bad, NULL, &error));
    XCTAssertEqualObjects(error.domain, QCoreErrorDomain);
    XCTAssertEqual(error.code, QCoreErrorImageRead);
}

- (void)testWritePNGFileAndDecode {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"qcore_codec_test_%u.png", arc4random()]];
    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];

    NSString *text = @"文件保存测试 123";
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.errorCorrectionLevel = QCQRErrorCorrectionLevelH;
    opts.pixelSize = 400;
    NSError *error = nil;
    XCTAssertTrue(QCQRWritePNGDataToFile(text, path, &opts, &error), @"write error: %@", error);
    XCTAssertNil(error);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:path]);

    NSData *saved = [NSData dataWithContentsOfFile:path];
    XCTAssertGreaterThan(saved.length, (NSUInteger)100);
    error = nil;
    QCQRResult *result = QCQRDecodeData(saved, NULL, &error);
    XCTAssertNil(error, @"decode error: %@", error);
    XCTAssertEqualObjects(result.text, text);

    error = nil;
    XCTAssertFalse(QCQRWritePNGDataToFile(text, @"", &opts, &error));
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);

    error = nil;
    NSString *badPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         @"qcore_no_such_dir_9f8a7b/out.png"];
    XCTAssertFalse(QCQRWritePNGDataToFile(text, badPath, &opts, &error));
    XCTAssertEqualObjects(error.domain, QCoreErrorDomain);
    XCTAssertEqual(error.code, QCoreErrorImageWrite);

    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
}

- (void)testGenerateErrorCases {
    NSError *error = nil;
    CGImageRef image = QCQRCreateImage(@"", NULL, &error);
    XCTAssertTrue(image == NULL);
    if (image) { CGImageRelease(image); }
    XCTAssertEqualObjects(error.domain, QCoreErrorDomain);
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);

    error = nil;
    XCTAssertNil(QCQRGeneratePNGData(@"", NULL, &error));
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);

    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.version = 41;
    error = nil;
    image = QCQRCreateImage(@"x", &opts, &error);
    XCTAssertTrue(image == NULL);
    if (image) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);

    opts = QCQRGenerateOptionsDefault();
    opts.pixelSize = 0;
    error = nil;
    image = QCQRCreateImage(@"x", &opts, &error);
    XCTAssertTrue(image == NULL);
    if (image) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);

    opts = QCQRGenerateOptionsDefault();
    opts.quietZone = -1;
    error = nil;
    image = QCQRCreateImage(@"x", &opts, &error);
    XCTAssertTrue(image == NULL);
    if (image) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);

    opts = QCQRGenerateOptionsDefault();
    opts.errorCorrectionLevel = (QCQRErrorCorrectionLevel)99;
    error = nil;
    image = QCQRCreateImage(@"x", &opts, &error);
    XCTAssertTrue(image == NULL);
    if (image) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);

    opts = QCQRGenerateOptionsDefault();
    opts.version = 1;
    error = nil;
    NSMutableString *tooLong = [NSMutableString string];
    while (tooLong.length < 1000) { [tooLong appendString:@"A"]; }
    image = QCQRCreateImage(tooLong, &opts, &error);
    XCTAssertTrue(image == NULL);
    if (image) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorEncodeTooLong);
}


- (void)testMixedModeSegmentsReduceVersion {
    NSMutableString *text = [NSMutableString stringWithString:@"abc"];
    while (text.length < 103) {
        [text appendString:@"7"];
    }
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.errorCorrectionLevel = QCQRErrorCorrectionLevelM;
    opts.pixelSize = 480;
    QCQRResult *result = [self roundTripText:text options:&opts];
    XCTAssertNotNil(result);
    XCTAssertEqualObjects(result.text, text);
    // 纯 Byte 模式需要 v5；混合分段后 Byte("abc") + Numeric(100 digits) 可装入 v4。
    XCTAssertLessThanOrEqual(result.version, 4, @"mixed segments should reduce version");
}

- (void)testBoostErrorCorrectionKeepsVersion {
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.version = 5;
    opts.errorCorrectionLevel = QCQRErrorCorrectionLevelL;
    opts.boostErrorCorrection = YES;
    opts.pixelSize = 400;
    QCQRResult *result = [self roundTripText:@"BOOST-ECL-2026" options:&opts];
    XCTAssertNotNil(result);
    XCTAssertEqualObjects(result.text, @"BOOST-ECL-2026");
    XCTAssertEqual(result.version, 5);
    XCTAssertTrue([result.ecLevel isEqualToString:@"H"] || [result.ecLevel isEqualToString:@"Q"],
                  @"expected boosted EC level, got %@", result.ecLevel);
}

- (void)testManualMaskPatternsRoundTrip {
    NSString *text = @"MANUAL-MASK-0-7-https://example.com/a?b=1";
    for (int mask = 0; mask < 8; mask++) {
        QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
        opts.pixelSize = 360;
        opts.maskPattern = mask;
        QCQRResult *result = [self roundTripText:text options:&opts];
        XCTAssertNotNil(result, @"mask=%d", mask);
        XCTAssertEqualObjects(result.text, text, @"mask=%d", mask);
    }
    QCQRGenerateOptions bad = QCQRGenerateOptionsDefault();
    bad.maskPattern = 8;
    NSError *error = nil;
    CGImageRef image = QCQRCreateImage(text, &bad, &error);
    XCTAssertTrue(image == NULL);
    if (image) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);
}

- (void)testVersionRangeSelection {
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.minVersion = 6;
    opts.pixelSize = 400;
    QCQRResult *result = [self roundTripText:@"MIN-VERSION" options:&opts];
    XCTAssertNotNil(result);
    XCTAssertEqual(result.version, 6);

    opts = QCQRGenerateOptionsDefault();
    opts.maxVersion = 3;
    opts.pixelSize = 320;
    result = [self roundTripText:@"MAX-VERSION" options:&opts];
    XCTAssertNotNil(result);
    XCTAssertLessThanOrEqual(result.version, 3);

    opts = QCQRGenerateOptionsDefault();
    opts.minVersion = 8;
    opts.maxVersion = 4;
    NSError *error = nil;
    CGImageRef image = QCQRCreateImage(@"x", &opts, &error);
    XCTAssertTrue(image == NULL);
    if (image) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);
}

/// 释放测试位图数据缓冲。
/// @param info 未使用的上下文。
/// @param data 像素数据指针。
/// @param size 数据长度（未使用）。
static void QCTestReleasePixelData(void *info, const void *data, size_t size) {
    (void)info;
    (void)size;
    free((void *)data);
}

/// 创建供花式二维码测试使用的深色马赛克 Logo 位图。
/// @return 新创建的 64×64 CGImageRef（调用方需 CGImageRelease）。
static CGImageRef QCTestCreateLogoImage(void) CF_RETURNS_RETAINED {
    int side = 64;
    size_t bytesPerRow = (size_t)side * 4;
    uint8_t *pixels = (uint8_t *)calloc((size_t)side, bytesPerRow);
    if (!pixels) { return NULL; }
    const uint8_t palette[5][3] = {
        { 20, 31, 71 },
        { 26, 82, 51 },
        { 89, 26, 31 },
        { 38, 38, 38 },
        { 24, 54, 96 },
    };
    for (int y = 0; y < side; y++) {
        for (int x = 0; x < side; x++) {
            int block = ((x / 16) + (y / 16) * 2) % 5;
            const uint8_t *color = palette[block];
            // 中心绘制一个白色 Q 形状的简化亮块，模拟真实 Logo 的局部高亮区域。
            BOOL highlight = (x >= 26 && x < 38 && y >= 20 && y < 44 && (x < 30 || x >= 34 || y < 24 || y >= 40)) ||
                             (x >= 26 && x < 38 && y >= 40 && y < 44);
            uint8_t *p = pixels + (size_t)y * bytesPerRow + (size_t)x * 4;
            p[0] = highlight ? 255 : color[0];
            p[1] = highlight ? 255 : color[1];
            p[2] = highlight ? 255 : color[2];
            p[3] = 255;
        }
    }
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, pixels,
                                                               (size_t)side * bytesPerRow,
                                                               QCTestReleasePixelData);
    if (!provider) {
        free(pixels);
        return NULL;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = CGImageCreate((size_t)side, (size_t)side, 8, 32, bytesPerRow, colorSpace,
                                     ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                      (CGBitmapInfo)kCGBitmapByteOrder32Big),
                                     provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(colorSpace);
    CGDataProviderRelease(provider);
    return image;
}

/// 创建 1×1 全透明 Logo 位图，用于验证透明 Logo 不会导致生成流程崩溃。
/// @return 新创建的 1×1 CGImageRef（调用方需 CGImageRelease）。
static CGImageRef QCTestCreateTransparentLogoImage(void) CF_RETURNS_RETAINED {
    uint8_t *pixel = (uint8_t *)calloc(4, 1);
    if (!pixel) { return NULL; }
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, pixel, 4, QCTestReleasePixelData);
    if (!provider) {
        free(pixel);
        return NULL;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = CGImageCreate(1, 1, 8, 32, 4, colorSpace,
                                     ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                      (CGBitmapInfo)kCGBitmapByteOrder32Big),
                                     provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(colorSpace);
    CGDataProviderRelease(provider);
    return image;
}

- (void)testFancyQRStylesRoundTrip {
    NSString *text = @"https://example.com/qcore-fancy-2026";
    CGImageRef logo = QCTestCreateLogoImage();
    XCTAssertTrue(logo != NULL);
    if (logo == NULL) { return; }
    for (NSInteger rawStyle = QCQRImageStyleClassic;
         rawStyle <= QCQRImageStyleCornerAccentWithCenterLogo; rawStyle++) {
        QCQRImageStyle style = (QCQRImageStyle)rawStyle;
        QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
        opts.errorCorrectionLevel = QCQRErrorCorrectionLevelL; // 样式 2–6 应由库内强制提升到 H
        opts.pixelSize = 900;
        NSError *error = nil;
        CGImageRef image = QCQRCreateStyleImage(text, &opts, style, logo, &error);
        XCTAssertTrue(image != NULL, @"style=%ld error=%@", (long)style, error);
        if (image == NULL) { continue; }
        XCTAssertEqual(CGImageGetWidth(image), (size_t)900, @"style=%ld", (long)style);
        XCTAssertEqual(CGImageGetHeight(image), (size_t)900, @"style=%ld", (long)style);
        NSError *decodeError = nil;
        QCQRResult *result = QCQRDecode(image, NULL, &decodeError);
        XCTAssertNotNil(result, @"style=%ld decode error=%@", (long)style, decodeError);
        XCTAssertTrue(result.decoded, @"style=%ld", (long)style);
        XCTAssertEqualObjects(result.text, text, @"style=%ld", (long)style);
        if (style != QCQRImageStyleClassic) {
            XCTAssertEqualObjects(result.ecLevel, @"H", @"style=%ld should force H", (long)style);
        }
        CGImageRelease(image);
    }
    CGImageRelease(logo);
}

- (void)testFancyQRStyleValidation {
    CGImageRef logo = QCTestCreateLogoImage();
    XCTAssertTrue(logo != NULL);
    if (logo == NULL) { return; }
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.pixelSize = 600;

    // 非经典样式缺少 Logo 必须失败并返回参数错误。
    NSError *error = nil;
    CGImageRef missingLogo = QCQRCreateStyleImage(@"FANCY-QR", &opts, QCQRImageStyleLogoModules, NULL, &error);
    XCTAssertTrue(missingLogo == NULL);
    if (missingLogo) { CGImageRelease(missingLogo); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);

    // 非法样式枚举必须被拒绝。
    error = nil;
    CGImageRef invalidStyle = QCQRCreateStyleImage(@"FANCY-QR", &opts, (QCQRImageStyle)99, logo, &error);
    XCTAssertTrue(invalidStyle == NULL);
    if (invalidStyle) { CGImageRelease(invalidStyle); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);

    // 经典样式允许不传 Logo，行为与 QCQRCreateImage 一致。
    error = nil;
    CGImageRef classic = QCQRCreateStyleImage(@"FANCY-QR", &opts, QCQRImageStyleClassic, NULL, &error);
    XCTAssertTrue(classic != NULL, @"error=%@", error);
    if (classic) { CGImageRelease(classic); }
    CGImageRelease(logo);
}

- (void)testFancyQRStylesFixedVersionUnicodeAndLargeCanvas {
    CGImageRef logo = QCTestCreateLogoImage();
    XCTAssertTrue(logo != NULL);
    if (logo == NULL) { return; }

    // 固定版本、非 ASCII 文本与低纠错输入：花式样式应保持指定版本、强制 H 纠错并正确回读中文。
    NSString *unicodeText = @"订单 2026-FANCY";
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.version = 5;
    opts.errorCorrectionLevel = QCQRErrorCorrectionLevelL;
    opts.pixelSize = 900;
    NSError *error = nil;
    CGImageRef image = QCQRCreateStyleImage(unicodeText, &opts, QCQRImageStyleTealWithCenterLogo, logo, &error);
    XCTAssertTrue(image != NULL, @"error=%@", error);
    if (image != NULL) {
        QCQRResult *result = QCQRDecode(image, NULL, NULL);
        XCTAssertTrue(result.decoded);
        XCTAssertEqualObjects(result.text, unicodeText);
        XCTAssertEqual(result.version, 5);
        XCTAssertEqualObjects(result.ecLevel, @"H");
        CGImageRelease(image);
    }

    // 2048 像素输出验证大画布渲染路径（仅分配一份输出缓冲，不应因额外 Logo 缓冲失败）。
    opts = QCQRGenerateOptionsDefault();
    opts.pixelSize = 2048;
    error = nil;
    image = QCQRCreateStyleImage(@"https://example.com/qcore-large-fancy", &opts,
                                 QCQRImageStyleLogoModules, logo, &error);
    XCTAssertTrue(image != NULL, @"error=%@", error);
    if (image != NULL) {
        XCTAssertEqual(CGImageGetWidth(image), (size_t)2048);
        XCTAssertEqual(CGImageGetHeight(image), (size_t)2048);
        CGImageRelease(image);
    }

    // 极小画布与静区边界：保持生成成功且输出尺寸不小于请求边长。
    for (NSInteger rawStyle = QCQRImageStyleLogoModules;
         rawStyle <= QCQRImageStyleCornerAccentWithCenterLogo; rawStyle++) {
        QCQRGenerateOptions edge = QCQRGenerateOptionsDefault();
        edge.pixelSize = 1;
        edge.quietZone = 0;
        error = nil;
        image = QCQRCreateStyleImage(@"EDGE", &edge, (QCQRImageStyle)rawStyle, logo, &error);
        XCTAssertTrue(image != NULL, @"style=%ld error=%@", (long)rawStyle, error);
        if (image != NULL) {
            XCTAssertGreaterThanOrEqual(CGImageGetWidth(image), (size_t)1);
            CGImageRelease(image);
        }
        edge.quietZone = 64;
        error = nil;
        image = QCQRCreateStyleImage(@"EDGE-QUIET", &edge, (QCQRImageStyle)rawStyle, logo, &error);
        XCTAssertTrue(image != NULL, @"style=%ld error=%@", (long)rawStyle, error);
        if (image != NULL) { CGImageRelease(image); }
    }
    CGImageRelease(logo);
}

- (void)testFancyQRStylesWithTransparentAndInvalidLogo {
    CGImageRef transparentLogo = QCTestCreateTransparentLogoImage();
    XCTAssertTrue(transparentLogo != NULL);
    if (transparentLogo == NULL) { return; }
    for (NSInteger rawStyle = QCQRImageStyleLogoModules;
         rawStyle <= QCQRImageStyleCornerAccentWithCenterLogo; rawStyle++) {
        QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
        opts.pixelSize = 600;
        NSError *error = nil;
        CGImageRef image = QCQRCreateStyleImage(@"TRANSPARENT-LOGO", &opts,
                                                (QCQRImageStyle)rawStyle, transparentLogo, &error);
        XCTAssertTrue(image != NULL, @"style=%ld error=%@", (long)rawStyle, error);
        if (image != NULL) {
            XCTAssertEqual(CGImageGetWidth(image), (size_t)600);
            XCTAssertEqual(CGImageGetHeight(image), (size_t)600);
            // 透明 Logo 不应破坏黑色模块：样式 2/4 透明区域保持黑色模块，全透明 Logo 下全部样式仍应可回读。
            QCQRResult *result = QCQRDecode(image, NULL, NULL);
            XCTAssertTrue(result.decoded, @"style=%ld transparent logo should stay decodable", (long)rawStyle);
            XCTAssertEqualObjects(result.text, @"TRANSPARENT-LOGO", @"style=%ld", (long)rawStyle);
            CGImageRelease(image);
        }
    }
    CGImageRelease(transparentLogo);

    // 空文本与空 Logo 同时出现时应优先返回参数错误而非崩溃。
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    NSError *error = nil;
    CGImageRef image = QCQRCreateStyleImage(@"", &opts, QCQRImageStyleLogoModules, NULL, &error);
    XCTAssertTrue(image == NULL);
    if (image) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);
}

- (void)testConfiguredStylePresetsGenerateAndDecode {
    NSArray<NSString *> *presets = @[@"classic", @"rounded", @"ocean", @"sunset",
                                     @"forest", @"violet", @"bars", @"midnight"];
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.pixelSize = 480;
    opts.errorCorrectionLevel = QCQRErrorCorrectionLevelM;
    NSString *text = @"https://caroltech.cn/test?style=presets";
    for (NSString *preset in presets) {
        NSError *error = nil;
        CGImageRef image = QCQRCreatePresetStyleImage(text, &opts, preset, NULL, &error);
        XCTAssertTrue(image != NULL, @"preset=%@ error=%@", preset, error);
        if (image == NULL) { continue; }
        XCTAssertEqual(CGImageGetWidth(image), (size_t)480, @"preset=%@", preset);
        XCTAssertEqual(CGImageGetHeight(image), (size_t)480, @"preset=%@", preset);
        QCQRResult *result = QCQRDecode(image, NULL, NULL);
        XCTAssertTrue(result.decoded, @"preset=%@ should decode", preset);
        XCTAssertEqualObjects(result.text, text, @"preset=%@", preset);
        CGImageRelease(image);
    }
}

- (void)testConfiguredStyleCustomShapesGradientAndLogo {
    QCQRCodeStyle style = QCQRCodeStyleDefault();
    style.moduleShape = QCQRModuleShapeStar;
    style.eyeFrameShape = QCQREyeShapeDiamond;
    style.eyeBallShape = QCQREyeShapeCircle;
    style.dotFill = QCQRColorFillGradient(QCQRColorMake(0.05, 0.25, 0.75, 1.0),
                                          QCQRColorMake(0.05, 0.65, 0.55, 1.0), 35.0);
    style.customEyeColors = YES;
    style.eyeFrameFill = QCQRColorFillSolid(QCQRColorMake(0.08, 0.10, 0.25, 1.0));
    style.eyeBallFill = QCQRColorFillSolid(QCQRColorMake(0.85, 0.20, 0.15, 1.0));
    style.backgroundFill = QCQRColorFillSolid(QCQRColorMake(0.98, 0.97, 0.90, 1.0));
    style.logoShape = QCQRLogoShapeCircle;
    style.logoScale = 0.20;
    style.logoPadding = 0.08;
    style.logoBackgroundColor = QCQRColorMake(1.0, 1.0, 1.0, 1.0);

    CGImageRef logo = QCTestCreateLogoImage();
    XCTAssertTrue(logo != NULL);
    if (logo == NULL) { return; }
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.pixelSize = 600;
    opts.quietZone = 6;
    opts.version = 4;
    opts.errorCorrectionLevel = QCQRErrorCorrectionLevelH;
    NSString *text = @"CUSTOM STYLE 12345 中文";
    NSError *error = nil;
    CGImageRef image = QCQRCreateConfiguredStyleImage(text, &opts, style, logo, &error);
    XCTAssertTrue(image != NULL, @"error=%@", error);
    if (image != NULL) {
        XCTAssertEqual(CGImageGetWidth(image), (size_t)600);
        QCQRResult *result = QCQRDecode(image, NULL, NULL);
        XCTAssertTrue(result.decoded);
        XCTAssertEqualObjects(result.text, text);
        CGImageRelease(image);
    }
    // 静区/版本非法时返回参数错误。
    QCQRGenerateOptions bad = QCQRGenerateOptionsDefault();
    bad.quietZone = 65;
    error = nil;
    image = QCQRCreateConfiguredStyleImage(@"BAD", &bad, style, logo, &error);
    XCTAssertTrue(image == NULL);
    if (image != NULL) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);
    bad = QCQRGenerateOptionsDefault();
    bad.version = 41;
    error = nil;
    image = QCQRCreateConfiguredStyleImage(@"BAD", &bad, style, logo, &error);
    XCTAssertTrue(image == NULL);
    if (image != NULL) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);
    CGImageRelease(logo);
}

- (void)testConfiguredStyleLogoCornerRadiusConfigurable {
    QCQRCodeStyle defaults = QCQRCodeStyleDefault();
    XCTAssertEqualWithAccuracy((double)defaults.logoCornerRadius, 0.42, 0.0001);

    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.pixelSize = 420;
    opts.quietZone = 4;
    opts.errorCorrectionLevel = QCQRErrorCorrectionLevelH;
    NSString *text = @"LOGO CORNER RADIUS 123";
    CGImageRef logo = QCTestCreateLogoImage();
    XCTAssertTrue(logo != NULL);
    if (logo == NULL) { return; }

    QCQRCodeStyle style = QCQRCodeStyleDefault();
    style.logoShape = QCQRLogoShapeRounded;
    style.logoScale = 0.28;
    style.logoPadding = 0.0;
    style.logoBackgroundColor = QCQRColorMake(1.0, 1.0, 1.0, 1.0);

    NSError *error = nil;
    style.logoCornerRadius = 0.0;
    CGImageRef squareCorner = QCQRCreateConfiguredStyleImage(text, &opts, style, logo, &error);
    XCTAssertTrue(squareCorner != NULL, @"error=%@", error);

    error = nil;
    style.logoCornerRadius = 0.5;
    CGImageRef roundedCorner = QCQRCreateConfiguredStyleImage(text, &opts, style, logo, &error);
    XCTAssertTrue(roundedCorner != NULL, @"error=%@", error);

    error = nil;
    style.logoCornerRadius = 0.22;
    CGImageRef softCorner = QCQRCreateConfiguredStyleImage(text, &opts, style, logo, &error);
    XCTAssertTrue(softCorner != NULL, @"error=%@", error);

    if (squareCorner != NULL && roundedCorner != NULL && softCorner != NULL) {
        XCTAssertEqual(CGImageGetWidth(squareCorner), CGImageGetWidth(roundedCorner));
        XCTAssertEqual(CGImageGetHeight(squareCorner), CGImageGetHeight(roundedCorner));
        CFDataRef dataA = CGDataProviderCopyData(CGImageGetDataProvider(squareCorner));
        CFDataRef dataB = CGDataProviderCopyData(CGImageGetDataProvider(roundedCorner));
        CFDataRef dataC = CGDataProviderCopyData(CGImageGetDataProvider(softCorner));
        XCTAssertTrue(dataA != NULL && dataB != NULL && dataC != NULL);
        if (dataA != NULL && dataB != NULL && dataC != NULL) {
            XCTAssertNotEqual(CFDataGetLength(dataA), (CFIndex)0);
            XCTAssertEqual(CFDataGetLength(dataA), CFDataGetLength(dataB));
            XCTAssertEqual(CFDataGetLength(dataA), CFDataGetLength(dataC));
            XCTAssertFalse(CFDataGetLength(dataA) == CFDataGetLength(dataB) &&
                           memcmp(CFDataGetBytePtr(dataA), CFDataGetBytePtr(dataB),
                                  (size_t)CFDataGetLength(dataA)) == 0,
                           @"不同圆角比例应产生不同的 Logo 裁切结果");
            XCTAssertFalse(CFDataGetLength(dataA) == CFDataGetLength(dataC) &&
                           memcmp(CFDataGetBytePtr(dataA), CFDataGetBytePtr(dataC),
                                  (size_t)CFDataGetLength(dataA)) == 0,
                           @"圆角 0 必须为直角，不能回退为默认圆角");
        }
        if (dataA != NULL) { CFRelease(dataA); }
        if (dataB != NULL) { CFRelease(dataB); }
        if (dataC != NULL) { CFRelease(dataC); }
        QCQRResult *result = QCQRDecode(roundedCorner, NULL, NULL);
        XCTAssertTrue(result.decoded);
        XCTAssertEqualObjects(result.text, text);
    }
    if (squareCorner != NULL) { CGImageRelease(squareCorner); }
    if (roundedCorner != NULL) { CGImageRelease(roundedCorner); }
    if (softCorner != NULL) { CGImageRelease(softCorner); }

    // 非有限圆角值应被参数校验拒绝。
    style.logoCornerRadius = NAN;
    error = nil;
    CGImageRef invalid = QCQRCreateConfiguredStyleImage(text, &opts, style, logo, &error);
    XCTAssertTrue(invalid == NULL);
    if (invalid != NULL) { CGImageRelease(invalid); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);
    CGImageRelease(logo);
}

- (void)testConfiguredStyleRejectsNonFiniteFillParameters {
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.pixelSize = 300;
    NSError *error = nil;
    CGImageRef image = NULL;

    QCQRCodeStyle style = QCQRCodeStylePreset(@"classic");
    style.backgroundFill = QCQRColorFillGradient(QCQRColorMake(1, 0, 0, 1), QCQRColorMake(0, 0, 1, 1), NAN);
    image = QCQRCreateConfiguredStyleImage(@"HELLO EDGE", &opts, style, NULL, &error);
    XCTAssertTrue(image == NULL);
    if (image != NULL) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);

    style = QCQRCodeStylePreset(@"classic");
    style.customEyeColors = YES;
    style.eyeFrameFill = QCQRColorFillGradient(QCQRColorMake(1, 0, 0, 1), QCQRColorMake(0, 0, 1, 1), NAN);
    error = nil;
    image = QCQRCreateConfiguredStyleImage(@"HELLO EDGE", &opts, style, NULL, &error);
    XCTAssertTrue(image == NULL);
    if (image != NULL) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);

    style = QCQRCodeStylePreset(@"classic");
    style.customEyeColors = YES;
    style.eyeBallFill = QCQRColorFillGradient(QCQRColorMake(1, 0, 0, 1), QCQRColorMake(0, 0, 1, 1), NAN);
    error = nil;
    image = QCQRCreateConfiguredStyleImage(@"HELLO EDGE", &opts, style, NULL, &error);
    XCTAssertTrue(image == NULL);
    if (image != NULL) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);

    style = QCQRCodeStylePreset(@"classic");
    style.dotFill = QCQRColorFillGradient(QCQRColorMake(NAN, 0, 0, 1), QCQRColorMake(0, 0, 1, 1), 0);
    error = nil;
    image = QCQRCreateConfiguredStyleImage(@"HELLO EDGE", &opts, style, NULL, &error);
    XCTAssertTrue(image == NULL);
    if (image != NULL) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);

    style = QCQRCodeStylePreset(@"classic");
    style.logoBackgroundColor = QCQRColorMake(1, 1, 1, NAN);
    error = nil;
    image = QCQRCreateConfiguredStyleImage(@"HELLO EDGE", &opts, style, NULL, &error);
    XCTAssertTrue(image == NULL);
    if (image != NULL) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);
}

- (void)testConfiguredStyleExtendedShapesFillsAndImages {
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.pixelSize = 480;
    opts.errorCorrectionLevel = QCQRErrorCorrectionLevelM;
    NSString *text = @"https://caroltech.cn/styles/extended?x=1";
    NSArray<NSNumber *> *modules = @[
        @(QCQRModuleShapeSquare), @(QCQRModuleShapeRounded), @(QCQRModuleShapeLiquid),
        @(QCQRModuleShapeLiquidRound), @(QCQRModuleShapeStripe), @(QCQRModuleShapeHStripe),
        @(QCQRModuleShapeVStripe), @(QCQRModuleShapeTile), @(QCQRModuleShapeCircle),
        @(QCQRModuleShapeDotSmall), @(QCQRModuleShapeStar), @(QCQRModuleShapeStarThin),
        @(QCQRModuleShapeGrid), @(QCQRModuleShapeDiamond), @(QCQRModuleShapeDotSquare),
        @(QCQRModuleShapeBar),
    ];
    for (NSNumber *num in modules) {
        QCQRCodeStyle style = QCQRCodeStyleDefault();
        style.moduleShape = (QCQRModuleShape)num.integerValue;
        NSError *error = nil;
        CGImageRef image = QCQRCreateConfiguredStyleImage(text, &opts, style, NULL, &error);
        XCTAssertTrue(image != NULL, @"module=%ld error=%@", (long)num.integerValue, error);
        if (image == NULL) { continue; }
        QCQRResult *result = QCQRDecode(image, NULL, NULL);
        XCTAssertTrue(result.decoded, @"module=%ld should decode", (long)num.integerValue);
        XCTAssertEqualObjects(result.text, text, @"module=%ld", (long)num.integerValue);
        CGImageRelease(image);
    }

    // 13 种码眼组合（与 Python EYE_STYLE_PRESETS 顺序一致）。
    NSArray<NSArray<NSNumber *> *> *eyes = @[
        @[@(QCQREyeShapeSquare), @(QCQREyeShapeSquare)],
        @[@(QCQREyeShapeRounded), @(QCQREyeShapeCircle)],
        @[@(QCQREyeShapeRoundedBold), @(QCQREyeShapeRoundedBold)],
        @[@(QCQREyeShapeRoundedMedium), @(QCQREyeShapeRoundedMedium)],
        @[@(QCQREyeShapeRoundedThin), @(QCQREyeShapeRoundedThin)],
        @[@(QCQREyeShapeCircleBold), @(QCQREyeShapeCircleBold)],
        @[@(QCQREyeShapeCircleThin), @(QCQREyeShapeCircleThin)],
        @[@(QCQREyeShapeCircleBold), @(QCQREyeShapeDiamond)],
        @[@(QCQREyeShapeCircleBold), @(QCQREyeShapeStar)],
        @[@(QCQREyeShapeBubble), @(QCQREyeShapeBubble)],
        @[@(QCQREyeShapeEye), @(QCQREyeShapeEye)],
        @[@(QCQREyeShapeSingleRounded), @(QCQREyeShapeSingleRounded)],
        @[@(QCQREyeShapeFourEye), @(QCQREyeShapeFourEye)],
    ];
    for (NSUInteger i = 0; i < eyes.count; i++) {
        QCQRCodeStyle style = QCQRCodeStyleDefault();
        style.eyeFrameShape = (QCQREyeShape)eyes[i][0].integerValue;
        style.eyeBallShape = (QCQREyeShape)eyes[i][1].integerValue;
        NSError *error = nil;
        CGImageRef image = QCQRCreateConfiguredStyleImage(text, &opts, style, NULL, &error);
        XCTAssertTrue(image != NULL, @"eye=%lu error=%@", (unsigned long)i, error);
        if (image == NULL) { continue; }
        QCQRResult *result = QCQRDecode(image, NULL, NULL);
        XCTAssertTrue(result.decoded, @"eye=%lu should decode", (unsigned long)i);
        XCTAssertEqualObjects(result.text, text, @"eye=%lu", (unsigned long)i);
        CGImageRelease(image);
    }

    // 三种新填充模式：对角渐变、径向渐变、14 个内置前景图、自定义前景/背景图。
    QCQRCodeStyle style = QCQRCodeStyleDefault();
    style.moduleShape = QCQRModuleShapeRounded;
    style.eyeFrameShape = QCQREyeShapeRoundedBold;
    style.eyeBallShape = QCQREyeShapeCircleBold;
    style.dotFill = QCQRColorFillGradient(QCQRColorMake(0.0, 0.35, 0.95, 1.0),
                                          QCQRColorMake(0.92, 0.25, 0.45, 1.0), 135.0);
    style.backgroundFill = QCQRColorFillSolid(QCQRColorMake(1.0, 1.0, 1.0, 1.0));
    NSError *error = nil;
    CGImageRef image = QCQRCreateConfiguredStyleImage(text, &opts, style, NULL, &error);
    XCTAssertTrue(image != NULL, @"gradient error=%@", error);
    if (image != NULL) {
        QCQRResult *result = QCQRDecode(image, NULL, NULL);
        XCTAssertTrue(result.decoded, @"diagonal gradient should decode");
        XCTAssertEqualObjects(result.text, text);
        CGImageRelease(image);
    }

    style.dotFill = QCQRColorFillRadialGradient(QCQRColorMake(0.95, 0.30, 0.05, 1.0),
                                                QCQRColorMake(0.15, 0.05, 0.35, 1.0));
    image = QCQRCreateConfiguredStyleImage(text, &opts, style, NULL, &error);
    XCTAssertTrue(image != NULL, @"radial error=%@", error);
    if (image != NULL) {
        QCQRResult *result = QCQRDecode(image, NULL, NULL);
        XCTAssertTrue(result.decoded, @"radial gradient should decode");
        CGImageRelease(image);
    }

    for (NSInteger pattern = 0; pattern < 14; pattern++) {
        QCQRCodeStyle pstyle = QCQRCodeStyleDefault();
        pstyle.dotFill = QCQRColorFillImage(pattern, QCQRColorMake(0.15, 0.25, 0.85, 1.0));
        pstyle.backgroundFill = QCQRColorFillSolid(QCQRColorMake(1.0, 1.0, 1.0, 1.0));
        image = QCQRCreateConfiguredStyleImage(text, &opts, pstyle, NULL, &error);
        XCTAssertTrue(image != NULL, @"pattern=%ld error=%@", (long)pattern, error);
        if (image == NULL) { continue; }
        QCQRResult *result = QCQRDecode(image, NULL, NULL);
        XCTAssertTrue(result.decoded, @"pattern=%ld should decode", (long)pattern);
        CGImageRelease(image);
    }

    // 自定义前景图（纯蓝渐变纹理）与自定义背景图。
    uint8_t buf[64 * 64 * 4];
    for (int y = 0; y < 64; y++) {
        for (int x = 0; x < 64; x++) {
            size_t o = ((size_t)y * 64 + (size_t)x) * 4;
            buf[o + 0] = (uint8_t)(30 + x * 2);
            buf[o + 1] = (uint8_t)(70 + y);
            buf[o + 2] = 210;
            buf[o + 3] = 255;
        }
    }
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef bctx = CGBitmapContextCreate(buf, 64, 64, 8, 64 * 4, space,
                                              (CGBitmapInfo)kCGImageAlphaPremultipliedLast | (CGBitmapInfo)kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    CGImageRef customFill = bctx ? CGBitmapContextCreateImage(bctx) : NULL;
    if (bctx) { CGContextRelease(bctx); }
    XCTAssertTrue(customFill != NULL);
    if (customFill) {
        QCQRCodeStyle istyle = QCQRCodeStyleDefault();
        istyle.dotFill = QCQRColorFillImage(-1, QCQRColorMake(0.2, 0.3, 0.9, 1.0));
        image = QCQRCreateConfiguredStyleImageWithFillImages(text, &opts, istyle, NULL, customFill, NULL, &error);
        XCTAssertTrue(image != NULL, @"custom fill error=%@", error);
        if (image != NULL) {
            QCQRResult *result = QCQRDecode(image, NULL, NULL);
            XCTAssertTrue(result.decoded, @"custom fill should decode");
            CGImageRelease(image);
        }
        CGImageRelease(customFill);
    }

    // 非法内置图案下标返回参数错误。
    QCQRCodeStyle badStyle = QCQRCodeStyleDefault();
    badStyle.dotFill = QCQRColorFillImage(14, QCQRColorMake(0, 0, 0, 1));
    error = nil;
    image = QCQRCreateConfiguredStyleImage(@"BAD PATTERN", &opts, badStyle, NULL, &error);
    XCTAssertTrue(image == NULL);
    if (image != NULL) { CGImageRelease(image); }
    XCTAssertEqual(error.code, QCoreErrorInvalidArgument);
}

- (void)testMixedModeEmojiAndLongMixedText {
    NSArray<NSString *> *texts = @[
        @"订单12345678901234567890/ABC-999999999999/😀😃😄",
        @"12345678901234567890混合文本ABC-12345678901234567890",
        @"日本語のテキストと12345678901234567890とABCXYZ-9876543210",
    ];
    for (NSString *text in texts) {
        QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
        opts.errorCorrectionLevel = QCQRErrorCorrectionLevelQ;
        opts.pixelSize = 640;
        QCQRResult *result = [self roundTripText:text options:&opts];
        XCTAssertNotNil(result, @"text=%@", text);
        XCTAssertEqualObjects(result.text, text, @"text=%@", text);
    }
}


- (void)testConfiguredStyleEyeCornerOrientationMatchesReference {
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.version = 1;
    opts.quietZone = 0;
    opts.pixelSize = 588; // 21 模块 × 28 px，无画布偏移
    opts.errorCorrectionLevel = QCQRErrorCorrectionLevelM;
    const int cell = 28;
    const int dim = 21;

    NSDictionary<NSString *, NSArray<NSNumber *> *> *shapes = @{
        @"eye": @[@(QCQREyeShapeEye), @(QCQREyeShapeEye)],
        @"bubble": @[@(QCQREyeShapeBubble), @(QCQREyeShapeBubble)],
        @"single": @[@(QCQREyeShapeSingleRounded), @(QCQREyeShapeSingleRounded)],
    };
    NSDictionary<NSString *, NSDictionary<NSString *, NSArray<NSNumber *> *> *> *expectations = @{
        // 每个码眼从左到右、从上到下检查四角是否尖角（1=尖角，0=圆角）。
        @"eye": @{
            @"0,0": @[@1, @0, @1, @0],
            [NSString stringWithFormat:@"0,%d", dim - 7]: @[@0, @1, @0, @1],
            [NSString stringWithFormat:@"%d,0", dim - 7]: @[@0, @1, @0, @1],
        },
        @"bubble": @{
            @"0,0": @[@0, @1, @0, @0],
            [NSString stringWithFormat:@"0,%d", dim - 7]: @[@1, @0, @0, @0],
            [NSString stringWithFormat:@"%d,0", dim - 7]: @[@0, @0, @1, @0],
        },
        @"single": @{
            @"0,0": @[@0, @1, @1, @1],
            [NSString stringWithFormat:@"0,%d", dim - 7]: @[@1, @0, @1, @1],
            [NSString stringWithFormat:@"%d,0", dim - 7]: @[@1, @1, @1, @0],
        },
    };
    NSArray<NSString *> *cornerNames = @[@"TL", @"TR", @"BR", @"BL"];

    for (NSString *key in shapes) {
        QCQRCodeStyle style = QCQRCodeStyleDefault();
        style.moduleShape = QCQRModuleShapeSquare;
        style.eyeFrameShape = (QCQREyeShape)shapes[key][0].integerValue;
        style.eyeBallShape = (QCQREyeShape)shapes[key][1].integerValue;
        NSError *error = nil;
        CGImageRef image = QCQRCreateConfiguredStyleImage(@"HELLO", &opts, style, NULL, &error);
        XCTAssertTrue(image != NULL, @"%@ error=%@", key, error);
        if (image == NULL) { continue; }
        size_t stride = CGImageGetBytesPerRow(image);
        CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(image));
        XCTAssertTrue(data != NULL, @"%@ data", key);
        if (data != NULL) {
            const unsigned char *buf = CFDataGetBytePtr(data);
            CGSize eyeDims[3] = {CGSizeMake(0, 0), CGSizeMake(0, dim - 7), CGSizeMake(dim - 7, 0)};
            for (int e = 0; e < 3; e++) {
                int ec = (int)eyeDims[e].width, er = (int)eyeDims[e].height;
                int x0 = ec * cell, y0 = er * cell, side = 7 * cell;
                NSArray<NSNumber *> *expected = expectations[key]
                    [[NSString stringWithFormat:@"%d,%d", er, ec]];
                XCTAssertNotNil(expected, @"%@ eye %d,%d", key, er, ec);
                for (int c = 0; c < 4; c++) {
                    BOOL sharp = YES;
                    int gapA = side, gapB = side;
                    for (int axis = 0; axis < 2; axis++) {
                        int gap = side;
                        for (int i = 0; i < side; i++) {
                            int px = x0, py = y0;
                            if (c == 0) { px = x0 + (axis == 0 ? i : 0); py = y0 + (axis == 1 ? i : 0); }
                            else if (c == 1) { px = x0 + side - 1 - (axis == 0 ? i : 0); py = y0 + (axis == 1 ? i : 0); }
                            else if (c == 2) { px = x0 + side - 1 - (axis == 0 ? i : 0); py = y0 + side - 1 - (axis == 1 ? i : 0); }
                            else { px = x0 + (axis == 0 ? i : 0); py = y0 + side - 1 - (axis == 1 ? i : 0); }
                            const unsigned char *p = buf + (size_t)py * stride + (size_t)px * 4;
                            if (p[0] < 200) { gap = i; break; }
                        }
                        if (axis == 0) { gapA = gap; } else { gapB = gap; }
                        if (gap > 2) { sharp = NO; }
                    }
                    XCTAssertEqual(sharp, expected[c].boolValue, @"%@ eye=%d,%d corner=%@ gaps=%d,%d",
                                   key, er, ec, cornerNames[c], gapA, gapB);
                }
            }
            CFRelease(data);
        }
        CGImageRelease(image);
    }
}

@end
