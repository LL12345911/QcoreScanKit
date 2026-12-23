//
//  QCBinarizer.h
//  QCore
//
//  二值化：Hybrid / 自适应均值 / Sauvola / 全局 Otsu 与局部阈值。
//

#import "QCImageProc.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>
#import <dispatch/dispatch.h>
#import <Accelerate/Accelerate.h>

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"

static inline int QCBinMin(int a, int b) { return a < b ? a : b; }
/// QCBinMax：图像处理与特征提取计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @return 返回计算结果。
static inline int QCBinMax(int a, int b) { return a > b ? a : b; }
/// QCBinClamp：图像处理与特征提取计算。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @param lo 参数 lo，用于控制当前方法的处理逻辑。
/// @param hi 参数 hi，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
static inline int QCBinClamp(int v, int lo, int hi) {
    if (v < lo) { return lo; }
    if (v > hi) { return hi; }
    return v;
}

#pragma mark - HybridBinarizer

/// 判断低动态范围块是否属于纯白/深黑背景块：这类块不参与局部阈值平均，避免整幅留白、黑边或纯黑模块把局部阈值拉向 0/255。
/// 阈值 64 兼容低对比暗色二维码模块（深黑模块通常远低于 64）以及纯黑背景；中灰低对比块仍参与阈值计算。
/// @param minVal 块内最小灰度。
/// @param maxVal 块内最大灰度。
/// @return YES 表示按背景块忽略其阈值贡献。
static inline BOOL QCBlockIsSaturatedBackground(int minVal, int maxVal) {
    return (minVal >= 240 || maxVal <= 64);
}

/// 计算边缘不完整 8x8 块的黑色阈值点。
/// @param pix 参数 pix，用于控制当前方法的处理逻辑。
/// @param w 宽度。
/// @param h 高度。
/// @param bx 参数 bx，用于控制当前方法的处理逻辑。
/// @param by 参数 by，用于控制当前方法的处理逻辑。
/// @param subW 参数 subW，用于控制当前方法的处理逻辑。
/// @param minDynamicRange 边界参数 minDynamicRange。
/// @param blackPoints 参数 blackPoints，用于控制当前方法的处理逻辑。
/// @param validPoints 输出参数 validPoints，标记该块是否参与局部阈值平均。
static inline void QCCalcPartialBlock(const uint8_t *pix, int w, int h, int bx, int by, int subW,
                               int minDynamicRange, int32_t *blackPoints, uint8_t *validPoints) {
    int x0 = bx << 3;
    int x1 = QCBinMin(w, x0 + 8);
    int y0 = by << 3;
    int y1 = QCBinMin(h, y0 + 8);
    int sum = 0;
    int sumInner = 0;
    int cntInner = 0;
    int minVal = 255;
    int maxVal = 0;
    for (int y = y0; y < y1; y++) {
        const uint8_t *row = pix + y * w;
        for (int x = x0; x < x1; x++) {
            int p = row[x];
            sum += p;
            if (p > 15 && p < 240) { sumInner += p; cntInner++; }
            if (p < minVal) { minVal = p; }
            if (p > maxVal) { maxVal = p; }
        }
    }
    int count = (x1 - x0) * (y1 - y0);
    if (count <= 0) {
        blackPoints[by * subW + bx] = 0;
        validPoints[by * subW + bx] = 0;
        return;
    }
    // 高动态块排除纯白/纯黑背景像素后再求阈值均值，避免边界块被大留白/黑边拉高或拉低。
    int32_t avg = cntInner > 0 ? (int32_t)(sumInner / cntInner) : (int32_t)(sum / count);
    if (maxVal - minVal <= minDynamicRange) {
        if (QCBlockIsSaturatedBackground(minVal, maxVal)) {
            blackPoints[by * subW + bx] = 0;
            validPoints[by * subW + bx] = 0;
            return;
        }
        avg = (int32_t)(minVal >> 1);
        int32_t neighborSum = 0;
        int32_t neighborCnt = 0;
        if (by > 0) {
            int idx = (by - 1) * subW + bx;
            if (validPoints[idx]) { neighborSum += blackPoints[idx]; neighborCnt++; }
        }
        if (bx > 0) {
            int idx = by * subW + bx - 1;
            if (validPoints[idx]) { neighborSum += blackPoints[idx]; neighborCnt++; }
        }
        if (by > 0 && bx > 0) {
            int idx = (by - 1) * subW + bx - 1;
            if (validPoints[idx]) { neighborSum += blackPoints[idx]; neighborCnt++; }
        }
        if (neighborCnt > 0) {
            int32_t neighborAvg = neighborSum / neighborCnt;
            if ((int32_t)minVal < neighborAvg) { avg = neighborAvg; }
        }
    }
    blackPoints[by * subW + bx] = avg;
    validPoints[by * subW + bx] = 1;
}

