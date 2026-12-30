//
//  QCBlindWatermarkAttack.m
//  QcoreScanKit
//
//  盲水印攻击模拟工具实现（对应 blind_watermark/att.py）：
//  所有处理均基于 RGBA8 像素缓冲区，行主序、自上而下；输出 alpha 统一为 255。
//  与 Python 原版相比，遮挡与椒盐攻击增加了 seed 参数，便于自动化测试与问题复现。
//

#import "QCBlindWatermarkAttack.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>

// 锁定浮点收缩策略：禁止编译器把 a+b*c 合并为 FMA（会改变末位舍入，破坏与 Python 端逐字节一致）。
// 与黄金样本 SHA-256 门禁配套；任何情况下不得改为 fast/on。
#pragma clang fp contract(off)

NSErrorDomain const QCBlindWatermarkAttackErrorDomain = @"com.qcore.blindwatermark.attack.error";

/// 攻击工具允许的最大单边尺寸与总像素数。
enum {
    QCBlindAttackMaxSide = 16384,
    QCBlindAttackMaxPixels = 200000000,
};

#pragma mark - 错误与基础工具

/// 构造攻击工具错误。
/// @param code 错误码。
/// @param message 中文错误描述。
/// @return 返回 NSError 对象。
static NSError *QCBlindAttackMakeError(QCBlindWatermarkAttackErrorCode code, NSString *message) {
    return [NSError errorWithDomain:QCBlindWatermarkAttackErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"盲水印攻击模拟失败"}];
}

/// 校验图像尺寸是否在允许范围内。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param error 非法时写入错误对象。
/// @return 合法返回 YES；否则返回 NO。
static BOOL QCBlindAttackValidateSize(size_t width, size_t height, NSError **error) {
    if (width == 0 || height == 0 || width > QCBlindAttackMaxSide || height > QCBlindAttackMaxSide ||
        width * height > (size_t)QCBlindAttackMaxPixels) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorImageTooSmall,
                                            @"攻击模拟失败：图像宽高需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NO;
    }
    return YES;
}

/// 将浮点像素值四舍五入并截断到 0..255。
/// @param value 输入值。
/// @return 返回 0..255 的字节值。
static uint8_t QCBlindAttackClampByte(double value) {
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

/// 读取 CGImage 为 RGBA8 像素（透明区域按白底合成，alpha 置 255）。
/// @param image 输入图像，不能为 NULL。
/// @param outWidth 接收宽度。
/// @param outHeight 接收高度。
/// @param error 失败时写入错误对象。
/// @return 返回 malloc 分配的 RGBA 缓冲区（调用方 free）；失败返回 NULL。
static uint8_t *QCBlindAttackCopyRGBA(CGImageRef image,
                                      size_t *outWidth,
                                      size_t *outHeight,
                                      NSError **error) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCBlindAttackValidateSize(width, height, error)) {
        return NULL;
    }
    uint8_t *pixels = (uint8_t *)calloc(height, width * 4);
    if (!pixels) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorImageRead,
                                            @"攻击模拟失败：内存分配失败。");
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
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorImageRead,
                                            @"攻击模拟失败：无法创建位图上下文。");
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

/// 由 RGBA8 像素创建 CGImageRef。
/// @param pixels RGBA8 缓冲区，不能为 NULL。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param error 失败时写入错误对象。
/// @return 返回新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
static CGImageRef QCBlindAttackCreateImage(const uint8_t *pixels,
                                           size_t width,
                                           size_t height,
                                           NSError **error) {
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
    if (!image && error) {
        *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorImageWrite,
                                        @"攻击模拟失败：无法创建输出图像。");
    }
    return image;
}

