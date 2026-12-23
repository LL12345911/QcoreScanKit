//
//  QCGenerationTests.m
//  QCoreTests
//
//  OneD / TwoD 图片生成 API 测试：码制覆盖、生成→解码回读、PNG 数据与文件写出、错误语义。
//

#import <XCTest/XCTest.h>
#import <CoreGraphics/CoreGraphics.h>
#import "QC1D.h"
#import "QC2D.h"

/// 生成临时 PNG 文件路径。
/// @param name 文件名。
/// @return 返回临时目录下的绝对路径。
static NSString *QCTestTempPNGPath(NSString *name) {
    return [NSTemporaryDirectory() stringByAppendingPathComponent:name];
}

/// 校验 PNG 文件头。
/// @param data PNG 数据。
/// @return 是合法 PNG 文件头返回 YES。
static BOOL QCTestIsPNGData(NSData *data) {
    static const uint8_t signature[8] = {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A};
    if (data.length < sizeof(signature)) {
        return NO;
    }
    return memcmp(data.bytes, signature, sizeof(signature)) == 0;
}

/// 解码单张 OneD 生成图并返回结果。
/// @param image 待解码图像。
/// @param symbology 目标码制。
/// @param error 错误输出。
/// @return 解码结果；失败返回 nil。
static QC1DResult *QCTestDecode1D(CGImageRef image, QC1DBarcodeType symbology, NSError **error) {
    QC1DOptions options = QC1DOptionsDefault();
    options.multi = NO;
    options.maxResults = 1;
    options.timeBudgetMs = 0;
    options.enabledTypes = (QC1DBarcodeTypeMask)(1UL << (NSUInteger)(symbology - 1));
    return QC1DDecode(image, &options, error);
}

/// 解码单张 TwoD 生成图并返回结果。
/// @param image 待解码图像。
/// @param symbology 目标码制。
/// @param error 错误输出。
/// @return 解码结果；失败返回 nil。
static QC2DResult *QCTestDecode2D(CGImageRef image, QC2DBarcodeType symbology, NSError **error) {
    QC2DOptions options = QC2DOptionsDefault();
    options.multi = NO;
    options.maxResults = 1;
    options.timeBudgetMs = 0;
    options.enabledTypes = (NSUInteger)1 << (NSUInteger)(symbology - 1);
    return QC2DDecode(image, &options, error);
}

@interface QCGenerationTests : XCTestCase
@end

@implementation QCGenerationTests

#pragma mark - OneD

- (void)testOneDDefaultOptions {
    QC1DGenerateOptions options = QC1DGenerateOptionsDefault();
    XCTAssertEqual(options.quietZone, 10);
    XCTAssertEqual(options.moduleWidth, 2);
    XCTAssertEqual(options.height, 80);
}

- (void)testOneDEAN13GenerateAndDecode {
    NSError *error = nil;
    CGImageRef image = QC1DCreateImage(@"690123456789", QC1DBarcodeTypeEAN13, NULL, &error);
    XCTAssertNotEqual(image, NULL, @"%@", error);
    if (!image) {
        return;
    }
    NSError *decodeError = nil;
    QC1DResult *result = QCTestDecode1D(image, QC1DBarcodeTypeEAN13, &decodeError);
    XCTAssertNotNil(result, @"%@", decodeError);
    XCTAssertEqualObjects(result.text, @"6901234567892");
    XCTAssertEqual(result.symbology, QC1DBarcodeTypeEAN13);
    CGImageRelease(image);
}

- (void)testOneDUPCAWithChecksumGenerateAndDecode {
    NSError *error = nil;
    CGImageRef image = QC1DCreateImage(@"03600029145", QC1DBarcodeTypeUPCA, NULL, &error);
    XCTAssertNotEqual(image, NULL, @"%@", error);
    if (!image) {
        return;
    }
    NSError *decodeError = nil;
    QC1DResult *result = QCTestDecode1D(image, QC1DBarcodeTypeUPCA, &decodeError);
    XCTAssertNotNil(result, @"%@", decodeError);
    XCTAssertEqualObjects(result.text, @"036000291452");
    CGImageRelease(image);
}

- (void)testOneDCode128GenerateAndDecode {
    NSError *error = nil;
    CGImageRef image = QC1DCreateImage(@"Hello-128!", QC1DBarcodeTypeCode128, NULL, &error);
    XCTAssertNotEqual(image, NULL, @"%@", error);
    if (!image) {
        return;
    }
    NSError *decodeError = nil;
    QC1DResult *result = QCTestDecode1D(image, QC1DBarcodeTypeCode128, &decodeError);
    XCTAssertNotNil(result, @"%@", decodeError);
    XCTAssertEqualObjects(result.text, @"Hello-128!");
    CGImageRelease(image);
}

