//
//  QCBlindWatermarkRecovery.m
//  QcoreScanKit
//
//  盲水印裁剪恢复实现（对应 blind_watermark/recover.py）：
//  使用归一化互相关 TM_CCOEFF_NORMED 在原始图片中搜索模板位置与缩放倍数；
//  通过积分图 O(1) 计算窗口均值/方差，配合粗/中/原分辨率三级搜索控制耗时。
//

#import "QCBlindWatermarkRecovery.h"
#import "QCBlindWatermark.h"
#import "QCBlindWatermarkInternal.h"
#import "QCWatermarkInternal.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>

NSErrorDomain const QCBlindWatermarkRecoveryErrorDomain = @"com.qcore.blindwatermark.recovery.error";

@interface QCBlindWatermarkCropMatch ()
@property (nonatomic, readwrite) CGRect cropRect;
@property (nonatomic, readwrite) CGSize originalSize;
@property (nonatomic, readwrite) double score;
@property (nonatomic, readwrite) double scale;
@end

/// 恢复模块允许的最大单边尺寸与总像素数。
enum {
    QCBlindRecoveryMaxSide = 16384,
    QCBlindRecoveryMaxPixels = 200000000,
    QCBlindRecoveryCoarseSide = 128,
    QCBlindRecoveryMediumSide = 240,
    QCBlindRecoveryCoarseMaxScales = 80,
};

#pragma mark - 错误与像素工具

/// 构造裁剪恢复错误。
/// @param code 错误码。
/// @param message 中文错误描述。
/// @return 返回 NSError 对象。
static NSError *QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorCode code, NSString *message) {
    return [NSError errorWithDomain:QCBlindWatermarkRecoveryErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"盲水印裁剪恢复失败"}];
}

/// 校验图像尺寸是否合法。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param error 非法时写入错误对象。
/// @return 合法返回 YES；否则返回 NO。
static BOOL QCBlindRecoveryValidateSize(size_t width, size_t height, NSError **error) {
    if (width == 0 || height == 0 || width > QCBlindRecoveryMaxSide || height > QCBlindRecoveryMaxSide ||
        width * height > (size_t)QCBlindRecoveryMaxPixels) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageTooSmall,
                                              @"裁剪恢复失败：图像宽高需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NO;
    }
    return YES;
}

/// 四舍五入并截断到 0..255。
/// @param value 输入值。
/// @return 返回字节值。
static uint8_t QCBlindRecoveryClampByte(double value) {
    if (!isfinite(value)) {
        return 0;
    }
    double rounded = value + 0.5;
    if (rounded <= 0.0) {
        return 0;
    }
    if (rounded >= 255.0) {
        return 255;
    }
    return (uint8_t)rounded;
}

/// 读取 CGImage 为 8 位灰度浮点数组（0..255，透明区域按白底合成），行主序、自上而下。
/// @param image 输入图像，不能为 NULL。
/// @param outWidth 接收宽度。
/// @param outHeight 接收高度。
/// @param error 失败时写入错误对象。
/// @return 返回 malloc 分配的浮点灰度图（调用方 free）；失败返回 NULL。
static float *QCBlindRecoveryLoadGray(CGImageRef image,
                                      size_t *outWidth,
                                      size_t *outHeight,
                                      NSError **error) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCBlindRecoveryValidateSize(width, height, error)) {
        return NULL;
    }
    uint8_t *bytes = (uint8_t *)calloc(height, width);
    if (!bytes) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"裁剪恢复失败：内存分配失败。");
        }
        return NULL;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(bytes,
                                                 width,
                                                 height,
                                                 8,
                                                 width,
                                                 colorSpace,
                                                 (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(bytes);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"裁剪恢复失败：无法创建灰度位图上下文。");
        }
        return NULL;
    }
    CGContextSetGrayFillColor(context, 1.0, 1.0);
    CGContextFillRect(context, CGRectMake(0, 0, (CGFloat)width, (CGFloat)height));
    CGContextDrawImage(context, CGRectMake(0, 0, (CGFloat)width, (CGFloat)height), image);
    CGContextRelease(context);

    float *gray = (float *)malloc(width * height * sizeof(float));
    if (!gray) {
        free(bytes);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"裁剪恢复失败：内存分配失败。");
        }
        return NULL;
    }
    for (size_t i = 0; i < width * height; i++) {
        gray[i] = (float)bytes[i];
    }
    free(bytes);
    *outWidth = width;
    *outHeight = height;
    return gray;
}

/// 读取 CGImage 为 RGBA8 像素（透明区域按白底合成）。
/// @param image 输入图像，不能为 NULL。
/// @param outWidth 接收宽度。
/// @param outHeight 接收高度。
/// @param error 失败时写入错误对象。
/// @return 返回 malloc 分配的 RGBA 像素（调用方 free）；失败返回 NULL。
static uint8_t *QCBlindRecoveryCopyRGBA(CGImageRef image,
                                        size_t *outWidth,
                                        size_t *outHeight,
                                        NSError **error) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCBlindRecoveryValidateSize(width, height, error)) {
        return NULL;
    }
    uint8_t *pixels = (uint8_t *)calloc(height, width * 4);
    if (!pixels) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"裁剪恢复失败：内存分配失败。");
        }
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
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"裁剪恢复失败：无法创建位图上下文。");
        }
        return NULL;
    }
    CGContextSetRGBFillColor(context, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(context, CGRectMake(0, 0, (CGFloat)width, (CGFloat)height));
    CGContextDrawImage(context, CGRectMake(0, 0, (CGFloat)width, (CGFloat)height), image);
    CGContextRelease(context);
    *outWidth = width;
    *outHeight = height;
    return pixels;
}

/// 双线性缩放灰度浮点图。
/// @param src 源灰度图。
/// @param srcWidth 源宽度。
/// @param srcHeight 源高度。
/// @param dst 目标灰度图，大小为 dstWidth * dstHeight。
/// @param dstWidth 目标宽度。
/// @param dstHeight 目标高度。
static void QCBlindRecoveryResizeGray(const float *src,
                                      int srcWidth,
                                      int srcHeight,
                                      float *dst,
                                      int dstWidth,
                                      int dstHeight) {
    double scaleX = (double)srcWidth / (double)dstWidth;
    double scaleY = (double)srcHeight / (double)dstHeight;
    for (int y = 0; y < dstHeight; y++) {
        double fy = ((double)y + 0.5) * scaleY - 0.5;
        if (fy < 0.0) {
            fy = 0.0;
        }
        if (fy > (double)(srcHeight - 1)) {
            fy = (double)(srcHeight - 1);
        }
        int y0 = (int)floor(fy);
        int y1 = MIN(y0 + 1, srcHeight - 1);
        double wy = fy - (double)y0;
        for (int x = 0; x < dstWidth; x++) {
            double fx = ((double)x + 0.5) * scaleX - 0.5;
            if (fx < 0.0) {
                fx = 0.0;
            }
            if (fx > (double)(srcWidth - 1)) {
                fx = (double)(srcWidth - 1);
            }
            int x0 = (int)floor(fx);
            int x1 = MIN(x0 + 1, srcWidth - 1);
            double wx = fx - (double)x0;
            double top = src[y0 * srcWidth + x0] * (1.0 - wx) + src[y0 * srcWidth + x1] * wx;
            double bottom = src[y1 * srcWidth + x0] * (1.0 - wx) + src[y1 * srcWidth + x1] * wx;
            dst[y * dstWidth + x] = (float)(top * (1.0 - wy) + bottom * wy);
        }
    }
}

/// 抗锯齿面积平均缩放灰度浮点图（缩小时按源像素覆盖面积加权，避免高频模板在粗分辨率下混叠失真）。
/// @param src 源灰度图。
/// @param srcWidth 源宽度。
/// @param srcHeight 源高度。
/// @param dst 目标灰度图，大小为 dstWidth * dstHeight。
/// @param dstWidth 目标宽度。
/// @param dstHeight 目标高度。
static void QCBlindRecoveryResizeGrayArea(const float *src,
                                          int srcWidth,
                                          int srcHeight,
                                          float *dst,
                                          int dstWidth,
                                          int dstHeight) {
    if (srcWidth < dstWidth || srcHeight < dstHeight) {
        QCBlindRecoveryResizeGray(src, srcWidth, srcHeight, dst, dstWidth, dstHeight);
        return;
    }
    double scaleX = (double)srcWidth / (double)dstWidth;
    double scaleY = (double)srcHeight / (double)dstHeight;
    float *tmp = (float *)malloc((size_t)srcHeight * (size_t)dstWidth * sizeof(float));
    if (!tmp) {
        QCBlindRecoveryResizeGray(src, srcWidth, srcHeight, dst, dstWidth, dstHeight);
        return;
    }
    for (int y = 0; y < srcHeight; y++) {
        const float *row = src + (size_t)y * (size_t)srcWidth;
        float *outRow = tmp + (size_t)y * (size_t)dstWidth;
        for (int x = 0; x < dstWidth; x++) {
            double left = (double)x * scaleX;
            double right = (double)(x + 1) * scaleX;
            int i0 = MAX(0, (int)floor(left));
            int i1 = MIN(srcWidth - 1, (int)ceil(right) - 1);
            double sum = 0.0;
            double weightSum = 0.0;
            for (int i = i0; i <= i1; i++) {
                double overlap = MIN(right, (double)(i + 1)) - MAX(left, (double)i);
                if (overlap > 0.0) {
                    sum += (double)row[i] * overlap;
                    weightSum += overlap;
                }
            }
            outRow[x] = (weightSum > 1e-9) ? (float)(sum / weightSum) : row[MIN(srcWidth - 1, i0)];
        }
    }
    for (int y = 0; y < dstHeight; y++) {
        double top = (double)y * scaleY;
        double bottom = (double)(y + 1) * scaleY;
        int j0 = MAX(0, (int)floor(top));
        int j1 = MIN(srcHeight - 1, (int)ceil(bottom) - 1);
        float *outRow = dst + (size_t)y * (size_t)dstWidth;
        for (int x = 0; x < dstWidth; x++) {
            double sum = 0.0;
            double weightSum = 0.0;
            for (int j = j0; j <= j1; j++) {
                double overlap = MIN(bottom, (double)(j + 1)) - MAX(top, (double)j);
                if (overlap > 0.0) {
                    sum += (double)tmp[(size_t)j * (size_t)dstWidth + (size_t)x] * overlap;
                    weightSum += overlap;
                }
            }
            outRow[x] = (weightSum > 1e-9) ? (float)(sum / weightSum) : tmp[(size_t)j0 * (size_t)dstWidth + (size_t)x];
        }
    }
    free(tmp);
}

/// 双三次（Catmull-Rom）重采样权重。
/// @param x 采样点与整数像素的距离。
/// @return 返回权重值。
static double QCBlindRecoveryCubicWeight(double x) {
    x = fabs(x);
    if (x < 1.0) {
        return 1.5 * x * x * x - 2.5 * x * x + 1.0;
    }
    if (x < 2.0) {
        return -0.5 * x * x * x + 2.5 * x * x - 4.0 * x + 2.0;
    }
    return 0.0;
}

