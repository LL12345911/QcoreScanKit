//
//  QC1DScan.h
//  QcoreScanKit
//
//  一维码灰度图扫描检测（header-only 纯 C 实现）
//  对灰度图做多角度扫描线采样、阈值分割、条空运行提取，并调用各码制解码器。
//  坐标基于输入灰度图；输出结果按扫描顺序排列并做去重。
//

#ifndef QC1DSCAN_H
#define QC1DSCAN_H

#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "QC1DEAN.h"
#include "QC1DCode128.h"
#include "QC1DCode39.h"
#include "QC1DITF.h"
#include "QC1DCodabar.h"

/// 扫描最大结果数（与公开 API 最大值保持一致）。
#define QC1D_SCAN_MAX_RESULTS 16
/// 单个结果文本最大长度。
#define QC1D_SCAN_MAX_TEXT 512
/// 单条扫描线最大条空段数；超过视为噪声纹理并跳过。
#define QC1D_SCAN_MAX_RUNS 1024

/// 内部码制编号，与 QC1DBarcodeType 枚举数值一致。
#define QC1D_SCAN_TYPE_EAN13 1
#define QC1D_SCAN_TYPE_UPCA 2
#define QC1D_SCAN_TYPE_CODE128 3
#define QC1D_SCAN_TYPE_CODE39 4
#define QC1D_SCAN_TYPE_ITF 5
#define QC1D_SCAN_TYPE_CODABAR 6

/// 内部扫描结果。
typedef struct {
    int type;                     ///< 码制编号。
    char text[QC1D_SCAN_MAX_TEXT]; ///< 解码文本。
    char addonText[16];           ///< EAN-13/UPC-A 附加码文本；无附加码时为空串。
    double x[4];                  ///< 四角 x 坐标：TL, TR, BR, BL。
    double y[4];                  ///< 四角 y 坐标：TL, TR, BR, BL。
    double orientation;           ///< 条码方向角，范围 (-180, 180]。
} QC1DScanResult;

/// 内部扫描结果集合。
typedef struct {
    int count;                            ///< 结果数量。
    QC1DScanResult items[QC1D_SCAN_MAX_RESULTS]; ///< 结果数组。
} QC1DScanResults;

/// 获取单调时钟毫秒数。
/// @return 返回毫秒时间戳。
static inline double QC1DScanNowMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1000000.0;
}

/// 读取最近邻灰度像素；越界返回白色。
/// @param gray 灰度缓冲。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param bytesPerRow 行跨度。
/// @param x 浮点 x 坐标。
/// @param y 浮点 y 坐标。
/// @return 返回 0..255 灰度值。
static inline int QC1DScanGrayAt(const uint8_t *gray, int width, int height, int bytesPerRow,
                                 double x, double y) {
    if (x < -0.5 || y < -0.5 || x >= (double)width - 0.5 || y >= (double)height - 0.5) {
        return 255;
    }
    int ix = (int)(x + 0.5);
    int iy = (int)(y + 0.5);
    if (ix < 0) ix = 0;
    if (ix >= width) ix = width - 1;
    if (iy < 0) iy = 0;
    if (iy >= height) iy = height - 1;
    return gray[(size_t)iy * (size_t)bytesPerRow + (size_t)ix];
}

