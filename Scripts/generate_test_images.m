//
//  generate_test_images.m
//  QcoreScanKit
//
//  生成 TestImages/QR/ 下的测试专用二维码图片与 manifest.json。
//  覆盖基础编解码、反色/镜像/旋转、透视/曲面、遮挡/污损/阴影、模糊、
//  反光、褶皱、远距离小码、多码、EXIF/JPEG 以及负样本场景。
//
//  编译与运行示例（需先构建 QCore Framework）：
//    xcodebuild -project QcoreScanKit.xcodeproj -scheme QCore -configuration Debug \
//      -destination 'platform=macOS' -derivedDataPath /tmp/qcore-build build
//    clang -fobjc-arc -fmodules -isysroot "$(xcrun --show-sdk-path)" \
//      -F /tmp/qcore-build/Build/Products/Debug -framework QCore \
//      -I QcoreScanKit/Classes/Core/Public -I QcoreScanKit/Classes/Core/Geom \
//      -I QcoreScanKit/Classes/Core/ImageProc -I QcoreScanKit/Classes/Core/Decoder \
//      -I QcoreScanKit/Classes/Core/Detector \
//      -framework Foundation -framework CoreGraphics -framework ImageIO \
//      -o /tmp/generate_test_images Scripts/generate_test_images.m
//    /tmp/generate_test_images TestImages/QR
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import "QCQR.h"
#import "QCQRCodec.h"
#import "QCGeom.h"

#pragma mark - 数据结构

/// 8 位灰度图缓冲。
typedef struct {
    int w;
    int h;
    uint8_t *pix;
} QCGrayBuf;

static uint8_t *QCGrayBufCreate(int w, int h, uint8_t fill) {
    uint8_t *pix = (uint8_t *)malloc((size_t)w * (size_t)h);
    if (pix == NULL) { return NULL; }
    memset(pix, fill, (size_t)w * (size_t)h);
    return pix;
}

#pragma mark - 图片写出

/// 将灰度缓冲写出为 PNG 文件。
static BOOL QCWriteGrayPNG(NSString *path, const uint8_t *pix, int w, int h) {
    if (pix == NULL || w <= 0 || h <= 0) { return NO; }
    NSData *data = [NSData dataWithBytes:pix length:(NSUInteger)w * (NSUInteger)h];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    if (provider == NULL) { return NO; }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    CGImageRef image = CGImageCreate((size_t)w, (size_t)h, 8, 8, (size_t)w, cs,
                                     (CGBitmapInfo)kCGImageAlphaNone, provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(cs);
    CGDataProviderRelease(provider);
    if (image == NULL) { return NO; }
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
    if (dest == NULL) { CGImageRelease(image); return NO; }
    CGImageDestinationAddImage(dest, image, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(image);
    return ok;
}

/// 将 RGB 缓冲写出为 PNG 文件。
static BOOL QCWriteRGBPNG(NSString *path, const uint8_t *rgb, int w, int h) {
    if (rgb == NULL || w <= 0 || h <= 0) { return NO; }
    NSData *data = [NSData dataWithBytes:rgb length:(NSUInteger)w * (NSUInteger)h * 3];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    if (provider == NULL) { return NO; }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = CGImageCreate((size_t)w, (size_t)h, 8, 24, (size_t)w * 3, cs,
                                     (CGBitmapInfo)kCGImageAlphaNone, provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(cs);
    CGDataProviderRelease(provider);
    if (image == NULL) { return NO; }
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
    if (dest == NULL) { CGImageRelease(image); return NO; }
    CGImageDestinationAddImage(dest, image, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(image);
    return ok;
}

/// 将灰度缓冲写出为 JPEG 文件，可选写入 EXIF Orientation 与压缩质量。
static BOOL QCWriteGrayJPEG(NSString *path, const uint8_t *pix, int w, int h,
                            double quality, int orientation) {
    if (pix == NULL || w <= 0 || h <= 0) { return NO; }
    NSData *data = [NSData dataWithBytes:pix length:(NSUInteger)w * (NSUInteger)h];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    if (provider == NULL) { return NO; }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    CGImageRef image = CGImageCreate((size_t)w, (size_t)h, 8, 8, (size_t)w, cs,
                                     (CGBitmapInfo)kCGImageAlphaNone, provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(cs);
    CGDataProviderRelease(provider);
    if (image == NULL) { return NO; }
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.jpeg"), 1, NULL);
    if (dest == NULL) { CGImageRelease(image); return NO; }
    NSMutableDictionary *props = [NSMutableDictionary dictionary];
    props[(__bridge NSString *)kCGImageDestinationLossyCompressionQuality] = @(quality);
    if (orientation >= 1 && orientation <= 8) {
        props[(__bridge NSString *)kCGImagePropertyOrientation] = @(orientation);
    }
    CGImageDestinationAddImage(dest, image, (__bridge CFDictionaryRef)props);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(image);
    return ok;
}

#pragma mark - 二维码矩阵

/// 使用公开生成 API 生成指定版本的二维码模块矩阵（行优先，1 = 深色模块）。
static uint8_t *QCMakeMatrix(NSString *payload, int version, QCQRErrorCorrectionLevel ecl, int *outDim) {
    int dim = 17 + 4 * version;
    QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
    opts.version = version;
    opts.errorCorrectionLevel = ecl;
    opts.quietZone = 4;
    opts.pixelSize = dim + 8;
    NSError *err = nil;
    CGImageRef image = QCQRCreateImage(payload, &opts, &err);
    if (image == NULL) {
        fprintf(stderr, "生成矩阵失败 v=%d: %s\n", version, err.localizedDescription.UTF8String ?: "unknown");
        return NULL;
    }
    QCGrayImage *gray = [QCGrayImage imageFromCGImage:image mode:QCChannelLuma];
    CGImageRelease(image);
    if (gray.width != dim + 8 || gray.height != dim + 8 || gray.pix == NULL) {
        fprintf(stderr, "生成矩阵尺寸异常 v=%d: %dx%d\n", version, gray.width, gray.height);
        return NULL;
    }
    uint8_t *mat = (uint8_t *)calloc((size_t)dim * (size_t)dim, 1);
    for (int r = 0; r < dim; r++) {
        for (int c = 0; c < dim; c++) {
            uint8_t v = gray.pix[(size_t)(r + 4) * (size_t)gray.width + (size_t)(c + 4)];
            mat[(size_t)r * (size_t)dim + (size_t)c] = v < 128 ? 1 : 0;
        }
    }
    if (outDim) { *outDim = dim; }
    return mat;
}

#pragma mark - 渲染辅助

/// 将单模块平面二维码绘制到灰度缓冲指定位置（整数像素模块，清晰无抗锯齿）。
static void QCDrawPlanarBlock(uint8_t *pix, int w, int h, const uint8_t *mat, int dim,
                              int ox, int oy, int ms, uint8_t bg, uint8_t fg) {
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            int dx = x - ox;
            int dy = y - oy;
            int u = dx >= 0 ? dx / ms : -1;
            int v = dy >= 0 ? dy / ms : -1;
            uint8_t val = bg;
            if (u >= 0 && u < dim && v >= 0 && v < dim && mat[(size_t)v * (size_t)dim + (size_t)u]) {
                val = fg;
            }
            pix[(size_t)y * (size_t)w + (size_t)x] = val;
        }
    }
}

/// 将二维码矩阵叠加到已有灰度画布指定位置（只绘制深色模块，保留画布其余内容）。
static void QCDrawMatrixAt(uint8_t *pix, int w, int h, const uint8_t *mat, int dim,
                           int ox, int oy, int ms, uint8_t fg) {
    for (int v = 0; v < dim; v++) {
        for (int u = 0; u < dim; u++) {
            if (!mat[(size_t)v * (size_t)dim + (size_t)u]) { continue; }
            int x0 = ox + u * ms;
            int y0 = oy + v * ms;
            for (int y = y0; y < y0 + ms; y++) {
                if (y < 0 || y >= h) { continue; }
                for (int x = x0; x < x0 + ms; x++) {
                    if (x >= 0 && x < w) {
                        pix[(size_t)y * (size_t)w + (size_t)x] = fg;
                    }
                }
            }
        }
    }
}

/// 渲染平面二维码（含 quiet 个模块宽度的静区），返回灰度缓冲。
static uint8_t *QCRenderPlanar(const uint8_t *mat, int dim, int ms, int quiet,
                               uint8_t bg, uint8_t fg, int *outW, int *outH) {
    int total = dim + 2 * quiet;
    int side = total * ms;
    uint8_t *pix = QCGrayBufCreate(side, side, bg);
    if (pix == NULL) { return NULL; }
    QCDrawPlanarBlock(pix, side, side, mat, dim, quiet * ms, quiet * ms, ms, bg, fg);
    if (outW) { *outW = side; }
    if (outH) { *outH = side; }
    return pix;
}

/// 通过逆映射渲染旋转后的二维码（包含静区），使用 2x2 超采样抗锯齿。
static uint8_t *QCRenderRotated(const uint8_t *mat, int dim, int quiet, int ms, double degrees,
                                int canvasSide, uint8_t bg, uint8_t fg, int *outW, int *outH) {
    int total = dim + 2 * quiet;
    double span = (double)total * (double)ms;
    double cx = (double)canvasSide * 0.5;
    double cy = (double)canvasSide * 0.5;
    double theta = degrees * M_PI / 180.0;
    double cs = cos(theta), sn = sin(theta);
    double hs = span * 0.5;
    QCPoint src[4] = {
        QCPointMake(0, 0), QCPointMake((double)total, 0),
        QCPointMake((double)total, (double)total), QCPointMake(0, (double)total)
    };
    QCPoint local[4] = {
        QCPointMake(-hs, -hs), QCPointMake(hs, -hs),
        QCPointMake(hs, hs), QCPointMake(-hs, hs)
    };
    QCPoint dst[4];
    for (int i = 0; i < 4; i++) {
        dst[i] = QCPointMake(cx + local[i].x * cs - local[i].y * sn,
                             cy + local[i].x * sn + local[i].y * cs);
    }
    QCQuad imageQuad = QCQuadMake(dst[0], dst[1], dst[2], dst[3]);
    QCQuad srcQuad = QCQuadMake(src[0], src[1], src[2], src[3]);
    QCTransform inv;
    if (!QCTransformGeneral(imageQuad, srcQuad, &inv)) { return NULL; }
    uint8_t *pix = QCGrayBufCreate(canvasSide, canvasSide, bg);
    if (pix == NULL) { return NULL; }
    for (int y = 0; y < canvasSide; y++) {
        for (int x = 0; x < canvasSide; x++) {
            int dark = 0;
            for (int sy = 0; sy < 2; sy++) {
                for (int sx = 0; sx < 2; sx++) {
                    QCPoint uv = QCTransformProject(inv, (double)x + 0.25 + 0.5 * sx,
                                                    (double)y + 0.25 + 0.5 * sy);
                    int mu = (int)floor(uv.x) - quiet;
                    int mv = (int)floor(uv.y) - quiet;
                    if (mu >= 0 && mu < dim && mv >= 0 && mv < dim &&
                        mat[(size_t)mv * (size_t)dim + (size_t)mu]) {
                        dark++;
                    }
                }
            }
            double v = bg;
            if (dark > 0) {
                v = ((double)dark * (double)fg + (double)(4 - dark) * (double)bg) / 4.0;
            }
            pix[(size_t)y * (size_t)canvasSide + (size_t)x] = (uint8_t)lrint(v);
        }
    }
    if (outW) { *outW = canvasSide; }
    if (outH) { *outH = canvasSide; }
    return pix;
}

/// 渲染透视梯形二维码：QR 矩阵四角映射到 imageQuad，外部保持白色静区。
static uint8_t *QCRenderProjective(const uint8_t *mat, int dim, int w, int h,
                                   QCQuad imageQuad, uint8_t bg, uint8_t fg) {
    QCQuad src = QCQuadMake(QCPointMake(0, 0), QCPointMake((double)dim, 0),
                            QCPointMake((double)dim, (double)dim), QCPointMake(0, (double)dim));
    QCTransform inv;
    if (!QCTransformGeneral(imageQuad, src, &inv)) { return NULL; }
    uint8_t *pix = QCGrayBufCreate(w, h, bg);
    if (pix == NULL) { return NULL; }
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            int dark = 0;
            for (int sy = 0; sy < 2; sy++) {
                for (int sx = 0; sx < 2; sx++) {
                    QCPoint uv = QCTransformProject(inv, (double)x + 0.25 + 0.5 * sx,
                                                    (double)y + 0.25 + 0.5 * sy);
                    int mu = (int)floor(uv.x);
                    int mv = (int)floor(uv.y);
                    if (mu >= 0 && mu < dim && mv >= 0 && mv < dim &&
                        mat[(size_t)mv * (size_t)dim + (size_t)mu]) {
                        dark++;
                    }
                }
            }
            if (dark > 0) {
                pix[(size_t)y * (size_t)w + (size_t)x] =
                    (uint8_t)lrint(((double)dark * (double)fg + (double)(4 - dark) * (double)bg) / 4.0);
            }
        }
    }
    return pix;
}

/// 渲染抛物弯曲边缘的曲面二维码（模拟纸张弯曲，无折痕阴影）。
static uint8_t *QCRenderCurved(const uint8_t *mat, int dim, int w, int h, int ms,
                               double bowPx, uint8_t bg, uint8_t fg) {
    uint8_t *pix = QCGrayBufCreate(w, h, bg);
    if (pix == NULL) { return NULL; }
    double qrSpan = (double)dim * (double)ms;
    double padX = ((double)w - qrSpan) * 0.5;
    double padY = ((double)h - qrSpan) * 0.5;
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            double nx = ((double)x - padX) / qrSpan;
            double ny = ((double)y - padY) / qrSpan;
            double dx = bowPx * sin(M_PI * ny);
            double dy = bowPx * sin(M_PI * nx);
            int mu = (int)floor(((double)x - dx - padX) / (double)ms);
            int mv = (int)floor(((double)y - dy - padY) / (double)ms);
            if (mu >= 0 && mu < dim && mv >= 0 && mv < dim &&
                mat[(size_t)mv * (size_t)dim + (size_t)mu]) {
                pix[(size_t)y * (size_t)w + (size_t)x] = fg;
            }
        }
    }
    return pix;
}

