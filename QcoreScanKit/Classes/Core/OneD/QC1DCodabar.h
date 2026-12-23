//
//  QC1DCodabar.h
//  QcoreScanKit
//
//  Codabar 一维码条空宽度解码（header-only 纯 C 实现）
//  支持 A/B/C/D 起止符与标准数据字符，输入从起始符 bar 开始。
//

#ifndef QC1DCODABAR_H
#define QC1DCODABAR_H

#include <stdbool.h>
#include <stddef.h>

/// Codabar 最大输出数据字符数（不含起止符）。
#define QC1D_CODABAR_MAX_TEXT 127

/// Codabar 字符集合，索引与 QC1DCodabarEncodings 一致；A-D 为起止符。
static const char QC1DCodabarAlphabet[] = "0123456789-$:/.+ABCD";

/// Codabar 20 个字符的 7 元素宽窄掩码；bit=1 表示 wide，顺序为 bar,space,bar,space,bar,space,bar。
static const int QC1DCodabarEncodings[20] = {
    0x03, 0x06, 0x09, 0x60, 0x12, 0x42, 0x21, 0x24, 0x30, 0x48,
    0x0C, 0x18, 0x45, 0x51, 0x54, 0x15, 0x1A, 0x29, 0x0B, 0x0E,
};

/// 用指定宽窄比匹配 7 段条空宽度与 Codabar 字符模板。
/// @param runs 7 段实测宽度。
/// @param encoding 7 元素宽窄掩码。
/// @param wideRatio 理想宽/窄比。
/// @param outNarrow 可为 NULL；输出估计窄元素像素宽度。
/// @return 返回平均归一化误差。
static inline double QC1DCodabarMatchError(const int *runs, int encoding, double wideRatio,
                                           double *outNarrow) {
    double total = 0.0;
    int wideCount = 0;
    for (int i = 0; i < 7; i++) {
        if (runs[i] <= 0) {
            return 1e9;
        }
        total += (double)runs[i];
        if (((encoding >> (6 - i)) & 1) != 0) {
            wideCount++;
        }
    }
    if (total <= 0.0 || wideCount <= 0) {
        return 1e9;
    }
    double narrow = total / ((double)(7 - wideCount) + (double)wideCount * wideRatio);
    if (narrow <= 0.0) {
        return 1e9;
    }
    double error = 0.0;
    for (int i = 0; i < 7; i++) {
        bool wide = ((encoding >> (6 - i)) & 1) != 0;
        double expected = wide ? wideRatio : 1.0;
        double diff = (double)runs[i] / narrow - expected;
        error += diff < 0.0 ? -diff : diff;
    }
    if (outNarrow) {
        *outNarrow = narrow;
    }
    return error / 7.0;
}

/// 匹配单个 Codabar 字符。
/// @param runs 7 段实测宽度。
/// @param outIndex 输出字符索引 0..19。
/// @param outNarrow 输出估计窄元素像素宽度。
/// @return 匹配误差低于阈值返回 true。
static inline bool QC1DCodabarMatchChar(const int *runs, int *outIndex, double *outNarrow) {
    static const double ratios[3] = {2.0, 2.5, 3.0};
    int bestIndex = -1;
    double bestError = 1e9;
    double bestNarrow = 0.0;
    for (int r = 0; r < 3; r++) {
        for (int i = 0; i < 20; i++) {
            double narrow = 0.0;
            double error = QC1DCodabarMatchError(runs, QC1DCodabarEncodings[i],
                                                 ratios[r], &narrow);
            if (error < bestError) {
                bestError = error;
                bestIndex = i;
                bestNarrow = narrow;
            }
        }
    }
    if (bestIndex < 0 || bestError > 0.38) {
        return false;
    }
    if (outIndex) *outIndex = bestIndex;
    if (outNarrow) *outNarrow = bestNarrow;
    return true;
}

/// 判断索引是否为合法 Codabar 起止符（A/B/C/D）。
/// @param index 字符索引。
/// @return 是起止符返回 true。
static inline bool QC1DCodabarIsStartStop(int index) {
    return index >= 16 && index <= 19;
}

/// 解码从起始符 bar 开始的 Codabar 条空宽度序列。
/// @param runs 条空宽度数组，条、空交替且第 0 段为 bar。
/// @param runCount 可用段数。
/// @param outText 输出数据文本（不含起止符）。
/// @param outCapacity 输出缓冲容量；至少 2。
/// @param outStartStop 可为 NULL；输出 2 字符起止符并以 NUL 结尾，容量至少 3。
/// @return 成功解码返回 true；失败返回 false。
static inline bool QC1DDecodeCodabarRuns(const int *runs, int runCount,
                                         char *outText, int outCapacity,
                                         char *outStartStop) {
    if (!runs || !outText || outCapacity < 2 || runCount < 23) {
        return false;
    }
    int charIndex = -1;
    double narrow = 0.0;
    if (!QC1DCodabarMatchChar(runs, &charIndex, &narrow) ||
        !QC1DCodabarIsStartStop(charIndex)) {
        return false;
    }
    int startIndex = charIndex;
    char decoded[QC1D_CODABAR_MAX_TEXT + 1];
    int length = 0;
    int runIndex = 7;
    int stopIndex = -1;
    while (runIndex < runCount) {
        // 字符间必须为窄白色间隔；过宽说明已到静区或混入其他图形。
        double gapRatio = (double)runs[runIndex] / narrow;
        if (gapRatio < 0.25 || gapRatio > 2.4) {
            return false;
        }
        runIndex++;
        if (runIndex + 7 > runCount) {
            return false;
        }
        if (!QC1DCodabarMatchChar(runs + runIndex, &charIndex, &narrow)) {
            return false;
        }
        runIndex += 7;
        if (QC1DCodabarIsStartStop(charIndex)) {
            if (length <= 0) {
                return false;
            }
            stopIndex = charIndex;
            break;
        }
        if (length >= QC1D_CODABAR_MAX_TEXT) {
            return false;
        }
        decoded[length++] = QC1DCodabarAlphabet[charIndex];
    }
    if (stopIndex < 0 || length <= 0 || length >= outCapacity) {
        return false;
    }
    // 终止符后应存在白色静区，降低普通纹理被误识别为 Codabar 的概率。
    if (runIndex < runCount && (double)runs[runIndex] < narrow * 1.8) {
        return false;
    }
    for (int i = 0; i < length; i++) {
        outText[i] = decoded[i];
    }
    outText[length] = '\0';
    if (outStartStop) {
        outStartStop[0] = QC1DCodabarAlphabet[startIndex];
        outStartStop[1] = QC1DCodabarAlphabet[stopIndex];
        outStartStop[2] = '\0';
    }
    return true;
}

#endif /* QC1DCODABAR_H */
