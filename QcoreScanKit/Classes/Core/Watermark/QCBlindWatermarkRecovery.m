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
#import <limits.h>
#import <stdatomic.h>
#import <dispatch/dispatch.h>
#import <Accelerate/Accelerate.h>

// 锁定浮点收缩策略：禁止编译器把 a+b*c 合并为 FMA（会改变末位舍入，破坏与 Python 端逐字节一致）。
// 与黄金样本 SHA-256 门禁配套；任何情况下不得改为 fast/on。
#pragma clang fp contract(off)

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
    // calloc 而非 malloc：两个重采样循环对 tmp 全覆盖写入，但静态分析器无法
    // 跨 malloc 尺寸与循环边界证明该不变量（报 garbage value）；清零后退化为确定值。
    float *tmp = (float *)calloc((size_t)srcHeight, (size_t)dstWidth * sizeof(float));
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
    if (kernel == 0) {
        for (size_t y = 0; y < cropHeight; y++) {
            double fy = ((double)y + 0.5 + offsetY) * scaleY - 0.5;
            double v = MIN(MAX(fy, 0.0), (double)(templateHeight - 1));
            size_t y0 = (size_t)floor(v);
            size_t ya = MIN(y0 + 1, templateHeight - 1);
            double wy = v - (double)y0;
            uint8_t *outRow = canvas + ((size_t)y1 + y) * width * 4 + (size_t)x1 * 4;
            for (size_t x = 0; x < cropWidth; x++) {
                double fx = ((double)x + 0.5 + offsetX) * scaleX - 0.5;
                double u = MIN(MAX(fx, 0.0), (double)(templateWidth - 1));
                size_t x0 = (size_t)floor(u);
                size_t xa = MIN(x0 + 1, templateWidth - 1);
                double wx = u - (double)x0;
                uint8_t *out = outRow + x * 4;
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
            }
        }
        return canvas;
    }
    // 双三次 / Lanczos3 的权重只与像素行/列位置有关，先按行、列各预计算一次，
    // 避免在每个输出像素的 taps² 循环里重复计算 sin / 三次多项式。
    int lo = (kernel == 1) ? -1 : -2;
    int taps = (kernel == 1) ? 4 : 6;
    double *wxTable = (double *)calloc(cropWidth * (size_t)taps, sizeof(double));
    double *wyTable = (double *)calloc(cropHeight * (size_t)taps, sizeof(double));
    double *sumWx = (double *)calloc(cropWidth, sizeof(double));
    double *sumWy = (double *)calloc(cropHeight, sizeof(double));
    long *centerX = (long *)malloc(cropWidth * sizeof(long));
    long *centerY = (long *)malloc(cropHeight * sizeof(long));
    if (!wxTable || !wyTable || !sumWx || !sumWy || !centerX || !centerY) {
        free(wxTable); free(wyTable); free(sumWx); free(sumWy); free(centerX); free(centerY);
        free(canvas);
        return NULL;
    }
    for (size_t x = 0; x < cropWidth; x++) {
        double fx = ((double)x + 0.5 + offsetX) * scaleX - 0.5;
        if (fx < -0.5 || fx > (double)templateWidth - 0.5) {
            centerX[x] = LONG_MIN;
            continue;
        }
        long cx = (long)floor(fx);
        centerX[x] = cx;
        double sum = 0.0;
        for (int idx = 0; idx < taps; idx++) {
            long xx = cx + lo + idx;
            double weight = 0.0;
            if (xx >= 0 && xx < (long)templateWidth) {
                double delta = fx - (double)xx;
                weight = (kernel == 1)
                    ? QCBlindRecoveryCubicWeight(delta)
                    : QCBlindRecoveryLanczosWeight(delta, 3.0);
            }
            wxTable[x * (size_t)taps + (size_t)idx] = weight;
            sum += weight;
        }
        sumWx[x] = sum;
    }
    for (size_t y = 0; y < cropHeight; y++) {
        double fy = ((double)y + 0.5 + offsetY) * scaleY - 0.5;
        if (fy < -0.5 || fy > (double)templateHeight - 0.5) {
            centerY[y] = LONG_MIN;
            continue;
        }
        long cy = (long)floor(fy);
        centerY[y] = cy;
        double sum = 0.0;
        for (int idx = 0; idx < taps; idx++) {
            long yy = cy + lo + idx;
            double weight = 0.0;
            if (yy >= 0 && yy < (long)templateHeight) {
                double delta = fy - (double)yy;
                weight = (kernel == 1)
                    ? QCBlindRecoveryCubicWeight(delta)
                    : QCBlindRecoveryLanczosWeight(delta, 3.0);
            }
            wyTable[y * (size_t)taps + (size_t)idx] = weight;
            sum += weight;
        }
        sumWy[y] = sum;
    }
    for (size_t y = 0; y < cropHeight; y++) {
        if (centerY[y] == LONG_MIN) {
            continue;
        }
        long cy = centerY[y];
        const double *wyRow = wyTable + y * (size_t)taps;
        uint8_t *outRow = canvas + ((size_t)y1 + y) * width * 4 + (size_t)x1 * 4;
        for (size_t x = 0; x < cropWidth; x++) {
            if (centerX[x] == LONG_MIN) {
                continue;
            }
            double weightSum = sumWx[x] * sumWy[y];
            if (weightSum <= 1e-9) {
                continue;
            }
            long cx = centerX[x];
            const double *wxRow = wxTable + x * (size_t)taps;
            double acc[3] = {0.0, 0.0, 0.0};
            for (int j = 0; j < taps; j++) {
                double wy = wyRow[j];
                if (wy == 0.0) {
                    continue;
                }
                long yy = cy + lo + j;
                if (yy < 0 || yy >= (long)templateHeight) {
                    continue;
                }
                const uint8_t *rowPtr = templatePixels + ((size_t)yy * templateWidth) * 4;
                for (int i = 0; i < taps; i++) {
                    double wx = wxRow[i];
                    if (wx == 0.0) {
                        continue;
                    }
                    long xx = cx + lo + i;
                    if (xx < 0 || xx >= (long)templateWidth) {
                        continue;
                    }
                    double weight = wx * wy;
                    const uint8_t *p = rowPtr + (size_t)xx * 4;
                    acc[0] += (double)p[0] * weight;
                    acc[1] += (double)p[1] * weight;
                    acc[2] += (double)p[2] * weight;
                }
            }
            uint8_t *out = outRow + x * 4;
            out[0] = QCBlindRecoveryClampByte(acc[0] / weightSum);
            out[1] = QCBlindRecoveryClampByte(acc[1] / weightSum);
            out[2] = QCBlindRecoveryClampByte(acc[2] / weightSum);
            out[3] = 255;
        }
    }
    free(wxTable); free(wyTable); free(sumWx); free(sumWy); free(centerX); free(centerY);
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
void QCBlindRecoveryResizeRGBA(const uint8_t *src,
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
/// @param rw 按缩放比例重采样后的模板宽度（工作图像坐标系）。
/// @param rh 按缩放比例重采样后的模板高度（工作图像坐标系）。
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
                float rowDot = 0.0f;
                vDSP_dotpr(templRow, 1, imageRow, 1, &rowDot, (vDSP_Length)rw);
                dot += (double)rowDot;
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
    // 原实现此处曾把 factor 重置为 1.0，但 factor 之后再无读取点
    //（factorX/factorY 直接由 workWidth/width 计算），属死存储，已删除。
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

/// 返回裁剪参数搜索的默认选项（缩放 0.5..2.0，200 个候选）。
/// @return 填充默认值的搜索选项结构体。
QCBlindWatermarkCropSearchOptions QCBlindWatermarkCropSearchOptionsDefault(void) {
    QCBlindWatermarkCropSearchOptions options;
    options.minScale = 0.5;
    options.maxScale = 2.0;
    options.searchCount = 200;
    return options;
}

/// 估算裁剪攻击的模板匹配参数（缩放与平移）。
/// @param originalImage 原始未裁剪图像。
/// @param templateImage 匹配用模板（通常为 originalImage 的裁剪或降采样版本）。
/// @param opts 搜索范围与候选数量；传 NULL 使用默认搜索选项。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 返回最佳匹配（含 scale/offset 与得分）；无法匹配时返回 nil。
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
                                                               YES, 0, 0, 0, 2);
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
    int mediumCount = 1;
    if (!singleScale) {
        mediumLow = MAX(resolved.minScale, bestScale - 2.0 * coarseStep);
        // mediumHigh 仅在本分支内使用（计算 mediumStep），声明局部化；
        // 原先在分支外用 bestScale 初始化的值从未被读取，属死存储。
        double mediumHigh = MIN(effectiveMax, bestScale + 2.0 * coarseStep);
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

/// 按已知的裁剪矩形与原图尺寸，把裁剪图贴回原尺寸画布（缺失区域填灰）。
/// @param templateImage 裁剪后的图像。
/// @param cropRect 裁剪区域在原图坐标系中的位置。
/// @param originalSize 原图尺寸。
/// @param error 接收失败原因（可为 NULL）。
/// @return 返回原图尺寸的恢复图；失败时返回 NULL 并设置 error。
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

/// 用原图作模板，对裁剪图做匹配、恢复并提取水印（一条龙）。
/// @param templateImage 原始未裁剪图像（模板）。
/// @param cropRect 裁剪区域（模板图像坐标系）。
/// @param originalSize 原始图像尺寸（与 cropRect 同坐标系）。
/// @param error 接收失败原因（可为 NULL）。
/// @return 返回提取结果；失败时返回 nil 并设置 error。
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

/// 判断两个 double 大小用于中位数排序。
/// @param a 第一个值。
/// @param b 第二个值。
/// @return 比较结果。
static int QCBlindRecoveryCompareDouble(const void *a, const void *b) {
    double va = *(const double *)a;
    double vb = *(const double *)b;
    return (va > vb) - (va < vb);
}

/// 用鲁棒最小二乘拟合边界直线 v = a * t + b（先最小二乘，再按残差中位数剔除离群点迭代 3 次）。
/// @param t 自变量数组（长度 n）。
/// @param v 因变量数组（长度 n）。
/// @param n 样本数。
/// @param outA 输出斜率。
/// @param outB 输出截距。
/// @return 样本不足或退化时返回 NO。
static BOOL QCBlindRecoveryFitBoundaryLine(const double *t,
                                           const double *v,
                                           size_t n,
                                           double *outA,
                                           double *outB) {
    if (!t || !v || n < 4 || !outA || !outB) {
        return NO;
    }
    uint8_t *keep = (uint8_t *)malloc(n);
    double *residuals = (double *)malloc(n * sizeof(double));
    if (!keep || !residuals) {
        free(keep);
        free(residuals);
        return NO;
    }
    memset(keep, 1, n);
    double a = 0.0;
    double b = 0.0;
    for (int iteration = 0; iteration < 4; iteration++) {
        double sumT = 0.0;
        double sumV = 0.0;
        double sumTT = 0.0;
        double sumTV = 0.0;
        size_t count = 0;
        for (size_t i = 0; i < n; i++) {
            if (!keep[i]) {
                continue;
            }
            sumT += t[i];
            sumV += v[i];
            sumTT += t[i] * t[i];
            sumTV += t[i] * v[i];
            count++;
        }
        if (count < 4) {
            free(keep);
            free(residuals);
            return NO;
        }
        double denom = (double)count * sumTT - sumT * sumT;
        if (fabs(denom) < 1e-9) {
            free(keep);
            free(residuals);
            return NO;
        }
        a = ((double)count * sumTV - sumT * sumV) / denom;
        b = (sumV - a * sumT) / (double)count;
        size_t rcount = 0;
        for (size_t i = 0; i < n; i++) {
            if (!keep[i]) {
                continue;
            }
            residuals[rcount++] = fabs(v[i] - (a * t[i] + b));
        }
        if (rcount < 4) {
            break;
        }
        qsort(residuals, rcount, sizeof(double), QCBlindRecoveryCompareDouble);
        double median = residuals[rcount / 2];
        double limit = MAX(2.0, median * 2.5);
        size_t newCount = 0;
        for (size_t i = 0; i < n; i++) {
            if (!keep[i]) {
                continue;
            }
            double residual = fabs(v[i] - (a * t[i] + b));
            if (residual > limit) {
                keep[i] = 0;
            } else {
                newCount++;
            }
        }
        if (newCount < 4 || newCount == count) {
            break;
        }
    }
    free(keep);
    free(residuals);
    *outA = a;
    *outB = b;
    return YES;
}

/// 求解两条边界直线交点：x = ax * y + bx 与 y = ay * x + by。
/// @param ax 垂直边界 x 关于 y 的斜率。
/// @param bx 垂直边界截距。
/// @param ay 水平边界 y 关于 x 的斜率。
/// @param by 水平边界截距。
/// @param outX 输出交点 x。
/// @param outY 输出交点 y。
/// @return 两条直线近乎平行时返回 NO。
static BOOL QCBlindRecoveryIntersectLines(double ax, double bx,
                                          double ay, double by,
                                          double *outX, double *outY) {
    double denom = 1.0 - ax * ay;
    if (fabs(denom) < 1e-4) {
        return NO;
    }
    double x = (ax * by + bx) / denom;
    double y = ay * x + by;
    if (!isfinite(x) || !isfinite(y)) {
        return NO;
    }
    *outX = x;
    *outY = y;
    return YES;
}

/// 计算四边形面积（鞋带公式绝对值的一半）。
/// @param pts 四个顶点。
/// @return 面积（像素平方）。
static double QCBlindRecoveryQuadArea(const double pts[4][2]) {
    double sum = 0.0;
    for (int i = 0; i < 4; i++) {
        int j = (i + 1) % 4;
        sum += pts[i][0] * pts[j][1] - pts[j][0] * pts[i][1];
    }
    return fabs(sum) * 0.5;
}

/// 按指定背景色从 RGBA 图像中检测内容四边形。
/// @param src 输入 RGBA 像素。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param bgR 背景色红色通道。
/// @param bgG 背景色绿色通道。
/// @param bgB 背景色蓝色通道。
/// @param minContentRatio 允许的最小内容占比。
/// @param maxContentRatio 允许的最大内容占比。
/// @param maxBackgroundRatio 允许的最大背景占比。
/// @param lineThresholdRatio 行/列有效内容像素阈值占图像宽高的比例。
/// @param outQuad 成功时写入检测到的内容四角。
/// @return 成功检测到凸四边形返回 YES，否则返回 NO。
static BOOL QCBlindRecoveryDetectQuadWithBackground(const uint8_t *src,
                                                    size_t width,
                                                    size_t height,
                                                    int bgR,
                                                    int bgG,
                                                    int bgB,
                                                    double minContentRatio,
                                                    double maxContentRatio,
                                                    double maxBackgroundRatio,
                                                    double lineThresholdRatio,
                                                    QCBlindWatermarkQuad *outQuad) {
    if (!src || !outQuad || width < 16 || height < 16) {
        return NO;
    }
    uint8_t *mask = (uint8_t *)calloc(width * height, 1);
    int *rowCount = (int *)calloc(height, sizeof(int));
    int *colCount = (int *)calloc(width, sizeof(int));
    if (!mask || !rowCount || !colCount) {
        free(mask);
        free(rowCount);
        free(colCount);
        return NO;
    }
    size_t contentPixels = 0;
    for (size_t y = 0; y < height; y++) {
        for (size_t x = 0; x < width; x++) {
            const uint8_t *p = src + (y * width + x) * 4;
            int d = abs((int)p[0] - bgR);
            int dg = abs((int)p[1] - bgG);
            int db = abs((int)p[2] - bgB);
            if (dg > d) { d = dg; }
            if (db > d) { d = db; }
            if (d > 18) {
                mask[y * width + x] = 1;
                rowCount[y]++;
                colCount[x]++;
                contentPixels++;
            }
        }
    }
    double totalPixels = (double)(width * height);
    double contentRatio = (double)contentPixels / totalPixels;
    double backgroundRatio = 1.0 - contentRatio;
    if (contentPixels == 0 || contentRatio < minContentRatio ||
        contentRatio > maxContentRatio || backgroundRatio > maxBackgroundRatio) {
        free(mask);
        free(rowCount);
        free(colCount);
        return NO;
    }
    int rowThreshold = MAX(2, (int)((double)width * lineThresholdRatio));
    int colThreshold = MAX(2, (int)((double)height * lineThresholdRatio));
    int yMin = -1, yMax = -1, xMin = -1, xMax = -1;
    for (size_t y = 0; y < height; y++) {
        if (rowCount[y] >= rowThreshold) {
            if (yMin < 0) { yMin = (int)y; }
            yMax = (int)y;
        }
    }
    for (size_t x = 0; x < width; x++) {
        if (colCount[x] >= colThreshold) {
            if (xMin < 0) { xMin = (int)x; }
            xMax = (int)x;
        }
    }
    if (yMin < 0 || xMin < 0 || yMax - yMin < 16 || xMax - xMin < 16) {
        free(mask);
        free(rowCount);
        free(colCount);
        return NO;
    }
    size_t maxSamples = (size_t)(yMax - yMin + 1) + (size_t)(xMax - xMin + 1);
    double *leftT = (double *)malloc(sizeof(double) * maxSamples);
    double *leftV = (double *)malloc(sizeof(double) * maxSamples);
    double *rightT = (double *)malloc(sizeof(double) * maxSamples);
    double *rightV = (double *)malloc(sizeof(double) * maxSamples);
    double *topT = (double *)malloc(sizeof(double) * (size_t)(xMax - xMin + 1));
    double *topV = (double *)malloc(sizeof(double) * (size_t)(xMax - xMin + 1));
    double *bottomT = (double *)malloc(sizeof(double) * (size_t)(xMax - xMin + 1));
    double *bottomV = (double *)malloc(sizeof(double) * (size_t)(xMax - xMin + 1));
    if (!leftT || !leftV || !rightT || !rightV || !topT || !topV || !bottomT || !bottomV) {
        free(mask); free(rowCount); free(colCount);
        free(leftT); free(leftV); free(rightT); free(rightV);
        free(topT); free(topV); free(bottomT); free(bottomV);
        return NO;
    }
    size_t leftN = 0, rightN = 0, topN = 0, bottomN = 0;
    for (int y = yMin; y <= yMax; y++) {
        int first = -1, last = -1;
        for (int x = xMin; x <= xMax; x++) {
            if (mask[(size_t)y * width + (size_t)x]) {
                if (first < 0) { first = x; }
                last = x;
            }
        }
        if (first >= 0 && last - first >= 4) {
            leftT[leftN] = (double)y; leftV[leftN] = (double)first; leftN++;
            // 右侧像素索引是最后一个内容像素，几何边界在像素外沿，需 +1 对齐四角坐标约定。
            rightT[rightN] = (double)y; rightV[rightN] = (double)last + 1.0; rightN++;
        }
    }
    for (int x = xMin; x <= xMax; x++) {
        int first = -1, last = -1;
        for (int y = yMin; y <= yMax; y++) {
            if (mask[(size_t)y * width + (size_t)x]) {
                if (first < 0) { first = y; }
                last = y;
            }
        }
        if (first >= 0 && last - first >= 4) {
            topT[topN] = (double)x; topV[topN] = (double)first; topN++;
            // 底部像素索引是最后一个内容像素，几何边界在像素外沿，需 +1 对齐四角坐标约定。
            bottomT[bottomN] = (double)x; bottomV[bottomN] = (double)last + 1.0; bottomN++;
        }
    }
    double aL = 0, bL = 0, aR = 0, bR = 0, aT = 0, bT = 0, aB = 0, bB = 0;
    BOOL ok = QCBlindRecoveryFitBoundaryLine(leftT, leftV, leftN, &aL, &bL) &&
              QCBlindRecoveryFitBoundaryLine(rightT, rightV, rightN, &aR, &bR) &&
              QCBlindRecoveryFitBoundaryLine(topT, topV, topN, &aT, &bT) &&
              QCBlindRecoveryFitBoundaryLine(bottomT, bottomV, bottomN, &aB, &bB);
    double pts[4][2] = {{0}};
    if (ok) {
        ok = QCBlindRecoveryIntersectLines(aL, bL, aT, bT, &pts[0][0], &pts[0][1]) &&
             QCBlindRecoveryIntersectLines(aR, bR, aT, bT, &pts[1][0], &pts[1][1]) &&
             QCBlindRecoveryIntersectLines(aL, bL, aB, bB, &pts[2][0], &pts[2][1]) &&
             QCBlindRecoveryIntersectLines(aR, bR, aB, bB, &pts[3][0], &pts[3][1]);
    }
    free(mask); free(rowCount); free(colCount);
    free(leftT); free(leftV); free(rightT); free(rightV);
    free(topT); free(topV); free(bottomT); free(bottomV);
    if (!ok) {
        return NO;
    }
    double marginX = (double)width * 0.06;
    double marginY = (double)height * 0.06;
    for (int i = 0; i < 4; i++) {
        if (!isfinite(pts[i][0]) || !isfinite(pts[i][1]) ||
            pts[i][0] < -marginX || pts[i][0] > (double)width + marginX ||
            pts[i][1] < -marginY || pts[i][1] > (double)height + marginY) {
            return NO;
        }
        pts[i][0] = MIN(MAX(pts[i][0], 0.0), (double)width);
        pts[i][1] = MIN(MAX(pts[i][1], 0.0), (double)height);
    }
    // 凸性检查：按周长顺序 TL -> TR -> BR -> BL 计算叉积，符号应一致。
    double ordered[4][2] = { {pts[0][0], pts[0][1]}, {pts[1][0], pts[1][1]},
                             {pts[3][0], pts[3][1]}, {pts[2][0], pts[2][1]} };
    double area = QCBlindRecoveryQuadArea(ordered);
    if (area < (double)(width * height) * 0.08) {
        return NO;
    }
    double sign = 0.0;
    for (int i = 0; i < 4; i++) {
        int j = (i + 1) % 4;
        int n = (i + 2) % 4;
        double cross = (ordered[j][0] - ordered[i][0]) * (ordered[n][1] - ordered[j][1]) -
                       (ordered[j][1] - ordered[i][1]) * (ordered[n][0] - ordered[j][0]);
        if (fabs(cross) < 1e-6) {
            return NO;
        }
        if (sign == 0.0) {
            sign = cross > 0.0 ? 1.0 : -1.0;
        } else if ((cross > 0.0 ? 1.0 : -1.0) != sign) {
            return NO;
        }
    }
    outQuad->topLeft = CGPointMake(pts[0][0], pts[0][1]);
    outQuad->topRight = CGPointMake(pts[1][0], pts[1][1]);
    outQuad->bottomLeft = CGPointMake(pts[2][0], pts[2][1]);
    outQuad->bottomRight = CGPointMake(pts[3][0], pts[3][1]);
    return YES;
}

/// 从四条边像素中位数估计留白/截屏背景色并检测内容四边形。
/// @param src 输入 RGBA 像素。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param outQuad 成功时写入检测到的内容四角。
/// @return 检测到边界清晰的内容四边形返回 YES，否则返回 NO。
static BOOL QCBlindRecoveryDetectContentQuad(const uint8_t *src,
                                             size_t width,
                                             size_t height,
                                             QCBlindWatermarkQuad *outQuad) {
    if (!src || !outQuad || width < 16 || height < 16) {
        return NO;
    }
    size_t borderCount = (width * 2 + height * 2);
    uint8_t *br = (uint8_t *)malloc(borderCount);
    uint8_t *bg = (uint8_t *)malloc(borderCount);
    uint8_t *bb = (uint8_t *)malloc(borderCount);
    if (!br || !bg || !bb) {
        free(br); free(bg); free(bb);
        return NO;
    }
    size_t k = 0;
    for (size_t x = 0; x < width; x++) {
        const uint8_t *top = src + x * 4;
        const uint8_t *bottom = src + ((height - 1) * width + x) * 4;
        br[k] = top[0]; bg[k] = top[1]; bb[k] = top[2]; k++;
        br[k] = bottom[0]; bg[k] = bottom[1]; bb[k] = bottom[2]; k++;
    }
    for (size_t y = 0; y < height; y++) {
        const uint8_t *left = src + (y * width) * 4;
        const uint8_t *right = src + (y * width + width - 1) * 4;
        br[k] = left[0]; bg[k] = left[1]; bb[k] = left[2]; k++;
        br[k] = right[0]; bg[k] = right[1]; bb[k] = right[2]; k++;
    }
    // 简单插入排序后取中位数（边像素数量最多为 4 倍单边，开销可忽略）。
    for (size_t i = 1; i < k; i++) {
        uint8_t vr = br[i], vg = bg[i], vb = bb[i];
        size_t j = i;
        while (j > 0 && (br[j - 1] > vr || (br[j - 1] == vr && bg[j - 1] > vg))) {
            br[j] = br[j - 1]; bg[j] = bg[j - 1]; bb[j] = bb[j - 1];
            j--;
        }
        br[j] = vr; bg[j] = vg; bb[j] = vb;
    }
    int bgR = br[k / 2], bgG = bg[k / 2], bgB = bb[k / 2];
    free(br); free(bg); free(bb);
    return QCBlindRecoveryDetectQuadWithBackground(src, width, height,
                                                    bgR, bgG, bgB,
                                                    0.0, 0.90, 1.0, 0.015,
                                                    outQuad);
}

/// 在常规边框背景估计失败时，从四角小色块推断背景色并检测满屏透视产生的细小背景三角区。
/// 适用于内容覆盖图像 80%..99.95%、只在四角或边缘留下少量纯色背景（黑边/白边）的满屏透视变形；
/// 要求至少两个角点颜色一致且背景占比受控，避免普通照片中被误当背景色的大面积天空或墙面。
/// @param src 输入 RGBA 像素。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param outQuad 成功时写入检测到的内容四角。
/// @return 检测到满屏透视内容四边形返回 YES，否则返回 NO。
static BOOL QCBlindRecoveryDetectContentQuadFromCorners(const uint8_t *src,
                                                        size_t width,
                                                        size_t height,
                                                        QCBlindWatermarkQuad *outQuad) {
    if (!src || !outQuad || width < 16 || height < 16) {
        return NO;
    }
    size_t patch = MIN((size_t)3, MAX((size_t)1, MIN(width, height) / 100));
    CGPoint corners[4] = {
        CGPointMake(0.0, 0.0),
        CGPointMake((CGFloat)(width - patch), 0.0),
        CGPointMake(0.0, (CGFloat)(height - patch)),
        CGPointMake((CGFloat)(width - patch), (CGFloat)(height - patch))
    };
    double color[4][3];
    for (int i = 0; i < 4; i++) {
        size_t ox = (size_t)corners[i].x;
        size_t oy = (size_t)corners[i].y;
        double sum[3] = {0.0, 0.0, 0.0};
        size_t count = 0;
        for (size_t dy = 0; dy < patch; dy++) {
            for (size_t dx = 0; dx < patch; dx++) {
                const uint8_t *p = src + ((oy + dy) * width + (ox + dx)) * 4;
                sum[0] += p[0]; sum[1] += p[1]; sum[2] += p[2];
                count++;
            }
        }
        color[i][0] = sum[0] / (double)count;
        color[i][1] = sum[1] / (double)count;
        color[i][2] = sum[2] / (double)count;
    }
    int bestMembers[4] = {0, 0, 0, 0};
    int bestCount = 0;
    for (int i = 0; i < 4; i++) {
        int members[4] = {0, 0, 0, 0};
        int count = 0;
        for (int j = 0; j < 4; j++) {
            double d = fabs(color[i][0] - color[j][0]);
            double dg = fabs(color[i][1] - color[j][1]);
            double db = fabs(color[i][2] - color[j][2]);
            if (dg > d) { d = dg; }
            if (db > d) { d = db; }
            if (d <= 22.0) {
                members[count++] = j;
            }
        }
        if (count > bestCount) {
            bestCount = count;
            for (int m = 0; m < 4; m++) {
                bestMembers[m] = members[m];
            }
        }
    }
    if (bestCount < 2) {
        return NO;
    }
    double bgSum[3] = {0.0, 0.0, 0.0};
    for (int m = 0; m < bestCount; m++) {
        int idx = bestMembers[m];
        bgSum[0] += color[idx][0];
        bgSum[1] += color[idx][1];
        bgSum[2] += color[idx][2];
    }
    int bgR = (int)llround(bgSum[0] / (double)bestCount);
    int bgG = (int)llround(bgSum[1] / (double)bestCount);
    int bgB = (int)llround(bgSum[2] / (double)bestCount);
    double maxBgRatio = bestCount >= 3 ? 0.18 : 0.05;
    return QCBlindRecoveryDetectQuadWithBackground(src, width, height,
                                                    bgR, bgG, bgB,
                                                    0.80, 0.9995, maxBgRatio, 0.004,
                                                    outQuad);
}

/// 判断检测到的四边形是否近似轴对齐矩形（适用于截屏留白裁剪融合路径）。
/// @param quad 四角坐标。
/// @param outRect 输出轴对齐外接矩形。
/// @return 四条边偏离水平/垂直不超过 0.5° 且矩形有效时返回 YES。
static BOOL QCBlindRecoveryQuadIsAxisAligned(QCBlindWatermarkQuad quad, CGRect *outRect) {
    double xTL = quad.topLeft.x, yTL = quad.topLeft.y;
    double xTR = quad.topRight.x, yTR = quad.topRight.y;
    double xBL = quad.bottomLeft.x, yBL = quad.bottomLeft.y;
    double xBR = quad.bottomRight.x, yBR = quad.bottomRight.y;
    // 轴对齐判定需足够严格（0.5°）：满屏透视/轻微倾斜四边形（如 1°/600px 级）必须走逆透视而不是错误裁剪。
    double tanLimit = tan(0.5 * M_PI / 180.0);
    double widthTop = fabs(xTR - xTL);
    double widthBottom = fabs(xBR - xBL);
    double heightLeft = fabs(yBL - yTL);
    double heightRight = fabs(yBR - yTR);
    if (widthTop < 16.0 || widthBottom < 16.0 || heightLeft < 16.0 || heightRight < 16.0) {
        return NO;
    }
    if (fabs(yTR - yTL) > widthTop * tanLimit || fabs(yBR - yBL) > widthBottom * tanLimit ||
        fabs(xBL - xTL) > heightLeft * tanLimit || fabs(xBR - xTR) > heightRight * tanLimit) {
        return NO;
    }
    double minX = MIN(MIN(xTL, xTR), MIN(xBL, xBR));
    double maxX = MAX(MAX(xTL, xTR), MAX(xBL, xBR));
    double minY = MIN(MIN(yTL, yTR), MIN(yBL, yBR));
    double maxY = MAX(MAX(yTL, yTR), MAX(yBL, yBR));
    if (maxX - minX < 16.0 || maxY - minY < 16.0) {
        return NO;
    }
    if (outRect) {
        *outRect = CGRectMake(minX, minY, maxX - minX, maxY - minY);
    }
    return YES;
}

/// 从已加载的 RGBA 源图按四角执行透视恢复，返回新图。
/// @param src RGBA 像素。
/// @param srcWidth 源宽度。
/// @param srcHeight 源高度。
/// @param corners 内容四角。
/// @param outWidth 输出宽度。
/// @param outHeight 输出高度。
/// @param error 失败时写入错误对象。
/// @return 返回新 CGImageRef；失败返回 NULL。
/// 签名标注 CF_RETURNS_RETAINED：static 函数名不含 Create，但内部按 Create 契约
/// 返回新 CGImageRef（+1 所有权），声明契约可让静态分析器正确跟踪调用方释放。
static CGImageRef QCBlindRecoveryRenderPerspectiveFromRGBA(const uint8_t *src,
                                                           size_t srcWidth,
                                                           size_t srcHeight,
                                                           QCBlindWatermarkQuad corners,
                                                           size_t outWidth,
                                                           size_t outHeight,
                                                           NSError **error) CF_RETURNS_RETAINED {
    uint8_t *dst = (uint8_t *)calloc(outHeight, outWidth * 4);
    if (!dst) {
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
        {(double)corners.topLeft.x, (double)corners.topLeft.y},
        {(double)corners.topRight.x, (double)corners.topRight.y},
        {(double)corners.bottomLeft.x, (double)corners.bottomLeft.y},
        {(double)corners.bottomRight.x, (double)corners.bottomRight.y}
    };
    double H[9];
    if (!QCBlindRecoverySolveHomography(dstPts, srcPts, H)) {
        free(dst);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"透视恢复失败：角点构成退化四边形。");
        }
        return NULL;
    }
    QCBlindRecoverySampleHomography(src, srcWidth, srcHeight, H, dst, outWidth, outHeight);
    for (size_t i = 0; i < outWidth * outHeight; i++) {
        dst[i * 4 + 3] = 255;
    }
    CGImageRef output = QCBlindRecoveryCreateImageFromPixels(dst, outWidth, outHeight);
    free(dst);
    if (!output && error) {
        *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageWrite,
                                          @"透视恢复失败：无法创建输出图像。");
    }
    return output;
}

