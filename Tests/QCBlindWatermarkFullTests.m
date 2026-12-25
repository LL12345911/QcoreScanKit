//
//  QCBlindWatermarkFullTests.m
//  QCoreTests
//
//  blind_watermark 完整功能测试：自由字符串/图片/比特水印、文件与图片编码、
//  att.py 全部攻击模拟（裁剪、缩放、亮度、遮挡、椒盐、旋转、截屏、反裁剪）、
//  recover.py 裁剪参数估计与恢复、裁剪/缩放/JPEG 攻击后的水印提取。
//

#import <XCTest/XCTest.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <string.h>
#import "QCBlindWatermark.h"
#import "QCBlindWatermarkAttack.h"
#import "QCBlindWatermarkRecovery.h"

#pragma mark - 测试辅助

/// 由 RGBA8 像素创建 CGImageRef。
/// @param pixels RGBA8 像素，长度为 width * height * 4。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @return 返回新 CGImageRef（调用方释放）。
static CGImageRef QCFullCreateImage(const uint8_t *pixels, size_t width, size_t height) {
    NSData *data = [NSData dataWithBytes:pixels length:width * height * 4];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = CGImageCreate(width,
                                     height,
                                     8,
                                     32,
                                     width * 4,
                                     colorSpace,
                                     ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                      kCGBitmapByteOrder32Big),
                                     provider,
                                     NULL,
                                     false,
                                     kCGRenderingIntentDefault);
    CGColorSpaceRelease(colorSpace);
    CGDataProviderRelease(provider);
    return image;
}