- (void)testOneDCode39GenerateAndDecode {
    NSError *error = nil;
    CGImageRef image = QC1DCreateImage(@"code39-123", QC1DBarcodeTypeCode39, NULL, &error);
    XCTAssertNotEqual(image, NULL, @"%@", error);
    if (!image) {
        return;
    }
    NSError *decodeError = nil;
    QC1DResult *result = QCTestDecode1D(image, QC1DBarcodeTypeCode39, &decodeError);
    XCTAssertNotNil(result, @"%@", decodeError);
    XCTAssertEqualObjects(result.text, @"CODE39-123");
    CGImageRelease(image);
}

- (void)testOneDITFGenerateAndDecode {
    NSError *error = nil;
    CGImageRef image = QC1DCreateImage(@"123456", QC1DBarcodeTypeITF, NULL, &error);
    XCTAssertNotEqual(image, NULL, @"%@", error);
    if (!image) {
        return;
    }
    NSError *decodeError = nil;
    QC1DResult *result = QCTestDecode1D(image, QC1DBarcodeTypeITF, &decodeError);
    XCTAssertNotNil(result, @"%@", decodeError);
    XCTAssertEqualObjects(result.text, @"123456");
    CGImageRelease(image);

    // 13 位自动补 ITF-14 校验位。
    error = nil;
    CGImageRef itf14 = QC1DCreateImage(@"1234567890123", QC1DBarcodeTypeITF, NULL, &error);
    XCTAssertNotEqual(itf14, NULL, @"%@", error);
    if (itf14) {
        decodeError = nil;
        QC1DResult *itf14Result = QCTestDecode1D(itf14, QC1DBarcodeTypeITF, &decodeError);
        XCTAssertNotNil(itf14Result, @"%@", decodeError);
        XCTAssertEqualObjects(itf14Result.text, @"12345678901231");
        CGImageRelease(itf14);
    }
}

- (void)testOneDCodabarGenerateAndDecode {
    NSError *error = nil;
    CGImageRef image = QC1DCreateImage(@"12345-67", QC1DBarcodeTypeCodabar, NULL, &error);
    XCTAssertNotEqual(image, NULL, @"%@", error);
    if (!image) {
        return;
    }
    NSError *decodeError = nil;
    QC1DResult *result = QCTestDecode1D(image, QC1DBarcodeTypeCodabar, &decodeError);
    XCTAssertNotNil(result, @"%@", decodeError);
    XCTAssertEqualObjects(result.text, @"12345-67");
    CGImageRelease(image);

    // 自带起止符时，解码输出不含起止符。
    error = nil;
    CGImageRef withGuards = QC1DCreateImage(@"A12345B", QC1DBarcodeTypeCodabar, NULL, &error);
    XCTAssertNotEqual(withGuards, NULL, @"%@", error);
    if (withGuards) {
        decodeError = nil;
        QC1DResult *guardResult = QCTestDecode1D(withGuards, QC1DBarcodeTypeCodabar, &decodeError);
        XCTAssertNotNil(guardResult, @"%@", decodeError);
        XCTAssertEqualObjects(guardResult.text, @"12345");
        CGImageRelease(withGuards);
    }
}

- (void)testOneDGenerateOptionsEffect {
    QC1DGenerateOptions options = QC1DGenerateOptionsDefault();
    options.quietZone = 4;
    options.moduleWidth = 3;
    options.height = 40;
    NSError *error = nil;
    CGImageRef image = QC1DCreateImage(@"690123456789", QC1DBarcodeTypeEAN13, &options, &error);
    XCTAssertNotEqual(image, NULL, @"%@", error);
    if (!image) {
        return;
    }
    // EAN-13 共 95 模块，加两侧静区 8 模块 => 103 * 3 像素。
    XCTAssertEqual(CGImageGetWidth(image), (size_t)((95 + 8) * 3));
    XCTAssertEqual(CGImageGetHeight(image), (size_t)40);
    CGImageRelease(image);
}

