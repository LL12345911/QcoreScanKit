//
//  QCQRCodecTests.m
//  QCoreTests
//
//  二维码图片编解码 API 测试：多模式生成、纠错等级、版本、PNG 数据解码与错误处理。
//

#import <XCTest/XCTest.h>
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

@end
