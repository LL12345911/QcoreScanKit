//
//  QCFilters.h
//  QCore
//
//  图像增强与滤波：CLAHE、高斯模糊、锐化、中值、双三次放大与区域缩小。
//

#import "QCImageProc.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>
#import <Accelerate/Accelerate.h>

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"

static inline uint8_t QCClampByteInt(int32_t v) {
    if (v <= 0) { return 0; }
    if (v >= 255) { return 255; }
    return (uint8_t)v;
}

/// QCClampInt：图像处理与特征提取计算。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @param lo 参数 lo，用于控制当前方法的处理逻辑。
/// @param hi 参数 hi，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
static inline int QCClampInt(int v, int lo, int hi) {
    if (v < lo) { return lo; }
    if (v > hi) { return hi; }
    return v;
}

/// QCMinInt：图像处理与特征提取计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @return 返回计算结果。
static inline int QCMinInt(int a, int b) { return a < b ? a : b; }
/// QCMaxInt：图像处理与特征提取计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @return 返回计算结果。
static inline int QCMaxInt(int a, int b) { return a > b ? a : b; }

#pragma mark - CLAHE

/// QCCLAHE：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param tileGrid 参数 tileGrid，用于控制当前方法的处理逻辑。
/// @param clipLimit 参数 clipLimit，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCGrayImage *QCCLAHE(QCGrayImage *g, int tileGrid, double clipLimit) {
    if (!g || g.width <= 0 || g.height <= 0) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    int w = g.width, h = g.height;
    if (tileGrid <= 0) { tileGrid = 8; }
    int gx = QCMinInt(tileGrid, w);
    int gy = QCMinInt(tileGrid, h);
    BOOL par = w * h >= 131072;
    const uint8_t *pix = g.pix;

    int *xBounds = (int *)malloc((size_t)(gx + 1) * sizeof(int));
    int *yBounds = (int *)malloc((size_t)(gy + 1) * sizeof(int));
    if (!xBounds || !yBounds) {
        // 极端内存不足时释放已分配块并返回空图，避免对 NULL 写入。
        free(xBounds);
        free(yBounds);
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    for (int i = 0; i <= gx; i++) { xBounds[i] = i * w / gx; }
    for (int j = 0; j <= gy; j++) { yBounds[j] = j * h / gy; }

    float *luts = (float *)calloc((size_t)gx * (size_t)gy * 256, sizeof(float));
    if (!luts) {
        free(xBounds);
        free(yBounds);
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    QCParallelFor(gy, par, ^(int ty0, int ty1) {
        for (int ty = ty0; ty < ty1; ty++) {
            int y0 = yBounds[ty], y1 = yBounds[ty + 1];
            for (int tx = 0; tx < gx; tx++) {
                int x0 = xBounds[tx], x1 = xBounds[tx + 1];
                int area = (x1 - x0) * (y1 - y0);
                if (area <= 0) { continue; }
                int hist[256];
                memset(hist, 0, sizeof(hist));
                for (int y = y0; y < y1; y++) {
                    const uint8_t *row = pix + y * w + x0;
                    for (int x = 0; x < x1 - x0; x++) { hist[row[x]]++; }
                }
                if (clipLimit > 0.0) {
                    int clipVal = (int)round(clipLimit * (double)area / 256.0);
                    if (clipVal < 1) { clipVal = 1; }
                    int excess = 0;
                    for (int b = 0; b < 256; b++) {
                        if (hist[b] > clipVal) {
                            excess += hist[b] - clipVal;
                            hist[b] = clipVal;
                        }
                    }
                    int avgInc = excess / 256;
                    int rem = excess % 256;
                    if (avgInc > 0) {
                        for (int b = 0; b < 256; b++) { hist[b] += avgInc; }
                    }
                    if (rem > 0) {
                        int step = 256 / rem;
                        if (step < 1) { step = 1; }
                        for (int i = 0; i < rem; i++) {
                            int bin = (i * step) % 256;
                            hist[bin]++;
                        }
                    }
                }
                float *lut = luts + ((size_t)ty * (size_t)gx + (size_t)tx) * 256;
                int cdf = 0;
                float scale = (float)(255.0 / (double)area);
                for (int b = 0; b < 256; b++) {
                    cdf += hist[b];
                    lut[b] = (float)cdf * scale;
                }
            }
        }
    });

    double *cx = (double *)malloc((size_t)gx * sizeof(double));
    double *cy = (double *)malloc((size_t)gy * sizeof(double));
    if (!cx || !cy) {
        free(xBounds); free(yBounds); free(luts); free(cx); free(cy);
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    for (int tx = 0; tx < gx; tx++) {
        cx[tx] = 0.5 * (double)(xBounds[tx] + xBounds[tx + 1] - 1);
    }
    for (int ty = 0; ty < gy; ty++) {
        cy[ty] = 0.5 * (double)(yBounds[ty] + yBounds[ty + 1] - 1);
    }

    typedef struct { int i0, i1; float f; } QCInterp1D;
    QCInterp1D *xMap = (QCInterp1D *)calloc((size_t)w, sizeof(QCInterp1D));
    if (!xMap) {
        free(xBounds); free(yBounds); free(luts); free(cx); free(cy);
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    for (int x = 0; x < w; x++) {
        double fx = (double)x;
        if (gx == 1 || fx <= cx[0]) {
            xMap[x].i0 = 0; xMap[x].i1 = 0; xMap[x].f = 0.0f;
        } else if (fx >= cx[gx - 1]) {
            xMap[x].i0 = gx - 1; xMap[x].i1 = gx - 1; xMap[x].f = 0.0f;
        } else {
            int tx = 0;
            int txMax = gx - 2;
            while (tx < txMax && cx[tx + 1] < fx) { tx++; }
            double span = cx[tx + 1] - cx[tx];
            float alpha = 0.0f;
            if (span > 0.0) { alpha = (float)((fx - cx[tx]) / span); }
            xMap[x].i0 = tx; xMap[x].i1 = tx + 1; xMap[x].f = alpha;
        }
    }

    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:w height:h];
    uint8_t *dstPix = out.mutablePix;
    if (!dstPix) {
        // 输出缓冲分配失败时释放已分配的辅助表，避免内存泄漏。
        free(xBounds); free(yBounds); free(luts); free(cx); free(cy); free(xMap);
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    QCParallelFor(h, par, ^(int y0, int y1) {
        for (int y = y0; y < y1; y++) {
            double fy = (double)y;
            int ty0 = 0, ty1 = 0;
            float alphaY = 0.0f;
            if (gy == 1 || fy <= cy[0]) {
                ty0 = 0; ty1 = 0; alphaY = 0.0f;
            } else if (fy >= cy[gy - 1]) {
                ty0 = gy - 1; ty1 = gy - 1; alphaY = 0.0f;
            } else {
                int ty = 0;
                while (ty + 1 < gy && cy[ty + 1] < fy) { ty++; }
                double span = cy[ty + 1] - cy[ty];
                if (span > 0.0) { alphaY = (float)((fy - cy[ty]) / span); }
                ty0 = ty; ty1 = ty + 1;
            }
            const float *rowLuts0 = luts + (size_t)ty0 * (size_t)gx * 256;
            const float *rowLuts1 = luts + (size_t)ty1 * (size_t)gx * 256;
            const uint8_t *srcRow = pix + y * w;
            uint8_t *dstRow = dstPix + y * w;
            for (int x = 0; x < w; x++) {
                uint8_t v = srcRow[x];
                QCInterp1D xm = xMap[x];
                float v00 = rowLuts0[(size_t)xm.i0 * 256 + v];
                float v10 = rowLuts0[(size_t)xm.i1 * 256 + v];
                float v01 = rowLuts1[(size_t)xm.i0 * 256 + v];
                float v11 = rowLuts1[(size_t)xm.i1 * 256 + v];
                float top = v00 + xm.f * (v10 - v00);
                float bot = v01 + xm.f * (v11 - v01);
                dstRow[x] = (uint8_t)(top + alphaY * (bot - top) + 0.5f);
            }
        }
    });

    free(xBounds); free(yBounds); free(luts); free(cx); free(cy); free(xMap);
    return out;
}

#pragma mark - 高斯模糊 / 锐化

/// QCGaussianBlur3x3：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCGrayImage *QCGaussianBlur3x3(QCGrayImage *g) {
    if (!g || g.width <= 0 || g.height <= 0) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    int w = g.width, h = g.height;
    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:w height:h];
    const uint8_t *src = g.pix;
    uint8_t *dst = out.mutablePix;
    if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    if (w >= 3 && h >= 3) {
        // vImage 向量化卷积：3x3 高斯核 [1 2 1; 2 4 2; 1 2 1] / 16，边界复制，输出与原手写核一致。
        vImage_Buffer srcBuf;
        srcBuf.data = (void *)src;
        srcBuf.height = (vImagePixelCount)h;
        srcBuf.width = (vImagePixelCount)w;
        srcBuf.rowBytes = (size_t)w;
        vImage_Buffer dstBuf;
        dstBuf.data = (void *)dst;
        dstBuf.height = (vImagePixelCount)h;
        dstBuf.width = (vImagePixelCount)w;
        dstBuf.rowBytes = (size_t)w;
        static const int16_t kKernel[9] = { 1, 2, 1, 2, 4, 2, 1, 2, 1 };
        vImage_Error err = vImageConvolve_Planar8(&srcBuf, &dstBuf, NULL, 0, 0, kKernel, 3, 3, 16, 0, kvImageEdgeExtend);
        if (err == kvImageNoError) {
            return out;
        }
    }

    for (int y = 0; y < h; y++) {
        const uint8_t *r0 = src + QCMaxInt(0, y - 1) * w;
        const uint8_t *r1 = src + y * w;
        const uint8_t *r2 = src + QCMinInt(h - 1, y + 1) * w;
        uint8_t *d = dst + y * w;
        for (int x = 0; x < w; x++) {
            int xm = QCMaxInt(0, x - 1);
            int xp = QCMinInt(w - 1, x + 1);
            int sum = (int)r0[xm] + 2 * (int)r0[x] + (int)r0[xp] +
                      2 * (int)r1[xm] + 4 * (int)r1[x] + 2 * (int)r1[xp] +
                      (int)r2[xm] + 2 * (int)r2[x] + (int)r2[xp];
            d[x] = (uint8_t)((sum + 8) >> 4);
        }
    }
    return out;
}

/// QCUnsharpMask：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param amount 参数 amount，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCGrayImage *QCUnsharpMask(QCGrayImage *g, double amount) {
    if (!g || g.width <= 0 || g.height <= 0) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    if (amount == 0.0) { return [g clone]; }
    int w = g.width, h = g.height;
    QCGrayImage *blurImg = QCGaussianBlur3x3(g);
    if (!blurImg || blurImg.width != w || blurImg.height != h) {
        return [g clone];
    }
    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:w height:h];
    const uint8_t *src = g.pix;
    const uint8_t *blur = blurImg.pix;
    uint8_t *dst = out.mutablePix;
    if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    int32_t amtFP = (int32_t)round(amount * 256.0);
    int n = w * h;
    BOOL par = n >= 131072;
    QCParallelFor(n, par, ^(int s0, int s1) {
        for (int i = s0; i < s1; i++) {
            int32_t p = src[i];
            int32_t b = blur[i];
            dst[i] = QCClampByteInt(p + ((amtFP * (p - b) + 128) >> 8));
        }
    });
    return out;
}

