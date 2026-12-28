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

/// 计算单条扫描线的 Otsu 阈值。
/// @param line 扫描线灰度样本。
/// @param length 样本数量。
/// @return 有效阈值（0..255）；对比度不足或输入非法返回 -1。
static inline int QC1DScanOtsuThresholdRange(const uint8_t *line, int length,
                                             int begin, int end) {
    if (!line || length < 16) {
        return -1;
    }
    if (begin < 0) begin = 0;
    if (end > length) end = length;
    if (end - begin < 16) {
        begin = 0;
        end = length;
    }
    int count = end - begin;
    int hist[256];
    memset(hist, 0, sizeof(hist));
    int minV = 255;
    int maxV = 0;
    for (int i = begin; i < end; i++) {
        int v = line[i];
        hist[v]++;
        if (v < minV) minV = v;
        if (v > maxV) maxV = v;
    }
    if (maxV - minV < 24) {
        return -1;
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
        long weightForeground = (long)count - weightBackground;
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
    return bestThreshold;
}

/// 计算单条扫描线的 Otsu 阈值。
/// @param line 扫描线灰度样本。
/// @param length 样本数量。
/// @return 有效阈值（0..255）；对比度不足或输入非法返回 -1。
static inline int QC1DScanOtsuThreshold(const uint8_t *line, int length) {
    return QC1DScanOtsuThresholdRange(line, length, 0, length);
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
    int bestThreshold = QC1DScanOtsuThreshold(line, length);
    if (bestThreshold < 0) {
        return 0;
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

/// 从扫描线提取亚像素精度的条空序列，输出宽度按 1/16 像素定点缩放。
/// 细模块条码（约 1~1.5 像素/模块）经整数阈值后会丢失 0.3~0.5 像素的宽度差，
/// 这里用阈值交叉点线性插值得到小数边界，供 Code128 兜底匹配使用。
/// @param line 扫描线灰度样本。
/// @param length 样本数量。
/// @param widths16 输出各段宽度（1/16 像素）。
/// @param widths 输出四舍五入后的整像素宽度，用于几何与静区判定。
/// @param starts 输出各段起始样本索引。
/// @param isBlack 输出各段是否为黑条。
/// @param maxRuns 数组容量。
/// @return 成功返回段数；对比度不足或段数超限返回 0。
static inline int QC1DScanExtractSubpixelRunsThreshold(const uint8_t *line, int length,
                                                       int threshold, int *widths16,
                                                       int *widths, int *starts,
                                                       uint8_t *isBlack, int maxRuns) {
    if (!line || length < 16 || maxRuns < 2 || threshold < 0) {
        return 0;
    }
    int runCount = 0;
    double previousCross = 0.0;
    bool hasPrevious = false;
    bool runIsBlack = false;
    int runStart = 0;
    for (int i = 0; i < length - 1; i++) {
        int a = line[i];
        int b = line[i + 1];
        bool aBlack = a <= threshold;
        bool bBlack = b <= threshold;
        if (aBlack == bBlack) {
            continue;
        }
        double fraction = (double)(threshold - a) / (double)(b - a);
        double cross = (double)i + fraction;
        if (!hasPrevious) {
            previousCross = cross;
            runStart = (int)lrint(cross);
            runIsBlack = bBlack;
            hasPrevious = true;
            continue;
        }
        double width = cross - previousCross;
        if (width <= 0.0) {
            continue;
        }
        if (runCount >= maxRuns) {
            return 0;
        }
        int w16 = (int)lrint(width * 16.0);
        if (w16 < 1) {
            w16 = 1;
        }
        int w = (int)lrint(width);
        if (w < 1) {
            w = 1;
        }
        widths16[runCount] = w16;
        widths[runCount] = w;
        starts[runCount] = runStart;
        isBlack[runCount] = runIsBlack ? 1 : 0;
        runCount++;
        runStart = (int)lrint(cross);
        previousCross = cross;
        runIsBlack = bBlack;
    }
    // 末尾段延伸到整行末端，保证静区统计与几何跨度完整。
    if (hasPrevious && runCount < maxRuns) {
        double width = (double)length - previousCross;
        if (width > 0.0) {
            int w16 = (int)lrint(width * 16.0);
            if (w16 < 1) {
                w16 = 1;
            }
            int w = (int)lrint(width);
            if (w < 1) {
                w = 1;
            }
            widths16[runCount] = w16;
            widths[runCount] = w;
            starts[runCount] = runStart;
            isBlack[runCount] = runIsBlack ? 1 : 0;
            runCount++;
        }
    }
    return runCount;
}

/// 使用 Otsu 阈值提取亚像素条空宽度。
/// @param line 扫描线灰度样本。
/// @param length 样本数量。
/// @param widths16 输出 1/16 像素定点宽度。
/// @param widths 输出整像素宽度。
/// @param starts 输出各段起始样本索引。
/// @param isBlack 输出黑白标志。
/// @param maxRuns 输出容量。
/// @return 返回段数；失败返回 0。
static inline int QC1DScanExtractSubpixelRuns(const uint8_t *line, int length,
                                              int *widths16, int *widths, int *starts,
                                              uint8_t *isBlack, int maxRuns) {
    if (!line || length < 16 || maxRuns < 2) {
        return 0;
    }
    int threshold = QC1DScanOtsuThreshold(line, length);
    if (threshold < 0) {
        return 0;
    }
    return QC1DScanExtractSubpixelRunsThreshold(line, length, threshold, widths16, widths,
                                                starts, isBlack, maxRuns);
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

/// Code128 亚像素兜底使用更严格的静区要求：至少 5 倍最窄条空，
/// 避免从条码内部某个巧合匹配起始符的位置误切出短码或伪码。
/// @param widths 条空宽度。
/// @param isBlack 黑白标志。
/// @param runCount 段数。
/// @param index 候选黑条段索引。
/// @return 静区足够宽或位于行首返回 true。
static inline bool QC1DScanHasQuietZoneMultiple(const int *widths, const uint8_t *isBlack,
                                                int runCount, int index, int multiple) {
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
    return widths[index - 1] >= minWidth * multiple;
}

static inline bool QC1DScanHasStrongQuietZone(const int *widths, const uint8_t *isBlack,
                                              int runCount, int index) {
    return QC1DScanHasQuietZoneMultiple(widths, isBlack, runCount, index, 5);
}

/// 亚像素兜底结果的字符可靠性检查：低分辨率下条空宽度抖动容易把符号解成标点或空格，
/// 仅接受常见业务码值字符集，避免返回乱码结果；常规主链路不受此限制。
/// @param text Code128 解码文本。
/// @return 字符集可靠返回 true。
static inline bool QC1DScanFallbackTextReliable(const char *text) {
    if (!text) {
        return false;
    }
    int length = 0;
    for (int i = 0; text[i] != '\0'; i++) {
        unsigned char ch = (unsigned char)text[i];
        bool ok = (ch >= '0' && ch <= '9') ||
                  (ch >= 'A' && ch <= 'Z') ||
                  (ch >= 'a' && ch <= 'z') ||
                  ch == '-' || ch == '.' || ch == '_' || ch == '/' || ch == '+';
        if (!ok) {
            return false;
        }
        length++;
    }
    return length >= 6 && length <= 32;
}

/// 校验结束符之后是否仍有足够宽的白色静区，过滤文本行中的伪 Code128 匹配。
/// @param widths 条空宽度。
/// @param isBlack 黑白标志。
/// @param runCount 段数。
/// @param index 候选起始黑条段索引。
/// @param symbolCount 解码得到的符号数（含起始符与校验符）。
/// @param modulePx 估算模块宽度（像素）。
/// @return 结束符后存在白色静区返回 true。
static inline bool QC1DScanHasRightQuietZone(const int *widths, const uint8_t *isBlack,
                                             int runCount, int index, int symbolCount,
                                             double modulePx) {
    if (!widths || !isBlack || symbolCount < 3 || index < 0) {
        return false;
    }
    int next = index + symbolCount * 6 + 7;
    if (next >= runCount || isBlack[next]) {
        return false;
    }
    int required = (int)ceil(modulePx * 6.0);
    if (required < 8) {
        required = 8;
    }
    return widths[next] >= required;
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

/// 判断解码文本是否合理：拒绝空串与控制字符，降低斜线穿过其他图形产生的误检。
/// @param text 解码文本。
/// @param type 码制编号。
/// @return 合理返回 true。
static inline bool QC1DScanTextIsPlausible(const char *text, int type) {
    if (!text || text[0] == '\0') {
        return false;
    }
    int printableCount = 0;
    for (int i = 0; text[i] != '\0'; i++) {
        unsigned char ch = (unsigned char)text[i];
        // Code 128 FNC1 数据中间输出为 GS（0x1D），属于合法 GS1 分隔符。
        if (ch == 0x1D && type == QC1D_SCAN_TYPE_CODE128) {
            continue;
        }
        if (ch < 0x20 || ch == 0x7F) {
            return false;
        }
        printableCount++;
    }
    if (printableCount == 0) {
        return false;
    }
    // 最短长度闸门：无校验码的码制（Code 39 / Codabar）单字符结果几乎都是噪声误检。
    int minLength = 1;
    switch (type) {
        case QC1D_SCAN_TYPE_EAN13: minLength = 13; break;
        case QC1D_SCAN_TYPE_UPCA: minLength = 12; break;
        case QC1D_SCAN_TYPE_ITF: minLength = 4; break;
        case QC1D_SCAN_TYPE_CODE39: minLength = 2; break;
        case QC1D_SCAN_TYPE_CODABAR: minLength = 2; break;
        default: minLength = 1; break;
    }
    int length = 0;
    for (int i = 0; text[i] != '\0'; i++) {
        length++;
    }
    return length >= minLength;
}

/// 判断从 index 起连续 count 段宽度是否近似相等（允许 ±40% 波动）。
/// @param widths 条空宽度。
/// @param index 起始段索引。
/// @param count 比较段数。
/// @return 近似相等返回 true。
static inline bool QC1DScanStartRunsEqual(const int *widths, int index, int count) {
    int base = widths[index];
    if (base <= 0) {
        return false;
    }
    double low = (double)base * 0.6;
    double high = (double)base * 1.4;
    for (int i = 1; i < count; i++) {
        double w = (double)widths[index + i];
        if (w < low || w > high) {
            return false;
        }
    }
    return true;
}

/// 判断起点是否符合 Code39 起始符 '*' 的宽窄结构（宽元素位于第 1、4、6 段）。
/// @param widths 条空宽度。
/// @param runCount 总段数。
/// @param index 起始段索引。
/// @return 符合返回 true。
static inline bool QC1DScanLooksLikeCode39Start(const int *widths, int runCount, int index) {
    if (index + 9 > runCount) {
        return false;
    }
    static const int narrowPos[6] = {0, 2, 3, 5, 7, 8};
    static const int widePos[3] = {1, 4, 6};
    int narrowMin = 0x7fffffff;
    int narrowMax = 0;
    for (int i = 0; i < 6; i++) {
        int w = widths[index + narrowPos[i]];
        if (w <= 0) {
            return false;
        }
        if (w < narrowMin) narrowMin = w;
        if (w > narrowMax) narrowMax = w;
    }
    int wideMin = 0x7fffffff;
    int wideMax = 0;
    for (int i = 0; i < 3; i++) {
        int w = widths[index + widePos[i]];
        if (w <= 0) {
            return false;
        }
        if (w < wideMin) wideMin = w;
        if (w > wideMax) wideMax = w;
    }
    if (narrowMax > narrowMin * 2) {
        return false;
    }
    return (double)wideMin >= (double)narrowMax * 1.2 &&
           (double)wideMax <= (double)wideMin * 2.5;
}

/// 判断起点是否符合 Code128 起始符 2:1:1 的前三段宽度结构。
/// @param widths 条空宽度。
/// @param runCount 总段数。
/// @param index 起始段索引。
/// @return 符合返回 true。
static inline bool QC1DScanLooksLikeCode128Start(const int *widths, int runCount, int index) {
    if (index + 5 >= runCount) {
        return false;
    }
    int w0 = widths[index];
    int w1 = widths[index + 1];
    int w2 = widths[index + 2];
    if (w1 <= 0 || w2 <= 0) {
        return false;
    }
    if (!QC1DScanStartRunsEqual(widths, index + 1, 2)) {
        return false;
    }
    double ratio = (double)w0 / (double)w1;
    return ratio >= 1.3 && ratio <= 2.7;
}

/// 在条空序列的指定起始黑条处尝试解码一个候选（按掩码顺序尝试各码制）。
/// @param widths 条空宽度。
/// @param runCount 段数。
/// @param index 起始黑条索引。
/// @param mask 码制掩码。
/// @param outType 输出码制编号。
/// @param outText 输出文本缓冲。
/// @param outCapacity 文本缓冲容量。
/// @param outAddon 输出附加码缓冲，可为 NULL。
/// @param addonCapacity 附加码缓冲容量。
/// @return 解码成功返回 true。
static inline bool QC1DScanDecodeAtIndex(const int *widths, int runCount, int index,
                                         unsigned int mask, int *outType,
                                         char *outText, int outCapacity,
                                         char *outAddon, int addonCapacity) {
    int remaining = runCount - index;
    int type = 0;
    bool found = false;
    bool isUPC = false;
    char addonText[16] = {0};

    // 廉价起点结构闸门：EAN 起始保护符为 1:1:1 三根等宽条空、Code128 起符前 3 段为 2:1:1，
    // 不满足时必然不是对应码制，避免对每个起点做完整解码尝试。
    if (remaining >= 59 && (mask & 3u) != 0 &&
        QC1DScanStartRunsEqual(widths, index, 3)) {
        if (QC1DDecodeEANRuns(widths + index, remaining, outText, outCapacity, &isUPC)) {
            if (isUPC) {
                if (mask & 2u) {
                    type = QC1D_SCAN_TYPE_UPCA;
                    // UPC-A 对外输出 12 位数字，去掉 EAN-13 前导 0。
                    memmove(outText, outText + 1, strlen(outText));
                } else if (mask & 1u) {
                    type = QC1D_SCAN_TYPE_EAN13;
                }
            } else if (mask & 1u) {
                type = QC1D_SCAN_TYPE_EAN13;
            }
            found = (type != 0);
        }
    }
    if (!found && remaining >= 19 && (mask & 4u) != 0 &&
        QC1DScanLooksLikeCode128Start(widths, runCount, index)) {
        if (QC1DDecodeCode128Runs(widths + index, remaining, outText, outCapacity)) {
            type = QC1D_SCAN_TYPE_CODE128;
            found = true;
        }
    }
    if (!found && remaining >= 19 && (mask & 8u) != 0 &&
        QC1DScanLooksLikeCode39Start(widths, runCount, index)) {
        if (QC1DDecodeCode39Runs(widths + index, remaining, outText, outCapacity)) {
            type = QC1D_SCAN_TYPE_CODE39;
            found = true;
        }
    }
    if (!found && remaining >= 27 && (mask & 16u) != 0 &&
        QC1DScanLooksLikeITFStart(widths, runCount, index)) {
        if (QC1DDecodeITFRuns(widths + index, remaining, outText, outCapacity, NULL)) {
            type = QC1D_SCAN_TYPE_ITF;
            found = true;
        }
    }
    if (!found && remaining >= 23 && (mask & 32u) != 0 &&
        QC1DScanLooksLikeCodabarStart(widths, runCount, index)) {
        if (QC1DDecodeCodabarRuns(widths + index, remaining, outText, outCapacity, NULL)) {
            type = QC1D_SCAN_TYPE_CODABAR;
            found = true;
        }
    }
    if (!found) {
        return false;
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
    if (outType) {
        *outType = type;
    }
    if (outAddon && addonCapacity > 0 && addonText[0] != '\0') {
        strncpy(outAddon, addonText, (size_t)addonCapacity - 1);
        outAddon[addonCapacity - 1] = '\0';
    }
    return true;
}

/// 在亚像素条空序列中尝试解码 Code128。
/// @param widths16 1/16 像素定点宽度。
/// @param widths 整像素宽度，用于静区判断。
/// @param isBlack 黑白标志。
/// @param runCount 段数。
/// @param expectedText 期望文本；为空时返回首个成功结果。
/// @param outText 输出文本缓冲；可为 NULL。
/// @param outCapacity 输出缓冲容量。
/// @param outIndex 输出命中起始段索引；可为 NULL。
/// @return 找到有效 Code128 返回 true。
static inline bool QC1DScanFindCode128Subpixel(const int *widths16, const int *widths,
                                               const uint8_t *isBlack, int runCount,
                                               const char *expectedText,
                                               char *outText, int outCapacity, int *outIndex) {
    if (!widths16 || !widths || !isBlack || runCount < 19) {
        return false;
    }
    char text[QC1D_SCAN_MAX_TEXT];
    for (int index = 0; index < runCount; index++) {
        if (!isBlack[index] ||
            !QC1DScanHasStrongQuietZone(widths, isBlack, runCount, index)) {
            continue;
        }
        if (runCount - index < 19) {
            break;
        }
        text[0] = '\0';
        if (!QC1DDecodeCode128RunsLenient(widths16 + index, runCount - index, text,
                                          (int)sizeof(text))) {
            continue;
        }
        if (expectedText && expectedText[0] != '\0' && strcmp(text, expectedText) != 0) {
            continue;
        }
        if (outText && outCapacity > 0) {
            strncpy(outText, text, (size_t)outCapacity - 1);
            outText[outCapacity - 1] = '\0';
        }
        if (outIndex) {
            *outIndex = index;
        }
        return true;
    }
    return false;
}

/// 沿候选自身的朝向做平行线复核：真条码在垂直方向多条平行扫描线上会稳定解出同一文本，
/// 斜线穿过其他图形产生的偶然误检在偏移后文本会变化，从而被过滤。
/// @param candidate 候选结果（已计算四角几何）。
/// @param gray 灰度缓冲。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param bytesPerRow 行跨度。
/// @param originX 原始扫描线起点画面 x。
/// @param originY 原始扫描线起点画面 y。
/// @param dx 原始扫描线方向 x 分量。
/// @param dy 原始扫描线方向 y 分量。
/// @param spanStart 候选条码区起始样本索引。
/// @param spanEnd 候选条码区结束样本索引。
/// @return 复核通过或无法复核（内存不足）返回 true；确认是误检返回 false。
/// 复核被拒候选缓存容量；同一物理区域在相邻扫描线/角度会被反复解出，缓存可避免重复复核。
#define QC1D_SCAN_MAX_REJECTS 32

/// 已复核但未通过的候选记录。
typedef struct {
    int type;                 ///< 码制编号。
    unsigned long long hash;  ///< 文本哈希（FNV-1a）。
    size_t length;            ///< 文本长度。
    double cx;                ///< 中心 x。
    double cy;                ///< 中心 y。
} QC1DScanRejectEntry;

/// 复核被拒候选缓存。
typedef struct {
    int count;                                  ///< 记录数量。
    QC1DScanRejectEntry items[QC1D_SCAN_MAX_REJECTS]; ///< 记录数组。
} QC1DScanRejectCache;

/// 计算文本 FNV-1a 哈希。
/// @param text 文本。
/// @return 64 位哈希值。
static inline unsigned long long QC1DScanTextHash(const char *text) {
    unsigned long long hash = 1469598103934665603ULL;
    for (const unsigned char *p = (const unsigned char *)text; p && *p; p++) {
        hash ^= (unsigned long long)(*p);
        hash *= 1099511628211ULL;
    }
    return hash;
}

/// 候选中心坐标。
/// @param candidate 候选结果。
/// @param cx 输出中心 x。
/// @param cy 输出中心 y。
static inline void QC1DScanCenterOf(const QC1DScanResult *candidate, double *cx, double *cy) {
    double sx = 0.0;
    double sy = 0.0;
    for (int i = 0; i < 4; i++) {
        sx += candidate->x[i];
        sy += candidate->y[i];
    }
    *cx = sx * 0.25;
    *cy = sy * 0.25;
}

/// 判断候选是否已被复核拒绝。
/// @param cache 拒绝缓存，可为空。
/// @param candidate 候选结果。
/// @return 命中缓存返回 true。
static inline bool QC1DScanRejectCacheContains(const QC1DScanRejectCache *cache,
                                               const QC1DScanResult *candidate) {
    if (!cache || cache->count <= 0 || !candidate) {
        return false;
    }
    unsigned long long hash = QC1DScanTextHash(candidate->text);
    size_t length = strlen(candidate->text);
    double cx = 0.0;
    double cy = 0.0;
    QC1DScanCenterOf(candidate, &cx, &cy);
    for (int i = 0; i < cache->count; i++) {
        const QC1DScanRejectEntry *entry = &cache->items[i];
        if (entry->type != candidate->type || entry->hash != hash || entry->length != length) {
            continue;
        }
        if (fabs(entry->cx - cx) < 48.0 && fabs(entry->cy - cy) < 48.0) {
            return true;
        }
    }
    return false;
}

/// 记录复核被拒的候选。
/// @param cache 拒绝缓存，可为空。
/// @param candidate 候选结果。
static inline void QC1DScanRejectCacheAdd(QC1DScanRejectCache *cache,
                                          const QC1DScanResult *candidate) {
    if (!cache || !candidate || cache->count >= QC1D_SCAN_MAX_REJECTS) {
        return;
    }
    QC1DScanRejectEntry *entry = &cache->items[cache->count++];
    entry->type = candidate->type;
    entry->hash = QC1DScanTextHash(candidate->text);
    entry->length = strlen(candidate->text);
    QC1DScanCenterOf(candidate, &entry->cx, &entry->cy);
}

/// 待确认候选表容量；同一码值需在相邻扫描线重复出现才进入复核，避免噪声候选逐线复核。
#define QC1D_SCAN_MAX_PENDING 64

/// 待确认候选记录。
typedef struct {
    int type;                 ///< 码制编号。
    unsigned long long hash;  ///< 文本哈希。
    size_t length;            ///< 文本长度。
    double cx;                ///< 中心 x。
    double cy;                ///< 中心 y。
    int verified;             ///< 是否已完成复核（通过或被拒）。
} QC1DScanPendingEntry;

/// 扫描过程中的候选确认状态。
typedef struct {
    int count;                                        ///< 待确认记录数。
    QC1DScanRejectCache rejects;                      ///< 复核被拒缓存。
    QC1DScanPendingEntry pending[QC1D_SCAN_MAX_PENDING]; ///< 待确认候选。
    int pendingNext;                                  ///< 环形覆盖游标。
} QC1DScanCandidateState;
/// 在待确认表中查找同一码值且位置相近的候选。
/// @param state 候选确认状态。
/// @param candidate 候选结果。
/// @return 命中的记录；未命中返回 NULL。
static inline QC1DScanPendingEntry *QC1DScanPendingFind(QC1DScanCandidateState *state,
                                                         const QC1DScanResult *candidate) {
    if (!state || !candidate) {
        return NULL;
    }
    unsigned long long hash = QC1DScanTextHash(candidate->text);
    size_t length = strlen(candidate->text);
    double cx = 0.0;
    double cy = 0.0;
    QC1DScanCenterOf(candidate, &cx, &cy);
    for (int i = 0; i < state->count; i++) {
        QC1DScanPendingEntry *entry = &state->pending[i];
        if (entry->type != candidate->type || entry->hash != hash || entry->length != length) {
            continue;
        }
        if (fabs(entry->cx - cx) < 128.0 && fabs(entry->cy - cy) < 128.0) {
            return entry;
        }
    }
    return NULL;
}

/// 登记一条首次出现的待确认候选。
/// @param state 候选确认状态。
/// @param candidate 候选结果。
/// @return 新登记记录；状态为空返回 NULL。
static inline QC1DScanPendingEntry *QC1DScanPendingAdd(QC1DScanCandidateState *state,
                                                        const QC1DScanResult *candidate) {
    if (!state || !candidate) {
        return NULL;
    }
    int slot = -1;
    if (state->count < QC1D_SCAN_MAX_PENDING) {
        slot = state->count++;
    } else {
        slot = state->pendingNext % QC1D_SCAN_MAX_PENDING;
        state->pendingNext = (state->pendingNext + 1) % QC1D_SCAN_MAX_PENDING;
    }
    QC1DScanPendingEntry *entry = &state->pending[slot];
    memset(entry, 0, sizeof(*entry));
    entry->type = candidate->type;
    entry->hash = QC1DScanTextHash(candidate->text);
    entry->length = strlen(candidate->text);
    QC1DScanCenterOf(candidate, &entry->cx, &entry->cy);
    entry->verified = 0;
    return entry;
}

/// 对扫描线做局部均值与标准差归一化（定义见后文）。
static inline bool QC1DScanNormalizeLine(const uint8_t *line, int length, uint8_t *scratch);

static inline bool QC1DScanVerifyCandidate(const QC1DScanResult *candidate,
                                           const uint8_t *gray, int width, int height, int bytesPerRow,
                                           double originX, double originY, double dx, double dy,
                                           int spanStart, int spanEnd) {
    if (!candidate || !gray) {
        return true;
    }
    double nx = -dy;
    double ny = dx;
    double cx = 0.0;
    double cy = 0.0;
    for (int i = 0; i < 4; i++) {
        cx += candidate->x[i];
        cy += candidate->y[i];
    }
    cx *= 0.25;
    cy *= 0.25;
    double halfHeight = 0.0;
    for (int i = 0; i < 4; i++) {
        double proj = fabs((candidate->x[i] - cx) * nx + (candidate->y[i] - cy) * ny);
        if (proj > halfHeight) {
            halfHeight = proj;
        }
    }
    if (halfHeight < 2.0) {
        return false;
    }
    int span = spanEnd - spanStart + 1;
    if (span < 8) {
        return false;
    }
    // 余量需覆盖两侧静区（EAN 要求静区 ≥ 2 倍最窄条空），否则复核线自身无法通过静区闸门。
    int margin = 40;
    int lineLength = span + margin * 2;
    uint8_t *line = (uint8_t *)malloc((size_t)lineLength);
    if (!line) {
        return true;
    }
    int widths[QC1D_SCAN_MAX_RUNS];
    int starts[QC1D_SCAN_MAX_RUNS];
    uint8_t isBlack[QC1D_SCAN_MAX_RUNS];
    uint8_t *scratch = (uint8_t *)malloc((size_t)lineLength);
    unsigned int singleMask = 1u << (unsigned int)(candidate->type - 1);
    double offsets[4] = {
        halfHeight * 0.35, -halfHeight * 0.35,
        halfHeight * 0.7, -halfHeight * 0.7,
    };
    bool confirmed = false;
    for (int offsetIndex = 0; offsetIndex < 4 && !confirmed; offsetIndex++) {
        double offset = offsets[offsetIndex];
        double startX = originX + dx * (double)(spanStart - margin) + nx * offset;
        double startY = originY + dy * (double)(spanStart - margin) + ny * offset;
        for (int i = 0; i < lineLength; i++) {
            line[i] = (uint8_t)QC1DScanGrayAt(gray, width, height, bytesPerRow,
                                              startX + dx * (double)i, startY + dy * (double)i);
        }
        // 第一条通路用原始 Otsu 阈值；失败后对平行线做局部对比度归一化再试一次，
        // 覆盖强阴影/渐变下暗侧条空被吞掉的情况。复核只在候选已出现两次后触发，兜底代价可控。
        for (int pass = 0; pass < 2 && !confirmed; pass++) {
            if (pass == 1) {
                if (!scratch || !QC1DScanNormalizeLine(line, lineLength, scratch)) {
                    break;
                }
            }
            const uint8_t *source = pass == 0 ? line : scratch;
            int runCount = QC1DScanExtractRuns(source, lineLength, widths, starts, isBlack,
                                               QC1D_SCAN_MAX_RUNS);
            if (runCount < 19) {
                continue;
            }
            // 在平行线上按静区闸门尝试所有候选起点：像素级弯曲/桶形畸变会让各行的
            // 起始位置产生数像素到数十像素偏移，固定单点复核会漏掉正确起点。
            for (int index = 0; index < runCount && !confirmed; index++) {
                if (!isBlack[index] || !QC1DScanHasStrongQuietZone(widths, isBlack, runCount, index)) {
                    continue;
                }
                char text[QC1D_SCAN_MAX_TEXT];
                int type = 0;
                if (!QC1DScanDecodeAtIndex(widths, runCount, index, singleMask, &type,
                                           text, (int)sizeof(text), NULL, 0)) {
                    continue;
                }
                if (type == candidate->type && strcmp(text, candidate->text) == 0) {
                    confirmed = true;
                }
            }
            // 细模块 Code128 的整数条空会丢宽度，复核也使用亚像素条空再确认一次。
            if (!confirmed && candidate->type == QC1D_SCAN_TYPE_CODE128) {
                int baseThreshold = QC1DScanOtsuThreshold(source, lineLength);
                static const int factors[3] = {55, 70, 100};
                int widths16[QC1D_SCAN_MAX_RUNS];
                for (int f = 0; f < 3 && !confirmed && baseThreshold >= 0; f++) {
                    int thr = baseThreshold * factors[f] / 100;
                    int subCount = QC1DScanExtractSubpixelRunsThreshold(source, lineLength, thr,
                                                                        widths16, widths, starts,
                                                                        isBlack,
                                                                        QC1D_SCAN_MAX_RUNS);
                    if (subCount >= 19 &&
                        QC1DScanFindCode128Subpixel(widths16, widths, isBlack, subCount,
                                                    candidate->text, NULL, 0, NULL)) {
                        confirmed = true;
                    }
                }
            }
        }
    }
    free(line);
    free(scratch);
    return confirmed;
}

/// 计算候选四角的外接矩形面积。
/// @param result 结果。
/// @return 返回面积。
static inline double QC1DScanBBoxArea(const QC1DScanResult *result) {
    double minX = result->x[0];
    double maxX = result->x[0];
    double minY = result->y[0];
    double maxY = result->y[0];
    for (int i = 1; i < 4; i++) {
        if (result->x[i] < minX) minX = result->x[i];
        if (result->x[i] > maxX) maxX = result->x[i];
        if (result->y[i] < minY) minY = result->y[i];
        if (result->y[i] > maxY) maxY = result->y[i];
    }
    return (maxX - minX) * (maxY - minY);
}

/// 计算两个结果外接矩形的重叠比例（交集面积 / 较小矩形面积）。
/// @param a 结果 A。
/// @param b 结果 B。
/// @return 返回 0..1 的重叠比例。
static inline double QC1DScanBBoxOverlap(const QC1DScanResult *a, const QC1DScanResult *b) {
    double aMinX = a->x[0], aMaxX = a->x[0], aMinY = a->y[0], aMaxY = a->y[0];
    double bMinX = b->x[0], bMaxX = b->x[0], bMinY = b->y[0], bMaxY = b->y[0];
    for (int i = 1; i < 4; i++) {
        if (a->x[i] < aMinX) aMinX = a->x[i];
        if (a->x[i] > aMaxX) aMaxX = a->x[i];
        if (a->y[i] < aMinY) aMinY = a->y[i];
        if (a->y[i] > aMaxY) aMaxY = a->y[i];
        if (b->x[i] < bMinX) bMinX = b->x[i];
        if (b->x[i] > bMaxX) bMaxX = b->x[i];
        if (b->y[i] < bMinY) bMinY = b->y[i];
        if (b->y[i] > bMaxY) bMaxY = b->y[i];
    }
    double interW = fmin(aMaxX, bMaxX) - fmax(aMinX, bMinX);
    double interH = fmin(aMaxY, bMaxY) - fmax(aMinY, bMinY);
    if (interW <= 0.0 || interH <= 0.0) {
        return 0.0;
    }
    double inter = interW * interH;
    double areaA = QC1DScanBBoxArea(a);
    double areaB = QC1DScanBBoxArea(b);
    double minArea = fmin(areaA, areaB);
    if (minArea <= 0.0) {
        return 0.0;
    }
    return inter / minArea;
}

/// 将候选合并进结果集合：同一物理区域只保留一条结果。
/// 完全重复（同码制同文本且中心接近）直接丢弃；同一区域同码制出现更长文本（如 ITF 从内部条开始截出的后缀）替换为更长的一条；
/// 同一区域不同码制的候选（多为斜线误检）直接丢弃，保留先命中的结果。
/// @param results 结果集合。
/// @param candidate 候选结果。
/// @param maxResults 最大结果数。
static inline void QC1DScanAppendCandidate(QC1DScanResults *results,
                                           const QC1DScanResult *candidate,
                                           int maxResults) {
    for (int i = 0; i < results->count; i++) {
        QC1DScanResult *existing = &results->items[i];
        double overlap = QC1DScanBBoxOverlap(existing, candidate);
        if (existing->type == candidate->type && strcmp(existing->text, candidate->text) == 0) {
            double ex = 0.0, ey = 0.0, cx = 0.0, cy = 0.0;
            for (int j = 0; j < 4; j++) {
                ex += existing->x[j];
                ey += existing->y[j];
                cx += candidate->x[j];
                cy += candidate->y[j];
            }
            if (fabs(ex * 0.25 - cx * 0.25) < 32.0 && fabs(ey * 0.25 - cy * 0.25) < 32.0) {
                return;
            }
        }
        if (overlap < 0.6) {
            continue;
        }
        if (existing->type == candidate->type) {
            size_t existingLength = strlen(existing->text);
            size_t candidateLength = strlen(candidate->text);
            if (candidateLength > existingLength) {
                results->items[i] = *candidate;
            }
            return;
        }
        // 不同码制落在同一区域：保留先命中的结果。
        if (existing->type != candidate->type) {
            return;
        }
    }
    if (results->count < QC1D_SCAN_MAX_RESULTS && results->count < maxResults) {
        results->items[results->count++] = *candidate;
    }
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
                                      int bytesPerRow, QC1DScanCandidateState *state) {
    for (int index = 0; index < runCount; index++) {
        if (!isBlack[index] || !QC1DScanHasStrongQuietZone(widths, isBlack, runCount, index)) {
            continue;
        }
        char text[QC1D_SCAN_MAX_TEXT];
        text[0] = '\0';
        int type = 0;
        char addonText[16] = {0};
        if (!QC1DScanDecodeAtIndex(widths, runCount, index, mask, &type,
                                   text, (int)sizeof(text), addonText, (int)sizeof(addonText))) {
            continue;
        }
        if (!QC1DScanTextIsPlausible(text, type)) {
            continue;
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
        int spanStart = 0;
        int spanEnd = 0;
        QC1DScanBarcodeSpan(widths, starts, isBlack, runCount, index, &spanStart, &spanEnd);
        QC1DScanComputeGeometry(widths, starts, isBlack, runCount, index,
                                originX, originY, dx, dy, width, height, gray, bytesPerRow,
                                &candidate);
        if (state && QC1DScanRejectCacheContains(&state->rejects, &candidate)) {
            continue;
        }
        // 同一码值需在相邻扫描线再次出现才复核：斜线穿过其他图形产生的随机候选通常只出现一次，
        // 这样可以省去大量逐线复核开销，同时不影响真实一维码的召回与结果。
        QC1DScanPendingEntry *pending = NULL;
        if (state) {
            pending = QC1DScanPendingFind(state, &candidate);
            if (pending) {
                if (pending->verified) {
                    continue;
                }
            } else {
                QC1DScanPendingAdd(state, &candidate);
                continue;
            }
        }
        if (!QC1DScanVerifyCandidate(&candidate, gray, width, height, bytesPerRow,
                                     originX, originY, dx, dy, spanStart, spanEnd)) {
            if (state && pending) {
                QC1DScanRejectCacheAdd(&state->rejects, &candidate);
                pending->verified = 1;
            }
            continue;
        }
        if (state && pending) {
            pending->verified = 1;
        }
        QC1DScanAppendCandidate(out, &candidate, maxResults);
        if (out->count >= maxResults) {
            return true;
        }
    }
    return false;
}

/// 对已提取的条空序列做正向与反向解码。
/// @param widths 条空宽度。
/// @param starts 各段起始样本索引。
/// @param isBlack 黑白标志。
/// @param runCount 段数。
/// @param lineLength 扫描线样本数。
/// @param originX 扫描线起点画面 x。
/// @param originY 扫描线起点画面 y。
/// @param dx 扫描方向 x。
/// @param dy 扫描方向 y。
/// @param mask 码制掩码。
/// @param maxResults 最大结果数。
/// @param out 结果集合。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param gray 灰度缓冲。
/// @param bytesPerRow 行跨度。
/// @param state 候选确认状态。
/// @return 已达到 maxResults 返回 true。
static inline bool QC1DScanDecodeExtractedRuns(const int *widths, const int *starts,
                                               const uint8_t *isBlack, int runCount,
                                               int lineLength, double originX, double originY,
                                               double dx, double dy, unsigned int mask,
                                               int maxResults, QC1DScanResults *out,
                                               int width, int height, const uint8_t *gray,
                                               int bytesPerRow, QC1DScanCandidateState *state) {
    if (runCount < 19) {
        return false;
    }
    if (QC1DScanDecodeRuns(widths, starts, isBlack, runCount, mask, maxResults, out,
                           originX, originY, dx, dy, width, height, gray, bytesPerRow,
                           state)) {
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
                              revOriginX, revOriginY, -dx, -dy, width, height, gray, bytesPerRow,
                              state);
}

/// 从亚像素条空序列中解码 Code128 候选并走统一的候选确认/复核流程。
/// @param widths16 1/16 像素定点宽度。
/// @param widths 整像素宽度。
/// @param starts 各段起始样本索引。
/// @param isBlack 黑白标志。
/// @param runCount 段数。
/// @param originX 扫描线起点画面 x。
/// @param originY 扫描线起点画面 y。
/// @param dx 扫描方向 x。
/// @param dy 扫描方向 y。
/// @param maxResults 最大结果数。
/// @param out 结果集合。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param gray 灰度缓冲。
/// @param bytesPerRow 行跨度。
/// @param state 候选确认状态。
/// @return 已达到 maxResults 返回 true。
static inline bool QC1DScanDecodeSubpixelRuns(const int *widths16, const int *widths,
                                              const int *starts, const uint8_t *isBlack,
                                              int runCount, double originX, double originY,
                                              double dx, double dy, int maxResults,
                                              QC1DScanResults *out, int width, int height,
                                              const uint8_t *gray, int bytesPerRow,
                                              const uint8_t *sourceLine, int sourceLength,
                                              QC1DScanCandidateState *state) {
    char text[QC1D_SCAN_MAX_TEXT];
    QC1DScanResult best;
    bool haveBest = false;
    double bestScore = 1e9;
    int bestIndex = -1;
    for (int index = 0; index < runCount; index++) {
        if (!isBlack[index] ||
            !QC1DScanHasStrongQuietZone(widths, isBlack, runCount, index)) {
            continue;
        }
        if (runCount - index < 19) {
            break;
        }
        text[0] = '\0';
        double score = 1e9;
        int candSymbolCount = 0;
        if (!QC1DDecodeCode128RunsLenientPixelFull(widths16 + index, runCount - index,
                                                   sourceLine, sourceLength,
                                                   (double)starts[index],
                                                   text, (int)sizeof(text), &score,
                                                   NULL, &candSymbolCount)) {
            continue;
        }
        if (strlen(text) < 6 || !QC1DScanTextIsPlausible(text, QC1D_SCAN_TYPE_CODE128) ||
            !QC1DScanFallbackTextReliable(text)) {
            continue;
        }
        if (score > 75.0 || score >= bestScore || candSymbolCount < 3) {
            continue;
        }
        // 与兜底一致：校验结束符右侧静区并按候选自身条空估算模块宽度，
        // 过滤标签文字行/斜线穿过图形产生的伪 Code128。
        double modulePx = 1.0;
        int spanRuns = candSymbolCount * 6 + 7;
        if (index + spanRuns <= runCount) {
            int sumWidth16 = 0;
            for (int ri = 0; ri < spanRuns; ri++) {
                sumWidth16 += widths16[index + ri];
            }
            modulePx = ((double)sumWidth16 / 16.0) /
                       (11.0 * (double)candSymbolCount + 13.0);
            if (modulePx < 0.45 || modulePx > 3.0) {
                continue;
            }
        }
        if (!QC1DScanHasRightQuietZone(widths, isBlack, runCount, index,
                                       candSymbolCount, modulePx)) {
            continue;
        }
        if (score >= bestScore) {
            continue;
        }
        QC1DScanResult candidate;
        memset(&candidate, 0, sizeof(candidate));
        candidate.type = QC1D_SCAN_TYPE_CODE128;
        strncpy(candidate.text, text, sizeof(candidate.text) - 1);
        candidate.text[sizeof(candidate.text) - 1] = '\0';
        QC1DScanComputeGeometry(widths, starts, isBlack, runCount, index,
                                originX, originY, dx, dy, width, height, gray, bytesPerRow,
                                &candidate);
        best = candidate;
        bestScore = score;
        bestIndex = index;
        haveBest = true;
    }
    if (!haveBest || bestIndex < 0) {
        return false;
    }
    if (state && QC1DScanRejectCacheContains(&state->rejects, &best)) {
        return false;
    }
    QC1DScanPendingEntry *pending = NULL;
    if (state) {
        pending = QC1DScanPendingFind(state, &best);
        if (pending) {
            if (pending->verified) {
                return false;
            }
        } else {
            QC1DScanPendingAdd(state, &best);
            return false;
        }
    }
    // 亚像素候选已在相邻扫描线上重复出现同一码值，并经过校验位与字符合理性检查；
    // 其来源行本身是模糊/低对比度图像，再做平行线像素采样容易因阈值偏移误拒，故直接采纳。
    if (state && pending) {
        pending->verified = 1;
    }
    QC1DScanAppendCandidate(out, &best, maxResults);
    return out->count >= maxResults;
}

/// 快速判断扫描线是否存在足够对比度，跳过纯白/纯黑等无信息行。
/// @param line 扫描线灰度样本。
/// @param length 样本数量。
/// @return 存在可用对比度返回 true。
static inline bool QC1DScanLineHasContrast(const uint8_t *line, int length) {
    if (!line || length < 16) {
        return false;
    }
    int minValue = 255;
    int maxValue = 0;
    for (int i = 0; i < length; i++) {
        int v = line[i];
        if (v < minValue) minValue = v;
        if (v > maxValue) maxValue = v;
    }
    return maxValue - minValue >= 50;
}

/// 使用指定阈值对单条扫描线做亚像素 Code128 正向与反向解码。
/// @param line 扫描线灰度样本。
/// @param lineLength 样本数量。
/// @param threshold 二值化阈值。
/// @param originX 扫描线起点画面 x。
/// @param originY 扫描线起点画面 y。
/// @param dx 扫描方向 x。
/// @param dy 扫描方向 y。
/// @param maxResults 最大结果数。
/// @param out 结果集合。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param gray 灰度缓冲。
/// @param bytesPerRow 行跨度。
/// @param state 候选确认状态。
/// @return 已达到 maxResults 返回 true。
static inline bool QC1DScanDecodeSubpixelLineWithThreshold(const uint8_t *line, int lineLength,
                                                           int threshold, double originX,
                                                           double originY, double dx, double dy,
                                                           int maxResults, QC1DScanResults *out,
                                                           int width, int height,
                                                           const uint8_t *gray, int bytesPerRow,
                                                           QC1DScanCandidateState *state) {
    int widths16[QC1D_SCAN_MAX_RUNS];
    int widths[QC1D_SCAN_MAX_RUNS];
    int starts[QC1D_SCAN_MAX_RUNS];
    uint8_t isBlack[QC1D_SCAN_MAX_RUNS];
    int runCount = QC1DScanExtractSubpixelRunsThreshold(line, lineLength, threshold, widths16,
                                                        widths, starts, isBlack,
                                                        QC1D_SCAN_MAX_RUNS);
    if (runCount < 19) {
        return false;
    }
    // 反向扫描由常规多角度扫描覆盖，这里仅做正向，避免反向误匹配产生伪候选。
    return QC1DScanDecodeSubpixelRuns(widths16, widths, starts, isBlack, runCount,
                                      originX, originY, dx, dy, maxResults, out,
                                      width, height, gray, bytesPerRow, line, lineLength,
                                      state);
}

static inline bool QC1DScanDecodeSubpixelLine(const uint8_t *line, int lineLength,
                                              double originX, double originY,
                                              double dx, double dy, int maxResults,
                                              QC1DScanResults *out, int width, int height,
                                              const uint8_t *gray, int bytesPerRow,
                                              QC1DScanCandidateState *state) {
    int widths16[QC1D_SCAN_MAX_RUNS];
    int widths[QC1D_SCAN_MAX_RUNS];
    int starts[QC1D_SCAN_MAX_RUNS];
    uint8_t isBlack[QC1D_SCAN_MAX_RUNS];
    int runCount = QC1DScanExtractSubpixelRuns(line, lineLength, widths16, widths, starts,
                                               isBlack, QC1D_SCAN_MAX_RUNS);
    if (runCount < 19) {
        return false;
    }
    if (QC1DScanDecodeSubpixelRuns(widths16, widths, starts, isBlack, runCount,
                                   originX, originY, dx, dy, maxResults, out,
                                   width, height, gray, bytesPerRow, NULL, 0, state)) {
        return true;
    }
    int revWidths16[QC1D_SCAN_MAX_RUNS];
    int revWidths[QC1D_SCAN_MAX_RUNS];
    int revStarts[QC1D_SCAN_MAX_RUNS];
    uint8_t revIsBlack[QC1D_SCAN_MAX_RUNS];
    for (int i = 0; i < runCount; i++) {
        int j = runCount - 1 - i;
        revWidths16[i] = widths16[j];
        revWidths[i] = widths[j];
        revStarts[i] = lineLength - starts[j] - widths[j];
        if (revStarts[i] < 0) {
            revStarts[i] = 0;
        }
        revIsBlack[i] = isBlack[j];
    }
    double revOriginX = originX + dx * (double)(lineLength - 1);
    double revOriginY = originY + dy * (double)(lineLength - 1);
    return QC1DScanDecodeSubpixelRuns(revWidths16, revWidths, revStarts, revIsBlack,
                                      runCount, revOriginX, revOriginY, -dx, -dy,
                                      maxResults, out, width, height, gray, bytesPerRow,
                                      NULL, 0, state);
}

/// 常规扫描失败后的 Code128 亚像素兜底：仅在已有链路完全未命中时执行，
/// 不改变正常扫码命中路径的耗时。优先水平扫描，再扫垂直方向。
/// @param gray 灰度缓冲。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param bytesPerRow 行跨度。
/// @param maxResults 最大结果数。
/// @param timeBudgetMs 总时间预算（毫秒）；<=0 不限制。
/// @param startTime 总扫描开始时间。
/// @param out 结果集合。
/// @return 找到结果返回 true。
static inline bool QC1DScanCode128SubpixelFallback(const uint8_t *gray, int width, int height,
                                                   int bytesPerRow, int maxResults,
                                                   double timeBudgetMs, double startTime,
                                                   QC1DScanResults *out) {
    int maxDimension = width > height ? width : height;
    uint8_t *line = (uint8_t *)malloc((size_t)maxDimension);
    if (!line) {
        return false;
    }
    QC1DScanCandidateState state;
    memset(&state, 0, sizeof(state));
    // 历史版本的行采样步长 step（maxDimension/420，钳位 2..4）已无任何读取点，
    // 属残留死代码，已删除；当前采样密度由下方条码带定位逻辑自行决定。
    bool finished = false;
    // 细模块 Code128 先按行密度定位条码带：条码行的水平边缘密度远高于普通文本行。
    // 在条码带内取多条采样线共同评分候选码字，避免单行模糊噪声选中校验碰撞的错误码。
    if (width >= 32 && height >= 8) {
        int densityWidth = width < 160 ? width : 160;
        int *density = (int *)calloc((size_t)height, sizeof(int));
        int *prefix = (int *)malloc((size_t)(width + 1) * sizeof(int));
        if (density && prefix) {
            for (int y = 0; y < height; y++) {
                const uint8_t *row = gray + (size_t)y * (size_t)bytesPerRow;
                prefix[0] = 0;
                for (int x = 0; x + 1 < width; x++) {
                    int diff = (int)row[x + 1] - (int)row[x];
                    if (diff < 0) diff = -diff;
                    prefix[x + 1] = prefix[x] + (diff > 40 ? 1 : 0);
                }
                prefix[width] = prefix[width - 1];
                int maxCount = 0;
                int span = densityWidth - 1;
                if (span < 1) span = 1;
                for (int x = 0; x + span <= width - 1; x++) {
                    int c = prefix[x + span] - prefix[x];
                    if (c > maxCount) maxCount = c;
                }
                density[y] = maxCount;
            }
            int maxBands = 4;
            int bands[4][2];
            int bandCount = 0;
            int y = 0;
            while (y < height && bandCount < maxBands) {
                if (density[y] < 70) {
                    y++;
                    continue;
                }
                int y0 = y;
                int last = y;
                while (y + 1 < height && (density[y + 1] >= 70 || y + 1 - last <= 2)) {
                    if (density[y + 1] >= 70) {
                        last = y + 1;
                    }
                    y++;
                }
                int y1 = last;
                y = last + 1;
                if (y1 - y0 + 1 >= 12) {
                    bands[bandCount][0] = y0;
                    bands[bandCount][1] = y1;
                    bandCount++;
                }
            }
            static const double sampleFractions[5] = {0.25, 0.375, 0.5, 0.625, 0.75};
            for (int b = 0; b < bandCount && !finished && out->count < maxResults; b++) {
                int y0 = bands[b][0];
                int y1 = bands[b][1];
                int bandHeight = y1 - y0 + 1;
                // 用条码带内各列的水平边缘出现次数定位条码左右边界：
                // 条码竖条贯穿整条带，列边缘频次高；聚类取跨度最大的连续列簇，
                // 不依赖整行 Otsu 阈值，因此背景留白和邻近文字不会改变几何估计。
                double bandStartX = 0.0;
                double bandEndX = 0.0;
                {
                    int *colEdges = (int *)calloc((size_t)width, sizeof(int));
                    if (colEdges) {
                        for (int yy = y0; yy <= y1; yy++) {
                            const uint8_t *row = gray + (size_t)yy * (size_t)bytesPerRow;
                            for (int x = 0; x + 1 < width; x++) {
                                int diff = (int)row[x + 1] - (int)row[x];
                                if (diff < 0) diff = -diff;
                                if (diff > 30) { colEdges[x]++; }
                            }
                        }
                        int minCount = bandHeight / 4;
                        if (minCount < 1) minCount = 1;
                        int groupFirst = -1;
                        int groupLast = -1;
                        int bestFirst = -1;
                        int bestLast = -1;
                        int bestSpan = 0;
                        for (int x = 0; x < width; x++) {
                            if (colEdges[x] >= minCount) {
                                if (groupFirst < 0) {
                                    groupFirst = x;
                                    groupLast = x;
                                } else if (x - groupLast <= 12) {
                                    groupLast = x;
                                } else {
                                    int span = groupLast - groupFirst + 1;
                                    if (span > bestSpan) {
                                        bestSpan = span;
                                        bestFirst = groupFirst;
                                        bestLast = groupLast;
                                    }
                                    groupFirst = x;
                                    groupLast = x;
                                }
                            }
                        }
                        if (groupFirst >= 0) {
                            int span = groupLast - groupFirst + 1;
                            if (span > bestSpan) {
                                bestSpan = span;
                                bestFirst = groupFirst;
                                bestLast = groupLast;
                            }
                        }
                        if (bestFirst >= 0 && bestSpan >= 19) {
                            bandStartX = (double)bestFirst;
                            bandEndX = (double)bestLast + 1.0;
                        }
                        free(colEdges);
                    }
                }
                int localLo = 0;
                int localHi = width;
                if (bandEndX > bandStartX + 16.0) {
                    localLo = (int)floor(bandStartX) - 16;
                    localHi = (int)ceil(bandEndX) + 16;
                    if (localLo < 0) localLo = 0;
                    if (localHi > width) localHi = width;
                }
                const uint8_t *sampleLines[5];
                int sampleCount = 0;
                for (int si = 0; si < 5; si++) {
                    int sy = y0 + (int)lrint(sampleFractions[si] * (double)(bandHeight - 1));
                    if (sy < 0) sy = 0;
                    if (sy >= height) sy = height - 1;
                    sampleLines[sampleCount++] = gray + (size_t)sy * (size_t)bytesPerRow;
                }
                bool haveBest = false;
                double bestScore = 1e9;
                QC1DScanResult bestResult;
                memset(&bestResult, 0, sizeof(bestResult));
                for (int si = 0; si < sampleCount && !finished; si++) {
                    if (timeBudgetMs > 0.0 && QC1DScanNowMs() - startTime > timeBudgetMs) {
                        finished = true;
                        break;
                    }
                    const uint8_t *sample = sampleLines[si];
                    int sy = (int)((sample - gray) / bytesPerRow);
                    memcpy(line, sample, (size_t)width);
                    if (!QC1DScanLineHasContrast(line, width)) {
                        continue;
                    }
                    int baseThreshold = QC1DScanOtsuThresholdRange(line, width,
                                                                   localLo, localHi);
                    if (baseThreshold < 0) {
                        continue;
                    }
                    static const int rawFactors[3] = {55, 70, 100};
                    for (int f = 0; f < 3 && !finished; f++) {
                        int thr = baseThreshold * rawFactors[f] / 100;
                        int trigWidths16[QC1D_SCAN_MAX_RUNS];
                        int trigWidths[QC1D_SCAN_MAX_RUNS];
                        int trigStarts[QC1D_SCAN_MAX_RUNS];
                        uint8_t trigIsBlack[QC1D_SCAN_MAX_RUNS];
                        int runCount = QC1DScanExtractSubpixelRunsThreshold(line, width, thr,
                                                                           trigWidths16,
                                                                           trigWidths,
                                                                           trigStarts,
                                                                           trigIsBlack,
                                                                           QC1D_SCAN_MAX_RUNS);
                        if (runCount < 19) {
                            continue;
                        }
                        for (int index = 0; index < runCount; index++) {
                            if (!trigIsBlack[index] ||
                                !QC1DScanHasQuietZoneMultiple(trigWidths, trigIsBlack,
                                                              runCount, index, 8)) {
                                continue;
                            }
                            if (runCount - index < 19) {
                                break;
                            }
                            char text[QC1D_SCAN_MAX_TEXT];
                            double score = 1e9;
                            int candSymbols[64];
                            int candSymbolCount = 0;
                            double candStartX = (double)trigStarts[index];
                            if (!QC1DDecodeCode128RunsLenientPixelLinesFull(
                                    trigWidths16 + index, runCount - index, sampleLines,
                                    sampleCount, width, candStartX, bandEndX, text,
                                    (int)sizeof(text), &score, candSymbols,
                                    &candSymbolCount)) {
                                continue;
                            }
                            if (strlen(text) < 6 ||
                                !QC1DScanTextIsPlausible(text, QC1D_SCAN_TYPE_CODE128) ||
                                !QC1DScanFallbackTextReliable(text)) {
                                continue;
                            }
                            double modulePx = 1.0;
                            if (bandEndX > bandStartX + 8.0 && candSymbolCount >= 3) {
                                modulePx = (bandEndX - bandStartX) /
                                           (11.0 * (double)candSymbolCount + 13.0);
                                if (modulePx < 0.45 || modulePx > 3.0) {
                                    continue;
                                }
                            }
                            if (!QC1DScanHasRightQuietZone(trigWidths, trigIsBlack, runCount,
                                                           index, candSymbolCount, modulePx)) {
                                continue;
                            }
                            if (score > 75.0) {
                                continue;
                            }
                            if (score < bestScore) {
                                bestScore = score;
                                memset(&bestResult, 0, sizeof(bestResult));
                                bestResult.type = QC1D_SCAN_TYPE_CODE128;
                                strncpy(bestResult.text, text, sizeof(bestResult.text) - 1);
                                bestResult.text[sizeof(bestResult.text) - 1] = '\0';
                                QC1DScanComputeGeometry(trigWidths, trigStarts, trigIsBlack,
                                                        runCount, index, 0.0, (double)sy,
                                                        1.0, 0.0, width, height, gray,
                                                        bytesPerRow, &bestResult);
                                haveBest = true;
                            }
                        }
                    }
                }
                if (!finished) {
                    // 极密模块（约 1 像素/模块）在原始灰线上会丢失大量条空跳变；
                    // 对采样线做 [-1, 3, -1] 锐化后再做同样的亚像素匹配。
                    // 极密模块（约 1 像素/模块）在原始灰线上会丢失大量条空跳变；
                    // 对条码带偏上方的几条扫描线做 [-1, 3, -1] 锐化后再做同样的亚像素匹配。
                    static const double sharpFractions[4] = {0.08, 0.12, 0.16, 0.20};
                    const int sharpCount = 5;
                    uint8_t *sharpBuf = (uint8_t *)malloc((size_t)sharpCount * (size_t)width);
                    if (sharpBuf) {
                        const uint8_t *sharpLines[5];
                        int sharpRow[5];
                        int actualSharpCount = 0;
                        for (int si = 0; si < sharpCount; si++) {
                            int sy = y0 + (int)lrint(sharpFractions[si] *
                                                    (double)(bandHeight - 1));
                            if (sy < y0) sy = y0;
                            if (sy > y1) sy = y1;
                            bool duplicate = false;
                            for (int prev = 0; prev < actualSharpCount; prev++) {
                                if (sharpRow[prev] == sy) {
                                    duplicate = true;
                                    break;
                                }
                            }
                            if (duplicate) {
                                continue;
                            }
                            uint8_t *dst = sharpBuf + (size_t)actualSharpCount * (size_t)width;
                            const uint8_t *src = gray + (size_t)sy * (size_t)bytesPerRow;
                            for (int x = 0; x < width; x++) {
                                int l = x > 0 ? src[x - 1] : src[x];
                                int c = src[x];
                                int r = x + 1 < width ? src[x + 1] : src[x];
                                int v = 3 * c - l - r;
                                if (v < 0) v = 0;
                                if (v > 255) v = 255;
                                dst[x] = (uint8_t)v;
                            }
                            sharpLines[actualSharpCount] = dst;
                            sharpRow[actualSharpCount] = sy;
                            actualSharpCount++;
                        }
                        // 条码带纵向多行均值线：条空竖直贯穿条码带，均值可压低噪声与压缩伪影，
                        // 在低分辨率相机帧上恢复被单行噪声破坏的条空宽度。
                        if (actualSharpCount < sharpCount && bandHeight > 1) {
                            uint8_t *dst = sharpBuf + (size_t)actualSharpCount * (size_t)width;
                            uint8_t *meanBuf = (uint8_t *)malloc((size_t)width);
                            if (meanBuf) {
                                for (int x = 0; x < width; x++) {
                                    int sum = 0;
                                    for (int yy = y0; yy <= y1; yy++) {
                                        sum += gray[(size_t)yy * (size_t)bytesPerRow + (size_t)x];
                                    }
                                    meanBuf[x] = (uint8_t)(sum / bandHeight);
                                }
                                for (int x = 0; x < width; x++) {
                                    int l = x > 0 ? meanBuf[x - 1] : meanBuf[x];
                                    int c = meanBuf[x];
                                    int r = x + 1 < width ? meanBuf[x + 1] : meanBuf[x];
                                    int v = 3 * c - l - r;
                                    if (v < 0) v = 0;
                                    if (v > 255) v = 255;
                                    dst[x] = (uint8_t)v;
                                }
                                free(meanBuf);
                                sharpLines[actualSharpCount] = dst;
                                sharpRow[actualSharpCount] = (y0 + y1) / 2;
                                actualSharpCount++;
                            }
                        }
                        bool sharpBest = false;
                        double sharpScore = 1e9;
                        QC1DScanResult sharpResult;
                        memset(&sharpResult, 0, sizeof(sharpResult));
                        const uint8_t *sharpEval[5];
                        int sharpEvalCount = 0;
                        for (int si = 0; si < actualSharpCount; si++) {
                            sharpEval[sharpEvalCount++] = sharpLines[si];
                        }
                        if (sharpEvalCount == 0) {
                            free(sharpBuf);
                            sharpBuf = NULL;
                        }
                        for (int si = 0; si < sharpEvalCount && !finished; si++) {
                            if (timeBudgetMs > 0.0 &&
                                QC1DScanNowMs() - startTime > timeBudgetMs) {
                                finished = true;
                                break;
                            }
                            memcpy(line, sharpEval[si], (size_t)width);
                            if (!QC1DScanLineHasContrast(line, width)) {
                                continue;
                            }
                            int baseThreshold = QC1DScanOtsuThresholdRange(line, width,
                                                                           localLo, localHi);
                            if (baseThreshold < 0) {
                                continue;
                            }
                            static const int sharpFactors[4] = {65, 75, 85, 95};
                            for (int f = 0; f < 4 && !finished; f++) {
                                int thr = baseThreshold * sharpFactors[f] / 100;
                                int trigWidths16[QC1D_SCAN_MAX_RUNS];
                                int trigWidths[QC1D_SCAN_MAX_RUNS];
                                int trigStarts[QC1D_SCAN_MAX_RUNS];
                                uint8_t trigIsBlack[QC1D_SCAN_MAX_RUNS];
                                int runCount = QC1DScanExtractSubpixelRunsThreshold(
                                    line, width, thr, trigWidths16, trigWidths,
                                    trigStarts, trigIsBlack, QC1D_SCAN_MAX_RUNS);
                                if (runCount < 19) {
                                    continue;
                                }
                                for (int index = 0; index < runCount; index++) {
                                    if (!trigIsBlack[index] ||
                                        !QC1DScanHasQuietZoneMultiple(
                                            trigWidths, trigIsBlack, runCount, index, 8)) {
                                        continue;
                                    }
                                    if (runCount - index < 19) {
                                        break;
                                    }
                                    char text[QC1D_SCAN_MAX_TEXT];
                                    double score = 1e9;
                                    int candSymbols[64];
                                    int candSymbolCount = 0;
                                    if (!QC1DDecodeCode128RunsLenientPixelLinesFull(
                                            trigWidths16 + index, runCount - index,
                                            sharpEval, sharpEvalCount, width,
                                            (double)trigStarts[index], bandEndX, text,
                                            (int)sizeof(text), &score, candSymbols,
                                            &candSymbolCount)) {
                                        continue;
                                    }
                                    if (strlen(text) < 6 ||
                                        !QC1DScanTextIsPlausible(text,
                                                                 QC1D_SCAN_TYPE_CODE128) ||
                                        !QC1DScanFallbackTextReliable(text)) {
                                        continue;
                                    }
                                    double modulePx = 1.0;
                                    if (bandEndX > bandStartX + 8.0 &&
                                        candSymbolCount >= 3) {
                                        modulePx = (bandEndX - bandStartX) /
                                                   (11.0 * (double)candSymbolCount + 13.0);
                                        if (modulePx < 0.45 || modulePx > 3.0) {
                                            continue;
                                        }
                                    }
                                    if (!QC1DScanHasRightQuietZone(trigWidths, trigIsBlack,
                                                                   runCount, index,
                                                                   candSymbolCount, modulePx)) {
                                        continue;
                                    }
                                    if (score < sharpScore) {
                                        sharpScore = score;
                                        memset(&sharpResult, 0, sizeof(sharpResult));
                                        sharpResult.type = QC1D_SCAN_TYPE_CODE128;
                                        strncpy(sharpResult.text, text,
                                                sizeof(sharpResult.text) - 1);
                                        sharpResult.text[sizeof(sharpResult.text) - 1] = '\0';
                                        int sy = y0 + (int)lrint(
                                            sampleFractions[si] * (double)(bandHeight - 1));
                                        QC1DScanComputeGeometry(
                                            trigWidths, trigStarts, trigIsBlack, runCount,
                                            index, 0.0, (double)sy, 1.0, 0.0, width, height,
                                            gray, bytesPerRow, &sharpResult);
                                        sharpBest = true;
                                    }
                                }
                            }
                        }
                        if (sharpBest && sharpScore <= 72.0 &&
                            (!haveBest || sharpScore <= bestScore + 12.0)) {
                            bestResult = sharpResult;
                            haveBest = true;
                            // 不再回写 bestScore：本块为 band 作用域内的最后一段逻辑，
                            // bestScore 的最后一个读取点就是上面的准入比较；
                            // 历史版本此处回写供后续筛选使用，筛选简化后成为死存储。
                        }
                        free(sharpBuf);
                    }
                }
                if (haveBest) {
                    QC1DScanAppendCandidate(out, &bestResult, maxResults);
                }
            }
        }
        free(density);
        free(prefix);
    }
    free(line);
    return out->count > 0;
}

/// 对扫描线做局部均值与标准差对比度归一化，抑制强光照梯度并保留条空边缘。
/// @param line 原始扫描线。
/// @param length 样本数。
/// @param scratch 输出缓冲，长度至少为 length。
/// @return 局部归一化成功返回 true。
static inline bool QC1DScanNormalizeLine(const uint8_t *line, int length, uint8_t *scratch) {
    if (!line || !scratch || length < 16) {
        return false;
    }
    int half = length / 48;
    if (half < 16) half = 16;
    if (half > 64) half = 64;
    // 用局部均值与标准差做亮度压平：均匀背景直接输出白色，条空区按局部对比度拉伸，
    // 同时避免把背景压成灰色后引入阈值噪声。
    long sum = 0;
    double sumsq = 0.0;
    int count = 0;
    for (int i = 0; i <= half && i < length; i++) {
        int v = line[i];
        sum += v;
        sumsq += (double)v * (double)v;
        count++;
    }
    for (int i = 0; i < length; i++) {
        int mean = count > 0 ? (int)(sum / count) : 128;
        double variance = count > 0 ? sumsq / (double)count - (double)mean * (double)mean : 0.0;
        double stddev = variance > 0.0 ? sqrt(variance) : 0.0;
        if (stddev < 8.0) {
            scratch[i] = 255;
        } else {
            double scale = 110.0 / (stddev + 1.0);
            if (scale < 1.0) scale = 1.0;
            if (scale > 6.0) scale = 6.0;
            int v = (int)lrint(128.0 + ((double)line[i] - (double)mean) * scale);
            if (v < 0) v = 0;
            if (v > 255) v = 255;
            scratch[i] = (uint8_t)v;
        }
        int add = i + half + 1;
        if (add < length) {
            int v = line[add];
            sum += v;
            sumsq += (double)v * (double)v;
            count++;
        }
        int remove = i - half;
        if (remove >= 0) {
            int v = line[remove];
            sum -= v;
            sumsq -= (double)v * (double)v;
            count--;
        }
    }
    return true;
}

/// 对单条扫描线做正向与反向解码。
/// @param line 采样后的灰度扫描线。
/// @param lineLength 扫描线样本数。
/// @param scratch 局部归一化备用缓冲，长度至少为 lineLength。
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
/// @param state 候选确认状态。
/// @return 已达到 maxResults 返回 true。
static inline bool QC1DScanDecodeLine(const uint8_t *line, int lineLength, uint8_t *scratch,
                                      double originX, double originY, double dx, double dy,
                                      unsigned int mask, int maxResults, QC1DScanResults *out,
                                      int width, int height, const uint8_t *gray,
                                      int bytesPerRow, QC1DScanCandidateState *state) {
    int widths[QC1D_SCAN_MAX_RUNS];
    int starts[QC1D_SCAN_MAX_RUNS];
    uint8_t isBlack[QC1D_SCAN_MAX_RUNS];
    int runCount = QC1DScanExtractRuns(line, lineLength, widths, starts, isBlack,
                                       QC1D_SCAN_MAX_RUNS);
    if (QC1DScanDecodeExtractedRuns(widths, starts, isBlack, runCount, lineLength,
                                    originX, originY, dx, dy, mask, maxResults, out,
                                    width, height, gray, bytesPerRow, state)) {
        return true;
    }
    // 正常 Otsu 阈值失败后再走局部均值归一化兜底：强阴影/渐变场景同一行左右对比度差异大，
    // 全局阈值会把暗侧条空吞掉；兜底只在失败路径执行，不影响正常扫码耗时。
    if (!scratch || !QC1DScanNormalizeLine(line, lineLength, scratch)) {
        return false;
    }
    runCount = QC1DScanExtractRuns(scratch, lineLength, widths, starts, isBlack,
                                   QC1D_SCAN_MAX_RUNS);
    return QC1DScanDecodeExtractedRuns(widths, starts, isBlack, runCount, lineLength,
                                       originX, originY, dx, dy, mask, maxResults, out,
                                       width, height, gray, bytesPerRow, state);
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
    uint8_t *scratch = (uint8_t *)malloc((size_t)lineLength);
    if (!line || !scratch) {
        free(line);
        free(scratch);
        return 0;
    }
    int minDimension = width < height ? width : height;
    int lineStep = minDimension / 80;
    if (lineStep < 3) lineStep = 3;
    if (lineStep > 8) lineStep = 8;

    double cx = (double)width * 0.5;
    double cy = (double)height * 0.5;
    bool finished = false;
    // 实时帧先尝试 Code128 稠密条码兜底：只在存在高密度条码带时才会进入
    // 亚像素/锐化计算，普通码值仍走下方常规多角度扫描；单结果实时扫描命中后立即返回。
    double mainBudgetMs = timeBudgetMs;
    if ((mask & 4u) != 0) {
        QC1DScanCode128SubpixelFallback(gray, width, height, bytesPerRow, maxResults,
                                        timeBudgetMs, startTime, out);
        if (out->count == 0 && width > 0 && height > 0) {
            uint8_t *rotated = (uint8_t *)malloc((size_t)width * (size_t)height);
            if (rotated) {
                for (int dir = 0; dir < 2 && out->count == 0; dir++) {
                    if (timeBudgetMs > 0.0 &&
                        QC1DScanNowMs() - startTime > timeBudgetMs) {
                        break;
                    }
                    int rw = height;
                    int rh = width;
                    for (int y = 0; y < height; y++) {
                        const uint8_t *src = gray + (size_t)y * (size_t)bytesPerRow;
                        for (int x = 0; x < width; x++) {
                            int rx = dir == 0 ? (height - 1 - y) : y;
                            int ry = dir == 0 ? x : (width - 1 - x);
                            rotated[(size_t)ry * (size_t)rw + (size_t)rx] = src[x];
                        }
                    }
                    QC1DScanCode128SubpixelFallback(rotated, rw, rh, rw, maxResults,
                                                    timeBudgetMs, startTime, out);
                }
                free(rotated);
            }
        }
        if (out->count > 0 && maxResults <= 1) {
            free(line);
            free(scratch);
            return out->count;
        }
    }
    QC1DScanCandidateState state;
    memset(&state, 0, sizeof(state));
    // 优先水平（0°）与垂直（90°），先 10° 粗扫再 5° 细扫；反向解码覆盖 180° 旋转，
    // 因此只需覆盖 0..90° 的线方向，总角度数与旧版 18 档基本持平且细斜角命中率更高。
    static const int angleOrder[19] = {
        0, 90, 10, 20, 30, 40, 50, 60, 70, 80, 5, 15, 25, 35, 45, 55, 65, 75, 85,
    };
    for (int angleIndex = 0; angleIndex < 19 && !finished; angleIndex++) {
        double angle = (double)angleOrder[angleIndex] * M_PI / 180.0;
        double dx = cos(angle);
        double dy = sin(angle);
        double nx = -dy;
        double ny = dx;
        for (double offset = -halfDiagonal; offset <= halfDiagonal; offset += lineStep) {
            if (timeBudgetMs > 0.0 && QC1DScanNowMs() - startTime > mainBudgetMs) {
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
            if (QC1DScanDecodeLine(line, lineLength, scratch, originX, originY, dx, dy,
                                   mask, maxResults, out, width, height, gray, bytesPerRow,
                                   &state)) {
                finished = true;
                break;
            }
        }
    }
    free(line);
    free(scratch);
    return out->count;
}

#endif /* QC1DSCAN_H */