/// 渲染带正弦褶皱与折痕阴影的二维码（与 Tests/QCQRRobustnessTests.m 参数一致）。
static uint8_t *QCRenderWrinkle(const uint8_t *mat, int dim, double ms, int pad,
                                int canvasW, int canvasH, double amp, double creaseStrength) {
    uint8_t *pix = QCGrayBufCreate(canvasW, canvasH, 242);
    if (pix == NULL) { return NULL; }
    double ox = ((double)canvasW - (double)dim * ms) * 0.5;
    double oy = ((double)canvasH - (double)dim * ms) * 0.5;
    double foldV = (double)dim * 0.56;
    double creaseY = oy + foldV * ms;
    (void)pad;
    for (int y = 0; y < canvasH; y++) {
        for (int x = 0; x < canvasW; x++) {
            double u0 = ((double)x + 0.5 - ox) / ms;
            double v0 = ((double)y + 0.5 - oy) / ms;
            double u = u0 + amp * sin(2.0 * M_PI * v0 / (double)dim + 0.4) +
                       0.35 * amp * sin(4.0 * M_PI * v0 / (double)dim);
            double v = v0 + amp * sin(2.0 * M_PI * u0 / (double)dim + 0.9);
            if (v0 > foldV) {
                v += 0.04 * (v0 - foldV);
                u += 0.03 * (v0 - foldV);
            }
            int mu = (int)floor(u);
            int mv = (int)floor(v);
            uint8_t val = 242;
            if (mu >= 0 && mu < dim && mv >= 0 && mv < dim &&
                mat[(size_t)mv * (size_t)dim + (size_t)mu]) {
                val = 18;
            }
            double d = ((double)y - creaseY) / fmax(2.0, ms * 1.6);
            double crease = exp(-0.5 * d * d) * creaseStrength;
            double outv = (double)val * (1.0 - crease);
            if (outv < 0) { outv = 0; }
            pix[(size_t)y * (size_t)canvasW + (size_t)x] = (uint8_t)lrint(outv);
        }
    }
    return pix;
}

#pragma mark - 编辑算子

/// 填充矩形区域（坐标自动钳制）。
static void QCFillRect(uint8_t *pix, int w, int h, int x0, int y0, int x1, int y1, uint8_t value) {
    if (x0 < 0) { x0 = 0; }
    if (y0 < 0) { y0 = 0; }
    if (x1 > w) { x1 = w; }
    if (y1 > h) { y1 = h; }
    for (int y = y0; y < y1; y++) {
        memset(pix + (size_t)y * (size_t)w + (size_t)x0, value, (size_t)(x1 - x0));
    }
}

/// 对灰度图施加径向反光高光与洗白晕边。
static void QCApplyGlare(uint8_t *pix, int w, int h, double cx, double cy,
                         double rx, double ry, double coreFrac, double strength) {
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            double dx = ((double)x - cx) / rx;
            double dy = ((double)y - cy) / ry;
            double r = sqrt(dx * dx + dy * dy);
            if (r >= 1.0) { continue; }
            uint8_t *p = pix + (size_t)y * (size_t)w + (size_t)x;
            if (r <= coreFrac) {
                *p = 253;
            } else {
                double f = strength * (1.0 - (r - coreFrac) / (1.0 - coreFrac));
                double v = (double)(*p) * (1.0 - f) + 252.0 * f;
                if (v > 255.0) { v = 255.0; }
                *p = (uint8_t)lrint(v);
            }
        }
    }
}

/// 3x3 高斯模糊（核 [1 2 1] 可分离）。
static uint8_t *QCGrayBlur3x3(const uint8_t *src, int w, int h) {
    uint8_t *tmp = (uint8_t *)malloc((size_t)w * (size_t)h);
    uint8_t *dst = (uint8_t *)malloc((size_t)w * (size_t)h);
    if (tmp == NULL || dst == NULL) { free(tmp); free(dst); return NULL; }
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            int xm = x > 0 ? x - 1 : 0;
            int xp = x + 1 < w ? x + 1 : w - 1;
            int s = (int)src[(size_t)y * (size_t)w + (size_t)xm] +
                    2 * (int)src[(size_t)y * (size_t)w + (size_t)x] +
                    (int)src[(size_t)y * (size_t)w + (size_t)xp];
            tmp[(size_t)y * (size_t)w + (size_t)x] = (uint8_t)((s + 2) / 4);
        }
    }
    for (int y = 0; y < h; y++) {
        int ym = y > 0 ? y - 1 : 0;
        int yp = y + 1 < h ? y + 1 : h - 1;
        for (int x = 0; x < w; x++) {
            int s = (int)tmp[(size_t)ym * (size_t)w + (size_t)x] +
                    2 * (int)tmp[(size_t)y * (size_t)w + (size_t)x] +
                    (int)tmp[(size_t)yp * (size_t)w + (size_t)x];
            dst[(size_t)y * (size_t)w + (size_t)x] = (uint8_t)((s + 2) / 4);
        }
    }
    free(tmp);
    return dst;
}