/// 高斯大半径非锐化掩模：通过 sigma 控制模糊半径，恢复强失焦二维码的模块边缘对比。
/// @param g 输入灰度图。
/// @param sigma 高斯核标准差（像素），自动钳制到 0.8..12。
/// @param amount 锐化强度。
/// @return 锐化后的新灰度图；失败返回 nil。
QCGrayImage *QCUnsharpMaskGaussian(QCGrayImage *g, double sigma, double amount) {
    if (!g || g.width <= 0 || g.height <= 0) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    int w = g.width, h = g.height;
    if (amount == 0.0) { return [g clone]; }
    if (sigma < 0.8) { sigma = 0.8; }
    if (sigma > 12.0) { sigma = 12.0; }
    int rad = (int)ceil(sigma * 3.0);
    if (rad < 1) { rad = 1; }
    if (rad > 24) { rad = 24; }
    int klen = 2 * rad + 1;
    float *ker = (float *)calloc((size_t)klen, sizeof(float));
    float *tmp = (float *)malloc((size_t)w * (size_t)h * sizeof(float));
    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:w height:h];
    if (!ker || !tmp || !out || !out.mutablePix || !g.pix) {
        free(ker); free(tmp);
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    double sum = 0.0;
    for (int k = -rad; k <= rad; k++) {
        double v = exp(-(double)(k * k) / (2.0 * sigma * sigma));
        ker[k + rad] = (float)v;
        sum += v;
    }
    if (sum <= 0.0) { sum = 1.0; }
    for (int k = 0; k < klen; k++) { ker[k] = (float)(ker[k] / sum); }
    const uint8_t *src = g.pix;
    uint8_t *dst = out.mutablePix;

    // 水平方向高斯模糊。
    for (int y = 0; y < h; y++) {
        const uint8_t *row = src + (size_t)y * (size_t)w;
        float *trow = tmp + (size_t)y * (size_t)w;
        for (int x = 0; x < w; x++) {
            float acc = 0.0f;
            for (int k = -rad; k <= rad; k++) {
                int xx = x + k;
                if (xx < 0) { xx = 0; }
                else if (xx >= w) { xx = w - 1; }
                acc += (float)row[xx] * ker[k + rad];
            }
            trow[x] = acc;
        }
    }
    // 垂直方向高斯模糊并合成非锐化。
    float amt = (float)amount;
    for (int y = 0; y < h; y++) {
        uint8_t *orow = dst + (size_t)y * (size_t)w;
        const uint8_t *srow = src + (size_t)y * (size_t)w;
        for (int x = 0; x < w; x++) {
            float acc = 0.0f;
            for (int k = -rad; k <= rad; k++) {
                int yy = y + k;
                if (yy < 0) { yy = 0; }
                else if (yy >= h) { yy = h - 1; }
                acc += tmp[(size_t)yy * (size_t)w + x] * ker[k + rad];
            }
            float v = (float)srow[x] + amt * ((float)srow[x] - acc);
            if (v < 0.0f) { v = 0.0f; }
            else if (v > 255.0f) { v = 255.0f; }
            orow[x] = (uint8_t)lroundf(v);
        }
    }
    free(ker);
    free(tmp);
    return out;
}