/// 双线性缩放 RGBA 图像（对应 OpenCV INTER_LINEAR 像素中心映射）。
/// @param src 源像素缓冲区。
/// @param srcWidth 源宽度。
/// @param srcHeight 源高度。
/// @param dst 目标像素缓冲区，大小为 dstWidth * dstHeight * 4。
/// @param dstWidth 目标宽度。
/// @param dstHeight 目标高度。
static void QCBlindAttackResizeRGBA(const uint8_t *src,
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
                out[c] = QCBlindAttackClampByte(top * (1.0 - wy) + bottom * wy);
            }
            out[3] = 255;
        }
    }
}

/// 在源 RGBA 图像上双线性采样；越界返回黑色（alpha = 255）。
/// @param src 源像素缓冲区。
/// @param width 源宽度。
/// @param height 源高度。
/// @param sx 源横坐标（浮点，像素中心为整数）。
/// @param sy 源纵坐标（浮点，像素中心为整数）。
/// @param outPixel 接收 4 字节 RGBA。
static void QCBlindAttackSampleRGBA(const uint8_t *src,
                                    size_t width,
                                    size_t height,
                                    double sx,
                                    double sy,
                                    uint8_t outPixel[4]) {
    if (sx < -0.5 || sy < -0.5 || sx > (double)width - 0.5 || sy > (double)height - 0.5) {
        outPixel[0] = 0;
        outPixel[1] = 0;
        outPixel[2] = 0;
        outPixel[3] = 255;
        return;
    }
    if (sx < 0.0) {
        sx = 0.0;
    }
    if (sy < 0.0) {
        sy = 0.0;
    }
    if (sx > (double)(width - 1)) {
        sx = (double)(width - 1);
    }
    if (sy > (double)(height - 1)) {
        sy = (double)(height - 1);
    }
    size_t x0 = (size_t)floor(sx);
    size_t y0 = (size_t)floor(sy);
    size_t x1 = MIN(x0 + 1, width - 1);
    size_t y1 = MIN(y0 + 1, height - 1);
    double wx = sx - (double)x0;
    double wy = sy - (double)y0;
    const uint8_t *p00 = src + (y0 * width + x0) * 4;
    const uint8_t *p01 = src + (y0 * width + x1) * 4;
    const uint8_t *p10 = src + (y1 * width + x0) * 4;
    const uint8_t *p11 = src + (y1 * width + x1) * 4;
    for (int c = 0; c < 3; c++) {
        double top = p00[c] * (1.0 - wx) + p01[c] * wx;
        double bottom = p10[c] * (1.0 - wx) + p11[c] * wx;
        outPixel[c] = QCBlindAttackClampByte(top * (1.0 - wy) + bottom * wy);
    }
    outPixel[3] = 255;
}

/// 将归一化区域转换为像素裁剪坐标并按图像边界截断。
/// @param normalizedRect 归一化区域 (x, y, width, height)。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param outX1 接收左边界。
/// @param outY1 接收上边界。
/// @param outX2 接收右边界（不含）。
/// @param outY2 接收下边界（不含）。
/// @param error 区域非法时写入错误对象。
/// @return 合法返回 YES；否则返回 NO。
static BOOL QCBlindAttackNormalizedRectToPixels(CGRect normalizedRect,
                                                size_t width,
                                                size_t height,
                                                size_t *outX1,
                                                size_t *outY1,
                                                size_t *outX2,
                                                size_t *outY2,
                                                NSError **error) {
    double nx = (double)CGRectGetMinX(normalizedRect);
    double ny = (double)CGRectGetMinY(normalizedRect);
    double nw = (double)CGRectGetWidth(normalizedRect);
    double nh = (double)CGRectGetHeight(normalizedRect);
    if (!isfinite(nx) || !isfinite(ny) || !isfinite(nw) || !isfinite(nh) ||
        nx < 0.0 || ny < 0.0 || nw <= 0.0 || nh <= 0.0 ||
        nx + nw > 1.000001 || ny + nh > 1.000001) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"攻击模拟失败：归一化区域需满足 x/y/width/height 均在 0..1 且不越界。");
        }
        return NO;
    }
    long long x1 = (long long)((double)width * nx);
    long long y1 = (long long)((double)height * ny);
    long long x2 = (long long)((double)width * (nx + nw));
    long long y2 = (long long)((double)height * (ny + nh));
    if (x1 < 0) { x1 = 0; }
    if (y1 < 0) { y1 = 0; }
    if (x2 > (long long)width) { x2 = (long long)width; }
    if (y2 > (long long)height) { y2 = (long long)height; }
    if (x2 <= x1 || y2 <= y1) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"攻击模拟失败：归一化区域转换后为空。");
        }
        return NO;
    }
    *outX1 = (size_t)x1;
    *outY1 = (size_t)y1;
    *outX2 = (size_t)x2;
    *outY2 = (size_t)y2;
    return YES;
}