/// 用 5x5 有效块平均阈值化边缘不完整块。
/// @param pix 参数 pix，用于控制当前方法的处理逻辑。
/// @param dstBits 参数 dstBits，用于控制当前方法的处理逻辑。
/// @param w 宽度。
/// @param h 高度。
/// @param bx 参数 bx，用于控制当前方法的处理逻辑。
/// @param by 参数 by，用于控制当前方法的处理逻辑。
/// @param subW 参数 subW，用于控制当前方法的处理逻辑。
/// @param subH 参数 subH，用于控制当前方法的处理逻辑。
/// @param bpPrefix 参数 bpPrefix，用于控制当前方法的处理逻辑。
/// @param cntPrefix 参数 cntPrefix，用于控制当前方法的处理逻辑。
/// @param bpStride 参数 bpStride，用于控制当前方法的处理逻辑。
static inline void QCThresholdPartialBlockPrefix(const uint8_t *pix, uint8_t *dstBits, int w, int h,
                                          int bx, int by, int subW, int subH,
                                          const int32_t *bpPrefix, const int32_t *cntPrefix, int bpStride) {
    int cx = QCBinClamp(bx, 2, subW - 3);
    int cy = QCBinClamp(by, 2, subH - 3);
    int32_t sum5x5 = bpPrefix[(cy + 3) * bpStride + (cx + 3)] - bpPrefix[(cy - 2) * bpStride + (cx + 3)] -
                     bpPrefix[(cy + 3) * bpStride + (cx - 2)] + bpPrefix[(cy - 2) * bpStride + (cx - 2)];
    int32_t cnt5x5 = cntPrefix[(cy + 3) * bpStride + (cx + 3)] - cntPrefix[(cy - 2) * bpStride + (cx + 3)] -
                     cntPrefix[(cy + 3) * bpStride + (cx - 2)] + cntPrefix[(cy - 2) * bpStride + (cx - 2)];
    int32_t t = cnt5x5 > 0 ? (int32_t)((sum5x5 + (cnt5x5 >> 1)) / cnt5x5) + 1 : 128;

    int px0 = bx << 3;
    int px1 = QCBinMin(w, px0 + 8);
    int py0 = by << 3;
    int py1 = QCBinMin(h, py0 + 8);
    for (int y = py0; y < py1; y++) {
        const uint8_t *s = pix + y * w;
        uint8_t *d = dstBits + y * w;
        for (int x = px0; x < px1; x++) {
            d[x] = (uint8_t)((uint32_t)((int32_t)s[x] - t) >> 31);
        }
    }
}

/// 小图平滑块范围（total <= 5 时覆盖全部块）。
/// @param idx 索引参数 idx。
/// @param total 参数 total，用于控制当前方法的处理逻辑。
/// @param out0 输出参数 out0，用于接收处理结果。
/// @param out1 输出参数 out1，用于接收处理结果。
static inline void QCSmoothBlockRange(int idx, int total, int *out0, int *out1) {
    if (total <= 5) { *out0 = 0; *out1 = total - 1; return; }
    int center = idx;
    if (center < 2) { center = 2; } else if (center > total - 3) { center = total - 3; }
    *out0 = center - 2;
    *out1 = center + 2;
}