/// QCLaplacianSharpen：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param strength 参数 strength，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCGrayImage *QCLaplacianSharpen(QCGrayImage *g, double strength) {
    if (!g || g.width <= 0 || g.height <= 0) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    if (strength == 0.0) { return [g clone]; }
    int w = g.width, h = g.height;
    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:w height:h];
    const uint8_t *src = g.pix;
    uint8_t *dst = out.mutablePix;
    if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    int32_t strFP = (int32_t)round(strength * 256.0);

    if (w < 3 || h < 3) {
        for (int y = 0; y < h; y++) {
            const uint8_t *rUp = src + QCMaxInt(0, y - 1) * w;
            const uint8_t *rMid = src + y * w;
            const uint8_t *rDown = src + QCMinInt(h - 1, y + 1) * w;
            uint8_t *d = dst + y * w;
            for (int x = 0; x < w; x++) {
                int xm = QCMaxInt(0, x - 1);
                int xp = QCMinInt(w - 1, x + 1);
                int32_t center = rMid[x];
                int32_t lap = 4 * center - (int32_t)rUp[x] - (int32_t)rDown[x] -
                              (int32_t)rMid[xm] - (int32_t)rMid[xp];
                d[x] = QCClampByteInt(center + ((strFP * lap + 128) >> 8));
            }
        }
        return out;
    }

    BOOL par = w * h >= 131072;
    QCParallelFor(h, par, ^(int y0, int y1) {
        for (int y = y0; y < y1; y++) {
            const uint8_t *rUp = src + QCMaxInt(0, y - 1) * w;
            const uint8_t *rMid = src + y * w;
            const uint8_t *rDown = src + QCMinInt(h - 1, y + 1) * w;
            uint8_t *d = dst + y * w;
            int32_t c0 = rMid[0];
            int32_t lap0 = 3 * c0 - (int32_t)rUp[0] - (int32_t)rDown[0] - (int32_t)rMid[1];
            d[0] = QCClampByteInt(c0 + ((strFP * lap0 + 128) >> 8));
            for (int x = 1; x < w - 1; x++) {
                int32_t c = rMid[x];
                int32_t lap = 4 * c - (int32_t)rUp[x] - (int32_t)rDown[x] -
                              (int32_t)rMid[x - 1] - (int32_t)rMid[x + 1];
                d[x] = QCClampByteInt(c + ((strFP * lap + 128) >> 8));
            }
            int last = w - 1;
            int32_t cl = rMid[last];
            int32_t lapL = 3 * cl - (int32_t)rUp[last] - (int32_t)rDown[last] - (int32_t)rMid[last - 1];
            d[last] = QCClampByteInt(cl + ((strFP * lapL + 128) >> 8));
        }
    });
    return out;
}