/// 确定性 64 位随机数混合（splitmix64）。
/// @param x 输入值。
/// @return 返回混合后的值。
static uint64_t QCBlindAttackMix64(uint64_t x) {
    x += 0x9E3779B97F4A7C15ULL;
    x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ULL;
    x = (x ^ (x >> 27)) * 0x94D049BB133111EBULL;
    return x ^ (x >> 31);
}

/// 生成下一个 [0, 1) 区间的确定性随机浮点数。
/// @param state 随机状态。
/// @return 返回 [0, 1) 浮点数。
static double QCBlindAttackNextUnit(uint64_t *state) {
    *state = QCBlindAttackMix64(*state + 0x9E3779B97F4A7C15ULL);
    return (double)(*state >> 11) * (1.0 / 9007199254740992.0);
}

#pragma mark - 裁剪与缩放

/// 按裁剪结果创建新图像，可选择缩放。
/// @param src 源像素。
/// @param width 源宽度。
/// @param height 源高度。
/// @param x1 裁剪左边界。
/// @param y1 裁剪上边界。
/// @param x2 裁剪右边界（不含）。
/// @param y2 裁剪下边界（不含）。
/// @param scale 缩放倍数（1 表示不缩放）。
/// @param error 失败时写入错误对象。
/// @return 返回新图像；失败返回 NULL。
/// 签名标注 CF_RETURNS_RETAINED：函数名不含 Create，但语义为 Create 契约（+1 所有权），
/// 显式声明可让静态分析器按正确契约跟踪，消除对 output 的泄漏误报。
static CGImageRef QCBlindAttackCropAndScale(const uint8_t *src,
                                            size_t width,
                                            size_t height,
                                            size_t x1,
                                            size_t y1,
                                            size_t x2,
                                            size_t y2,
                                            double scale,
                                            NSError **error) CF_RETURNS_RETAINED {
    size_t cropWidth = x2 - x1;
    size_t cropHeight = y2 - y1;
    uint8_t *crop = (uint8_t *)malloc(cropWidth * cropHeight * 4);
    if (!crop) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorImageRead,
                                            @"裁剪攻击失败：内存分配失败。");
        }
        return NULL;
    }
    for (size_t y = 0; y < cropHeight; y++) {
        memcpy(crop + y * cropWidth * 4,
               src + ((y + y1) * width + x1) * 4,
               cropWidth * 4);
    }
    CGImageRef output = NULL;
    double resolvedScale = (isfinite(scale) && scale > 0.0) ? scale : 1.0;
    if (fabs(resolvedScale - 1.0) < 1e-9) {
        output = QCBlindAttackCreateImage(crop, cropWidth, cropHeight, error);
    } else {
        double fw = (double)cropWidth * resolvedScale;
        double fh = (double)cropHeight * resolvedScale;
        if (!isfinite(fw) || !isfinite(fh) || fw > (double)QCBlindAttackMaxSide || fh > (double)QCBlindAttackMaxSide) {
            if (error) {
                *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                                @"缩放攻击失败：输出尺寸需在 1..16384。");
            }
        } else {
            size_t dstWidth = (size_t)MAX(1.0, floor(fw + 0.5));
            size_t dstHeight = (size_t)MAX(1.0, floor(fh + 0.5));
            if (dstWidth * dstHeight > (size_t)QCBlindAttackMaxPixels) {
                if (error) {
                    *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                                    @"缩放攻击失败：输出像素数超出上限。");
                }
            } else {
                uint8_t *resized = (uint8_t *)malloc(dstWidth * dstHeight * 4);
                if (!resized) {
                    if (error) {
                        *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorImageRead,
                                                        @"缩放攻击失败：内存分配失败。");
                    }
                } else {
                    QCBlindAttackResizeRGBA(crop, cropWidth, cropHeight, resized, dstWidth, dstHeight);
                    output = QCBlindAttackCreateImage(resized, dstWidth, dstHeight, error);
                    free(resized);
                }
            }
        }
    }
    free(crop);
    return output;
}

