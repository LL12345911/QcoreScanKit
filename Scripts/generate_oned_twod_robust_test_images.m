//
//  generate_oned_twod_robust_test_images.m
//  QcoreScanKit
//
//  在 TestImages/OneD 与 TestImages/TwoD 下补充几何变形、褶皱、反光、模糊、遮挡污损等鲁棒性样本，
//  并追加对应 manifest.json 条目。基础码图通过 QC1D / QC2D 生成 API 产生，保证预期文本可回读。
//
//  编译与运行：
//    xcrun clang -fobjc-arc -fmodules -isysroot "$(xcrun --show-sdk-path)" \
//      -I QcoreScanKit/Classes/Core/Public -I QcoreScanKit/Classes/Core/OneD \
//      -I QcoreScanKit/Classes/Core/TwoD \
//      -framework Foundation -framework CoreGraphics -framework CoreImage -framework ImageIO -framework Vision \
//      QcoreScanKit/Classes/Core/OneD/QC1D.m QcoreScanKit/Classes/Core/TwoD/QC2D.m \
//      Scripts/generate_oned_twod_robust_test_images.m -o /tmp/generate_oned_twod_robust_test_images
//    /tmp/generate_oned_twod_robust_test_images TestImages
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import "QC1D.h"
#import "QC2D.h"

#pragma mark - 灰度缓冲

typedef struct {
    uint8_t *pixels;
    int width;
    int height;
} QCGray;

static QCGray QCGrayMake(int w, int h, uint8_t fill) {
    QCGray g = {NULL, w, h};
    if (w <= 0 || h <= 0) { return g; }
    g.pixels = (uint8_t *)malloc((size_t)w * (size_t)h);
    if (g.pixels) { memset(g.pixels, fill, (size_t)w * (size_t)h); }
    return g;
}

static void QCGrayFree(QCGray *g) {
    if (g && g->pixels) { free(g->pixels); g->pixels = NULL; }
    if (g) { g->width = 0; g->height = 0; }
}

static QCGray QCGrayFromCGImage(CGImageRef image) {
    QCGray g = {NULL, 0, 0};
    if (!image) { return g; }
    int w = (int)CGImageGetWidth(image);
    int h = (int)CGImageGetHeight(image);
    if (w <= 0 || h <= 0) { return g; }
    g = QCGrayMake(w, h, 255);
    if (!g.pixels) { return g; }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(g.pixels, (size_t)w, (size_t)h, 8, (size_t)w, cs,
                                             (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(cs);
    if (!ctx) { QCGrayFree(&g); return g; }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);
    // 翻转坐标系，使缓冲区第 0 行对应图像顶部，后续变换与 PNG 写出方向一致。
    CGContextTranslateCTM(ctx, 0.0, (CGFloat)h);
    CGContextScaleCTM(ctx, 1.0, -1.0);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image);
    CGContextRelease(ctx);
    return g;
}