/// QCHybridBinarizer：逐块局部阈值二值化；纯白/纯黑背景块不参与邻域阈值平均，避免大留白或黑边污染低对比码的阈值。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param minDynamicRange 边界参数 minDynamicRange。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCBitMatrix *QCHybridBinarizer(QCGrayImage *g, int minDynamicRange) {
    if (!g || g.width <= 0 || g.height <= 0) {
        return [[QCBitMatrix alloc] initWithWidth:0 height:0];
    }
    const int blockSize = 8;
    if (minDynamicRange < 0) { minDynamicRange = 24; }
    int w = g.width, h = g.height;
    int subW = (w + blockSize - 1) >> 3;
    int subH = (h + blockSize - 1) >> 3;
    int fullSubW = w >> 3;
    int fullSubH = h >> 3;
    const uint8_t *pix = g.pix;
    BOOL par = w * h >= 131072;
    size_t blockCount = (size_t)subW * (size_t)subH;

    int32_t *blackPoints = (int32_t *)calloc(blockCount, sizeof(int32_t));
    int32_t *minVals = (int32_t *)calloc(blockCount, sizeof(int32_t));
    uint8_t *validPoints = (uint8_t *)calloc(blockCount, sizeof(uint8_t));
    if (!blackPoints || !minVals || !validPoints) {
        free(blackPoints);
        free(minVals);
        free(validPoints);
        return [[QCBitMatrix alloc] initWithWidth:0 height:0];
    }

    // 第 1 遍：并行计算完整 8x8 块的 sum/min/max；minVals[j] 记录低动态块最小值，-1 表示高动态块，validPoints 标记有效阈值块。
    QCParallelFor(fullSubH, par, ^(int by0, int by1) {
        for (int by = by0; by < by1; by++) {
            int yBase = (by << 3) * w;
            int32_t *bpRow = blackPoints + by * subW;
            int32_t *mvRow = minVals + by * subW;
            uint8_t *vpRow = validPoints + by * subW;
            for (int bx = 0; bx < fullSubW; bx++) {
                int off = yBase + (bx << 3);
                int sum = 0;
                int sumInner = 0;
                int cntInner = 0;
                int minVal = 255;
                int maxVal = 0;
                for (int dy = 0; dy < 8; dy++) {
                    const uint8_t *row = pix + off;
                    int p0 = row[0], p1 = row[1], p2 = row[2], p3 = row[3];
                    int p4 = row[4], p5 = row[5], p6 = row[6], p7 = row[7];
                    sum += p0 + p1 + p2 + p3 + p4 + p5 + p6 + p7;
                    if (p0 > 15 && p0 < 240) { sumInner += p0; cntInner++; }
                    if (p1 > 15 && p1 < 240) { sumInner += p1; cntInner++; }
                    if (p2 > 15 && p2 < 240) { sumInner += p2; cntInner++; }
                    if (p3 > 15 && p3 < 240) { sumInner += p3; cntInner++; }
                    if (p4 > 15 && p4 < 240) { sumInner += p4; cntInner++; }
                    if (p5 > 15 && p5 < 240) { sumInner += p5; cntInner++; }
                    if (p6 > 15 && p6 < 240) { sumInner += p6; cntInner++; }
                    if (p7 > 15 && p7 < 240) { sumInner += p7; cntInner++; }
                    int mn0 = p0, mx0 = p0;
                    if (p1 < mn0) { mn0 = p1; } else if (p1 > mx0) { mx0 = p1; }
                    if (p2 < mn0) { mn0 = p2; } else if (p2 > mx0) { mx0 = p2; }
                    if (p3 < mn0) { mn0 = p3; } else if (p3 > mx0) { mx0 = p3; }
                    if (p4 < mn0) { mn0 = p4; } else if (p4 > mx0) { mx0 = p4; }
                    if (p5 < mn0) { mn0 = p5; } else if (p5 > mx0) { mx0 = p5; }
                    if (p6 < mn0) { mn0 = p6; } else if (p6 > mx0) { mx0 = p6; }
                    if (p7 < mn0) { mn0 = p7; } else if (p7 > mx0) { mx0 = p7; }
                    if (mn0 < minVal) { minVal = mn0; }
                    if (mx0 > maxVal) { maxVal = mx0; }
                    off += w;
                }
                if (maxVal - minVal <= minDynamicRange) {
                    mvRow[bx] = (int32_t)minVal;
                    vpRow[bx] = QCBlockIsSaturatedBackground(minVal, maxVal) ? 0 : 1;
                } else {
                    mvRow[bx] = -1;
                    bpRow[bx] = cntInner > 0 ? (sumInner / cntInner) : (int32_t)(sum >> 6);
                    vpRow[bx] = 1;
                }
            }
        }
    });

    // 第 2 遍：传播低动态范围块阈值，只参考有效块，纯白/纯黑背景块不把阈值拉向 0 或 255。
    for (int by = 0; by < fullSubH; by++) {
        int32_t *bpRow = blackPoints + by * subW;
        int32_t *mvRow = minVals + by * subW;
        uint8_t *vpRow = validPoints + by * subW;
        const int32_t *prevBPRow = by > 0 ? blackPoints + (by - 1) * subW : NULL;
        const uint8_t *prevVPRow = by > 0 ? validPoints + (by - 1) * subW : NULL;
        for (int bx = 0; bx < fullSubW; bx++) {
            int32_t mv = mvRow[bx];
            if (mv < 0) { continue; }
            if (!vpRow[bx]) {
                bpRow[bx] = 0;
                continue;
            }
            int32_t avg = mv >> 1;
            int32_t neighborSum = 0;
            int32_t neighborCnt = 0;
            if (by > 0 && prevVPRow[bx]) { neighborSum += prevBPRow[bx]; neighborCnt++; }
            if (bx > 0 && vpRow[bx - 1]) { neighborSum += bpRow[bx - 1]; neighborCnt++; }
            if (by > 0 && bx > 0 && prevVPRow[bx - 1]) { neighborSum += prevBPRow[bx - 1]; neighborCnt++; }
            if (neighborCnt > 0) {
                int32_t neighborAvg = neighborSum / neighborCnt;
                if (mv < neighborAvg) { avg = neighborAvg; }
            }
            bpRow[bx] = avg;
        }
    }

    if (fullSubW < subW) {
        for (int by = 0; by < subH; by++) {
            QCCalcPartialBlock(pix, w, h, fullSubW, by, subW, minDynamicRange, blackPoints, validPoints);
        }
    }
    if (fullSubH < subH) {
        for (int bx = 0; bx < fullSubW; bx++) {
            QCCalcPartialBlock(pix, w, h, bx, fullSubH, subW, minDynamicRange, blackPoints, validPoints);
        }
    }

    QCBitMatrix *out = [[QCBitMatrix alloc] initWithWidth:w height:h];
    uint8_t *dstBits = out.mutableBits;
    if (!dstBits) {
        free(blackPoints); free(minVals); free(validPoints);
        return [[QCBitMatrix alloc] initWithWidth:0 height:0];
    }

    // blackPoints 与有效块计数的二维前缀和，使任意 5x5 有效块平均只需查表。
    int bpStride = subW + 1;
    size_t prefixCount = (size_t)bpStride * (size_t)(subH + 1);
    int32_t *bpPrefix = (int32_t *)calloc(prefixCount, sizeof(int32_t));
    int32_t *cntPrefix = (int32_t *)calloc(prefixCount, sizeof(int32_t));
    if (!bpPrefix || !cntPrefix) {
        free(blackPoints); free(minVals); free(validPoints); free(bpPrefix); free(cntPrefix);
        return [[QCBitMatrix alloc] initWithWidth:0 height:0];
    }
    for (int by = 0; by < subH; by++) {
        int32_t rowSum = 0;
        int32_t rowCnt = 0;
        const int32_t *src = blackPoints + by * subW;
        const uint8_t *vp = validPoints + by * subW;
        const int32_t *prev = bpPrefix + by * bpStride;
        const int32_t *prevCnt = cntPrefix + by * bpStride;
        int32_t *cur = bpPrefix + (by + 1) * bpStride;
        int32_t *curCnt = cntPrefix + (by + 1) * bpStride;
        for (int bx = 0; bx < subW; bx++) {
            if (vp[bx]) {
                rowSum += src[bx];
                rowCnt += 1;
            }
            cur[bx + 1] = prev[bx + 1] + rowSum;
            curCnt[bx + 1] = prevCnt[bx + 1] + rowCnt;
        }
    }

    if (subW >= 5 && subH >= 5) {
        QCParallelFor(fullSubH, par, ^(int byStart, int byEnd) {
            for (int by = byStart; by < byEnd; by++) {
                int cy = by;
                if (cy < 2) { cy = 2; } else if (cy > subH - 3) { cy = subH - 3; }
                int sy0 = cy - 2;
                int sy1 = cy + 3;
                const int32_t *pRow0 = bpPrefix + sy0 * bpStride;
                const int32_t *pRow1 = bpPrefix + sy1 * bpStride;
                const int32_t *cRow0 = cntPrefix + sy0 * bpStride;
                const int32_t *cRow1 = cntPrefix + sy1 * bpStride;
                int yBase = (by << 3) * w;

                for (int bx = 0; bx < fullSubW; bx++) {
                    int cx = bx;
                    if (cx < 2) { cx = 2; } else if (cx > subW - 3) { cx = subW - 3; }
                    int sx0 = cx - 2;
                    int sx1 = cx + 3;
                    int32_t sum5x5 = pRow1[sx1] - pRow0[sx1] - pRow1[sx0] + pRow0[sx0];
                    int32_t cnt5x5 = cRow1[sx1] - cRow0[sx1] - cRow1[sx0] + cRow0[sx0];
                    int32_t t = cnt5x5 > 0 ? (int32_t)((sum5x5 + (cnt5x5 >> 1)) / cnt5x5) + 1 : 128;
                    int off = yBase + (bx << 3);
                    for (int dy = 0; dy < 8; dy++) {
                        const uint8_t *s = pix + off;
                        uint8_t *d = dstBits + off;
                        d[0] = (uint8_t)((uint32_t)((int32_t)s[0] - t) >> 31);
                        d[1] = (uint8_t)((uint32_t)((int32_t)s[1] - t) >> 31);
                        d[2] = (uint8_t)((uint32_t)((int32_t)s[2] - t) >> 31);
                        d[3] = (uint8_t)((uint32_t)((int32_t)s[3] - t) >> 31);
                        d[4] = (uint8_t)((uint32_t)((int32_t)s[4] - t) >> 31);
                        d[5] = (uint8_t)((uint32_t)((int32_t)s[5] - t) >> 31);
                        d[6] = (uint8_t)((uint32_t)((int32_t)s[6] - t) >> 31);
                        d[7] = (uint8_t)((uint32_t)((int32_t)s[7] - t) >> 31);
                        off += w;
                    }
                }
            }
        });

        if (fullSubW < subW) {
            for (int by = 0; by < subH; by++) {
                QCThresholdPartialBlockPrefix(pix, dstBits, w, h, fullSubW, by, subW, subH, bpPrefix, cntPrefix, bpStride);
            }
        }
        if (fullSubH < subH) {
            for (int bx = 0; bx < fullSubW; bx++) {
                QCThresholdPartialBlockPrefix(pix, dstBits, w, h, bx, fullSubH, subW, subH, bpPrefix, cntPrefix, bpStride);
            }
        }
        free(blackPoints); free(minVals); free(validPoints); free(bpPrefix); free(cntPrefix);
        return out;
    }

    // 小图回退（宽或高 < 40）。
    for (int by = 0; by < subH; by++) {
        int sy0, sy1;
        QCSmoothBlockRange(by, subH, &sy0, &sy1);
        int py0 = by << 3;
        int py1 = QCBinMin(h, py0 + 8);
        for (int bx = 0; bx < subW; bx++) {
            int sx0, sx1;
            QCSmoothBlockRange(bx, subW, &sx0, &sx1);
            int32_t sum = bpPrefix[(sy1 + 1) * bpStride + (sx1 + 1)] - bpPrefix[sy0 * bpStride + (sx1 + 1)] -
                          bpPrefix[(sy1 + 1) * bpStride + sx0] + bpPrefix[sy0 * bpStride + sx0];
            int32_t cnt = cntPrefix[(sy1 + 1) * bpStride + (sx1 + 1)] - cntPrefix[sy0 * bpStride + (sx1 + 1)] -
                          cntPrefix[(sy1 + 1) * bpStride + sx0] + cntPrefix[sy0 * bpStride + sx0];
            int32_t t = cnt > 0 ? (int32_t)((sum + (cnt >> 1)) / cnt) + 1 : 128;
            int px0 = bx << 3;
            int px1 = QCBinMin(w, px0 + 8);
            for (int y = py0; y < py1; y++) {
                const uint8_t *s = pix + y * w;
                uint8_t *d = dstBits + y * w;
                for (int x = px0; x < px1; x++) {
                    d[x] = (uint8_t)((uint32_t)((int32_t)s[x] - t) >> 31);
                }
            }
        }
    }
    free(blackPoints); free(minVals); free(validPoints); free(bpPrefix); free(cntPrefix);
    return out;
}