/// 从一条扫描线提取条空宽度序列。
/// @param line 扫描线灰度样本。
/// @param length 样本数量。
/// @param widths 输出各段宽度。
/// @param starts 输出各段起始样本索引。
/// @param isBlack 输出各段是否为黑条。
/// @param maxRuns 数组容量。
/// @return 成功返回段数；对比度不足或段数超限返回 0。
static inline int QC1DScanExtractRuns(const uint8_t *line, int length,
                                      int *widths, int *starts, uint8_t *isBlack,
                                      int maxRuns) {
    if (!line || length < 16 || maxRuns < 2) {
        return 0;
    }
    int hist[256];
    memset(hist, 0, sizeof(hist));
    int minV = 255;
    int maxV = 0;
    for (int i = 0; i < length; i++) {
        int v = line[i];
        hist[v]++;
        if (v < minV) minV = v;
        if (v > maxV) maxV = v;
    }
    if (maxV - minV < 24) {
        return 0;
    }

    // Otsu 阈值：对每行自适应，兼容轻微光照不均。
    double totalSum = 0.0;
    for (int i = 0; i < 256; i++) {
        totalSum += (double)i * hist[i];
    }
    long weightBackground = 0;
    double sumBackground = 0.0;
    double bestVariance = -1.0;
    int bestThreshold = minV;
    for (int t = minV; t <= maxV; t++) {
        weightBackground += hist[t];
        if (weightBackground == 0) {
            continue;
        }
        long weightForeground = (long)length - weightBackground;
        if (weightForeground == 0) {
            break;
        }
        sumBackground += (double)t * hist[t];
        double meanBackground = sumBackground / (double)weightBackground;
        double meanForeground = (totalSum - sumBackground) / (double)weightForeground;
        double diff = meanBackground - meanForeground;
        double variance = (double)weightBackground * (double)weightForeground * diff * diff;
        if (variance > bestVariance) {
            bestVariance = variance;
            bestThreshold = t;
        }
    }

    int runCount = 0;
    int runStart = 0;
    bool prevBlack = line[0] <= bestThreshold;
    for (int i = 1; i <= length; i++) {
        bool currentBlack = (i < length) ? (line[i] <= bestThreshold) : !prevBlack;
        if (currentBlack != prevBlack || i == length) {
            if (runCount >= maxRuns) {
                return 0;
            }
            widths[runCount] = i - runStart;
            starts[runCount] = runStart;
            isBlack[runCount] = prevBlack ? 1 : 0;
            runCount++;
            runStart = i;
            if (i == length) {
                break;
            }
            prevBlack = currentBlack;
        }
    }
    return runCount;
}

/// 判断候选黑条前是否有足够宽的白色静区，避免在条码内部逐条尝试。
/// @param widths 条空宽度。
/// @param isBlack 黑白标志。
/// @param runCount 段数。
/// @param index 候选黑条段索引。
/// @return 有静区或位于行首返回 true。
static inline bool QC1DScanHasQuietZone(const int *widths, const uint8_t *isBlack,
                                        int runCount, int index) {
    if (index < 0 || index >= runCount || !isBlack[index]) {
        return false;
    }
    if (index == 0) {
        return true;
    }
    if (isBlack[index - 1] || widths[index - 1] <= 0) {
        return false;
    }
    int minWidth = 0x7fffffff;
    int limit = index + 6;
    if (limit > runCount) {
        limit = runCount;
    }
    for (int i = index; i < limit; i++) {
        if (widths[i] > 0 && widths[i] < minWidth) {
            minWidth = widths[i];
        }
    }
    if (minWidth == 0x7fffffff) {
        return false;
    }
    return widths[index - 1] >= minWidth * 2;
}

/// 估算从起始黑条开始的密集码区样本范围。
/// @param widths 条空宽度。
/// @param starts 各段起始样本索引。
/// @param isBlack 黑白标志。
/// @param runCount 段数。
/// @param startIndex 起始黑条索引。
/// @param outStart 输出起始样本索引。
/// @param outEnd 输出结束样本索引。
static inline void QC1DScanBarcodeSpan(const int *widths, const int *starts,
                                       const uint8_t *isBlack, int runCount, int startIndex,
                                       int *outStart, int *outEnd) {
    int module = 0x7fffffff;
    int probeLimit = startIndex + 9;
    if (probeLimit > runCount) {
        probeLimit = runCount;
    }
    for (int i = startIndex; i < probeLimit; i++) {
        if (widths[i] > 0 && widths[i] < module) {
            module = widths[i];
        }
    }
    if (module == 0x7fffffff || module <= 0) {
        module = 1;
    }
    int end = starts[startIndex] + widths[startIndex] - 1;
    int scanned = 0;
    for (int i = startIndex; i < runCount; i++) {
        scanned++;
        if (i > startIndex && !isBlack[i] && scanned > 12 && widths[i] > module * 8) {
            break;
        }
        end = starts[i] + widths[i] - 1;
    }
    *outStart = starts[startIndex];
    *outEnd = end;
}