/// 按给定的四角坐标做透视矫正，输出 outputSize 的正视图。
/// @param image 输入图像。
/// @param corners 四个角点（左上、右上、右下、左下）。
/// @param outputSize 输出尺寸。
/// @param error 接收失败原因（可为 NULL）。
/// @return 返回矫正后的图像；失败时返回 NULL 并设置 error。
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

/// 按给定角度旋转图像并居中裁剪到 outputSize。
/// @param image 输入图像。
/// @param angleDegrees 逆时针旋转角度（度）。
/// @param outputSize 输出尺寸。
/// @param error 接收失败原因（可为 NULL）。
/// @return 返回旋转后的图像；失败时返回 NULL 并设置 error。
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

/// 自动搜索最佳旋转角度（细粒度角度扫描），并输出矫正后的图像。
/// @param image 输入图像。
/// @param outputSize 输出尺寸。
/// @param outAngleDegrees 接收检测到的角度（可为 NULL）。
/// @param error 接收失败原因（可为 NULL）。
/// @return 返回矫正后的图像；失败时返回 NULL 并设置 error。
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
    // 2. 全 360° 粗扫（5° 步长，覆盖 -180°..175°），按离 0° 由近到远依次尝试正负角度，
    //    使常见小角度旋转尽早命中；随后按 1°、0.25° 逐级细化。
    double bestAngle = 0.0;
    double bestScore = fastScore;
    for (int step = 1; step <= 36; step++) {
        for (int signIndex = 0; signIndex < 2; signIndex++) {
            double angle = (signIndex == 0 ? 1.0 : -1.0) * (double)step * 5.0;
            // +180° 与 -180° 等价，仅保留 -180° 避免重复评估。
            if (angle >= 180.0) {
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
    }
    const double fineSteps[] = {-4.0, -3.0, -2.0, -1.0, 1.0, 2.0, 3.0, 4.0};
    for (size_t i = 0; i < sizeof(fineSteps) / sizeof(fineSteps[0]); i++) {
        double angle = bestAngle + fineSteps[i];
        if (angle <= -180.0 || angle > 180.0) {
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
        if (angle <= -180.0 || angle > 180.0) {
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
                                          @"自动旋转恢复失败：全 360° 角度搜索与 90° 倍速通道均未检测到有效水印。");
    }
    return NULL;
}

/// 从 RGBA 源图画布中按像素矩形裁剪出子图（不缩放）。
/// @param src 源 RGBA 像素。
/// @param srcWidth 源宽度。
/// @param srcHeight 源高度。
/// @param cropRect 源图内的像素矩形（需完整落在源图范围内）。
/// @return 返回新 CGImageRef；失败返回 NULL。
static CGImageRef QCBlindRecoveryCreateCropImageFromRGBA(const uint8_t *src,
                                                         size_t srcWidth,
                                                         size_t srcHeight,
                                                         CGRect cropRect) {
    if (!src) {
        return NULL;
    }
    long long x1 = llround((double)CGRectGetMinX(cropRect));
    long long y1 = llround((double)CGRectGetMinY(cropRect));
    long long x2 = llround((double)CGRectGetMaxX(cropRect));
    long long y2 = llround((double)CGRectGetMaxY(cropRect));
    if (x1 < 0 || y1 < 0 || x2 > (long long)srcWidth || y2 > (long long)srcHeight || x2 <= x1 || y2 <= y1) {
        return NULL;
    }
    size_t cropWidth = (size_t)(x2 - x1);
    size_t cropHeight = (size_t)(y2 - y1);
    uint8_t *crop = (uint8_t *)malloc(cropWidth * cropHeight * 4);
    if (!crop) {
        return NULL;
    }
    for (size_t y = 0; y < cropHeight; y++) {
        memcpy(crop + y * cropWidth * 4,
               src + ((size_t)y1 + y) * srcWidth * 4 + (size_t)x1 * 4,
               cropWidth * 4);
    }
    CGImageRef output = QCBlindRecoveryCreateImageFromPixels(crop, cropWidth, cropHeight);
    free(crop);
    return output;
}

/// 自动检测四角并做透视矫正，同时回传检测到的角点。
/// @param image 输入图像。
/// @param outputSize 输出尺寸。
/// @param outCorners 接收检测到的四角（可为 NULL）。
/// @param error 接收失败原因（可为 NULL）。
/// @return 返回矫正后的图像；失败时返回 NULL 并设置 error。
// 定义处补充 CF_RETURNS_RETAINED 与头文件声明保持一致：
// 静态分析器在同 TU 内分析调用点时以定义签名为准，缺标注时会把 +1 返回误判为借用引用。
CGImageRef QCBlindWatermarkRecoverPerspectiveAuto(CGImageRef image,
                                                  CGSize outputSize,
                                                  QCBlindWatermarkQuad *outCorners,
                                                  NSError **error) CF_RETURNS_RETAINED {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNilImage,
                                              @"自动透视恢复失败：输入图像为空。");
        }
        return NULL;
    }
    if (!isfinite((double)outputSize.width) || !isfinite((double)outputSize.height) ||
        outputSize.width <= 0.0 || outputSize.height <= 0.0 ||
        outputSize.width > (CGFloat)QCBlindRecoveryMaxSide || outputSize.height > (CGFloat)QCBlindRecoveryMaxSide ||
        (size_t)outputSize.width * (size_t)outputSize.height > (size_t)QCBlindRecoveryMaxPixels) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"自动透视恢复失败：输出尺寸需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    size_t srcWidth = 0;
    size_t srcHeight = 0;
    uint8_t *src = QCBlindRecoveryCopyRGBA(image, &srcWidth, &srcHeight, error);
    if (!src) {
        return NULL;
    }
    size_t outWidth = (size_t)llround((double)outputSize.width);
    size_t outHeight = (size_t)llround((double)outputSize.height);
    // 1. 检测白色/黑色留白或透视内容四边形；无可见边框时再直接检查原图。
    QCBlindWatermarkQuad quad;
    BOOL detected = QCBlindRecoveryDetectContentQuad(src, srcWidth, srcHeight, &quad);
    if (!detected) {
        detected = QCBlindRecoveryDetectContentQuadFromCorners(src, srcWidth, srcHeight, &quad);
    }
    if (detected) {
        CGRect cropRect = CGRectZero;
        if (QCBlindRecoveryQuadIsAxisAligned(quad, &cropRect)) {
            // 2a. 轴对齐截屏留白：先裁剪内容区域，再走多候选融合恢复并保留原图相位。
            CGImageRef cropped = QCBlindRecoveryCreateCropImageFromRGBA(src, srcWidth, srcHeight, cropRect);
            if (cropped) {
                NSError *cropError = nil;
                QCWatermarkResult *cropResult = QCBlindWatermarkExtractCropTemplate(cropped, cropRect, outputSize, &cropError);
                if (cropResult) {
                    CGImageRef cropRecovered = QCBlindWatermarkRecoverCrop(cropped, cropRect, outputSize, error);
                    CGImageRelease(cropped);
                    if (cropRecovered) {
                        free(src);
                        if (outCorners) {
                            QCBlindWatermarkQuad rectQuad = {
                                CGPointMake(CGRectGetMinX(cropRect), CGRectGetMinY(cropRect)),
                                CGPointMake(CGRectGetMaxX(cropRect), CGRectGetMinY(cropRect)),
                                CGPointMake(CGRectGetMinX(cropRect), CGRectGetMaxY(cropRect)),
                                CGPointMake(CGRectGetMaxX(cropRect), CGRectGetMaxY(cropRect))
                            };
                            *outCorners = rectQuad;
                        }
                        return cropRecovered;
                    }
                } else {
                    CGImageRelease(cropped);
                }
            }
        } else {
            // 2b. 非轴对齐透视四边形：逆单应性恢复并验证核心帧。
            CGImageRef recovered = QCBlindRecoveryRenderPerspectiveFromRGBA(src, srcWidth, srcHeight, quad, outWidth, outHeight, NULL);
            if (recovered) {
                if (QCBlindRecoveryEvaluateCoreImage(recovered, NULL)) {
                    free(src);
                    if (outCorners) {
                        *outCorners = quad;
                    }
                    return recovered;
                }
                CGImageRelease(recovered);
            }
        }
    }
    // 3. 原图已可提取核心帧时直接成功（全图四角）。
    QCWatermarkResult *directResult = QCBlindRecoveryEvaluateCoreImage(image, NULL);
    if (directResult) {
        QCBlindWatermarkQuad full = {
            CGPointMake(0.0, 0.0),
            CGPointMake((CGFloat)srcWidth, 0.0),
            CGPointMake(0.0, (CGFloat)srcHeight),
            CGPointMake((CGFloat)srcWidth, (CGFloat)srcHeight)
        };
        if (outCorners) {
            *outCorners = full;
        }
        CGImageRef output = NULL;
        if (srcWidth == outWidth && srcHeight == outHeight) {
            output = CGImageRetain(image);
        } else {
            uint8_t *canvas = QCBlindRecoveryRenderRotationCanvas(src, srcWidth, srcHeight, 0.0, outWidth, outHeight);
            free(src);
            if (canvas) {
                output = QCBlindRecoveryCreateImageFromPixels(canvas, outWidth, outHeight);
                free(canvas);
            }
            if (!output && error) {
                *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageWrite,
                                                  @"自动透视恢复失败：无法创建输出图像。");
            }
            return output;
        }
        free(src);
        return output;
    }
    if (!detected && error) {
        *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNotMatched,
                                          @"自动透视恢复失败：未检测到可分辨的内容边框或水印。");
    }
    free(src);
    if (error) {
        *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNotMatched,
                                          @"自动透视恢复失败：检测到内容边界但恢复后未检测到有效水印。");
    }
    return NULL;
}