/// Lanczos3 重采样权重。
/// @param x 采样点与整数像素的距离。
/// @param radius 核半径，固定为 3。
/// @return 返回权重值。
static double QCBlindRecoveryLanczosWeight(double x, double radius) {
    double ax = fabs(x);
    if (ax < 1e-9) {
        return 1.0;
    }
    if (ax >= radius) {
        return 0.0;
    }
    double pix = M_PI * ax;
    double scaled = pix / radius;
    return (sin(pix) / pix) * (sin(scaled) / scaled);
}

/// 将裁剪区域按指定重采样核和亚像素相位放置回原尺寸黑色画布。
/// @param templatePixels 模板 RGBA 像素（行主序）。
/// @param templateWidth 模板宽度。
/// @param templateHeight 模板高度。
/// @param x1 裁剪区域在原图中的左上角 x（含）。
/// @param y1 裁剪区域在原图中的左上角 y（含）。
/// @param x2 裁剪区域在原图中的右下角 x（不含）。
/// @param y2 裁剪区域在原图中的右下角 y（不含）。
/// @param width 原图宽度。
/// @param height 原图高度。
/// @param kernel 重采样核：0 双线性、1 双三次、2 Lanczos3。
/// @param offsetX 输出坐标系亚像素相位偏移（像素），通常为 -0.25、0、0.25。
/// @param offsetY 输出坐标系亚像素相位偏移（像素）。
/// @return 返回 malloc 分配的 RGBA 画布（调用方 free）；失败返回 NULL。
static uint8_t *QCBlindRecoveryRenderCropCandidate(const uint8_t *templatePixels,
                                                   size_t templateWidth,
                                                   size_t templateHeight,
                                                   long long x1,
                                                   long long y1,
                                                   long long x2,
                                                   long long y2,
                                                   size_t width,
                                                   size_t height,
                                                   int kernel,
                                                   double offsetX,
                                                   double offsetY) {
    uint8_t *canvas = (uint8_t *)calloc(height * width, 4);
    if (!canvas) {
        return NULL;
    }
    for (size_t i = 0; i < width * height; i++) {
        canvas[i * 4 + 3] = 255;
    }
    size_t cropWidth = (size_t)(x2 - x1);
    size_t cropHeight = (size_t)(y2 - y1);
    double scaleX = (double)templateWidth / (double)cropWidth;
    double scaleY = (double)templateHeight / (double)cropHeight;
    for (size_t y = 0; y < cropHeight; y++) {
        double fy = ((double)y + 0.5 + offsetY) * scaleY - 0.5;
        uint8_t *outRow = canvas + ((size_t)y1 + y) * width * 4 + (size_t)x1 * 4;
        for (size_t x = 0; x < cropWidth; x++) {
            double fx = ((double)x + 0.5 + offsetX) * scaleX - 0.5;
            uint8_t *out = outRow + x * 4;
            if (kernel == 0) {
                double u = MIN(MAX(fx, 0.0), (double)(templateWidth - 1));
                double v = MIN(MAX(fy, 0.0), (double)(templateHeight - 1));
                size_t x0 = (size_t)floor(u);
                size_t y0 = (size_t)floor(v);
                size_t xa = MIN(x0 + 1, templateWidth - 1);
                size_t ya = MIN(y0 + 1, templateHeight - 1);
                double wx = u - (double)x0;
                double wy = v - (double)y0;
                const uint8_t *p00 = templatePixels + (y0 * templateWidth + x0) * 4;
                const uint8_t *p01 = templatePixels + (y0 * templateWidth + xa) * 4;
                const uint8_t *p10 = templatePixels + (ya * templateWidth + x0) * 4;
                const uint8_t *p11 = templatePixels + (ya * templateWidth + xa) * 4;
                for (int c = 0; c < 3; c++) {
                    double top = p00[c] * (1.0 - wx) + p01[c] * wx;
                    double bottom = p10[c] * (1.0 - wx) + p11[c] * wx;
                    out[c] = QCBlindRecoveryClampByte(top * (1.0 - wy) + bottom * wy);
                }
                out[3] = 255;
                continue;
            }
            if (fx < -0.5 || fy < -0.5 ||
                fx > (double)templateWidth - 0.5 || fy > (double)templateHeight - 0.5) {
                continue;
            }
            long cx = (long)floor(fx);
            long cy = (long)floor(fy);
            int lo = (kernel == 1) ? -1 : -2;
            int hi = (kernel == 1) ? 2 : 3;
            double acc[3] = {0.0, 0.0, 0.0};
            double weightSum = 0.0;
            for (int j = lo; j <= hi; j++) {
                long yy = cy + j;
                if (yy < 0 || yy >= (long)templateHeight) {
                    continue;
                }
                double wy = (kernel == 1)
                    ? QCBlindRecoveryCubicWeight(fy - (double)yy)
                    : QCBlindRecoveryLanczosWeight(fy - (double)yy, 3.0);
                for (int i = lo; i <= hi; i++) {
                    long xx = cx + i;
                    if (xx < 0 || xx >= (long)templateWidth) {
                        continue;
                    }
                    double wx = (kernel == 1)
                        ? QCBlindRecoveryCubicWeight(fx - (double)xx)
                        : QCBlindRecoveryLanczosWeight(fx - (double)xx, 3.0);
                    double weight = wx * wy;
                    if (weight == 0.0) {
                        continue;
                    }
                    const uint8_t *p = templatePixels + ((size_t)yy * templateWidth + (size_t)xx) * 4;
                    for (int c = 0; c < 3; c++) {
                        acc[c] += (double)p[c] * weight;
                    }
                    weightSum += weight;
                }
            }
            for (int c = 0; c < 3; c++) {
                double value = (weightSum > 1e-9) ? acc[c] / weightSum : 0.0;
                out[c] = QCBlindRecoveryClampByte(value);
            }
            out[3] = 255;
        }
    }
    return canvas;
}

/// 将跨裁剪区域边界的残缺 8×8 分块整块清为黑色，避免半块真实像素与黑底混合后参与投票产生错误贡献。
/// @param canvas RGBA 画布，尺寸为 width × height × 4。
/// @param width 原图宽度。
/// @param height 原图高度。
/// @param x1 裁剪区域左上角 x（含）。
/// @param y1 裁剪区域左上角 y（含）。
/// @param x2 裁剪区域右下角 x（不含）。
/// @param y2 裁剪区域右下角 y（不含）。
static void QCBlindRecoveryMaskCropBoundaryBlocks(uint8_t *canvas,
                                                  size_t width,
                                                  size_t height,
                                                  long long x1,
                                                  long long y1,
                                                  long long x2,
                                                  long long y2) {
    size_t blockCols = width / 8;
    size_t blockRows = height / 8;
    for (size_t bi = 0; bi < blockRows; bi++) {
        long long by0 = (long long)bi * 8;
        long long by1 = by0 + 8;
        for (size_t bj = 0; bj < blockCols; bj++) {
            long long bx0 = (long long)bj * 8;
            long long bx1 = bx0 + 8;
            if (bx0 >= x1 && by0 >= y1 && bx1 <= x2 && by1 <= y2) {
                continue;
            }
            for (long long yy = by0; yy < by1; yy++) {
                uint8_t *row = canvas + (size_t)yy * width * 4;
                for (long long xx = bx0; xx < bx1; xx++) {
                    uint8_t *pixel = row + (size_t)xx * 4;
                    pixel[0] = 0;
                    pixel[1] = 0;
                    pixel[2] = 0;
                    pixel[3] = 255;
                }
            }
        }
    }
}

/// 从 RGBA 画布创建 CGImageRef，并在复制像素后释放画布。
/// @param canvas malloc 分配的 RGBA 画布，所有权转移给本函数。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param error 创建失败时写入错误对象。
/// @return 返回创建的 CGImageRef；失败返回 NULL。
static CGImageRef QCBlindRecoveryCreateImageFromCanvas(uint8_t *canvas,
                                                       size_t width,
                                                       size_t height,
                                                       NSError **error) {
    if (!canvas) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"裁剪恢复失败：内存分配失败。");
        }
        return NULL;
    }
    NSData *data = [NSData dataWithBytes:canvas length:width * height * 4];
    free(canvas);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGImageRef output = CGImageCreate(width,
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
    if (!output && error) {
        *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageWrite,
                                          @"裁剪恢复失败：无法创建输出图像。");
    }
    return output;
}

/// 双线性缩放 RGBA8 图像。
/// @param src 源像素。
/// @param srcWidth 源宽度。
/// @param srcHeight 源高度。
/// @param dst 目标像素，大小为 dstWidth * dstHeight * 4。
/// @param dstWidth 目标宽度。
/// @param dstHeight 目标高度。
static void QCBlindRecoveryResizeRGBA(const uint8_t *src,
                                      size_t srcWidth,
                                      size_t srcHeight,
                                      uint8_t *dst,
                                      size_t dstWidth,
                                      size_t dstHeight) {
    double scaleX = (double)srcWidth / (double)dstWidth;
    double scaleY = (double)srcHeight / (double)dstHeight;
    for (size_t y = 0; y < dstHeight; y++) {
        double fy = ((double)y + 0.5) * scaleY - 0.5;
        if (fy < 0.0) {
            fy = 0.0;
        }
        if (fy > (double)(srcHeight - 1)) {
            fy = (double)(srcHeight - 1);
        }
        size_t y0 = (size_t)floor(fy);
        size_t y1 = MIN(y0 + 1, srcHeight - 1);
        double wy = fy - (double)y0;
        for (size_t x = 0; x < dstWidth; x++) {
            double fx = ((double)x + 0.5) * scaleX - 0.5;
            if (fx < 0.0) {
                fx = 0.0;
            }
            if (fx > (double)(srcWidth - 1)) {
                fx = (double)(srcWidth - 1);
            }
            size_t x0 = (size_t)floor(fx);
            size_t x1 = MIN(x0 + 1, srcWidth - 1);
            double wx = fx - (double)x0;
            const uint8_t *p00 = src + (y0 * srcWidth + x0) * 4;
            const uint8_t *p01 = src + (y0 * srcWidth + x1) * 4;
            const uint8_t *p10 = src + (y1 * srcWidth + x0) * 4;
            const uint8_t *p11 = src + (y1 * srcWidth + x1) * 4;
            uint8_t *out = dst + (y * dstWidth + x) * 4;
            for (int c = 0; c < 3; c++) {
                double top = p00[c] * (1.0 - wx) + p01[c] * wx;
                double bottom = p10[c] * (1.0 - wx) + p11[c] * wx;
                out[c] = QCBlindRecoveryClampByte(top * (1.0 - wy) + bottom * wy);
            }
            out[3] = 255;
        }
    }
}