/// 计算条码四角与方向角。
/// @param widths 条空宽度。
/// @param starts 各段起始样本索引。
/// @param isBlack 黑白标志。
/// @param runCount 段数。
/// @param startIndex 起始黑条索引。
/// @param originX 扫描线起点画面 x。
/// @param originY 扫描线起点画面 y。
/// @param dx 扫描线方向 x 分量。
/// @param dy 扫描线方向 y 分量。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param gray 灰度缓冲。
/// @param bytesPerRow 行跨度。
/// @param result 输出结果，写入四角与方向。
static inline void QC1DScanComputeGeometry(const int *widths, const int *starts,
                                           const uint8_t *isBlack, int runCount, int startIndex,
                                           double originX, double originY, double dx, double dy,
                                           int width, int height, const uint8_t *gray,
                                           int bytesPerRow, QC1DScanResult *result) {
    int startSample = 0;
    int endSample = 0;
    QC1DScanBarcodeSpan(widths, starts, isBlack, runCount, startIndex, &startSample, &endSample);
    double startX = originX + dx * startSample;
    double startY = originY + dy * startSample;
    double endX = originX + dx * endSample;
    double endY = originY + dy * endSample;

    double midX = (startX + endX) * 0.5;
    double midY = (startY + endY) * 0.5;
    double nx = -dy;
    double ny = dx;
    double halfAlong = (double)(endSample - startSample) * 0.25;
    if (halfAlong < 3.0) {
        halfAlong = 3.0;
    }
    if (halfAlong > 24.0) {
        halfAlong = 24.0;
    }

    // 沿垂直方向探测条码高度：在中心附近沿条码方向取样，仍有黑白反差则仍处于码区。
    double maxExtent = (double)(width < height ? width : height) * 0.45;
    double extentLow = 0.0;
    while (extentLow + 2.0 <= maxExtent) {
        double probe = extentLow + 2.0;
        int minV = 255;
        int maxV = 0;
        for (int k = -8; k <= 8; k++) {
            double u = halfAlong * (double)k / 8.0;
            double px = midX + nx * probe + dx * u;
            double py = midY + ny * probe + dy * u;
            int v = QC1DScanGrayAt(gray, width, height, bytesPerRow, px, py);
            if (v < minV) minV = v;
            if (v > maxV) maxV = v;
        }
        if (maxV - minV < 32) {
            break;
        }
        extentLow = probe;
    }
    double extentHigh = 0.0;
    while (extentHigh + 2.0 <= maxExtent) {
        double probe = extentHigh + 2.0;
        int minV = 255;
        int maxV = 0;
        for (int k = -8; k <= 8; k++) {
            double u = halfAlong * (double)k / 8.0;
            double px = midX - nx * probe + dx * u;
            double py = midY - ny * probe + dy * u;
            int v = QC1DScanGrayAt(gray, width, height, bytesPerRow, px, py);
            if (v < minV) minV = v;
            if (v > maxV) maxV = v;
        }
        if (maxV - minV < 32) {
            break;
        }
        extentHigh = probe;
    }

    double quadX[4] = {
        startX - nx * extentHigh,
        endX - nx * extentHigh,
        endX + nx * extentLow,
        startX + nx * extentLow,
    };
    double quadY[4] = {
        startY - ny * extentHigh,
        endY - ny * extentHigh,
        endY + ny * extentLow,
        startY + ny * extentLow,
    };
    for (int i = 0; i < 4; i++) {
        if (quadX[i] < 0.0) quadX[i] = 0.0;
        if (quadX[i] > (double)(width - 1)) quadX[i] = (double)(width - 1);
        if (quadY[i] < 0.0) quadY[i] = 0.0;
        if (quadY[i] > (double)(height - 1)) quadY[i] = (double)(height - 1);
    }

    // 按 TL, TR, BR, BL 排序。
    int tl = 0, tr = 0, br = 0, bl = 0;
    double minSum = 1e30, maxSum = -1e30, maxDiff = -1e30, minDiff = 1e30;
    for (int i = 0; i < 4; i++) {
        double sum = quadX[i] + quadY[i];
        double diff = quadX[i] - quadY[i];
        if (sum < minSum) { minSum = sum; tl = i; }
        if (sum > maxSum) { maxSum = sum; br = i; }
        if (diff > maxDiff) { maxDiff = diff; tr = i; }
        if (diff < minDiff) { minDiff = diff; bl = i; }
    }
    int order[4] = {tl, tr, br, bl};
    for (int i = 0; i < 4; i++) {
        result->x[i] = quadX[order[i]];
        result->y[i] = quadY[order[i]];
    }

    double orientation = atan2(dy, dx) * 180.0 / M_PI;
    while (orientation <= -180.0) orientation += 360.0;
    while (orientation > 180.0) orientation -= 360.0;
    result->orientation = orientation;
}

