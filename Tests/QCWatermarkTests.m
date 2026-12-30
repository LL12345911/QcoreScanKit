//
//  QCWatermarkTests.m
//  QCoreTests
//
//  隐藏式数字水印模块测试：生成、PNG/JPEG 提取、已有图片嵌入、文件写出与错误语义。
//

#import <XCTest/XCTest.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <CommonCrypto/CommonDigest.h>
#import <string.h>
#import "QCWatermark.h"
#import "QCWatermarkInternal.h"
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


#pragma mark - 画质验收指标辅助

/// 计算 BT.601 亮度值。
static double QCWatermarkTestLuma(uint8_t r, uint8_t g, uint8_t b) {
    return 0.299 * (double)r + 0.587 * (double)g + 0.114 * (double)b;
}

typedef struct {
    double psnr;
    double mae;
    long long maxDiff;
    long long maxChromaSpread;
    NSUInteger smoothBlockCount;
    double smoothShiftAvg;
    double smoothShiftMax;
    double smoothPixelMAE;
    double smoothSeam;
} QCWatermarkTestMetrics;

/// 计算整图与平滑区域局部画质指标：用于验收水印在天空、白墙、路面等低方差区域的可见块状痕迹。
/// 平滑块定义：8×8 对齐分块内亮度极差 ≤ 10；块均值偏移反映量化水印造成的块级亮度跳变。
static BOOL QCWatermarkTestComputeMetrics(CGImageRef src, CGImageRef dst, QCWatermarkTestMetrics *out) {
    if (!src || !dst || !out) return NO;
    size_t width = CGImageGetWidth(src), height = CGImageGetHeight(src);
    if (CGImageGetWidth(dst) != width || CGImageGetHeight(dst) != height || width < 8 || height < 8) return NO;
    size_t bytes = width * height * 4u;
    uint8_t *sp = calloc(bytes, 1);
    uint8_t *dp = calloc(bytes, 1);
    if (!sp || !dp) { free(sp); free(dp); return NO; }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef sc = CGBitmapContextCreate(sp, width, height, 8, width * 4, cs,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextRef dc = CGBitmapContextCreate(dp, width, height, 8, width * 4, cs,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!sc || !dc) {
        if (sc) CGContextRelease(sc);
        if (dc) CGContextRelease(dc);
        CGColorSpaceRelease(cs); free(sp); free(dp); return NO;
    }
    CGContextDrawImage(sc, CGRectMake(0, 0, width, height), src);
    CGContextDrawImage(dc, CGRectMake(0, 0, width, height), dst);

    double mse = 0.0, mae = 0.0;
    long long maxDiff = 0, maxSpread = 0;
    for (size_t i = 0; i < width * height; i++) {
        size_t o = i * 4u;
        int dr = (int)dp[o] - (int)sp[o];
        int dg = (int)dp[o + 1] - (int)sp[o + 1];
        int db = (int)dp[o + 2] - (int)sp[o + 2];
        mse += (double)(dr * dr + dg * dg + db * db) / 3.0;
        mae += (fabs((double)dr) + fabs((double)dg) + fabs((double)db)) / 3.0;
        long long md = MAX(llabs(dr), MAX(llabs(dg), llabs(db)));
        if (md > maxDiff) maxDiff = md;
        long long spread = MAX(dr, MAX(dg, db)) - MIN(dr, MIN(dg, db));
        if (spread > maxSpread) maxSpread = spread;
    }
    double mseAvg = mse / (double)(width * height);
    double psnr = mseAvg > 0.0 ? 10.0 * log10(255.0 * 255.0 / mseAvg) : 99.0;
    mae /= (double)(width * height);

    NSUInteger smoothCount = 0;
    double shiftSum = 0.0, shiftMax = 0.0, pixelAbsSum = 0.0, seamSum = 0.0;
    NSUInteger pixelCount = 0, seamCount = 0;
    size_t bw = width / 8, bh = height / 8;
    for (size_t by = 0; by < bh; by++) {
        for (size_t bx = 0; bx < bw; bx++) {
            double mn = 255.0, mx = 0.0;
            for (int y = 0; y < 8; y++) {
                for (int x = 0; x < 8; x++) {
                    size_t o = ((by * 8 + y) * width + bx * 8 + x) * 4u;
                    double L = QCWatermarkTestLuma(sp[o], sp[o + 1], sp[o + 2]);
                    if (L < mn) mn = L;
                    if (L > mx) mx = L;
                }
            }
            if (mx - mn > 10.0) continue;
            double dsum = 0.0;
            for (int y = 0; y < 8; y++) {
                for (int x = 0; x < 8; x++) {
                    size_t o = ((by * 8 + y) * width + bx * 8 + x) * 4u;
                    double L1 = QCWatermarkTestLuma(sp[o], sp[o + 1], sp[o + 2]);
                    double L2 = QCWatermarkTestLuma(dp[o], dp[o + 1], dp[o + 2]);
                    double dl = L2 - L1;
                    dsum += dl;
                    pixelAbsSum += fabs(dl);
                    pixelCount++;
                    if (x == 0 && bx > 0) {
                        size_t op = ((by * 8 + y) * width + bx * 8 + x - 1) * 4u;
                        double a1 = QCWatermarkTestLuma(sp[op], sp[op + 1], sp[op + 2]);
                        double a2 = QCWatermarkTestLuma(dp[op], dp[op + 1], dp[op + 2]);
                        seamSum += fabs(dl - (a2 - a1));
                        seamCount++;
                    }
                    if (y == 0 && by > 0) {
                        size_t op = ((by * 8 + y - 1) * width + bx * 8 + x) * 4u;
                        double a1 = QCWatermarkTestLuma(sp[op], sp[op + 1], sp[op + 2]);
                        double a2 = QCWatermarkTestLuma(dp[op], dp[op + 1], dp[op + 2]);
                        seamSum += fabs(dl - (a2 - a1));
                        seamCount++;
                    }
                }
            }
            double shift = fabs(dsum / 64.0);
            smoothCount++;
            shiftSum += shift;
            if (shift > shiftMax) shiftMax = shift;
        }
    }

    out->psnr = psnr;
    out->mae = mae;
    out->maxDiff = maxDiff;
    out->maxChromaSpread = maxSpread;
    out->smoothBlockCount = smoothCount;
    out->smoothShiftAvg = smoothCount > 0 ? shiftSum / (double)smoothCount : 0.0;
    out->smoothShiftMax = shiftMax;
    out->smoothPixelMAE = pixelCount > 0 ? pixelAbsSum / (double)pixelCount : 0.0;
    out->smoothSeam = seamCount > 0 ? seamSum / (double)seamCount : 0.0;

    CGContextRelease(sc);
    CGContextRelease(dc);
    CGColorSpaceRelease(cs);
    free(sp);
    free(dp);
    return YES;
}

/// 创建平滑区域验收样本：kind 0 天空渐变、1 白墙、2 路面。
static CGImageRef QCWatermarkTestCreateSmoothRGBImage(int width, int height, int kind) {
    size_t bytes = (size_t)width * (size_t)height * 4u;
    uint8_t *pixels = calloc(bytes, 1);
    if (!pixels) return NULL;
    for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
            double r, g, b;
            if (kind == 0) {
                double t = (double)y / (double)MAX(height - 1, 1);
                r = 120.0 + 80.0 * t;
                g = 145.0 + 70.0 * t;
                b = 190.0 + 45.0 * t;
            } else if (kind == 1) {
                r = g = b = 215.0;
            } else {
                double noise = (double)((x * 37 + y * 91) % 7 - 3) * 0.6;
                r = g = b = 140.0 + noise;
            }
            size_t o = ((size_t)y * (size_t)width + (size_t)x) * 4u;
            pixels[o] = (uint8_t)llround(r);
            pixels[o + 1] = (uint8_t)llround(g);
            pixels[o + 2] = (uint8_t)llround(b);
            pixels[o + 3] = 255;
        }
    }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixels, (size_t)width, (size_t)height, 8,
                                             (size_t)width * 4u, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) { free(pixels); return NULL; }
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    free(pixels);
    return image;
}