/// 无原图裁剪恢复的候选搜索槽数：每个余数位置保留最多 4 个完整可见分块，
/// 其中部分可能因纯色填充无效而需要回退到下一个槽位。
enum {
    QCBlindCropAutoBitCount = 2040,
    QCBlindCropAutoHeaderBits = 32,
};

/// 无原图裁剪搜索的共享停止状态，用于并行相位命中、超时或外部取消时尽快结束其余搜索。
typedef struct {
    atomic_bool cancel;    ///< 命中共用水印或超时后置为 true，通知所有工作线程停止。
    atomic_bool timedOut;  ///< 因超时触发停止时置为 true。
    double deadline;       ///< CFAbsoluteTime 截止时间；小于等于 0 表示不限制。
} QCBlindCropAutoRunState;

/// 检查无原图裁剪搜索是否应停止。
/// @param state 共享运行状态，可为 NULL。
/// @return 已命中取消或超过截止时间返回 YES。
static BOOL QCBlindCropAutoShouldStop(QCBlindCropAutoRunState *state) {
    if (!state) {
        return NO;
    }
    if (atomic_load_explicit(&state->cancel, memory_order_relaxed)) {
        return YES;
    }
    if (state->deadline > 0.0 && CFAbsoluteTimeGetCurrent() >= state->deadline) {
        atomic_store_explicit(&state->timedOut, true, memory_order_relaxed);
        atomic_store_explicit(&state->cancel, true, memory_order_relaxed);
        return YES;
    }
    return NO;
}

/// 按候选偏移试算 32 个核心帧头部比特的匹配度。
/// @param context 当前相位的逐块网格上下文。
/// @param stride 候选原图分块列数 B0。
/// @param base 候选原图起始分块序号 K = row0 * B0 + col0。
/// @param mapR 余数位置到分块行号的映射表，长度 2040；无可用分块时为 -1。
/// @param mapC 余数位置到分块列号的映射表，长度 2040。
/// @param invPerm 核心帧逆置换表（invPerm[perm[i]] = i）。
/// @param header 32 个核心帧固定头部比特。
/// @param outMismatch 输出头部不匹配比特数，可为 NULL。
/// @param outMargin 输出头部软判决边距总和，可为 NULL。
/// @return 满足头部约束返回 YES，否则返回 NO。
static BOOL QCBlindCropAutoCheckHeader(QCBlindWatermarkGridContextRef context,
                                       int stride,
                                       int base,
                                       const int *mapR,
                                       const int *mapC,
                                       const int *invPerm,
                                       const uint8_t *header,
                                       int *outMismatch,
                                       double *outMargin) {
    int mismatch = 0;
    int known = 0;
    double margin = 0.0;
    for (int j = 0; j < QCBlindCropAutoHeaderBits; j++) {
        int target = invPerm[j] - base;
        target %= QCBlindCropAutoBitCount;
        if (target < 0) {
            target += QCBlindCropAutoBitCount;
        }
        int r = mapR[target];
        double value = NAN;
        if (r >= 0) {
            int c = mapC[target];
            value = QCBlindWatermarkGridContextEvaluateBlock(context, r, c, base + r * stride + c);
        }
        // 小裁剪区域每个余数位置可能没有任何完整可见分块，此时该头部比特视为“未知”，
        // 不计入不匹配；只要已知比特足够多且不匹配/边距满足约束，就交给 RS 解码验证。
        if (!isnan(value)) {
            known++;
            int bit = value > 0.5 ? 1 : 0;
            if (bit != (int)header[j]) {
                mismatch++;
            }
            margin += header[j] ? (value - 0.5) : (0.5 - value);
        }
        // 前 8 bit 仅允许 1 个不匹配，尽早淘汰绝大多数错误候选。
        if (j == 7 && mismatch > 1) {
            if (outMismatch) *outMismatch = mismatch;
            if (outMargin) *outMargin = margin;
            return NO;
        }
        if (mismatch > 2) {
            if (outMismatch) *outMismatch = mismatch;
            if (outMargin) *outMargin = margin;
            return NO;
        }
    }
    if (outMismatch) *outMismatch = mismatch;
    if (outMargin) *outMargin = margin;
    // 至少需要 24 个已知头部比特、已知比特不匹配不超过 2 个，并按已知比例要求足够高的软判决边距。
    if (known < 24 || mismatch > 2) {
        return NO;
    }
    return margin > 1.5 * (double)known / (double)QCBlindCropAutoHeaderBits;
}

/// 在已对齐的填充画布上按重建后的原图分块序号聚合 2040 bit 并尝试核心帧解码。
/// @param context 当前相位的逐块网格上下文。
/// @param stride 候选原图分块列数 B0。
/// @param base 候选原图起始分块序号 K。
/// @param rowStart 完整可见分块起始行。
/// @param rowEnd 完整可见分块结束行（不含）。
/// @param colStart 完整可见分块起始列。
/// @param colEnd 完整可见分块结束列（不含）。
/// @param perm 核心帧置乱排列。
/// @param invPerm 核心帧逆置换表。
/// @return 解码成功返回水印结果；失败返回 nil。
static QCWatermarkResult *QCBlindCropAutoDecodeCandidate(QCBlindWatermarkGridContextRef context,
                                                         int stride,
                                                         int base,
                                                         int rowStart,
                                                         int rowEnd,
                                                         int colStart,
                                                         int colEnd,
                                                         const int *perm,
                                                         const int *invPerm) {
    double sums[QCBlindCropAutoBitCount];
    int counts[QCBlindCropAutoBitCount];
    memset(sums, 0, sizeof(sums));
    memset(counts, 0, sizeof(counts));
    for (int r = rowStart; r < rowEnd; r++) {
        for (int c = colStart; c < colEnd; c++) {
            int blockIndex = base + r * stride + c;
            double value = QCBlindWatermarkGridContextEvaluateBlock(context, r, c, blockIndex);
            if (isnan(value)) {
                continue;
            }
            int q = blockIndex % QCBlindCropAutoBitCount;
            if (q < 0) {
                q += QCBlindCropAutoBitCount;
            }
            sums[q] += value;
            counts[q]++;
        }
    }
    NSMutableArray<NSNumber *> *objects = [NSMutableArray arrayWithCapacity:(NSUInteger)QCBlindCropAutoBitCount];
    for (int j = 0; j < QCBlindCropAutoBitCount; j++) {
        int i = invPerm[j];
        double value = counts[i] > 0 ? sums[i] / (double)counts[i] : 0.5;
        [objects addObject:@(value)];
    }
    return QCWatermarkExtractCoreFromVoteAverages(objects, nil, (NSUInteger)QCBlindCropAutoBitCount, NULL);
}

/// 在指定对齐相位与搜索倍率内枚举原图分块列数、起始块行/列并尝试恢复无原图裁剪水印。
/// @param src 裁剪图 RGBA 像素。
/// @param srcWidth 裁剪图宽度。
/// @param srcHeight 裁剪图高度。
/// @param padX 内容左填充像素 (0..7)。
/// @param padY 内容上填充像素 (0..7)。
/// @param expansion 原图尺寸相对裁剪图的最大搜索倍数。
/// @param options 盲水印块提取选项。
/// @param perm 核心帧置乱排列。
/// @param invPerm 核心帧逆置换表。
/// @param header 核心帧固定头部比特。
/// @param state 共享停止状态，可为 NULL。
/// @return 恢复成功返回水印结果；失败、超时或取消返回 nil。
static QCWatermarkResult *QCBlindCropAutoSearchPhase(const uint8_t *src,
                                                     size_t srcWidth,
                                                     size_t srcHeight,
                                                     int padX,
                                                     int padY,
                                                     double expansion,
                                                     const QCBlindWatermarkOptions *options,
                                                     const int *perm,
                                                     const int *invPerm,
                                                     const uint8_t *header,
                                                     QCBlindCropAutoRunState *state) {
    if (QCBlindCropAutoShouldStop(state)) {
        return nil;
    }
    size_t paddedWidth = ((srcWidth + (size_t)padX + 7) / 8) * 8;
    size_t paddedHeight = ((srcHeight + (size_t)padY + 7) / 8) * 8;
    int blockCols = (int)(paddedWidth / 8);
    int blockRows = (int)(paddedHeight / 8);
    long long totalBlocks = (long long)blockCols * (long long)blockRows;
    if (totalBlocks < (long long)QCBlindCropAutoBitCount + 1 || totalBlocks > 100000) {
        return nil;
    }
    int colStart = (padX == 0) ? 0 : 1;
    int colEnd = (int)(((size_t)padX + srcWidth) / 8);
    int rowStart = (padY == 0) ? 0 : 1;
    int rowEnd = (int)(((size_t)padY + srcHeight) / 8);
    colEnd = MIN(colEnd, blockCols);
    rowEnd = MIN(rowEnd, blockRows);
    if (colEnd - colStart < 4 || rowEnd - rowStart < 4) {
        return nil;
    }
    uint8_t *canvas = (uint8_t *)calloc(paddedHeight, paddedWidth * 4);
    if (!canvas) {
        return nil;
    }
    for (size_t i = 0; i < paddedWidth * paddedHeight; i++) {
        canvas[i * 4 + 3] = 255;
    }
    for (size_t y = 0; y < srcHeight; y++) {
        memcpy(canvas + (((size_t)padY + y) * paddedWidth + (size_t)padX) * 4,
               src + y * srcWidth * 4,
               srcWidth * 4);
    }
    CGImageRef paddedImage = QCBlindRecoveryCreateImageFromPixels(canvas, paddedWidth, paddedHeight);
    free(canvas);
    if (!paddedImage) {
        return nil;
    }
    QCBlindWatermarkGridContextRef context = QCBlindWatermarkGridContextCreate(paddedImage, options, NULL);
    CGImageRelease(paddedImage);
    if (!context) {
        return nil;
    }
    int canvasBlockCols = QCBlindWatermarkGridContextBlockCols(context);
    if (canvasBlockCols != blockCols) {
        QCBlindWatermarkGridContextFree(context);
        return nil;
    }
    int minB0 = (int)(((srcWidth + (size_t)(srcWidth & 1)) / 8));
    if (minB0 < 1) {
        minB0 = 1;
    }
    int maxB0 = (int)ceil((double)srcWidth * expansion / 8.0);
    int maxOrigRows = (int)ceil((double)srcHeight * expansion / 8.0);
    if (maxB0 < minB0) {
        maxB0 = minB0;
    }
    int *mapR = (int *)malloc(sizeof(int) * QCBlindCropAutoBitCount);
    int *mapC = (int *)malloc(sizeof(int) * QCBlindCropAutoBitCount);
    if (!mapR || !mapC) {
        free(mapR);
        free(mapC);
        QCBlindWatermarkGridContextFree(context);
        return nil;
    }
    QCWatermarkResult *found = nil;
    for (int stride = minB0; stride <= maxB0 && !found; stride++) {
        if (QCBlindCropAutoShouldStop(state)) {
            break;
        }
        for (int i = 0; i < QCBlindCropAutoBitCount; i++) {
            mapR[i] = -1;
            mapC[i] = -1;
        }
        for (int r = rowStart; r < rowEnd; r++) {
            for (int c = colStart; c < colEnd; c++) {
                if (!QCBlindWatermarkGridContextBlockIsValid(context, r, c)) {
                    continue;
                }
                int q0 = (r * stride + c) % QCBlindCropAutoBitCount;
                if (q0 < 0) {
                    q0 += QCBlindCropAutoBitCount;
                }
                // 每个余数位置只需保留首个有效分块用于 32 bit 头部快速筛选。
                if (mapR[q0] < 0) {
                    mapR[q0] = r;
                    mapC[q0] = c;
                }
            }
        }
        // 原图分块列数 B0 对应的原图宽度为 8*B0 或 8*B0+1（奇数宽度取整）。
        int col0Max = (8 * stride + 1 - padX - (int)srcWidth) / 8;
        if (col0Max < 0) {
            continue;
        }
        if (col0Max > stride) {
            col0Max = stride;
        }
        int row0Max = (8 * maxOrigRows + 1 - padY - (int)srcHeight) / 8;
        if (row0Max < 0) {
            continue;
        }
        if (row0Max > maxOrigRows) {
            row0Max = maxOrigRows;
        }
        for (int row0 = 0; row0 <= row0Max && !found; row0++) {
            if (QCBlindCropAutoShouldStop(state)) {
                break;
            }
            for (int col0 = 0; col0 <= col0Max && !found; col0++) {
                int base = row0 * stride + col0;
                int mismatch = 0;
                double margin = 0.0;
                if (!QCBlindCropAutoCheckHeader(context, stride, base, mapR, mapC,
                                                 invPerm, header, &mismatch, &margin)) {
                    continue;
                }
                found = QCBlindCropAutoDecodeCandidate(context, stride, base,
                                                       rowStart, rowEnd, colStart, colEnd,
                                                       perm, invPerm);
            }
        }
    }
    free(mapR);
    free(mapC);
    QCBlindWatermarkGridContextFree(context);
    return found;
}