/// 构建灰度图与灰度平方的积分图（尺寸 (width+1) × (height+1)）。
/// @param gray 灰度图。
/// @param width 宽度。
/// @param height 高度。
/// @param outIntegral 接收灰度积分图指针（调用方 free），可为 NULL 表示不需要。
/// @param outIntegralSq 接收灰度平方积分图指针（调用方 free），可为 NULL。
/// @return 内存分配成功返回 YES；失败返回 NO。
static BOOL QCBlindRecoveryBuildIntegral(const float *gray,
                                         int width,
                                         int height,
                                         double **outIntegral,
                                         double **outIntegralSq) {
    size_t stride = (size_t)width + 1;
    size_t total = stride * ((size_t)height + 1);
    double *integral = (double *)calloc(total, sizeof(double));
    double *integralSq = (double *)calloc(total, sizeof(double));
    if (!integral || !integralSq) {
        free(integral);
        free(integralSq);
        return NO;
    }
    for (int y = 0; y < height; y++) {
        double rowSum = 0.0;
        double rowSumSq = 0.0;
        const float *srcRow = gray + (size_t)y * width;
        double *prevRow = integral + (size_t)y * stride;
        double *curRow = integral + ((size_t)y + 1) * stride;
        double *prevRowSq = integralSq + (size_t)y * stride;
        double *curRowSq = integralSq + ((size_t)y + 1) * stride;
        for (int x = 0; x < width; x++) {
            double value = (double)srcRow[x];
            rowSum += value;
            rowSumSq += value * value;
            curRow[x + 1] = prevRow[x + 1] + rowSum;
            curRowSq[x + 1] = prevRowSq[x + 1] + rowSumSq;
        }
    }
    if (outIntegral) {
        *outIntegral = integral;
    } else {
        free(integral);
    }
    if (outIntegralSq) {
        *outIntegralSq = integralSq;
    } else {
        free(integralSq);
    }
    return YES;
}

/// 在指定缩放下计算模板与图像局部区域的 TM_CCOEFF_NORMED 最大匹配。
typedef struct {
    double score; ///< 最大归一化互相关分数；-2 表示无有效位置。
    int x;        ///< 最佳匹配左上角 x（工作图像像素坐标）。
    int y;        ///< 最佳匹配左上角 y（工作图像像素坐标）。
} QCBlindRecoveryPoint;

/// 计算模板缩放后的宽高（至少 1 像素）。
/// @param templateWidth 原模板宽度。
/// @param templateHeight 原模板高度。
/// @param scale 缩放倍数。
/// @param factorX 工作图像相对原图的横向比例。
/// @param factorY 工作图像相对原图的纵向比例。
/// @param outWidth 接收缩放后宽度。
/// @param outHeight 接收缩放后高度。
static void QCBlindRecoveryScaledTemplateSize(int templateWidth,
                                              int templateHeight,
                                              double scale,
                                              double factorX,
                                              double factorY,
                                              int *outWidth,
                                              int *outHeight) {
    int width = (int)llround((double)templateWidth * scale * factorX);
    int height = (int)llround((double)templateHeight * scale * factorY);
    *outWidth = MAX(1, width);
    *outHeight = MAX(1, height);
}

/// 在给定图像与缩放比例下搜索模板的最佳匹配位置。
/// @param image 灰度工作图像。
/// @param imageWidth 工作图像宽度。
/// @param imageHeight 工作图像高度。
/// @param integral 工作图像灰度积分图。
/// @param integralSq 工作图像灰度平方积分图。
/// @param templ 原始灰度模板。
/// @param templateWidth 模板宽度。
/// @param templateHeight 模板高度。
/// @param scale 模板相对原图的缩放倍数。
/// @param factorX 工作图像相对原图的横向比例。
/// @param factorY 工作图像相对原图的纵向比例。
/// @param fullSearch YES 表示在整张工作图像中全范围搜索；NO 表示在 centerX/centerY 附近 margin 范围内搜索。
/// @param centerX 局部搜索中心（左上角 x 坐标）。
/// @param centerY 局部搜索中心（左上角 y 坐标）。
/// @param margin 局部搜索半径（工作图像像素）。
/// @param stride 搜索步长。
/// @return 返回最佳匹配点；无有效位置时 score = -2。
static QCBlindRecoveryPoint QCBlindRecoveryMatchTargetSize(const float *image,
                                                           int imageWidth,
                                                           int imageHeight,
                                                           const double *integral,
                                                           const double *integralSq,
                                                           const float *templ,
                                                           int templateWidth,
                                                           int templateHeight,
                                                           int rw,
                                                           int rh,
                                                           BOOL fullSearch,
                                                           int centerX,
                                                           int centerY,
                                                           int margin,
                                                           int stride) {
    QCBlindRecoveryPoint result = {-2.0, 0, 0};
    if (rw <= 0 || rh <= 0 || rw > imageWidth || rh > imageHeight) {
        return result;
    }
    size_t count = (size_t)rw * (size_t)rh;
    float *resized = (float *)malloc(count * sizeof(float));
    if (!resized) {
        return result;
    }
    QCBlindRecoveryResizeGrayArea(templ, templateWidth, templateHeight, resized, rw, rh);
    double mean = 0.0;
    for (size_t i = 0; i < count; i++) {
        mean += (double)resized[i];
    }
    mean /= (double)count;
    double sumT2 = 0.0;
    for (size_t i = 0; i < count; i++) {
        double value = (double)resized[i] - mean;
        resized[i] = (float)value;
        sumT2 += value * value;
    }
    if (sumT2 < 1e-6) {
        free(resized);
        return result;
    }

    int maxX = imageWidth - rw;
    int maxY = imageHeight - rh;
    int xMin = 0;
    int xMax = maxX;
    int yMin = 0;
    int yMax = maxY;
    if (!fullSearch) {
        xMin = MAX(0, MIN(maxX, centerX - margin));
        xMax = MAX(0, MIN(maxX, centerX + margin));
        yMin = MAX(0, MIN(maxY, centerY - margin));
        yMax = MAX(0, MIN(maxY, centerY + margin));
    }
    if (xMin > xMax || yMin > yMax) {
        free(resized);
        return result;
    }
    int step = MAX(1, stride);
    size_t imageStride = (size_t)imageWidth + 1;
    double bestScore = -2.0;
    int bestX = 0;
    int bestY = 0;
    for (int y = yMin; y <= yMax; y += step) {
        for (int x = xMin; x <= xMax; x += step) {
            double dot = 0.0;
            for (int r = 0; r < rh; r++) {
                const float *imageRow = image + (size_t)(y + r) * (size_t)imageWidth + (size_t)x;
                const float *templRow = resized + (size_t)r * (size_t)rw;
                for (int c = 0; c < rw; c++) {
                    dot += (double)templRow[c] * (double)imageRow[c];
                }
            }
            double sum = integral[(size_t)(y + rh) * imageStride + (size_t)(x + rw)]
                       - integral[(size_t)y * imageStride + (size_t)(x + rw)]
                       - integral[(size_t)(y + rh) * imageStride + (size_t)x]
                       + integral[(size_t)y * imageStride + (size_t)x];
            double sumSq = integralSq[(size_t)(y + rh) * imageStride + (size_t)(x + rw)]
                         - integralSq[(size_t)y * imageStride + (size_t)(x + rw)]
                         - integralSq[(size_t)(y + rh) * imageStride + (size_t)x]
                         + integralSq[(size_t)y * imageStride + (size_t)x];
            double variance = sumSq - (sum * sum) / (double)count;
            if (variance <= 1e-6) {
                continue;
            }
            double denominator = sqrt(sumT2 * variance);
            if (denominator <= 1e-12) {
                continue;
            }
            double score = dot / denominator;
            if (score > bestScore) {
                bestScore = score;
                bestX = x;
                bestY = y;
            }
        }
    }
    free(resized);
    result.score = bestScore;
    result.x = bestX;
    result.y = bestY;
    return result;
}

/// 按模板等比例缩放倍数匹配局部区域，内部转发到显式目标尺寸匹配实现。
/// @param image 工作图像。
/// @param imageWidth 工作图像宽度。
/// @param imageHeight 工作图像高度。
/// @param integral 工作图像灰度积分图。
/// @param integralSq 工作图像灰度平方积分图。
/// @param templ 模板灰度图。
/// @param templateWidth 模板宽度。
/// @param templateHeight 模板高度。
/// @param scale 模板相对原图的缩放倍数。
/// @param factorX 工作图像相对原图的横向比例。
/// @param factorY 工作图像相对原图的纵向比例。
/// @param fullSearch YES 表示全图搜索，NO 表示局部搜索。
/// @param centerX 局部搜索中心 x。
/// @param centerY 局部搜索中心 y。
/// @param margin 局部搜索半径。
/// @param stride 搜索步长。
/// @return 返回最佳匹配点；无有效位置时 score = -2。
static QCBlindRecoveryPoint QCBlindRecoveryMatchScale(const float *image,
                                                      int imageWidth,
                                                      int imageHeight,
                                                      const double *integral,
                                                      const double *integralSq,
                                                      const float *templ,
                                                      int templateWidth,
                                                      int templateHeight,
                                                      double scale,
                                                      double factorX,
                                                      double factorY,
                                                      BOOL fullSearch,
                                                      int centerX,
                                                      int centerY,
                                                      int margin,
                                                      int stride) {
    int rw = 0;
    int rh = 0;
    QCBlindRecoveryScaledTemplateSize(templateWidth, templateHeight, scale, factorX, factorY, &rw, &rh);
    return QCBlindRecoveryMatchTargetSize(image, imageWidth, imageHeight, integral, integralSq,
                                          templ, templateWidth, templateHeight, rw, rh,
                                          fullSearch, centerX, centerY, margin, stride);
}

/// 构造某分辨率下的灰度工作图与积分图。
/// @param gray 原始灰度图。
/// @param width 原始宽度。
/// @param height 原始高度。
/// @param targetSide 目标最长边（传 0 表示保持原分辨率）。
/// @param outWork 接收工作图指针（调用方 free）。
/// @param outWidth 接收工作图宽度。
/// @param outHeight 接收工作图高度。
/// @param outFactorX 接收横向比例。
/// @param outFactorY 接收纵向比例。
/// @param outIntegral 接收积分图（调用方 free）。
/// @param outIntegralSq 接收平方积分图（调用方 free）。
/// @return 成功返回 YES；失败返回 NO。
static BOOL QCBlindRecoveryBuildWork(const float *gray,
                                     int width,
                                     int height,
                                     int targetSide,
                                     float **outWork,
                                     int *outWidth,
                                     int *outHeight,
                                     double *outFactorX,
                                     double *outFactorY,
                                     double **outIntegral,
                                     double **outIntegralSq) {
    double maxSide = (double)MAX(width, height);
    double factor = (targetSide > 0 && maxSide > (double)targetSide) ? ((double)targetSide / maxSide) : 1.0;
    int workWidth = MAX(1, (int)llround((double)width * factor));
    int workHeight = MAX(1, (int)llround((double)height * factor));
    if (workWidth == width && workHeight == height) {
        factor = 1.0;
    }
    double factorX = (double)workWidth / (double)width;
    double factorY = (double)workHeight / (double)height;
    float *work = (float *)malloc((size_t)workWidth * (size_t)workHeight * sizeof(float));
    if (!work) {
        return NO;
    }
    if (workWidth == width && workHeight == height) {
        memcpy(work, gray, (size_t)width * (size_t)height * sizeof(float));
    } else {
        QCBlindRecoveryResizeGrayArea(gray, width, height, work, workWidth, workHeight);
    }
    double *integral = NULL;
    double *integralSq = NULL;
    if (!QCBlindRecoveryBuildIntegral(work, workWidth, workHeight, &integral, &integralSq)) {
        free(work);
        return NO;
    }
    *outWork = work;
    *outWidth = workWidth;
    *outHeight = workHeight;
    *outFactorX = factorX;
    *outFactorY = factorY;
    *outIntegral = integral;
    *outIntegralSq = integralSq;
    return YES;
}