/// 判断结果是否与已有结果重复（同文本且中心距离接近）。
/// @param results 结果集合。
/// @param candidate 候选结果。
/// @return 已存在返回 true。
static inline bool QC1DScanResultsContains(const QC1DScanResults *results,
                                           const QC1DScanResult *candidate) {
    double cx = 0.0;
    double cy = 0.0;
    for (int i = 0; i < 4; i++) {
        cx += candidate->x[i];
        cy += candidate->y[i];
    }
    cx *= 0.25;
    cy *= 0.25;
    for (int i = 0; i < results->count; i++) {
        const QC1DScanResult *existing = &results->items[i];
        if (existing->type != candidate->type || strcmp(existing->text, candidate->text) != 0) {
            continue;
        }
        double ex = 0.0;
        double ey = 0.0;
        for (int j = 0; j < 4; j++) {
            ex += existing->x[j];
            ey += existing->y[j];
        }
        ex *= 0.25;
        ey *= 0.25;
        if (fabs(ex - cx) < 32.0 && fabs(ey - cy) < 32.0) {
            return true;
        }
    }
    return false;
}

/// ITF 起始符快速闸门：4 段窄元素宽度接近才进入完整解码，降低新增码制对现有扫描耗时的影响。
/// @param widths 条空宽度。
/// @param runCount 段数。
/// @param index 候选起始黑条索引。
/// @return 可能为 ITF 起始符返回 true。
static inline bool QC1DScanLooksLikeITFStart(const int *widths, int runCount, int index) {
    if (index < 0 || index + 4 > runCount || !widths) {
        return false;
    }
    int minWidth = widths[index];
    int maxWidth = widths[index];
    for (int i = 0; i < 4; i++) {
        int width = widths[index + i];
        if (width <= 0) {
            return false;
        }
        if (width < minWidth) minWidth = width;
        if (width > maxWidth) maxWidth = width;
    }
    return minWidth > 0 && maxWidth <= minWidth * 2.3;
}