#pragma mark - 中值滤波

/// Paeth 19 次比较无分支 9 值中值网络（与 Go 版逐操作一致）。
/// @param p0 参数 p0，用于控制当前方法的处理逻辑。
/// @param p1 参数 p1，用于控制当前方法的处理逻辑。
/// @param p2 参数 p2，用于控制当前方法的处理逻辑。
/// @param p3 参数 p3，用于控制当前方法的处理逻辑。
/// @param p4 参数 p4，用于控制当前方法的处理逻辑。
/// @param p5 参数 p5，用于控制当前方法的处理逻辑。
/// @param p6 参数 p6，用于控制当前方法的处理逻辑。
/// @param p7 参数 p7，用于控制当前方法的处理逻辑。
/// @param p8 参数 p8，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
static inline uint8_t QCMedian9(uint8_t p0, uint8_t p1, uint8_t p2, uint8_t p3, uint8_t p4,
                                uint8_t p5, uint8_t p6, uint8_t p7, uint8_t p8) {
    if (p1 > p2) { uint8_t t = p1; p1 = p2; p2 = t; }
    if (p0 > p1) { uint8_t t = p0; p0 = p1; p1 = t; }
    if (p1 > p2) { uint8_t t = p1; p1 = p2; p2 = t; }
    if (p4 > p5) { uint8_t t = p4; p4 = p5; p5 = t; }
    if (p3 > p4) { uint8_t t = p3; p3 = p4; p4 = t; }
    if (p4 > p5) { uint8_t t = p4; p4 = p5; p5 = t; }
    if (p7 > p8) { uint8_t t = p7; p7 = p8; p8 = t; }
    if (p6 > p7) { uint8_t t = p6; p6 = p7; p7 = t; }
    if (p7 > p8) { uint8_t t = p7; p7 = p8; p8 = t; }

    if (p0 > p3) { p3 = p0; }
    if (p3 > p6) { p6 = p3; }
    if (p5 < p8) { p8 = p5; }
    if (p8 < p2) { p2 = p8; }
    if (p4 > p7) { uint8_t t = p4; p4 = p7; p7 = t; }
    if (p1 > p4) { p4 = p1; }
    if (p4 > p7) { p4 = p7; }
    if (p4 > p2) { uint8_t t = p4; p4 = p2; p2 = t; }
    if (p6 > p4) { p4 = p6; }
    if (p4 > p2) { p4 = p2; }
    return p4;
}

/// QCMedianFilter3x3：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCGrayImage *QCMedianFilter3x3(QCGrayImage *g) {
    if (!g || g.width <= 0 || g.height <= 0) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    int w = g.width, h = g.height;
    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:w height:h];
    const uint8_t *src = g.pix;
    uint8_t *dst = out.mutablePix;
    if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }

    if (w < 3 || h < 3) {
        for (int y = 0; y < h; y++) {
            const uint8_t *r0 = src + QCMaxInt(0, y - 1) * w;
            const uint8_t *r1 = src + y * w;
            const uint8_t *r2 = src + QCMinInt(h - 1, y + 1) * w;
            uint8_t *d = dst + y * w;
            for (int x = 0; x < w; x++) {
                int xm = QCMaxInt(0, x - 1);
                int xp = QCMinInt(w - 1, x + 1);
                d[x] = QCMedian9(r0[xm], r0[x], r0[xp], r1[xm], r1[x], r1[xp], r2[xm], r2[x], r2[xp]);
            }
        }
        return out;
    }

    BOOL par = w * h >= 65536;
    QCParallelFor(h, par, ^(int y0, int y1) {
        for (int y = y0; y < y1; y++) {
            const uint8_t *r0 = src + QCMaxInt(0, y - 1) * w;
            const uint8_t *r1 = src + y * w;
            const uint8_t *r2 = src + QCMinInt(h - 1, y + 1) * w;
            uint8_t *d = dst + y * w;
            d[0] = QCMedian9(r0[0], r0[0], r0[1], r1[0], r1[0], r1[1], r2[0], r2[0], r2[1]);
            for (int x = 1; x < w - 1; x++) {
                d[x] = QCMedian9(r0[x - 1], r0[x], r0[x + 1],
                                 r1[x - 1], r1[x], r1[x + 1],
                                 r2[x - 1], r2[x], r2[x + 1]);
            }
            int last = w - 1;
            d[last] = QCMedian9(r0[last - 1], r0[last], r0[last],
                                r1[last - 1], r1[last], r1[last],
                                r2[last - 1], r2[last], r2[last]);
        }
    });
    return out;
}