#pragma mark - 公开 API

QCBlindWatermarkCropSearchOptions QCBlindWatermarkCropSearchOptionsDefault(void) {
    QCBlindWatermarkCropSearchOptions options;
    options.minScale = 0.5;
    options.maxScale = 2.0;
    options.searchCount = 200;
    return options;
}

QCBlindWatermarkCropMatch *QCBlindWatermarkEstimateCropParameters(
    CGImageRef originalImage,
    CGImageRef templateImage,
    const QCBlindWatermarkCropSearchOptions *opts,
    NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!originalImage || !templateImage) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNilImage,
                                              @"裁剪恢复失败：原始图像或模板图像为空。");
        }
        return nil;
    }
    QCBlindWatermarkCropSearchOptions resolved = opts ? *opts : QCBlindWatermarkCropSearchOptionsDefault();
    if (!isfinite(resolved.minScale) || !isfinite(resolved.maxScale) ||
        resolved.minScale <= 0.0 || resolved.maxScale < resolved.minScale) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"裁剪恢复失败：缩放范围需满足 0 < minScale <= maxScale。");
        }
        return nil;
    }
    if (resolved.searchCount == 0) {
        resolved.searchCount = QCBlindWatermarkCropSearchOptionsDefault().searchCount;
    }
    size_t originalWidth = 0;
    size_t originalHeight = 0;
    float *originalGray = QCBlindRecoveryLoadGray(originalImage, &originalWidth, &originalHeight, error);
    if (!originalGray) {
        return nil;
    }
    size_t templateWidthSize = 0;
    size_t templateHeightSize = 0;
    float *templateGray = QCBlindRecoveryLoadGray(templateImage, &templateWidthSize, &templateHeightSize, error);
    if (!templateGray) {
        free(originalGray);
        return nil;
    }
    int width = (int)originalWidth;
    int height = (int)originalHeight;
    int tw = (int)templateWidthSize;
    int th = (int)templateHeightSize;
    double effectiveMax = MIN(resolved.maxScale,
                              MIN((double)width / (double)tw, (double)height / (double)th));
    if (effectiveMax < resolved.minScale) {
        free(originalGray);
        free(templateGray);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"裁剪恢复失败：当前缩放范围无法让模板完整落在原图内。");
        }
        return nil;
    }

    // 第一级：粗分辨率多尺度全图扫描。
    float *coarseImage = NULL;
    int coarseWidth = 0;
    int coarseHeight = 0;
    double coarseFactorX = 1.0;
    double coarseFactorY = 1.0;
    double *coarseIntegral = NULL;
    double *coarseIntegralSq = NULL;
    BOOL ok = QCBlindRecoveryBuildWork(originalGray, width, height, QCBlindRecoveryCoarseSide,
                                       &coarseImage, &coarseWidth, &coarseHeight,
                                       &coarseFactorX, &coarseFactorY,
                                       &coarseIntegral, &coarseIntegralSq);
    if (!ok) {
        free(originalGray);
        free(templateGray);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"裁剪恢复失败：内存分配或积分图构建失败。");
        }
        return nil;
    }
    BOOL singleScale = (effectiveMax - resolved.minScale) < 1e-9;
    int coarseCount = singleScale ? 1 : (int)MAX(2.0, MIN((double)resolved.searchCount,
                                                          (double)QCBlindRecoveryCoarseMaxScales));
    double coarseStep = (coarseCount > 1) ? ((effectiveMax - resolved.minScale) / (double)(coarseCount - 1)) : 0.0;
    double bestScale = resolved.minScale;
    QCBlindRecoveryPoint best = {-2.0, 0, 0};
    for (int i = 0; i < coarseCount; i++) {
        double scale = (coarseCount == 1)
            ? resolved.minScale
            : (resolved.minScale + coarseStep * (double)i);
        QCBlindRecoveryPoint point = QCBlindRecoveryMatchScale(coarseImage, coarseWidth, coarseHeight,
                                                               coarseIntegral, coarseIntegralSq,
                                                               templateGray, tw, th,
                                                               scale, coarseFactorX, coarseFactorY,
                                                               YES, 0, 0, 0, 1);
        if (point.score > best.score) {
            best = point;
            bestScale = scale;
        }
    }
    free(coarseImage);
    free(coarseIntegral);
    free(coarseIntegralSq);
    if (best.score <= -1.5) {
        free(originalGray);
        free(templateGray);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNotMatched,
                                              @"裁剪恢复失败：未在原始图像中找到匹配区域。");
        }
        return nil;
    }

    // 第二级：中分辨率局部搜索，细化位置与缩放。
    float *mediumImage = NULL;
    int mediumWidth = 0;
    int mediumHeight = 0;
    double mediumFactorX = 1.0;
    double mediumFactorY = 1.0;
    double *mediumIntegral = NULL;
    double *mediumIntegralSq = NULL;
    ok = QCBlindRecoveryBuildWork(originalGray, width, height, QCBlindRecoveryMediumSide,
                                  &mediumImage, &mediumWidth, &mediumHeight,
                                  &mediumFactorX, &mediumFactorY,
                                  &mediumIntegral, &mediumIntegralSq);
    if (!ok) {
        free(originalGray);
        free(templateGray);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"裁剪恢复失败：内存分配或积分图构建失败。");
        }
        return nil;
    }
    int predMediumX = (int)llround((double)best.x * mediumFactorX / coarseFactorX);
    int predMediumY = (int)llround((double)best.y * mediumFactorY / coarseFactorY);
    double ratioX = mediumFactorX / coarseFactorX;
    double ratioY = mediumFactorY / coarseFactorY;
    int mediumMargin = MAX(20, (int)ceil(8.0 * MAX(ratioX, ratioY)) + 8);
    double mediumStep = 0.0;
    double mediumLow = bestScale;
    double mediumHigh = bestScale;
    int mediumCount = 1;
    if (!singleScale) {
        mediumLow = MAX(resolved.minScale, bestScale - 2.0 * coarseStep);
        mediumHigh = MIN(effectiveMax, bestScale + 2.0 * coarseStep);
        mediumCount = 9;
        mediumStep = (mediumHigh - mediumLow) / (double)(mediumCount - 1);
    }
    QCBlindRecoveryPoint mediumBest = best;
    double mediumBestScale = bestScale;
    mediumBest.score = -2.0;
    for (int i = 0; i < mediumCount; i++) {
        double scale = (mediumCount == 1) ? bestScale : (mediumLow + mediumStep * (double)i);
        QCBlindRecoveryPoint point = QCBlindRecoveryMatchScale(mediumImage, mediumWidth, mediumHeight,
                                                               mediumIntegral, mediumIntegralSq,
                                                               templateGray, tw, th,
                                                               scale, mediumFactorX, mediumFactorY,
                                                               NO, predMediumX, predMediumY, mediumMargin, 2);
        if (point.score > mediumBest.score) {
            mediumBest = point;
            mediumBestScale = scale;
        }
    }
    if (mediumBest.score > -1.5) {
        QCBlindRecoveryPoint refined = QCBlindRecoveryMatchScale(mediumImage, mediumWidth, mediumHeight,
                                                                 mediumIntegral, mediumIntegralSq,
                                                                 templateGray, tw, th,
                                                                 mediumBestScale, mediumFactorX, mediumFactorY,
                                                                 NO, mediumBest.x, mediumBest.y, 2, 1);
        if (refined.score >= mediumBest.score) {
            mediumBest = refined;
        }
    } else {
        mediumBest = best;
        mediumBestScale = bestScale;
    }
    free(mediumImage);
    free(mediumIntegral);
    free(mediumIntegralSq);

    // 第三级：原分辨率局部像素级细化，确保水印分块相位对齐。
    double *fullIntegral = NULL;
    double *fullIntegralSq = NULL;
    if (!QCBlindRecoveryBuildIntegral(originalGray, width, height, &fullIntegral, &fullIntegralSq)) {
        free(originalGray);
        free(templateGray);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"裁剪恢复失败：积分图构建失败。");
        }
        return nil;
    }
    int predFullX = (int)llround((double)mediumBest.x / mediumFactorX);
    int predFullY = (int)llround((double)mediumBest.y / mediumFactorY);
    double invFactor = 1.0 / MIN(mediumFactorX, mediumFactorY);
    int fullMargin = MAX(5, (int)ceil(2.0 * invFactor) + 3);
    int fullStride = (fullMargin >= 6) ? 3 : 1;
    double fullLow = mediumBestScale;
    double fullHigh = mediumBestScale;
    int fullCount = 1;
    if (!singleScale) {
        fullLow = MAX(resolved.minScale, mediumBestScale - mediumStep);
        fullHigh = MIN(effectiveMax, mediumBestScale + mediumStep);
        fullCount = 7;
    }
    QCBlindRecoveryPoint fullBest = mediumBest;
    double fullBestScale = mediumBestScale;
    fullBest.score = -2.0;
    for (int i = 0; i < fullCount; i++) {
        double scale = (fullCount == 1)
            ? mediumBestScale
            : (fullLow + (fullHigh - fullLow) * (double)i / (double)(fullCount - 1));
        QCBlindRecoveryPoint point = QCBlindRecoveryMatchScale(originalGray, width, height,
                                                               fullIntegral, fullIntegralSq,
                                                               templateGray, tw, th,
                                                               scale, 1.0, 1.0,
                                                               NO, predFullX, predFullY, fullMargin, fullStride);
        if (point.score > fullBest.score) {
            fullBest = point;
            fullBestScale = scale;
        }
    }
    if (fullBest.score > -1.5) {
        QCBlindRecoveryPoint refined = QCBlindRecoveryMatchScale(originalGray, width, height,
                                                                 fullIntegral, fullIntegralSq,
                                                                 templateGray, tw, th,
                                                                 fullBestScale, 1.0, 1.0,
                                                                 NO, fullBest.x, fullBest.y, fullStride, 1);
        if (refined.score >= fullBest.score) {
            fullBest = refined;
        }
    } else {
        fullBest = mediumBest;
        fullBestScale = mediumBestScale;
        fullBest.x = predFullX;
        fullBest.y = predFullY;
    }
    // 第四级：按模板宽高的整数像素变化做亚像素比例精修，并重新搜索 ±2 像素位置。
    // 粗/中/细搜索的二分缩放间隔可能跨过真实整数倍（例如 0.7 倍裁剪后还原为约 1.43，或未缩放裁剪时 1.0），
    // 1 像素的位置或尺寸误差就会破坏 4×4 DWT 分块相位，导致裁剪恢复后水印无法提取。
    if (fullBest.score > -1.5) {
        double fineStep = 1.0 / (double)MAX(tw, th);
        QCBlindRecoveryPoint fineBest = fullBest;
        double fineBestScale = fullBestScale;
        for (int k = -3; k <= 3; k++) {
            double scale = fullBestScale + (double)k * fineStep;
            if (scale < 0.01 || scale > 100.0) {
                continue;
            }
            QCBlindRecoveryPoint point = QCBlindRecoveryMatchScale(originalGray, width, height,
                                                                   fullIntegral, fullIntegralSq,
                                                                   templateGray, tw, th,
                                                                   scale, 1.0, 1.0,
                                                                   NO, fullBest.x, fullBest.y, 2, 1);
            if (point.score > fineBest.score) {
                fineBest = point;
                fineBestScale = scale;
            }
        }
        if (fineBest.score > fullBest.score) {
            fullBest = fineBest;
            fullBestScale = fineBestScale;
        }
    }
    // 第五级：独立精修目标宽高 ±2 像素。缩放攻击后的取整会让宽高比例与单倍 scale 略不一致
    // （例如 466×827 缩到 280×496 后再还原），单 scale 只能同时取整一个比例，偏差 1–2 像素就会破坏分块相位。
    int bestRw = MAX(1, (int)llround((double)tw * fullBestScale));
    int bestRh = MAX(1, (int)llround((double)th * fullBestScale));
    if (fullBest.score > -1.5) {
        int baseRw = bestRw;
        int baseRh = bestRh;
        QCBlindRecoveryPoint exactBest = fullBest;
        for (int dh = -2; dh <= 2; dh++) {
            for (int dw = -2; dw <= 2; dw++) {
                int rw = baseRw + dw;
                int rh = baseRh + dh;
                if (rw <= 0 || rh <= 0 || rw > width || rh > height) {
                    continue;
                }
                QCBlindRecoveryPoint point = QCBlindRecoveryMatchTargetSize(originalGray, width, height,
                                                                            fullIntegral, fullIntegralSq,
                                                                            templateGray, tw, th,
                                                                            rw, rh,
                                                                            NO, fullBest.x, fullBest.y, 1, 1);
                if (point.score > exactBest.score) {
                    exactBest = point;
                    bestRw = rw;
                    bestRh = rh;
                }
            }
        }
        if (exactBest.score > fullBest.score) {
            fullBest = exactBest;
            fullBestScale = 0.5 * ((double)bestRw / (double)tw + (double)bestRh / (double)th);
        }
    }
    free(fullIntegral);
    free(fullIntegralSq);
    free(originalGray);
    free(templateGray);

    int x1 = MAX(0, MIN(width - 1, fullBest.x));
    int y1 = MAX(0, MIN(height - 1, fullBest.y));
    int cropWidth = MAX(1, bestRw);
    int cropHeight = MAX(1, bestRh);
    int x2 = MIN(width, x1 + cropWidth);
    int y2 = MIN(height, y1 + cropHeight);
    if (x2 <= x1 || y2 <= y1) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNotMatched,
                                              @"裁剪恢复失败：估计的裁剪区域为空。");
        }
        return nil;
    }
    QCBlindWatermarkCropMatch *match = [[QCBlindWatermarkCropMatch alloc] init];
    match.cropRect = CGRectMake((CGFloat)x1, (CGFloat)y1, (CGFloat)(x2 - x1), (CGFloat)(y2 - y1));
    match.originalSize = CGSizeMake((CGFloat)width, (CGFloat)height);
    match.score = fullBest.score;
    match.scale = fullBestScale;
    return match;
}