/// 计算无原图裁剪搜索的并发工作线程数。
/// 小图（常见裁剪图）单相位内存占用较低，可按 CPU 核数提升并发度；
/// 中图保持最多 4 路，大图进一步降低，避免 64 相位画布与网格上下文并发占用过多内存。
/// @param pixels 输入图像像素总数。
/// @return 返回至少为 1 的并发工作线程数。
static size_t QCBlindCropAutoWorkerCount(size_t pixels) {
    NSInteger cores = NSProcessInfo.processInfo.activeProcessorCount;
    size_t workers = cores > 1 ? (size_t)MIN((NSInteger)8, cores - 1) : (size_t)1;
    if (pixels > (size_t)1000000) {
        workers = MIN(workers, (size_t)(cores > 1 ? MIN((NSInteger)4, cores - 1) : 1));
    }
    if (pixels > (size_t)8000000) {
        workers = MIN(workers, (size_t)2);
    }
    if (pixels > (size_t)32000000) {
        workers = 1;
    }
    return workers;
}

/// 在指定搜索倍率下并行枚举 64 种 8×8 分块相位，任一相位命中后取消其余相位。
/// @param src 裁剪图 RGBA 像素。
/// @param srcWidth 裁剪图宽度。
/// @param srcHeight 裁剪图高度。
/// @param expansion 原图尺寸相对裁剪图的最大搜索倍数。
/// @param options 盲水印块提取选项。
/// @param perm 核心帧置乱排列。
/// @param invPerm 核心帧逆置换表。
/// @param header 核心帧固定头部比特。
/// @param state 共享停止状态。
/// @return 恢复成功返回水印结果；失败、超时或取消返回 nil。
static QCWatermarkResult *QCBlindCropAutoSearchExpansion(const uint8_t *src,
                                                         size_t srcWidth,
                                                         size_t srcHeight,
                                                         double expansion,
                                                         const QCBlindWatermarkOptions *options,
                                                         const int *perm,
                                                         const int *invPerm,
                                                         const uint8_t *header,
                                                         QCBlindCropAutoRunState *state) {
    if (QCBlindCropAutoShouldStop(state)) {
        return nil;
    }
    size_t workers = QCBlindCropAutoWorkerCount(srcWidth * srcHeight);
    if (workers <= 1) {
        for (int idx = 0; idx < 64; idx++) {
            if (QCBlindCropAutoShouldStop(state)) {
                break;
            }
            int padY = idx / 8;
            int padX = idx % 8;
            QCWatermarkResult *result = QCBlindCropAutoSearchPhase(src, srcWidth, srcHeight,
                                                                    padX, padY, expansion,
                                                                    options, perm, invPerm,
                                                                    header, state);
            if (result) {
                return result;
            }
        }
        return nil;
    }
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    dispatch_group_t group = dispatch_group_create();
    dispatch_semaphore_t semaphore = dispatch_semaphore_create((long)workers);
    NSLock *resultLock = [[NSLock alloc] init];
    __block QCWatermarkResult *foundResult = nil;
    for (int idx = 0; idx < 64; idx++) {
        if (QCBlindCropAutoShouldStop(state)) {
            break;
        }
        dispatch_semaphore_wait(semaphore, DISPATCH_TIME_FOREVER);
        if (QCBlindCropAutoShouldStop(state)) {
            dispatch_semaphore_signal(semaphore);
            break;
        }
        int padY = idx / 8;
        int padX = idx % 8;
        dispatch_group_async(group, queue, ^{
            if (!QCBlindCropAutoShouldStop(state)) {
                QCWatermarkResult *result = QCBlindCropAutoSearchPhase(src, srcWidth, srcHeight,
                                                                        padX, padY, expansion,
                                                                        options, perm, invPerm,
                                                                        header, state);
                if (result) {
                    [resultLock lock];
                    if (!foundResult) {
                        foundResult = result;
                        atomic_store_explicit(&state->cancel, true, memory_order_relaxed);
                    }
                    [resultLock unlock];
                }
            }
            dispatch_semaphore_signal(semaphore);
        });
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    return foundResult;
}

/// 在指定搜索倍率下同时枚举 0°/90°/180°/270° 四种无损旋转方向及各自 64 种分块相位。
/// 任务按「相位优先、方向轮转」交错提交，共享统一并发预算；任一方向相位命中后原子取消其余任务。
/// 该函数支持“裁剪后叠加 90° 倍数整图旋转”的场景（旋转后宽高互换、不重采样），
/// 自动把观察图旋转回正并在原方向网格上重建核心重复帧。
/// @param src 裁剪图 RGBA 像素。
/// @param srcWidth 裁剪图宽度。
/// @param srcHeight 裁剪图高度。
/// @param expansion 原图尺寸相对裁剪图的最大搜索倍数。
/// @param options 盲水印块提取选项。
/// @param perm 核心帧置乱排列。
/// @param invPerm 核心帧逆置换表。
/// @param header 核心帧固定头部比特。
/// @param state 共享停止状态。
/// @return 恢复成功返回水印结果；失败、超时或取消返回 nil。
static QCWatermarkResult *QCBlindCropAutoSearchExpansionAllTurns(const uint8_t *src,
                                                                 size_t srcWidth,
                                                                 size_t srcHeight,
                                                                 double expansion,
                                                                 const QCBlindWatermarkOptions *options,
                                                                 const int *perm,
                                                                 const int *invPerm,
                                                                 const uint8_t *header,
                                                                 QCBlindCropAutoRunState *state) {
    if (QCBlindCropAutoShouldStop(state)) {
        return nil;
    }
    uint8_t *buffers[4] = { NULL, NULL, NULL, NULL };
    size_t widths[4] = { srcWidth, 0, 0, 0 };
    size_t heights[4] = { srcHeight, 0, 0, 0 };
    buffers[0] = (uint8_t *)src;
    for (int turn = 1; turn < 4; turn++) {
        buffers[turn] = QCBlindRecoveryRotate90Pixels(src, srcWidth, srcHeight, turn,
                                                       &widths[turn], &heights[turn]);
        if (!buffers[turn]) {
            for (int t = 1; t < turn; t++) {
                free(buffers[t]);
            }
            return nil;
        }
    }
    size_t workers = QCBlindCropAutoWorkerCount(srcWidth * srcHeight);
    QCWatermarkResult *foundResult = nil;
    if (workers <= 1) {
        for (int idx = 0; idx < 64 && !foundResult; idx++) {
            if (QCBlindCropAutoShouldStop(state)) {
                break;
            }
            int padY = idx / 8;
            int padX = idx % 8;
            for (int turn = 0; turn < 4 && !foundResult; turn++) {
                if (QCBlindCropAutoShouldStop(state)) {
                    break;
                }
                foundResult = QCBlindCropAutoSearchPhase(buffers[turn], widths[turn], heights[turn],
                                                         padX, padY, expansion,
                                                         options, perm, invPerm, header, state);
            }
        }
    } else {
        dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
        dispatch_group_t group = dispatch_group_create();
        dispatch_semaphore_t semaphore = dispatch_semaphore_create((long)workers);
        NSLock *resultLock = [[NSLock alloc] init];
        __block QCWatermarkResult *sharedResult = nil;
        for (int idx = 0; idx < 64; idx++) {
            if (QCBlindCropAutoShouldStop(state)) {
                break;
            }
            int padY = idx / 8;
            int padX = idx % 8;
            for (int turn = 0; turn < 4; turn++) {
                dispatch_semaphore_wait(semaphore, DISPATCH_TIME_FOREVER);
                if (QCBlindCropAutoShouldStop(state)) {
                    dispatch_semaphore_signal(semaphore);
                    break;
                }
                const uint8_t *turnPixels = buffers[turn];
                size_t turnWidth = widths[turn];
                size_t turnHeight = heights[turn];
                dispatch_group_async(group, queue, ^{
                    if (!QCBlindCropAutoShouldStop(state)) {
                        QCWatermarkResult *result = QCBlindCropAutoSearchPhase(turnPixels,
                                                                                turnWidth, turnHeight,
                                                                                padX, padY, expansion,
                                                                                options, perm, invPerm,
                                                                                header, state);
                        if (result) {
                            [resultLock lock];
                            if (!sharedResult) {
                                sharedResult = result;
                                atomic_store_explicit(&state->cancel, true, memory_order_relaxed);
                            }
                            [resultLock unlock];
                        }
                    }
                    dispatch_semaphore_signal(semaphore);
                });
            }
            if (QCBlindCropAutoShouldStop(state)) {
                break;
            }
        }
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        foundResult = sharedResult;
    }
    for (int turn = 1; turn < 4; turn++) {
        free(buffers[turn]);
    }
    return foundResult;
}

/// 无原图时按 64 相位搜索裁剪位置并提取水印，带超时保护。
/// @param image 待提取的裁剪后图像。
/// @param timeoutSeconds 超时秒数；0 表示不限制。
/// @param error 接收失败原因（可为 NULL）。
/// @return 返回提取结果；失败或超时时返回 nil 并设置 error。
QCWatermarkResult *QCBlindWatermarkExtractCropAutoWithTimeout(CGImageRef image,
                                                                NSTimeInterval timeoutSeconds,
                                                                NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNilImage,
                                              @"无原图裁剪恢复失败：输入图像为空。");
        }
        return nil;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (width == 0 || height == 0) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"无原图裁剪恢复失败：图像尺寸非法。");
        }
        return nil;
    }
    double deadline = timeoutSeconds > 0.0 ? CFAbsoluteTimeGetCurrent() + timeoutSeconds : 0.0;
    QCBlindCropAutoRunState state;
    atomic_init(&state.cancel, false);
    atomic_init(&state.timedOut, false);
    state.deadline = deadline;
    // 已超过截止时间（例如极小超时）时不再启动后续恢复步骤。
    if (QCBlindCropAutoShouldStop(&state)) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorTimeout,
                                              @"无原图裁剪恢复失败：超过指定超时时间。");
        }
        return nil;
    }
    // 1. 原图直接提取（已对齐、未裁剪或仅 JPEG/轻度缩放）。
    QCWatermarkResult *direct = QCWatermarkExtract(image, NULL);
    if (direct) {
        return direct;
    }
    if (QCBlindCropAutoShouldStop(&state)) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorTimeout,
                                              @"无原图裁剪恢复失败：超过指定超时时间。");
        }
        return nil;
    }
    // 2. 白边/黑边截屏留白或透视边框：无需原图即可自动检测内容边界。
    NSError *autoError = nil;
    CGImageRef borderRecovered = QCBlindWatermarkRecoverPerspectiveAuto(image,
                                                                         CGSizeMake((CGFloat)width, (CGFloat)height),
                                                                         NULL,
                                                                         &autoError);
    if (borderRecovered) {
        QCWatermarkResult *borderResult = QCWatermarkExtract(borderRecovered, NULL);
        CGImageRelease(borderRecovered);
        if (borderResult) {
            return borderResult;
        }
    }
    if (QCBlindCropAutoShouldStop(&state)) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorTimeout,
                                              @"无原图裁剪恢复失败：超过指定超时时间。");
        }
        return nil;
    }
    // 3. 无边框纯裁剪（未缩放）核心重复帧恢复：
    //    裁剪会改变原图分块序号 (row0 + r) * B0 + (col0 + c)，从而同时影响每块系数置换与比特下标；
    //    这里枚举 64 种 8×8 分块相位，并用核心帧固定 32 bit 头部快速筛选 (B0, row0, col0) 候选，
    //    命中候选后再聚合 2040 bit 软投票做 RS 解码。分阶段扩大原图尺寸搜索倍率。
    size_t srcWidth = 0;
    size_t srcHeight = 0;
    uint8_t *src = QCBlindRecoveryCopyRGBA(image, &srcWidth, &srcHeight, error);
    if (!src) {
        return nil;
    }
    QCBlindWatermarkOptions options = QCBlindWatermarkOptionsDefault();
    options.d1 = QCWatermarkCoreBlindStrengthInternal * 1.5;
    options.d2 = QCWatermarkCoreBlindStrengthInternal * (5.0 / 6.0);
    options.lumaOnly = YES;
    options.adaptiveStrength = NO;
    int perm[QCBlindCropAutoBitCount];
    int invPerm[QCBlindCropAutoBitCount];
    uint8_t header[QCBlindCropAutoHeaderBits];
    QCBlindWatermarkBuildPermutationInternal(1u, perm, QCBlindCropAutoBitCount);
    for (int i = 0; i < QCBlindCropAutoBitCount; i++) {
        invPerm[perm[i]] = i;
    }
    QCWatermarkGetCoreHeaderBitsInternal(header);
    QCWatermarkResult *found = nil;
    const double expansions[] = { 1.5, 2.0 };
    for (size_t stage = 0; stage < sizeof(expansions) / sizeof(expansions[0]) && !found; stage++) {
        found = QCBlindCropAutoSearchExpansion(src, srcWidth, srcHeight,
                                               expansions[stage], &options,
                                               perm, invPerm, header, &state);
        if (found || QCBlindCropAutoShouldStop(&state)) {
            break;
        }
    }
    free(src);
    if (found) {
        return found;
    }
    if (atomic_load_explicit(&state.timedOut, memory_order_relaxed)) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorTimeout,
                                              @"无原图裁剪恢复失败：超过指定超时时间。");
        }
        return nil;
    }
    if (error) {
        *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNotMatched,
                                          @"无原图裁剪恢复失败：未检测到核心重复帧水印（当前自动搜索支持纯裁剪且原图宽高不超过裁剪图 2 倍；若裁剪后又缩放、原图更大或使用旧帧格式，请提供原图调用 EstimateCropParameters / RecoverCrop）。");
    }
    return nil;
}

/// 无原图时同时搜索裁剪位置与旋转角度并提取水印，带超时保护。
/// @param image 待提取的图像。
/// @param timeoutSeconds 超时秒数；0 表示不限制。
/// @param error 接收失败原因（可为 NULL）。
/// @return 返回提取结果；失败或超时时返回 nil 并设置 error。
QCWatermarkResult *QCBlindWatermarkExtractCropAutoRotationAwareWithTimeout(CGImageRef image,
                                                                               NSTimeInterval timeoutSeconds,
                                                                               NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNilImage,
                                              @"无原图旋转裁剪恢复失败：输入图像为空。");
        }
        return nil;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (width == 0 || height == 0) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"无原图旋转裁剪恢复失败：图像尺寸非法。");
        }
        return nil;
    }
    double deadline = timeoutSeconds > 0.0 ? CFAbsoluteTimeGetCurrent() + timeoutSeconds : 0.0;
    QCBlindCropAutoRunState state;
    atomic_init(&state.cancel, false);
    atomic_init(&state.timedOut, false);
    state.deadline = deadline;
    if (QCBlindCropAutoShouldStop(&state)) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorTimeout,
                                              @"无原图旋转裁剪恢复失败：超过指定超时时间。");
        }
        return nil;
    }
    // 1. 原图直接提取（已对齐、未裁剪或仅 JPEG/轻度缩放）。
    QCWatermarkResult *direct = QCWatermarkExtract(image, NULL);
    if (direct) {
        return direct;
    }
    if (QCBlindCropAutoShouldStop(&state)) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorTimeout,
                                              @"无原图旋转裁剪恢复失败：超过指定超时时间。");
        }
        return nil;
    }
    // 2. 白色/黑色留白或透视边框：无需原图即可自动检测内容边界。
    NSError *autoError = nil;
    CGImageRef borderRecovered = QCBlindWatermarkRecoverPerspectiveAuto(image,
                                                                         CGSizeMake((CGFloat)width, (CGFloat)height),
                                                                         NULL,
                                                                         &autoError);
    if (borderRecovered) {
        QCWatermarkResult *borderResult = QCWatermarkExtract(borderRecovered, NULL);
        CGImageRelease(borderRecovered);
        if (borderResult) {
            return borderResult;
        }
    }
    if (QCBlindCropAutoShouldStop(&state)) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorTimeout,
                                              @"无原图旋转裁剪恢复失败：超过指定超时时间。");
        }
        return nil;
    }
    // 3. 无边框纯裁剪 × 0°/90°/180°/270° 无损整图旋转：
    //    同时枚举四种旋转方向与各自 64 种 8×8 分块相位，按 1.5×、2.0× 两阶段扩大原图尺寸搜索范围。
    size_t srcWidth = 0;
    size_t srcHeight = 0;
    uint8_t *src = QCBlindRecoveryCopyRGBA(image, &srcWidth, &srcHeight, error);
    if (!src) {
        return nil;
    }
    QCBlindWatermarkOptions options = QCBlindWatermarkOptionsDefault();
    options.d1 = QCWatermarkCoreBlindStrengthInternal * 1.5;
    options.d2 = QCWatermarkCoreBlindStrengthInternal * (5.0 / 6.0);
    options.lumaOnly = YES;
    options.adaptiveStrength = NO;
    int perm[QCBlindCropAutoBitCount];
    int invPerm[QCBlindCropAutoBitCount];
    uint8_t header[QCBlindCropAutoHeaderBits];
    QCBlindWatermarkBuildPermutationInternal(1u, perm, QCBlindCropAutoBitCount);
    for (int i = 0; i < QCBlindCropAutoBitCount; i++) {
        invPerm[perm[i]] = i;
    }
    QCWatermarkGetCoreHeaderBitsInternal(header);
    QCWatermarkResult *found = nil;
    const double expansions[] = { 1.5, 2.0 };
    for (size_t stage = 0; stage < sizeof(expansions) / sizeof(expansions[0]) && !found; stage++) {
        found = QCBlindCropAutoSearchExpansionAllTurns(src, srcWidth, srcHeight,
                                                        expansions[stage], &options,
                                                        perm, invPerm, header, &state);
        if (found || QCBlindCropAutoShouldStop(&state)) {
            break;
        }
    }
    free(src);
    if (found) {
        return found;
    }
    if (atomic_load_explicit(&state.timedOut, memory_order_relaxed)) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorTimeout,
                                              @"无原图旋转裁剪恢复失败：超过指定超时时间。");
        }
        return nil;
    }
    if (error) {
        *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNotMatched,
                                          @"无原图旋转裁剪恢复失败：未检测到核心重复帧水印（当前自动搜索支持纯裁剪且原图宽高不超过裁剪图 2 倍，并可容忍 90°/180°/270° 无损整图旋转；若裁剪后又缩放、原图更大或使用旧帧格式，请提供原图调用 EstimateCropParameters / RecoverCrop）。");
    }
    return nil;
}