/// 5x5 中值滤波（边界复制），用于去除直径 1~3 像素的灰尘、斑点等污渍噪声。
/// @param g 输入灰度图像；为空或空图时返回空图。
/// @return 返回滤波后的新灰度图；调用方持有对象。
QCGrayImage *QCMedianFilter5x5(QCGrayImage *g) {
    if (!g || g.width <= 0 || g.height <= 0) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    int w = g.width, h = g.height;
    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:w height:h];
    const uint8_t *src = g.pix;
    uint8_t *dst = out.mutablePix;
    if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    BOOL par = w * h >= 65536;
    QCParallelFor(h, par, ^(int y0, int y1) {
        for (int y = y0; y < y1; y++) {
            int ys[5] = {
                QCClampInt(y - 2, 0, h - 1), QCClampInt(y - 1, 0, h - 1), y,
                QCClampInt(y + 1, 0, h - 1), QCClampInt(y + 2, 0, h - 1)
            };
            uint8_t *d = dst + y * w;
            for (int x = 0; x < w; x++) {
                int xs[5] = {
                    QCClampInt(x - 2, 0, w - 1), QCClampInt(x - 1, 0, w - 1), x,
                    QCClampInt(x + 1, 0, w - 1), QCClampInt(x + 2, 0, w - 1)
                };
                uint8_t vals[25];
                int n = 0;
                for (int dy = 0; dy < 5; dy++) {
                    const uint8_t *row = src + ys[dy] * w;
                    for (int dx = 0; dx < 5; dx++) {
                        uint8_t v = row[xs[dx]];
                        // 25 个字节的插入排序在 5x5 小窗口上比通用排序更稳定可控。
                        int j = n++;
                        while (j > 0 && vals[j - 1] > v) {
                            vals[j] = vals[j - 1];
                            j--;
                        }
                        vals[j] = v;
                    }
                }
                d[x] = vals[12];
            }
        }
    });
    return out;
}

/// 背景照度归一化：用大窗口局部均值估计背景并做中心化拉伸，压平阴影与明暗渐变。
/// @param g 输入灰度图像；为空或空图时返回空图。
/// @param windowSize 背景估计窗口边长（像素）；< 9 时取 9，自动钳制到图像边长并取奇数。
/// @return 返回归一化后的新灰度图；灰度以 128 为中心，范围 0..255。
QCGrayImage *QCBackgroundNormalize(QCGrayImage *g, int windowSize) {
    if (!g || g.width <= 0 || g.height <= 0) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    int w = g.width, h = g.height;
    int minwh = w < h ? w : h;
    int win = windowSize;
    if (win < 9) { win = 9; }
    if (win > minwh) { win = minwh; }
    if ((win & 1) == 0) { win++; }
    if (win > minwh) { win = minwh; }
    int half = win / 2;
    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:w height:h];
    QCIntegralImage *integ = [[QCIntegralImage alloc] initSumOnlyWithGrayImage:g];
    const uint8_t *src = g.pix;
    uint8_t *dst = out.mutablePix;
    if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    if (!integ.sum) {
        memcpy(dst, src, (size_t)(w * h));
        return out;
    }
    const uint64_t *sum = integ.sum;
    int stride = w + 1;
    BOOL par = w * h >= 131072;
    QCParallelFor(h, par, ^(int yStart, int yEnd) {
        for (int y = yStart; y < yEnd; y++) {
            int y0 = y - half < 0 ? 0 : y - half;
            int y1 = y + half + 1 > h ? h : y + half + 1;
            const uint64_t *sumTop = sum + (size_t)y0 * (size_t)stride;
            const uint64_t *sumBot = sum + (size_t)y1 * (size_t)stride;
            const uint8_t *srcRow = src + (size_t)y * (size_t)w;
            uint8_t *dstRow = dst + (size_t)y * (size_t)w;
            for (int x = 0; x < w; x++) {
                int x0 = x - half < 0 ? 0 : x - half;
                int x1 = x + half + 1 > w ? w : x + half + 1;
                uint64_t s = sumBot[x1] - sumTop[x1] - sumBot[x0] + sumTop[x0];
                double bg = (double)s / (double)((x1 - x0) * (y1 - y0));
                // 以 1.6 倍增益拉回局部对比；阴影是乘性/加性缓变，分块均值可近似照度场。
                double v = 128.0 + ((double)srcRow[x] - bg) * 1.6;
                int iv = (int)lrint(v);
                if (iv < 0) { iv = 0; }
                if (iv > 255) { iv = 255; }
                dstRow[x] = (uint8_t)iv;
            }
        }
    });
    return out;
}