CGImageRef QCBlindWatermarkRecoverCrop(CGImageRef templateImage,
                                       CGRect cropRect,
                                       CGSize originalSize,
                                       NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!templateImage) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNilImage,
                                              @"裁剪恢复失败：模板图像为空。");
        }
        return NULL;
    }
    if (!isfinite((double)originalSize.width) || !isfinite((double)originalSize.height) ||
        originalSize.width <= 0.0 || originalSize.height <= 0.0 ||
        originalSize.width > (CGFloat)QCBlindRecoveryMaxSide || originalSize.height > (CGFloat)QCBlindRecoveryMaxSide ||
        (size_t)originalSize.width * (size_t)originalSize.height > (size_t)QCBlindRecoveryMaxPixels) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"裁剪恢复失败：原始尺寸需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    double minX = (double)CGRectGetMinX(cropRect);
    double minY = (double)CGRectGetMinY(cropRect);
    double maxX = (double)CGRectGetMaxX(cropRect);
    double maxY = (double)CGRectGetMaxY(cropRect);
    if (!isfinite(minX) || !isfinite(minY) || !isfinite(maxX) || !isfinite(maxY) ||
        maxX <= minX || maxY <= minY) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"裁剪恢复失败：裁剪矩形非法。");
        }
        return NULL;
    }
    size_t width = (size_t)llround((double)originalSize.width);
    size_t height = (size_t)llround((double)originalSize.height);
    long long x1 = llround(minX);
    long long y1 = llround(minY);
    long long x2 = llround(maxX);
    long long y2 = llround(maxY);
    if (x1 < 0 || y1 < 0 || x2 > (long long)width || y2 > (long long)height || x2 <= x1 || y2 <= y1) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"裁剪恢复失败：裁剪矩形需完整落在原始尺寸范围内。");
        }
        return NULL;
    }
    size_t templateWidth = 0;
    size_t templateHeight = 0;
    uint8_t *templatePixels = QCBlindRecoveryCopyRGBA(templateImage, &templateWidth, &templateHeight, error);
    if (!templatePixels) {
        return NULL;
    }
    size_t cropWidth = (size_t)(x2 - x1);
    size_t cropHeight = (size_t)(y2 - y1);
    uint8_t *resized = (uint8_t *)malloc(cropWidth * cropHeight * 4);
    uint8_t *canvas = (uint8_t *)malloc(width * height * 4);
    if (!resized || !canvas) {
        free(templatePixels);
        free(resized);
        free(canvas);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"裁剪恢复失败：内存分配失败。");
        }
        return NULL;
    }
    if (templateWidth == cropWidth && templateHeight == cropHeight) {
        memcpy(resized, templatePixels, cropWidth * cropHeight * 4);
    } else {
        QCBlindRecoveryResizeRGBA(templatePixels, templateWidth, templateHeight, resized, cropWidth, cropHeight);
    }
    free(templatePixels);
    // 画布与原版 recover_crop 一致：默认全黑，裁剪区域尺寸按模板缩放到 loc 大小后粘贴回原位。
    memset(canvas, 0, width * height * 4);
    for (size_t i = 0; i < width * height; i++) {
        canvas[i * 4 + 3] = 255;
    }
    for (size_t y = 0; y < cropHeight; y++) {
        memcpy(canvas + ((size_t)y1 + y) * width * 4 + (size_t)x1 * 4,
               resized + y * cropWidth * 4,
               cropWidth * 4);
    }
    free(resized);
    NSData *data = [NSData dataWithBytes:canvas length:width * height * 4];
    free(canvas);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGImageRef output = CGImageCreate(width,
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
    if (!output && error) {
        *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageWrite,
                                          @"裁剪恢复失败：无法创建输出图像。");
    }
    return output;
}

/// 多候选重采样与软投票融合提取裁剪模板中的核心重复帧水印。
/// @param templatePixels 模板 RGBA 像素（行主序），所有权仍归调用方。
/// @param templateWidth 模板宽度。
/// @param templateHeight 模板高度。
/// @param x1 裁剪区域左上角 x（含）。
/// @param y1 裁剪区域左上角 y（含）。
/// @param x2 裁剪区域右下角 x（不含）。
/// @param y2 裁剪区域右下角 y（不含）。
/// @param width 原图宽度。
/// @param height 原图高度。
/// @param error 未检测到有效水印或内存失败时写入错误对象。
/// @return 解码成功返回水印结果；失败返回 nil。
static QCWatermarkResult *QCBlindRecoveryExtractCropCoreCandidates(const uint8_t *templatePixels,
                                                                    size_t templateWidth,
                                                                    size_t templateHeight,
                                                                    long long x1,
                                                                    long long y1,
                                                                    long long x2,
                                                                    long long y2,
                                                                    size_t width,
                                                                    size_t height,
                                                                    NSError **error) {
    typedef struct {
        int kernel;   ///< 0 双线性、1 双三次、2 Lanczos3。
        int offsetX;  ///< 亚像素偏移，单位 0.25 像素。
        int offsetY;  ///< 亚像素偏移，单位 0.25 像素。
    } QCBlindRecoveryCandidate;
    // 前 9 个候选兼顾中心/轴向相位与双线性/双三次核；若未解出，再补齐双三次中心与 Lanczos3 五个相位。
    static const QCBlindRecoveryCandidate candidates[15] = {
        {0, 0, 0}, {0, -1, 0}, {0, 1, 0}, {0, 0, -1}, {0, 0, 1},
        {1, -1, 0}, {1, 1, 0}, {1, 0, -1}, {1, 0, 1},
        {1, 0, 0},
        {2, 0, 0}, {2, -1, 0}, {2, 1, 0}, {2, 0, -1}, {2, 0, 1},
    };
    NSUInteger bitCount = QCWatermarkCoreFrameEncodedBitsInternal;
    double *sumAverages = (double *)calloc(bitCount, sizeof(double));
    double *sumWeighted = (double *)calloc(bitCount, sizeof(double));
    if (!sumAverages || !sumWeighted) {
        free(sumAverages);
        free(sumWeighted);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"裁剪恢复失败：内存分配失败。");
        }
        return nil;
    }
    QCBlindWatermarkOptions blindOptions = QCBlindWatermarkOptionsDefault();
    double strength = QCWatermarkCoreBlindStrengthInternal;
    blindOptions.d1 = strength * 1.5;
    blindOptions.d2 = strength * (5.0 / 6.0);
    blindOptions.lumaOnly = YES;
    NSUInteger averageCount = 0;
    NSUInteger weightedCount = 0;
    NSUInteger blockCount = 0;
    QCWatermarkResult *decoded = nil;
    for (int index = 0; index < 15 && !decoded; index++) {
        const QCBlindRecoveryCandidate *candidate = &candidates[index];
        double offsetX = (double)candidate->offsetX * 0.25;
        double offsetY = (double)candidate->offsetY * 0.25;
        uint8_t *canvas = QCBlindRecoveryRenderCropCandidate(templatePixels,
                                                             templateWidth,
                                                             templateHeight,
                                                             x1,
                                                             y1,
                                                             x2,
                                                             y2,
                                                             width,
                                                             height,
                                                             candidate->kernel,
                                                             offsetX,
                                                             offsetY);
        if (!canvas) {
            continue;
        }
        QCBlindRecoveryMaskCropBoundaryBlocks(canvas, width, height, x1, y1, x2, y2);
        CGImageRef candidateImage = QCBlindRecoveryCreateImageFromCanvas(canvas, width, height, NULL);
        if (!candidateImage) {
            continue;
        }
        QCBlindWatermarkRawResult *raw = QCBlindWatermarkExtractRawResult(candidateImage,
                                                                          bitCount,
                                                                          &blindOptions,
                                                                          NULL);
        CGImageRelease(candidateImage);
        if (raw) {
            blockCount += raw.blockCount;
            if (raw.averages.count >= bitCount) {
                for (NSUInteger i = 0; i < bitCount; i++) {
                    sumAverages[i] += raw.averages[i].doubleValue;
                }
                averageCount++;
            }
            if (raw.weightedAverages.count >= bitCount) {
                for (NSUInteger i = 0; i < bitCount; i++) {
                    sumWeighted[i] += raw.weightedAverages[i].doubleValue;
                }
                weightedCount++;
            }
        }
        // 第 1 个候选后先尝试快速返回（无缩放裁剪）；第 9、15 个候选后各融合解码一次。
        if ((index == 0 || index == 8 || index == 14) && averageCount > 0) {
            NSMutableArray<NSNumber *> *averages = [NSMutableArray arrayWithCapacity:bitCount];
            for (NSUInteger i = 0; i < bitCount; i++) {
                [averages addObject:@(sumAverages[i] / (double)averageCount)];
            }
            NSArray<NSNumber *> *weighted = nil;
            if (weightedCount > 0) {
                NSMutableArray<NSNumber *> *weightedValues = [NSMutableArray arrayWithCapacity:bitCount];
                for (NSUInteger i = 0; i < bitCount; i++) {
                    [weightedValues addObject:@(sumWeighted[i] / (double)weightedCount)];
                }
                weighted = weightedValues;
            }
            decoded = QCWatermarkExtractCoreFromVoteAverages(averages, weighted, blockCount, NULL);
        }
    }
    free(sumAverages);
    free(sumWeighted);
    if (!decoded && error) {
        *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNotMatched,
                                          @"裁剪恢复失败：多候选重采样融合后仍未检测到有效水印。");
    }
    return decoded;
}

