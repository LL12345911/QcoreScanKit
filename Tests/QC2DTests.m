//
//  QC2DTests.m
//  QC2DTests
//
//  TwoD 二维码模块测试：公开选项、错误语义、结果模型与 PDF417 / Data Matrix / Aztec 解码用例。
//

#import <XCTest/XCTest.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreImage/CoreImage.h>
#import <stdlib.h>
#import <string.h>
#import "QC2D.h"
#import "QCDMZXDetector.h"

/// 使用 16x16 Data Matrix 模块矩阵构造带 4 模块白色静区的 96x96 灰度图。
/// @param outWidth 输出图像宽度。
/// @param outHeight 输出图像高度。
/// @return 返回 malloc 分配的灰度缓冲区，调用方 free。
static uint8_t *QCTestCreateDataMatrixGray(int *outWidth, int *outHeight) {
    static const char *const rows[16] = {
        "1010101010101010",
        "1011100100101111",
        "1001011010111100",
        "1110000000011011",
        "1001110110001010",
        "1101000111010011",
        "1110011000010000",
        "1100001101000101",
        "1011101000110100",
        "1000010101110101",
        "1110111101101010",
        "1011111011010001",
        "1000000010101110",
        "1000100011010101",
        "1110110101101010",
        "1111111111111111",
    };
    const int moduleSize = 4;
    const int quiet = 4;
    const int size = (16 + quiet * 2) * moduleSize;
    uint8_t *pixels = (uint8_t *)malloc((size_t)size * (size_t)size);
    if (!pixels) {
        *outWidth = 0;
        *outHeight = 0;
        return NULL;
    }
    memset(pixels, 255, (size_t)size * (size_t)size);
    for (int r = 0; r < 16; r++) {
        for (int c = 0; c < 16; c++) {
            if (rows[r][c] != '1') {
                continue;
            }
            int x0 = (quiet + c) * moduleSize;
            int y0 = (quiet + r) * moduleSize;
            for (int y = y0; y < y0 + moduleSize; y++) {
                memset(pixels + (size_t)y * (size_t)size + (size_t)x0, 0, (size_t)moduleSize);
            }
        }
    }
    *outWidth = size;
    *outHeight = size;
    return pixels;
}