/// Codabar 起始符快速闸门：7 段内必须同时存在窄元素与宽元素，再进入完整模板匹配。
/// @param widths 条空宽度。
/// @param runCount 段数。
/// @param index 候选起始黑条索引。
/// @return 可能为 Codabar 起始符返回 true。
static inline bool QC1DScanLooksLikeCodabarStart(const int *widths, int runCount, int index) {
    if (index < 0 || index + 7 > runCount || !widths) {
        return false;
    }
    int minWidth = widths[index];
    int maxWidth = widths[index];
    for (int i = 0; i < 7; i++) {
        int width = widths[index + i];
        if (width <= 0) {
            return false;
        }
        if (width < minWidth) minWidth = width;
        if (width > maxWidth) maxWidth = width;
    }
    if (minWidth <= 0) {
        return false;
    }
    double ratio = (double)maxWidth / (double)minWidth;
    return ratio >= 1.4 && ratio <= 4.8;
}

/// 尝试从提取的条空序列中解码并追加结果。
/// @param widths 条空宽度。
/// @param starts 各段起始样本索引。
/// @param isBlack 黑白标志。
/// @param runCount 段数。
/// @param mask 码制掩码。
/// @param maxResults 最大结果数。
/// @param out 结果集合。
/// @param originX 扫描线起点画面 x。
/// @param originY 扫描线起点画面 y。
/// @param dx 扫描线方向 x 分量。
/// @param dy 扫描线方向 y 分量。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param gray 灰度缓冲。
/// @param bytesPerRow 行跨度。
/// @return 已达到 maxResults 返回 true。
static inline bool QC1DScanDecodeRuns(const int *widths, const int *starts,
                                      const uint8_t *isBlack, int runCount,
                                      unsigned int mask, int maxResults, QC1DScanResults *out,
                                      double originX, double originY, double dx, double dy,
                                      int width, int height, const uint8_t *gray,
                                      int bytesPerRow) {
    for (int index = 0; index < runCount; index++) {
        if (!isBlack[index] || !QC1DScanHasQuietZone(widths, isBlack, runCount, index)) {
            continue;
        }
        int remaining = runCount - index;
        char text[QC1D_SCAN_MAX_TEXT];
        int type = 0;
        bool found = false;
        bool isUPC = false;
        char addonText[16] = {0};

        if (remaining >= 59 && (mask & 3u) != 0) {
            if (QC1DDecodeEANRuns(widths + index, remaining, text, (int)sizeof(text), &isUPC)) {
                if (isUPC) {
                    if (mask & 2u) {
                        type = QC1D_SCAN_TYPE_UPCA;
                        // UPC-A 对外输出 12 位数字，去掉 EAN-13 前导 0。
                        memmove(text, text + 1, strlen(text));
                    } else if (mask & 1u) {
                        type = QC1D_SCAN_TYPE_EAN13;
                    }
                } else if (mask & 1u) {
                    type = QC1D_SCAN_TYPE_EAN13;
                }
                found = (type != 0);
            }
        }
        if (!found && remaining >= 19 && (mask & 4u) != 0) {
            if (QC1DDecodeCode128Runs(widths + index, remaining, text, (int)sizeof(text))) {
                type = QC1D_SCAN_TYPE_CODE128;
                found = true;
            }
        }
        if (!found && remaining >= 19 && (mask & 8u) != 0) {
            if (QC1DDecodeCode39Runs(widths + index, remaining, text, (int)sizeof(text))) {
                type = QC1D_SCAN_TYPE_CODE39;
                found = true;
            }
        }
        if (!found && remaining >= 27 && (mask & 16u) != 0 &&
            QC1DScanLooksLikeITFStart(widths, runCount, index)) {
            if (QC1DDecodeITFRuns(widths + index, remaining, text, (int)sizeof(text), NULL)) {
                type = QC1D_SCAN_TYPE_ITF;
                found = true;
            }
        }
        if (!found && remaining >= 23 && (mask & 32u) != 0 &&
            QC1DScanLooksLikeCodabarStart(widths, runCount, index)) {
            if (QC1DDecodeCodabarRuns(widths + index, remaining, text, (int)sizeof(text), NULL)) {
                type = QC1D_SCAN_TYPE_CODABAR;
                found = true;
            }
        }
        if (!found) {
            continue;
        }
        // EAN-13 / UPC-A 主码右侧若存在足够间隔，尝试解析图书/价格附加码；不改变主码文本。
        if ((type == QC1D_SCAN_TYPE_EAN13 || type == QC1D_SCAN_TYPE_UPCA) &&
            remaining >= 74 && widths[index + 59] > 0) {
            double module = ((double)widths[index] + widths[index + 1] + widths[index + 2]) / 3.0;
            if (module > 0.0 && (double)widths[index + 59] >= module * 4.0) {
                QC1DDecodeEANAddonRuns(widths + index + 60, remaining - 60, module,
                                       addonText, (int)sizeof(addonText), NULL);
            }
        }
        QC1DScanResult candidate;
        memset(&candidate, 0, sizeof(candidate));
        candidate.type = type;
        strncpy(candidate.text, text, sizeof(candidate.text) - 1);
        candidate.text[sizeof(candidate.text) - 1] = '\0';
        if (addonText[0] != '\0') {
            strncpy(candidate.addonText, addonText, sizeof(candidate.addonText) - 1);
            candidate.addonText[sizeof(candidate.addonText) - 1] = '\0';
        }
        QC1DScanComputeGeometry(widths, starts, isBlack, runCount, index,
                                originX, originY, dx, dy, width, height, gray, bytesPerRow,
                                &candidate);
        if (!QC1DScanResultsContains(out, &candidate)) {
            if (out->count < QC1D_SCAN_MAX_RESULTS && out->count < maxResults) {
                out->items[out->count++] = candidate;
            }
        }
        if (out->count >= maxResults) {
            return true;
        }
    }
    return false;
}