QCWatermarkResult *QCBlindWatermarkExtractCropTemplate(CGImageRef templateImage,
                                                       CGRect cropRect,
                                                       CGSize originalSize,
                                                       NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!templateImage) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNilImage,
                                              @"裁剪恢复失败：模板图像为空。");
        }
        return nil;
    }
    if (!isfinite((double)originalSize.width) || !isfinite((double)originalSize.height) ||
        originalSize.width <= 0.0 || originalSize.height <= 0.0 ||
        originalSize.width > (CGFloat)QCBlindRecoveryMaxSide || originalSize.height > (CGFloat)QCBlindRecoveryMaxSide ||
        (size_t)originalSize.width * (size_t)originalSize.height > (size_t)QCBlindRecoveryMaxPixels) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"裁剪恢复失败：原始尺寸需在 1..16384 且总像素不超过 200,000,000。");
        }
        return nil;
    }
    double minX = (double)CGRectGetMinX(cropRect);
    double minY = (double)CGRectGetMinY(cropRect);
    double maxX = (double)CGRectGetMaxX(cropRect);
    double maxY = (double)CGRectGetMaxY(cropRect);
    if (!isfinite(minX) || !isfinite(minY) || !isfinite(maxX) || !isfinite(maxY) ||
        maxX <= minX || maxY <= minY) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"裁剪恢复失败：裁剪矩形非法。");
        }
        return nil;
    }
    size_t width = (size_t)llround((double)originalSize.width);
    size_t height = (size_t)llround((double)originalSize.height);
    long long x1 = llround(minX);
    long long y1 = llround(minY);
    long long x2 = llround(maxX);
    long long y2 = llround(maxY);
    if (x1 < 0 || y1 < 0 || x2 > (long long)width || y2 > (long long)height || x2 <= x1 || y2 <= y1) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"裁剪恢复失败：裁剪矩形需完整落在原始尺寸范围内。");
        }
        return nil;
    }
    size_t templateWidth = 0;
    size_t templateHeight = 0;
    uint8_t *templatePixels = QCBlindRecoveryCopyRGBA(templateImage, &templateWidth, &templateHeight, error);
    if (!templatePixels) {
        return nil;
    }
    NSError *coreError = nil;
    QCWatermarkResult *result = QCBlindRecoveryExtractCropCoreCandidates(templatePixels,
                                                                         templateWidth,
                                                                         templateHeight,
                                                                         x1,
                                                                         y1,
                                                                         x2,
                                                                         y2,
                                                                         width,
                                                                         height,
                                                                         &coreError);
    free(templatePixels);
    if (result) {
        return result;
    }
    // 核心重复帧未命中时保留旧版裁剪恢复 + 通用提取路径，兼容 256/512 bit 固定帧与扩展自由水印帧。
    NSError *recoverError = nil;
    CGImageRef baseline = QCBlindWatermarkRecoverCrop(templateImage, cropRect, originalSize, &recoverError);
    if (baseline) {
        result = QCWatermarkExtract(baseline, NULL);
        CGImageRelease(baseline);
        if (result) {
            return result;
        }
    }
    if (error) {
        *error = coreError ?: recoverError ?: QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNotMatched,
                                                                        @"裁剪恢复失败：未检测到有效水印。");
    }
    return nil;
}