#pragma mark - AdaptiveMeanBinarizer

/// QCAdaptiveMeanBinarizer：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param windowSize 尺寸参数 windowSize。
/// @param bias 参数 bias，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCBitMatrix *QCAdaptiveMeanBinarizer(QCGrayImage *g, QCIntegralImage *integ, int windowSize, double bias) {
    if (!g || g.width <= 0 || g.height <= 0) {
        return [[QCBitMatrix alloc] initWithWidth:0 height:0];
    }
    int w = g.width, h = g.height;
    if (bias >= 1.0) {
        return [[QCBitMatrix alloc] initWithWidth:w height:h];
    }
    if (!integ) {
        integ = [[QCIntegralImage alloc] initSumOnlyWithGrayImage:g];
    }
    if (windowSize < 3) { windowSize = 15; }
    int half = windowSize / 2;
    QCBitMatrix *out = [[QCBitMatrix alloc] initWithWidth:w height:h];
    uint8_t *dstBits = out.mutableBits;
    if (!dstBits) { return [[QCBitMatrix alloc] initWithWidth:0 height:0]; }
    const uint8_t *pix = g.pix;
    double scale = 1.0 - bias;
    int stride = w + 1;
    const uint64_t *sumBuf = integ.sum;
    if (!sumBuf) { return [[QCBitMatrix alloc] initWithWidth:0 height:0]; }

    int ixStart = half;
    int ixEnd = w - windowSize + half + 1;
    int iyStart = half;
    int iyEnd = h - windowSize + half + 1;
    if (ixEnd < ixStart) { ixStart = w; ixEnd = w; }
    if (iyEnd < iyStart) { iyStart = h; iyEnd = h; }

    int interiorArea = windowSize * windowSize;
    uint64_t pixScale = (uint64_t)round(((double)interiorArea / scale) * 65536.0);

    void (^adaptiveRowBorder)(int) = ^(int y) {
        int cy0 = QCBinMax(0, y - half);
        int cy1 = QCBinMin(h, y - half + windowSize);
        int dy = cy1 - cy0;
        const uint64_t *r0 = sumBuf + cy0 * stride;
        const uint64_t *r1 = sumBuf + cy1 * stride;
        const uint8_t *srcRow = pix + y * w;
        uint8_t *dstRow = dstBits + y * w;
        for (int x = 0; x < w; x++) {
            int cx0 = QCBinMax(0, x - half);
            int cx1 = QCBinMin(w, x - half + windowSize);
            double area = (double)((cx1 - cx0) * dy);
            uint64_t s = r1[cx1] - r0[cx1] - r1[cx0] + r0[cx0];
            if ((double)srcRow[x] < ((double)s / area) * scale) {
                dstRow[x] = 1;
            }
        }
    };

    for (int y = 0; y < QCBinMin(iyStart, h); y++) { adaptiveRowBorder(y); }

    if (iyStart < iyEnd) {
        int nInt = ixEnd - ixStart;
        BOOL par = w * h >= 131072;
        QCParallelFor(iyEnd - iyStart, par, ^(int dy0, int dy1) {
            for (int y = iyStart + dy0; y < iyStart + dy1; y++) {
                int y0 = y - half;
                int y1 = y0 + windowSize;
                const uint64_t *r0 = sumBuf + y0 * stride;
                const uint64_t *r1 = sumBuf + y1 * stride;
                const uint8_t *srcRow = pix + y * w;
                uint8_t *dstRow = dstBits + y * w;

                for (int x = 0; x < ixStart; x++) {
                    int cx1 = QCBinMin(w, x - half + windowSize);
                    uint64_t s = r1[cx1] - r0[cx1] - r1[0] + r0[0];
                    if ((double)srcRow[x] < ((double)s / (double)(cx1 * windowSize)) * scale) {
                        dstRow[x] = 1;
                    }
                }

                if (nInt > 0) {
                    int x0Base = ixStart - half;
                    int x1Base = x0Base + windowSize;
                    const uint64_t *r0L = r0 + x0Base;
                    const uint64_t *r0R = r0 + x1Base;
                    const uint64_t *r1L = r1 + x0Base;
                    const uint64_t *r1R = r1 + x1Base;
                    const uint8_t *src = srcRow + ixStart;
                    uint8_t *dst = dstRow + ixStart;
                    for (int i = 0; i < nInt; i++) {
                        uint64_t s = (r1R[i] - r0R[i] - r1L[i] + r0L[i]) << 16;
                        dst[i] = (uint8_t)((uint64_t)((int64_t)((uint64_t)src[i] * pixScale) - (int64_t)s) >> 63);
                    }
                }

                for (int x = ixEnd; x < w; x++) {
                    int cx0 = QCBinMax(0, x - half);
                    uint64_t s = r1[w] - r0[w] - r1[cx0] + r0[cx0];
                    if ((double)srcRow[x] < ((double)s / (double)((w - cx0) * windowSize)) * scale) {
                        dstRow[x] = 1;
                    }
                }
            }
        });
    }

    for (int y = QCBinMax(iyStart, iyEnd); y < h; y++) { adaptiveRowBorder(y); }
    return out;
}