- (void)testOneDPNGDataAndFileWrite {
    QC1DGenerateOptions options = QC1DGenerateOptionsDefault();
    options.moduleWidth = 3;
    options.height = 60;
    NSError *error = nil;
    NSData *png = QC1DGeneratePNGData(@"690123456789", QC1DBarcodeTypeEAN13, &options, &error);
    XCTAssertNotNil(png, @"%@", error);
    XCTAssertTrue(QCTestIsPNGData(png));

    NSString *path = QCTestTempPNGPath(@"qctest_oned_ean13.png");
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    error = nil;
    XCTAssertTrue(QC1DWritePNGDataToFile(@"690123456789", QC1DBarcodeTypeEAN13, path, &options, &error), @"%@", error);
    NSData *fileData = [NSData dataWithContentsOfFile:path];
    XCTAssertNotNil(fileData);
    XCTAssertTrue(QCTestIsPNGData(fileData));
    XCTAssertEqualObjects(fileData, png);
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

- (void)testOneDErrorCases {
    NSError *error = nil;
    XCTAssertEqual(QC1DCreateImage(@"", QC1DBarcodeTypeEAN13, NULL, &error), NULL);
    XCTAssertEqual(error.code, QC1DErrorEncodeInvalidText);

    error = nil;
    XCTAssertEqual(QC1DCreateImage(@"6901234567890", QC1DBarcodeTypeEAN13, NULL, &error), NULL);
    XCTAssertEqual(error.code, QC1DErrorEncodeInvalidText);

    error = nil;
    XCTAssertEqual(QC1DCreateImage(@"12345", QC1DBarcodeTypeITF, NULL, &error), NULL);
    XCTAssertEqual(error.code, QC1DErrorEncodeInvalidText);

    error = nil;
    XCTAssertEqual(QC1DCreateImage(@"中文", QC1DBarcodeTypeCode128, NULL, &error), NULL);
    XCTAssertEqual(error.code, QC1DErrorEncodeInvalidText);

    error = nil;
    NSMutableString *tooLong = [NSMutableString string];
    for (int i = 0; i < 161; i++) {
        [tooLong appendString:@"A"];
    }
    XCTAssertEqual(QC1DCreateImage(tooLong, QC1DBarcodeTypeCode128, NULL, &error), NULL);
    XCTAssertEqual(error.code, QC1DErrorEncodeTooLong);

    error = nil;
    XCTAssertEqual(QC1DCreateImage(@"690123456789", (QC1DBarcodeType)999, NULL, &error), NULL);
    XCTAssertEqual(error.code, QC1DErrorInvalidArgument);

    QC1DGenerateOptions options = QC1DGenerateOptionsDefault();
    options.moduleWidth = 0;
    error = nil;
    XCTAssertEqual(QC1DCreateImage(@"690123456789", QC1DBarcodeTypeEAN13, &options, &error), NULL);
    XCTAssertEqual(error.code, QC1DErrorInvalidArgument);

    options = QC1DGenerateOptionsDefault();
    options.quietZone = -1;
    error = nil;
    XCTAssertEqual(QC1DCreateImage(@"690123456789", QC1DBarcodeTypeEAN13, &options, &error), NULL);
    XCTAssertEqual(error.code, QC1DErrorInvalidArgument);

    options = QC1DGenerateOptionsDefault();
    options.height = 0;
    error = nil;
    XCTAssertEqual(QC1DCreateImage(@"690123456789", QC1DBarcodeTypeEAN13, &options, &error), NULL);
    XCTAssertEqual(error.code, QC1DErrorInvalidArgument);

    error = nil;
    XCTAssertFalse(QC1DWritePNGDataToFile(@"690123456789", QC1DBarcodeTypeEAN13, @"", NULL, &error));
    XCTAssertEqual(error.code, QC1DErrorInvalidArgument);

    NSString *badPath = @"/nonexistent_qctest_dir/qctest.png";
    error = nil;
    XCTAssertFalse(QC1DWritePNGDataToFile(@"690123456789", QC1DBarcodeTypeEAN13, badPath, NULL, &error));
    XCTAssertEqual(error.code, QC1DErrorImageWrite);
}

#pragma mark - TwoD

- (void)testTwoDDefaultOptions {
    QC2DGenerateOptions options = QC2DGenerateOptionsDefault();
    XCTAssertEqual(options.scale, 4);
    XCTAssertEqual(options.quietZone, 4);
}

- (void)testTwoDPDF417GenerateAndDecode {
    NSError *error = nil;
    NSString *text = @"HELLO PDF417 中文 123 https://example.com/path?code=021QPGLS&id=3572";
    CGImageRef image = QC2DCreateImage(text, QC2DBarcodeTypePDF417, NULL, &error);
    XCTAssertNotEqual(image, NULL, @"%@", error);
    if (!image) {
        return;
    }
    NSError *decodeError = nil;
    QC2DResult *result = QCTestDecode2D(image, QC2DBarcodeTypePDF417, &decodeError);
    XCTAssertNotNil(result, @"%@", decodeError);
    XCTAssertEqualObjects(result.text, text);
    XCTAssertEqual(result.symbology, QC2DBarcodeTypePDF417);
    CGImageRelease(image);
}

- (void)testTwoDAztecGenerateAndDecode {
    NSError *error = nil;
    NSString *text = @"HELLO AZTEC 中文 123";
    CGImageRef image = QC2DCreateImage(text, QC2DBarcodeTypeAztec, NULL, &error);
    XCTAssertNotEqual(image, NULL, @"%@", error);
    if (!image) {
        return;
    }
    NSError *decodeError = nil;
    QC2DResult *result = QCTestDecode2D(image, QC2DBarcodeTypeAztec, &decodeError);
    XCTAssertNotNil(result, @"%@", decodeError);
    XCTAssertEqualObjects(result.text, text);
    XCTAssertEqual(result.symbology, QC2DBarcodeTypeAztec);
    CGImageRelease(image);
}

- (void)testTwoDDataMatrixStandardSizesGenerateAndDecode {
    // 覆盖 10×10 至 52×52 全部标准正方形符号（含 52×52 双 RS 块交错）。
    NSArray<NSNumber *> *lengths = @[@2, @5, @8, @12, @18, @22, @30, @36,
                                     @44, @62, @80, @100, @130, @160, @190];
    for (NSNumber *lengthObj in lengths) {
        NSUInteger length = lengthObj.unsignedIntegerValue;
        NSMutableString *text = [NSMutableString stringWithCapacity:length];
        for (NSUInteger i = 0; i < length; i++) {
            [text appendFormat:@"%c", (char)('A' + (i % 26))];
        }
        NSError *error = nil;
        CGImageRef image = QC2DCreateImage(text, QC2DBarcodeTypeDataMatrix, NULL, &error);
        XCTAssertNotEqual(image, NULL, @"len=%lu %@", (unsigned long)length, error);
        if (!image) {
            continue;
        }
        NSError *decodeError = nil;
        QC2DResult *result = QCTestDecode2D(image, QC2DBarcodeTypeDataMatrix, &decodeError);
        XCTAssertNotNil(result, @"len=%lu %@", (unsigned long)length, decodeError);
        XCTAssertEqualObjects(result.text, text, @"len=%lu", (unsigned long)length);
        CGImageRelease(image);
    }
}

- (void)testTwoDDataMatrixChineseGenerateAndDecode {
    NSError *error = nil;
    NSString *text = @"中文测试";
    CGImageRef image = QC2DCreateImage(text, QC2DBarcodeTypeDataMatrix, NULL, &error);
    XCTAssertNotEqual(image, NULL, @"%@", error);
    if (!image) {
        return;
    }
    NSError *decodeError = nil;
    QC2DResult *result = QCTestDecode2D(image, QC2DBarcodeTypeDataMatrix, &decodeError);
    XCTAssertNotNil(result, @"%@", decodeError);
    XCTAssertEqualObjects(result.text, text);
    CGImageRelease(image);
}

- (void)testTwoDGenerateOptionsEffect {
    QC2DGenerateOptions options = QC2DGenerateOptionsDefault();
    options.scale = 6;
    options.quietZone = 2;
    NSError *error = nil;
    CGImageRef image = QC2DCreateImage(@"HI", QC2DBarcodeTypeDataMatrix, &options, &error);
    XCTAssertNotEqual(image, NULL, @"%@", error);
    if (!image) {
        return;
    }
    // "HI" 使用 10×10 符号，(10 + 2*2) * 6 = 84。
    XCTAssertEqual(CGImageGetWidth(image), (size_t)84);
    XCTAssertEqual(CGImageGetHeight(image), (size_t)84);
    CGImageRelease(image);
}

- (void)testTwoDPNGDataAndFileWrite {
    QC2DGenerateOptions options = QC2DGenerateOptionsDefault();
    options.scale = 3;
    options.quietZone = 3;
    NSError *error = nil;
    NSData *png = QC2DGeneratePNGData(@"HELLO DM", QC2DBarcodeTypeDataMatrix, &options, &error);
    XCTAssertNotNil(png, @"%@", error);
    XCTAssertTrue(QCTestIsPNGData(png));

    NSString *path = QCTestTempPNGPath(@"qctest_twod_dm.png");
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    error = nil;
    XCTAssertTrue(QC2DWritePNGDataToFile(@"HELLO DM", QC2DBarcodeTypeDataMatrix, path, &options, &error), @"%@", error);
    NSData *fileData = [NSData dataWithContentsOfFile:path];
    XCTAssertNotNil(fileData);
    XCTAssertTrue(QCTestIsPNGData(fileData));
    XCTAssertEqualObjects(fileData, png);

    NSString *aztecPath = QCTestTempPNGPath(@"qctest_twod_aztec.png");
    [[NSFileManager defaultManager] removeItemAtPath:aztecPath error:nil];
    error = nil;
    XCTAssertTrue(QC2DWritePNGDataToFile(@"AZTEC-PNG", QC2DBarcodeTypeAztec, aztecPath, NULL, &error), @"%@", error);
    XCTAssertNotNil([NSData dataWithContentsOfFile:aztecPath]);

    NSString *pdfPath = QCTestTempPNGPath(@"qctest_twod_pdf417.png");
    [[NSFileManager defaultManager] removeItemAtPath:pdfPath error:nil];
    error = nil;
    XCTAssertTrue(QC2DWritePNGDataToFile(@"PDF417-PNG", QC2DBarcodeTypePDF417, pdfPath, NULL, &error), @"%@", error);
    XCTAssertNotNil([NSData dataWithContentsOfFile:pdfPath]);

    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:aztecPath error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:pdfPath error:nil];
}