/// 提取单张候选图片的高鲁棒核心重复帧：返回解码结果并输出软投票置信度。
/// @param image 候选恢复图片。
/// @param outScore 可选输出参数；写入原始 2040 bit 软投票的置信度（0..1），失败时为 0。
/// @return 命中返回水印结果；未命中返回 nil。
static QCWatermarkResult *QCBlindRecoveryEvaluateCoreImage(CGImageRef image, double *outScore) {
    if (outScore) {
        *outScore = 0.0;
    }
    if (!image) {
        return nil;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (QCWatermarkCoreFrameEncodedBitsInternal == 0 ||
        width * height < 64) {
        return nil;
    }
    QCBlindWatermarkOptions options = QCBlindWatermarkOptionsDefault();
    options.d1 = 42.0;
    options.d2 = QCWatermarkCoreBlindStrengthInternal * 5.0 / 6.0;
    options.lumaOnly = YES;
    options.adaptiveStrength = NO;
    QCBlindWatermarkRawResult *raw = QCBlindWatermarkExtractRawResult(image,
                                                                      QCWatermarkCoreFrameEncodedBitsInternal,
                                                                      &options,
                                                                      NULL);
    if (!raw) {
        return nil;
    }
    if (outScore) {
        double score = raw.confidence;
        if (score < 0.0) {
            score = 0.0;
        } else if (score > 1.0) {
            score = 1.0;
        }
        *outScore = score;
    }
    return QCWatermarkExtractCoreFromVoteAverages(raw.averages,
                                                  raw.weightedAverages,
                                                  raw.blockCount,
                                                  NULL);
}

/// 在 RGBA 像素缓冲上按指定角度旋转渲染输出画布（与 QCBlindWatermarkRecoverRotation 采样约定一致）。
/// @param src 源 RGBA 像素。
/// @param srcWidth 源宽度。
/// @param srcHeight 源高度。
/// @param angleDegrees 逆时针校正角度（度）。
/// @param outWidth 输出宽度。
/// @param outHeight 输出高度。
/// @return 返回 malloc 分配的 RGBA 画布（调用方 free）；失败返回 NULL。
static uint8_t *QCBlindRecoveryRenderRotationCanvas(const uint8_t *src,
                                                    size_t srcWidth,
                                                    size_t srcHeight,
                                                    double angleDegrees,
                                                    size_t outWidth,
                                                    size_t outHeight) {
    if (!src || srcWidth == 0 || srcHeight == 0 || outWidth == 0 || outHeight == 0) {
        return NULL;
    }
    uint8_t *dst = (uint8_t *)calloc(outHeight, outWidth * 4);
    if (!dst) {
        return NULL;
    }
    for (size_t i = 0; i < outWidth * outHeight; i++) {
        dst[i * 4 + 3] = 255;
    }
    double radians = -angleDegrees * M_PI / 180.0;
    double cosine = cos(radians);
    double sine = sin(radians);
    double dstCx = (double)outWidth * 0.5;
    double dstCy = (double)outHeight * 0.5;
    double srcCx = (double)srcWidth * 0.5;
    double srcCy = (double)srcHeight * 0.5;
    double H[9] = {
        cosine, -sine, srcCx - cosine * dstCx + sine * dstCy,
        sine, cosine, srcCy - sine * dstCx - cosine * dstCy,
        0.0, 0.0, 1.0
    };
    for (size_t y = 0; y < outHeight; y++) {
        double dy = (double)y + 0.5;
        for (size_t x = 0; x < outWidth; x++) {
            double dx = (double)x + 0.5;
            double sx = H[0] * dx + H[1] * dy + H[2] - 0.5;
            double sy = H[3] * dx + H[4] * dy + H[5] - 0.5;
            if (sx < -0.5 || sy < -0.5 ||
                sx > (double)srcWidth - 0.5 || sy > (double)srcHeight - 0.5) {
                continue;
            }
            if (sx < 0.0) { sx = 0.0; }
            if (sy < 0.0) { sy = 0.0; }
            if (sx > (double)(srcWidth - 1)) { sx = (double)(srcWidth - 1); }
            if (sy > (double)(srcHeight - 1)) { sy = (double)(srcHeight - 1); }
            size_t x0 = (size_t)floor(sx);
            size_t y0 = (size_t)floor(sy);
            size_t x1 = MIN(x0 + 1, srcWidth - 1);
            size_t y1 = MIN(y0 + 1, srcHeight - 1);
            double wx = sx - (double)x0;
            double wy = sy - (double)y0;
            const uint8_t *p00 = src + (y0 * srcWidth + x0) * 4;
            const uint8_t *p01 = src + (y0 * srcWidth + x1) * 4;
            const uint8_t *p10 = src + (y1 * srcWidth + x0) * 4;
            const uint8_t *p11 = src + (y1 * srcWidth + x1) * 4;
            uint8_t *out = dst + (y * outWidth + x) * 4;
            for (int c = 0; c < 3; c++) {
                double top = p00[c] * (1.0 - wx) + p01[c] * wx;
                double bottom = p10[c] * (1.0 - wx) + p11[c] * wx;
                out[c] = QCBlindRecoveryClampByte(top * (1.0 - wy) + bottom * wy);
            }
        }
    }
    return dst;
}

/// 将 RGBA 像素无损旋转 90° 的整数倍（顺时针方向与 QCBlindWatermarkRecoverRotation 正角度一致）。
/// @param src 源 RGBA 像素。
/// @param srcWidth 源宽度。
/// @param srcHeight 源高度。
/// @param turns 顺时针 90° 次数（0..3）。
/// @param outWidth 可选输出旋转后的宽度。
/// @param outHeight 可选输出旋转后的高度。
/// @return 返回 malloc 分配的 RGBA 像素（调用方 free）；失败返回 NULL。
static uint8_t *QCBlindRecoveryRotate90Pixels(const uint8_t *src,
                                              size_t srcWidth,
                                              size_t srcHeight,
                                              int turns,
                                              size_t *outWidth,
                                              size_t *outHeight) {
    int normalized = ((turns % 4) + 4) % 4;
    if (!src || srcWidth == 0 || srcHeight == 0) {
        return NULL;
    }
    size_t width = srcWidth;
    size_t height = srcHeight;
    uint8_t *current = (uint8_t *)malloc(width * height * 4);
    if (!current) {
        return NULL;
    }
    memcpy(current, src, width * height * 4);
    for (int turn = 0; turn < normalized; turn++) {
        size_t nextWidth = height;
        size_t nextHeight = width;
        uint8_t *next = (uint8_t *)malloc(nextWidth * nextHeight * 4);
        if (!next) {
            free(current);
            return NULL;
        }
        for (size_t y = 0; y < nextHeight; y++) {
            for (size_t x = 0; x < nextWidth; x++) {
                size_t sx = y;
                size_t sy = height - 1 - x;
                memcpy(next + (y * nextWidth + x) * 4,
                       current + (sy * width + sx) * 4,
                       4);
            }
        }
        free(current);
        current = next;
        width = nextWidth;
        height = nextHeight;
    }
    if (outWidth) { *outWidth = width; }
    if (outHeight) { *outHeight = height; }
    return current;
}

/// 创建带 alpha 的 RGBA 图像；不接管 canvas 所有权（失败也会释放内部临时缓冲）。
/// @param canvas RGBA 像素（width * height * 4），本函数不 free。
/// @param width 宽度。
/// @param height 高度。
/// @return 返回新 CGImageRef；失败返回 NULL。
static CGImageRef QCBlindRecoveryCreateImageFromPixels(const uint8_t *canvas, size_t width, size_t height) {
    if (!canvas || width == 0 || height == 0) {
        return NULL;
    }
    NSData *data = [NSData dataWithBytes:canvas length:width * height * 4];
    if (!data) {
        return NULL;
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    if (!provider) {
        return NULL;
    }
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

#pragma mark - 透视与旋转恢复

/// 求解 8 自由度单应性矩阵 H，使 dst 四点映射到 src 四点。
/// @param dst 目标坐标（4 点）。
/// @param src 源坐标（4 点）。
/// @param outH 输出 3×3 矩阵前 8 个系数（行优先，H[2][2] 固定为 1）。
/// @return 求解成功返回 YES；四点退化或矩阵奇异返回 NO。
static BOOL QCBlindRecoverySolveHomography(const double dst[4][2],
                                           const double src[4][2],
                                           double outH[9]) {
    double a[8][9];
    memset(a, 0, sizeof(a));
    for (int i = 0; i < 4; i++) {
        double x = dst[i][0];
        double y = dst[i][1];
        double u = src[i][0];
        double v = src[i][1];
        a[i * 2][0] = x;
        a[i * 2][1] = y;
        a[i * 2][2] = 1.0;
        a[i * 2][6] = -u * x;
        a[i * 2][7] = -u * y;
        a[i * 2][8] = u;
        a[i * 2 + 1][3] = x;
        a[i * 2 + 1][4] = y;
        a[i * 2 + 1][5] = 1.0;
        a[i * 2 + 1][6] = -v * x;
        a[i * 2 + 1][7] = -v * y;
        a[i * 2 + 1][8] = v;
    }
    for (int col = 0; col < 8; col++) {
        int pivot = col;
        for (int row = col; row < 8; row++) {
            if (fabs(a[row][col]) > fabs(a[pivot][col])) {
                pivot = row;
            }
        }
        if (fabs(a[pivot][col]) < 1e-12) {
            return NO;
        }
        if (pivot != col) {
            for (int k = col; k < 9; k++) {
                double tmp = a[col][k];
                a[col][k] = a[pivot][k];
                a[pivot][k] = tmp;
            }
        }
        double divisor = a[col][col];
        for (int k = col; k < 9; k++) {
            a[col][k] /= divisor;
        }
        for (int row = 0; row < 8; row++) {
            if (row == col) {
                continue;
            }
            double factor = a[row][col];
            if (factor == 0.0) {
                continue;
            }
            for (int k = col; k < 9; k++) {
                a[row][k] -= factor * a[col][k];
            }
        }
    }
    for (int i = 0; i < 8; i++) {
        outH[i] = a[i][8];
    }
    outH[8] = 1.0;
    return YES;
}

/// 创建不透明 RGBA 输出画布并包装为 CGImageRef。
/// @param canvas malloc 分配的 width * height * 4 像素缓冲，所有权转交给返回图像；失败时函数内释放。
/// @param width 画布宽度。
/// @param height 画布高度。
/// @param error 失败时写入错误对象。
/// @return 返回新 CGImageRef；失败返回 NULL。
static CGImageRef QCBlindRecoveryCreateRGBAImage(uint8_t *canvas,
                                                 size_t width,
                                                 size_t height,
                                                 NSError **error) {
    if (!canvas || width == 0 || height == 0) {
        free(canvas);
        return NULL;
    }
    for (size_t i = 0; i < width * height; i++) {
        canvas[i * 4 + 3] = 255;
    }
    NSData *data = [NSData dataWithBytes:canvas length:width * height * 4];
    free(canvas);
    if (!data) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageWrite,
                                              @"几何恢复失败：无法创建像素数据。");
        }
        return NULL;
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGImageRef output = provider ? CGImageCreate(width,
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
                                                 kCGRenderingIntentDefault) : NULL;
    if (provider) {
        CGDataProviderRelease(provider);
    }
    CGColorSpaceRelease(colorSpace);
    if (!output && error) {
        *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageWrite,
                                          @"几何恢复失败：无法创建输出图像。");
    }
    return output;
}

/// 在 RGBA 像素图上按单应性矩阵逆映射采样，超出源图范围填充黑色。
/// @param src 源 RGBA 像素。
/// @param srcWidth 源宽度。
/// @param srcHeight 源高度。
/// @param H 从输出坐标映射到源坐标的单应性矩阵（9 个元素，行优先）。
/// @param dst 输出 RGBA 像素。
/// @param dstWidth 输出宽度。
/// @param dstHeight 输出高度。
static void QCBlindRecoverySampleHomography(const uint8_t *src,
                                            size_t srcWidth,
                                            size_t srcHeight,
                                            const double H[9],
                                            uint8_t *dst,
                                            size_t dstWidth,
                                            size_t dstHeight) {
    memset(dst, 0, dstWidth * dstHeight * 4);
    for (size_t y = 0; y < dstHeight; y++) {
        double dy = (double)y + 0.5;
        for (size_t x = 0; x < dstWidth; x++) {
            double dx = (double)x + 0.5;
            double den = H[6] * dx + H[7] * dy + H[8];
            if (fabs(den) < 1e-12) {
                continue;
            }
            double sx = (H[0] * dx + H[1] * dy + H[2]) / den - 0.5;
            double sy = (H[3] * dx + H[4] * dy + H[5]) / den - 0.5;
            if (sx < -0.5 || sy < -0.5 || sx > (double)srcWidth - 0.5 || sy > (double)srcHeight - 0.5) {
                continue;
            }
            if (sx < 0.0) { sx = 0.0; }
            if (sy < 0.0) { sy = 0.0; }
            if (sx > (double)(srcWidth - 1)) { sx = (double)(srcWidth - 1); }
            if (sy > (double)(srcHeight - 1)) { sy = (double)(srcHeight - 1); }
            size_t x0 = (size_t)floor(sx);
            size_t y0 = (size_t)floor(sy);
            size_t x1 = MIN(x0 + 1, srcWidth - 1);
            size_t y1 = MIN(y0 + 1, srcHeight - 1);
            double wx = sx - (double)x0;
            double wy = sy - (double)y0;
            const uint8_t *p00 = src + (y0 * srcWidth + x0) * 4;
            const uint8_t *p01 = src + (y0 * srcWidth + x1) * 4;
            const uint8_t *p10 = src + (y1 * srcWidth + x0) * 4;
            const uint8_t *p11 = src + (y1 * srcWidth + x1) * 4;
            uint8_t *out = dst + (y * dstWidth + x) * 4;
            for (int c = 0; c < 3; c++) {
                double top = p00[c] * (1.0 - wx) + p01[c] * wx;
                double bottom = p10[c] * (1.0 - wx) + p11[c] * wx;
                out[c] = QCBlindRecoveryClampByte(top * (1.0 - wy) + bottom * wy);
            }
            out[3] = 255;
        }
    }
}

CGImageRef QCBlindWatermarkRecoverPerspective(CGImageRef image,
                                              QCBlindWatermarkQuad corners,
                                              CGSize outputSize,
                                              NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNilImage,
                                              @"透视恢复失败：输入图像为空。");
        }
        return NULL;
    }
    if (!isfinite((double)outputSize.width) || !isfinite((double)outputSize.height) ||
        outputSize.width <= 0.0 || outputSize.height <= 0.0 ||
        outputSize.width > (CGFloat)QCBlindRecoveryMaxSide || outputSize.height > (CGFloat)QCBlindRecoveryMaxSide ||
        (size_t)outputSize.width * (size_t)outputSize.height > (size_t)QCBlindRecoveryMaxPixels) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"透视恢复失败：输出尺寸需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    CGPoint pts[4] = {corners.topLeft, corners.topRight, corners.bottomLeft, corners.bottomRight};
    for (int i = 0; i < 4; i++) {
        if (!isfinite((double)pts[i].x) || !isfinite((double)pts[i].y)) {
            if (error) {
                *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                                  @"透视恢复失败：角点坐标非法。");
            }
            return NULL;
        }
    }
    size_t outWidth = (size_t)llround((double)outputSize.width);
    size_t outHeight = (size_t)llround((double)outputSize.height);
    size_t srcWidth = 0;
    size_t srcHeight = 0;
    uint8_t *src = QCBlindRecoveryCopyRGBA(image, &srcWidth, &srcHeight, error);
    if (!src) {
        return NULL;
    }
    uint8_t *dst = (uint8_t *)calloc(outHeight, outWidth * 4);
    if (!dst) {
        free(src);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"透视恢复失败：内存分配失败。");
        }
        return NULL;
    }
    double dstPts[4][2] = {
        {0.0, 0.0}, {(double)outWidth, 0.0}, {0.0, (double)outHeight}, {(double)outWidth, (double)outHeight}
    };
    double srcPts[4][2] = {
        {(double)pts[0].x, (double)pts[0].y},
        {(double)pts[1].x, (double)pts[1].y},
        {(double)pts[2].x, (double)pts[2].y},
        {(double)pts[3].x, (double)pts[3].y}
    };
    double H[9];
    if (!QCBlindRecoverySolveHomography(dstPts, srcPts, H)) {
        free(src);
        free(dst);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"透视恢复失败：角点构成退化四边形。");
        }
        return NULL;
    }
    QCBlindRecoverySampleHomography(src, srcWidth, srcHeight, H, dst, outWidth, outHeight);
    free(src);
    return QCBlindRecoveryCreateRGBAImage(dst, outWidth, outHeight, error);
}