/// 高光感知局部对比归一化：排除接近饱和的高光像素后估计局部背景，再拉回局部对比。
/// @param g 输入灰度图像；为空或空图时返回空图。
/// @param windowSize 背景估计窗口边长（像素）；< 9 时取 9，自动钳制到图像边长并取奇数。
/// @return 返回归一化后的新灰度图，范围 0..255。
QCGrayImage *QCGlareNormalize(QCGrayImage *g, int windowSize) {
    if (!g || g.width <= 0 || g.height <= 0) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    int w = g.width, h = g.height;
    int minwh = w < h ? w : h;
    int win = windowSize;
    if (win < 9) { win = 9; }
    if (win > minwh) { win = minwh; }
    if ((win & 1) == 0) { win++; }
    if (win > minwh) { win = minwh; }
    int half = win / 2;
    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:w height:h];
    const uint8_t *src = g.pix;
    uint8_t *dst = out.mutablePix;
    if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    // 仅使用 O(width) 的列滑窗数组维护当前窗口内“非高光”像素和与计数，
    // 避免整图积分图带来的高内存占用。
    uint64_t *colSum = (uint64_t *)calloc((size_t)w, sizeof(uint64_t));
    uint32_t *colCnt = (uint32_t *)calloc((size_t)w, sizeof(uint32_t));
    if (!colSum || !colCnt) {
        free(colSum);
        free(colCnt);
        memcpy(dst, src, (size_t)(w * h));
        return out;
    }
    const uint8_t glareThreshold = 242;

    // 初始化 y=0 对应的纵向窗口行 [0, half]。
    int lastRow = half < h - 1 ? half : h - 1;
    for (int r = 0; r <= lastRow; r++) {
        const uint8_t *row = src + r * w;
        for (int x = 0; x < w; x++) {
            uint8_t v = row[x];
            if (v < glareThreshold) {
                colSum[x] += v;
                colCnt[x]++;
            }
        }
    }
    for (int y = 0; y < h; y++) {
        if (y > 0) {
            int addRow = y + half;
            if (addRow < h) {
                const uint8_t *row = src + addRow * w;
                for (int x = 0; x < w; x++) {
                    uint8_t v = row[x];
                    if (v < glareThreshold) {
                        colSum[x] += v;
                        colCnt[x]++;
                    }
                }
            }
            int remRow = y - half - 1;
            if (remRow >= 0) {
                const uint8_t *row = src + remRow * w;
                for (int x = 0; x < w; x++) {
                    uint8_t v = row[x];
                    if (v < glareThreshold) {
                        colSum[x] -= v;
                        colCnt[x]--;
                    }
                }
            }
        }
        uint64_t winSum = 0;
        uint32_t winCnt = 0;
        int xLast = half < w - 1 ? half : w - 1;
        for (int x = 0; x <= xLast; x++) {
            winSum += colSum[x];
            winCnt += colCnt[x];
        }
        for (int x = 0; x < w; x++) {
            if (x > 0) {
                int addX = x + half;
                if (addX < w) {
                    winSum += colSum[addX];
                    winCnt += colCnt[addX];
                }
                int remX = x - half - 1;
                if (remX >= 0) {
                    winSum -= colSum[remX];
                    winCnt -= colCnt[remX];
                }
            }
            int iv;
            if (winCnt >= 8) {
                double mean = (double)winSum / (double)winCnt;
                double v = 128.0 + ((double)src[y * w + x] - mean) * 2.2;
                iv = (int)lrint(v);
            } else {
                // 整个窗口都是高光时没有可用背景，保持原值，避免凭空制造边缘。
                iv = (int)src[y * w + x];
            }
            if (iv < 0) { iv = 0; }
            if (iv > 255) { iv = 255; }
            dst[y * w + x] = (uint8_t)iv;
        }
    }
    free(colSum);
    free(colCnt);
    return out;
}

#pragma mark - 缩放

/// QCCatmullRomWeight32：图像处理与特征提取计算。
/// @param d 参数 d（几何点、图形或标量输入）。
/// @return 返回计算结果。
static inline float QCCatmullRomWeight32(double d) {
    double t = fabs(d);
    if (t <= 1.0) { return (float)((1.5 * t - 2.5) * t * t + 1.0); }
    if (t < 2.0) { return (float)(((-0.5 * t + 2.5) * t - 4.0) * t + 2.0); }
    return 0.0f;
}