#pragma mark - SauvolaBinarizer

/// QCSauvolaBinarizer：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param windowSize 尺寸参数 windowSize。
/// @param k 索引值。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCBitMatrix *QCSauvolaBinarizer(QCGrayImage *g, QCIntegralImage *integ, int windowSize, double k) {
    if (!g || g.width <= 0 || g.height <= 0) {
        return [[QCBitMatrix alloc] initWithWidth:0 height:0];
    }
    if (!integ || integ.sqSum == NULL) {
        // Sauvola 需要平方积分图计算标准差；仅求和积分图会使方差恒为 0，这里重建完整积分图。
        integ = [[QCIntegralImage alloc] initWithGrayImage:g];
    }
    if (windowSize < 3) { windowSize = 15; }
    int half = windowSize / 2;
    int w = g.width, h = g.height;
    QCBitMatrix *out = [[QCBitMatrix alloc] initWithWidth:w height:h];
    uint8_t *dstBits = out.mutableBits;
    if (!dstBits) { return [[QCBitMatrix alloc] initWithWidth:0 height:0]; }
    const uint8_t *pix = g.pix;
    int stride = w + 1;
    const uint64_t *sumBuf = integ.sum;
    const uint64_t *sqBuf = integ.sqSum;
    if (!sumBuf || !sqBuf) { return [[QCBitMatrix alloc] initWithWidth:0 height:0]; }

    int ixStart = half;
    int ixEnd = w - windowSize + half + 1;
    int iyStart = half;
    int iyEnd = h - windowSize + half + 1;
    if (ixEnd < ixStart) { ixStart = w; ixEnd = w; }
    if (iyEnd < iyStart) { iyStart = h; iyEnd = h; }

    double invArea = 1.0 / (double)(windowSize * windowSize);
    double oneMinusK = 1.0 - k;
    double kDiv128 = k / 128.0;

    void (^sauvolaBorderRow)(int) = ^(int y) {
        int y0 = y - half;
        int y1 = y0 + windowSize;
        const uint8_t *srcRow = pix + y * w;
        uint8_t *dstRow = dstBits + y * w;
        for (int x = 0; x < w; x++) {
            int x0 = x - half;
            int x1 = x0 + windowSize;
            double mean = 0.0, std = 0.0;
            [integ rectMeanStdX0:x0 y0:y0 x1:x1 y1:y1 mean:&mean std:&std];
            double thresh = mean * (oneMinusK + kDiv128 * std);
            if ((double)srcRow[x] < thresh) { dstRow[x] = 1; }
        }
    };

    for (int y = 0; y < QCBinMin(iyStart, h); y++) { sauvolaBorderRow(y); }

    if (iyStart < iyEnd) {
        int nInt = ixEnd - ixStart;
        BOOL par = w * h >= 131072;
        QCParallelFor(iyEnd - iyStart, par, ^(int dy0, int dy1) {
            for (int y = iyStart + dy0; y < iyStart + dy1; y++) {
                int y0 = y - half;
                int y1 = y0 + windowSize;
                const uint64_t *r0 = sumBuf + y0 * stride;
                const uint64_t *r1 = sumBuf + y1 * stride;
                const uint64_t *sq0 = sqBuf ? sqBuf + y0 * stride : NULL;
                const uint64_t *sq1 = sqBuf ? sqBuf + y1 * stride : NULL;
                const uint8_t *srcRow = pix + y * w;
                uint8_t *dstRow = dstBits + y * w;

                for (int x = 0; x < ixStart; x++) {
                    double mean = 0.0, std = 0.0;
                    [integ rectMeanStdX0:x - half y0:y0 x1:x - half + windowSize y1:y1 mean:&mean std:&std];
                    if ((double)srcRow[x] < mean * (oneMinusK + kDiv128 * std)) {
                        dstRow[x] = 1;
                    }
                }

                if (nInt > 0) {
                    int x0Base = ixStart - half;
                    int x1Base = x0Base + windowSize;
                    const uint64_t *r0L = r0 + x0Base;
                    const uint64_t *r0R = r0 + x1Base;
                    const uint64_t *r1L = r1 + x0Base;
                    const uint64_t *r1R = r1 + x1Base;
                    const uint64_t *sq0L = sq0 ? sq0 + x0Base : NULL;
                    const uint64_t *sq0R = sq0 ? sq0 + x1Base : NULL;
                    const uint64_t *sq1L = sq1 ? sq1 + x0Base : NULL;
                    const uint64_t *sq1R = sq1 ? sq1 + x1Base : NULL;
                    const uint8_t *src = srcRow + ixStart;
                    uint8_t *dst = dstRow + ixStart;
                    for (int i = 0; i < nInt; i++) {
                        uint64_t s = r1R[i] - r0R[i] - r1L[i] + r0L[i];
                        uint64_t sq = sq1 ? (sq1R[i] - sq0R[i] - sq1L[i] + sq0L[i]) : 0;
                        double mean = (double)s * invArea;
                        double variance = (double)sq * invArea - mean * mean;
                        if (variance < 0.0) { variance = 0.0; }
                        double thresh = mean * (oneMinusK + kDiv128 * sqrt(variance));
                        if ((double)src[i] < thresh) { dst[i] = 1; }
                    }
                }

                for (int x = ixEnd; x < w; x++) {
                    double mean = 0.0, std = 0.0;
                    [integ rectMeanStdX0:x - half y0:y0 x1:x - half + windowSize y1:y1 mean:&mean std:&std];
                    if ((double)srcRow[x] < mean * (oneMinusK + kDiv128 * std)) {
                        dstRow[x] = 1;
                    }
                }
            }
        });
    }

    for (int y = QCBinMax(iyStart, iyEnd); y < h; y++) { sauvolaBorderRow(y); }
    return out;
}