CGImageRef QCBlindWatermarkRecoverRotation(CGImageRef image,
                                           double angleDegrees,
                                           CGSize outputSize,
                                           NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNilImage,
                                              @"旋转恢复失败：输入图像为空。");
        }
        return NULL;
    }
    if (!isfinite(angleDegrees) ||
        !isfinite((double)outputSize.width) || !isfinite((double)outputSize.height) ||
        outputSize.width <= 0.0 || outputSize.height <= 0.0 ||
        outputSize.width > (CGFloat)QCBlindRecoveryMaxSide || outputSize.height > (CGFloat)QCBlindRecoveryMaxSide ||
        (size_t)outputSize.width * (size_t)outputSize.height > (size_t)QCBlindRecoveryMaxPixels) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"旋转恢复失败：角度或输出尺寸非法。");
        }
        return NULL;
    }
    size_t outWidth = (size_t)llround((double)outputSize.width);
    size_t outHeight = (size_t)llround((double)outputSize.height);
    size_t srcWidth = 0;
    size_t srcHeight = 0;
    uint8_t *src = QCBlindRecoveryCopyRGBA(image, &srcWidth, &srcHeight, error);
    if (!src) {
        return NULL;
    }
    uint8_t *dst = (uint8_t *)calloc(outHeight, outWidth * 4);
    if (!dst) {
        free(src);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"旋转恢复失败：内存分配失败。");
        }
        return NULL;
    }
    double radians = -angleDegrees * M_PI / 180.0;
    double cosine = cos(radians);
    double sine = sin(radians);
    double dstCx = (double)outWidth * 0.5;
    double dstCy = (double)outHeight * 0.5;
    double srcCx = (double)srcWidth * 0.5;
    double srcCy = (double)srcHeight * 0.5;
    double H[9] = {
        cosine, -sine, srcCx - cosine * dstCx + sine * dstCy,
        sine, cosine, srcCy - sine * dstCx - cosine * dstCy,
        0.0, 0.0, 1.0
    };
    QCBlindRecoverySampleHomography(src, srcWidth, srcHeight, H, dst, outWidth, outHeight);
    free(src);
    return QCBlindRecoveryCreateRGBAImage(dst, outWidth, outHeight, error);
}

CGImageRef QCBlindWatermarkRecoverRotationAuto(CGImageRef image,
                                               CGSize outputSize,
                                               double *outAngleDegrees,
                                               NSError **error) {
    if (error) {
        *error = nil;
    }
    if (outAngleDegrees) {
        *outAngleDegrees = 0.0;
    }
    if (!image) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNilImage,
                                              @"自动旋转恢复失败：输入图像为空。");
        }
        return NULL;
    }
    if (!isfinite((double)outputSize.width) || !isfinite((double)outputSize.height) ||
        outputSize.width <= 0.0 || outputSize.height <= 0.0 ||
        outputSize.width > (CGFloat)QCBlindRecoveryMaxSide || outputSize.height > (CGFloat)QCBlindRecoveryMaxSide ||
        (size_t)outputSize.width * (size_t)outputSize.height > (size_t)QCBlindRecoveryMaxPixels) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"自动旋转恢复失败：输出尺寸需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    size_t outWidth = (size_t)llround((double)outputSize.width);
    size_t outHeight = (size_t)llround((double)outputSize.height);
    size_t srcWidth = 0;
    size_t srcHeight = 0;
    uint8_t *src = QCBlindRecoveryCopyRGBA(image, &srcWidth, &srcHeight, error);
    if (!src) {
        return NULL;
    }
    // 1. 90° 倍数无损快速通道：以 0/90/180/270 顺时针无损旋转后直接尝试核心帧。
    double fastScore = 0.0;
    for (int turns = 0; turns < 4; turns++) {
        size_t rotatedWidth = 0;
        size_t rotatedHeight = 0;
        uint8_t *rotated = QCBlindRecoveryRotate90Pixels(src, srcWidth, srcHeight, turns, &rotatedWidth, &rotatedHeight);
        if (!rotated) {
            continue;
        }
        CGImageRef candidate = QCBlindRecoveryCreateImageFromPixels(rotated, rotatedWidth, rotatedHeight);
        free(rotated);
        if (!candidate) {
            continue;
        }
        double score = 0.0;
        QCWatermarkResult *coreResult = QCBlindRecoveryEvaluateCoreImage(candidate, &score);
        if (turns == 0) {
            fastScore = score;
        }
        if (coreResult) {
            CGImageRelease(candidate);
            // 输出尺寸与无损旋转结果一致时直接返回无损图；否则做一次零角度重采样适配画布。
            if (rotatedWidth == outWidth && rotatedHeight == outHeight) {
                size_t finalW = 0;
                size_t finalH = 0;
                uint8_t *finalPixels = QCBlindRecoveryRotate90Pixels(src, srcWidth, srcHeight, turns, &finalW, &finalH);
                if (!finalPixels) {
                    free(src);
                    if (error) {
                        *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                                          @"自动旋转恢复失败：内存分配失败。");
                    }
                    return NULL;
                }
                CGImageRef output = QCBlindRecoveryCreateImageFromPixels(finalPixels, finalW, finalH);
                free(finalPixels);
                free(src);
                if (!output && error) {
                    *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageWrite,
                                                      @"自动旋转恢复失败：无法创建输出图像。");
                }
                if (output && outAngleDegrees) {
                    *outAngleDegrees = (double)turns * 90.0;
                }
                return output;
            }
            uint8_t *resized = QCBlindRecoveryRenderRotationCanvas(src, srcWidth, srcHeight, (double)turns * 90.0, outWidth, outHeight);
            free(src);
            if (!resized) {
                if (error) {
                    *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                                      @"自动旋转恢复失败：内存分配失败。");
                }
                return NULL;
            }
            CGImageRef output = QCBlindRecoveryCreateImageFromPixels(resized, outWidth, outHeight);
            free(resized);
            if (output && outAngleDegrees) {
                *outAngleDegrees = (double)turns * 90.0;
            }
            return output;
        }
        CGImageRelease(candidate);
    }
    // 2. -45°..45° 粗扫（5° 步长），再按 1°、0.25° 逐级细化；命中即提前返回。
    double bestAngle = 0.0;
    double bestScore = fastScore;
    for (int step = -9; step <= 9; step++) {
        if (step == 0) {
            continue;
        }
        double angle = (double)step * 5.0;
        uint8_t *canvas = QCBlindRecoveryRenderRotationCanvas(src, srcWidth, srcHeight, angle, outWidth, outHeight);
        if (!canvas) {
            continue;
        }
        CGImageRef candidate = QCBlindRecoveryCreateImageFromPixels(canvas, outWidth, outHeight);
        free(canvas);
        if (!candidate) {
            continue;
        }
        double score = 0.0;
        QCWatermarkResult *coreResult = QCBlindRecoveryEvaluateCoreImage(candidate, &score);
        if (coreResult) {
            if (outAngleDegrees) {
                *outAngleDegrees = angle;
            }
            free(src);
            return candidate;
        }
        if (score > bestScore) {
            bestScore = score;
            bestAngle = angle;
        }
        CGImageRelease(candidate);
    }
    const double fineSteps[] = {-4.0, -3.0, -2.0, -1.0, 1.0, 2.0, 3.0, 4.0};
    for (size_t i = 0; i < sizeof(fineSteps) / sizeof(fineSteps[0]); i++) {
        double angle = bestAngle + fineSteps[i];
        if (angle < -45.0 || angle > 45.0) {
            continue;
        }
        uint8_t *canvas = QCBlindRecoveryRenderRotationCanvas(src, srcWidth, srcHeight, angle, outWidth, outHeight);
        if (!canvas) {
            continue;
        }
        CGImageRef candidate = QCBlindRecoveryCreateImageFromPixels(canvas, outWidth, outHeight);
        free(canvas);
        if (!candidate) {
            continue;
        }
        double score = 0.0;
        QCWatermarkResult *coreResult = QCBlindRecoveryEvaluateCoreImage(candidate, &score);
        if (coreResult) {
            if (outAngleDegrees) {
                *outAngleDegrees = angle;
            }
            free(src);
            return candidate;
        }
        if (score > bestScore) {
            bestScore = score;
            bestAngle = angle;
        }
        CGImageRelease(candidate);
    }
    const double finerSteps[] = {-0.75, -0.5, -0.25, 0.25, 0.5, 0.75};
    for (size_t i = 0; i < sizeof(finerSteps) / sizeof(finerSteps[0]); i++) {
        double angle = bestAngle + finerSteps[i];
        if (angle < -45.0 || angle > 45.0) {
            continue;
        }
        uint8_t *canvas = QCBlindRecoveryRenderRotationCanvas(src, srcWidth, srcHeight, angle, outWidth, outHeight);
        if (!canvas) {
            continue;
        }
        CGImageRef candidate = QCBlindRecoveryCreateImageFromPixels(canvas, outWidth, outHeight);
        free(canvas);
        if (!candidate) {
            continue;
        }
        QCWatermarkResult *coreResult = QCBlindRecoveryEvaluateCoreImage(candidate, NULL);
        if (coreResult) {
            if (outAngleDegrees) {
                *outAngleDegrees = angle;
            }
            free(src);
            return candidate;
        }
        CGImageRelease(candidate);
    }
    free(src);
    if (error) {
        *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNotMatched,
                                          @"自动旋转恢复失败：-45°..45° 搜索与 90° 倍速通道均未检测到有效水印。");
    }
    return NULL;
}

#pragma mark - QCBlindWatermarkCropMatch

@implementation QCBlindWatermarkCropMatch

/// 转为字典表示，便于日志与跨进程传输。
/// @return 返回包含裁剪区域、原始尺寸、分数与缩放倍数的字典。
- (NSDictionary<NSString *, id> *)jsonDictionary {
    return @{
        @"x1": @(CGRectGetMinX(self.cropRect)),
        @"y1": @(CGRectGetMinY(self.cropRect)),
        @"x2": @(CGRectGetMaxX(self.cropRect)),
        @"y2": @(CGRectGetMaxY(self.cropRect)),
        @"original_width": @(self.originalSize.width),
        @"original_height": @(self.originalSize.height),
        @"score": @(self.score),
        @"scale": @(self.scale),
    };
}
@end