CGImageRef QCBlindWatermarkAttackCrop(CGImageRef image,
                                      CGRect normalizedRect,
                                      double scale,
                                      NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorNilImage,
                                            @"裁剪攻击失败：输入图像为空。");
        }
        return NULL;
    }
    size_t width = 0;
    size_t height = 0;
    uint8_t *pixels = QCBlindAttackCopyRGBA(image, &width, &height, error);
    if (!pixels) {
        return NULL;
    }
    size_t x1 = 0;
    size_t y1 = 0;
    size_t x2 = 0;
    size_t y2 = 0;
    if (!QCBlindAttackNormalizedRectToPixels(normalizedRect, width, height, &x1, &y1, &x2, &y2, error)) {
        free(pixels);
        return NULL;
    }
    CGImageRef output = QCBlindAttackCropAndScale(pixels, width, height, x1, y1, x2, y2, scale, error);
    free(pixels);
    return output;
}

CGImageRef QCBlindWatermarkAttackCropPixels(CGImageRef image,
                                            CGRect pixelRect,
                                            double scale,
                                            NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorNilImage,
                                            @"裁剪攻击失败：输入图像为空。");
        }
        return NULL;
    }
    size_t width = 0;
    size_t height = 0;
    uint8_t *pixels = QCBlindAttackCopyRGBA(image, &width, &height, error);
    if (!pixels) {
        return NULL;
    }
    double rx = (double)CGRectGetMinX(pixelRect);
    double ry = (double)CGRectGetMinY(pixelRect);
    double rw = (double)CGRectGetWidth(pixelRect);
    double rh = (double)CGRectGetHeight(pixelRect);
    if (!isfinite(rx) || !isfinite(ry) || !isfinite(rw) || !isfinite(rh) ||
        rx < 0.0 || ry < 0.0 || rw <= 0.0 || rh <= 0.0 ||
        rx >= (double)width || ry >= (double)height) {
        free(pixels);
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"裁剪攻击失败：像素矩形非法或超出图像范围。");
        }
        return NULL;
    }
    size_t x1 = (size_t)rx;
    size_t y1 = (size_t)ry;
    size_t x2 = (size_t)MIN((double)width, rx + rw);
    size_t y2 = (size_t)MIN((double)height, ry + rh);
    if (x2 <= x1 || y2 <= y1) {
        free(pixels);
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"裁剪攻击失败：像素矩形为空。");
        }
        return NULL;
    }
    CGImageRef output = QCBlindAttackCropAndScale(pixels, width, height, x1, y1, x2, y2, scale, error);
    free(pixels);
    return output;
}