/// QCUpscaleBicubic：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param scale 缩放比例。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCGrayImage *QCUpscaleBicubic(QCGrayImage *g, double scale) {
    if (!g || g.width <= 0 || g.height <= 0 || scale <= 0.0) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    if (scale == 1.0) { return [g clone]; }
    int srcW = g.width, srcH = g.height;
    int dstW = QCMaxInt(1, (int)round((double)srcW * scale));
    int dstH = QCMaxInt(1, (int)round((double)srcH * scale));
    BOOL par = dstW * dstH >= 131072;
    const uint8_t *src = g.pix;

    typedef struct { int ix; float w0, w1, w2, w3; } QCTap4F;
    QCTap4F *xTaps = (QCTap4F *)calloc((size_t)dstW, sizeof(QCTap4F));
    if (!xTaps) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    double ratioX = (double)srcW / (double)dstW;
    int dxIntStart = dstW;
    int dxIntEnd = 0;

    for (int dx = 0; dx < dstW; dx++) {
        double sx = ((double)dx + 0.5) * ratioX - 0.5;
        int ix = (int)floor(sx);
        double fx = sx - (double)ix;
        xTaps[dx].ix = ix;
        xTaps[dx].w0 = QCCatmullRomWeight32(fx + 1.0);
        xTaps[dx].w1 = QCCatmullRomWeight32(fx);
        xTaps[dx].w2 = QCCatmullRomWeight32(fx - 1.0);
        xTaps[dx].w3 = QCCatmullRomWeight32(fx - 2.0);
        if (ix >= 1 && ix + 2 < srcW) {
            if (dx < dxIntStart) { dxIntStart = dx; }
            dxIntEnd = dx + 1;
        }
    }
    if (dxIntStart > dxIntEnd) {
        dxIntStart = dstW;
        dxIntEnd = dstW;
    }

    float *tmp = (float *)calloc((size_t)dstW * (size_t)srcH, sizeof(float));
    if (!tmp) {
        free(xTaps);
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    QCParallelFor(srcH, par, ^(int y0, int y1) {
        for (int y = y0; y < y1; y++) {
            const uint8_t *srcRow = src + y * srcW;
            float *dstRow = tmp + (size_t)y * (size_t)dstW;
            for (int dx = 0; dx < dxIntStart; dx++) {
                QCTap4F t = xTaps[dx];
                int i0 = QCClampInt(t.ix - 1, 0, srcW - 1);
                int i1 = QCClampInt(t.ix, 0, srcW - 1);
                int i2 = QCClampInt(t.ix + 1, 0, srcW - 1);
                int i3 = QCClampInt(t.ix + 2, 0, srcW - 1);
                dstRow[dx] = t.w0 * (float)srcRow[i0] + t.w1 * (float)srcRow[i1] +
                             t.w2 * (float)srcRow[i2] + t.w3 * (float)srcRow[i3];
            }
            for (int dx = dxIntStart; dx < dxIntEnd; dx++) {
                QCTap4F t = xTaps[dx];
                const uint8_t *s = srcRow + t.ix - 1;
                dstRow[dx] = t.w0 * (float)s[0] + t.w1 * (float)s[1] +
                             t.w2 * (float)s[2] + t.w3 * (float)s[3];
            }
            for (int dx = dxIntEnd; dx < dstW; dx++) {
                QCTap4F t = xTaps[dx];
                int i0 = QCClampInt(t.ix - 1, 0, srcW - 1);
                int i1 = QCClampInt(t.ix, 0, srcW - 1);
                int i2 = QCClampInt(t.ix + 1, 0, srcW - 1);
                int i3 = QCClampInt(t.ix + 2, 0, srcW - 1);
                dstRow[dx] = t.w0 * (float)srcRow[i0] + t.w1 * (float)srcRow[i1] +
                             t.w2 * (float)srcRow[i2] + t.w3 * (float)srcRow[i3];
            }
        }
    });

    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:dstW height:dstH];
    uint8_t *dst = out.mutablePix;
    if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    double ratioY = (double)srcH / (double)dstH;
    QCParallelFor(dstH, par, ^(int dy0, int dy1) {
        for (int dy = dy0; dy < dy1; dy++) {
            double sy = ((double)dy + 0.5) * ratioY - 0.5;
            int iy = (int)floor(sy);
            double fy = sy - (double)iy;
            float w0 = QCCatmullRomWeight32(fy + 1.0);
            float w1 = QCCatmullRomWeight32(fy);
            float w2 = QCCatmullRomWeight32(fy - 1.0);
            float w3 = QCCatmullRomWeight32(fy - 2.0);

            const float *r0 = tmp + (size_t)QCClampInt(iy - 1, 0, srcH - 1) * (size_t)dstW;
            const float *r1 = tmp + (size_t)QCClampInt(iy, 0, srcH - 1) * (size_t)dstW;
            const float *r2 = tmp + (size_t)QCClampInt(iy + 1, 0, srcH - 1) * (size_t)dstW;
            const float *r3 = tmp + (size_t)QCClampInt(iy + 2, 0, srcH - 1) * (size_t)dstW;
            uint8_t *dstRow = dst + dy * dstW;
            for (int dx = 0; dx < dstW; dx++) {
                float v = w0 * r0[dx] + w1 * r1[dx] + w2 * r2[dx] + w3 * r3[dx];
                if (v <= 0.0f) {
                    dstRow[dx] = 0;
                } else if (v >= 255.0f) {
                    dstRow[dx] = 255;
                } else {
                    dstRow[dx] = (uint8_t)(v + 0.5f);
                }
            }
        }
    });

    free(xTaps);
    free(tmp);
    return out;
}