/// 将灰度图按四角点做透视映射，生成带白色背景的目标图；用于验证 ZXing 检测器的几何校正。
/// @param src 源灰度图。
/// @param sw 源宽。
/// @param sh 源高。
/// @param quad 目标图像中的四个角点（左上、右上、右下、左下）。
/// @param dw 目标宽。
/// @param dh 目标高。
/// @return 返回 malloc 分配的目标灰度图；失败返回 NULL。
static uint8_t *QCTestWarpGrayToQuad(const uint8_t *src, int sw, int sh,
                                     const double quad[4][2], int dw, int dh) {
    double A[8][9] = {{0}};
    const double srcPts[4][2] = {{0, 0}, {(double)sw, 0}, {(double)sw, (double)sh}, {0, (double)sh}};
    for (int i = 0; i < 4; i++) {
        double x = quad[i][0], y = quad[i][1];
        double u = srcPts[i][0], v = srcPts[i][1];
        A[2 * i][0] = x; A[2 * i][1] = y; A[2 * i][2] = 1; A[2 * i][6] = -x * u; A[2 * i][7] = -y * u; A[2 * i][8] = u;
        A[2 * i + 1][3] = x; A[2 * i + 1][4] = y; A[2 * i + 1][5] = 1; A[2 * i + 1][6] = -x * v; A[2 * i + 1][7] = -y * v; A[2 * i + 1][8] = v;
    }
    for (int col = 0; col < 8; col++) {
        int pivot = col;
        for (int r = col + 1; r < 8; r++) {
            if (fabs(A[r][col]) > fabs(A[pivot][col])) { pivot = r; }
        }
        if (fabs(A[pivot][col]) < 1e-12) { return NULL; }
        if (pivot != col) {
            for (int c = col; c <= 8; c++) {
                double t = A[col][c]; A[col][c] = A[pivot][c]; A[pivot][c] = t;
            }
        }
        double d = A[col][col];
        for (int c = col; c <= 8; c++) { A[col][c] /= d; }
        for (int r = 0; r < 8; r++) {
            if (r == col) { continue; }
            double f = A[r][col];
            for (int c = col; c <= 8; c++) { A[r][c] -= f * A[col][c]; }
        }
    }
    double m[9];
    for (int i = 0; i < 8; i++) { m[i] = A[i][8]; }
    m[8] = 1.0;
    uint8_t *out = (uint8_t *)malloc((size_t)dw * (size_t)dh);
    if (!out) { return NULL; }
    memset(out, 255, (size_t)dw * (size_t)dh);
    for (int y = 0; y < dh; y++) {
        for (int x = 0; x < dw; x++) {
            double px = x + 0.5, py = y + 0.5;
            int inside = 0;
            for (int i = 0; i < 4; i++) {
                double ax = quad[i][0], ay = quad[i][1];
                double bx = quad[(i + 1) % 4][0], by = quad[(i + 1) % 4][1];
                if (((ay > py) != (by > py)) && (px < (bx - ax) * (py - ay) / (by - ay) + ax)) {
                    inside ^= 1;
                }
            }
            if (!inside) { continue; }
            double den = m[6] * px + m[7] * py + m[8];
            double sx = (m[0] * px + m[1] * py + m[2]) / den;
            double sy = (m[3] * px + m[4] * py + m[5]) / den;
            if (sx < 0) { sx = 0; } else if (sx > sw - 1) { sx = sw - 1; }
            if (sy < 0) { sy = 0; } else if (sy > sh - 1) { sy = sh - 1; }
            int x0 = (int)floor(sx), y0 = (int)floor(sy);
            int x1 = x0 + 1 < sw ? x0 + 1 : x0;
            int y1 = y0 + 1 < sh ? y0 + 1 : y0;
            double fx = sx - x0, fy = sy - y0;
            double v = (src[y0 * sw + x0] * (1 - fx) + src[y0 * sw + x1] * fx) * (1 - fy) +
                       (src[y1 * sw + x0] * (1 - fx) + src[y1 * sw + x1] * fx) * fy;
            out[y * dw + x] = (uint8_t)(v + 0.5);
        }
    }
    return out;
}

/// 由灰度缓冲区创建 CGImage；调用方释放返回的图像。
/// @param gray 灰度像素。
/// @param width 宽度。
/// @param height 高度。
/// @return 返回 CGImage；失败返回 NULL。
static CGImageRef QCTestCreateCGImageFromGray(uint8_t *gray, int width, int height) {
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL,
                                                               gray,
                                                               (size_t)width * (size_t)height,
                                                               NULL);
    CGImageRef image = NULL;
    if (colorSpace && provider) {
        image = CGImageCreate((size_t)width,
                              (size_t)height,
                              8,
                              8,
                              (size_t)width,
                              colorSpace,
                              (CGBitmapInfo)kCGImageAlphaNone,
                              provider,
                              NULL,
                              false,
                              kCGRenderingIntentDefault);
    }
    if (provider) {
        CGDataProviderRelease(provider);
    }
    if (colorSpace) {
        CGColorSpaceRelease(colorSpace);
    }
    return image;
}