/// 水平方向均值运动模糊（半径 radius，窗口 2*radius+1）。
static void QCMotionBlurHorizontal(uint8_t *pix, int w, int h, int radius) {
    uint8_t *tmp = (uint8_t *)malloc((size_t)w * (size_t)h);
    if (tmp == NULL) { return; }
    for (int y = 0; y < h; y++) {
        int sum = 0;
        int window = 2 * radius + 1;
        for (int x = -radius; x <= radius; x++) {
            int xx = x < 0 ? 0 : (x >= w ? w - 1 : x);
            sum += pix[(size_t)y * (size_t)w + (size_t)xx];
        }
        for (int x = 0; x < w; x++) {
            tmp[(size_t)y * (size_t)w + (size_t)x] = (uint8_t)(sum / window);
            int outX = x - radius;
            int inX = x + radius + 1;
            if (outX < 0) { outX = 0; }
            if (inX >= w) { inX = w - 1; }
            sum += (int)pix[(size_t)y * (size_t)w + (size_t)inX] -
                   (int)pix[(size_t)y * (size_t)w + (size_t)outX];
        }
    }
    memcpy(pix, tmp, (size_t)w * (size_t)h);
    free(tmp);
}

/// 确定性 LCG 噪声叠加；noiseRange 为 ±幅度。
static void QCAddNoise(uint8_t *pix, int w, int h, uint32_t seed, int noiseRange) {
    for (int i = 0; i < w * h; i++) {
        seed = seed * 1664525u + 1013904223u;
        int noise = (int)((seed >> 24) % (uint32_t)(2 * noiseRange + 1)) - noiseRange;
        int v = (int)pix[i] + noise;
        if (v < 0) { v = 0; }
        if (v > 255) { v = 255; }
        pix[i] = (uint8_t)v;
    }
}

/// 将小尺寸二维码渲染到画布中心（按小数模块尺寸采样，模拟远距离拍摄）。
static uint8_t *QCRenderSmallInCanvas(const uint8_t *mat, int dim, double moduleSize,
                                      int canvasW, int canvasH, uint8_t bg, uint8_t fg) {
    uint8_t *pix = QCGrayBufCreate(canvasW, canvasH, bg);
    if (pix == NULL) { return NULL; }
    double qrW = (double)dim * moduleSize;
    double ox = floor(((double)canvasW - qrW) * 0.5);
    double oy = floor(((double)canvasH - qrW) * 0.5);
    for (int y = 0; y < canvasH; y++) {
        int mv = (int)floor(((double)y + 0.5 - oy) / moduleSize);
        if (mv < 0 || mv >= dim) { continue; }
        for (int x = 0; x < canvasW; x++) {
            int mu = (int)floor(((double)x + 0.5 - ox) / moduleSize);
            if (mu >= 0 && mu < dim && mat[(size_t)mv * (size_t)dim + (size_t)mu]) {
                pix[(size_t)y * (size_t)canvasW + (size_t)x] = fg;
            }
        }
    }
    return pix;
}

/// 将小尺寸二维码渲染到画布指定中心位置（供多码小码场景复用）。
static void QCRenderSmallAt(uint8_t *pix, int canvasW, int canvasH,
                            const uint8_t *mat, int dim, double moduleSize,
                            double centerX, double centerY, uint8_t bg, uint8_t fg) {
    double qrW = (double)dim * moduleSize;
    double ox = floor(centerX - qrW * 0.5);
    double oy = floor(centerY - qrW * 0.5);
    (void)bg;
    for (int y = 0; y < canvasH; y++) {
        int mv = (int)floor(((double)y + 0.5 - oy) / moduleSize);
        if (mv < 0 || mv >= dim) { continue; }
        for (int x = 0; x < canvasW; x++) {
            int mu = (int)floor(((double)x + 0.5 - ox) / moduleSize);
            if (mu >= 0 && mu < dim && mat[(size_t)mv * (size_t)dim + (size_t)mu]) {
                pix[(size_t)y * (size_t)canvasW + (size_t)x] = fg;
            }
        }
    }
}

/// 生成指定尺寸、中心不透明遮挡的二维码。
static uint8_t *QCRenderOccluded(const uint8_t *mat, int dim, int ms, int quiet, int occModules,
                                 uint8_t fill, int *outW, int *outH) {
    int side = (dim + 2 * quiet) * ms;
    uint8_t *pix = QCGrayBufCreate(side, side, 245);
    if (pix == NULL) { return NULL; }
    if (fill == 245) {
        memset(pix, 245, (size_t)side * (size_t)side);
    }
    QCDrawPlanarBlock(pix, side, side, mat, dim, quiet * ms, quiet * ms, ms, 245, 15);
    int start = (dim - occModules) / 2;
    int x0 = (quiet + start) * ms;
    int y0 = (quiet + start) * ms;
    QCFillRect(pix, side, side, x0, y0, x0 + occModules * ms, y0 + occModules * ms, fill);
    if (outW) { *outW = side; }
    if (outH) { *outH = side; }
    return pix;
}

#pragma mark - 清单

static NSMutableArray<NSDictionary *> *gManifest = nil;
static NSString *gOutDir = nil;

/// 注册 manifest 条目。
static void QCAddEntry(NSString *file, NSString *category, NSString *scenario, NSString *notes,
                       NSArray<NSString *> *expected, BOOL expectNoDecode,
                       NSString *efforts, BOOL pureBarcode, BOOL cgImageOnly) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"file"] = file;
    d[@"category"] = category;
    d[@"scenario"] = scenario;
    d[@"notes"] = notes ?: @"";
    d[@"expected"] = expected ?: @[];
    d[@"expect_no_decode"] = @(expectNoDecode);
    d[@"recommended_efforts"] = efforts ?: @"Balanced";
    d[@"pure_barcode"] = @(pureBarcode);
    d[@"cgimage_only"] = @(cgImageOnly);
    [gManifest addObject:d];
}

static BOOL QCSaveGray(NSString *file, const uint8_t *pix, int w, int h) {
    NSString *path = [gOutDir stringByAppendingPathComponent:file];
    BOOL ok = QCWriteGrayPNG(path, pix, w, h);
    if (!ok) { fprintf(stderr, "写出失败: %s\n", file.UTF8String); }
    return ok;
}