- (void)testTwoDErrorCases {
    NSError *error = nil;
    XCTAssertEqual(QC2DCreateImage(@"", QC2DBarcodeTypeDataMatrix, NULL, &error), NULL);
    XCTAssertEqual(error.code, QC2DErrorEncodeInvalidText);

    error = nil;
    XCTAssertEqual(QC2DCreateImage(@"HELLO", (QC2DBarcodeType)999, NULL, &error), NULL);
    XCTAssertEqual(error.code, QC2DErrorInvalidArgument);

    error = nil;
    XCTAssertEqual(QC2DCreateImage(@"HELLO", QC2DBarcodeTypeUnknown, NULL, &error), NULL);
    XCTAssertEqual(error.code, QC2DErrorInvalidArgument);

    // 205 个大写字符超出 Data Matrix 52×52 ASCII 容量。
    NSMutableString *tooLong = [NSMutableString stringWithCapacity:205];
    for (int i = 0; i < 205; i++) {
        [tooLong appendString:@"A"];
    }
    error = nil;
    XCTAssertEqual(QC2DCreateImage(tooLong, QC2DBarcodeTypeDataMatrix, NULL, &error), NULL);
    XCTAssertEqual(error.code, QC2DErrorEncodeTooLong);

    QC2DGenerateOptions options = QC2DGenerateOptionsDefault();
    options.scale = 0;
    error = nil;
    XCTAssertEqual(QC2DCreateImage(@"HELLO", QC2DBarcodeTypeDataMatrix, &options, &error), NULL);
    XCTAssertEqual(error.code, QC2DErrorInvalidArgument);

    options = QC2DGenerateOptionsDefault();
    options.scale = 33;
    error = nil;
    XCTAssertEqual(QC2DCreateImage(@"HELLO", QC2DBarcodeTypeDataMatrix, &options, &error), NULL);
    XCTAssertEqual(error.code, QC2DErrorInvalidArgument);

    options = QC2DGenerateOptionsDefault();
    options.quietZone = -1;
    error = nil;
    XCTAssertEqual(QC2DCreateImage(@"HELLO", QC2DBarcodeTypeDataMatrix, &options, &error), NULL);
    XCTAssertEqual(error.code, QC2DErrorInvalidArgument);

    options = QC2DGenerateOptionsDefault();
    options.quietZone = 65;
    error = nil;
    XCTAssertEqual(QC2DCreateImage(@"HELLO", QC2DBarcodeTypeDataMatrix, &options, &error), NULL);
    XCTAssertEqual(error.code, QC2DErrorInvalidArgument);

    error = nil;
    XCTAssertFalse(QC2DWritePNGDataToFile(@"HELLO", QC2DBarcodeTypeDataMatrix, @"", NULL, &error));
    XCTAssertEqual(error.code, QC2DErrorInvalidArgument);

    NSString *badPath = @"/nonexistent_qctest_dir/qctest2d.png";
    error = nil;
    XCTAssertFalse(QC2DWritePNGDataToFile(@"HELLO", QC2DBarcodeTypeDataMatrix, badPath, NULL, &error));
    XCTAssertEqual(error.code, QC2DErrorImageWrite);
}

@end