/// QCDownscaleArea：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param scale 缩放比例。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCGrayImage *QCDownscaleArea(QCGrayImage *g, double scale) {
    if (!g || g.width <= 0 || g.height <= 0 || scale <= 0.0) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    if (scale == 1.0) { return [g clone]; }
    int srcW = g.width, srcH = g.height;
    int dstW = QCMaxInt(1, (int)round((double)srcW * scale));
    int dstH = QCMaxInt(1, (int)round((double)srcH * scale));
    BOOL par = srcW * srcH >= 131072;
    const uint8_t *src = g.pix;

    if (srcW == dstW * 2 && srcH == dstH * 2) {
        QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:dstW height:dstH];
        uint8_t *dst = out.mutablePix;
        if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
        QCParallelFor(dstH, par, ^(int dy0, int dy1) {
            for (int dy = dy0; dy < dy1; dy++) {
                const uint8_t *r0 = src + (dy * 2) * srcW;
                const uint8_t *r1 = src + (dy * 2 + 1) * srcW;
                uint8_t *dstRow = dst + dy * dstW;
                for (int dx = 0; dx < dstW; dx++) {
                    int sx = dx * 2;
                    dstRow[dx] = (uint8_t)(((uint32_t)r0[sx] + (uint32_t)r0[sx + 1] +
                                            (uint32_t)r1[sx] + (uint32_t)r1[sx + 1] + 2) >> 2);
                }
            }
        });
        return out;
    }

    if (srcW % dstW == 0 && srcH % dstH == 0) {
        int kx = srcW / dstW;
        int ky = srcH / dstH;
        uint32_t area = (uint32_t)(kx * ky);
        uint32_t halfArea = area >> 1;
        QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:dstW height:dstH];
        uint8_t *dst = out.mutablePix;
        if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
        QCParallelFor(dstH, par, ^(int dy0, int dy1) {
            for (int dy = dy0; dy < dy1; dy++) {
                int sy0 = dy * ky;
                uint8_t *dstRow = dst + dy * dstW;
                for (int dx = 0; dx < dstW; dx++) {
                    int sx0 = dx * kx;
                    uint32_t sum = 0;
                    for (int sy = sy0; sy < sy0 + ky; sy++) {
                        const uint8_t *row = src + sy * srcW + sx0;
                        for (int i = 0; i < kx; i++) { sum += row[i]; }
                    }
                    dstRow[dx] = (uint8_t)((sum + halfArea) / area);
                }
            }
        });
        return out;
    }

    double ratioX = (double)srcW / (double)dstW;
    double ratioY = (double)srcH / (double)dstH;
    typedef struct { int start, end; float w0, wEnd, invW; } QCSpan1D;
    QCSpan1D *xSpans = (QCSpan1D *)calloc((size_t)dstW, sizeof(QCSpan1D));
    if (!xSpans) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    for (int dx = 0; dx < dstW; dx++) {
        double sx0 = (double)dx * ratioX;
        double sx1 = (double)(dx + 1) * ratioX;
        if (sx1 > (double)srcW) { sx1 = (double)srcW; }
        int i0 = QCClampInt((int)floor(sx0), 0, srcW - 1);
        int i1 = QCClampInt((int)ceil(sx1) - 1, i0, srcW - 1);
        float w0, wEnd;
        if (i0 == i1) {
            w0 = (float)(sx1 - sx0);
            wEnd = w0;
        } else {
            w0 = (float)((double)(i0 + 1) - sx0);
            wEnd = (float)(sx1 - (double)i1);
        }
        float spanW = (float)(sx1 - sx0);
        float invW = 0.0f;
        if (spanW > 0.0f) { invW = 1.0f / spanW; }
        xSpans[dx].start = i0;
        xSpans[dx].end = i1;
        xSpans[dx].w0 = w0;
        xSpans[dx].wEnd = wEnd;
        xSpans[dx].invW = invW;
    }

    float *tmp = (float *)calloc((size_t)dstW * (size_t)srcH, sizeof(float));
    if (!tmp) {
        free(xSpans);
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    QCParallelFor(srcH, par, ^(int sy0, int sy1) {
        for (int sy = sy0; sy < sy1; sy++) {
            const uint8_t *srcRow = src + sy * srcW;
            float *tmpRow = tmp + (size_t)sy * (size_t)dstW;
            for (int dx = 0; dx < dstW; dx++) {
                QCSpan1D xs = xSpans[dx];
                if (xs.start == xs.end) {
                    tmpRow[dx] = (float)srcRow[xs.start];
                } else {
                    float sum = (float)srcRow[xs.start] * xs.w0;
                    for (int sx = xs.start + 1; sx < xs.end; sx++) {
                        sum += (float)srcRow[sx];
                    }
                    sum += (float)srcRow[xs.end] * xs.wEnd;
                    tmpRow[dx] = sum * xs.invW;
                }
            }
        }
    });

    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:dstW height:dstH];
    uint8_t *dst = out.mutablePix;
    if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    QCParallelFor(dstH, par, ^(int dy0, int dy1) {
        float *acc = (float *)malloc((size_t)dstW * sizeof(float));
        if (!acc) {
            // 内存不足时跳过该分片，输出保持初始化零值，避免空指针写入。
            return;
        }
        for (int dy = dy0; dy < dy1; dy++) {
            double sy0 = (double)dy * ratioY;
            double sy1 = (double)(dy + 1) * ratioY;
            if (sy1 > (double)srcH) { sy1 = (double)srcH; }
            int j0 = QCClampInt((int)floor(sy0), 0, srcH - 1);
            int j1 = QCClampInt((int)ceil(sy1) - 1, j0, srcH - 1);
            float invH = (float)(1.0 / (sy1 - sy0));

            if (j0 == j1) {
                const float *tmpRow = tmp + (size_t)j0 * (size_t)dstW;
                uint8_t *dstRow = dst + dy * dstW;
                for (int dx = 0; dx < dstW; dx++) {
                    dstRow[dx] = (uint8_t)(tmpRow[dx] + 0.5f);
                }
                continue;
            }

            float wy0 = (float)((double)(j0 + 1) - sy0);
            const float *row0 = tmp + (size_t)j0 * (size_t)dstW;
            for (int dx = 0; dx < dstW; dx++) { acc[dx] = row0[dx] * wy0; }
            for (int sy = j0 + 1; sy < j1; sy++) {
                const float *tRow = tmp + (size_t)sy * (size_t)dstW;
                for (int dx = 0; dx < dstW; dx++) { acc[dx] += tRow[dx]; }
            }
            float wyLast = (float)(sy1 - (double)j1);
            const float *rowLast = tmp + (size_t)j1 * (size_t)dstW;
            uint8_t *dstRow = dst + dy * dstW;
            for (int dx = 0; dx < dstW; dx++) {
                float v = (acc[dx] + rowLast[dx] * wyLast) * invH;
                if (v <= 0.0f) {
                    dstRow[dx] = 0;
                } else if (v >= 255.0f) {
                    dstRow[dx] = 255;
                } else {
                    dstRow[dx] = (uint8_t)(v + 0.5f);
                }
            }
        }
        free(acc);
    });

    free(xSpans);
    free(tmp);
    return out;
}

#pragma clang diagnostic pop