/// 无原图时同时搜索裁剪位置与旋转角度并提取水印（不限制超时）。
/// @param image 待提取的图像。
/// @param error 接收失败原因（可为 NULL）。
/// @return 返回提取结果；失败时返回 nil 并设置 error。
QCWatermarkResult *QCBlindWatermarkExtractCropAutoRotationAware(CGImageRef image, NSError **error) {
    return QCBlindWatermarkExtractCropAutoRotationAwareWithTimeout(image, 0.0, error);
}

/// 无原图时搜索裁剪位置并提取水印（不限制超时）。
/// @param image 待提取的裁剪后图像。
/// @param error 接收失败原因（可为 NULL）。
/// @return 返回提取结果；失败时返回 nil 并设置 error。
QCWatermarkResult *QCBlindWatermarkExtractCropAuto(CGImageRef image, NSError **error) {
    return QCBlindWatermarkExtractCropAutoWithTimeout(image, 0.0, error);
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
#pragma mark - 缩放 + 旋转联合搜索（无原图）

enum {
    kQCBlindGeoLegacyFrameBits = 256,   ///< 固定兼容帧比特数。
    kQCBlindGeoFrameBits = 512,         ///< 固定扩展帧比特数。
    kQCBlindGeoSweepStep = 3,           ///< 原宽度容差 -1..+2 像素，步长 3 保证至少一个候选落在容差内。
    kQCBlindGeoCommonWidthCount = 25,   ///< 常见原图宽度候选个数。
    kQCBlindGeoRatioCount = 13,         ///< 常见缩放比候选个数。
    kQCBlindGeoVerifyLimit = 6,         ///< 每个方向进入全图验证的候选宽度上限（升序取最小的几个）。
};
static const double kQCBlindGeoMinScore = 0.30;         ///< 横带 t 统计量低于此值视为噪声。
static const double kQCBlindGeoEarlyExitScore = 0.55;   ///< 某方向最高分达到该值即进入全图验证。
static const double kQCBlindGeoVerifyFloor = 0.40;     ///< 进入全图验证的最低横带得分（防止纯噪声候选占用验证时间）。
static const double kQCBlindGeoMaxPixels = 64000000.0;  ///< 还原候选允许的最大像素数。
static const int kQCBlindGeoCommonWidths[kQCBlindGeoCommonWidthCount] = {
    4032, 4000, 3840, 3264, 3024, 3000, 2560, 2448, 2160, 2048, 1920, 1600, 1440,
    1280, 1242, 1200, 1125, 1080, 1024, 960, 768, 750, 720, 640, 480};
static const double kQCBlindGeoRatios[kQCBlindGeoRatioCount] = {
    4.0 / 3.0, 3.0 / 2.0, 2.0, 5.0 / 4.0, 5.0 / 2.0, 3.0, 4.0,
    3.0 / 4.0, 2.0 / 3.0, 1.0 / 2.0, 2.0 / 5.0, 1.0 / 3.0, 1.0 / 4.0};

/// 对一帧的投票累计计算 t 统计量：mean(|sums - 0.5·counts| / sqrt(counts))。
/// 只统计有投票的比特；噪声下该值约为 0.8×单块标准差、与块数无关，对齐后随票数增大。
/// @param sums 投票总和数组。
/// @param counts 投票计数数组。
/// @param bits 比特数。
/// @return t 统计量；没有任何投票时返回 0。
static double QCBlindRecoveryGeoTScore(const double *sums, const uint32_t *counts, int bits) {
    double total = 0.0;
    int used = 0;
    for (int i = 0; i < bits; i++) {
        if (counts[i] == 0) {
            continue;
        }
        total += fabs(sums[i] - 0.5 * (double)counts[i]) / sqrt((double)counts[i]);
        used++;
    }
    return used ? total / (double)used : 0.0;
}

/// 对还原候选图的中心横带（块行 3H/8..H/2，对残余旋转误差最不敏感）累计 256/512 固定帧投票并打分。
/// 注意：把候选图放大整数倍也会得到高分（评分网格仍切到水印图案的一部分），
/// 因此高分候选中**最小的宽度**才是真实原图宽度，调用方须按宽度升序验证。
/// @param candidate 还原候选图。
/// @param outScore 接收 t 统计量。
/// @param error 读取像素失败时写入错误对象，可为 NULL。
/// @return 成功返回 YES；失败返回 NO。
static BOOL QCBlindRecoveryGeoScore(CGImageRef candidate, double *outScore, NSError **error) {
    size_t height = CGImageGetHeight(candidate);
    size_t firstRow = (3 * height / 8) / 8;
    size_t lastRow = MAX(firstRow + 1, height / 16);
    QCBlindWatermarkOptions opts = QCBlindWatermarkOptionsDefault();
    double sums256[kQCBlindGeoLegacyFrameBits];
    uint32_t counts256[kQCBlindGeoLegacyFrameBits];
    double sums512[kQCBlindGeoFrameBits];
    uint32_t counts512[kQCBlindGeoFrameBits];
    if (!QCBlindAccumulateVotesInBlockRows(candidate, &opts, firstRow, lastRow,
                                           sums256, counts256, sums512, counts512, error)) {
        return NO;
    }
    double score = QCBlindRecoveryGeoTScore(sums256, counts256, kQCBlindGeoLegacyFrameBits);
    double score512 = QCBlindRecoveryGeoTScore(sums512, counts512, kQCBlindGeoFrameBits);
    *outScore = MAX(score, score512);
    return YES;
}

/// 对 9 个数排序取中位数。
static double QCBlindRecoveryMedian9(double *values) {
    for (int i = 1; i < 9; i++) {
        double key = values[i];
        int j = i - 1;
        while (j >= 0 && values[j] > key) {
            values[j + 1] = values[j];
            j--;
        }
        values[j + 1] = key;
    }
    return values[4];
}

/// 两轮最小二乘拟合直线斜率，剔除残差大于 2 像素的离群点。
/// @param xs 自变量。
/// @param ys 因变量。
/// @param count 点数。
/// @param outSlope 接收斜率。
/// @return 可用点数不少于 16 返回 YES；否则返回 NO。
static BOOL QCBlindRecoveryFitSlope(const double *xs, const double *ys, size_t count, double *outSlope) {
    if (count < 16) {
        return NO;
    }
    double *rx = (double *)malloc(count * sizeof(double));
    double *ry = (double *)malloc(count * sizeof(double));
    if (!rx || !ry) {
        free(rx);
        free(ry);
        return NO;
    }
    size_t n = count;
    memcpy(rx, xs, n * sizeof(double));
    memcpy(ry, ys, n * sizeof(double));
    double slope = 0.0;
    for (int pass = 0; pass < 2; pass++) {
        double sx = 0, sy = 0, sxx = 0, sxy = 0;
        for (size_t i = 0; i < n; i++) {
            sx += rx[i];
            sy += ry[i];
            sxx += rx[i] * rx[i];
            sxy += rx[i] * ry[i];
        }
        double denom = (double)n * sxx - sx * sx;
        if (fabs(denom) < 1e-12) {
            free(rx);
            free(ry);
            return NO;
        }
        slope = ((double)n * sxy - sx * sy) / denom;
        double intercept = (sy - slope * sx) / (double)n;
        size_t kept = 0;
        for (size_t i = 0; i < n; i++) {
            if (fabs(ry[i] - (slope * rx[i] + intercept)) <= 2.0) {
                rx[kept] = rx[i];
                ry[kept] = ry[i];
                kept++;
            }
        }
        if (kept < 16 || kept == n) {
            break;
        }
        n = kept;
    }
    free(rx);
    free(ry);
    *outSlope = slope;
    return YES;
}

/// 从旋转留下的纯色填充角估算旋转角度（逆时针，度，与 PIL rotate 一致）。
/// 背景色取四个极角 3×3 的中位数（小角度旋转时填充三角只有几像素，不能用大块角落判定）；
/// 对上/下/左/右四条内容边界分别拟合直线，至少三条可用且角度相互一致才采纳。
/// @param rgba RGBA8 像素。
/// @param width 宽度。
/// @param height 高度。
/// @return 逆时针旋转角度（度）；无填充角或边界不一致时返回 NAN。
static double QCBlindRecoveryEstimateRotationFromBorder(const uint8_t *rgba, size_t width, size_t height) {
    if (!rgba || height < 96 || width < 96) {
        return NAN;
    }
    // calloc 而非 malloc：gray 由下方循环全覆盖写入（前置检查保证 width/height >= 96，
    // corner 采样不会越界），但分析器无法跨前置检查与循环追踪该不变量（报 garbage），
    // 清零后退化为确定值。
    double *gray = (double *)calloc(width * height, sizeof(double));
    uint8_t *mask = (uint8_t *)calloc(width * height, 1);
    if (!gray || !mask) {
        free(gray);
        free(mask);
        return NAN;
    }
    for (size_t i = 0; i < width * height; i++) {
        const uint8_t *p = rgba + i * 4;
        gray[i] = 0.299 * p[0] + 0.587 * p[1] + 0.114 * p[2];
    }
    const size_t cornerX[4] = {0, width - 3, 0, width - 3};
    const size_t cornerY[4] = {0, 0, height - 3, height - 3};
    double corners[4];
    for (int c = 0; c < 4; c++) {
        // patch 9 元素由下方双重循环全覆盖，防御性清零仅为消除分析器
        // 无法证明循环覆盖时的未初始化误报。
        double patch[9] = {0};
        for (int dy = 0; dy < 3; dy++) {
            for (int dx = 0; dx < 3; dx++) {
                patch[dy * 3 + dx] = gray[(cornerY[c] + dy) * width + cornerX[c] + dx];
            }
        }
        corners[c] = QCBlindRecoveryMedian9(patch);
    }
    double bg = (corners[0] + corners[1] + corners[2] + corners[3]) / 4.0;
    double minCorner = corners[0], maxCorner = corners[0];
    for (int c = 1; c < 4; c++) {
        minCorner = MIN(minCorner, corners[c]);
        maxCorner = MAX(maxCorner, corners[c]);
    }
    double result = NAN;
    if ((bg >= 235.0 || bg <= 20.0) && maxCorner - minCorner <= 6.0) {
        for (size_t i = 0; i < width * height; i++) {
            mask[i] = (fabs(gray[i] - bg) > 18.0) ? 1 : 0;
        }
        size_t colCount = 3 * width / 4 - width / 4;
        size_t rowCount = 3 * height / 4 - height / 4;
        double *xs = (double *)malloc(colCount * sizeof(double));
        double *ysTop = (double *)malloc(colCount * sizeof(double));
        double *ysBottom = (double *)malloc(colCount * sizeof(double));
        double *xr = (double *)malloc(rowCount * sizeof(double));
        double *xsLeft = (double *)malloc(rowCount * sizeof(double));
        double *xsRight = (double *)malloc(rowCount * sizeof(double));
        double *fitX = (double *)malloc(MAX(colCount, rowCount) * sizeof(double));
        double *fitY = (double *)malloc(MAX(colCount, rowCount) * sizeof(double));
        if (xs && ysTop && ysBottom && xr && xsLeft && xsRight && fitX && fitY) {
            for (size_t i = 0; i < colCount; i++) {
                size_t x = width / 4 + i;
                xs[i] = (double)x;
                size_t top = 0, bottom = 0;
                BOOL any = NO;
                for (size_t y = 0; y < height; y++) {
                    if (mask[y * width + x]) { top = y; any = YES; break; }
                }
                for (size_t y = height; y > 0; y--) {
                    if (mask[(y - 1) * width + x]) { bottom = y - 1; break; }
                }
                // 触及画布边界的列没有边界信息，记为 -1 由拟合剔除。
                ysTop[i] = any ? ((top > 0 && top < height - 1) ? (double)top : -1.0) : -1.0;
                ysBottom[i] = any ? ((bottom > 0 && bottom < height - 1) ? (double)bottom : -1.0) : -1.0;
            }
            for (size_t i = 0; i < rowCount; i++) {
                size_t y = height / 4 + i;
                xr[i] = (double)y;
                size_t left = 0, right = 0;
                BOOL any = NO;
                for (size_t x = 0; x < width; x++) {
                    if (mask[y * width + x]) { left = x; any = YES; break; }
                }
                for (size_t x = width; x > 0; x--) {
                    if (mask[y * width + x - 1]) { right = x - 1; break; }
                }
                xsLeft[i] = any ? ((left > 0 && left < width - 1) ? (double)left : -1.0) : -1.0;
                xsRight[i] = any ? ((right > 0 && right < width - 1) ? (double)right : -1.0) : -1.0;
            }
            double angles[4];
            int angleCount = 0;
            // 上/下边界 y 随 x 的斜率为 -tan(θ)；左/右边界 x 随 y 的斜率为 +tan(θ)。
            const double *linePositions[4] = {ysTop, ysBottom, xsLeft, xsRight};
            const double *lineCoords[4] = {xs, xs, xr, xr};
            const size_t lineCounts[4] = {colCount, colCount, rowCount, rowCount};
            const double lineSigns[4] = {-1.0, -1.0, 1.0, 1.0};
            for (int line = 0; line < 4; line++) {
                size_t n = 0;
                for (size_t i = 0; i < lineCounts[line]; i++) {
                    if (linePositions[line][i] >= 0.0) {
                        fitX[n] = lineCoords[line][i];
                        fitY[n] = linePositions[line][i];
                        n++;
                    }
                }
                double slope = 0.0;
                if (QCBlindRecoveryFitSlope(fitX, fitY, n, &slope)) {
                    angles[angleCount++] = lineSigns[line] * atan(slope) * 180.0 / M_PI;
                }
            }
            if (angleCount >= 3) {
                double minAngle = angles[0], maxAngle = angles[0], sum = 0.0;
                for (int i = 0; i < angleCount; i++) {
                    minAngle = MIN(minAngle, angles[i]);
                    maxAngle = MAX(maxAngle, angles[i]);
                    sum += angles[i];
                }
                double angle = sum / angleCount;
                if (maxAngle - minAngle <= 0.3 && fabs(angle) >= 0.15 && fabs(angle) <= 20.0) {
                    result = angle;
                }
            }
        }
        free(xs); free(ysTop); free(ysBottom); free(xr); free(xsLeft); free(xsRight); free(fitX); free(fitY);
    }
    free(gray);
    free(mask);
    return result;
}

/// 按 (90° 次数, 旋转角, 还原尺寸) 生成候选图：先整像素旋转，再撤销小角度旋转，最后左上角锚定双线性缩放。
/// 搜索与最终还原都走这一条路径，保证解码时像素映射与打分时完全一致。
/// @param src 源 RGBA 像素。
/// @param srcWidth 源宽度。
/// @param srcHeight 源高度。
/// @param rotation 需要撤销的逆时针旋转角度（度）。
/// @param turns 顺时针 90° 次数（0..3）。
/// @param width 还原宽度。
/// @param height 还原高度。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 返回候选图（调用方 CGImageRelease）；失败返回 NULL。
/// 签名标注 CF_RETURNS_RETAINED：static 函数名不含 Create，但内部按 Create 契约
/// 返回新 CGImageRef（+1 所有权），声明契约可让静态分析器正确跟踪调用方释放。
static CGImageRef QCBlindRecoveryGeoCandidate(const uint8_t *src, size_t srcWidth, size_t srcHeight,
                                              double rotation, int turns, size_t width, size_t height,
                                              NSError **error) CF_RETURNS_RETAINED {
    const uint8_t *base = src;
    size_t baseWidth = srcWidth, baseHeight = srcHeight;
    uint8_t *owned = NULL;
    if (turns) {
        size_t turnedWidth = 0, turnedHeight = 0;
        owned = QCBlindRecoveryRotate90Pixels(src, srcWidth, srcHeight, turns, &turnedWidth, &turnedHeight);
        if (!owned) {
            if (error) {
                *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead, @"缩放旋转恢复失败：整像素旋转分配内存失败。");
            }
            return NULL;
        }
        base = owned;
        baseWidth = turnedWidth;
        baseHeight = turnedHeight;
    }
    if (rotation != 0.0) {
        uint8_t *unrotated = QCBlindRecoveryRenderRotationCanvas(base, baseWidth, baseHeight, rotation, baseWidth, baseHeight);
        free(owned);
        owned = unrotated;
        if (!owned) {
            if (error) {
                *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead, @"缩放旋转恢复失败：撤销旋转分配内存失败。");
            }
            return NULL;
        }
        base = owned;
    }
    uint8_t *resized = (uint8_t *)calloc(height, width * 4);
    if (!resized) {
        free(owned);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead, @"缩放旋转恢复失败：缩放分配内存失败。");
        }
        return NULL;
    }
    QCBlindRecoveryResizeRGBA(base, baseWidth, baseHeight, resized, width, height);
    free(owned);
    // CreateImageFromCanvas 接管 resized 的所有权（内部复制后释放），此处不得再 free。
    return QCBlindRecoveryCreateImageFromCanvas(resized, width, height, error);
}