CGImageRef QCBlindWatermarkAttackResize(CGImageRef image,
                                        NSInteger width,
                                        NSInteger height,
                                        NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorNilImage,
                                            @"缩放攻击失败：输入图像为空。");
        }
        return NULL;
    }
    if (width <= 0 || height <= 0 || width > QCBlindAttackMaxSide || height > QCBlindAttackMaxSide ||
        (size_t)width * (size_t)height > (size_t)QCBlindAttackMaxPixels) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"缩放攻击失败：输出宽高需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    size_t srcWidth = 0;
    size_t srcHeight = 0;
    uint8_t *src = QCBlindAttackCopyRGBA(image, &srcWidth, &srcHeight, error);
    if (!src) {
        return NULL;
    }
    size_t dstWidth = (size_t)width;
    size_t dstHeight = (size_t)height;
    if (srcWidth == dstWidth && srcHeight == dstHeight) {
        CGImageRef output = QCBlindAttackCreateImage(src, srcWidth, srcHeight, error);
        free(src);
        return output;
    }
    uint8_t *dst = (uint8_t *)malloc(dstWidth * dstHeight * 4);
    if (!dst) {
        free(src);
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorImageRead,
                                            @"缩放攻击失败：内存分配失败。");
        }
        return NULL;
    }
    QCBlindAttackResizeRGBA(src, srcWidth, srcHeight, dst, dstWidth, dstHeight);
    free(src);
    CGImageRef output = QCBlindAttackCreateImage(dst, dstWidth, dstHeight, error);
    free(dst);
    return output;
}

#pragma mark - 像素攻击

CGImageRef QCBlindWatermarkAttackBright(CGImageRef image,
                                        double ratio,
                                        NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorNilImage,
                                            @"亮度攻击失败：输入图像为空。");
        }
        return NULL;
    }
    if (!isfinite(ratio) || ratio <= 0.0) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"亮度攻击失败：ratio 必须大于 0。");
        }
        return NULL;
    }
    size_t width = 0;
    size_t height = 0;
    uint8_t *pixels = QCBlindAttackCopyRGBA(image, &width, &height, error);
    if (!pixels) {
        return NULL;
    }
    size_t count = width * height;
    for (size_t i = 0; i < count; i++) {
        uint8_t *p = pixels + i * 4;
        p[0] = QCBlindAttackClampByte((double)p[0] * ratio);
        p[1] = QCBlindAttackClampByte((double)p[1] * ratio);
        p[2] = QCBlindAttackClampByte((double)p[2] * ratio);
        p[3] = 255;
    }
    CGImageRef output = QCBlindAttackCreateImage(pixels, width, height, error);
    free(pixels);
    return output;
}

CGImageRef QCBlindWatermarkAttackShelter(CGImageRef image,
                                         double ratio,
                                         NSInteger count,
                                         uint64_t seed,
                                         NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorNilImage,
                                            @"遮挡攻击失败：输入图像为空。");
        }
        return NULL;
    }
    if (!isfinite(ratio) || ratio <= 0.0 || ratio >= 1.0 || count <= 0) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"遮挡攻击失败：ratio 需在 (0, 1)，count 必须大于 0。");
        }
        return NULL;
    }
    size_t width = 0;
    size_t height = 0;
    uint8_t *pixels = QCBlindAttackCopyRGBA(image, &width, &height, error);
    if (!pixels) {
        return NULL;
    }
    uint64_t state = QCBlindAttackMix64(seed ^ 0x5348454C544552ULL);
    for (NSInteger i = 0; i < count; i++) {
        double ty = QCBlindAttackNextUnit(&state) * (1.0 - ratio);
        size_t y1 = (size_t)(ty * (double)height);
        size_t y2 = (size_t)((ty + ratio) * (double)height);
        double tx = QCBlindAttackNextUnit(&state) * (1.0 - ratio);
        size_t x1 = (size_t)(tx * (double)width);
        size_t x2 = (size_t)((tx + ratio) * (double)width);
        if (y2 > height) { y2 = height; }
        if (x2 > width) { x2 = width; }
        for (size_t y = y1; y < y2; y++) {
            uint8_t *row = pixels + (y * width + x1) * 4;
            for (size_t x = x1; x < x2; x++) {
                row[0] = 255;
                row[1] = 255;
                row[2] = 255;
                row[3] = 255;
                row += 4;
            }
        }
    }
    CGImageRef output = QCBlindAttackCreateImage(pixels, width, height, error);
    free(pixels);
    return output;
}