static BOOL QCGrayWritePNG(const QCGray *g, NSString *path) {
    if (!g || !g->pixels || g->width <= 0 || g->height <= 0) { return NO; }
    CFDataRef data = CFDataCreate(NULL, g->pixels, (CFIndex)g->width * (CFIndex)g->height);
    CGDataProviderRef provider = data ? CGDataProviderCreateWithCFData(data) : NULL;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    CGImageRef image = NULL;
    if (provider && cs) {
        image = CGImageCreate((size_t)g->width, (size_t)g->height, 8, 8, (size_t)g->width, cs,
                              (CGBitmapInfo)kCGImageAlphaNone, provider, NULL, false,
                              kCGRenderingIntentDefault);
    }
    if (cs) { CGColorSpaceRelease(cs); }
    if (provider) { CGDataProviderRelease(provider); }
    if (data) { CFRelease(data); }
    if (!image) { return NO; }
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL(
        (__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.png"), 1, NULL);
    BOOL ok = NO;
    if (dest) {
        CGImageDestinationAddImage(dest, image, NULL);
        ok = CGImageDestinationFinalize(dest);
        CFRelease(dest);
    }
    CGImageRelease(image);
    return ok;
}

static uint8_t QCGraySample(const QCGray *g, double x, double y, uint8_t fallback) {
    if (!g || !g->pixels) { return fallback; }
    if (x < 0.0 || y < 0.0 || x > (double)(g->width - 1) || y > (double)(g->height - 1)) {
        return fallback;
    }
    int x0 = (int)floor(x);
    int y0 = (int)floor(y);
    int x1 = x0 + 1 < g->width ? x0 + 1 : x0;
    int y1 = y0 + 1 < g->height ? y0 + 1 : y0;
    double fx = x - x0, fy = y - y0;
    double a = g->pixels[(size_t)y0 * g->width + x0];
    double b = g->pixels[(size_t)y0 * g->width + x1];
    double c = g->pixels[(size_t)y1 * g->width + x0];
    double d = g->pixels[(size_t)y1 * g->width + x1];
    double v = (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy;
    return (uint8_t)lrint(fmax(0.0, fmin(255.0, v)));
}

#pragma mark - 变换算子

static QCGray QCRotate(const QCGray *src, double degrees, int pad, uint8_t bg) {
    double th = degrees * M_PI / 180.0;
    double cs = cos(th), sn = sin(th);
    int w = (int)ceil(fabs((double)src->width * cs) + fabs((double)src->height * sn)) + pad * 2;
    int h = (int)ceil(fabs((double)src->width * sn) + fabs((double)src->height * cs)) + pad * 2;
    QCGray out = QCGrayMake(w, h, bg);
    if (!out.pixels) { return out; }
    double scx = (double)src->width * 0.5, scy = (double)src->height * 0.5;
    double dcx = (double)w * 0.5, dcy = (double)h * 0.5;
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            double dx = (double)x + 0.5 - dcx, dy = (double)y + 0.5 - dcy;
            double sx = dx * cs + dy * sn + scx;
            double sy = -dx * sn + dy * cs + scy;
            out.pixels[(size_t)y * w + x] = QCGraySample(src, sx - 0.5, sy - 0.5, bg);
        }
    }
    return out;
}

static QCGray QCPerspective(const QCGray *src, double topInset, double bottomInset,
                            double shearTop, double shearBottom, int pad, uint8_t bg) {
    int w = src->width + pad * 2;
    int h = src->height + pad * 2 + (int)(fabs(shearTop) + fabs(shearBottom)) / 2;
    QCGray out = QCGrayMake(w, h, bg);
    if (!out.pixels) { return out; }
    double topY = pad + fabs(shearTop) * 0.5;
    double botY = topY + src->height;
    double leftTop = pad + topInset + shearTop;
    double rightTop = w - pad - topInset + shearTop;
    double leftBot = pad + bottomInset + shearBottom;
    double rightBot = w - pad - bottomInset + shearBottom;
    for (int y = 0; y < h; y++) {
        double v = ((double)y + 0.5 - topY) / (botY - topY);
        if (v < 0.0 || v > 1.0) { continue; }
        double lx = leftTop * (1 - v) + leftBot * v;
        double rx = rightTop * (1 - v) + rightBot * v;
        for (int x = 0; x < w; x++) {
            double u = ((double)x + 0.5 - lx) / (rx - lx);
            if (u < 0.0 || u > 1.0) { continue; }
            out.pixels[(size_t)y * w + x] =
                QCGraySample(src, u * (src->width - 1), v * (src->height - 1), bg);
        }
    }
    return out;
}

static QCGray QCBarrel(const QCGray *src, double k, int pad, uint8_t bg) {
    int w = src->width + pad * 2, h = src->height + pad * 2;
    QCGray out = QCGrayMake(w, h, bg);
    if (!out.pixels) { return out; }
    double scx = (double)src->width * 0.5, scy = (double)src->height * 0.5;
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            double nx = ((double)x + 0.5 - w * 0.5) / (src->width * 0.5);
            double ny = ((double)y + 0.5 - h * 0.5) / (src->height * 0.5);
            double r2 = nx * nx + ny * ny;
            double scale = 1.0 + k * r2;
            double sx = nx * scale * (src->width * 0.5) + scx;
            double sy = ny * scale * (src->height * 0.5) + scy;
            out.pixels[(size_t)y * w + x] = QCGraySample(src, sx - 0.5, sy - 0.5, bg);
        }
    }
    return out;
}

static QCGray QCWrinkle(const QCGray *src, double ampX, double ampY, int pad, uint8_t bg,
                        double creaseStrength) {
    int w = src->width + pad * 2, h = src->height + pad * 2;
    QCGray out = QCGrayMake(w, h, bg);
    if (!out.pixels) { return out; }
    double cx = (double)w * 0.5, cy = (double)h * 0.5;
    double scx = (double)src->width * 0.5, scy = (double)src->height * 0.5;
    double foldY = cy - src->height * 0.08;
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            double fx = ((double)x + 0.5 - cx) / (double)src->width;
            double fy = ((double)y + 0.5 - cy) / (double)src->height;
            double sx = (double)x + 0.5 - cx + ampX * sin(2 * M_PI * fy + 0.4) +
                        0.35 * ampX * sin(4 * M_PI * fy);
            double sy = (double)y + 0.5 - cy + ampY * sin(2 * M_PI * fx + 0.9);
            double sxf = sx + scx - 0.5;
            double syf = sy + scy - 0.5;
            uint8_t v = QCGraySample(src, sxf, syf, bg);
            double d = ((double)y - foldY) / fmax(2.0, src->height * 0.025);
            double crease = exp(-0.5 * d * d) * creaseStrength;
            double outv = (double)v * (1.0 - crease);
            if (outv < 0) outv = 0;
            out.pixels[(size_t)y * w + x] = (uint8_t)lrint(outv);
        }
    }
    return out;
}