/// 生成还原宽度候选：返回常见宽度/比例候选，并按步长补充其余候选。
/// @param width 输入图宽度。
/// @param allowUpscale 是否允许放大还原。
/// @param outNice 接收常见宽度/比例候选数组（NSNumber，升序去重）。
/// @param outSweep 接收其余按步长扫描的候选数组（NSNumber，升序）。
static void QCBlindRecoveryGeoWidthCandidates(size_t width, BOOL allowUpscale,
                                              NSMutableArray<NSNumber *> **outNice,
                                              NSMutableArray<NSNumber *> **outSweep) {
    size_t low = MAX((size_t)64, width / 2);
    size_t high = MIN((size_t)16384, width * 2);
    if (!allowUpscale) {
        high = MIN(high, width);
    }
    NSMutableArray<NSNumber *> *nice = [NSMutableArray array];
    NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
    void (^add)(double) = ^(double value) {
        NSInteger v = (NSInteger)lround(value);
        if (v >= (NSInteger)low && v <= (NSInteger)high && ![seen containsObject:@(v)]) {
            [seen addObject:@(v)];
            [nice addObject:@(v)];
        }
    };
    add((double)width);
    for (int i = 0; i < kQCBlindGeoRatioCount; i++) {
        add((double)width * kQCBlindGeoRatios[i]);
        add((double)width / kQCBlindGeoRatios[i]);
    }
    for (int i = 0; i < kQCBlindGeoCommonWidthCount; i++) {
        add((double)kQCBlindGeoCommonWidths[i]);
    }
    [nice sortUsingSelector:@selector(compare:)];
    NSMutableArray<NSNumber *> *sweep = [NSMutableArray array];
    for (size_t v = low; v <= high; v += kQCBlindGeoSweepStep) {
        if (![seen containsObject:@((NSInteger)v)]) {
            [sweep addObject:@((NSInteger)v)];
        }
    }
    *outNice = nice;
    *outSweep = sweep;
}

/// 对高分候选做全图验证：宽度 ±1 像素；有旋转估计时再试 ±0.1°。
/// @param rgba 源 RGBA 像素。
/// @param srcWidth 源宽度。
/// @param srcHeight 源高度。
/// @param rotation 旋转角估计（度）。
/// @param turns 90° 次数。
/// @param widthsAscending 高分候选宽度（升序）。
/// @param scoreByWidth 候选宽度到横带得分的映射，用于回填 geometry.score。
/// @param deadline 截止时间；小于等于 0 表示不限制。
/// @param timedOut 接收是否因超时中止。
/// @param outGeometry 接收命中结果。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 命中返回 YES；未命中返回 NO。
static BOOL QCBlindRecoveryGeoVerify(const uint8_t *rgba, size_t srcWidth, size_t srcHeight, double rotation, int turns,
                                     NSArray<NSNumber *> *widthsAscending, NSDictionary<NSNumber *, NSNumber *> *scoreByWidth,
                                     double deadline, BOOL *timedOut,
                                     QCBlindWatermarkGeometry *outGeometry, NSError **error) {
    size_t sourceWidth = (turns % 2) ? srcHeight : srcWidth;
    size_t sourceHeight = (turns % 2) ? srcWidth : srcHeight;
    // 不限制候选个数：整数倍缩放（如 0.5×）的候选同样得高分，必须逐一验证直到命中或超时。
    for (NSUInteger i = 0; i < widthsAscending.count; i++) {
        NSInteger width = widthsAscending[i].integerValue;
        for (int delta = 0; delta < 3; delta++) {
            NSInteger candidateWidth = width + (delta == 0 ? 0 : (delta == 1 ? -1 : 1));
            for (int t = 0; t < 3; t++) {
                double dTheta = (rotation != 0.0) ? ((t == 0) ? 0.0 : ((t == 1) ? -0.1 : 0.1)) : ((t == 0) ? 0.0 : NAN);
                if (isnan(dTheta)) {
                    break;
                }
                if (deadline > 0.0 && CFAbsoluteTimeGetCurrent() >= deadline) {
                    *timedOut = YES;
                    return NO;
                }
                size_t height = (size_t)lround((double)sourceHeight * (double)candidateWidth / (double)sourceWidth);
                if (candidateWidth < 64 || height < 64) {
                    continue;
                }
                CGImageRef candidate = QCBlindRecoveryGeoCandidate(rgba, srcWidth, srcHeight, rotation + dTheta, turns,
                                                                   (size_t)candidateWidth, height, error);
                if (!candidate) {
                    return NO;
                }
                QCBlindWatermarkResult *result = QCBlindWatermarkExtract(candidate, NULL, NULL);
                CFRelease(candidate);
                if (result) {
                    outGeometry->width = (int)candidateWidth;
                    outGeometry->height = (int)height;
                    outGeometry->rotationDegrees = rotation + dTheta;
                    outGeometry->quarterTurns = turns;
                    outGeometry->score = scoreByWidth[@(width)].doubleValue;
                    return YES;
                }
            }
        }
    }
    return NO;
}

/// 两级搜索主体：先评估四个方向上的常见候选，再按步长扫描；高分候选按宽度升序验证。
static BOOL QCBlindRecoveryGeoSearch(const uint8_t *rgba, size_t width, size_t height, double rotation,
                                     double deadline, BOOL allowUpscale, BOOL *timedOut,
                                     QCBlindWatermarkGeometry *outGeometry, NSError **error) {
    NSMutableArray<NSNumber *> *nice[4];
    NSMutableArray<NSNumber *> *sweep[4];
    size_t sourceWidth[4], sourceHeight[4];
    for (int turns = 0; turns < 4; turns++) {
        sourceWidth[turns] = (turns % 2) ? height : width;
        sourceHeight[turns] = (turns % 2) ? width : height;
        NSMutableArray<NSNumber *> *niceWidths = nil;
        NSMutableArray<NSNumber *> *sweepWidths = nil;
        QCBlindRecoveryGeoWidthCandidates(sourceWidth[turns], allowUpscale, &niceWidths, &sweepWidths);
        nice[turns] = niceWidths;
        sweep[turns] = sweepWidths;
    }
    for (int segment = 0; segment < 2; segment++) {
        for (int turns = 0; turns < 4; turns++) {
            NSArray<NSNumber *> *widths = (segment == 0) ? nice[turns] : sweep[turns];
            double bestScore = 0.0;
            NSMutableArray<NSNumber *> *rankedWidths = [NSMutableArray array];
            NSMutableArray<NSNumber *> *rankedScores = [NSMutableArray array];
            for (NSNumber *number in widths) {
                if (deadline > 0.0 && CFAbsoluteTimeGetCurrent() >= deadline - 0.5) {
                    break;
                }
                size_t candidateWidth = (size_t)number.integerValue;
                size_t candidateHeight = (size_t)lround((double)sourceHeight[turns] * (double)candidateWidth / (double)sourceWidth[turns]);
                if (candidateHeight < 64 || (double)candidateWidth * (double)candidateHeight > kQCBlindGeoMaxPixels) {
                    continue;
                }
                CGImageRef candidate = QCBlindRecoveryGeoCandidate(rgba, width, height, rotation, turns,
                                                                   candidateWidth, candidateHeight, error);
                if (!candidate) {
                    return NO;
                }
                double score = 0.0;
                BOOL ok = QCBlindRecoveryGeoScore(candidate, &score, error);
                CFRelease(candidate);
                if (!ok) {
                    return NO;
                }
                if (score >= kQCBlindGeoMinScore) {
                    bestScore = MAX(bestScore, score);
                    [rankedWidths addObject:number];
                    [rankedScores addObject:@(score)];
                }
            }
            if (bestScore >= kQCBlindGeoEarlyExitScore) {
                // 放大候选因双线性平滑噪声而得分偏高，真值（最小宽度）得分可能只有 best 的 0.65 左右，
                // 因此验证门槛取相对值 0.5·best，并按宽度升序最多验证 kQCBlindGeoVerifyLimit 个候选。
                double threshold = MAX(0.5 * bestScore, kQCBlindGeoVerifyFloor);
                NSMutableArray<NSNumber *> *strong = [NSMutableArray array];
                NSMutableDictionary<NSNumber *, NSNumber *> *scoreByWidth = [NSMutableDictionary dictionary];
                for (NSUInteger i = 0; i < rankedScores.count && strong.count < kQCBlindGeoVerifyLimit; i++) {
                    if (rankedScores[i].doubleValue >= threshold) {
                        [strong addObject:rankedWidths[i]];
                        scoreByWidth[rankedWidths[i]] = rankedScores[i];
                    }
                }
                [strong sortUsingSelector:@selector(compare:)];
                if (QCBlindRecoveryGeoVerify(rgba, width, height, rotation, turns, strong, scoreByWidth, deadline, timedOut, outGeometry, error)) {
                    return YES;
                }
                if (*timedOut) {
                    return NO;
                }
            }
            if (deadline > 0.0 && CFAbsoluteTimeGetCurrent() >= deadline) {
                *timedOut = YES;
                return NO;
            }
        }
    }
    return NO;
}

BOOL QCBlindWatermarkEstimateGeometry(CGImageRef image, NSTimeInterval timeoutSeconds, BOOL allowUpscale,
                                      QCBlindWatermarkGeometry *outGeometry, NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!outGeometry) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument, @"缩放旋转恢复失败：outGeometry 不能为 NULL。");
        }
        return NO;
    }
    if (!image) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNilImage, @"缩放旋转恢复失败：输入图像为空。");
        }
        return NO;
    }
    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    if (!QCBlindRecoveryValidateSize(width, height, error)) {
        return NO;
    }
    NSError *readError = nil;
    uint8_t *rgba = QCBlindRecoveryCopyRGBA(image, &width, &height, &readError);
    if (!rgba) {
        if (error) {
            *error = readError;
        }
        return NO;
    }
    double rotation = QCBlindRecoveryEstimateRotationFromBorder(rgba, width, height);
    if (isnan(rotation)) {
        rotation = 0.0;
    }
    double deadline = timeoutSeconds > 0.0 ? CFAbsoluteTimeGetCurrent() + timeoutSeconds : 0.0;
    QCBlindWatermarkGeometry geometry = {0};
    BOOL timedOut = NO;
    BOOL found = QCBlindRecoveryGeoSearch(rgba, width, height, rotation, deadline, allowUpscale, &timedOut, &geometry, error);
    free(rgba);
    if (found) {
        *outGeometry = geometry;
        return YES;
    }
    if (error && !*error) {
        *error = timedOut
            ? QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorTimeout, @"缩放旋转恢复失败：超过指定超时时间。")
            : QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNotMatched, @"缩放旋转恢复失败：未搜索到可还原的固定帧水印（扩展帧水印或无边框旋转不支持）。");
    }
    return NO;
}

CGImageRef QCBlindWatermarkApplyGeometry(CGImageRef image, QCBlindWatermarkGeometry geometry, NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNilImage, @"几何还原失败：输入图像为空。");
        }
        return NULL;
    }
    if (geometry.width < 64 || geometry.height < 64 || geometry.quarterTurns < 0 || geometry.quarterTurns > 3) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument, @"几何还原失败：几何参数非法。");
        }
        return NULL;
    }
    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    NSError *readError = nil;
    uint8_t *rgba = QCBlindRecoveryCopyRGBA(image, &width, &height, &readError);
    if (!rgba) {
        if (error) {
            *error = readError;
        }
        return NULL;
    }
    CGImageRef restored = QCBlindRecoveryGeoCandidate(rgba, width, height, geometry.rotationDegrees, geometry.quarterTurns,
                                                      (size_t)geometry.width, (size_t)geometry.height, error);
    free(rgba);
    return restored;
}

QCWatermarkResult *QCBlindWatermarkExtractGeometryAuto(CGImageRef image, NSTimeInterval timeoutSeconds, NSError **error) {
    if (error) {
        *error = nil;
    }
    QCBlindWatermarkGeometry geometry = {0};
    if (!QCBlindWatermarkEstimateGeometry(image, timeoutSeconds, YES, &geometry, error)) {
        return nil;
    }
    CGImageRef restored = QCBlindWatermarkApplyGeometry(image, geometry, error);
    if (!restored) {
        return nil;
    }
    QCWatermarkResult *result = QCWatermarkExtract(restored, NULL);
    CFRelease(restored);
    if (!result && error && !*error) {
        *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNotMatched, @"缩放旋转恢复失败：还原后未检测到有效水印。");
    }
    return result;
}

#pragma mark - P1 参考图驱动自动配准（clean-room 实现）

typedef struct {
    double x;
    double y;
} QCBlindRegPoint;

typedef struct {
    int x;
    int y;
    double energy;
} QCBlindRegTile;

typedef struct {
    int width;
    int height;
    double *integral;
    double *integralSq;
} QCBlindRegIntegral;

static double QCBlindRegNow(void) {
    return CFAbsoluteTimeGetCurrent();
}

static BOOL QCBlindRegMatInv3(const double a[9], double inv[9]) {
    double det = a[0] * (a[4] * a[8] - a[5] * a[7])
               - a[1] * (a[3] * a[8] - a[5] * a[6])
               + a[2] * (a[3] * a[7] - a[4] * a[6]);
    if (!isfinite(det) || fabs(det) < 1e-12) {
        return NO;
    }
    double id = 1.0 / det;
    inv[0] = (a[4] * a[8] - a[5] * a[7]) * id;
    inv[1] = (a[2] * a[7] - a[1] * a[8]) * id;
    inv[2] = (a[1] * a[5] - a[2] * a[4]) * id;
    inv[3] = (a[5] * a[6] - a[3] * a[8]) * id;
    inv[4] = (a[0] * a[8] - a[2] * a[6]) * id;
    inv[5] = (a[2] * a[3] - a[0] * a[5]) * id;
    inv[6] = (a[3] * a[7] - a[4] * a[6]) * id;
    inv[7] = (a[1] * a[6] - a[0] * a[7]) * id;
    inv[8] = (a[0] * a[4] - a[1] * a[3]) * id;
    return YES;
}

static void QCBlindRegMatMul3(const double a[9], const double b[9], double c[9]) {
    double out[9];
    for (int r = 0; r < 3; r++) {
        for (int col = 0; col < 3; col++) {
            out[r * 3 + col] = a[r * 3 + 0] * b[0 * 3 + col]
                             + a[r * 3 + 1] * b[1 * 3 + col]
                             + a[r * 3 + 2] * b[2 * 3 + col];
        }
    }
    memcpy(c, out, sizeof(out));
}

static BOOL QCBlindRegIsReasonableH(const double h[9]) {
    for (int i = 0; i < 9; i++) {
        if (!isfinite(h[i])) {
            return NO;
        }
    }
    double det = h[0] * h[4] - h[1] * h[3];
    double trace = h[0] * h[0] + h[1] * h[1] + h[3] * h[3] + h[4] * h[4];
    double disc = trace * trace - 4.0 * det * det;
    if (disc < 0.0) {
        disc = 0.0;
    }
    double root = sqrt(disc);
    double l1 = 0.5 * (trace + root);
    double l2 = 0.5 * (trace - root);
    double s1 = sqrt(l1 > 0.0 ? l1 : 0.0);
    double s2 = sqrt(l2 > 0.0 ? l2 : 0.0);
    if (s2 < 1e-4 || s1 > 1e4) {
        return NO;
    }
    return YES;
}

static double *QCBlindRegResizeBilinearFloat(const float *src, int sw, int sh, int dw, int dh) {
    if (!src || sw <= 0 || sh <= 0 || dw <= 0 || dh <= 0) {
        return NULL;
    }
    double *dst = (double *)malloc(sizeof(double) * (size_t)dw * (size_t)dh);
    if (!dst) {
        return NULL;
    }
    for (int y = 0; y < dh; y++) {
        double sy = ((double)y + 0.5) * (double)sh / (double)dh - 0.5;
        if (sy < 0.0) { sy = 0.0; }
        if (sy > (double)(sh - 1)) { sy = (double)(sh - 1); }
        int y0 = (int)floor(sy);
        int y1 = MIN(y0 + 1, sh - 1);
        double wy = sy - (double)y0;
        const float *row0 = src + (size_t)y0 * sw;
        const float *row1 = src + (size_t)y1 * sw;
        double *outRow = dst + (size_t)y * dw;
        for (int x = 0; x < dw; x++) {
            double sx = ((double)x + 0.5) * (double)sw / (double)dw - 0.5;
            if (sx < 0.0) { sx = 0.0; }
            if (sx > (double)(sw - 1)) { sx = (double)(sw - 1); }
            int x0 = (int)floor(sx);
            int x1 = MIN(x0 + 1, sw - 1);
            double wx = sx - (double)x0;
            double top = row0[x0] * (1.0 - wx) + row0[x1] * wx;
            double bottom = row1[x0] * (1.0 - wx) + row1[x1] * wx;
            outRow[x] = top * (1.0 - wy) + bottom * wy;
        }
    }
    return dst;
}

static double QCBlindRegSampleBilinear(const double *img, int w, int h, double sx, double sy) {
    if (sx < 0.0) { sx = 0.0; }
    if (sy < 0.0) { sy = 0.0; }
    if (sx > (double)(w - 1)) { sx = (double)(w - 1); }
    if (sy > (double)(h - 1)) { sy = (double)(h - 1); }
    int x0 = (int)floor(sx);
    int y0 = (int)floor(sy);
    int x1 = MIN(x0 + 1, w - 1);
    int y1 = MIN(y0 + 1, h - 1);
    double wx = sx - (double)x0;
    double wy = sy - (double)y0;
    double p00 = img[(size_t)y0 * w + x0];
    double p01 = img[(size_t)y0 * w + x1];
    double p10 = img[(size_t)y1 * w + x0];
    double p11 = img[(size_t)y1 * w + x1];
    double top = p00 * (1.0 - wx) + p01 * wx;
    double bottom = p10 * (1.0 - wx) + p11 * wx;
    return top * (1.0 - wy) + bottom * wy;
}