CGImageRef QCBlindWatermarkAttackSaltPepper(CGImageRef image,
                                            double ratio,
                                            uint64_t seed,
                                            NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorNilImage,
                                            @"椒盐攻击失败：输入图像为空。");
        }
        return NULL;
    }
    if (!isfinite(ratio) || ratio < 0.0 || ratio > 1.0) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"椒盐攻击失败：ratio 需在 0..1。");
        }
        return NULL;
    }
    size_t width = 0;
    size_t height = 0;
    uint8_t *pixels = QCBlindAttackCopyRGBA(image, &width, &height, error);
    if (!pixels) {
        return NULL;
    }
    uint64_t state = QCBlindAttackMix64(seed ^ 0x53414C5450455050ULL);
    for (size_t y = 0; y < height; y++) {
        uint8_t *row = pixels + y * width * 4;
        for (size_t x = 0; x < width; x++) {
            if (QCBlindAttackNextUnit(&state) < ratio) {
                row[0] = 255;
                row[1] = 255;
                row[2] = 255;
                row[3] = 255;
            }
            row += 4;
        }
    }
    CGImageRef output = QCBlindAttackCreateImage(pixels, width, height, error);
    free(pixels);
    return output;
}

CGImageRef QCBlindWatermarkAttackRotate(CGImageRef image,
                                        double angleDegrees,
                                        NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorNilImage,
                                            @"旋转攻击失败：输入图像为空。");
        }
        return NULL;
    }
    if (!isfinite(angleDegrees)) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"旋转攻击失败：旋转角度非法。");
        }
        return NULL;
    }
    size_t width = 0;
    size_t height = 0;
    uint8_t *src = QCBlindAttackCopyRGBA(image, &width, &height, error);
    if (!src) {
        return NULL;
    }
    double normalized = fmod(angleDegrees, 360.0);
    if (normalized < 0.0) {
        normalized += 360.0;
    }
    if (normalized < 1e-9 || fabs(normalized - 360.0) < 1e-9) {
        CGImageRef output = QCBlindAttackCreateImage(src, width, height, error);
        free(src);
        return output;
    }
    uint8_t *dst = (uint8_t *)malloc(width * height * 4);
    if (!dst) {
        free(src);
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorImageRead,
                                            @"旋转攻击失败：内存分配失败。");
        }
        return NULL;
    }
    const double pi = 3.14159265358979323846;
    double radians = normalized * pi / 180.0;
    double cosine = cos(radians);
    double sine = sin(radians);
    double cx = (double)width * 0.5;
    double cy = (double)height * 0.5;
    for (size_t y = 0; y < height; y++) {
        for (size_t x = 0; x < width; x++) {
            double dx = (double)x + 0.5 - cx;
            double dy = (double)y + 0.5 - cy;
            double sx = cosine * dx - sine * dy + cx - 0.5;
            double sy = sine * dx + cosine * dy + cy - 0.5;
            uint8_t pixel[4];
            QCBlindAttackSampleRGBA(src, width, height, sx, sy, pixel);
            memcpy(dst + (y * width + x) * 4, pixel, 4);
        }
    }
    free(src);
    CGImageRef output = QCBlindAttackCreateImage(dst, width, height, error);
    free(dst);
    return output;
}

#pragma mark - 裁剪（旧版兼容）

CGImageRef QCBlindWatermarkAttackCutHeight(CGImageRef image,
                                           double ratio,
                                           NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorNilImage,
                                            @"纵向裁剪攻击失败：输入图像为空。");
        }
        return NULL;
    }
    if (!isfinite(ratio) || ratio <= 0.0 || ratio > 1.0) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"纵向裁剪攻击失败：ratio 需在 (0, 1]。");
        }
        return NULL;
    }
    size_t width = 0;
    size_t height = 0;
    uint8_t *pixels = QCBlindAttackCopyRGBA(image, &width, &height, error);
    if (!pixels) {
        return NULL;
    }
    size_t keepHeight = (size_t)((double)height * ratio);
    if (keepHeight == 0) {
        keepHeight = 1;
    }
    if (keepHeight > height) {
        keepHeight = height;
    }
    CGImageRef output = QCBlindAttackCropAndScale(pixels, width, height, 0, 0, width, keepHeight, 1.0, error);
    free(pixels);
    return output;
}