/// 读取 CGImageRef 的 RGBA8 像素（白底合成）。
/// @param image 输入图像。
/// @return 返回 malloc 分配的 RGBA 像素（调用方 free）；失败返回 NULL。
static uint8_t *QCFullCopyPixels(CGImageRef image) {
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
    CGContextSetRGBFillColor(context, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(context, CGRectMake(0, 0, width, height));
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
    CGContextRelease(context);
    return pixels;
}

/// 创建四色象限测试图：左上红、右上绿、左下蓝、右下黄。
/// @param width 宽度。
/// @param height 高度。
/// @return 返回新 CGImageRef。
static CGImageRef QCFullCreateQuadrantImage(size_t width, size_t height) {
    uint8_t *pixels = (uint8_t *)calloc(height, width * 4);
    for (size_t y = 0; y < height; y++) {
        for (size_t x = 0; x < width; x++) {
            uint8_t *p = pixels + (y * width + x) * 4;
            BOOL left = x < width / 2;
            BOOL top = y < height / 2;
            if (top && left) {
                p[0] = 220; p[1] = 30; p[2] = 30;
            } else if (top && !left) {
                p[0] = 30; p[1] = 200; p[2] = 40;
            } else if (!top && left) {
                p[0] = 30; p[1] = 50; p[2] = 220;
            } else {
                p[0] = 230; p[1] = 210; p[2] = 40;
            }
            p[3] = 255;
        }
    }
    CGImageRef image = QCFullCreateImage(pixels, width, height);
    free(pixels);
    return image;
}

/// 创建带确定性纹理的测试图，便于模板匹配唯一命中。
/// @param width 宽度。
/// @param height 高度。
/// @return 返回新 CGImageRef。
static CGImageRef QCFullCreateTextureImage(size_t width, size_t height) {
    uint8_t *pixels = (uint8_t *)calloc(height, width * 4);
    uint64_t state = 0x123456789ABCDEF0ULL;
    for (size_t y = 0; y < height; y++) {
        for (size_t x = 0; x < width; x++) {
            state = state * 6364136223846793005ULL + 1442695040888963407ULL;
            double noise = (double)((state >> 40) & 0xFF) - 127.5;
            double waveX = 60.0 * sin((double)x / 17.0) + 35.0 * sin((double)x / 5.0);
            double waveY = 55.0 * cos((double)y / 13.0) + 25.0 * cos((double)y / 4.0);
            double base = 128.0 + waveX * 0.5 + waveY * 0.5 + noise * 0.35;
            uint8_t *p = pixels + (y * width + x) * 4;
            p[0] = (uint8_t)fmax(0.0, fmin(255.0, base + 25.0 * sin((double)(x + y) / 23.0)));
            p[1] = (uint8_t)fmax(0.0, fmin(255.0, base + 20.0 * cos((double)(x - y) / 19.0)));
            p[2] = (uint8_t)fmax(0.0, fmin(255.0, 128.0 + noise * 0.4));
            p[3] = 255;
        }
    }
    CGImageRef image = QCFullCreateImage(pixels, width, height);
    free(pixels);
    return image;
}

/// 创建 300×300 载体图（柔和渐变 + 圆点纹理）。
/// @return 返回新 CGImageRef。
static CGImageRef QCFullCreateCarrier(void) {
    size_t width = 300;
    size_t height = 300;
    uint8_t *pixels = (uint8_t *)calloc(height, width * 4);
    for (size_t y = 0; y < height; y++) {
        for (size_t x = 0; x < width; x++) {
            uint8_t *p = pixels + (y * width + x) * 4;
            double t = (double)x / (double)width;
            double s = (double)y / (double)height;
            p[0] = (uint8_t)(70 + 90 * t + 30 * sin((double)y / 9.0));
            p[1] = (uint8_t)(110 + 70 * s + 25 * cos((double)x / 11.0));
            p[2] = (uint8_t)(160 + 50 * (1.0 - t) + 20 * sin((double)(x + y) / 15.0));
            p[3] = 255;
        }
    }
    CGImageRef image = QCFullCreateImage(pixels, width, height);
    free(pixels);
    return image;
}

/// 创建黑白图片水印（棋盘格 + 对角块），用于图片水印嵌入/提取测试。
/// @param width 宽度。
/// @param height 高度。
/// @return 返回新 CGImageRef。
static CGImageRef QCFullCreateWatermarkImage(size_t width, size_t height) {
    uint8_t *pixels = (uint8_t *)calloc(height, width * 4);
    for (size_t y = 0; y < height; y++) {
        for (size_t x = 0; x < width; x++) {
            BOOL black = (((x / 4) + (y / 4)) % 2 == 0) || (x > y && y < height / 2);
            uint8_t value = black ? 0 : 255;
            uint8_t *p = pixels + (y * width + x) * 4;
            p[0] = value;
            p[1] = value;
            p[2] = value;
            p[3] = 255;
        }
    }
    CGImageRef image = QCFullCreateImage(pixels, width, height);
    free(pixels);
    return image;
}

/// 创建高频网格伪二维码测试图（白底 + 随机黑白模块），用于验证粗分辨率抗混叠匹配。
/// @param width 宽度。
/// @param height 高度。
/// @return 返回新 CGImageRef。
static CGImageRef QCFullCreatePatternImage(size_t width, size_t height) {
    uint8_t *pixels = (uint8_t *)calloc(height, width * 4);
    size_t margin = width / 8;
    size_t modules = 25;
    double moduleSize = (double)(width - margin * 2) / (double)modules;
    uint64_t state = 0x9E3779B97F4A7C15ULL;
    uint8_t grid[25][25];
    for (size_t r = 0; r < modules; r++) {
        for (size_t c = 0; c < modules; c++) {
            state = state * 6364136223846793005ULL + 1442695040888963407ULL;
            grid[r][c] = ((state >> 33) & 1) ? 15 : 240;
        }
    }
    for (size_t y = 0; y < height; y++) {
        for (size_t x = 0; x < width; x++) {
            uint8_t v = 245;
            if (x >= margin && x < width - margin && y >= margin && y < height - margin) {
                size_t c = (size_t)((double)(x - margin) / moduleSize);
                size_t r = (size_t)((double)(y - margin) / moduleSize);
                if (c < modules && r < modules) {
                    v = grid[r][c];
                }
            }
            uint8_t *p = pixels + (y * width + x) * 4;
            p[0] = v; p[1] = v; p[2] = v; p[3] = 255;
        }
    }
    CGImageRef image = QCFullCreateImage(pixels, width, height);
    free(pixels);
    return image;
}

#pragma mark - 测试用例

/// 求解把 dst 四点映射到 src 四点的 8 自由度单应性矩阵（H[8] 固定为 1）。
/// @param dst 目标四点。
/// @param src 源四点。
/// @param outH 输出 3×3 矩阵前 8 个系数。
/// @return 四点退化时返回 NO。
static BOOL QCFullSolveHomography(const double dst[4][2], const double src[4][2], double outH[9]) {
    double a[8][9];
    memset(a, 0, sizeof(a));
    for (int i = 0; i < 4; i++) {
        double x = dst[i][0], y = dst[i][1], u = src[i][0], v = src[i][1];
        a[i * 2][0] = x; a[i * 2][1] = y; a[i * 2][2] = 1.0;
        a[i * 2][6] = -u * x; a[i * 2][7] = -u * y; a[i * 2][8] = u;
        a[i * 2 + 1][3] = x; a[i * 2 + 1][4] = y; a[i * 2 + 1][5] = 1.0;
        a[i * 2 + 1][6] = -v * x; a[i * 2 + 1][7] = -v * y; a[i * 2 + 1][8] = v;
    }
    for (int col = 0; col < 8; col++) {
        int pivot = col;
        for (int row = col; row < 8; row++) {
            if (fabs(a[row][col]) > fabs(a[pivot][col])) { pivot = row; }
        }
        if (fabs(a[pivot][col]) < 1e-12) { return NO; }
        if (pivot != col) {
            for (int k = col; k < 9; k++) {
                double tmp = a[col][k]; a[col][k] = a[pivot][k]; a[pivot][k] = tmp;
            }
        }
        double divisor = a[col][col];
        for (int k = col; k < 9; k++) { a[col][k] /= divisor; }
        for (int row = 0; row < 8; row++) {
            if (row == col) { continue; }
            double factor = a[row][col];
            if (factor == 0.0) { continue; }
            for (int k = col; k < 9; k++) { a[row][k] -= factor * a[col][k]; }
        }
    }
    for (int i = 0; i < 8; i++) { outH[i] = a[i][8]; }
    outH[8] = 1.0;
    return YES;
}

/// 生成透视变形攻击样本：把原图四边映射到画布内的四边形，四边形外填黑。
/// @param image 输入图像。
/// @param quad 画布四角坐标（左上、右上、左下、右下）。
/// @param width 画布宽度。
/// @param height 画布高度。
/// @return 返回新 CGImageRef；失败返回 NULL。
static CGImageRef QCFullCreatePerspectiveWarp(CGImageRef image,
                                              const double quad[4][2],
                                              size_t width,
                                              size_t height) {
    size_t srcWidth = CGImageGetWidth(image);
    size_t srcHeight = CGImageGetHeight(image);
    uint8_t *src = QCFullCopyPixels(image);
    uint8_t *dst = (uint8_t *)calloc(height, width * 4);
    if (!src || !dst) {
        free(src); free(dst);
        return NULL;
    }
    for (size_t i = 0; i < width * height; i++) { dst[i * 4 + 3] = 255; }
    double dstPts[4][2] = {{0, 0}, {(double)width, 0}, {0, (double)height}, {(double)width, (double)height}};
    double H[9];
    if (!QCFullSolveHomography((const double (*)[2])quad, dstPts, H)) {
        free(src); free(dst);
        return NULL;
    }
    for (size_t y = 0; y < height; y++) {
        for (size_t x = 0; x < width; x++) {
            double dx = (double)x + 0.5, dy = (double)y + 0.5;
            double den = H[6] * dx + H[7] * dy + H[8];
            if (fabs(den) < 1e-12) { continue; }
            double sx = (H[0] * dx + H[1] * dy + H[2]) / den - 0.5;
            double sy = (H[3] * dx + H[4] * dy + H[5]) / den - 0.5;
            if (sx < -0.5 || sy < -0.5 || sx > (double)srcWidth - 0.5 || sy > (double)srcHeight - 0.5) {
                continue;
            }
            sx = MIN(MAX(sx, 0.0), (double)(srcWidth - 1));
            sy = MIN(MAX(sy, 0.0), (double)(srcHeight - 1));
            size_t x0 = (size_t)floor(sx), y0 = (size_t)floor(sy);
            size_t x1 = MIN(x0 + 1, srcWidth - 1), y1 = MIN(y0 + 1, srcHeight - 1);
            double wx = sx - x0, wy = sy - y0;
            uint8_t *out = dst + (y * width + x) * 4;
            for (int c = 0; c < 3; c++) {
                double top = src[(y0 * srcWidth + x0) * 4 + c] * (1.0 - wx) + src[(y0 * srcWidth + x1) * 4 + c] * wx;
                double bottom = src[(y1 * srcWidth + x0) * 4 + c] * (1.0 - wx) + src[(y1 * srcWidth + x1) * 4 + c] * wx;
                out[c] = (uint8_t)lround(MIN(MAX(top * (1.0 - wy) + bottom * wy, 0.0), 255.0));
            }
        }
    }
    CGImageRef output = QCFullCreateImage(dst, width, height);
    free(src);
    free(dst);
    return output;
}

@interface QCBlindWatermarkFullTests : XCTestCase
@end

/// 从文件路径加载 CGImageRef。
/// @param path 图片文件路径。
/// @return 返回新 CGImageRef（调用方释放）；读取失败返回 NULL。
static CGImageRef QCFullLoadImageFile(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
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

@implementation QCBlindWatermarkFullTests

/// 测试自由字符串水印：有效比特数、完整文本往返与超容量错误。
- (void)testRawStringWatermarkRoundTrip {
    NSString *text = @"@guofei9987 开源万岁！";
    NSUInteger bits = QCBlindWatermarkRawStringBitCount(text);
    XCTAssertGreaterThan(bits, 0u);
    XCTAssertEqual(bits, text.length > 0 ? ([text dataUsingEncoding:NSUTF8StringEncoding].length * 8u - 1u) : 0u);

    CGImageRef carrier = QCFullCreateCarrier();
    NSError *error = nil;
    QCBlindWatermarkOptions opts = QCBlindWatermarkOptionsDefault();
    CGImageRef embedded = QCBlindWatermarkEmbedRawString(carrier, text, &opts, &error);
    XCTAssertTrue(embedded != NULL);
    XCTAssertNil(error);

    NSString *extracted = QCBlindWatermarkExtractRawString(embedded, bits, &opts, &error);
    XCTAssertEqualObjects(extracted, text);
    XCTAssertNil(error);

    QCBlindWatermarkRawResult *raw = QCBlindWatermarkExtractRawResult(embedded, bits, &opts, &error);
    XCTAssertNotNil(raw);
    XCTAssertEqual(raw.bitCount, bits);
    XCTAssertEqual(raw.bits.length, bits);
    XCTAssertEqual(raw.averages.count, bits);
    XCTAssertGreaterThan(raw.confidence, 0.5);
    XCTAssertEqual(raw.blockCount % 3u, 0u);
    XCTAssertNotNil(raw.jsonDictionary[@"bits"]);

    // 容量不足：300×300 单通道 37×37 = 1369 个分块，传入 6000 个比特应失败。
    NSMutableData *tooMany = [NSMutableData dataWithLength:6000];
    memset(tooMany.mutableBytes, 1, 6000);
    CGImageRef failed = QCBlindWatermarkEmbedBits(carrier, tooMany, &opts, &error);
    XCTAssertTrue(failed == NULL);
    XCTAssertEqual(error.code, QCBlindWatermarkErrorImageTooSmall);

    // 与 Python 原版 `wm_size < block_num` 严格对齐：bitCount 等于分块数 1369 也必须拒绝。
    NSMutableData *equalCapacity = [NSMutableData dataWithLength:1369];
    memset(equalCapacity.mutableBytes, 1, 1369);
    error = nil;
    CGImageRef equalFailed = QCBlindWatermarkEmbedBits(carrier, equalCapacity, &opts, &error);
    XCTAssertTrue(equalFailed == NULL);
    XCTAssertEqual(error.code, QCBlindWatermarkErrorImageTooSmall);
    error = nil;
    XCTAssertNil(QCBlindWatermarkExtractRawBits(embedded, 1369, &opts, &error));
    XCTAssertEqual(error.code, QCBlindWatermarkErrorImageTooSmall);

    // 最大可用值 1368 个比特应正常嵌入与提取。
    NSMutableData *maxBits = [NSMutableData dataWithLength:1368];
    uint8_t *maxBytes = maxBits.mutableBytes;
    for (NSUInteger i = 0; i < 1368; i++) {
        maxBytes[i] = (uint8_t)(i & 1u);
    }
    error = nil;
    CGImageRef maxEmbedded = QCBlindWatermarkEmbedBits(carrier, maxBits, &opts, &error);
    XCTAssertTrue(maxEmbedded != NULL);
    XCTAssertNil(error);
    NSData *maxExtracted = QCBlindWatermarkExtractRawBits(maxEmbedded, 1368, &opts, &error);
    XCTAssertEqualObjects(maxExtracted, maxBits);
    if (maxEmbedded) { CGImageRelease(maxEmbedded); }

    CGImageRelease(embedded);
    CGImageRelease(carrier);
}

/// 测试自由比特水印与 fastMode、错误密码、容量校验。
- (void)testRawBitsWatermarkAndPassword {
    const uint8_t pattern[10] = {1, 0, 1, 0, 1, 0, 1, 0, 1, 0};
    NSData *bits = [NSData dataWithBytes:pattern length:sizeof(pattern)];
    CGImageRef carrier = QCFullCreateCarrier();
    NSError *error = nil;
    QCBlindWatermarkOptions opts = QCBlindWatermarkOptionsDefault();
    CGImageRef embedded = QCBlindWatermarkEmbedBits(carrier, bits, &opts, &error);
    XCTAssertTrue(embedded != NULL);
    NSData *extracted = QCBlindWatermarkExtractRawBits(embedded, bits.length, &opts, &error);
    XCTAssertEqualObjects(extracted, bits);

    // fastMode 往返。
    QCBlindWatermarkOptions fast = QCBlindWatermarkOptionsDefault();
    fast.fastMode = YES;
    CGImageRef fastImage = QCBlindWatermarkEmbedBits(carrier, bits, &fast, &error);
    XCTAssertTrue(fastImage != NULL);
    NSData *fastBits = QCBlindWatermarkExtractRawBits(fastImage, bits.length, &fast, &error);
    XCTAssertEqualObjects(fastBits, bits);

    // 错误水印密码应破坏比特判决。
    QCBlindWatermarkOptions wrong = QCBlindWatermarkOptionsDefault();
    wrong.passwordWatermark = 99;
    NSData *wrongBits = QCBlindWatermarkExtractRawBits(embedded, bits.length, &wrong, &error);
    XCTAssertNotNil(wrongBits);
    XCTAssertNotEqualObjects(wrongBits, bits);

    // 非法参数。
    XCTAssertNil(QCBlindWatermarkExtractRawBits(embedded, 0, &opts, &error));
    XCTAssertEqual(error.code, QCBlindWatermarkErrorInvalidArgument);
    XCTAssertNil(QCBlindWatermarkExtractRawBits(embedded, 6000, &opts, &error));
    XCTAssertEqual(error.code, QCBlindWatermarkErrorImageTooSmall);

    CGImageRelease(fastImage);
    CGImageRelease(embedded);
    CGImageRelease(carrier);
}

/// 测试图片水印（32×32 黑白图）嵌入与提取，以及提取出的灰度水印图。
- (void)testRawImageWatermarkRoundTrip {
    const size_t wmWidth = 32;
    const size_t wmHeight = 32;
    CGImageRef carrier = QCFullCreateCarrier();
    CGImageRef wmImage = QCFullCreateWatermarkImage(wmWidth, wmHeight);
    NSError *error = nil;
    QCBlindWatermarkOptions opts = QCBlindWatermarkOptionsDefault();
    CGImageRef embedded = QCBlindWatermarkEmbedWatermarkImage(carrier, wmImage, &opts, &error);
    XCTAssertTrue(embedded != NULL);

    CGImageRef extracted = QCBlindWatermarkExtractWatermarkImage(embedded,
                                                                  (NSInteger)wmWidth,
                                                                  (NSInteger)wmHeight,
                                                                  &opts,
                                                                  &error);
    XCTAssertTrue(extracted != NULL);
    XCTAssertEqual(CGImageGetWidth(extracted), wmWidth);
    XCTAssertEqual(CGImageGetHeight(extracted), wmHeight);

    uint8_t *srcPixels = QCFullCopyPixels(wmImage);
    uint8_t *dstPixels = QCFullCopyPixels(extracted);
    int mismatches = 0;
    for (size_t i = 0; i < wmWidth * wmHeight; i++) {
        BOOL srcBit = srcPixels[i * 4] > 128;
        BOOL dstBit = dstPixels[i * 4] > 127;
        if (srcBit != dstBit) {
            mismatches++;
        }
    }
    XCTAssertLessThanOrEqual(mismatches, 2);

    free(srcPixels);
    free(dstPixels);
    CGImageRelease(extracted);
    CGImageRelease(embedded);
    CGImageRelease(wmImage);
    CGImageRelease(carrier);
}

/// 测试图片文件读取、PNG/JPEG 编码与写出。
- (void)testImageFileIO {
    CGImageRef image = QCFullCreateQuadrantImage(64, 48);
    NSError *error = nil;
    NSData *png = QCBlindWatermarkEncodeImageData(image, @"public.png", 1.0, &error);
    XCTAssertNotNil(png);
    NSData *jpeg = QCBlindWatermarkEncodeImageData(image, @"public.jpeg", 0.8, &error);
    XCTAssertNotNil(jpeg);
    XCTAssertGreaterThan(png.length, jpeg.length / 10);

    CGImageRef fromData = QCBlindWatermarkCreateImageWithData(jpeg, &error);
    XCTAssertTrue(fromData != NULL);
    XCTAssertEqual(CGImageGetWidth(fromData), 64u);
    XCTAssertEqual(CGImageGetHeight(fromData), 48u);

    NSString *dir = NSTemporaryDirectory();
    NSString *pngPath = [dir stringByAppendingPathComponent:@"qc_blind_full_test.png"];
    NSString *jpgPath = [dir stringByAppendingPathComponent:@"qc_blind_full_test.jpg"];
    XCTAssertTrue(QCBlindWatermarkWriteImageToFile(image, pngPath, 1.0, &error));
    XCTAssertTrue(QCBlindWatermarkWriteImageToFile(image, jpgPath, 0.85, &error));
    CGImageRef fromPNG = QCBlindWatermarkCreateImageWithContentsOfFile(pngPath, &error);
    CGImageRef fromJPG = QCBlindWatermarkCreateImageWithContentsOfFile(jpgPath, &error);
    XCTAssertTrue(fromPNG != NULL);
    XCTAssertTrue(fromJPG != NULL);
    XCTAssertEqual(CGImageGetWidth(fromPNG), 64u);
    XCTAssertEqual(CGImageGetWidth(fromJPG), 64u);
    [[NSFileManager defaultManager] removeItemAtPath:pngPath error:NULL];
    [[NSFileManager defaultManager] removeItemAtPath:jpgPath error:NULL];

    CGImageRelease(fromPNG);
    CGImageRelease(fromJPG);
    CGImageRelease(fromData);
    CGImageRelease(image);
    XCTAssertNil(QCBlindWatermarkEncodeImageData(image, @"public.tiff", 1.0, &error));
    XCTAssertEqual(error.code, QCBlindWatermarkErrorInvalidArgument);
}

/// 测试全部攻击模拟工具的基础行为与坐标方向。
- (void)testAttackUtilities {
    CGImageRef quad = QCFullCreateQuadrantImage(120, 80);
    NSError *error = nil;

    // 1. 按像素裁剪：左上象限应为红色，验证行主序与坐标系方向。
    CGImageRef topLeft = QCBlindWatermarkAttackCropPixels(quad, CGRectMake(0, 0, 30, 20), 1.0, &error);
    XCTAssertTrue(topLeft != NULL);
    XCTAssertEqual(CGImageGetWidth(topLeft), 30u);
    XCTAssertEqual(CGImageGetHeight(topLeft), 20u);
    uint8_t *p = QCFullCopyPixels(topLeft);
    XCTAssertGreaterThan(p[0], 180);
    XCTAssertLessThan(p[1], 80);
    free(p);
    CGImageRelease(topLeft);

    // 2. 按归一化区域裁剪 + 缩放：右下象限应为黄色。
    CGImageRef bottomRight = QCBlindWatermarkAttackCrop(quad, CGRectMake(0.5, 0.5, 0.5, 0.5), 0.5, &error);
    XCTAssertTrue(bottomRight != NULL);
    XCTAssertEqual(CGImageGetWidth(bottomRight), 30u);
    XCTAssertEqual(CGImageGetHeight(bottomRight), 20u);
    p = QCFullCopyPixels(bottomRight);
    XCTAssertGreaterThan(p[0], 180);
    XCTAssertGreaterThan(p[1], 170);
    XCTAssertLessThan(p[2], 100);
    free(p);
    CGImageRelease(bottomRight);

    // 3. 缩放。
    CGImageRef resized = QCBlindWatermarkAttackResize(quad, 60, 40, &error);
    XCTAssertTrue(resized != NULL);
    XCTAssertEqual(CGImageGetWidth(resized), 60u);
    XCTAssertEqual(CGImageGetHeight(resized), 40u);
    CGImageRelease(resized);

    // 4. 亮度攻击：×2 后截断，×0.5 变暗。
    CGImageRef darker = QCBlindWatermarkAttackBright(quad, 0.5, &error);
    XCTAssertTrue(darker != NULL);
    p = QCFullCopyPixels(darker);
    XCTAssertEqualWithAccuracy(p[0], 110, 3);
    free(p);
    CGImageRelease(darker);
    CGImageRef brighter = QCBlindWatermarkAttackBright(quad, 2.0, &error);
    XCTAssertTrue(brighter != NULL);
    p = QCFullCopyPixels(brighter);
    XCTAssertEqual(p[0], 255);
    free(p);
    CGImageRelease(brighter);

    // 5. 遮挡攻击：少量大块遮挡应产生白色像素。
    CGImageRef sheltered = QCBlindWatermarkAttackShelter(quad, 0.2, 3, 42, &error);
    XCTAssertTrue(sheltered != NULL);
    p = QCFullCopyPixels(sheltered);
    int whiteCount = 0;
    for (size_t i = 0; i < 120 * 80; i++) {
        if (p[i * 4] == 255 && p[i * 4 + 1] == 255 && p[i * 4 + 2] == 255) {
            whiteCount++;
        }
    }
    XCTAssertGreaterThan(whiteCount, 100);
    free(p);
    CGImageRelease(sheltered);

    // 6. 椒盐攻击：ratio=0 不变，ratio=0.2 出现白色噪声，且 seed 可复现。
    CGImageRef noNoise = QCBlindWatermarkAttackSaltPepper(quad, 0.0, 7, &error);
    XCTAssertTrue(noNoise != NULL);
    uint8_t *p0 = QCFullCopyPixels(noNoise);
    uint8_t *p1 = QCFullCopyPixels(quad);
    XCTAssertEqual(memcmp(p0, p1, 120 * 80 * 4), 0);
    free(p0);
    free(p1);
    CGImageRelease(noNoise);
    CGImageRef noisy = QCBlindWatermarkAttackSaltPepper(quad, 0.2, 7, &error);
    CGImageRef noisy2 = QCBlindWatermarkAttackSaltPepper(quad, 0.2, 7, &error);
    XCTAssertTrue(noisy != NULL && noisy2 != NULL);
    p0 = QCFullCopyPixels(noisy);
    p1 = QCFullCopyPixels(noisy2);
    XCTAssertEqual(memcmp(p0, p1, 120 * 80 * 4), 0);
    free(p0);
    free(p1);
    CGImageRelease(noisy);
    CGImageRelease(noisy2);

    // 7. 旋转：180° 两次应恢复原图；90° 输出尺寸不变且中心非黑；0° 与原图一致。
    CGImageRef rot180 = QCBlindWatermarkAttackRotate(quad, 180.0, &error);
    CGImageRef rot360 = QCBlindWatermarkAttackRotate(rot180, 180.0, &error);
    XCTAssertTrue(rot180 != NULL && rot360 != NULL);
    p0 = QCFullCopyPixels(rot180);
    XCTAssertGreaterThan(p0[(70 * 120 + 110) * 4], 180); // 180° 后右下变为红色
    XCTAssertLessThan(p0[(70 * 120 + 110) * 4 + 1], 80);
    free(p0);
    p0 = QCFullCopyPixels(rot360);
    p1 = QCFullCopyPixels(quad);
    double diff = 0.0;
    for (size_t i = 0; i < 120 * 80; i++) {
        for (int c = 0; c < 3; c++) {
            diff += fabs((double)p0[i * 4 + c] - (double)p1[i * 4 + c]);
        }
    }
    XCTAssertLessThan(diff / (120.0 * 80.0 * 3.0), 3.0);
    free(p0);
    free(p1);
    CGImageRef rot90 = QCBlindWatermarkAttackRotate(quad, 90.0, &error);
    XCTAssertTrue(rot90 != NULL);
    XCTAssertEqual(CGImageGetWidth(rot90), 120u);
    XCTAssertEqual(CGImageGetHeight(rot90), 80u);
    p0 = QCFullCopyPixels(rot90);
    XCTAssertGreaterThan(p0[(40 * 120 + 40) * 4] + p0[(40 * 120 + 40) * 4 + 1] + p0[(40 * 120 + 40) * 4 + 2], 30);
    free(p0);
    // 0° 应保持原图（允许 1 个灰度级误差）。
    CGImageRef rot0 = QCBlindWatermarkAttackRotate(quad, 0.0, &error);
    XCTAssertTrue(rot0 != NULL);
    p0 = QCFullCopyPixels(rot0);
    p1 = QCFullCopyPixels(quad);
    XCTAssertEqual(memcmp(p0, p1, 120 * 80 * 4), 0);
    free(p0);
    free(p1);
    CGImageRelease(rot180);
    CGImageRelease(rot360);
    CGImageRelease(rot90);
    CGImageRelease(rot0);

    // 8. 纵向/横向裁剪。
    CGImageRef cutH = QCBlindWatermarkAttackCutHeight(quad, 0.5, &error);
    XCTAssertTrue(cutH != NULL);
    XCTAssertEqual(CGImageGetWidth(cutH), 120u);
    XCTAssertEqual(CGImageGetHeight(cutH), 40u);
    CGImageRelease(cutH);
    CGImageRef cutW = QCBlindWatermarkAttackCutWidth(quad, 0.5, &error);
    XCTAssertTrue(cutW != NULL);
    XCTAssertEqual(CGImageGetWidth(cutW), 60u);
    XCTAssertEqual(CGImageGetHeight(cutW), 80u);
    CGImageRelease(cutW);

    // 9. 截屏攻击：输出尺寸不变，区域外应被填白。
    CGImageRef screenshot = QCBlindWatermarkAttackCutScreenshot(quad, CGRectMake(0.25, 0.25, 0.5, 0.5), 0.6, &error);
    XCTAssertTrue(screenshot != NULL);
    XCTAssertEqual(CGImageGetWidth(screenshot), 120u);
    XCTAssertEqual(CGImageGetHeight(screenshot), 80u);
    p = QCFullCopyPixels(screenshot);
    XCTAssertEqual(p[0], 255); // 左上角在保留区域外，填白
    XCTAssertEqual(p[1], 255);
    XCTAssertEqual(p[2], 255);
    free(p);
    CGImageRelease(screenshot);

    // 10. 反裁剪：白底 pad 与平铺。
    CGImageRef quarter = QCBlindWatermarkAttackCropPixels(quad, CGRectMake(0, 0, 60, 40), 1.0, &error);
    CGImageRef padded = QCBlindWatermarkAttackPadToSize(quarter, 120, 80, &error);
    XCTAssertTrue(padded != NULL);
    p = QCFullCopyPixels(padded);
    XCTAssertEqual(p[(70 * 120 + 100) * 4], 255);
    XCTAssertEqual(p[(70 * 120 + 100) * 4 + 1], 255);
    XCTAssertEqual(p[(70 * 120 + 100) * 4 + 2], 255);
    // 左上区域仍为红色。
    XCTAssertGreaterThan(p[0], 180);
    free(p);
    CGImageRelease(padded);
    CGImageRef tiled = QCBlindWatermarkAttackTileToSize(quarter, 120, 80, &error);
    XCTAssertTrue(tiled != NULL);
    p = QCFullCopyPixels(tiled);
    // 右下区域应平铺左上象限的红色（y%40<20 且 x%60<30）。
    XCTAssertGreaterThan(p[(70 * 120 + 100) * 4], 180);
    free(p);
    CGImageRelease(tiled);
    CGImageRelease(quarter);

    CGImageRelease(quad);
}

/// 测试水印经缩放还原、JPEG 压缩、亮度还原、遮挡后仍可提取自由字符串水印。
- (void)testRawWatermarkUnderAttacks {
    NSString *text = @"attack-blind-watermark";
    NSUInteger bitCount = QCBlindWatermarkRawStringBitCount(text);
    CGImageRef carrier = QCFullCreateCarrier();
    QCBlindWatermarkOptions opts = QCBlindWatermarkOptionsDefault();
    NSError *error = nil;
    CGImageRef embedded = QCBlindWatermarkEmbedRawString(carrier, text, &opts, &error);
    XCTAssertTrue(embedded != NULL);

    // JPEG 质量 0.85。
    NSData *jpeg = QCBlindWatermarkEncodeImageData(embedded, @"public.jpeg", 0.85, &error);
    CGImageRef jpegImage = QCBlindWatermarkCreateImageWithData(jpeg, &error);
    XCTAssertEqualObjects(QCBlindWatermarkExtractRawString(jpegImage, bitCount, &opts, &error), text);
    CGImageRelease(jpegImage);

    // 缩放到 0.75 再放大回 300×300。
    CGImageRef small = QCBlindWatermarkAttackResize(embedded, 225, 225, &error);
    CGImageRef restored = QCBlindWatermarkAttackResize(small, 300, 300, &error);
    XCTAssertTrue(restored != NULL);
    NSString *resizeText = QCBlindWatermarkExtractRawString(restored, bitCount, &opts, &error);
    XCTAssertEqualObjects(resizeText, text);
    CGImageRelease(small);
    CGImageRelease(restored);

    // 亮度 ×0.9 后再 ×(1/0.9) 还原。
    CGImageRef darker = QCBlindWatermarkAttackBright(embedded, 0.9, &error);
    CGImageRef brighter = QCBlindWatermarkAttackBright(darker, 1.0 / 0.9, &error);
    NSString *brightText = QCBlindWatermarkExtractRawString(brighter, bitCount, &opts, &error);
    XCTAssertEqualObjects(brightText, text);
    CGImageRelease(darker);
    CGImageRelease(brighter);

    // 少量遮挡（2 个 10% 白块）。
    CGImageRef sheltered = QCBlindWatermarkAttackShelter(embedded, 0.1, 2, 2026, &error);
    NSString *shelterText = QCBlindWatermarkExtractRawString(sheltered, bitCount, &opts, &error);
    XCTAssertEqualObjects(shelterText, text);
    CGImageRelease(sheltered);

    CGImageRelease(embedded);
    CGImageRelease(carrier);
}

/// 测试裁剪参数估计与 recover_crop 恢复。
- (void)testCropEstimateAndRecovery {
    const size_t width = 240;
    const size_t height = 240;
    CGImageRef original = QCFullCreateTextureImage(width, height);
    NSError *error = nil;
    CGRect trueRect = CGRectMake(30, 24, 144, 132);
    CGImageRef attacked = QCBlindWatermarkAttackCropPixels(original, trueRect, 0.75, &error);
    XCTAssertTrue(attacked != NULL);
    XCTAssertEqual(CGImageGetWidth(attacked), 108u);
    XCTAssertEqual(CGImageGetHeight(attacked), 99u);

    QCBlindWatermarkCropSearchOptions search = QCBlindWatermarkCropSearchOptionsDefault();
    search.searchCount = 60;
    QCBlindWatermarkCropMatch *match = QCBlindWatermarkEstimateCropParameters(original, attacked, &search, &error);
    XCTAssertNotNil(match);
    XCTAssertGreaterThan(match.score, 0.6);
    XCTAssertEqualWithAccuracy(CGRectGetMinX(match.cropRect), 30.0, 2.0);
    XCTAssertEqualWithAccuracy(CGRectGetMinY(match.cropRect), 24.0, 2.0);
    XCTAssertEqualWithAccuracy(CGRectGetMaxX(match.cropRect), 174.0, 3.0);
    XCTAssertEqualWithAccuracy(CGRectGetMaxY(match.cropRect), 156.0, 3.0);
    XCTAssertEqualWithAccuracy(match.scale, 1.0 / 0.75, 0.04);
    XCTAssertNotNil(match.jsonDictionary[@"x1"]);

    // 按真实参数恢复：输出原尺寸，画布其余区域应为黑色。
    CGImageRef recovered = QCBlindWatermarkRecoverCrop(attacked, trueRect, CGSizeMake(width, height), &error);
    XCTAssertTrue(recovered != NULL);
    XCTAssertEqual(CGImageGetWidth(recovered), width);
    XCTAssertEqual(CGImageGetHeight(recovered), height);
    uint8_t *pixels = QCFullCopyPixels(recovered);
    XCTAssertEqual(pixels[0], 0);
    XCTAssertEqual(pixels[1], 0);
    XCTAssertEqual(pixels[2], 0);
    // 恢复区域左上角彩色内容应非黑。
    size_t inside = (24 * width + 30) * 4;
    XCTAssertGreaterThan((int)pixels[inside] + (int)pixels[inside + 1] + (int)pixels[inside + 2], 30);
    free(pixels);

    // 按估计参数恢复也应输出原尺寸。
    CGImageRef recoveredEst = QCBlindWatermarkRecoverCrop(attacked, match.cropRect, match.originalSize, &error);
    XCTAssertTrue(recoveredEst != NULL);
    XCTAssertEqual(CGImageGetWidth(recoveredEst), width);
    CGImageRelease(recoveredEst);

    // 无缩放裁剪且缩放范围固定为 1..1。
    CGImageRef plainCrop = QCBlindWatermarkAttackCropPixels(original, CGRectMake(40, 36, 120, 100), 1.0, &error);
    QCBlindWatermarkCropSearchOptions unit = QCBlindWatermarkCropSearchOptionsDefault();
    unit.minScale = 1.0;
    unit.maxScale = 1.0;
    unit.searchCount = 10;
    QCBlindWatermarkCropMatch *unitMatch = QCBlindWatermarkEstimateCropParameters(original, plainCrop, &unit, &error);
    XCTAssertNotNil(unitMatch);
    XCTAssertEqualWithAccuracy(CGRectGetMinX(unitMatch.cropRect), 40.0, 2.0);
    XCTAssertEqualWithAccuracy(CGRectGetMinY(unitMatch.cropRect), 36.0, 2.0);
    XCTAssertEqualWithAccuracy(unitMatch.scale, 1.0, 0.001);
    CGImageRelease(plainCrop);

    CGImageRelease(recovered);
    CGImageRelease(attacked);
    CGImageRelease(original);
}

/// 测试高频网格图案上的裁剪参数估计：验证粗搜索抗混叠以及模板大于原图时的估计。
- (void)testCropEstimateHighFrequencyAndUpscaledTemplate {
    const size_t width = 400;
    const size_t height = 400;
    CGImageRef original = QCFullCreatePatternImage(width, height);
    NSError *error = nil;
    CGRect trueRect = CGRectMake(40, 40, 240, 240);
    CGImageRef attacked = QCBlindWatermarkAttackCropPixels(original, trueRect, 0.8, &error);
    XCTAssertTrue(attacked != NULL);
    XCTAssertEqual(CGImageGetWidth(attacked), 192u);
    XCTAssertEqual(CGImageGetHeight(attacked), 192u);
    QCBlindWatermarkCropSearchOptions search = QCBlindWatermarkCropSearchOptionsDefault();
    search.searchCount = 80;
    QCBlindWatermarkCropMatch *match = QCBlindWatermarkEstimateCropParameters(original, attacked, &search, &error);
    XCTAssertNotNil(match);
    XCTAssertGreaterThan(match.score, 0.65);
    XCTAssertEqualWithAccuracy(CGRectGetMinX(match.cropRect), 40.0, 2.5);
    XCTAssertEqualWithAccuracy(CGRectGetMinY(match.cropRect), 40.0, 2.5);
    XCTAssertEqualWithAccuracy(CGRectGetMaxX(match.cropRect), 280.0, 3.0);
    XCTAssertEqualWithAccuracy(CGRectGetMaxY(match.cropRect), 280.0, 3.0);
    XCTAssertEqualWithAccuracy(match.scale, 1.25, 0.04);

    // 模板比原图更大（裁剪后放大 1.2 倍），允许通过 scale < 1 匹配。
    CGRect fullRect = CGRectMake(0, 0, width, height);
    CGImageRef enlarged = QCBlindWatermarkAttackCropPixels(original, fullRect, 1.2, &error);
    XCTAssertTrue(enlarged != NULL);
    XCTAssertEqual(CGImageGetWidth(enlarged), 480u);
    QCBlindWatermarkCropMatch *upMatch = QCBlindWatermarkEstimateCropParameters(original, enlarged, &search, &error);
    XCTAssertNotNil(upMatch);
    XCTAssertGreaterThan(upMatch.score, 0.6);
    XCTAssertEqualWithAccuracy(CGRectGetMinX(upMatch.cropRect), 0.0, 2.0);
    XCTAssertEqualWithAccuracy(CGRectGetMinY(upMatch.cropRect), 0.0, 2.0);
    XCTAssertEqualWithAccuracy(upMatch.scale, 1.0 / 1.2, 0.03);
    CGImageRelease(enlarged);
    CGImageRelease(attacked);
    CGImageRelease(original);
}

/// 测试裁剪 + 缩放攻击后，估计参数并恢复，再提取自由比特水印。
- (void)testWatermarkRecoveryEndToEnd {
    const size_t width = 300;
    const size_t height = 300;
    CGImageRef base = QCFullCreateTextureImage(width, height);
    QCBlindWatermarkOptions opts = QCBlindWatermarkOptionsDefault();
    const uint8_t pattern[12] = {1, 0, 1, 1, 0, 0, 1, 0, 1, 1, 1, 0};
    NSData *bits = [NSData dataWithBytes:pattern length:sizeof(pattern)];
    NSError *error = nil;
    CGImageRef embedded = QCBlindWatermarkEmbedBits(base, bits, &opts, &error);
    XCTAssertTrue(embedded != NULL);

    CGRect cropRect = CGRectMake(30, 30, 180, 165);
    CGImageRef attacked = QCBlindWatermarkAttackCropPixels(embedded, cropRect, 0.8, &error);
    XCTAssertTrue(attacked != NULL);
    QCBlindWatermarkCropSearchOptions search = QCBlindWatermarkCropSearchOptionsDefault();
    search.searchCount = 60;
    QCBlindWatermarkCropMatch *match = QCBlindWatermarkEstimateCropParameters(embedded, attacked, &search, &error);
    XCTAssertNotNil(match);
    XCTAssertGreaterThan(match.score, 0.6);

    // 先按已知精确参数恢复，验证算法链路。
    CGImageRef recoveredExact = QCBlindWatermarkRecoverCrop(attacked, cropRect, CGSizeMake(width, height), &error);
    XCTAssertTrue(recoveredExact != NULL);
    NSData *bitsExact = QCBlindWatermarkExtractRawBits(recoveredExact, bits.length, &opts, &error);
    XCTAssertEqualObjects(bitsExact, bits);

    // 再按估计参数恢复；允许估计误差 ±1 像素时仍能提取。
    CGImageRef recoveredEst = QCBlindWatermarkRecoverCrop(attacked, match.cropRect, match.originalSize, &error);
    XCTAssertTrue(recoveredEst != NULL);
    NSData *bitsEst = QCBlindWatermarkExtractRawBits(recoveredEst, bits.length, &opts, &error);
    XCTAssertEqualObjects(bitsEst, bits);

    CGImageRelease(recoveredEst);
    CGImageRelease(recoveredExact);
    CGImageRelease(attacked);
    CGImageRelease(embedded);
    CGImageRelease(base);
}


/// 测试核心重复帧在“裁剪 + 缩放”攻击后的多候选重采样恢复（精确裁剪区域与估计裁剪区域）。
- (void)testCropScaleCoreRepeatedFrameRecovery {
    const size_t width = 665;
    const size_t height = 1182;
    // 使用 TestImages/Watermark/Photos 中的真实照片，避免合成周期纹理低估缩放重采样误差。
    NSString *testDir = [NSString stringWithUTF8String:__FILE__].stringByDeletingLastPathComponent;
    NSString *photoPath = [[testDir.stringByDeletingLastPathComponent
        stringByAppendingPathComponent:@"TestImages/Watermark/Photos"]
        stringByAppendingPathComponent:@"27839C0F-37A9-42AD-B9DA-9E9744C38F2A_1_105_c.jpeg"];
    CGImageRef base = QCFullLoadImageFile(photoPath);
    XCTAssertTrue(base != NULL, @"无法读取测试照片: %@", photoPath);
    if (!base) {
        return;
    }
    NSMutableString *payload = [NSMutableString stringWithString:
        @"{\"traceId\":\"t1234\",\"uploadTime\":\"2026-12-25T16:08:00+08:00\",\"app\":\"CarolKit\"}"];
    while ([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding] < 96) {
        [payload appendString:@" "];
    }
    XCTAssertEqual([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding], 96u);
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(base, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    CGRect cropRect = CGRectMake(99, 177, 466, 827);
    NSArray<NSNumber *> *scales = @[@0.9, @0.8, @0.75];
    for (NSNumber *scaleValue in scales) {
        CGImageRef attacked = QCBlindWatermarkAttackCropPixels(embedded, cropRect, scaleValue.doubleValue, &error);
        XCTAssertTrue(attacked != NULL, @"scale %@: %@", scaleValue, error);
        if (!attacked) {
            continue;
        }
        error = nil;
        QCWatermarkResult *result = QCBlindWatermarkExtractCropTemplate(attacked,
                                                                        cropRect,
                                                                        CGSizeMake(width, height),
                                                                        &error);
        XCTAssertNotNil(result, @"scale %@: %@", scaleValue, error);
        XCTAssertEqualObjects(result.text, payload, @"scale %@", scaleValue);
        CGImageRelease(attacked);
    }
    // 估计裁剪区域（允许估计误差）也应恢复：实测估计 rect 与真实 rect 的差异会直接影响 4×4 DWT 相位。
    CGImageRef attackedEstimate = QCBlindWatermarkAttackCropPixels(embedded, cropRect, 0.8, &error);
    XCTAssertTrue(attackedEstimate != NULL);
    if (attackedEstimate) {
        QCBlindWatermarkCropSearchOptions search = QCBlindWatermarkCropSearchOptionsDefault();
        search.searchCount = 80;
        QCBlindWatermarkCropMatch *match = QCBlindWatermarkEstimateCropParameters(embedded, attackedEstimate, &search, &error);
        XCTAssertNotNil(match, @"%@", error);
        if (match) {
            error = nil;
            QCWatermarkResult *estimated = QCBlindWatermarkExtractCropTemplate(attackedEstimate,
                                                                               match.cropRect,
                                                                               match.originalSize,
                                                                               &error);
            XCTAssertNotNil(estimated, @"%@", error);
            XCTAssertEqualObjects(estimated.text, payload);
        }
        CGImageRelease(attackedEstimate);
    }
    CGImageRelease(embedded);
    CGImageRelease(base);
}


/// 测试自动旋转恢复：90° 倍速无损通道与 -45°..45° 粗扫/细化应恢复核心重复帧并输出校正角度。
- (void)testRotationAutoCoreRecovery {
    // 1. 正方形纹理图上的 90° 无损旋转攻击。
    const size_t side = 600;
    CGImageRef squareBase = QCFullCreateTextureImage(side, side);
    NSMutableString *payload = [NSMutableString stringWithString:
        @"{\"traceId\":\"t1234\",\"uploadTime\":\"2026-12-25T16:08:00+08:00\",\"app\":\"CarolKit\"}"];
    while ([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding] < 96) {
        [payload appendString:@" "];
    }
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    NSError *error = nil;
    CGImageRef squareEmbedded = QCWatermarkEmbedImage(squareBase, payload, &options, &error);
    XCTAssertTrue(squareEmbedded != NULL, @"%@", error);
    if (squareEmbedded) {
        CGImageRef rotated90 = QCBlindWatermarkAttackRotate(squareEmbedded, 90.0, &error);
        XCTAssertTrue(rotated90 != NULL, @"%@", error);
        if (rotated90) {
            double angle = -999.0;
            CGImageRef recovered = QCBlindWatermarkRecoverRotationAuto(rotated90, CGSizeMake(side, side), &angle, &error);
            XCTAssertTrue(recovered != NULL, @"90° 自动旋转恢复失败: %@", error);
            XCTAssertEqualWithAccuracy(angle, 90.0, 0.01);
            if (recovered) {
                QCWatermarkResult *result = QCWatermarkExtract(recovered, NULL);
                XCTAssertEqualObjects(result.text, payload);
                CGImageRelease(recovered);
            }
            CGImageRelease(rotated90);
        }
        CGImageRelease(squareEmbedded);
    }
    CGImageRelease(squareBase);

    // 2. 真实照片上的小角度旋转攻击（验证粗扫 5° + 1°/0.25° 细化）。
    NSString *testDir = [NSString stringWithUTF8String:__FILE__].stringByDeletingLastPathComponent;
    NSString *photoPath = [[testDir.stringByDeletingLastPathComponent
        stringByAppendingPathComponent:@"TestImages/Watermark/Photos"]
        stringByAppendingPathComponent:@"27839C0F-37A9-42AD-B9DA-9E9744C38F2A_1_105_c.jpeg"];
    CGImageRef photo = QCFullLoadImageFile(photoPath);
    XCTAssertTrue(photo != NULL, @"无法读取测试照片: %@", photoPath);
    if (photo) {
        size_t width = CGImageGetWidth(photo);
        size_t height = CGImageGetHeight(photo);
        CGImageRef embedded = QCWatermarkEmbedImage(photo, payload, &options, &error);
        XCTAssertTrue(embedded != NULL, @"%@", error);
        if (embedded) {
            // 小角度与超过 ±45° 的大角度（含等价负角度）均应命中全 360° 自动搜索。
            NSArray<NSNumber *> *attacks = @[@15.0, @-20.0, @60.0, @-120.0];
            for (NSNumber *angleValue in attacks) {
                double attackAngle = angleValue.doubleValue;
                CGImageRef attacked = QCBlindWatermarkAttackRotate(embedded, attackAngle, &error);
                XCTAssertTrue(attacked != NULL, @"attack %@: %@", angleValue, error);
                if (!attacked) {
                    continue;
                }
                error = nil;
                double recoveredAngle = -999.0;
                CGImageRef recovered = QCBlindWatermarkRecoverRotationAuto(attacked,
                                                                           CGSizeMake(width, height),
                                                                           &recoveredAngle,
                                                                           &error);
                XCTAssertTrue(recovered != NULL, @"attack %@ 自动旋转恢复失败: %@", angleValue, error);
                if (recovered) {
                    XCTAssertEqualWithAccuracy(recoveredAngle, attackAngle, 0.26);
                    QCWatermarkResult *result = QCWatermarkExtract(recovered, NULL);
                    XCTAssertEqualObjects(result.text, payload, @"attack %@", angleValue);
                    CGImageRelease(recovered);
                }
                CGImageRelease(attacked);
            }
            CGImageRelease(embedded);
        }
        CGImageRelease(photo);
    }
}


/// 测试自动透视/截屏边框恢复：白色截屏留白与黑色四边形透视变形均应检测并恢复核心重复帧。
- (void)testPerspectiveAutoRecovery {
    const size_t side = 600;
    CGImageRef base = QCBlindWatermarkCreateBlankCarrierImage((int)side, (int)side, NULL);
    XCTAssertTrue(base != NULL);
    if (!base) {
        return;
    }
    NSMutableString *payload = [NSMutableString stringWithString:
        @"{\"traceId\":\"t1234\",\"uploadTime\":\"2026-12-25T16:08:00+08:00\",\"app\":\"CarolKit\"}"];
    while ([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding] < 96) {
        [payload appendString:@" "];
    }
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(base, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        // 1. 白色截屏留白（内容区域 90%，整体缩小 0.85 后还原）。
        CGImageRef screenshot = QCBlindWatermarkAttackCutScreenshot(embedded,
                                                                     CGRectMake(0.05, 0.05, 0.9, 0.9),
                                                                     0.85,
                                                                     &error);
        XCTAssertTrue(screenshot != NULL, @"%@", error);
        if (screenshot) {
            error = nil;
            QCBlindWatermarkQuad corners = {0};
            CGImageRef recovered = QCBlindWatermarkRecoverPerspectiveAuto(screenshot,
                                                                          CGSizeMake(side, side),
                                                                          &corners,
                                                                          &error);
            XCTAssertTrue(recovered != NULL, @"截屏自动恢复失败: %@", error);
            if (recovered) {
                XCTAssertEqualWithAccuracy(corners.topLeft.x, 30.0, 3.0);
                XCTAssertEqualWithAccuracy(corners.topLeft.y, 30.0, 3.0);
                XCTAssertEqualWithAccuracy(corners.bottomRight.x, 570.0, 3.0);
                XCTAssertEqualWithAccuracy(corners.bottomRight.y, 570.0, 3.0);
                QCWatermarkResult *result = QCWatermarkExtract(recovered, NULL);
                XCTAssertEqualObjects(result.text, payload);
                CGImageRelease(recovered);
            }
            CGImageRelease(screenshot);
        }
        // 2. 黑色背景上的非轴对齐透视四边形。
        const double quad[4][2] = {{45, 35}, {560, 60}, {25, 555}, {575, 535}};
        CGImageRef warped = QCFullCreatePerspectiveWarp(embedded, quad, side, side);
        XCTAssertTrue(warped != NULL);
        if (warped) {
            error = nil;
            QCBlindWatermarkQuad corners = {0};
            CGImageRef recovered = QCBlindWatermarkRecoverPerspectiveAuto(warped,
                                                                          CGSizeMake(side, side),
                                                                          &corners,
                                                                          &error);
            XCTAssertTrue(recovered != NULL, @"透视自动恢复失败: %@", error);
            if (recovered) {
                XCTAssertEqualWithAccuracy(corners.topLeft.x, 45.0, 2.0);
                XCTAssertEqualWithAccuracy(corners.topLeft.y, 35.0, 2.0);
                XCTAssertEqualWithAccuracy(corners.topRight.x, 560.0, 2.0);
                XCTAssertEqualWithAccuracy(corners.topRight.y, 60.0, 2.0);
                XCTAssertEqualWithAccuracy(corners.bottomLeft.x, 25.0, 2.0);
                XCTAssertEqualWithAccuracy(corners.bottomLeft.y, 555.0, 2.0);
                XCTAssertEqualWithAccuracy(corners.bottomRight.x, 575.0, 2.0);
                XCTAssertEqualWithAccuracy(corners.bottomRight.y, 535.0, 2.0);
                QCWatermarkResult *result = QCWatermarkExtract(recovered, NULL);
                XCTAssertEqualObjects(result.text, payload);
                CGImageRelease(recovered);
            }
            CGImageRelease(warped);
        }
        // 3. 满屏透视（内容覆盖约 98%，仅四角残留少量背景三角区）应通过角落背景回退检测并恢复。
        const double fullFrameQuad[4][2] = {{10, 8}, {590, 22}, {5, 585}, {596, 579}};
        CGImageRef fullFrameWarped = QCFullCreatePerspectiveWarp(embedded, fullFrameQuad, side, side);
        XCTAssertTrue(fullFrameWarped != NULL);
        if (fullFrameWarped) {
            error = nil;
            QCBlindWatermarkQuad corners = {0};
            CGImageRef recovered = QCBlindWatermarkRecoverPerspectiveAuto(fullFrameWarped,
                                                                          CGSizeMake(side, side),
                                                                          &corners,
                                                                          &error);
            XCTAssertTrue(recovered != NULL, @"满屏透视自动恢复失败: %@", error);
            if (recovered) {
                XCTAssertEqualWithAccuracy(corners.topLeft.x, 10.0, 2.0);
                XCTAssertEqualWithAccuracy(corners.topLeft.y, 8.0, 2.0);
                XCTAssertEqualWithAccuracy(corners.bottomRight.x, 596.0, 2.0);
                XCTAssertEqualWithAccuracy(corners.bottomRight.y, 579.0, 2.0);
                QCWatermarkResult *result = QCWatermarkExtract(recovered, NULL);
                XCTAssertEqualObjects(result.text, payload);
                CGImageRelease(recovered);
            }
            CGImageRelease(fullFrameWarped);
        }
        // 4. 无边框原图应直接成功并返回全图四角。
        QCBlindWatermarkQuad fullCorners = {0};
        CGImageRef direct = QCBlindWatermarkRecoverPerspectiveAuto(embedded,
                                                                   CGSizeMake(side, side),
                                                                   &fullCorners,
                                                                   &error);
        XCTAssertTrue(direct != NULL, @"%@", error);
        if (direct) {
            XCTAssertEqualWithAccuracy(fullCorners.bottomRight.x, side, 0.01);
            XCTAssertEqualWithAccuracy(fullCorners.bottomRight.y, side, 0.01);
            CGImageRelease(direct);
        }
        CGImageRelease(embedded);
    }
    CGImageRelease(base);
}



/// 测试无原图自动裁剪恢复：真实照片裁剪后不提供原图尺寸与裁剪矩形，仅凭核心重复帧头部筛选与软投票解码恢复。
- (void)testCropAutoNoOriginalRecovery {
    NSString *testDir = [NSString stringWithUTF8String:__FILE__].stringByDeletingLastPathComponent;
    NSString *photoPath = [[testDir.stringByDeletingLastPathComponent
        stringByAppendingPathComponent:@"TestImages/Watermark/Photos"]
        stringByAppendingPathComponent:@"27839C0F-37A9-42AD-B9DA-9E9744C38F2A_1_105_c.jpeg"];
    CGImageRef photo = QCFullLoadImageFile(photoPath);
    XCTAssertTrue(photo != NULL, @"无法读取测试照片: %@", photoPath);
    if (!photo) {
        return;
    }
    NSMutableString *payload = [NSMutableString stringWithString:
        @"{\"traceId\":\"t1234\",\"uploadTime\":\"2026-12-25T16:08:00+08:00\",\"app\":\"CarolKit\"}"];
    while ([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding] < 96) {
        [payload appendString:@" "];
    }
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(photo, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        size_t width = CGImageGetWidth(embedded);
        size_t height = CGImageGetHeight(embedded);
        CGRect rect = CGRectMake(99.0 / (CGFloat)width,
                                 177.0 / (CGFloat)height,
                                 466.0 / (CGFloat)width,
                                 827.0 / (CGFloat)height);
        CGImageRef cropped = QCBlindWatermarkAttackCrop(embedded, rect, 1.0, &error);
        XCTAssertTrue(cropped != NULL, @"%@", error);
        if (cropped) {
            error = nil;
            QCWatermarkResult *result = QCBlindWatermarkExtractCropAuto(cropped, &error);
            XCTAssertNotNil(result, @"无原图裁剪恢复失败: %@", error);
            XCTAssertEqualObjects(result.text, payload);
            CGImageRelease(cropped);
        }
        CGImageRelease(embedded);
    }
    CGImageRelease(photo);
}

/// 测试无原图自动裁剪恢复超时：极小超时应尽快返回超时错误，而不是继续完成完整搜索。
- (void)testCropAutoTimeout {
    NSString *testDir = [NSString stringWithUTF8String:__FILE__].stringByDeletingLastPathComponent;
    NSString *photoPath = [[testDir.stringByDeletingLastPathComponent
        stringByAppendingPathComponent:@"TestImages/Watermark/Photos"]
        stringByAppendingPathComponent:@"27839C0F-37A9-42AD-B9DA-9E9744C38F2A_1_105_c.jpeg"];
    CGImageRef photo = QCFullLoadImageFile(photoPath);
    XCTAssertTrue(photo != NULL, @"无法读取测试照片: %@", photoPath);
    if (!photo) {
        return;
    }
    NSMutableString *payload = [NSMutableString stringWithString:
        @"{\"traceId\":\"t1234\",\"uploadTime\":\"2026-12-25T16:08:00+08:00\",\"app\":\"CarolKit\"}"];
    while ([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding] < 96) {
        [payload appendString:@" "];
    }
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(photo, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        size_t width = CGImageGetWidth(embedded);
        size_t height = CGImageGetHeight(embedded);
        CGRect rect = CGRectMake(99.0 / (CGFloat)width,
                                 177.0 / (CGFloat)height,
                                 466.0 / (CGFloat)width,
                                 827.0 / (CGFloat)height);
        CGImageRef cropped = QCBlindWatermarkAttackCrop(embedded, rect, 1.0, &error);
        XCTAssertTrue(cropped != NULL, @"%@", error);
        if (cropped) {
            error = nil;
            NSDate *start = [NSDate date];
            QCWatermarkResult *result = QCBlindWatermarkExtractCropAutoWithTimeout(cropped, 0.000001, &error);
            NSTimeInterval elapsed = -[start timeIntervalSinceNow];
            XCTAssertNil(result, @"极小超时不应成功恢复");
            XCTAssertEqualObjects(error.domain, QCBlindWatermarkRecoveryErrorDomain);
            XCTAssertEqual(error.code, QCBlindWatermarkRecoveryErrorTimeout);
            XCTAssertLessThan(elapsed, 5.0, @"超时后应尽快返回，实际耗时 %.2fs", elapsed);
            CGImageRelease(cropped);
        }
        CGImageRelease(embedded);
    }
    CGImageRelease(photo);
}

/// 测试可容忍 90° 倍数无损整图旋转的无原图自动裁剪恢复：裁剪后再旋转 90°/180°/270° 均应恢复完整 JSON。
- (void)testCropAutoRotationAwareRecovery {
    NSString *testDir = [NSString stringWithUTF8String:__FILE__].stringByDeletingLastPathComponent;
    NSString *photoPath = [[testDir.stringByDeletingLastPathComponent
        stringByAppendingPathComponent:@"TestImages/Watermark/Photos"]
        stringByAppendingPathComponent:@"27839C0F-37A9-42AD-B9DA-9E9744C38F2A_1_105_c.jpeg"];
    CGImageRef photo = QCFullLoadImageFile(photoPath);
    XCTAssertTrue(photo != NULL, @"无法读取测试照片: %@", photoPath);
    if (!photo) {
        return;
    }
    NSMutableString *payload = [NSMutableString stringWithString:
        @"{\"traceId\":\"t1234\",\"uploadTime\":\"2026-12-25T16:08:00+08:00\",\"app\":\"CarolKit\"}"];
    while ([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding] < 96) {
        [payload appendString:@" "];
    }
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(photo, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        size_t width = CGImageGetWidth(embedded);
        size_t height = CGImageGetHeight(embedded);
        CGRect rect = CGRectMake(99.0 / (CGFloat)width,
                                 177.0 / (CGFloat)height,
                                 466.0 / (CGFloat)width,
                                 827.0 / (CGFloat)height);
        CGImageRef cropped = QCBlindWatermarkAttackCrop(embedded, rect, 1.0, &error);
        XCTAssertTrue(cropped != NULL, @"%@", error);
        if (cropped) {
            NSArray<NSNumber *> *angles = @[@90.0, @180.0, @270.0];
            for (NSNumber *angleValue in angles) {
                double angle = angleValue.doubleValue;
                CGSize rotatedSize = (fabs(angle - 180.0) < 1e-6)
                    ? CGSizeMake(466.0, 827.0)
                    : CGSizeMake(827.0, 466.0);
                error = nil;
                CGImageRef rotated = QCBlindWatermarkRecoverRotation(cropped, angle, rotatedSize, &error);
                XCTAssertTrue(rotated != NULL, @"angle %@ 旋转裁剪图失败: %@", angleValue, error);
                if (!rotated) {
                    continue;
                }
                error = nil;
                QCWatermarkResult *result = (fabs(angle - 90.0) < 1e-6)
                    ? QCBlindWatermarkExtractCropAutoRotationAwareWithTimeout(rotated, 30.0, &error)
                    : QCBlindWatermarkExtractCropAutoRotationAware(rotated, &error);
                XCTAssertNotNil(result, @"angle %@ 旋转感知裁剪恢复失败: %@", angleValue, error);
                XCTAssertEqualObjects(result.text, payload, @"angle %@", angleValue);
                CGImageRelease(rotated);
            }
            CGImageRelease(cropped);
        }
        CGImageRelease(embedded);
    }
    CGImageRelease(photo);
}

@end