static double *QCBlindRegRotateGray(const double *src, int w, int h, double angleDeg, double mInv[9]) {
    if (fabs(angleDeg) < 1e-9) {
        double identity[9] = {1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0};
        memcpy(mInv, identity, sizeof(identity));
        size_t count = (size_t)w * (size_t)h;
        double *copy = (double *)malloc(sizeof(double) * count);
        if (copy) {
            memcpy(copy, src, sizeof(double) * count);
        }
        return copy;
    }
    double radians = angleDeg * M_PI / 180.0;
    double c = cos(radians);
    double s = sin(radians);
    double cx = (double)w * 0.5;
    double cy = (double)h * 0.5;
    double mFwd[9] = {
        c, -s, cx - c * cx + s * cy,
        s,  c, cy - s * cx - c * cy,
        0.0, 0.0, 1.0
    };
    if (!QCBlindRegMatInv3(mFwd, mInv)) {
        return NULL;
    }
    double *dst = (double *)malloc(sizeof(double) * (size_t)w * (size_t)h);
    if (!dst) {
        return NULL;
    }
    for (int y = 0; y < h; y++) {
        double dy = (double)y + 0.5;
        for (int x = 0; x < w; x++) {
            double dx = (double)x + 0.5;
            double den = mInv[6] * dx + mInv[7] * dy + mInv[8];
            if (fabs(den) < 1e-12) {
                dst[(size_t)y * w + x] = 0.0;
                continue;
            }
            double sxc = (mInv[0] * dx + mInv[1] * dy + mInv[2]) / den - 0.5;
            double syc = (mInv[3] * dx + mInv[4] * dy + mInv[5]) / den - 0.5;
            dst[(size_t)y * w + x] = QCBlindRegSampleBilinear(src, w, h, sxc, syc);
        }
    }
    return dst;
}

static BOOL QCBlindRegBuildIntegral(const double *img, int w, int h, QCBlindRegIntegral *out) {
    size_t stride = (size_t)w + 1;
    size_t total = stride * ((size_t)h + 1);
    double *integral = (double *)calloc(total, sizeof(double));
    double *integralSq = (double *)calloc(total, sizeof(double));
    if (!integral || !integralSq) {
        free(integral);
        free(integralSq);
        return NO;
    }
    for (int y = 0; y < h; y++) {
        double rowSum = 0.0;
        double rowSumSq = 0.0;
        const double *srcRow = img + (size_t)y * w;
        double *prevRow = integral + (size_t)y * stride;
        double *curRow = integral + (size_t)(y + 1) * stride;
        double *prevRowSq = integralSq + (size_t)y * stride;
        double *curRowSq = integralSq + (size_t)(y + 1) * stride;
        for (int x = 0; x < w; x++) {
            double v = srcRow[x];
            rowSum += v;
            rowSumSq += v * v;
            curRow[x + 1] = prevRow[x + 1] + rowSum;
            curRowSq[x + 1] = prevRowSq[x + 1] + rowSumSq;
        }
    }
    out->width = w;
    out->height = h;
    out->integral = integral;
    out->integralSq = integralSq;
    return YES;
}

static void QCBlindRegFreeIntegral(QCBlindRegIntegral *it) {
    if (!it) {
        return;
    }
    free(it->integral);
    free(it->integralSq);
    it->integral = NULL;
    it->integralSq = NULL;
}

/// 分块 NCC 响应图（等价 TM_CCOEFF_NORMED），返回 (ih-th+1) × (iw-tw+1)，调用方 free。
static double *QCBlindRegNccMap(const double *img, const QCBlindRegIntegral *it,
                                const double *tpl, int tw, int th) {
    int iw = it->width;
    int ih = it->height;
    int ow = iw - tw + 1;
    int oh = ih - th + 1;
    if (ow <= 0 || oh <= 0) {
        return NULL;
    }
    double n = (double)tw * (double)th;
    double tmean = 0.0;
    for (int i = 0; i < tw * th; i++) {
        tmean += tpl[i];
    }
    tmean /= n;
    double *tz = (double *)malloc(sizeof(double) * (size_t)tw * (size_t)th);
    double *corr = (double *)calloc((size_t)ow * (size_t)oh, sizeof(double));
    if (!tz || !corr) {
        free(tz);
        free(corr);
        return NULL;
    }
    double tnorm2 = 0.0;
    for (int i = 0; i < tw * th; i++) {
        double v = tpl[i] - tmean;
        tz[i] = v;
        tnorm2 += v * v;
    }
    double tnorm = sqrt(tnorm2);
    if (tnorm < 1e-9) {
        free(tz);
        return corr;
    }
    for (int ty = 0; ty < th; ty++) {
        for (int tx = 0; tx < tw; tx++) {
            double t = tz[(size_t)ty * tw + tx];
            if (fabs(t) < 1e-12) {
                continue;
            }
            for (int y = 0; y < oh; y++) {
                const double *srcRow = img + (size_t)(y + ty) * iw + tx;
                double *dstRow = corr + (size_t)y * ow;
                for (int x = 0; x < ow; x++) {
                    dstRow[x] += t * srcRow[x];
                }
            }
        }
    }
    free(tz);
    int stride = it->width + 1;
    for (int y = 0; y < oh; y++) {
        const double *iTop = it->integral + (size_t)y * stride;
        const double *iBot = it->integral + (size_t)(y + th) * stride;
        const double *sTop = it->integralSq + (size_t)y * stride;
        const double *sBot = it->integralSq + (size_t)(y + th) * stride;
        double *row = corr + (size_t)y * ow;
        for (int x = 0; x < ow; x++) {
            double sum = iBot[x + tw] - iBot[x] - iTop[x + tw] + iTop[x];
            double sumSq = sBot[x + tw] - sBot[x] - sTop[x + tw] + sTop[x];
            double var = sumSq - sum * sum / n;
            if (var < 0.0) {
                var = 0.0;
            }
            double denom = sqrt(var) * tnorm;
            row[x] = denom > 1e-9 ? row[x] / denom : 0.0;
        }
    }
    return corr;
}

static void QCBlindRegSubpixelPeak(const double *map, int ow, int mx, int my,
                                   double *dx, double *dy) {
    *dx = 0.0;
    *dy = 0.0;
    if (mx > 0 && mx < ow - 1) {
        double l = map[(size_t)my * ow + (mx - 1)];
        double c = map[(size_t)my * ow + mx];
        double r = map[(size_t)my * ow + (mx + 1)];
        double denom = l - 2.0 * c + r;
        if (fabs(denom) > 1e-12) {
            double v = 0.5 * (l - r) / denom;
            if (v < -0.5) { v = -0.5; }
            if (v > 0.5) { v = 0.5; }
            *dx = v;
        }
    }
    if (my > 0) {
        double u = map[(size_t)(my - 1) * ow + mx];
        double c = map[(size_t)my * ow + mx];
        double d = map[(size_t)(my + 1) * ow + mx];
        double denom = u - 2.0 * c + d;
        if (fabs(denom) > 1e-12) {
            double v = 0.5 * (u - d) / denom;
            if (v < -0.5) { v = -0.5; }
            if (v > 0.5) { v = 0.5; }
            *dy = v;
        }
    }
}

static int QCBlindRegCompareTile(const void *a, const void *b) {
    const QCBlindRegTile *ta = (const QCBlindRegTile *)a;
    const QCBlindRegTile *tb = (const QCBlindRegTile *)b;
    if (ta->energy < tb->energy) { return 1; }
    if (ta->energy > tb->energy) { return -1; }
    return 0;
}

static int QCBlindRegSelectTiles(const double *gray, int w, int h,
                                 int tileSize, int strideSize, double minStd,
                                 int maxTiles, QCBlindRegTile *out) {
    int tile = MAX(24, MIN(tileSize, MIN(w, h)));
    int stride = MAX(8, MIN(strideSize, tile));
    int limit = MAX(1, MIN(maxTiles, 64));
    int maxCount = ((w - tile) / stride + 1) * ((h - tile) / stride + 1);
    if (maxCount <= 0) {
        return 0;
    }
    QCBlindRegTile *candidates = (QCBlindRegTile *)malloc(sizeof(QCBlindRegTile) * (size_t)maxCount);
    if (!candidates) {
        return 0;
    }
    int count = 0;
    for (int y = 0; y + tile <= h; y += stride) {
        for (int x = 0; x + tile <= w; x += stride) {
            double sum = 0.0, sumSq = 0.0;
            for (int r = 0; r < tile; r++) {
                const double *row = gray + (size_t)(y + r) * w + x;
                for (int c = 0; c < tile; c++) {
                    double v = row[c];
                    sum += v;
                    sumSq += v * v;
                }
            }
            double n = (double)tile * (double)tile;
            double mean = sum / n;
            double var = sumSq / n - mean * mean;
            if (var < 0.0) { var = 0.0; }
            if (sqrt(var) < minStd) {
                continue;
            }
            double energy = 0.0;
            for (int r = 0; r < tile; r++) {
                int y0 = MAX(y + r - 1, 0);
                int y1 = MIN(y + r + 1, h - 1);
                for (int c = 0; c < tile; c++) {
                    int x0 = MAX(x + c - 1, 0);
                    int x1 = MIN(x + c + 1, w - 1);
                    double gx = gray[(size_t)(y + r) * w + x1] - gray[(size_t)(y + r) * w + x0];
                    double gy = gray[(size_t)y1 * w + (x + c)] - gray[(size_t)y0 * w + (x + c)];
                    energy += gx * gx + gy * gy;
                }
            }
            candidates[count].x = x;
            candidates[count].y = y;
            candidates[count].energy = energy / n;
            count++;
        }
    }
    int selected = 0;
    if (count > 0) {
        qsort(candidates, (size_t)count, sizeof(QCBlindRegTile), QCBlindRegCompareTile);
        double minDist = MAX((double)tile * 0.75, (double)stride);
        for (int i = 0; i < count && selected < limit; i++) {
            BOOL ok = YES;
            for (int j = 0; j < selected; j++) {
                double dx = (double)(candidates[i].x - out[j].x);
                double dy = (double)(candidates[i].y - out[j].y);
                if (hypot(dx, dy) < minDist) {
                    ok = NO;
                    break;
                }
            }
            if (ok) {
                out[selected++] = candidates[i];
            }
        }
    }
    free(candidates);
    return selected;
}

static BOOL QCBlindRegSolve8(double a[8][8], double b[8], double x[8]) {
    double aug[8][9];
    for (int r = 0; r < 8; r++) {
        for (int c = 0; c < 8; c++) {
            aug[r][c] = a[r][c];
        }
        aug[r][8] = b[r];
    }
    for (int col = 0; col < 8; col++) {
        int pivot = col;
        double best = fabs(aug[col][col]);
        for (int r = col + 1; r < 8; r++) {
            double v = fabs(aug[r][col]);
            if (v > best) {
                best = v;
                pivot = r;
            }
        }
        if (best < 1e-12) {
            return NO;
        }
        if (pivot != col) {
            for (int c = col; c <= 8; c++) {
                double tmp = aug[col][c];
                aug[col][c] = aug[pivot][c];
                aug[pivot][c] = tmp;
            }
        }
        for (int r = col + 1; r < 8; r++) {
            double factor = aug[r][col] / aug[col][col];
            if (fabs(factor) < 1e-18) {
                continue;
            }
            for (int c = col; c <= 8; c++) {
                aug[r][c] -= factor * aug[col][c];
            }
        }
    }
    for (int i = 7; i >= 0; i--) {
        double sum = aug[i][8];
        for (int j = i + 1; j < 8; j++) {
            sum -= aug[i][j] * x[j];
        }
        x[i] = sum / aug[i][i];
    }
    return YES;
}

static BOOL QCBlindRegNormalizePoints(const QCBlindRegPoint *pts, int n,
                                      QCBlindRegPoint *out, double t[9]) {
    if (n < 4) {
        return NO;
    }
    double mx = 0.0, my = 0.0;
    for (int i = 0; i < n; i++) {
        mx += pts[i].x;
        my += pts[i].y;
    }
    mx /= (double)n;
    my /= (double)n;
    double dist = 0.0;
    for (int i = 0; i < n; i++) {
        dist += hypot(pts[i].x - mx, pts[i].y - my);
    }
    dist /= (double)n;
    double scale = sqrt(2.0) / MAX(dist, 1e-9);
    for (int i = 0; i < n; i++) {
        out[i].x = (pts[i].x - mx) * scale;
        out[i].y = (pts[i].y - my) * scale;
    }
    t[0] = scale; t[1] = 0.0; t[2] = -scale * mx;
    t[3] = 0.0; t[4] = scale; t[5] = -scale * my;
    t[6] = 0.0; t[7] = 0.0; t[8] = 1.0;
    return YES;
}

/// 最小二乘 DLT 拟合 p_in = H * p_ref（Hartley 归一化 + 8×8 正规方程）。
static BOOL QCBlindRegFitHomography(const QCBlindRegPoint *refPts, const QCBlindRegPoint *inPts,
                                    int n, double outH[9]) {
    if (n < 4) {
        return NO;
    }
    QCBlindRegPoint rn[64];
    QCBlindRegPoint inn[64];
    double tRef[9], tIn[9];
    if (n > 64 || !QCBlindRegNormalizePoints(refPts, n, rn, tRef)
        || !QCBlindRegNormalizePoints(inPts, n, inn, tIn)) {
        return NO;
    }
    double ata[8][8];
    double atb[8];
    memset(ata, 0, sizeof(ata));
    memset(atb, 0, sizeof(atb));
    for (int i = 0; i < n; i++) {
        double x = rn[i].x, y = rn[i].y;
        double u = inn[i].x, v = inn[i].y;
        double row1[8] = {x, y, 1.0, 0.0, 0.0, 0.0, -u * x, -u * y};
        double row2[8] = {0.0, 0.0, 0.0, x, y, 1.0, -v * x, -v * y};
        for (int r = 0; r < 8; r++) {
            double r1 = row1[r];
            double r2 = row2[r];
            for (int c = r; c < 8; c++) {
                ata[r][c] += r1 * row1[c] + r2 * row2[c];
            }
            atb[r] += r1 * u + r2 * v;
        }
    }
    for (int r = 0; r < 8; r++) {
        for (int c = 0; c < r; c++) {
            ata[r][c] = ata[c][r];
        }
    }
    double sol[8];
    if (!QCBlindRegSolve8(ata, atb, sol)) {
        return NO;
    }
    double hn[9] = {sol[0], sol[1], sol[2], sol[3], sol[4], sol[5], sol[6], sol[7], 1.0};
    double tInInv[9];
    if (!QCBlindRegMatInv3(tIn, tInInv)) {
        return NO;
    }
    double tmp[9], h[9];
    QCBlindRegMatMul3(tInInv, hn, tmp);
    QCBlindRegMatMul3(tmp, tRef, h);
    if (!isfinite(h[8]) || fabs(h[8]) < 1e-12) {
        return NO;
    }
    double invW = 1.0 / h[8];
    for (int i = 0; i < 9; i++) {
        h[i] *= invW;
    }
    if (!QCBlindRegIsReasonableH(h)) {
        return NO;
    }
    memcpy(outH, h, sizeof(h));
    return YES;
}

static uint64_t QCBlindRegNextRandom(uint64_t *state) {
    uint64_t x = *state;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    *state = x;
    return x * 0x2545F4914F6CDD1DULL;
}

static void QCBlindRegProject(const double h[9], const QCBlindRegPoint *pt, double *ox, double *oy) {
    double den = h[6] * pt->x + h[7] * pt->y + h[8];
    if (fabs(den) < 1e-12) {
        den = 1e-12;
    }
    *ox = (h[0] * pt->x + h[1] * pt->y + h[2]) / den;
    *oy = (h[3] * pt->x + h[4] * pt->y + h[5]) / den;
}

/// RANSAC 单应矩阵拟合；返回内点数量、平均 NCC 分数与模型。
static BOOL QCBlindRegRansac(const QCBlindRegPoint *refPts, const QCBlindRegPoint *inPts,
                             const double *scores, int n, double threshold, int iterations,
                             unsigned int seed, double outH[9], int *outInliers,
                             double *outMeanScore) {
    if (n < 4 || n > 64) {
        return NO;
    }
    int bestMask[64];
    memset(bestMask, 0, sizeof(bestMask));
    int bestInliers = 0;
    double bestErr = DBL_MAX;
    double bestH[9] = {0};
    uint64_t rng = seed ? ((uint64_t)seed * 0x9E3779B97F4A7C15ULL) : 0x9E3779B97F4A7C15ULL;
    if (rng == 0) {
        rng = 0x123456789ABCDEFULL;
    }
    int loops = MAX(1, iterations);
    for (int iter = 0; iter < loops; iter++) {
        int perm[64];
        for (int i = 0; i < n; i++) {
            perm[i] = i;
        }
        for (int k = 0; k < 4; k++) {
            int j = k + (int)(QCBlindRegNextRandom(&rng) % (uint64_t)(n - k));
            int tmp = perm[k];
            perm[k] = perm[j];
            perm[j] = tmp;
        }
        QCBlindRegPoint sRef[4], sIn[4];
        for (int k = 0; k < 4; k++) {
            sRef[k] = refPts[perm[k]];
            sIn[k] = inPts[perm[k]];
        }
        double h[9];
        if (!QCBlindRegFitHomography(sRef, sIn, 4, h)) {
            continue;
        }
        int mask[64];
        int inliers = 0;
        double errSum = 0.0;
        for (int i = 0; i < n; i++) {
            double px, py;
            QCBlindRegProject(h, &refPts[i], &px, &py);
            double err = hypot(px - inPts[i].x, py - inPts[i].y);
            if (err <= threshold) {
                mask[i] = 1;
                inliers++;
                errSum += err;
            } else {
                mask[i] = 0;
            }
        }
        if (inliers == 0) {
            continue;
        }
        double meanErr = errSum / (double)inliers;
        if (inliers > bestInliers || (inliers == bestInliers && meanErr < bestErr)) {
            bestInliers = inliers;
            bestErr = meanErr;
            memcpy(bestMask, mask, sizeof(mask));
            memcpy(bestH, h, sizeof(h));
        }
    }
    if (bestInliers < 4) {
        return NO;
    }
    QCBlindRegPoint subRef[64], subIn[64];
    int m = 0;
    for (int i = 0; i < n; i++) {
        if (bestMask[i]) {
            subRef[m] = refPts[i];
            subIn[m] = inPts[i];
            m++;
        }
    }
    double refinedH[9];
    if (m >= 4 && QCBlindRegFitHomography(subRef, subIn, m, refinedH)) {
        memcpy(bestH, refinedH, sizeof(bestH));
    }
    int inliers = 0;
    double scoreSum = 0.0;
    for (int i = 0; i < n; i++) {
        double px, py;
        QCBlindRegProject(bestH, &refPts[i], &px, &py);
        double err = hypot(px - inPts[i].x, py - inPts[i].y);
        if (err <= threshold) {
            inliers++;
            scoreSum += scores[i];
        }
    }
    if (inliers < 4) {
        return NO;
    }
    memcpy(outH, bestH, sizeof(bestH));
    *outInliers = inliers;
    *outMeanScore = inliers > 0 ? scoreSum / (double)inliers : 0.0;
    return YES;
}