CGImageRef QCBlindWatermarkAttackCutWidth(CGImageRef image,
                                          double ratio,
                                          NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorNilImage,
                                            @"横向裁剪攻击失败：输入图像为空。");
        }
        return NULL;
    }
    if (!isfinite(ratio) || ratio <= 0.0 || ratio > 1.0) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"横向裁剪攻击失败：ratio 需在 (0, 1]。");
        }
        return NULL;
    }
    size_t width = 0;
    size_t height = 0;
    uint8_t *pixels = QCBlindAttackCopyRGBA(image, &width, &height, error);
    if (!pixels) {
        return NULL;
    }
    size_t keepWidth = (size_t)((double)width * ratio);
    if (keepWidth == 0) {
        keepWidth = 1;
    }
    if (keepWidth > width) {
        keepWidth = width;
    }
    CGImageRef output = QCBlindAttackCropAndScale(pixels, width, height, 0, 0, keepWidth, height, 1.0, error);
    free(pixels);
    return output;
}

CGImageRef QCBlindWatermarkAttackCutScreenshot(CGImageRef image,
                                               CGRect normalizedRect,
                                               double resizeRatio,
                                               NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorNilImage,
                                            @"截屏攻击失败：输入图像为空。");
        }
        return NULL;
    }
    size_t width = 0;
    size_t height = 0;
    uint8_t *pixels = QCBlindAttackCopyRGBA(image, &width, &height, error);
    if (!pixels) {
        return NULL;
    }
    size_t x1 = 0;
    size_t y1 = 0;
    size_t x2 = 0;
    size_t y2 = 0;
    if (!QCBlindAttackNormalizedRectToPixels(normalizedRect, width, height, &x1, &y1, &x2, &y2, error)) {
        free(pixels);
        return NULL;
    }
    // 与 att.cut_att 一致：保留区域外的部分填白。
    for (size_t y = 0; y < height; y++) {
        for (size_t x = 0; x < width; x++) {
            if (y >= y1 && y < y2 && x >= x1 && x < x2) {
                continue;
            }
            uint8_t *p = pixels + (y * width + x) * 4;
            p[0] = 255;
            p[1] = 255;
            p[2] = 255;
            p[3] = 255;
        }
    }
    double ratio = (isfinite(resizeRatio) && resizeRatio > 0.0) ? resizeRatio : 1.0;
    if (fabs(ratio - 1.0) < 1e-9) {
        CGImageRef output = QCBlindAttackCreateImage(pixels, width, height, error);
        free(pixels);
        return output;
    }
    size_t smallWidth = (size_t)((double)width * ratio);
    size_t smallHeight = (size_t)((double)height * ratio);
    if (smallWidth == 0) { smallWidth = 1; }
    if (smallHeight == 0) { smallHeight = 1; }
    if (smallWidth > QCBlindAttackMaxSide || smallHeight > QCBlindAttackMaxSide ||
        smallWidth * smallHeight > (size_t)QCBlindAttackMaxPixels) {
        free(pixels);
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"截屏攻击失败：缩放后尺寸非法。");
        }
        return NULL;
    }
    uint8_t *small = (uint8_t *)malloc(smallWidth * smallHeight * 4);
    uint8_t *restored = (uint8_t *)malloc(width * height * 4);
    if (!small || !restored) {
        free(small);
        free(restored);
        free(pixels);
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorImageRead,
                                            @"截屏攻击失败：内存分配失败。");
        }
        return NULL;
    }
    QCBlindAttackResizeRGBA(pixels, width, height, small, smallWidth, smallHeight);
    QCBlindAttackResizeRGBA(small, smallWidth, smallHeight, restored, width, height);
    free(small);
    free(pixels);
    CGImageRef output = QCBlindAttackCreateImage(restored, width, height, error);
    free(restored);
    return output;
}