static QCGray QCBlur3x3(const QCGray *src, int passes) {
    QCGray out = QCGrayMake(src->width, src->height, 255);
    if (!out.pixels) { return out; }
    memcpy(out.pixels, src->pixels, (size_t)src->width * src->height);
    uint8_t *tmp = (uint8_t *)malloc((size_t)src->width * src->height);
    if (!tmp) { return out; }
    for (int pass = 0; pass < passes; pass++) {
        int w = out.width, h = out.height;
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int xm = x > 0 ? x - 1 : x, xp = x + 1 < w ? x + 1 : x;
                int s = out.pixels[(size_t)y * w + xm] + 2 * out.pixels[(size_t)y * w + x] +
                        out.pixels[(size_t)y * w + xp];
                tmp[(size_t)y * w + x] = (uint8_t)((s + 2) / 4);
            }
        }
        for (int y = 0; y < h; y++) {
            int ym = y > 0 ? y - 1 : y, yp = y + 1 < h ? y + 1 : y;
            for (int x = 0; x < w; x++) {
                int s = tmp[(size_t)ym * w + x] + 2 * tmp[(size_t)y * w + x] +
                        tmp[(size_t)yp * w + x];
                out.pixels[(size_t)y * w + x] = (uint8_t)((s + 2) / 4);
            }
        }
    }
    free(tmp);
    return out;
}

static void QCMotionBlur(QCGray *g, int radius, BOOL horizontal) {
    int w = g->width, h = g->height;
    uint8_t *tmp = (uint8_t *)malloc((size_t)w * h);
    if (!tmp) { return; }
    int win = radius * 2 + 1;
    if (horizontal) {
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int sum = 0;
                for (int dx = -radius; dx <= radius; dx++) {
                    int xx = x + dx; if (xx < 0) xx = 0; if (xx >= w) xx = w - 1;
                    sum += g->pixels[(size_t)y * w + xx];
                }
                tmp[(size_t)y * w + x] = (uint8_t)(sum / win);
            }
        }
    } else {
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int sum = 0;
                for (int dy = -radius; dy <= radius; dy++) {
                    int yy = y + dy; if (yy < 0) yy = 0; if (yy >= h) yy = h - 1;
                    sum += g->pixels[(size_t)yy * w + x];
                }
                tmp[(size_t)y * w + x] = (uint8_t)(sum / win);
            }
        }
    }
    memcpy(g->pixels, tmp, (size_t)w * h);
    free(tmp);
}

static void QCGlare(QCGray *g, double cx, double cy, double rx, double ry,
                    double coreFrac, double strength) {
    for (int y = 0; y < g->height; y++) {
        for (int x = 0; x < g->width; x++) {
            double dx = ((double)x - cx) / rx, dy = ((double)y - cy) / ry;
            double r = sqrt(dx * dx + dy * dy);
            if (r >= 1.0) { continue; }
            uint8_t *p = &g->pixels[(size_t)y * g->width + x];
            if (r <= coreFrac) { *p = 253; }
            else {
                double f = strength * (1.0 - (r - coreFrac) / (1.0 - coreFrac));
                double v = (double)(*p) * (1.0 - f) + 252.0 * f;
                if (v > 255) v = 255;
                *p = (uint8_t)lrint(v);
            }
        }
    }
}

static void QCShadow(const QCGray *src, QCGray *dst, double leftFactor, double rightFactor,
                     double topFactor, double botFactor, uint32_t seed, int noise) {
    for (int y = 0; y < src->height; y++) {
        double fy = (double)y / (double)(src->height - 1);
        double vf = topFactor * (1 - fy) + botFactor * fy;
        for (int x = 0; x < src->width; x++) {
            double fx = (double)x / (double)(src->width - 1);
            double hf = leftFactor * (1 - fx) + rightFactor * fx;
            double v = src->pixels[(size_t)y * src->width + x] * hf * vf;
            if (noise > 0) {
                seed = seed * 1664525u + 1013904223u;
                v += (int)((seed >> 24) % (uint32_t)(2 * noise + 1)) - noise;
            }
            if (v < 0) v = 0; if (v > 255) v = 255;
            dst->pixels[(size_t)y * src->width + x] = (uint8_t)lrint(v);
        }
    }
}