/// 使用系统 CoreImage 生成指定码制测试图。
/// @param filterName CI 生成器名称。
/// @param message 载荷文本。
/// @return 返回 CGImage；失败返回 NULL。
static CGImageRef QCTestCreateBarcodeImage(NSString *filterName, NSString *message) {
    CIFilter *filter = [CIFilter filterWithName:filterName];
    if (!filter) {
        return NULL;
    }
    [filter setValue:[message dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
    CIImage *output = filter.outputImage;
    if (!output) {
        return NULL;
    }
    CIContext *context = [CIContext context];
    return [context createCGImage:output fromRect:output.extent];
}

/// 返回码制名称，便于断言。
/// @param type 码制枚举。
/// @return 返回名称。
static NSString *QCTestTypeName(QC2DBarcodeType type) {
    switch (type) {
        case QC2DBarcodeTypePDF417: return @"PDF417";
        case QC2DBarcodeTypeDataMatrix: return @"DataMatrix";
        case QC2DBarcodeTypeAztec: return @"Aztec";
        default: return @"unknown";
    }
}

@interface QC2DTests : XCTestCase
@end

@implementation QC2DTests

- (void)testOptionsDefaultsAndErrorDomain {
    QC2DOptions options = QC2DOptionsDefault();
    XCTAssertFalse(options.multi);
    XCTAssertEqual(options.enabledTypes, (NSUInteger)QC2DBarcodeTypeMaskAll);
    XCTAssertEqual(options.maxResults, 0);
    XCTAssertEqualWithAccuracy(options.timeBudgetMs, 0.0, 1e-9);
    XCTAssertEqualObjects(QC2DErrorDomain, @"com.qcore.2d.error");
}

- (void)testResultModelAndJSONDictionary {
    QC2DQuad quad = {
        .topLeft = {1.0, 2.0},
        .topRight = {11.0, 2.0},
        .bottomRight = {11.0, 8.0},
        .bottomLeft = {1.0, 8.0},
    };
    QC2DResult *result = [[QC2DResult alloc] initWithText:@"HELLO-2D"
                                                 rawBytes:[@"HELLO-2D" dataUsingEncoding:NSUTF8StringEncoding]
                                                symbology:QC2DBarcodeTypeDataMatrix
                                                     quad:quad
                                              orientation:0.0];
    XCTAssertTrue(result.decoded);
    XCTAssertEqualObjects(result.text, @"HELLO-2D");
    XCTAssertEqualObjects(QCTestTypeName(result.symbology), @"DataMatrix");
    QC2DPoint point = [result pointAtIndex:2];
    XCTAssertEqualWithAccuracy(point.x, 11.0, 1e-9);
    XCTAssertEqualWithAccuracy(point.y, 8.0, 1e-9);
    QC2DPoint invalid = [result pointAtIndex:9];
    XCTAssertEqualWithAccuracy(invalid.x, 0.0, 1e-9);
    XCTAssertEqualWithAccuracy(invalid.y, 0.0, 1e-9);
    NSDictionary<NSString *, id> *json = [result jsonDictionary];
    XCTAssertEqualObjects(json[@"text"], @"HELLO-2D");
    XCTAssertEqualObjects(json[@"symbology"], @"DataMatrix");
    XCTAssertEqualObjects(json[@"decoded"], @YES);
    XCTAssertEqual([(NSArray *)json[@"points"] count], (NSUInteger)4);
}

- (void)testNilAndInvalidArguments {
    NSError *error = nil;
    XCTAssertNil(QC2DDecode(NULL, NULL, &error));
    XCTAssertEqual(error.code, QC2DErrorNilImage);
    XCTAssertEqualObjects(error.domain, QC2DErrorDomain);

    error = nil;
    XCTAssertNil(QC2DDecodeGray(NULL, 10, 10, 10, NULL, &error));
    XCTAssertEqual(error.code, QC2DErrorNilImage);

    error = nil;
    uint8_t pixels[16] = {0};
    XCTAssertNil(QC2DDecodeGrayAll(pixels, 0, 10, 10, NULL, &error));
    XCTAssertEqual(error.code, QC2DErrorInvalidArgument);

    error = nil;
    XCTAssertNil(QC2DDecodeGrayAll(pixels, 4, 4, 2, NULL, &error));
    XCTAssertEqual(error.code, QC2DErrorInvalidArgument);
}

- (void)testNotFoundOnBlankImage {
    uint8_t pixels[64 * 64];
    memset(pixels, 255, sizeof(pixels));
    NSError *error = nil;
    NSArray<QC2DResult *> *results = QC2DDecodeGrayAll(pixels, 64, 64, 64, NULL, &error);
    XCTAssertNotNil(results);
    XCTAssertEqual(results.count, 0);
    XCTAssertEqual(error.code, QC2DErrorNotFound);

    error = nil;
    XCTAssertNil(QC2DDecodeGray(pixels, 64, 64, 64, NULL, &error));
    XCTAssertEqual(error.code, QC2DErrorNotFound);
}

- (void)testDataMatrixDecodeAndTypeFiltering {
    int width = 0;
    int height = 0;
    uint8_t *gray = QCTestCreateDataMatrixGray(&width, &height);
    XCTAssertNotEqual(gray, NULL);
    if (!gray) {
        return;
    }

    NSError *error = nil;
    QC2DResult *result = QC2DDecodeGray(gray, width, height, width, NULL, &error);
    XCTAssertNotNil(result);
    XCTAssertNil(error);
    XCTAssertEqualObjects(result.text, @"DM-TEST-2026");
    XCTAssertEqual(result.symbology, QC2DBarcodeTypeDataMatrix);
    XCTAssertTrue(result.decoded);
    XCTAssertGreaterThan(result.quad.topRight.x, result.quad.topLeft.x);
    XCTAssertLessThan(result.quad.topLeft.y, result.quad.bottomLeft.y);

    QC2DOptions pdfOnly = QC2DOptionsDefault();
    pdfOnly.enabledTypes = QC2DBarcodeTypeMaskPDF417;
    error = nil;
    XCTAssertNil(QC2DDecodeGray(gray, width, height, width, &pdfOnly, &error));
    XCTAssertEqual(error.code, QC2DErrorNotFound);

    QC2DOptions dmOnly = QC2DOptionsDefault();
    dmOnly.enabledTypes = QC2DBarcodeTypeMaskDataMatrix;
    error = nil;
    XCTAssertNotNil(QC2DDecodeGray(gray, width, height, width, &dmOnly, &error));

    CGImageRef image = QCTestCreateCGImageFromGray(gray, width, height);
    XCTAssertTrue(image != NULL);
    if (image) {
        error = nil;
        QC2DResult *cgResult = QC2DDecode(image, NULL, &error);
        XCTAssertEqualObjects(cgResult.text, @"DM-TEST-2026");
        XCTAssertEqual(cgResult.symbology, QC2DBarcodeTypeDataMatrix);
        CGImageRelease(image);
    }
    free(gray);
}

- (void)testTimeoutReturnsPromptly {
    int width = 0;
    int height = 0;
    uint8_t *gray = QCTestCreateDataMatrixGray(&width, &height);
    XCTAssertNotEqual(gray, NULL);
    if (!gray) {
        return;
    }
    QC2DOptions options = QC2DOptionsDefault();
    options.timeBudgetMs = 0.01;
    NSError *error = nil;
    NSDate *start = [NSDate date];
    QC2DResult *result = QC2DDecodeGray(gray, width, height, width, &options, &error);
    NSTimeInterval elapsed = [[NSDate date] timeIntervalSinceDate:start];
    // 0.01ms 预算下正常图片来不及完成，应立即返回超时而不是阻塞调用方。
    XCTAssertNil(result);
    XCTAssertEqual(error.code, QC2DErrorTimeout);
    XCTAssertLessThan(elapsed, 1.0);
    free(gray);
}

- (void)testPDF417AndAztecDecode {
    CGImageRef pdf417 = QCTestCreateBarcodeImage(@"CIPDF417BarcodeGenerator", @"PDF417-TEST-2026");
    XCTAssertTrue(pdf417 != NULL);
    if (pdf417) {
        NSError *error = nil;
        QC2DResult *result = QC2DDecode(pdf417, NULL, &error);
        XCTAssertNotNil(result);
        XCTAssertEqualObjects(result.text, @"PDF417-TEST-2026");
        XCTAssertEqual(result.symbology, QC2DBarcodeTypePDF417);
        CGImageRelease(pdf417);
    }

    CGImageRef aztec = QCTestCreateBarcodeImage(@"CIAztecCodeGenerator", @"AZTEC-TEST-2026");
    XCTAssertTrue(aztec != NULL);
    if (aztec) {
        NSError *error = nil;
        QC2DResult *result = QC2DDecode(aztec, NULL, &error);
        XCTAssertNotNil(result);
        XCTAssertEqualObjects(result.text, @"AZTEC-TEST-2026");
        XCTAssertEqual(result.symbology, QC2DBarcodeTypeAztec);

        QC2DOptions pdfOnly = QC2DOptionsDefault();
        pdfOnly.enabledTypes = QC2DBarcodeTypeMaskPDF417;
        error = nil;
        XCTAssertNil(QC2DDecode(aztec, &pdfOnly, &error));
        XCTAssertEqual(error.code, QC2DErrorNotFound);
        CGImageRelease(aztec);
    }
}

- (void)testDataMatrixZXDetectorOnPerspectiveImage {
    int width = 0;
    int height = 0;
    uint8_t *gray = QCTestCreateDataMatrixGray(&width, &height);
    XCTAssertNotEqual(gray, NULL);
    if (!gray) {
        return;
    }
    const double quad[4][2] = {{40, 30}, {250, 78}, {228, 272}, {28, 218}};
    const int dw = 300, dh = 300;
    uint8_t *warped = QCTestWarpGrayToQuad(gray, width, height, quad, dw, dh);
    XCTAssertNotEqual(warped, NULL);
    if (!warped) {
        free(gray);
        return;
    }
    CGImageRef image = QCTestCreateCGImageFromGray(warped, dw, dh);
    XCTAssertTrue(image != NULL);
    if (image) {
        QCDMZXDataMatrixDetection detection;
        memset(&detection, 0, sizeof(detection));
        XCTAssertTrue(QCDMZXDetectDataMatrix(image, &detection));
        XCTAssertEqual(detection.moduleColumns, 16);
        XCTAssertEqual(detection.moduleRows, 16);
        for (int i = 0; i < 4; i++) {
            XCTAssertTrue(isfinite(detection.corners[i].x) && isfinite(detection.corners[i].y));
            XCTAssertGreaterThanOrEqual(detection.corners[i].x, -2.0);
            XCTAssertLessThanOrEqual(detection.corners[i].x, dw + 2.0);
            XCTAssertGreaterThanOrEqual(detection.corners[i].y, -2.0);
            XCTAssertLessThanOrEqual(detection.corners[i].y, dh + 2.0);
        }
        CGImageRef rectified = QCDMZXCreateRectifiedDataMatrixImage(image, NULL);
        XCTAssertTrue(rectified != NULL);
        if (rectified) {
            CGImageRelease(rectified);
        }
        NSError *error = nil;
        QC2DResult *result = QC2DDecode(image, NULL, &error);
        XCTAssertNotNil(result);
        XCTAssertEqualObjects(result.text, @"DM-TEST-2026");
        XCTAssertEqual(result.symbology, QC2DBarcodeTypeDataMatrix);
        CGImageRelease(image);
    }
    free(warped);
    free(gray);
}

- (void)testDataMatrixZXDetectorRejectsBlankImage {
    uint8_t *blank = (uint8_t *)malloc(64 * 64);
    XCTAssertNotEqual(blank, NULL);
    if (!blank) {
        return;
    }
    memset(blank, 255, 64 * 64);
    CGImageRef image = QCTestCreateCGImageFromGray(blank, 64, 64);
    XCTAssertTrue(image != NULL);
    if (image) {
        QCDMZXDataMatrixDetection detection;
        memset(&detection, 0, sizeof(detection));
        XCTAssertFalse(QCDMZXDetectDataMatrix(image, &detection));
        // Create 语义返回值必须释放（即便断言预期为 NULL，静态上仍是 +1 所有权）。
        CGImageRef rectified = QCDMZXCreateRectifiedDataMatrixImage(image, NULL);
        XCTAssertTrue(rectified == NULL);
        CGImageRelease(rectified);
        CGImageRelease(image);
    }
    free(blank);
}

@end