#pragma mark - GlobalOtsuBinarizer

/// QCGlobalOtsuBinarizer：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCBitMatrix *QCGlobalOtsuBinarizer(QCGrayImage *g) {
    if (!g || g.width <= 0 || g.height <= 0) {
        return [[QCBitMatrix alloc] initWithWidth:0 height:0];
    }
    const uint8_t *pix = g.pix;
    int n = g.width * g.height;
    BOOL par = n >= 131072;
    int hist[256];
    memset(hist, 0, sizeof(hist));
    vImagePixelCount vHist[256];
    memset(vHist, 0, sizeof(vHist));
    vImage_Buffer buf;
    buf.data = (void *)pix;
    buf.height = (vImagePixelCount)g.height;
    buf.width = (vImagePixelCount)g.width;
    buf.rowBytes = (size_t)g.width;
    vImage_Error histErr = vImageHistogramCalculation_Planar8(&buf, vHist, kvImageNoFlags);
    if (histErr == kvImageNoError) {
        for (int b = 0; b < 256; b++) { hist[b] = (int)vHist[b]; }
    } else {
        for (int i = 0; i < n; i++) { hist[pix[i]]++; }
    }
    double sumAll = 0.0;
    for (int b = 0; b < 256; b++) { sumAll += (double)(b * hist[b]); }

    double sumB = 0.0;
    int wB = 0;
    double maxVar = 0.0;
    int bestSum = 0;
    int bestCount = 0;
    for (int t = 0; t < 256; t++) {
        wB += hist[t];
        if (wB == 0) { continue; }
        int wF = n - wB;
        if (wF == 0) { break; }
        sumB += (double)(t * hist[t]);
        double mB = sumB / (double)wB;
        double mF = (sumAll - sumB) / (double)wF;
        double diff = mB - mF;
        double varBetween = (double)wB * (double)wF * diff * diff;
        if (varBetween > maxVar + 1e-9) {
            maxVar = varBetween;
            bestSum = t;
            bestCount = 1;
        } else if (maxVar > 0.0 && fabs(varBetween - maxVar) <= 1e-9) {
            bestSum += t;
            bestCount++;
        }
    }
    uint8_t thresh = 127;
    if (bestCount > 0) { thresh = (uint8_t)(bestSum / bestCount); }

    QCBitMatrix *out = [[QCBitMatrix alloc] initWithWidth:g.width height:g.height];
    uint8_t *dst = out.mutableBits;
    if (!dst) { return [[QCBitMatrix alloc] initWithWidth:0 height:0]; }
    int32_t t = (int32_t)thresh + 1;
    QCParallelFor(n, par, ^(int s0, int s1) {
        for (int i = s0; i < s1; i++) {
            dst[i] = (uint8_t)((uint32_t)((int32_t)pix[i] - t) >> 31);
        }
    });
    return out;
}