static double *QCBlindRegWarpGrayFromFloat(const float *src, int sw, int sh,
                                           const double h[9], int dw, int dh) {
    double *dst = (double *)calloc((size_t)dw * (size_t)dh, sizeof(double));
    if (!dst) {
        return NULL;
    }
    for (int y = 0; y < dh; y++) {
        double dy = (double)y + 0.5;
        for (int x = 0; x < dw; x++) {
            double dx = (double)x + 0.5;
            double den = h[6] * dx + h[7] * dy + h[8];
            if (fabs(den) < 1e-12) {
                continue;
            }
            double sxc = (h[0] * dx + h[1] * dy + h[2]) / den - 0.5;
            double syc = (h[3] * dx + h[4] * dy + h[5]) / den - 0.5;
            if (sxc < -0.5 || syc < -0.5 || sxc > (double)sw - 0.5 || syc > (double)sh - 0.5) {
                continue;
            }
            if (sxc < 0.0) { sxc = 0.0; }
            if (syc < 0.0) { syc = 0.0; }
            if (sxc > (double)(sw - 1)) { sxc = (double)(sw - 1); }
            if (syc > (double)(sh - 1)) { syc = (double)(sh - 1); }
            int x0 = (int)floor(sxc);
            int y0 = (int)floor(syc);
            int x1 = MIN(x0 + 1, sw - 1);
            int y1 = MIN(y0 + 1, sh - 1);
            double wx = sxc - (double)x0;
            double wy = syc - (double)y0;
            double p00 = src[(size_t)y0 * sw + x0];
            double p01 = src[(size_t)y0 * sw + x1];
            double p10 = src[(size_t)y1 * sw + x0];
            double p11 = src[(size_t)y1 * sw + x1];
            double top = p00 * (1.0 - wx) + p01 * wx;
            double bottom = p10 * (1.0 - wx) + p11 * wx;
            dst[(size_t)y * dw + x] = top * (1.0 - wy) + bottom * wy;
        }
    }
    return dst;
}

/// 全分辨率残差匹配精修（对应 Python registration._refine_homography）。
static void QCBlindRegRefineHomography(const float *refGray, int rw, int rh,
                                       const float *inGray, int iw, int ih,
                                       double h[9],
                                       const QCBlindWatermarkRegistrationOptions *opts,
                                       double deadline) {
    if (!opts->refine || opts->refineIterations <= 0) {
        return;
    }
    double *refDouble = (double *)malloc(sizeof(double) * (size_t)rw * (size_t)rh);
    if (!refDouble) {
        return;
    }
    for (size_t i = 0; i < (size_t)rw * (size_t)rh; i++) {
        refDouble[i] = (double)refGray[i];
    }
    int tileSize = MAX(24, MIN(opts->refineTile, MIN(rw, rh)));
    int strideSize = MAX(8, MIN(opts->refineStride, tileSize));
    int margin = MAX(2, opts->refineMargin);
    int maxTiles = MAX(4, MIN(opts->refineMaxTiles, 64));
    QCBlindRegTile tiles[64];
    int tileCount = QCBlindRegSelectTiles(refDouble, rw, rh, tileSize, strideSize,
                                          opts->tileMinStd, maxTiles, tiles);
    if (tileCount < 4) {
        free(refDouble);
        return;
    }
    int iterations = MAX(1, opts->refineIterations);
    for (int iter = 0; iter < iterations; iter++) {
        if (opts->timeBudget > 0.0 && QCBlindRegNow() > deadline) {
            break;
        }
        double *warped = QCBlindRegWarpGrayFromFloat(inGray, iw, ih, h, rw, rh);
        if (!warped) {
            break;
        }
        QCBlindRegPoint refPts[64], inPts[64];
        double scores[64];
        int pairCount = 0;
        for (int t = 0; t < tileCount; t++) {
            int tx = tiles[t].x;
            int ty = tiles[t].y;
            int x0 = tx - margin;
            int y0 = ty - margin;
            int x1 = tx + tileSize + margin;
            int y1 = ty + tileSize + margin;
            if (x0 < 0 || y0 < 0 || x1 > rw || y1 > rh) {
                continue;
            }
            int searchW = x1 - x0;
            int searchH = y1 - y0;
            double *search = (double *)malloc(sizeof(double) * (size_t)searchW * (size_t)searchH);
            double *tpl = (double *)malloc(sizeof(double) * (size_t)tileSize * (size_t)tileSize);
            if (!search || !tpl) {
                free(search);
                free(tpl);
                continue;
            }
            for (int r = 0; r < searchH; r++) {
                memcpy(search + (size_t)r * searchW,
                       warped + (size_t)(y0 + r) * rw + x0,
                       sizeof(double) * (size_t)searchW);
            }
            for (int r = 0; r < tileSize; r++) {
                memcpy(tpl + (size_t)r * tileSize,
                       refDouble + (size_t)(ty + r) * rw + tx,
                       sizeof(double) * (size_t)tileSize);
            }
            QCBlindRegIntegral searchIntegral;
            if (!QCBlindRegBuildIntegral(search, searchW, searchH, &searchIntegral)) {
                free(search);
                free(tpl);
                continue;
            }
            double *map = QCBlindRegNccMap(search, &searchIntegral, tpl, tileSize, tileSize);
            QCBlindRegFreeIntegral(&searchIntegral);
            if (!map) {
                free(search);
                free(tpl);
                continue;
            }
            int ow = searchW - tileSize + 1;
            int oh = searchH - tileSize + 1;
            int bestIdx = 0;
            double peak = -2.0;
            for (int i = 0; i < ow * oh; i++) {
                if (map[i] > peak) {
                    peak = map[i];
                    bestIdx = i;
                }
            }
            if (peak >= opts->refineNccThreshold) {
                int my = bestIdx / ow;
                int mx = bestIdx % ow;
                double dx = 0.0, dy = 0.0;
                QCBlindRegSubpixelPeak(map, ow, mx, my, &dx, &dy);
                double shiftX = (double)mx + dx - (double)margin;
                double shiftY = (double)my + dy - (double)margin;
                double rx = (double)tx + (double)tileSize * 0.5;
                double ry = (double)ty + (double)tileSize * 0.5;
                double wx = rx + shiftX;
                double wy = ry + shiftY;
                double den = h[6] * wx + h[7] * wy + h[8];
                if (fabs(den) >= 1e-12) {
                    refPts[pairCount].x = rx;
                    refPts[pairCount].y = ry;
                    inPts[pairCount].x = (h[0] * wx + h[1] * wy + h[2]) / den;
                    inPts[pairCount].y = (h[3] * wx + h[4] * wy + h[5]) / den;
                    scores[pairCount] = peak;
                    pairCount++;
                }
            }
            free(map);
            free(search);
            free(tpl);
        }
        free(warped);
        if (pairCount < 4) {
            break;
        }
        double refined[9];
        int inliers = 0;
        double meanScore = 0.0;
        if (QCBlindRegRansac(refPts, inPts, scores, pairCount, opts->ransacThreshold,
                             opts->ransacIterations, opts->seed, refined, &inliers, &meanScore)) {
            memcpy(h, refined, sizeof(refined));
        } else {
            break;
        }
    }
    free(refDouble);
}

QCBlindWatermarkRegistrationOptions QCBlindWatermarkRegistrationOptionsDefault(void) {
    QCBlindWatermarkRegistrationOptions opts;
    memset(&opts, 0, sizeof(opts));
    opts.enabled = NO;
    opts.maxSide = 192;
    opts.tile = 48;
    opts.stride = 24;
    opts.maxTiles = 12;
    opts.tileMinStd = 6.0;
    opts.tileNccThreshold = 0.40;
    opts.ransacThreshold = 2.5;
    opts.ransacIterations = 300;
    opts.minInliers = 6;
    opts.timeBudget = 6.0;
    opts.refine = YES;
    opts.refineTile = 64;
    opts.refineStride = 48;
    opts.refineMargin = 12;
    opts.refineMaxTiles = 24;
    opts.refineNccThreshold = 0.5;
    opts.refineIterations = 2;
    return opts;
}

CGImageRef QCBlindWatermarkRegisterToReference(CGImageRef image,
                                               CGImageRef reference,
                                               const QCBlindWatermarkRegistrationOptions *opts,
                                               NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image || !reference) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNilImage,
                                              @"参考图配准失败：输入图像或参考图不能为空。");
        }
        return NULL;
    }
    QCBlindWatermarkRegistrationOptions o = opts ? *opts : QCBlindWatermarkRegistrationOptionsDefault();
    if (!o.enabled) {
        return NULL;
    }
    if (o.maxSide < 32 || o.tile < 24 || o.stride < 8 || o.maxTiles < 4
        || o.minInliers < 4 || o.ransacThreshold <= 0.0) {
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorInvalidArgument,
                                              @"参考图配准失败：配准参数非法。");
        }
        return NULL;
    }
    size_t refW = 0, refH = 0, inW = 0, inH = 0;
    float *refGray = QCBlindRecoveryLoadGray(reference, &refW, &refH, error);
    if (!refGray) {
        return NULL;
    }
    float *inGray = QCBlindRecoveryLoadGray(image, &inW, &inH, error);
    if (!inGray) {
        free(refGray);
        return NULL;
    }
    if (refW < 16 || refH < 16 || inW < 16 || inH < 16) {
        free(refGray);
        free(inGray);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageTooSmall,
                                              @"参考图配准失败：输入图与参考图尺寸需不小于 16×16。");
        }
        return NULL;
    }
    double deadline = o.timeBudget > 0.0 ? QCBlindRegNow() + o.timeBudget : DBL_MAX;
    int maxSide = o.maxSide;
    double refScale = MIN(1.0, (double)maxSide / (double)MAX(refW, refH));
    double inScale = MIN(1.0, (double)maxSide / (double)MAX(inW, inH));
    int refWW = MAX(16, (int)llround((double)refW * refScale));
    int refWH = MAX(16, (int)llround((double)refH * refScale));
    int inWW = MAX(16, (int)llround((double)inW * inScale));
    int inWH = MAX(16, (int)llround((double)inH * inScale));
    double sxRef = (double)refWW / (double)refW;
    double syRef = (double)refWH / (double)refH;
    double sxInInv = (double)inW / (double)inWW;
    double syInInv = (double)inH / (double)inWH;
    double *refWork = QCBlindRegResizeBilinearFloat(refGray, (int)refW, (int)refH, refWW, refWH);
    double *inWork = QCBlindRegResizeBilinearFloat(inGray, (int)inW, (int)inH, inWW, inWH);
    if (!refWork || !inWork) {
        free(refWork);
        free(inWork);
        free(refGray);
        free(inGray);
        if (error) {
            *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageRead,
                                              @"参考图配准失败：内存分配失败。");
        }
        return NULL;
    }
    QCBlindRegTile tiles[64];
    int tileCount = QCBlindRegSelectTiles(refWork, refWW, refWH, o.tile, o.stride,
                                          o.tileMinStd, MIN(o.maxTiles, 64), tiles);
    if (tileCount < 4) {
        free(refWork);
        free(inWork);
        free(refGray);
        free(inGray);
        return NULL;
    }
    int tileW = MAX(24, MIN(o.tile, MIN(refWW, refWH)));
    int tileH = tileW;
    double scaleRef[9] = {sxRef, 0.0, 0.0, 0.0, syRef, 0.0, 0.0, 0.0, 1.0};
    double scaleInInv[9] = {sxInInv, 0.0, 0.0, 0.0, syInInv, 0.0, 0.0, 0.0, 1.0};
    static const double kAngles[] = {
        0.0, 5.0, -5.0, 10.0, -10.0, 15.0, -15.0, 20.0, -20.0, 30.0, -30.0,
        45.0, -45.0, 90.0, -90.0, 180.0
    };
    int angleCount = (int)(sizeof(kAngles) / sizeof(kAngles[0]));
    BOOL haveBest = NO;
    int bestInliers = -1;
    double bestMeanScore = -1.0;
    double bestH[9] = {0};
    for (int ai = 0; ai < angleCount; ai++) {
        if (o.timeBudget > 0.0 && QCBlindRegNow() > deadline) {
            break;
        }
        double mInv[9];
        double *rotated = QCBlindRegRotateGray(inWork, inWW, inWH, kAngles[ai], mInv);
        if (!rotated) {
            break;
        }
        QCBlindRegIntegral integral;
        if (!QCBlindRegBuildIntegral(rotated, inWW, inWH, &integral)) {
            free(rotated);
            break;
        }
        QCBlindRegPoint refPts[64], inPts[64];
        double scores[64];
        int pairCount = 0;
        for (int t = 0; t < tileCount; t++) {
            int tx = tiles[t].x;
            int ty = tiles[t].y;
            if (tx + tileW > refWW || ty + tileH > refWH) {
                continue;
            }
            double *tpl = (double *)malloc(sizeof(double) * (size_t)tileW * (size_t)tileH);
            if (!tpl) {
                continue;
            }
            for (int r = 0; r < tileH; r++) {
                memcpy(tpl + (size_t)r * tileW,
                       refWork + (size_t)(ty + r) * refWW + tx,
                       sizeof(double) * (size_t)tileW);
            }
            double *map = QCBlindRegNccMap(rotated, &integral, tpl, tileW, tileH);
            free(tpl);
            if (!map) {
                continue;
            }
            int ow = inWW - tileW + 1;
            int oh = inWH - tileH + 1;
            int bestIdx = 0;
            double peak = -2.0;
            for (int i = 0; i < ow * oh; i++) {
                if (map[i] > peak) {
                    peak = map[i];
                    bestIdx = i;
                }
            }
            if (peak >= o.tileNccThreshold) {
                int my = bestIdx / ow;
                int mx = bestIdx % ow;
                double dx = 0.0, dy = 0.0;
                QCBlindRegSubpixelPeak(map, ow, mx, my, &dx, &dy);
                double rx = (double)tx + (double)tileW * 0.5;
                double ry = (double)ty + (double)tileH * 0.5;
                double jx = (double)mx + dx + (double)tileW * 0.5;
                double jy = (double)my + dy + (double)tileH * 0.5;
                double den = mInv[6] * jx + mInv[7] * jy + mInv[8];
                if (fabs(den) >= 1e-12) {
                    refPts[pairCount].x = rx;
                    refPts[pairCount].y = ry;
                    inPts[pairCount].x = (mInv[0] * jx + mInv[1] * jy + mInv[2]) / den;
                    inPts[pairCount].y = (mInv[3] * jx + mInv[4] * jy + mInv[5]) / den;
                    scores[pairCount] = peak;
                    pairCount++;
                }
            }
            free(map);
        }
        QCBlindRegFreeIntegral(&integral);
        free(rotated);
        if (pairCount < 4) {
            continue;
        }
        double hWork[9];
        int inliers = 0;
        double meanScore = 0.0;
        if (!QCBlindRegRansac(refPts, inPts, scores, pairCount, o.ransacThreshold,
                              o.ransacIterations, o.seed, hWork, &inliers, &meanScore)) {
            continue;
        }
        if (inliers < MAX(4, o.minInliers)) {
            continue;
        }
        double tmp[9], hOrig[9];
        QCBlindRegMatMul3(scaleInInv, hWork, tmp);
        QCBlindRegMatMul3(tmp, scaleRef, hOrig);
        if (!QCBlindRegIsReasonableH(hOrig)) {
            continue;
        }
        if (!haveBest || inliers > bestInliers
            || (inliers == bestInliers && meanScore > bestMeanScore)) {
            haveBest = YES;
            bestInliers = inliers;
            bestMeanScore = meanScore;
            memcpy(bestH, hOrig, sizeof(hOrig));
        }
        double ratio = (double)inliers / (double)pairCount;
        if (ratio >= 0.4 && inliers >= MAX(4, o.minInliers)) {
            break;
        }
    }
    free(refWork);
    free(inWork);
    if (!haveBest) {
        free(refGray);
        free(inGray);
        return NULL;
    }
    QCBlindRegRefineHomography(refGray, (int)refW, (int)refH, inGray, (int)inW, (int)inH,
                               bestH, &o, deadline);
    size_t rgbaW = inW, rgbaH = inH;
    NSError *readError = nil;
    uint8_t *rgba = QCBlindRecoveryCopyRGBA(image, &rgbaW, &rgbaH, &readError);
    if (!rgba) {
        free(refGray);
        free(inGray);
        if (error) {
            *error = readError;
        }
        return NULL;
    }
    uint8_t *dst = (uint8_t *)calloc(refW * refH * 4, 1);
    CGImageRef restored = NULL;
    if (dst) {
        QCBlindRecoverySampleHomography(rgba, rgbaW, rgbaH, bestH, dst, refW, refH);
        for (size_t i = 0; i < refW * refH; i++) {
            dst[i * 4 + 3] = 255;
        }
        restored = QCBlindRecoveryCreateImageFromPixels(dst, refW, refH);
        free(dst);
    }
    free(rgba);
    free(refGray);
    free(inGray);
    if (!restored && error) {
        *error = QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorImageWrite,
                                          @"参考图配准失败：无法创建输出图像。");
    }
    return restored;
}

QCBlindWatermarkResult *QCBlindWatermarkRecoverWithReference(CGImageRef image,
                                                             CGImageRef reference,
                                                             const QCBlindWatermarkRegistrationOptions *opts,
                                                             NSError **error) {
    if (error) {
        *error = nil;
    }
    QCBlindWatermarkRegistrationOptions o = opts ? *opts : QCBlindWatermarkRegistrationOptionsDefault();
    if (!o.enabled) {
        return nil;
    }
    CGImageRef restored = QCBlindWatermarkRegisterToReference(image, reference, &o, error);
    if (!restored) {
        return nil;
    }
    NSError *extractError = nil;
    QCBlindWatermarkResult *result = QCBlindWatermarkExtract(restored, NULL, &extractError);
    CGImageRelease(restored);
    if (!result && error) {
        *error = extractError ?: QCBlindRecoveryMakeError(QCBlindWatermarkRecoveryErrorNotMatched,
                                                          @"参考图配准恢复后未检测到有效水印。");
    }
    return result;
}