/// 读取黄金样本目录中的 PNG 为 RGBA8 原始字节（与 Python 端 np.asarray(img.convert("RGBA")) 一致）。
/// @param path PNG 文件路径。
/// @param outWidth 接收图片宽度，可为 NULL。
/// @param outHeight 接收图片高度，可为 NULL。
/// @return 返回紧密排列的 RGBA8 数据；读取失败返回 nil。
static NSData *QCGoldenReadRGBA(NSString *path, size_t *outWidth, size_t *outHeight) {
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) {
        return nil;
    }
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    CFRelease(source);
    if (!image) {
        return nil;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    size_t bytesPerRow = width * 4;
    uint8_t *pixels = (uint8_t *)calloc(height, bytesPerRow);
    if (!pixels) {
        CGImageRelease(image);
        return nil;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, width, height, 8, bytesPerRow, colorSpace,
                                                 kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(pixels);
        CGImageRelease(image);
        return nil;
    }
    CGContextSetRGBFillColor(context, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(context, CGRectMake(0, 0, (CGFloat)width, (CGFloat)height));
    CGContextDrawImage(context, CGRectMake(0, 0, (CGFloat)width, (CGFloat)height), image);
    CGContextRelease(context);
    CGImageRelease(image);
    if (outWidth) {
        *outWidth = width;
    }
    if (outHeight) {
        *outHeight = height;
    }
    return [NSData dataWithBytes:pixels length:height * bytesPerRow];
}

/// 计算 RGBA8 原始字节的 SHA-256 十六进制串（与 Python 端 hashlib.sha256(rgba.tobytes()) 一致）。
/// @param data RGBA8 原始字节。
/// @return 返回 64 位小写十六进制字符串。
static NSString *QCGoldenSHA256Hex(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

@interface QCWatermarkTests : XCTestCase
@end

@implementation QCWatermarkTests

#pragma mark - 配置与结果模型

- (void)testDefaultOptionsAndLimits {
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    XCTAssertEqualWithAccuracy(options.strength, 24.0, 1e-9);
    XCTAssertEqual(options.algorithm, QCWatermarkAlgorithmDCTDifferential);
    XCTAssertFalse(options.lumaOnly);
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

- (void)testExtendedBlindVersion5StrongRSAndInterleaveRoundTrip {
    // 828×622 在 650 字节载荷下自动选用 64 字节 RS 校验 + 比特交织（version = 5）。
    NSString *payload = [@"" stringByPaddingToLength:650 withString:@"K" startingAtIndex:0];
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    CGImageRef source = QCWatermarkTestCreateSolidImage(828, 622, 140);
    XCTAssertTrue(source != NULL);
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(source, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        QCWatermarkResult *result = QCWatermarkExtract(embedded, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqualObjects(result.text, payload);
        XCTAssertTrue(result.extended);
        NSData *jpegData = QCWatermarkTestJPEGData(embedded, 0.85);
        XCTAssertNotNil(jpegData);
        CGImageRef jpegImage = QCWatermarkTestImageFromData(jpegData);
        XCTAssertTrue(jpegImage != NULL);
        error = nil;
        QCWatermarkResult *jpegResult = QCWatermarkExtract(jpegImage, &error);
        XCTAssertNotNil(jpegResult, @"JPEG v5 扩展提取失败：%@", error);
        XCTAssertEqualObjects(jpegResult.text, payload);
        CGImageRelease(jpegImage);
        CGImageRelease(embedded);
    }
    CGImageRelease(source);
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
    // Embed 为 Create 契约（+1 所有权），预期失败的返回值同样走统一释放。
    CGImageRelease(rejected);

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

/// 校验扩展盲水印保持色度通道不变：像素 RGB 增量应一致，不应出现彩色块状失真。
- (void)testExtendedBlindKeepsChromaUnchanged {
    NSString *payload = [@"" stringByPaddingToLength:300 withString:@"C" startingAtIndex:0];
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    CGImageRef solid = QCWatermarkTestCreateSolidImage(600, 600, 140);
    XCTAssertTrue(solid != NULL);
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(solid, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (!embedded) {
        CGImageRelease(solid);
        return;
    }

    size_t width = 600, height = 600;
    size_t bytesPerRow = width * 4;
    uint8_t *srcPixels = calloc(height * bytesPerRow, 1);
    uint8_t *dstPixels = calloc(height * bytesPerRow, 1);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef srcContext = CGBitmapContextCreate(srcPixels, width, height, 8, bytesPerRow, colorSpace,
                                                    kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextRef dstContext = CGBitmapContextCreate(dstPixels, width, height, 8, bytesPerRow, colorSpace,
                                                    kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    XCTAssertTrue(srcContext != NULL && dstContext != NULL);
    if (srcContext && dstContext) {
        CGContextDrawImage(srcContext, CGRectMake(0, 0, width, height), solid);
        CGContextDrawImage(dstContext, CGRectMake(0, 0, width, height), embedded);
        NSInteger maxSpread = 0;
        for (size_t i = 0; i < width * height; i++) {
            size_t offset = i * 4;
            NSInteger dr = (NSInteger)dstPixels[offset] - (NSInteger)srcPixels[offset];
            NSInteger dg = (NSInteger)dstPixels[offset + 1] - (NSInteger)srcPixels[offset + 1];
            NSInteger db = (NSInteger)dstPixels[offset + 2] - (NSInteger)srcPixels[offset + 2];
            NSInteger spread = MAX(dr, MAX(dg, db)) - MIN(dr, MIN(dg, db));
            if (spread > maxSpread) {
                maxSpread = spread;
            }
        }
        XCTAssertLessThanOrEqual(maxSpread, 2, @"扩展水印不应改变色度导致彩色块，RGB 增量差=%ld", (long)maxSpread);
    }
    if (srcContext) {
        CGContextRelease(srcContext);
    }
    if (dstContext) {
        CGContextRelease(dstContext);
    }
    CGColorSpaceRelease(colorSpace);
    free(srcPixels);
    free(dstPixels);
    CGImageRelease(embedded);
    CGImageRelease(solid);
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


#pragma mark - 上传紧凑水印

/// 校验紧凑短载荷 + 仅亮度 + strength=24：固定 256-bit 帧直接提取、JPEG/HEIC 重编码提取与通道稳定性。
- (void)testCompactBlindLumaOnlyRoundTripAndFormats {
    NSString *payload = @"W1:AbCdEfGhIjKlMnOpQrStUv";
    XCTAssertEqual([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding], (NSUInteger)25);
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    options.strength = 24.0;
    options.lumaOnly = YES;

    CGImageRef source = QCWatermarkTestCreateSmoothRGBImage(800, 450, 2);
    XCTAssertTrue(source != NULL);
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(source, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (!embedded) {
        CGImageRelease(source);
        return;
    }

    QCWatermarkTestMetrics metrics;
    XCTAssertTrue(QCWatermarkTestComputeMetrics(source, embedded, &metrics));
    XCTAssertLessThanOrEqual(metrics.maxChromaSpread, 2, @"仅亮度固定帧不应产生彩色块");
    XCTAssertGreaterThan(metrics.psnr, 42.8);
    XCTAssertLessThan(metrics.smoothShiftAvg, 1.3);
    XCTAssertLessThanOrEqual(metrics.smoothShiftMax, 3.2);
    XCTAssertLessThan(metrics.smoothSeam, 1.65);

    error = nil;
    QCWatermarkResult *result = QCWatermarkExtract(embedded, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqualObjects(result.text, payload);
    XCTAssertEqual(result.algorithm, QCWatermarkAlgorithmBlindDWT);
    XCTAssertFalse(result.extended);
    XCTAssertEqual(result.frameBits, (NSUInteger)256);
    // 先按旧版三通道尝试时也可能解码成功（Y 通道信号占优），因此仅校验分块数覆盖载体网格。
    XCTAssertGreaterThanOrEqual(result.blockCount, (NSUInteger)(100u * 56u));

    NSData *jpegData = QCWatermarkTestJPEGData(embedded, 0.85);
    XCTAssertNotNil(jpegData);
    CGImageRef jpegImage = QCWatermarkTestImageFromData(jpegData);
    XCTAssertTrue(jpegImage != NULL);
    error = nil;
    QCWatermarkResult *jpegResult = QCWatermarkExtract(jpegImage, &error);
    XCTAssertNotNil(jpegResult, @"JPEG 紧凑水印提取失败：%@", error);
    XCTAssertEqualObjects(jpegResult.text, payload);

    NSData *heicData = QCWatermarkTestHEICData(embedded, 0.85);
    XCTAssertNotNil(heicData);
    CGImageRef heicImage = QCWatermarkTestImageFromData(heicData);
    XCTAssertTrue(heicImage != NULL);
    error = nil;
    QCWatermarkResult *heicResult = QCWatermarkExtract(heicImage, &error);
    XCTAssertNotNil(heicResult, @"HEIC 紧凑水印提取失败：%@", error);
    XCTAssertEqualObjects(heicResult.text, payload);

    CGImageRelease(heicImage);
    CGImageRelease(jpegImage);
    CGImageRelease(embedded);
    CGImageRelease(source);
}

/// 校验天空、白墙、路面三类平滑样本的局部画质验收阈值，避免仅看整图 PSNR 掩盖块状痕迹。
- (void)testCompactBlindSmoothSamplesQuality {
    NSString *payload = @"W1:AbCdEfGhIjKlMnOpQrStUv";
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    options.strength = 24.0;
    options.lumaOnly = YES;
    for (int kind = 0; kind < 3; kind++) {
        CGImageRef source = QCWatermarkTestCreateSmoothRGBImage(800, 450, kind);
        XCTAssertTrue(source != NULL);
        NSError *error = nil;
        CGImageRef embedded = QCWatermarkEmbedImage(source, payload, &options, &error);
        XCTAssertTrue(embedded != NULL, @"kind=%d %@", kind, error);
        if (embedded) {
            QCWatermarkTestMetrics metrics;
            XCTAssertTrue(QCWatermarkTestComputeMetrics(source, embedded, &metrics));
            XCTAssertEqual(metrics.smoothBlockCount, (NSUInteger)(100u * 56u));
            XCTAssertGreaterThan(metrics.psnr, 42.8, @"kind=%d", kind);
            XCTAssertLessThan(metrics.smoothShiftAvg, 1.3, @"kind=%d", kind);
            XCTAssertLessThanOrEqual(metrics.smoothShiftMax, 3.2, @"kind=%d", kind);
            XCTAssertLessThan(metrics.smoothSeam, 1.65, @"kind=%d", kind);
            CGImageRelease(embedded);
        }
        CGImageRelease(source);
    }
}

/// 校验 visibilityOptimized 默认关闭、平滑样本画质相对旧量化提升，且直接/JPEG 提取保持一致。
- (void)testBlindVisibilityOptimizedReducesSmoothArtifacts {
    QCBlindWatermarkOptions defaults = QCBlindWatermarkOptionsDefault();
    XCTAssertFalse(defaults.visibilityOptimized);
    NSString *payload = @"W1:AbCdEfGhIjKlMnOpQrStUv";
    QCBlindWatermarkOptions legacy = defaults;
    legacy.lumaOnly = YES;
    QCBlindWatermarkOptions optimized = legacy;
    optimized.visibilityOptimized = YES;
    for (int kind = 0; kind < 3; kind++) {
        CGImageRef source = QCWatermarkTestCreateSmoothRGBImage(800, 450, kind);
        XCTAssertTrue(source != NULL);
        NSError *legacyError = nil;
        CGImageRef legacyImage = QCBlindWatermarkEmbedImage(source, payload, &legacy, &legacyError);
        NSError *optimizedError = nil;
        CGImageRef optimizedImage = QCBlindWatermarkEmbedImage(source, payload, &optimized, &optimizedError);
        XCTAssertTrue(legacyImage != NULL, @"%@", legacyError);
        XCTAssertTrue(optimizedImage != NULL, @"%@", optimizedError);
        if (legacyImage && optimizedImage) {
            QCWatermarkTestMetrics legacyMetrics;
            QCWatermarkTestMetrics optimizedMetrics;
            XCTAssertTrue(QCWatermarkTestComputeMetrics(source, legacyImage, &legacyMetrics));
            XCTAssertTrue(QCWatermarkTestComputeMetrics(source, optimizedImage, &optimizedMetrics));
            XCTAssertGreaterThan(optimizedMetrics.psnr, legacyMetrics.psnr + 1.2, @"kind=%d", kind);
            XCTAssertLessThan(optimizedMetrics.smoothShiftAvg, legacyMetrics.smoothShiftAvg, @"kind=%d", kind);
            XCTAssertLessThan(optimizedMetrics.smoothSeam, legacyMetrics.smoothSeam, @"kind=%d", kind);
            NSError *extractError = nil;
            QCBlindWatermarkResult *result = QCBlindWatermarkExtract(optimizedImage, &optimized, &extractError);
            XCTAssertNotNil(result, @"%@", extractError);
            XCTAssertEqualObjects(result.text, payload);
            NSData *jpeg = QCWatermarkTestJPEGData(optimizedImage, 0.85);
            CGImageRef decoded = QCWatermarkTestImageFromData(jpeg);
            XCTAssertTrue(decoded != NULL);
            if (decoded) {
                extractError = nil;
                QCBlindWatermarkResult *jpegResult = QCBlindWatermarkExtract(decoded, &optimized, &extractError);
                XCTAssertNotNil(jpegResult, @"%@", extractError);
                XCTAssertEqualObjects(jpegResult.text, payload);
                CGImageRelease(decoded);
            }
            CGImageRelease(optimizedImage);
            CGImageRelease(legacyImage);
        }
        CGImageRelease(source);
    }
}

/// 若仓库内存在水印实拍测试图，则抽样校验真实路面照片的画质与重编码提取。
- (void)testCompactBlindRealPhotoSamplesIfAvailable {
    NSString *testsDir = [@(__FILE__) stringByDeletingLastPathComponent];
    NSString *photoDir = [[testsDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"TestImages/Watermark/Photos"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:photoDir]) {
        return;
    }
    NSString *payload = @"W1:AbCdEfGhIjKlMnOpQrStUv";
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    options.strength = 24.0;
    options.lumaOnly = YES;
    NSArray<NSString *> *names = @[
        @"5757127B-7866-4A36-A603-7D0DB0384239.jpeg",
        @"28166407-1DCD-4F74-8663-3369FF68AC44.jpeg",
        @"79B88CF0-99AE-4772-9102-97E077A813C0.jpeg",
    ];
    for (NSString *name in names) {
        NSData *data = [NSData dataWithContentsOfFile:[photoDir stringByAppendingPathComponent:name]];
        CGImageRef source = QCWatermarkTestImageFromData(data);
        XCTAssertTrue(source != NULL, @"%@", name);
        if (!source) continue;
        NSError *error = nil;
        CGImageRef embedded = QCWatermarkEmbedImage(source, payload, &options, &error);
        XCTAssertTrue(embedded != NULL, @"%@ %@", name, error);
        if (embedded) {
            // 防御性清零：ComputeMetrics 的填充契约无法被分析器跨函数证明，
            // 显式置零后未填充字段退化为确定值而非垃圾值。
            QCWatermarkTestMetrics metrics;
            memset(&metrics, 0, sizeof(metrics));
            XCTAssertTrue(QCWatermarkTestComputeMetrics(source, embedded, &metrics));
            XCTAssertGreaterThan(metrics.psnr, 41.0, @"%@", name);
            XCTAssertLessThan(metrics.smoothShiftAvg, 1.8, @"%@", name);
            XCTAssertLessThanOrEqual(metrics.smoothShiftMax, 4.0, @"%@", name);
            XCTAssertLessThan(metrics.smoothSeam, 2.8, @"%@", name);
            NSData *heic = QCWatermarkTestHEICData(embedded, 0.85);
            CGImageRef decoded = QCWatermarkTestImageFromData(heic);
            XCTAssertTrue(decoded != NULL, @"%@", name);
            error = nil;
            QCWatermarkResult *res = QCWatermarkExtract(decoded, &error);
            XCTAssertNotNil(res, @"%@ HEIC 提取失败：%@", name, error);
            XCTAssertEqualObjects(res.text, payload);
            if (decoded) CGImageRelease(decoded);
            CGImageRelease(embedded);
        }
        CGImageRelease(source);
    }
}

/// 校验小图容量不足时按字段重要性逐项丢弃次要字段，直到载荷能容纳为止。
- (void)testSmallImagePriorityPayloadFitting {
    // 小图推荐容量：核心帧可用（≥120）优先 120；不满足核心帧时退回固定帧/扩展帧实际可用容量。
    XCTAssertEqual(QCWatermarkRecommendedPayloadCapacity(300, 300), 120u);
    XCTAssertEqual(QCWatermarkRecommendedPayloadCapacity(220, 220), 58u);
    XCTAssertEqual(QCWatermarkRecommendedPayloadCapacity(184, 184), 58u);
    XCTAssertEqual(QCWatermarkRecommendedPayloadCapacity(180, 180), 26u);
    XCTAssertEqual(QCWatermarkRecommendedPayloadCapacity(92, 83), 0u);

    NSString *traceId = @"3F2504E0-4F89-41D3-9A0C-0305E82C3301";
    NSDictionary *metadata = @{
        @"traceId": traceId,
        @"uploadTime": @"2026-12-25 21:00:00",
        @"app": @"RoadDoctor",
        @"companyCode": @"CAROL",
        @"companyId": @"10086",
        @"userId": @"u_123456",
        @"extra": @{@"note": @"extra payload should be dropped first"},
        @"remark": @"remark",
        @"appBuildNumber": @"1.0(1)",
        @"timeZone": @"Asia/Shanghai",
        @"locale": @"zh_CN",
        @"userName": @"tester",
        @"realName": @"测试用户",
        @"companyName": @"CarolTech",
        @"device": @"iPhone",
        @"nameFlag": @"1",
        @"image": @"RoadDoctor/PatrolImgs/Images/a.jpg",
        @"objectKey": @"RoadDoctor/PatrolImgs/Images/a.jpg",
    };

    // 容量充足：完整 JSON 原样返回，不丢弃字段。
    BOOL truncated = YES;
    NSData *full = QCWatermarkCompactPayloadDataFittingCapacity(metadata, 10000u, &truncated);
    XCTAssertNotNil(full);
    XCTAssertFalse(truncated);
    NSDictionary *fullObj = [NSJSONSerialization JSONObjectWithData:full options:0 error:nil];
    XCTAssertEqualObjects(fullObj, metadata);

    // 容量不足但仍可容纳 JSON：保留全部核心字段，次要字段按 dropOrder 从最不重要开始丢弃，且保留的是连续后缀。
    NSArray<NSString *> *dropOrder = @[
        @"extra", @"remark", @"appBuildNumber", @"timeZone", @"locale",
        @"userName", @"realName", @"companyName", @"device",
        @"nameFlag", @"image", @"objectKey",
    ];
    unsigned long previousRetainedCount = NSUIntegerMax;
    for (NSNumber *capNum in @[@320, @280, @240]) {
        NSUInteger cap = capNum.unsignedIntegerValue;
        truncated = NO;
        NSData *data = QCWatermarkCompactPayloadDataFittingCapacity(metadata, cap, &truncated);
        XCTAssertNotNil(data, @"capacity=%lu", (unsigned long)cap);
        XCTAssertLessThanOrEqual(data.length, cap);
        XCTAssertTrue(truncated);
        NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        XCTAssertNotNil(obj);
        for (NSString *core in @[@"traceId", @"uploadTime", @"app", @"companyCode", @"companyId", @"userId"]) {
            XCTAssertEqualObjects(obj[core], metadata[core]);
        }
        BOOL sawRetained = NO;
        unsigned long retainedSecondary = 0;
        for (NSString *key in dropOrder) {
            BOOL retained = obj[key] != nil;
            if (retained) {
                retainedSecondary++;
                sawRetained = YES;
            } else {
                XCTAssertFalse(sawRetained, @"容量 %lu 下丢弃顺序应由次要到重要连续裁剪：%@", (unsigned long)cap, key);
            }
        }
        XCTAssertLessThanOrEqual(retainedSecondary, previousRetainedCount);
        previousRetainedCount = retainedSecondary;
    }

    // 核心字段 JSON 也放不下：继续丢弃次要核心字段与结构字段，但始终保持合法 JSON（不再回退 v1| 紧凑串）。
    truncated = NO;
    NSData *minimal = QCWatermarkCompactPayloadDataFittingCapacity(metadata, 54u, &truncated);
    XCTAssertNotNil(minimal);
    XCTAssertTrue(truncated);
    XCTAssertLessThanOrEqual(minimal.length, 54u);
    NSString *minimalText = [[NSString alloc] initWithData:minimal encoding:NSUTF8StringEncoding];
    XCTAssertFalse([minimalText hasPrefix:@"v1|"]);
    NSDictionary *minimalObj = [NSJSONSerialization JSONObjectWithData:minimal options:0 error:nil];
    XCTAssertNotNil(minimalObj);
    XCTAssertEqualObjects(minimalObj[@"traceId"], traceId);
    XCTAssertNil(minimalObj[@"schema"]);
    XCTAssertNil(minimalObj[@"version"]);
    XCTAssertNil(minimalObj[@"truncated"]);
    NSString *expectedMinimal = [NSString stringWithFormat:@"{\"traceId\":\"%@\"}", traceId];
    XCTAssertEqualObjects(minimalText, expectedMinimal);
    XCTAssertNil(QCWatermarkCompactPayloadDataFittingCapacity(metadata, 49u, NULL));
    XCTAssertNil(QCWatermarkCompactPayloadDataFittingCapacity(metadata, 40u, NULL));

    NSDictionary *shortTrace = @{@"traceId": @"T-1001"};
    truncated = NO;
    NSData *shortData = QCWatermarkCompactPayloadDataFittingCapacity(shortTrace, 20u, &truncated);
    XCTAssertNotNil(shortData);
    XCTAssertFalse(truncated);
    XCTAssertEqualObjects([[NSString alloc] initWithData:shortData encoding:NSUTF8StringEncoding], @"{\"traceId\":\"T-1001\"}");
    XCTAssertNil(QCWatermarkCompactPayloadDataFittingCapacity(shortTrace, 19u, NULL));

    // 300×300 小图（无法使用核心重复帧）验证优先级载荷可实际嵌入并直接提取。
    CGImageRef source = QCWatermarkTestCreateSolidImage(300, 300, 128);
    XCTAssertTrue(source != NULL);
    truncated = NO;
    NSData *smallData = QCWatermarkCompactPayloadDataFittingCapacity(metadata, 120u, &truncated);
    XCTAssertNotNil(smallData);
    NSString *smallPayload = [[NSString alloc] initWithData:smallData encoding:NSUTF8StringEncoding];
    XCTAssertLessThanOrEqual(smallData.length, 120u);
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(source, smallPayload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        error = nil;
        QCWatermarkResult *res = QCWatermarkExtract(embedded, &error);
        XCTAssertNotNil(res, @"300×300 优先级载荷提取失败：%@", error);
        XCTAssertEqualObjects(res.text, smallPayload);
        CGImageRelease(embedded);
    }
    CGImageRelease(source);
}

/// 校验高鲁棒核心重复帧（version = 6）自动嵌入/提取、推荐容量与 90° 无损旋转回退。
- (void)testCoreRobustRepeatedFrameRoundTrip {
    XCTAssertEqual(QCWatermarkRecommendedPayloadCapacity(600, 600), 120u);
    XCTAssertGreaterThan(QCWatermarkRecommendedPayloadCapacity(2000, 2000), 120u);

    // 96 字节优先 JSON：>58 字节且 <=120 字节，自动走核心重复帧。
    NSMutableString *payload = [NSMutableString stringWithString:@"{"];
    for (NSUInteger i = 0; i < 96 - 2; i++) {
        [payload appendString:@"a"];
    }
    [payload appendString:@"}"];
    XCTAssertEqual([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding], 96u);

    // 带随机纹理的载体避免纯色图在旋转/划分上的退化情况。
    CGImageRef source = QCWatermarkTestCreateSolidImage(665, 1182, 132);
    XCTAssertTrue(source != NULL);
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    options.algorithm = QCWatermarkAlgorithmBlindDWT;
    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(source, payload, &options, &error);
    XCTAssertTrue(embedded != NULL, @"%@", error);
    if (embedded) {
        error = nil;
        QCWatermarkResult *result = QCWatermarkExtract(embedded, &error);
        XCTAssertNotNil(result, @"%@", error);
        XCTAssertEqualObjects(result.text, payload);
        XCTAssertEqual(result.algorithm, QCWatermarkAlgorithmBlindDWT);
        XCTAssertEqual(result.frameBits, 2040u);
        XCTAssertTrue(result.extended);
        CGImageRelease(embedded);
    }
    CGImageRelease(source);
}

/// 跨端黄金样本：读取 TestImages/Watermark/Golden/golden.json，
/// DCT 载体像素须与 Python 记录的 SHA-256 严格一致（两端逐字节相同）；
/// 全部载体与攻击样本的提取文本须与记录载荷一致。
- (void)testGoldenSamplesCrossPlatformParity {
    NSString *testsDir = [@(__FILE__) stringByDeletingLastPathComponent];
    NSString *goldenDir = [[testsDir stringByDeletingLastPathComponent]
                           stringByAppendingPathComponent:@"TestImages/Watermark/Golden"];
    NSString *jsonPath = [goldenDir stringByAppendingPathComponent:@"golden.json"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:jsonPath]) {
        return;
    }
    NSData *jsonData = [NSData dataWithContentsOfFile:jsonPath];
    XCTAssertNotNil(jsonData, @"golden.json 读取失败");
    if (!jsonData) {
        return;
    }
    NSError *jsonError = nil;
    NSDictionary *root = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:&jsonError];
    XCTAssertNotNil(root, @"golden.json 解析失败：%@", jsonError);
    NSArray<NSDictionary *> *samples = root[@"samples"];
    XCTAssertGreaterThanOrEqual(samples.count, (NSUInteger)5, @"黄金样本数量不足");
    NSUInteger attackChecked = 0;
    for (NSDictionary *sample in samples) {
        NSString *name = sample[@"name"];
        NSString *payload = sample[@"payload"];
        NSString *png = sample[@"png"];
        NSString *pixelSHA = sample[@"pixel_sha256"];
        BOOL pixelStrict = [sample[@"pixel_strict"] boolValue];
        NSString *path = [goldenDir stringByAppendingPathComponent:png];
        CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
        XCTAssertNotNil((__bridge id)source, @"缺少样本 %@", name);
        if (!source) {
            continue;
        }
        CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
        CFRelease(source);
        XCTAssertNotNil((__bridge id)image, @"样本解码失败 %@", name);
        if (!image) {
            continue;
        }
        NSError *extractError = nil;
        QCWatermarkResult *result = QCWatermarkExtract(image, &extractError);
        XCTAssertTrue(result != nil && [result.text isEqualToString:payload],
                      @"%@ 提取结果 %@ != %@（%@）", name, result.text, payload, extractError.localizedDescription);
        CGImageRelease(image);
        if (pixelStrict) {
            NSData *rgba = QCGoldenReadRGBA(path, NULL, NULL);
            XCTAssertEqualObjects(QCGoldenSHA256Hex(rgba), pixelSHA, @"%@ 像素哈希与 Python 不一致", name);
        }
        for (NSDictionary *attack in sample[@"attacks"]) {
            NSString *attackPath = [goldenDir stringByAppendingPathComponent:attack[@"png"]];
            CGImageSourceRef attackSource = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:attackPath], NULL);
            CGImageRef attackImage = attackSource ? CGImageSourceCreateImageAtIndex(attackSource, 0, NULL) : NULL;
            if (attackSource) {
                CFRelease(attackSource);
            }
            XCTAssertNotNil((__bridge id)attackImage, @"攻击样本解码失败 %@/%@", name, attack[@"name"]);
            if (!attackImage) {
                continue;
            }
            QCWatermarkResult *attackResult = QCWatermarkExtract(attackImage, NULL);
            XCTAssertTrue(attackResult != nil && [attackResult.text isEqualToString:payload],
                          @"%@/%@ 提取结果 %@ != %@", name, attack[@"name"], attackResult.text, payload);
            CGImageRelease(attackImage);
            attackChecked++;
        }
    }
    XCTAssertGreaterThanOrEqual(attackChecked, (NSUInteger)10, @"攻击样本覆盖不足");
}

/// 校验 TestImages 分类目录、各分类 manifest 与实际图片文件一致，确保测试图片整理结果可回归。
- (void)testTestImagesClassificationAndWatermarkManifest {
    NSString *testsDir = [@(__FILE__) stringByDeletingLastPathComponent];
    NSString *repoRoot = [testsDir stringByDeletingLastPathComponent];
    NSString *root = [repoRoot stringByAppendingPathComponent:@"TestImages"];
    NSFileManager *fm = NSFileManager.defaultManager;
    XCTAssertFalse([fm fileExistsAtPath:[repoRoot stringByAppendingPathComponent:@"testImage_water"]],
                   @"testImage_water 应已合并并移除");

    NSDictionary<NSString *, NSNumber *> *manifestCounts = @{
        @"QR": @53,
        @"OneD": @32,
        @"TwoD": @24,
        @"Watermark": @285,
    };
    for (NSString *sub in manifestCounts) {
        NSString *dir = [root stringByAppendingPathComponent:sub];
        NSString *manifestPath = [dir stringByAppendingPathComponent:@"manifest.json"];
        NSData *raw = [NSData dataWithContentsOfFile:manifestPath];
        XCTAssertNotNil(raw, @"缺少 manifest: %@", manifestPath);
        if (!raw) continue;
        NSArray *entries = [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil];
        XCTAssertTrue([entries isKindOfClass:NSArray.class], @"%@ manifest 非数组", sub);
        XCTAssertEqual(entries.count, manifestCounts[sub].unsignedIntegerValue, @"%@ manifest 数量", sub);
        for (NSDictionary *entry in entries) {
            if (![entry isKindOfClass:NSDictionary.class]) { XCTFail(@"%@ manifest 条目非法", sub); continue; }
            NSString *rel = entry[@"file"] ?: entry[@"filename"];
            XCTAssertTrue([rel isKindOfClass:NSString.class] && rel.length > 0, @"%@ manifest 缺少文件名", sub);
            if (![rel isKindOfClass:NSString.class]) continue;
            NSString *filePath = [dir stringByAppendingPathComponent:rel];
            XCTAssertTrue([fm fileExistsAtPath:filePath], @"%@ 图片不存在: %@", sub, rel);
        }
    }

    // 水印清单分类数量与尺寸元数据核对。
    NSString *wmDir = [root stringByAppendingPathComponent:@"Watermark"];
    NSData *wmRaw = [NSData dataWithContentsOfFile:[wmDir stringByAppendingPathComponent:@"manifest.json"]];
    NSArray *wmEntries = wmRaw ? [NSJSONSerialization JSONObjectWithData:wmRaw options:0 error:nil] : nil;
    NSMutableDictionary<NSString *, NSNumber *> *categoryCounts = [NSMutableDictionary dictionary];
    for (NSDictionary *entry in wmEntries) {
        NSString *category = entry[@"category"];
        if ([category isKindOfClass:NSString.class]) {
            categoryCounts[category] = @(categoryCounts[category].integerValue + 1);
        }
        NSString *rel = entry[@"file"];
        if (![rel isKindOfClass:NSString.class]) continue;
        NSString *filePath = [wmDir stringByAppendingPathComponent:rel];
        CGImageRef image = QCWatermarkTestImageFromData([NSData dataWithContentsOfFile:filePath]);
        XCTAssertTrue(image != NULL, @"水印样本无法读取: %@", rel);
        if (!image) continue;
        if ([entry[@"width"] isKindOfClass:NSNumber.class]) {
            XCTAssertEqual(CGImageGetWidth(image), [entry[@"width"] unsignedLongValue], @"%@ 宽度不一致", rel);
        }
        if ([entry[@"height"] isKindOfClass:NSNumber.class]) {
            XCTAssertEqual(CGImageGetHeight(image), [entry[@"height"] unsignedLongValue], @"%@ 高度不一致", rel);
        }
        CGImageRelease(image);
    }
    XCTAssertEqualObjects(categoryCounts[@"carrier"], @2);
    XCTAssertEqualObjects(categoryCounts[@"photo"], @278);
    XCTAssertEqualObjects(categoryCounts[@"qr_screenshot"], @5);

    // 非 manifest 图片数量核对：QR 53、OneD 32、TwoD 24、MaxiCode 5、水印子目录 2/53/5。
    NSArray<NSString *> *imageExts = @[@"png", @"jpg", @"jpeg", @"heic"];
    NSDictionary<NSString *, NSNumber *> *fileCounts = @{
        @"QR": @53,
        @"OneD": @32,
        @"TwoD": @24,
        @"MaxiCode": @5,
        @"Watermark/Carrier": @2,
        @"Watermark/Photos": @278,
        @"Watermark/QR": @5,
    };
    for (NSString *sub in fileCounts) {
        NSString *dir = [root stringByAppendingPathComponent:sub];
        NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:dir error:nil];
        NSUInteger images = 0;
        for (NSString *name in names) {
            if ([imageExts containsObject:name.pathExtension.lowercaseString]) images++;
        }
        XCTAssertEqual(images, fileCounts[sub].unsignedIntegerValue, @"%@ 图片数量", sub);
    }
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

/// 返回 NULL 的 CGImageRef。测试 .m 处于 nullability 未审计区，返回类型为
/// _Null_unspecified，可显式验证 nonnull 契约参数的 NULL 防御路径而不触发
/// NullPassedToNonnull 告警（禁止用 diagnostic 屏蔽实现）。
static CGImageRef QCWatermarkTestNullImage(void) {
    return NULL;
}

- (void)testExtractErrors {
    NSError *error = nil;
    // 公开契约 image 为 nonnull，此处刻意传入 NULL 验证实现端的防御处理
    //（应返回 QCWatermarkErrorNilImage 而非崩溃）。
    XCTAssertNil(QCWatermarkExtract(QCWatermarkTestNullImage(), &error));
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

/// 提取时间预算/取消：过期 deadline 或取消回调在阶段边界短路返回 nil 且不设置 error；
/// 默认（deadline=0、cancel=nil）与公开 QCWatermarkExtract 行为一致。
- (void)testExtractRunControlDeadlineAndCancel {
    NSError *error = nil;
    CGImageRef plain = QCWatermarkTestCreateSolidImage(320, 320, 128);
    // 过期时间预算：无水印图片在旋转回退边界短路，返回 nil 且不设置 error。
    XCTAssertNil(QCWatermarkExtractWithRunControl(plain, CFAbsoluteTimeGetCurrent() - 1.0, nil, &error));
    XCTAssertNil(error);
    // 取消回调：同样短路且不设置 error。
    XCTAssertNil(QCWatermarkExtractWithRunControl(plain, 0.0, ^BOOL{ return YES; }, &error));
    XCTAssertNil(error);
    CGImageRelease(plain);

    // 含水印载体：不限时与未来 deadline 均正常提取，结果与公开入口一致。
    CGImageRef carrier = QCWatermarkCreateCarrierImage(@"Qcore-RunControl", 600, 600, NULL, &error);
    XCTAssertTrue(carrier != NULL);
    QCWatermarkResult *baseline = QCWatermarkExtract(carrier, &error);
    XCTAssertEqualObjects(baseline.text, @"Qcore-RunControl");
    QCWatermarkResult *unlimited = QCWatermarkExtractWithRunControl(carrier, 0.0, nil, &error);
    XCTAssertEqualObjects(unlimited.text, @"Qcore-RunControl");
    QCWatermarkResult *future = QCWatermarkExtractWithRunControl(carrier, CFAbsoluteTimeGetCurrent() + 60.0, nil, &error);
    XCTAssertEqualObjects(future.text, @"Qcore-RunControl");
    CGImageRelease(carrier);
}


- (void)testP5DCTAdaptiveStrength {
    // P5 画质开关：默认关闭位流不变；开启后纹理区强度提升，提取端符号判决不受影响。
    NSString *payload = @"p5-dct-adaptive-2026";
    NSError *error = nil;
    QCWatermarkOptions off = QCWatermarkOptionsDefault();
    XCTAssertFalse(off.adaptiveStrength);
    XCTAssertFalse(off.textureVisibility);
    NSData *offPNG = QCWatermarkGeneratePNGData(payload, 600, 600, &off, &error);
    XCTAssertNotNil(offPNG, @"%@", error);
    QCWatermarkOptions on = off;
    on.adaptiveStrength = YES;
    error = nil;
    NSData *onPNG = QCWatermarkGeneratePNGData(payload, 600, 600, &on, &error);
    XCTAssertNotNil(onPNG, @"%@", error);
    XCTAssertFalse([offPNG isEqualToData:onPNG], @"载体为确定性渲染，自适应强度应改变嵌入像素");
    CGImageRef onImage = QCWatermarkTestImageFromData(onPNG);
    XCTAssertTrue(onImage != NULL);
    QCWatermarkResult *result = QCWatermarkExtract(onImage, &error);
    XCTAssertNotNil(result, @"自适应强度开启态提取失败：%@", error);
    XCTAssertEqualObjects(result.text, payload);
    CGImageRelease(onImage);
}

@end