#pragma mark - LocalThresholdAt

/// QCLocalThresholdAt：图像处理与特征提取计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @param windowSize 尺寸参数 windowSize。
/// @return 返回计算结果。
double QCLocalThresholdAt(QCGrayImage *g, QCIntegralImage *integ, double x, double y, int windowSize) {
    if (!g || g.width <= 0 || g.height <= 0) { return 0.0; }
    if (windowSize < 1) { windowSize = 15; }
    int cx, cy;
    if (x >= 0.0) { cx = (int)(x + 0.5); } else { cx = (int)round(x); }
    if (y >= 0.0) { cy = (int)(y + 0.5); } else { cy = (int)round(y); }
    int half = windowSize / 2;
    int x0 = cx - half;
    int y0 = cy - half;
    int x1 = x0 + windowSize;
    int y1 = y0 + windowSize;
    int w = g.width, h = g.height;

    if (integ && integ.width == w && integ.height == h && integ.sum) {
        int stride = w + 1;
        const uint64_t *s = integ.sum;
        if ((uint32_t)x0 <= (uint32_t)x1 && (uint32_t)x1 <= (uint32_t)w &&
            (uint32_t)y0 <= (uint32_t)y1 && (uint32_t)y1 <= (uint32_t)h) {
            int i11 = y1 * stride + x1;
            if (i11 < stride * (h + 1)) {
                uint64_t sum = s[i11] - s[y0 * stride + x1] - s[y1 * stride + x0] + s[y0 * stride + x0];
                return (double)sum / (double)(windowSize * windowSize);
            }
            return 0.0;
        }
        if (x0 < 0) { x0 = 0; }
        if (y0 < 0) { y0 = 0; }
        if (x1 > w) { x1 = w; }
        if (y1 > h) { y1 = h; }
        if (x1 <= x0 || y1 <= y0) { return (double)[g pixelAtX:cx y:cy]; }
        int i11 = y1 * stride + x1;
        if (i11 < stride * (h + 1)) {
            uint64_t sum = s[i11] - s[y0 * stride + x1] - s[y1 * stride + x0] + s[y0 * stride + x0];
            return (double)sum / (double)((x1 - x0) * (y1 - y0));
        }
        return 0.0;
    }

    if (x0 < 0) { x0 = 0; }
    if (y0 < 0) { y0 = 0; }
    if (x1 > w) { x1 = w; }
    if (y1 > h) { y1 = h; }
    if (x1 <= x0 || y1 <= y0) { return (double)[g pixelAtX:cx y:cy]; }
    uint64_t sum = 0;
    const uint8_t *pix = g.pix;
    for (int py = y0; py < y1; py++) {
        const uint8_t *row = pix + py * w;
        for (int px = x0; px < x1; px++) { sum += row[px]; }
    }
    return (double)sum / (double)((x1 - x0) * (y1 - y0));
}

#pragma clang diagnostic pop