static void QCLowContrastNoise(const QCGray *src, QCGray *dst, double contrast, int noise,
                               uint32_t seed) {
    for (int i = 0; i < src->width * src->height; i++) {
        double v = 128.0 + ((double)src->pixels[i] - 128.0) * contrast;
        seed = seed * 1664525u + 1013904223u;
        v += (int)((seed >> 24) % (uint32_t)(2 * noise + 1)) - noise;
        if (v < 0) v = 0; if (v > 255) v = 255;
        dst->pixels[i] = (uint8_t)lrint(v);
    }
}

static void QCOcclude(QCGray *g, int x0, int y0, int x1, int y1, uint8_t value) {
    if (x0 < 0) x0 = 0; if (y0 < 0) y0 = 0;
    if (x1 > g->width) x1 = g->width; if (y1 > g->height) y1 = g->height;
    for (int y = y0; y < y1; y++) {
        memset(g->pixels + (size_t)y * g->width + x0, value, (size_t)(x1 - x0));
    }
}

static void QCAddNoise(QCGray *g, int range, uint32_t seed) {
    for (int i = 0; i < g->width * g->height; i++) {
        seed = seed * 1664525u + 1013904223u;
        int v = (int)g->pixels[i] + (int)((seed >> 24) % (uint32_t)(2 * range + 1)) - range;
        if (v < 0) v = 0; if (v > 255) v = 255;
        g->pixels[i] = (uint8_t)v;
    }
}

static QCGray QCPasteCentered(const QCGray *src, int w, int h, uint8_t bg) {
    QCGray out = QCGrayMake(w, h, bg);
    if (!out.pixels) { return out; }
    int ox = (w - src->width) / 2, oy = (h - src->height) / 2;
    for (int y = 0; y < src->height; y++) {
        int dy = y + oy;
        if (dy < 0 || dy >= h) continue;
        for (int x = 0; x < src->width; x++) {
            int dx = x + ox;
            if (dx < 0 || dx >= w) continue;
            out.pixels[(size_t)dy * w + dx] = src->pixels[(size_t)y * src->width + x];
        }
    }
    return out;
}

#pragma mark - Manifest