#pragma mark - 主流程

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        gOutDir = (argc > 1) ? [NSString stringWithUTF8String:argv[1]]
                             : @"/Users/mars/Desktop/CarolApp/General-Library/QcoreScanKit/TestImages/QR";
        [[NSFileManager defaultManager] createDirectoryAtPath:gOutDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        gManifest = [NSMutableArray array];

        // ---------- 1. 基础编解码 ----------
        {
            int dim = 0;
            uint8_t *m1 = QCMakeMatrix(@"0123456789012345", 1, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m1, dim, 10, 4, 245, 15, &w, &h);
            if (p && QCSaveGray(@"01_clean_v1_numeric.png", p, w, h)) {
                QCAddEntry(@"01_clean_v1_numeric.png", @"基础编解码", @"clean_v1_numeric_numeric",
                           @"Version 1 / EC M / Numeric 模式，10px 模块，4 模块静区。",
                           @[@"0123456789012345"], NO, @"Fast,Balanced,Deep", NO, NO);
            }
            free(p); free(m1);
        }
        {
            int dim = 0;
            uint8_t *m = QCMakeMatrix(@"HELLO-QR-2026", 2, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 8, 4, 245, 15, &w, &h);
            if (p && QCSaveGray(@"02_clean_v2_alnum.png", p, w, h)) {
                QCAddEntry(@"02_clean_v2_alnum.png", @"基础编解码", @"clean_v2_alnum_alphanumeric",
                           @"Version 2 / EC M / Alphanumeric 模式。",
                           @[@"HELLO-QR-2026"], NO, @"Fast,Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"https://example.com/qcore/scan?id=2026";
            uint8_t *m = QCMakeMatrix(payload, 4, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 8, 4, 245, 15, &w, &h);
            if (p && QCSaveGray(@"03_clean_v4_byte_url.png", p, w, h)) {
                QCAddEntry(@"03_clean_v4_byte_url.png", @"基础编解码", @"clean_v4_byte_url",
                           @"Version 4 / EC M / Byte 模式 URL。",
                           @[payload], NO, @"Fast,Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"扫码识别测试-豆包办公-2026";
            uint8_t *m = QCMakeMatrix(payload, 5, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 6, 4, 245, 15, &w, &h);
            if (p && QCSaveGray(@"04_clean_v5_utf8_cn.png", p, w, h)) {
                QCAddEntry(@"04_clean_v5_utf8_cn.png", @"基础编解码", @"clean_v5_utf8_eci",
                           @"Version 5 / EC M / UTF-8 Byte 段 + ECI 26 中文文本。",
                           @[payload], NO, @"Fast,Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            uint8_t *m = QCMakeMatrix(@"EC-LEVEL-L-2026", 3, QCQRErrorCorrectionLevelL, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 8, 4, 245, 15, &w, &h);
            if (p && QCSaveGray(@"05_ecl_L_v3.png", p, w, h)) {
                QCAddEntry(@"05_ecl_L_v3.png", @"基础编解码", @"ecl_l_v3",
                           @"Version 3 / EC L，验证低纠错等级格式信息解析。",
                           @[@"EC-LEVEL-L-2026"], NO, @"Fast,Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            uint8_t *m = QCMakeMatrix(@"EC-LEVEL-Q-2026", 6, QCQRErrorCorrectionLevelQ, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 6, 4, 245, 15, &w, &h);
            if (p && QCSaveGray(@"06_ecl_Q_v6.png", p, w, h)) {
                QCAddEntry(@"06_ecl_Q_v6.png", @"基础编解码", @"ecl_q_v6",
                           @"Version 6 / EC Q，验证 Q 等级与版本 6 布局。",
                           @[@"EC-LEVEL-Q-2026"], NO, @"Fast,Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            uint8_t *m = QCMakeMatrix(@"EC-LEVEL-H-2026", 6, QCQRErrorCorrectionLevelH, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 6, 4, 245, 15, &w, &h);
            if (p && QCSaveGray(@"07_ecl_H_v6.png", p, w, h)) {
                QCAddEntry(@"07_ecl_H_v6.png", @"基础编解码", @"ecl_h_v6",
                           @"Version 6 / EC H，验证 H 等级与版本 6 布局。",
                           @[@"EC-LEVEL-H-2026"], NO, @"Fast,Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSMutableString *payload = [NSMutableString stringWithString:@"https://example.com/v40-dense/"];
            for (int i = 0; i < 25; i++) {
                [payload appendFormat:@"seg%02d-abcdefghijklmnopqrstuvwxyz0123456789/", i];
            }
            uint8_t *m = QCMakeMatrix(payload, 40, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = (m != NULL) ? QCRenderPlanar(m, dim, 3, 4, 245, 15, &w, &h) : NULL;
            if (p && QCSaveGray(@"08_clean_v40_dense.png", p, w, h)) {
                QCAddEntry(@"08_clean_v40_dense.png", @"基础编解码", @"clean_v40_dense",
                           @"Version 40（177x177）/ EC M / 高密度 Byte 内容，覆盖最高版本、版本信息区与多块交织。",
                           @[payload], NO, @"Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }

        // ---------- 2. 反色 / 镜像 / 旋转 / 静区 ----------
        {
            int dim = 0;
            uint8_t *m = QCMakeMatrix(@"INVERTED-QR-2026", 3, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 8, 4, 20, 235, &w, &h);
            if (p && QCSaveGray(@"09_inverted.png", p, w, h)) {
                QCAddEntry(@"09_inverted.png", @"方向与极性", @"inverted_dark_bg",
                           @"暗底亮码（反色），四周静区为深色背景。",
                           @[@"INVERTED-QR-2026"], NO, @"Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            uint8_t *m = QCMakeMatrix(@"MIRRORED-QR-2026", 2, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 8, 4, 245, 15, &w, &h);
            if (p) {
                for (int y = 0; y < h; y++) {
                    for (int x = 0; x < w / 2; x++) {
                        uint8_t t = p[(size_t)y * (size_t)w + (size_t)x];
                        p[(size_t)y * (size_t)w + (size_t)x] = p[(size_t)y * (size_t)w + (size_t)(w - 1 - x)];
                        p[(size_t)y * (size_t)w + (size_t)(w - 1 - x)] = t;
                    }
                }
                if (QCSaveGray(@"10_mirrored.png", p, w, h)) {
                    QCAddEntry(@"10_mirrored.png", @"方向与极性", @"mirrored_horizontal",
                               @"水平镜像二维码，验证镜像码字还原。",
                               @[@"MIRRORED-QR-2026"], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            uint8_t *m = QCMakeMatrix(@"ROTATED-23-DEGREES-2026", 4, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderRotated(m, dim, 4, 6, 23.0, 420, 245, 15, &w, &h);
            if (p && QCSaveGray(@"11_rotated_23deg.png", p, w, h)) {
                QCAddEntry(@"11_rotated_23deg.png", @"方向与极性", @"rotated_23deg",
                           @"平面二维码顺时针旋转 23 度（双线性/超采样抗锯齿）。",
                           @[@"ROTATED-23-DEGREES-2026"], NO, @"Fast,Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            uint8_t *m = QCMakeMatrix(@"ROTATED-180-DEGREES", 2, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderRotated(m, dim, 4, 6, 180.0, 280, 245, 15, &w, &h);
            if (p && QCSaveGray(@"12_rotated_180deg.png", p, w, h)) {
                QCAddEntry(@"12_rotated_180deg.png", @"方向与极性", @"rotated_180deg",
                           @"倒置 180 度二维码。",
                           @[@"ROTATED-180-DEGREES"], NO, @"Fast,Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            uint8_t *m = QCMakeMatrix(@"TIGHT-QUIET-ZONE-2", 2, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 8, 2, 245, 15, &w, &h);
            if (p && QCSaveGray(@"13_quiet_zone_2.png", p, w, h)) {
                QCAddEntry(@"13_quiet_zone_2.png", @"方向与极性", @"tight_quiet_zone_2",
                           @"仅 2 模块静区（低于标准 4 模块），验证近边缘定位图案检测。",
                           @[@"TIGHT-QUIET-ZONE-2"], NO, @"Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }

        // ---------- 3. 透视与曲面 ----------
        {
            int dim = 0;
            NSString *payload = @"PERSPECTIVE-OBLIQUE-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            QCQuad quad = QCQuadMake(QCPointMake(120, 35), QCPointMake(470, 75),
                                     QCPointMake(540, 450), QCPointMake(30, 405));
            uint8_t *p = QCRenderProjective(m, dim, 600, 520, quad, 245, 15);
            if (p && QCSaveGray(@"14_perspective_oblique.png", p, 600, 520)) {
                QCAddEntry(@"14_perspective_oblique.png", @"几何变形", @"perspective_oblique",
                           @"600x520 画幅上的中等强度透视梯形（上边较短，四角定位图案完整）。",
                           @[payload], NO, @"Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"PERSPECTIVE-SMALL-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            QCQuad quad = QCQuadMake(QCPointMake(85, 20), QCPointMake(250, 42),
                                     QCPointMake(305, 240), QCPointMake(12, 210));
            uint8_t *p = QCRenderProjective(m, dim, 340, 280, quad, 245, 15);
            if (p && QCSaveGray(@"15_perspective_small.png", p, 340, 280)) {
                QCAddEntry(@"15_perspective_small.png", @"几何变形", @"perspective_small",
                           @"340x280 小画幅 + 强透视 + 倾斜，模拟手机远距离斜拍。",
                           @[payload], NO, @"Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"CURVED-SURFACE-QR-2026";
            uint8_t *m = QCMakeMatrix(payload, 2, QCQRErrorCorrectionLevelM, &dim);
            uint8_t *p = QCRenderCurved(m, dim, 320, 320, 8, 12.0, 245, 15);
            if (p && QCSaveGray(@"16_curved_surface.png", p, 320, 320)) {
                QCAddEntry(@"16_curved_surface.png", @"几何变形", @"curved_surface_bow",
                           @"纸张弯曲导致四边向内抛物弯曲（12px 弓形畸变）。",
                           @[payload], NO, @"Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }

        // ---------- 4. 遮挡 / 污损 / 模糊 ----------
        {
            int dim = 0;
            NSString *payload = @"OCCLUSION-WHITE-2026";
            uint8_t *m = QCMakeMatrix(payload, 4, QCQRErrorCorrectionLevelH, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderOccluded(m, dim, 10, 4, 16, 245, &w, &h);
            if (p && QCSaveGray(@"17_occlusion_white.png", p, w, h)) {
                QCAddEntry(@"17_occlusion_white.png", @"遮挡与污损", @"occlusion_center_white",
                           @"Version 4 / EC H，中心 16x16 模块不透明白色遮挡（约 23.5% 面积）。",
                           @[payload], NO, @"Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"OCCLUSION-BLACK-2026";
            uint8_t *m = QCMakeMatrix(payload, 4, QCQRErrorCorrectionLevelH, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderOccluded(m, dim, 10, 4, 16, 25, &w, &h);
            if (p && QCSaveGray(@"18_occlusion_black.png", p, w, h)) {
                QCAddEntry(@"18_occlusion_black.png", @"遮挡与污损", @"occlusion_center_black",
                           @"Version 4 / EC H，中心 16x16 模块不透明黑色遮挡（约 23.5% 面积）。",
                           @[payload], NO, @"Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"SHADOW-GRADIENT-QR-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 8, 4, 245, 15, &w, &h);
            if (p) {
                for (int y = 0; y < h; y++) {
                    for (int x = 0; x < w; x++) {
                        double t = ((double)x / (double)w) * 0.65 + ((double)y / (double)w) * 0.25;
                        double factor = 0.32 + 0.68 * (1.0 - fmin(1.0, t));
                        double v = 40.0 + ((double)p[(size_t)y * (size_t)w + (size_t)x] - 40.0) *
                                          (0.35 + 0.65 * factor);
                        int iv = (int)lrint(v);
                        if (iv < 0) { iv = 0; }
                        if (iv > 255) { iv = 255; }
                        p[(size_t)y * (size_t)w + (size_t)x] = (uint8_t)iv;
                    }
                }
                if (QCSaveGray(@"19_shadow_gradient.png", p, w, h)) {
                    QCAddEntry(@"19_shadow_gradient.png", @"遮挡与污损", @"shadow_gradient_low_contrast",
                               @"从左上到右下递减的强阴影梯度并叠加低对比度压缩，模拟单侧背光。",
                               @[payload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"LOW-CONTRAST-NOISE-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 8, 4, 245, 15, &w, &h);
            if (p) {
                uint32_t seed = 0x12345678u;
                for (int y = 0; y < h; y++) {
                    for (int x = 0; x < w; x++) {
                        seed = seed * 1664525u + 1013904223u;
                        int noise = (int)((seed >> 24) % 25) - 12;
                        double base = p[(size_t)y * (size_t)w + (size_t)x] > 128 ? 140.0 : 100.0;
                        int iv = (int)lrint(base + noise);
                        if (iv < 0) { iv = 0; }
                        if (iv > 255) { iv = 255; }
                        p[(size_t)y * (size_t)w + (size_t)x] = (uint8_t)iv;
                    }
                }
                for (int k = 0; k < w * h / 300; k++) {
                    seed = seed * 1664525u + 1013904223u;
                    int cx = (int)((seed >> 16) % (uint32_t)w);
                    seed = seed * 1664525u + 1013904223u;
                    int cy = (int)((seed >> 16) % (uint32_t)h);
                    uint8_t tone = (k & 1) ? 40 : 230;
                    for (int dy = -1; dy <= 1; dy++) {
                        for (int dx = -1; dx <= 1; dx++) {
                            int xx = cx + dx, yy = cy + dy;
                            if (xx >= 0 && xx < w && yy >= 0 && yy < h) {
                                p[(size_t)yy * (size_t)w + (size_t)xx] = tone;
                            }
                        }
                    }
                }
                if (QCSaveGray(@"20_lowcontrast_noise_speckle.png", p, w, h)) {
                    QCAddEntry(@"20_lowcontrast_noise_speckle.png", @"遮挡与污损", @"lowcontrast_noise_speckle",
                               @"低对比度（±12 噪声）+ 约 3% 黑白 3x3 污渍斑点。",
                               @[payload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"DEFOCUS-BLUR-QR-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 3, 6, 245, 15, &w, &h);
            if (p) {
                uint8_t *b1 = QCGrayBlur3x3(p, w, h);
                free(p);
                p = b1;
                uint8_t *b2 = (p != NULL) ? QCGrayBlur3x3(p, w, h) : NULL;
                free(p);
                p = b2;
                if (p && QCSaveGray(@"21_defocus_blur.png", p, w, h)) {
                    QCAddEntry(@"21_defocus_blur.png", @"模糊", @"defocus_blur_x2",
                               @"3 像素小模块 + 两次 3x3 高斯失焦模糊。",
                               @[payload], NO, @"Balanced,Deep", NO, NO);
                }
                free(p);
            }
            free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"MOTION-BLUR-QR-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 6, 4, 245, 15, &w, &h);
            if (p) {
                QCMotionBlurHorizontal(p, w, h, 2);
                if (QCSaveGray(@"22_motion_blur.png", p, w, h)) {
                    QCAddEntry(@"22_motion_blur.png", @"模糊", @"motion_blur_horizontal_r2",
                               @"水平 5 像素均值运动模糊（模拟手持拍摄抖动）。",
                               @[payload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(p); free(m);
        }

        // ---------- 5. 反光 ----------
        {
            int dim = 0;
            NSString *payload = @"SPECULAR-GLARE-DATA-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int ms = 8, quiet = 4;
            int side = (dim + 2 * quiet) * ms;
            uint8_t *p = QCGrayBufCreate(side, side, 245);
            QCDrawPlanarBlock(p, side, side, m, dim, quiet * ms, quiet * ms, ms, 245, 15);
            QCApplyGlare(p, side, side, (double)side * 0.60, (double)side * 0.55,
                         (double)side * 0.26, (double)side * 0.30, 0.50, 0.80);
            if (p && QCSaveGray(@"23_glare_data_balanced.png", p, side, side)) {
                QCAddEntry(@"23_glare_data_balanced.png", @"反光", @"specular_glare_data_area",
                           @"数据区局部高光核心（饱和至 253）+ 洗白晕边，覆盖约 1/4 数据区。",
                           @[payload], NO, @"Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"SPECULAR-GLARE-FINDER-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int ms = 8, quiet = 4;
            int side = (dim + 2 * quiet) * ms;
            uint8_t *p = QCGrayBufCreate(side, side, 245);
            QCDrawPlanarBlock(p, side, side, m, dim, quiet * ms, quiet * ms, ms, 245, 15);
            double finderX = (double)(quiet * ms) + 3.5 * (double)ms;
            double finderY = (double)(quiet * ms) + 3.5 * (double)ms;
            QCApplyGlare(p, side, side, finderX + 1.2 * ms, finderY + 0.4 * ms,
                         3.4 * ms, 3.6 * ms, 0.28, 0.85);
            if (p && QCSaveGray(@"24_glare_finder_edge_deep.png", p, side, side)) {
                QCAddEntry(@"24_glare_finder_edge_deep.png", @"反光", @"specular_glare_finder_edge",
                           @"高光覆盖左上定位图案边缘，需要 Deep 档增强、开放外圈定位扫描与通道兜底。",
                           @[payload], NO, @"Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            // 彩色通道兜底：亮度通道近似恒定，红通道保留二维码对比。
            int dim = 0;
            NSString *payload = @"COLOR-CHANNEL-GLARE-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int ms = 8, quiet = 4;
            int total = dim + 2 * quiet;
            int side = total * ms;
            uint8_t *rgb = (uint8_t *)malloc((size_t)side * (size_t)side * 3);
            if (rgb && m) {
                for (int y = 0; y < side; y++) {
                    for (int x = 0; x < side; x++) {
                        int u = x / ms - quiet;
                        int v = y / ms - quiet;
                        BOOL dark = (u >= 0 && u < dim && v >= 0 && v < dim &&
                                     m[(size_t)v * (size_t)dim + (size_t)u]);
                        // 深色模块 (0,0,200) 亮度约 23，浅色模块 (77,0,0) 亮度约 23。
                        uint8_t r = dark ? 0 : 77;
                        uint8_t g = 0;
                        uint8_t b = dark ? 200 : 0;
                        size_t idx = ((size_t)y * (size_t)side + (size_t)x) * 3;
                        rgb[idx] = r; rgb[idx + 1] = g; rgb[idx + 2] = b;
                    }
                }
                if (QCWriteRGBPNG([gOutDir stringByAppendingPathComponent:@"25_glare_color_channel_deep.png"],
                                  rgb, side, side)) {
                    QCAddEntry(@"25_glare_color_channel_deep.png", @"反光", @"color_channel_fallback",
                               @"彩色反光模拟：亮度通道近似恒定（约 23），红通道保留 0/77 对比，需 Deep 档 CGImage 单通道兜底。",
                               @[payload], NO, @"Deep", NO, YES);
                }
            }
            free(rgb); free(m);
        }

        // ---------- 6. 褶皱 ----------
        {
            int dim = 0;
            NSString *payload = @"WRINKLE-CREASE-ROBUSTNESS-2026";
            uint8_t *m = QCMakeMatrix(payload, 4, QCQRErrorCorrectionLevelM, &dim);
            int side = (int)ceil((double)dim * 7.0 + 2.0 * 40.0 + 80.0);
            uint8_t *p = QCRenderWrinkle(m, dim, 7.0, 40, side, side, 0.70, 0.55);
            if (p && QCSaveGray(@"26_wrinkle_crease_deep.png", p, side, side)) {
                QCAddEntry(@"26_wrinkle_crease_deep.png", @"褶皱", @"wrinkle_crease_shadow",
                           @"正弦褶皱位移场（振幅 0.70 模块）+ 横向折痕阴影（强度 0.55）。",
                           @[payload], NO, @"Deep", NO, NO);
            }
            free(p); free(m);
        }

        // ---------- 7. 远距离小码 ----------
        {
            int dim = 0;
            NSString *payload = @"DISTANT-SMALL-QR-2026";
            uint8_t *m = QCMakeMatrix(payload, 2, QCQRErrorCorrectionLevelM, &dim);
            uint8_t *p = QCRenderSmallInCanvas(m, dim, 1.8, 1920, 1080, 240, 20);
            if (p) {
                QCAddNoise(p, 1920, 1080, 0x9E3779B9u, 10);
                if (QCSaveGray(@"27_far_small_1080p.png", p, 1920, 1080)) {
                    QCAddEntry(@"27_far_small_1080p.png", @"远距离小码", @"far_small_1080p_1_8px",
                               @"1920x1080 画布中央，Version 2、1.8px 模块、±10 噪声。",
                               @[payload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"DISTANT-SMALL-BLUR-2026";
            uint8_t *m = QCMakeMatrix(payload, 2, QCQRErrorCorrectionLevelM, &dim);
            uint8_t *p = QCRenderSmallInCanvas(m, dim, 2.0, 1920, 1080, 240, 20);
            if (p) {
                uint8_t *b = QCGrayBlur3x3(p, 1920, 1080);
                free(p);
                p = b;
                if (p && QCSaveGray(@"28_far_small_blur_deep.png", p, 1920, 1080)) {
                    QCAddEntry(@"28_far_small_blur_deep.png", @"远距离小码", @"far_small_blur_2px",
                               @"1920x1080 画布中央，Version 2、2.0px 模块 + 3x3 失焦模糊。",
                               @[payload], NO, @"Deep", NO, NO);
                }
                free(p);
            }
            free(m);
        }
        {
            int dim = 0;
            NSString *leftPayload = @"FAR-LEFT-2026";
            NSString *rightPayload = @"FAR-RIGHT-2026";
            uint8_t *mL = QCMakeMatrix(leftPayload, 2, QCQRErrorCorrectionLevelM, &dim);
            int dimR = 0;
            uint8_t *mR = QCMakeMatrix(rightPayload, 2, QCQRErrorCorrectionLevelM, &dimR);
            uint8_t *p = QCGrayBufCreate(1920, 1080, 240);
            if (p && mL && mR) {
                QCRenderSmallAt(p, 1920, 1080, mL, dim, 2.0, 520.0, 540.0, 240, 20);
                QCRenderSmallAt(p, 1920, 1080, mR, dimR, 2.0, 1400.0, 540.0, 240, 20);
                QCAddNoise(p, 1920, 1080, 0x51ED270Bu, 8);
                if (QCSaveGray(@"29_far_small_multi_2codes.png", p, 1920, 1080)) {
                    QCAddEntry(@"29_far_small_multi_2codes.png", @"远距离小码", @"far_small_multi_two_codes",
                               @"1920x1080 画布左右各一个 Version 2、2.0px 小码 + ±8 噪声，多码模式。",
                               @[leftPayload, rightPayload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(p); free(mL); free(mR);
        }

        // ---------- 8. 多码 ----------
        {
            int dim = 0;
            uint8_t *mTL = QCMakeMatrix(@"MULTI-TL", 2, QCQRErrorCorrectionLevelM, &dim);
            uint8_t *mTR = QCMakeMatrix(@"MULTI-TR", 2, QCQRErrorCorrectionLevelM, &dim);
            uint8_t *mBR = QCMakeMatrix(@"MULTI-BR", 2, QCQRErrorCorrectionLevelM, &dim);
            uint8_t *mBL = QCMakeMatrix(@"MULTI-BL", 2, QCQRErrorCorrectionLevelM, &dim);
            int side = 1000;
            uint8_t *p = QCGrayBufCreate(side, side, 245);
            if (p && mTL && mTR && mBR && mBL) {
                int ms = 5;
                int matrixSide = dim * ms;
                int margin = 80;
                QCDrawMatrixAt(p, side, side, mTL, dim, margin, margin, ms, 15);
                QCDrawMatrixAt(p, side, side, mTR, dim, side - margin - matrixSide, margin, ms, 15);
                QCDrawMatrixAt(p, side, side, mBR, dim, side - margin - matrixSide,
                               side - margin - matrixSide, ms, 15);
                QCDrawMatrixAt(p, side, side, mBL, dim, margin,
                               side - margin - matrixSide, ms, 15);
                if (QCSaveGray(@"30_multi_4_codes.png", p, side, side)) {
                    QCAddEntry(@"30_multi_4_codes.png", @"多码", @"multi_four_clean_codes",
                               @"1000x1000 画幅四角各一个 Version 2 清晰码，验证多码检测与排序去重。",
                               @[@"MULTI-TL", @"MULTI-TR", @"MULTI-BR", @"MULTI-BL"], NO,
                               @"Balanced,Deep", NO, NO);
                }
            }
            free(p); free(mTL); free(mTR); free(mBR); free(mBL);
        }
        {
            int dim = 0;
            NSString *leftPayload = @"MIXED-UPRIGHT-2026";
            NSString *rightPayload = @"MIXED-ROTATED-2026";
            uint8_t *mL = QCMakeMatrix(leftPayload, 2, QCQRErrorCorrectionLevelM, &dim);
            uint8_t *mR = QCMakeMatrix(rightPayload, 2, QCQRErrorCorrectionLevelM, &dim);
            int cw = 1000, ch = 500;
            uint8_t *canvas = QCGrayBufCreate(cw, ch, 245);
            if (canvas && mL && mR) {
                int ms = 5;
                int side = (dim + 8) * ms;
                QCDrawMatrixAt(canvas, cw, ch, mL, dim, 130, (ch - dim * ms) / 2, ms, 15);
                int aw = 0, ah = 0;
                uint8_t *rot = QCRenderRotated(mR, dim, 4, ms, 18.0, side + 80, 245, 15, &aw, &ah);
                if (rot) {
                    int ox = 620;
                    int oy = (ch - ah) / 2;
                    for (int y = 0; y < ah; y++) {
                        for (int x = 0; x < aw; x++) {
                            int dx = ox + x, dy = oy + y;
                            if (dx >= 0 && dx < cw && dy >= 0 && dy < ch) {
                                uint8_t v = rot[(size_t)y * (size_t)aw + (size_t)x];
                                if (v < 128) { canvas[(size_t)dy * (size_t)cw + (size_t)dx] = v; }
                            }
                        }
                    }
                }
                free(rot);
                if (QCSaveGray(@"31_multi_mixed_rotated.png", canvas, cw, ch)) {
                    QCAddEntry(@"31_multi_mixed_rotated.png", @"多码", @"multi_mixed_upright_rotated",
                               @"1000x500 画幅左侧正向码 + 右侧旋转 18 度码，验证多码任意方向识别。",
                               @[leftPayload, rightPayload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(canvas); free(mL); free(mR);
        }

        // ---------- 9. 负样本（不得误识别） ----------
        {
            int side = 400;
            uint8_t *p = QCGrayBufCreate(side, side, 245);
            if (p && QCSaveGray(@"32_negative_blank.png", p, side, side)) {
                QCAddEntry(@"32_negative_blank.png", @"负样本", @"negative_blank_white",
                           @"纯白空白图片，不得产生任何检测或解码结果。",
                           @[], YES, @"Fast,Balanced,Deep", NO, NO);
            }
            free(p);
        }
        {
            int side = 400;
            uint8_t *p = QCGrayBufCreate(side, side, 245);
            if (p) {
                uint32_t seed = 0xDEADBEEFu;
                for (int i = 0; i < side * side; i++) {
                    seed = seed * 1664525u + 1013904223u;
                    p[i] = (uint8_t)((seed >> 24) & 0xFF);
                }
                if (QCSaveGray(@"33_negative_noise.png", p, side, side)) {
                    QCAddEntry(@"33_negative_noise.png", @"负样本", @"negative_random_noise",
                               @"400x400 随机灰度噪声，验证不存在二维码误识别。",
                               @[], YES, @"Fast,Balanced,Deep", NO, NO);
                }
            }
            free(p);
        }
        {
            int w = 600, h = 300;
            uint8_t *p = QCGrayBufCreate(w, h, 245);
            if (p) {
                memset(p, 245, (size_t)w * (size_t)h);
                int widths[] = {4, 2, 6, 2, 5, 3, 8, 2, 4, 3, 7, 2, 5, 9, 3, 4, 2, 6, 3};
                int n = (int)(sizeof(widths) / sizeof(widths[0]));
                int total = 0;
                for (int i = 0; i < n; i++) { total += widths[i]; }
                int x = (w - total * 4) / 2;
                for (int i = 0; i < n; i++) {
                    int bw = widths[i] * 4;
                    if ((i & 1) == 0) {
                        QCFillRect(p, w, h, x, 60, x + bw, 240, 20);
                    }
                    x += bw;
                }
                if (QCSaveGray(@"34_negative_1d_barcode.png", p, w, h)) {
                    QCAddEntry(@"34_negative_1d_barcode.png", @"负样本", @"negative_1d_barcode",
                               @"一维条码条纹图案；当前只支持 QR Code，不得误识别为 QR。",
                               @[], YES, @"Fast,Balanced,Deep", NO, NO);
                }
            }
            free(p);
        }
        {
            int dim = 0;
            NSString *payload = @"DAMAGED-SHOULD-NOT-DECODE";
            uint8_t *m = QCMakeMatrix(payload, 2, QCQRErrorCorrectionLevelL, &dim);
            int ms = 6, quiet = 4;
            int side = (dim + 2 * quiet) * ms;
            uint8_t *p = QCGrayBufCreate(side, side, 245);
            if (p && m) {
                QCDrawPlanarBlock(p, side, side, m, dim, quiet * ms, quiet * ms, ms, 245, 15);
                // 保留三个定位图案区域，将内部数据区大比例替换为随机黑白块，确保超出纠错能力。
                uint32_t seed = 0x1234ABCDu;
                for (int v = 7; v < dim - 4; v++) {
                    for (int u = 7; u < dim - 4; u++) {
                        seed = seed * 1664525u + 1013904223u;
                        uint8_t tone = ((seed >> 20) & 1) ? 20 : 240;
                        int x0 = (quiet + u) * ms;
                        int y0 = (quiet + v) * ms;
                        QCFillRect(p, side, side, x0, y0, x0 + ms, y0 + ms, tone);
                    }
                }
                if (QCSaveGray(@"35_negative_damaged_qr.png", p, side, side)) {
                    QCAddEntry(@"35_negative_damaged_qr.png", @"负样本", @"negative_damaged_beyond_rs",
                               @"定位图案完整但数据区超过 70% 被随机破坏，超出 EC L 纠错能力；不得输出错误解码文本。",
                               @[], YES, @"Fast,Balanced,Deep", NO, NO);
                }
            }
            free(p); free(m);
        }

        // ---------- 10. JPEG / EXIF / pureBarcode ----------
        {
            int dim = 0;
            NSString *payload = @"JPEG-COMPRESSION-Q60-2026";
            uint8_t *m = QCMakeMatrix(payload, 4, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 5, 4, 245, 15, &w, &h);
            if (p && QCWriteGrayJPEG([gOutDir stringByAppendingPathComponent:@"36_jpeg_q60_compression.jpg"],
                                     p, w, h, 0.60, 0)) {
                QCAddEntry(@"36_jpeg_q60_compression.jpg", @"图片格式", @"jpeg_compression_q60",
                           @"Version 4 / 5px 模块 PNG 转 JPEG（质量 0.60），验证有损压缩容忍度。",
                           @[payload], NO, @"Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"JPEG-EXIF-ORIENTATION-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 6, 4, 245, 15, &w, &h);
            if (p) {
                // 将正向图像逆时针旋转 90 度作为存储像素，EXIF Orientation=6 表示显示时需顺时针旋转 90 度。
                uint8_t *stored = (uint8_t *)malloc((size_t)w * (size_t)h);
                if (stored) {
                    for (int y = 0; y < h; y++) {
                        for (int x = 0; x < w; x++) {
                            stored[(size_t)y * (size_t)w + (size_t)(w - 1 - x)] =
                                p[(size_t)y * (size_t)w + (size_t)x];
                        }
                    }
                    if (QCWriteGrayJPEG([gOutDir stringByAppendingPathComponent:@"37_jpeg_exif6.jpg"],
                                        stored, w, h, 0.92, 6)) {
                        QCAddEntry(@"37_jpeg_exif6.jpg", @"图片格式", @"jpeg_exif_orientation_6",
                                   @"JPEG 含 EXIF Orientation=6，像素存储为逆时针旋转 90 度，读取时自动校正方向。",
                                   @[payload], NO, @"Balanced,Deep", NO, NO);
                    }
                    free(stored);
                }
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"PURE-BARCODE-MODE-2026";
            uint8_t *m = QCMakeMatrix(payload, 2, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            // quiet=0：二维码紧贴图片边界，验证 pureBarcode 选项。
            uint8_t *p = QCRenderPlanar(m, dim, 8, 0, 245, 15, &w, &h);
            if (p && QCSaveGray(@"38_pure_barcode_mode.png", p, w, h)) {
                QCAddEntry(@"38_pure_barcode_mode.png", @"图片格式", @"pure_barcode_no_quiet_zone",
                           @"二维码无静区、紧贴四边；需开启 pureBarcode 选项解码。",
                           @[payload], NO, @"Balanced,Deep", YES, NO);
            }
            free(p); free(m);
        }

        // ---------- 11. 补充覆盖：非 BMP UTF-8 与高版本镜像 ----------
        {
            int dim = 0;
            NSString *payload = @"扫码😀-QCore-2026";
            uint8_t *m = QCMakeMatrix(payload, 4, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 8, 4, 245, 15, &w, &h);
            if (p && QCSaveGray(@"39_clean_emoji_utf8.png", p, w, h)) {
                QCAddEntry(@"39_clean_emoji_utf8.png", @"基础编解码", @"clean_utf8_non_bmp_emoji",
                           @"Version 4 / EC M / UTF-8 ECI 26 中英文与 emoji（非 BMP 代理对）混合文本。",
                           @[payload], NO, @"Fast,Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"MIRRORED-V10-2026";
            uint8_t *m = QCMakeMatrix(payload, 10, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = QCRenderPlanar(m, dim, 5, 4, 245, 15, &w, &h);
            if (p) {
                for (int y = 0; y < h; y++) {
                    for (int x = 0; x < w / 2; x++) {
                        uint8_t t = p[(size_t)y * (size_t)w + (size_t)x];
                        p[(size_t)y * (size_t)w + (size_t)x] = p[(size_t)y * (size_t)w + (size_t)(w - 1 - x)];
                        p[(size_t)y * (size_t)w + (size_t)(w - 1 - x)] = t;
                    }
                }
                if (QCSaveGray(@"40_mirrored_v10.png", p, w, h)) {
                    QCAddEntry(@"40_mirrored_v10.png", @"方向与极性", @"mirrored_version_10",
                               @"Version 10 水平镜像，覆盖多块交织 + 版本信息区在镜像方向解码。",
                               @[payload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(p); free(m);
        }

        // ---------- 12. 更多真实场景：反色组合 / 混合极性 / 相机取景 ----------
        {
            int dim = 0;
            NSString *payload = @"INVERTED-CAMERA-1080P-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int qw = 0, qh = 0;
            uint8_t *qr = (m != NULL) ? QCRenderPlanar(m, dim, 8, 4, 20, 235, &qw, &qh) : NULL;
            int cw = 1080, ch = 1920;
            uint8_t *canvas = QCGrayBufCreate(cw, ch, 245);
            if (canvas && qr && qw <= cw && qh <= ch) {
                int ox = (cw - qw) / 2;
                int oy = (ch - qh) / 2;
                for (int y = 0; y < qh; y++) {
                    memcpy(canvas + (size_t)(oy + y) * (size_t)cw + (size_t)ox,
                           qr + (size_t)y * (size_t)qw, (size_t)qw);
                }
                if (QCSaveGray(@"41_inverted_camera_1080p.png", canvas, cw, ch)) {
                    QCAddEntry(@"41_inverted_camera_1080p.png", @"真实场景", @"inverted_camera_frame_1080p",
                               @"1080x1920 白色相机取景画面中央放置暗底亮码（296x296），模拟实时扫描 Auto 升级单码路径。",
                               @[payload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(canvas); free(qr); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"INVERTED-ROTATED-23-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = (m != NULL) ? QCRenderRotated(m, dim, 4, 6, 23.0, 420, 20, 235, &w, &h) : NULL;
            if (p && QCSaveGray(@"42_inverted_rotated_23deg.png", p, w, h)) {
                QCAddEntry(@"42_inverted_rotated_23deg.png", @"方向与极性", @"inverted_rotated_23deg",
                           @"暗底亮码顺时针旋转 23 度，验证反色恢复与任意角度采样组合。",
                           @[payload], NO, @"Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"INVERTED-PERSPECTIVE-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            QCQuad quad = QCQuadMake(QCPointMake(120, 35), QCPointMake(470, 75),
                                     QCPointMake(540, 450), QCPointMake(30, 405));
            uint8_t *p = (m != NULL) ? QCRenderProjective(m, dim, 600, 520, quad, 20, 235) : NULL;
            if (p && QCSaveGray(@"43_inverted_perspective_oblique.png", p, 600, 520)) {
                QCAddEntry(@"43_inverted_perspective_oblique.png", @"几何变形", @"inverted_perspective_oblique",
                           @"600x520 中等透视梯形反色码，验证暗底亮码的透视采样恢复。",
                           @[payload], NO, @"Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"INVERTED-LOW-CONTRAST-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = (m != NULL) ? QCRenderPlanar(m, dim, 8, 4, 60, 170, &w, &h) : NULL;
            if (p) {
                QCAddNoise(p, w, h, 0x2468ACE1u, 8);
                if (QCSaveGray(@"44_inverted_lowcontrast_noise.png", p, w, h)) {
                    QCAddEntry(@"44_inverted_lowcontrast_noise.png", @"遮挡与污损", @"inverted_lowcontrast_noise",
                               @"暗底亮码低对比度（背景 60 / 模块 170）+ ±8 噪声，验证反色低对比度恢复。",
                               @[payload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"INVERTED-SHADOW-GRADIENT-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = (m != NULL) ? QCRenderPlanar(m, dim, 8, 4, 20, 235, &w, &h) : NULL;
            if (p) {
                for (int y = 0; y < h; y++) {
                    for (int x = 0; x < w; x++) {
                        double t = ((double)x / (double)w) * 0.65 + ((double)y / (double)w) * 0.25;
                        double factor = 0.32 + 0.68 * (1.0 - fmin(1.0, t));
                        double v = 20.0 + ((double)p[(size_t)y * (size_t)w + (size_t)x] - 20.0) * factor;
                        int iv = (int)lrint(v);
                        if (iv < 0) { iv = 0; }
                        if (iv > 255) { iv = 255; }
                        p[(size_t)y * (size_t)w + (size_t)x] = (uint8_t)iv;
                    }
                }
                if (QCSaveGray(@"45_inverted_shadow_gradient.png", p, w, h)) {
                    QCAddEntry(@"45_inverted_shadow_gradient.png", @"遮挡与污损", @"inverted_shadow_gradient",
                               @"暗底亮码叠加从左上到右下的阴影梯度，验证反色码在单侧背光下的恢复。",
                               @[payload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"INVERTED-OCCLUSION-WHITE-2026";
            uint8_t *m = QCMakeMatrix(payload, 4, QCQRErrorCorrectionLevelH, &dim);
            int w = 0, h = 0;
            uint8_t *p = (m != NULL) ? QCRenderPlanar(m, dim, 10, 4, 20, 235, &w, &h) : NULL;
            if (p) {
                int start = (dim - 16) / 2;
                int x0 = (4 + start) * 10;
                QCFillRect(p, w, h, x0, x0, x0 + 160, x0 + 160, 240);
                if (QCSaveGray(@"46_inverted_occlusion_white.png", p, w, h)) {
                    QCAddEntry(@"46_inverted_occlusion_white.png", @"遮挡与污损", @"inverted_occlusion_center_white",
                               @"Version 4 / EC H 反色码中心 16x16 模块白色遮挡，验证暗底亮码的遮挡擦除恢复。",
                               @[payload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"INVERTED-OCCLUSION-BLACK-2026";
            uint8_t *m = QCMakeMatrix(payload, 4, QCQRErrorCorrectionLevelH, &dim);
            int w = 0, h = 0;
            uint8_t *p = (m != NULL) ? QCRenderPlanar(m, dim, 10, 4, 20, 235, &w, &h) : NULL;
            if (p) {
                int start = (dim - 16) / 2;
                int x0 = (4 + start) * 10;
                QCFillRect(p, w, h, x0, x0, x0 + 160, x0 + 160, 15);
                if (QCSaveGray(@"47_inverted_occlusion_black.png", p, w, h)) {
                    QCAddEntry(@"47_inverted_occlusion_black.png", @"遮挡与污损", @"inverted_occlusion_center_black",
                               @"Version 4 / EC H 反色码中心 16x16 模块黑色遮挡，验证暗底亮码的遮挡擦除恢复。",
                               @[payload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(p); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"INVERTED-DEFOCUS-BLUR-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = (m != NULL) ? QCRenderPlanar(m, dim, 4, 4, 20, 235, &w, &h) : NULL;
            if (p) {
                uint8_t *b = QCGrayBlur3x3(p, w, h);
                free(p);
                p = b;
                if (p && QCSaveGray(@"48_inverted_defocus_blur.png", p, w, h)) {
                    QCAddEntry(@"48_inverted_defocus_blur.png", @"模糊", @"inverted_defocus_blur",
                               @"4 像素模块暗底亮码 + 3x3 失焦模糊，验证反色码模糊恢复。",
                               @[payload], NO, @"Balanced,Deep", NO, NO);
                }
                free(p);
            }
            free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"INVERTED-JPEG-Q60-2026";
            uint8_t *m = QCMakeMatrix(payload, 4, QCQRErrorCorrectionLevelM, &dim);
            int w = 0, h = 0;
            uint8_t *p = (m != NULL) ? QCRenderPlanar(m, dim, 5, 4, 20, 235, &w, &h) : NULL;
            if (p && QCWriteGrayJPEG([gOutDir stringByAppendingPathComponent:@"49_inverted_jpeg_q60.jpg"],
                                     p, w, h, 0.60, 0)) {
                QCAddEntry(@"49_inverted_jpeg_q60.jpg", @"图片格式", @"inverted_jpeg_compression_q60",
                           @"暗底亮码 PNG 转 JPEG（质量 0.60），验证反色码有损压缩容忍度。",
                           @[payload], NO, @"Balanced,Deep", NO, NO);
            }
            free(p); free(m);
        }
        {
            int dimN = 0, dimI = 0;
            NSString *normalPayload = @"MIXED-NORMAL-POLARITY-2026";
            NSString *invertedPayload = @"MIXED-INVERTED-POLARITY-2026";
            uint8_t *mN = QCMakeMatrix(normalPayload, 4, QCQRErrorCorrectionLevelM, &dimN);
            uint8_t *mI = QCMakeMatrix(invertedPayload, 4, QCQRErrorCorrectionLevelM, &dimI);
            int nw = 0, nh = 0, iw = 0, ih = 0;
            uint8_t *pn = (mN != NULL) ? QCRenderPlanar(mN, dimN, 5, 4, 245, 15, &nw, &nh) : NULL;
            uint8_t *pi = (mI != NULL) ? QCRenderPlanar(mI, dimI, 5, 4, 20, 235, &iw, &ih) : NULL;
            int cw = 900, ch = 420;
            uint8_t *canvas = QCGrayBufCreate(cw, ch, 245);
            if (canvas && pn && pi && nw <= cw && iw <= cw) {
                int ny = (ch - nh) / 2;
                int iy = (ch - ih) / 2;
                int nx = 120;
                int ix = cw - 120 - iw;
                for (int y = 0; y < nh; y++) {
                    memcpy(canvas + (size_t)(ny + y) * (size_t)cw + (size_t)nx,
                           pn + (size_t)y * (size_t)nw, (size_t)nw);
                }
                for (int y = 0; y < ih; y++) {
                    memcpy(canvas + (size_t)(iy + y) * (size_t)cw + (size_t)ix,
                           pi + (size_t)y * (size_t)iw, (size_t)iw);
                }
                if (QCSaveGray(@"50_mixed_polarity_multi_2codes.png", canvas, cw, ch)) {
                    QCAddEntry(@"50_mixed_polarity_multi_2codes.png", @"多码", @"multi_mixed_polarity_two_codes",
                               @"900x420 画幅左侧正向码 + 右侧暗底亮码，验证多码模式同时识别两种极性。",
                               @[normalPayload, invertedPayload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(canvas); free(pn); free(pi); free(mN); free(mI);
        }
        {
            int dim = 0;
            NSString *payload = @"FAR-INVERTED-1080P-2026";
            uint8_t *m = QCMakeMatrix(payload, 2, QCQRErrorCorrectionLevelM, &dim);
            int qw = 0, qh = 0;
            uint8_t *qr = (m != NULL) ? QCRenderPlanar(m, dim, 3, 4, 20, 235, &qw, &qh) : NULL;
            int cw = 1920, ch = 1080;
            uint8_t *canvas = QCGrayBufCreate(cw, ch, 235);
            if (canvas && qr && qw <= cw && qh <= ch) {
                int ox = (cw - qw) / 2;
                int oy = (ch - qh) / 2;
                for (int y = 0; y < qh; y++) {
                    memcpy(canvas + (size_t)(oy + y) * (size_t)cw + (size_t)ox,
                           qr + (size_t)y * (size_t)qw, (size_t)qw);
                }
                QCAddNoise(canvas, cw, ch, 0xA5A5F00Du, 5);
                if (QCSaveGray(@"51_inverted_far_small_1080p.png", canvas, cw, ch)) {
                    QCAddEntry(@"51_inverted_far_small_1080p.png", @"远距离小码", @"inverted_far_small_1080p",
                               @"1920x1080 亮色画面中央约 99px 暗底亮码 + ±5 噪声，模拟远距离拍摄反色码。",
                               @[payload], NO, @"Balanced,Deep", NO, NO);
                }
            }
            free(canvas); free(qr); free(m);
        }
        {
            int dim = 0;
            NSString *payload = @"NORMAL-ON-DARK-SCENE-2026";
            uint8_t *m = QCMakeMatrix(payload, 3, QCQRErrorCorrectionLevelM, &dim);
            int qw = 0, qh = 0;
            uint8_t *qr = (m != NULL) ? QCRenderPlanar(m, dim, 8, 4, 245, 15, &qw, &qh) : NULL;
            int cw = 1080, ch = 1920;
            uint8_t *canvas = QCGrayBufCreate(cw, ch, 30);
            if (canvas && qr && qw <= cw && qh <= ch) {
                int ox = (cw - qw) / 2;
                int oy = (ch - qh) / 2;
                for (int y = 0; y < qh; y++) {
                    memcpy(canvas + (size_t)(oy + y) * (size_t)cw + (size_t)ox,
                           qr + (size_t)y * (size_t)qw, (size_t)qw);
                }
                QCAddNoise(canvas, cw, ch, 0x5A5A1234u, 4);
                if (QCSaveGray(@"52_normal_on_dark_scene_1080p.png", canvas, cw, ch)) {
                    QCAddEntry(@"52_normal_on_dark_scene_1080p.png", @"真实场景", @"normal_qr_on_dark_scene_1080p",
                               @"1080x1920 暗色环境（背景 30）中放置正常亮底二维码卡片，验证暗场亮码识别。",
                               @[payload], NO, @"Fast,Balanced,Deep", NO, NO);
                }
            }
            free(canvas); free(qr); free(m);
        }

        // 写出清单
        NSError *jsonErr = nil;
        NSData *jsonData = [NSJSONSerialization dataWithJSONObject:gManifest
                                                           options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                             error:&jsonErr];
        if (jsonData == nil) {
            fprintf(stderr, "manifest 序列化失败: %s\n", jsonErr.localizedDescription.UTF8String ?: "unknown");
            return 1;
        }
        NSString *manifestPath = [gOutDir stringByAppendingPathComponent:@"manifest.json"];
        if (![jsonData writeToFile:manifestPath atomically:YES]) {
            fprintf(stderr, "manifest 写出失败\n");
            return 1;
        }
        printf("生成完成：%lu 张图片 -> %s\n", (unsigned long)gManifest.count, gOutDir.UTF8String);
        return 0;
    }
}