/// 对单条扫描线做正向与反向解码。
/// @param line 采样后的灰度扫描线。
/// @param lineLength 扫描线样本数。
/// @param originX 起点画面 x。
/// @param originY 起点画面 y。
/// @param dx 扫描方向 x。
/// @param dy 扫描方向 y。
/// @param mask 码制掩码。
/// @param maxResults 最大结果数。
/// @param out 结果集合。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param gray 灰度缓冲。
/// @param bytesPerRow 行跨度。
/// @return 已达到 maxResults 返回 true。
static inline bool QC1DScanDecodeLine(const uint8_t *line, int lineLength,
                                      double originX, double originY, double dx, double dy,
                                      unsigned int mask, int maxResults, QC1DScanResults *out,
                                      int width, int height, const uint8_t *gray,
                                      int bytesPerRow) {
    int widths[QC1D_SCAN_MAX_RUNS];
    int starts[QC1D_SCAN_MAX_RUNS];
    uint8_t isBlack[QC1D_SCAN_MAX_RUNS];
    int runCount = QC1DScanExtractRuns(line, lineLength, widths, starts, isBlack,
                                       QC1D_SCAN_MAX_RUNS);
    if (runCount < 19) {
        return false;
    }
    if (QC1DScanDecodeRuns(widths, starts, isBlack, runCount, mask, maxResults, out,
                           originX, originY, dx, dy, width, height, gray, bytesPerRow)) {
        return true;
    }

    // 反向扫描线：处理 180 度旋转条码，不重新采样。
    int revWidths[QC1D_SCAN_MAX_RUNS];
    int revStarts[QC1D_SCAN_MAX_RUNS];
    uint8_t revIsBlack[QC1D_SCAN_MAX_RUNS];
    for (int i = 0; i < runCount; i++) {
        int j = runCount - 1 - i;
        revWidths[i] = widths[j];
        revStarts[i] = lineLength - starts[j] - widths[j];
        revIsBlack[i] = isBlack[j];
    }
    double revOriginX = originX + dx * (double)(lineLength - 1);
    double revOriginY = originY + dy * (double)(lineLength - 1);
    return QC1DScanDecodeRuns(revWidths, revStarts, revIsBlack, runCount, mask, maxResults, out,
                              revOriginX, revOriginY, -dx, -dy, width, height, gray, bytesPerRow);
}