static void QCAppendManifest(NSString *dir, NSString *file, NSString *category, NSString *scenario,
                             NSString *symbology, NSString *expectedType, NSArray<NSString *> *expected,
                             BOOL multi, BOOL noDecode, NSString *notes) {
    NSString *path = [dir stringByAppendingPathComponent:@"manifest.json"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSMutableArray *entries = data ? [[NSJSONSerialization JSONObjectWithData:data options:0 error:nil] mutableCopy] : [NSMutableArray array];
    if (![entries isKindOfClass:[NSMutableArray class]]) { entries = [NSMutableArray array]; }
    NSMutableArray *filtered = [NSMutableArray array];
    for (NSDictionary *e in entries) {
        if (![e[@"file"] isEqual:file]) { [filtered addObject:e]; }
    }
    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    m[@"file"] = file;
    m[@"category"] = category;
    m[@"scenario"] = scenario;
    m[@"symbology"] = symbology;
    m[@"expected"] = expected ?: @[];
    m[@"multi"] = @(multi);
    m[@"expect_no_decode"] = @(noDecode);
    m[@"notes"] = notes ?: @"";
    if (expectedType.length > 0) { m[@"expected_type"] = expectedType; }
    [filtered addObject:m];
    NSData *out = [NSJSONSerialization dataWithJSONObject:filtered
                                                  options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                    error:nil];
    NSMutableData *md = [out mutableCopy];
    [md appendData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [md writeToFile:path atomically:YES];
}

#pragma mark - 基础码图

static QC1DGenerateOptions QC1DOpts(int moduleWidth, int height) {
    QC1DGenerateOptions o = QC1DGenerateOptionsDefault();
    o.moduleWidth = moduleWidth;
    o.height = height;
    o.quietZone = 12;
    return o;
}

static QC2DGenerateOptions QC2DOpts(int scale) {
    QC2DGenerateOptions o = QC2DGenerateOptionsDefault();
    o.scale = scale;
    o.quietZone = 6;
    return o;
}

static QCGray QC1DBase(NSString *text, QC1DBarcodeType type, int moduleWidth, int height) {
    QC1DGenerateOptions o = QC1DOpts(moduleWidth, height);
    CGImageRef img = QC1DCreateImage(text, type, &o, NULL);
    QCGray g = QCGrayFromCGImage(img);
    if (img) CGImageRelease(img);
    return g;
}

static QCGray QC2DBase(NSString *text, QC2DBarcodeType type, int scale) {
    QC2DGenerateOptions o = QC2DOpts(scale);
    CGImageRef img = QC2DCreateImage(text, type, &o, NULL);
    QCGray g = QCGrayFromCGImage(img);
    if (img) CGImageRelease(img);
    return g;
}

static void QC1DWrite(NSString *dir, QCGray *g, NSString *file, NSString *category,
                      NSString *scenario, NSString *symbology, NSString *text, NSString *notes) {
    if (!g->pixels) { fprintf(stderr, "FAIL build %s\n", file.UTF8String); return; }
    BOOL ok = QCGrayWritePNG(g, [dir stringByAppendingPathComponent:file]);
    printf("%s %s (%dx%d)\n", ok ? "WROTE" : "FAIL", file.UTF8String, g->width, g->height);
    if (ok) {
        QCAppendManifest(dir, file, category, scenario, symbology, @"", @[text], NO, NO, notes);
    }
    QCGrayFree(g);
}

static void QC2DWrite(NSString *dir, QCGray *g, NSString *file, NSString *category,
                      NSString *scenario, NSString *symbology, NSString *type, NSString *text,
                      NSString *notes) {
    if (!g->pixels) { fprintf(stderr, "FAIL build %s\n", file.UTF8String); return; }
    BOOL ok = QCGrayWritePNG(g, [dir stringByAppendingPathComponent:file]);
    printf("%s %s (%dx%d)\n", ok ? "WROTE" : "FAIL", file.UTF8String, g->width, g->height);
    if (ok) {
        QCAppendManifest(dir, file, category, scenario, symbology, type, @[text], NO, NO, notes);
    }
    QCGrayFree(g);
}

#pragma mark - main

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "用法: generate_oned_twod_robust_test_images <TestImages 目录>\n");
            return 2;
        }
        NSString *root = [NSString stringWithUTF8String:argv[1]];
        NSString *onedDir = [root stringByAppendingPathComponent:@"OneD"];
        NSString *twodDir = [root stringByAppendingPathComponent:@"TwoD"];

        // ---------------- OneD ----------------
        const int mw = 4, bh = 140;
        QCGray c128Base = QC1DBase(@"Code128-ROBUST-2026", QC1DBarcodeTypeCode128, mw, bh);
        QCGray c128Short = QC1DBase(@"LOW-CONTRAST-1D", QC1DBarcodeTypeCode128, mw, bh);
        QCGray eanBase = QC1DBase(@"4006381333931", QC1DBarcodeTypeEAN13, mw, bh);
        QCGray c39Base = QC1DBase(@"CODE39-ROBUST", QC1DBarcodeTypeCode39, mw, bh);
        QCGray itfBase = QC1DBase(@"12345678901231", QC1DBarcodeTypeITF, mw, bh);

        QCGray g = QCRotate(&c128Base, 12.0, 40, 245);
        QC1DWrite(onedDir, &g, @"18_code128_skew_12deg.png", @"几何变形", @"code128_skew_12deg",
                  @"Code 128", @"Code128-ROBUST-2026", @"12 度细粒度歪斜（未命中 10 度整数角档位），验证细分角度与扫描线穿透。");

        g = QCRotate(&c128Base, 35.0, 60, 245);
        QC1DWrite(onedDir, &g, @"19_code128_skew_35deg.png", @"几何变形", @"code128_skew_35deg",
                  @"Code 128", @"Code128-ROBUST-2026", @"35 度斜拍，验证多角度扫描线。");

        g = QCPerspective(&c128Base, 55, 8, 5, -4, 30, 245);
        QC1DWrite(onedDir, &g, @"20_code128_perspective.png", @"几何变形", @"code128_perspective",
                  @"Code 128", @"Code128-ROBUST-2026", @"上窄下宽梯形透视 + 轻微错切，左右条空宽度随高度变化。");

        g = QCBarrel(&c128Base, 0.16, 30, 245);
        QC1DWrite(onedDir, &g, @"21_code128_barrel_distortion.png", @"几何变形", @"code128_barrel_distortion",
                  @"Code 128", @"Code128-ROBUST-2026", @"水平方向桶形非线性缩放，模拟纸张曲面导致的模块宽度渐变。");

        g = QCWrinkle(&c128Base, 7.0, 3.0, 30, 242, 0.35);
        QC1DWrite(onedDir, &g, @"22_code128_wrinkle_wave.png", @"褶皱", @"code128_wrinkle_wave",
                  @"Code 128", @"Code128-ROBUST-2026", @"正弦褶皱位移 + 横向折痕阴影，条空边缘呈波浪形。");

        g = QCBlur3x3(&c128Base, 1);
        QC1DWrite(onedDir, &g, @"23_code128_defocus_blur.png", @"模糊", @"code128_defocus_blur",
                  @"Code 128", @"Code128-ROBUST-2026", @"3x3 高斯失焦模糊（模块 4px）。");

        g = QCGrayMake(c128Base.width, c128Base.height, 245);
        memcpy(g.pixels, c128Base.pixels, (size_t)c128Base.width * c128Base.height);
        QCMotionBlur(&g, 2, YES);
        QC1DWrite(onedDir, &g, @"24_code128_motion_blur.png", @"模糊", @"code128_motion_blur",
                  @"Code 128", @"Code128-ROBUST-2026", @"水平 5 样本均值运动模糊，模拟手持拍摄抖动。");

        g = QCGrayMake(c128Base.width, c128Base.height, 245);
        memcpy(g.pixels, c128Base.pixels, (size_t)c128Base.width * c128Base.height);
        QCGlare(&g, c128Base.width * 0.48, c128Base.height * 0.48,
                c128Base.width * 0.26, c128Base.height * 0.55, 0.30, 0.85);
        QC1DWrite(onedDir, &g, @"25_code128_glare.png", @"反光", @"code128_glare",
                  @"Code 128", @"Code128-ROBUST-2026", @"条码中段局部高光核心 + 洗白晕边，覆盖部分条空。");

        g = QCGrayMake(c128Base.width, c128Base.height, 245);
        QCShadow(&c128Base, &g, 1.0, 0.34, 1.0, 0.55, 7, 4);
        QC1DWrite(onedDir, &g, @"26_code128_shadow_gradient.png", @"遮挡污损", @"code128_shadow_gradient",
                  @"Code 128", @"Code128-ROBUST-2026", @"从左到右、从上到下的强光照梯度 + 轻微噪声，验证逐行阈值。");

        g = QCGrayMake(c128Base.width, c128Base.height, 245);
        memcpy(g.pixels, c128Base.pixels, (size_t)c128Base.width * c128Base.height);
        QCOcclude(&g, (int)(c128Base.width * 0.35), (int)(c128Base.height * 0.05),
                  (int)(c128Base.width * 0.60), (int)(c128Base.height * 0.62), 248);
        QC1DWrite(onedDir, &g, @"27_code128_occlusion_white.png", @"遮挡污损", @"code128_occlusion_white",
                  @"Code 128", @"Code128-ROBUST-2026", @"上半部白色污损遮挡约 40% 条码高度与中段宽度，下半部保留完整扫描线。");

        g = QCGrayMake(c128Base.width, c128Base.height, 245);
        memcpy(g.pixels, c128Base.pixels, (size_t)c128Base.width * c128Base.height);
        QCOcclude(&g, (int)(c128Base.width * 0.15), (int)(c128Base.height * 0.36),
                  (int)(c128Base.width * 0.30), (int)(c128Base.height * 0.95), 8);
        QC1DWrite(onedDir, &g, @"28_code128_occlusion_black.png", @"遮挡污损", @"code128_occlusion_black",
                  @"Code 128", @"Code128-ROBUST-2026", @"下半部黑色污损遮挡左侧一段，顶部仍保留可扫描线。");

        g = QCWrinkle(&eanBase, 5.0, 2.0, 30, 242, 0.30);
        QC1DWrite(onedDir, &g, @"29_ean13_wrinkle_wave.png", @"褶皱", @"ean13_wrinkle_wave",
                  @"EAN-13", @"4006381333931", @"EAN-13 褶皱位移与折痕阴影，验证定长码制容错。");

        g = QCPerspective(&c39Base, 40, 8, 4, -3, 30, 245);
        QC1DWrite(onedDir, &g, @"30_code39_perspective.png", @"几何变形", @"code39_perspective",
                  @"Code 39", @"CODE39-ROBUST", @"Code 39 梯形透视，验证宽窄条比估计。");

        g = QCGrayMake(itfBase.width, itfBase.height, 245);
        memcpy(g.pixels, itfBase.pixels, (size_t)itfBase.width * itfBase.height);
        QCGlare(&g, itfBase.width * 0.62, itfBase.height * 0.50,
                itfBase.width * 0.22, itfBase.height * 0.50, 0.25, 0.80);
        QC1DWrite(onedDir, &g, @"31_itf14_glare.png", @"反光", @"itf14_glare",
                  @"ITF-14", @"12345678901231", @"ITF-14 右侧局部强反光，验证低冗余条码的抗反光能力。");

        g = QCGrayMake(c128Short.width, c128Short.height, 245);
        QCLowContrastNoise(&c128Short, &g, 0.38, 6, 17);
        QC1DWrite(onedDir, &g, @"32_code128_low_contrast_noise.png", @"低对比度", @"code128_low_contrast_noise",
                  @"Code 128", @"LOW-CONTRAST-1D", @"低对比度压缩到 38% 并叠加 ±6 噪声。");

        QCGrayFree(&c128Base); QCGrayFree(&c128Short); QCGrayFree(&eanBase);
        QCGrayFree(&c39Base); QCGrayFree(&itfBase);

        // ---------------- TwoD ----------------
        const int ts = 6;
        // 二维褶皱位移约 0.67 个模块，与二维码褶皱鲁棒用例强度一致。
        const double wrAmp = 4.0;
        const double wrCrease = 0.35;
        QCGray pdf = QC2DBase(@"PDF417-ROBUST-2026", QC2DBarcodeTypePDF417, ts);
        QCGray dm = QC2DBase(@"DM-ROBUST-2026", QC2DBarcodeTypeDataMatrix, ts);
        QCGray az = QC2DBase(@"AZTEC-ROBUST-2026", QC2DBarcodeTypeAztec, ts);

        g = QCRotate(&pdf, 15.0, 50, 245);
        QC2DWrite(twodDir, &g, @"08_pdf417_skew_15deg.png", @"几何变形", @"pdf417_skew_15deg",
                  @"PDF417", @"PDF417", @"PDF417-ROBUST-2026", @"15 度细粒度歪斜，验证斜角检测。");

        g = QCRotate(&dm, 25.0, 60, 245);
        QC2DWrite(twodDir, &g, @"09_datamatrix_skew_25deg.png", @"几何变形", @"datamatrix_skew_25deg",
                  @"Data Matrix", @"DataMatrix", @"DM-ROBUST-2026", @"Data Matrix 25 度旋转。");

        g = QCPerspective(&az, 45, 12, 6, -5, 40, 245);
        QC2DWrite(twodDir, &g, @"10_aztec_perspective.png", @"几何变形", @"aztec_perspective",
                  @"Aztec", @"Aztec", @"AZTEC-ROBUST-2026", @"Aztec 梯形透视 + 轻微错切。");

        g = QCPerspective(&pdf, 40, 10, 4, -3, 40, 245);
        QC2DWrite(twodDir, &g, @"11_pdf417_perspective.png", @"几何变形", @"pdf417_perspective",
                  @"PDF417", @"PDF417", @"PDF417-ROBUST-2026", @"PDF417 梯形透视，行高与列宽不均匀。");

        g = QCWrinkle(&dm, wrAmp, wrAmp * 0.75, 45, 255, wrCrease);
        QC2DWrite(twodDir, &g, @"12_datamatrix_wrinkle_crease.png", @"褶皱", @"datamatrix_wrinkle_crease",
                  @"Data Matrix", @"DataMatrix", @"DM-ROBUST-2026", @"Data Matrix 正弦褶皱位移 + 横向折痕阴影。");

        g = QCWrinkle(&az, wrAmp, wrAmp * 0.75, 45, 255, wrCrease);
        QC2DWrite(twodDir, &g, @"13_aztec_wrinkle_crease.png", @"褶皱", @"aztec_wrinkle_crease",
                  @"Aztec", @"Aztec", @"AZTEC-ROBUST-2026", @"Aztec 褶皱位移 + 折痕阴影。");

        g = QCBlur3x3(&pdf, 1);
        QC2DWrite(twodDir, &g, @"14_pdf417_defocus_blur.png", @"模糊", @"pdf417_defocus_blur",
                  @"PDF417", @"PDF417", @"PDF417-ROBUST-2026", @"PDF417 3x3 高斯失焦模糊。");

        g = QCGrayMake(dm.width, dm.height, 245);
        memcpy(g.pixels, dm.pixels, (size_t)dm.width * dm.height);
        QCMotionBlur(&g, 2, YES);
        QC2DWrite(twodDir, &g, @"15_datamatrix_motion_blur.png", @"模糊", @"datamatrix_motion_blur",
                  @"Data Matrix", @"DataMatrix", @"DM-ROBUST-2026", @"Data Matrix 水平 5 样本运动模糊。");

        g = QCGrayMake(az.width, az.height, 245);
        memcpy(g.pixels, az.pixels, (size_t)az.width * az.height);
        QCGlare(&g, az.width * 0.55, az.height * 0.45, az.width * 0.30, az.height * 0.32, 0.28, 0.85);
        QC2DWrite(twodDir, &g, @"16_aztec_glare.png", @"反光", @"aztec_glare",
                  @"Aztec", @"Aztec", @"AZTEC-ROBUST-2026", @"Aztec 局部高光核心与洗白晕边。");

        g = QCGrayMake(dm.width, dm.height, 245);
        QCShadow(&dm, &g, 1.0, 0.36, 1.0, 0.58, 23, 4);
        QC2DWrite(twodDir, &g, @"17_datamatrix_shadow_gradient.png", @"遮挡污损", @"datamatrix_shadow_gradient",
                  @"Data Matrix", @"DataMatrix", @"DM-ROBUST-2026", @"Data Matrix 强阴影梯度 + 轻微噪声。");

        g = QCGrayMake(pdf.width, pdf.height, 245);
        QCLowContrastNoise(&pdf, &g, 0.42, 5, 31);
        QC2DWrite(twodDir, &g, @"18_pdf417_low_contrast_noise.png", @"低对比度", @"pdf417_low_contrast_noise",
                  @"PDF417", @"PDF417", @"PDF417-ROBUST-2026", @"PDF417 低对比度 42% + ±5 噪声。");

        g = QCGrayMake(az.width, az.height, 245);
        memcpy(g.pixels, az.pixels, (size_t)az.width * az.height);
        QCOcclude(&g, (int)(az.width * 0.58), (int)(az.height * 0.18),
                  (int)(az.width * 0.78), (int)(az.height * 0.36), 248);
        QC2DWrite(twodDir, &g, @"19_aztec_occlusion_white.png", @"遮挡污损", @"aztec_occlusion_white",
                  @"Aztec", @"Aztec", @"AZTEC-ROBUST-2026", @"Aztec 数据区局部白色遮挡，验证纠错恢复。");

        // 多码：PDF417 与 Aztec 横向并排
        {
            int gap = 40;
            int W = pdf.width + az.width + gap + 80;
            int H = (pdf.height > az.height ? pdf.height : az.height) + 80;
            QCGray multi = QCGrayMake(W, H, 245);
            int x0 = 40, y0 = (H - pdf.height) / 2;
            for (int y = 0; y < pdf.height; y++)
                for (int x = 0; x < pdf.width; x++)
                    multi.pixels[(size_t)(y0 + y) * W + (x0 + x)] = pdf.pixels[(size_t)y * pdf.width + x];
            int ax = 40 + pdf.width + gap, ay = (H - az.height) / 2;
            for (int y = 0; y < az.height; y++)
                for (int x = 0; x < az.width; x++)
                    multi.pixels[(size_t)(ay + y) * W + (ax + x)] = az.pixels[(size_t)y * az.width + x];
            NSString *file = @"20_multi_pdf417_aztec.png";
            BOOL ok = QCGrayWritePNG(&multi, [twodDir stringByAppendingPathComponent:file]);
            printf("%s %s (%dx%d)\n", ok ? "WROTE" : "FAIL", file.UTF8String, W, H);
            if (ok) {
                QCAppendManifest(twodDir, file, @"多码", @"multi_pdf417_aztec", @"PDF417 + Aztec", @"",
                                 @[@"PDF417-ROBUST-2026", @"AZTEC-ROBUST-2026"], YES, NO,
                                 @"同一画幅横向并排 PDF417 与 Aztec，multi=YES 应返回两个结果。");
            }
            QCGrayFree(&multi);
        }

        g = QCBarrel(&dm, 0.10, 35, 255);
        QC2DWrite(twodDir, &g, @"21_datamatrix_barrel_distortion.png", @"几何变形",
                  @"datamatrix_barrel_distortion", @"Data Matrix", @"DataMatrix", @"DM-ROBUST-2026",
                  @"Data Matrix 非线性桶形扭曲，模块行列间距随位置缓变。");

        g = QCBarrel(&az, 0.10, 35, 255);
        QC2DWrite(twodDir, &g, @"22_aztec_barrel_distortion.png", @"几何变形",
                  @"aztec_barrel_distortion", @"Aztec", @"Aztec", @"AZTEC-ROBUST-2026",
                  @"Aztec 非线性桶形扭曲，定位环与模块均发生几何变形。");

        g = QCBarrel(&pdf, 0.08, 35, 255);
        QC2DWrite(twodDir, &g, @"23_pdf417_barrel_distortion.png", @"几何变形",
                  @"pdf417_barrel_distortion", @"PDF417", @"PDF417", @"PDF417-ROBUST-2026",
                  @"PDF417 桶形扭曲，行边界与列宽轻微弯曲。");

        g = QCGrayMake(dm.width, dm.height, 255);
        memcpy(g.pixels, dm.pixels, (size_t)dm.width * dm.height);
        QCOcclude(&g, (int)(dm.width * 0.18), (int)(dm.height * 0.30),
                  (int)(dm.width * 0.42), (int)(dm.height * 0.54), 248);
        QC2DWrite(twodDir, &g, @"24_datamatrix_occlusion_white.png", @"遮挡污损",
                  @"datamatrix_occlusion_white", @"Data Matrix", @"DataMatrix", @"DM-ROBUST-2026",
                  @"Data Matrix 内部局部白色污损，验证 ECC200 纠错恢复。");

        QCGrayFree(&pdf); QCGrayFree(&dm); QCGrayFree(&az);
        printf("OneD/TwoD 鲁棒性样本生成完成\n");
    }
    return 0;
}