CGImageRef QCBlindWatermarkAttackPadToSize(CGImageRef image,
                                           NSInteger width,
                                           NSInteger height,
                                           NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorNilImage,
                                            @"反裁剪攻击失败：输入图像为空。");
        }
        return NULL;
    }
    if (width <= 0 || height <= 0 || width > QCBlindAttackMaxSide || height > QCBlindAttackMaxSide ||
        (size_t)width * (size_t)height > (size_t)QCBlindAttackMaxPixels) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"反裁剪攻击失败：目标宽高需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    size_t srcWidth = 0;
    size_t srcHeight = 0;
    uint8_t *src = QCBlindAttackCopyRGBA(image, &srcWidth, &srcHeight, error);
    if (!src) {
        return NULL;
    }
    size_t dstWidth = (size_t)width;
    size_t dstHeight = (size_t)height;
    if (srcWidth > dstWidth || srcHeight > dstHeight) {
        free(src);
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"反裁剪攻击失败：输入图像不能大于目标尺寸。");
        }
        return NULL;
    }
    uint8_t *dst = (uint8_t *)malloc(dstWidth * dstHeight * 4);
    if (!dst) {
        free(src);
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorImageRead,
                                            @"反裁剪攻击失败：内存分配失败。");
        }
        return NULL;
    }
    memset(dst, 255, dstWidth * dstHeight * 4);
    for (size_t y = 0; y < srcHeight; y++) {
        memcpy(dst + y * dstWidth * 4, src + y * srcWidth * 4, srcWidth * 4);
    }
    free(src);
    CGImageRef output = QCBlindAttackCreateImage(dst, dstWidth, dstHeight, error);
    free(dst);
    return output;
}

CGImageRef QCBlindWatermarkAttackTileToSize(CGImageRef image,
                                            NSInteger width,
                                            NSInteger height,
                                            NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorNilImage,
                                            @"反裁剪攻击失败：输入图像为空。");
        }
        return NULL;
    }
    if (width <= 0 || height <= 0 || width > QCBlindAttackMaxSide || height > QCBlindAttackMaxSide ||
        (size_t)width * (size_t)height > (size_t)QCBlindAttackMaxPixels) {
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"反裁剪攻击失败：目标宽高需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    size_t srcWidth = 0;
    size_t srcHeight = 0;
    uint8_t *src = QCBlindAttackCopyRGBA(image, &srcWidth, &srcHeight, error);
    if (!src) {
        return NULL;
    }
    size_t dstWidth = (size_t)width;
    size_t dstHeight = (size_t)height;
    if (srcWidth > dstWidth || srcHeight > dstHeight) {
        free(src);
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorInvalidArgument,
                                            @"反裁剪攻击失败：输入图像不能大于目标尺寸。");
        }
        return NULL;
    }
    uint8_t *dst = (uint8_t *)malloc(dstWidth * dstHeight * 4);
    if (!dst) {
        free(src);
        if (error) {
            *error = QCBlindAttackMakeError(QCBlindWatermarkAttackErrorImageRead,
                                            @"反裁剪攻击失败：内存分配失败。");
        }
        return NULL;
    }
    for (size_t y = 0; y < dstHeight; y++) {
        const uint8_t *srcRow = src + (y % srcHeight) * srcWidth * 4;
        uint8_t *dstRow = dst + y * dstWidth * 4;
        for (size_t x = 0; x < dstWidth; x++) {
            memcpy(dstRow + x * 4, srcRow + (x % srcWidth) * 4, 4);
        }
    }
    free(src);
    CGImageRef output = QCBlindAttackCreateImage(dst, dstWidth, dstHeight, error);
    free(dst);
    return output;
}