/// 扫描灰度图中的一维码。
/// @param gray 8 位灰度缓冲。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param bytesPerRow 行跨度。
/// @param mask 码制掩码（EAN13=1, UPCA=2, Code128=4, Code39=8, ITF=16, Codabar=32）。
/// @param maxResults 最大结果数，1..QC1D_SCAN_MAX_RESULTS。
/// @param timeBudgetMs 时间预算（毫秒）；<=0 不限制。
/// @param out 输出结果集合，调用方初始化或由本函数清零。
/// @return 返回识别结果数量。
static inline int QC1DScanGray(const uint8_t *gray, int width, int height, int bytesPerRow,
                               unsigned int mask, int maxResults, double timeBudgetMs,
                               QC1DScanResults *out) {
    if (!gray || !out || width <= 0 || height <= 0 || bytesPerRow < width) {
        return 0;
    }
    memset(out, 0, sizeof(*out));
    if (maxResults <= 0) {
        maxResults = 1;
    }
    if (maxResults > QC1D_SCAN_MAX_RESULTS) {
        maxResults = QC1D_SCAN_MAX_RESULTS;
    }
    if (mask == 0) {
        mask = 0x3Fu;
    }
    double startTime = QC1DScanNowMs();

    double halfDiagonal = sqrt((double)width * (double)width +
                               (double)height * (double)height) * 0.5 + 2.0;
    int lineLength = (int)ceil(halfDiagonal * 2.0) + 1;
    uint8_t *line = (uint8_t *)malloc((size_t)lineLength);
    if (!line) {
        return 0;
    }
    int minDimension = width < height ? width : height;
    int lineStep = minDimension / 80;
    if (lineStep < 3) lineStep = 3;
    if (lineStep > 8) lineStep = 8;

    double cx = (double)width * 0.5;
    double cy = (double)height * 0.5;
    bool finished = false;
    // 优先水平（0°）与垂直（90°），其余方向保持 10° 递增，兼顾横竖码速度与斜向码耗时。
    static const int angleOrder[18] = {
        0, 90, 10, 20, 30, 40, 50, 60, 70, 80, 100, 110, 120, 130, 140, 150, 160, 170,
    };
    for (int angleIndex = 0; angleIndex < 18 && !finished; angleIndex++) {
        double angle = (double)angleOrder[angleIndex] * M_PI / 180.0;
        double dx = cos(angle);
        double dy = sin(angle);
        double nx = -dy;
        double ny = dx;
        for (double offset = -halfDiagonal; offset <= halfDiagonal; offset += lineStep) {
            if (timeBudgetMs > 0.0 && QC1DScanNowMs() - startTime > timeBudgetMs) {
                finished = true;
                break;
            }
            double originX = cx + nx * offset - dx * halfDiagonal;
            double originY = cy + ny * offset - dy * halfDiagonal;
            for (int i = 0; i < lineLength; i++) {
                double px = originX + dx * (double)i;
                double py = originY + dy * (double)i;
                if (px < -0.5 || py < -0.5 ||
                    px >= (double)width - 0.5 || py >= (double)height - 0.5) {
                    line[i] = 255;
                } else {
                    int ix = (int)(px + 0.5);
                    int iy = (int)(py + 0.5);
                    if (ix < 0) ix = 0;
                    if (ix >= width) ix = width - 1;
                    if (iy < 0) iy = 0;
                    if (iy >= height) iy = height - 1;
                    line[i] = gray[(size_t)iy * (size_t)bytesPerRow + (size_t)ix];
                }
            }
            if (QC1DScanDecodeLine(line, lineLength, originX, originY, dx, dy,
                                   mask, maxResults, out, width, height, gray, bytesPerRow)) {
                finished = true;
                break;
            }
        }
    }
    free(line);
    return out->count;
}

#endif /* QC1DSCAN_H */