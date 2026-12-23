//
//  QC1DCode39.h
//  QcoreScanKit
//
//  Code 39 一维码条空宽度解码（header-only 纯 C 实现）
//  支持标准 43 字符与起止符 *，输入从起始符的 bar 开始。
//

#ifndef QC1DCODE39_H
#define QC1DCODE39_H

#include <stdbool.h>
#include <stddef.h>

/// Code 39 最大输出字符数。
#define QC1D_CODE39_MAX_TEXT 511

/// Code 39 标准字符集合，索引与 encodings 表一致。
static const char QC1DCode39Alphabet[] = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-. $/+%";

/// Code 39 43 个标准字符的 9 元素宽窄掩码；bit=1 表示 wide。
static const int QC1DCode39Encodings[43] = {
    0x034, 0x121, 0x061, 0x160, 0x031, 0x130, 0x070, 0x025, 0x124, 0x064,
    0x109, 0x049, 0x148, 0x019, 0x118, 0x058, 0x00D, 0x10C, 0x04C, 0x01C,
    0x103, 0x043, 0x142, 0x013, 0x112, 0x052, 0x007, 0x106, 0x046, 0x016,
    0x181, 0x0C1, 0x1C0, 0x091, 0x190, 0x0D0, 0x085, 0x184, 0x0C4, 0x0A8,
    0x0A2, 0x08A, 0x02A,
};

/// Code 39 起止符 '*' 的 9 元素宽窄掩码。
#define QC1D_CODE39_ASTERISK 0x094

/// 用指定宽窄比匹配 9 段条空宽度与 Code 39 字符模板。
/// @param runs 9 段实测宽度。
/// @param encoding 9 元素宽窄掩码。
/// @param wideRatio 理想宽/窄比。
/// @param outNarrow 可为 NULL；输出估计窄元素像素宽度。
/// @return 返回归一化误差。
static inline double QC1DCode39MatchError(const int *runs, int encoding, double wideRatio,
                                          double *outNarrow) {
    double total = 0.0;
    for (int i = 0; i < 9; i++) {
        if (runs[i] <= 0) {
            return 1e9;
        }
        total += (double)runs[i];
    }
    if (total <= 0.0) {
        return 1e9;
    }
    double expectedTotal = 6.0 + 3.0 * wideRatio;
    double narrow = total / expectedTotal;
    if (narrow <= 0.0) {
        return 1e9;
    }
    double error = 0.0;
    for (int i = 0; i < 9; i++) {
        bool wide = ((encoding >> (8 - i)) & 1) != 0;
        double expected = wide ? wideRatio : 1.0;
        double diff = (double)runs[i] / narrow - expected;
        error += diff < 0.0 ? -diff : diff;
    }
    if (outNarrow) {
        *outNarrow = narrow;
    }
    return error / 9.0;
}

/// 匹配单个 Code 39 字符。
/// @param runs 9 段实测宽度。
/// @param outCharIndex 输出字符在字母表中的索引 0..42；起止符时输出 -1。
/// @param outIsAsterisk 输出是否为起止符。
/// @param outNarrow 输出估计窄元素宽度。
/// @return 误差低于阈值返回 true。
static inline bool QC1DCode39MatchChar(const int *runs, int *outCharIndex,
                                       bool *outIsAsterisk, double *outNarrow) {
    static const double ratios[3] = {2.0, 2.5, 3.0};
    int bestIndex = -2;
    bool bestAsterisk = false;
    double bestError = 1e9;
    double bestNarrow = 0.0;
    for (int r = 0; r < 3; r++) {
        double narrow = 0.0;
        double asteriskError = QC1DCode39MatchError(runs, QC1D_CODE39_ASTERISK, ratios[r], &narrow);
        if (asteriskError < bestError) {
            bestError = asteriskError;
            bestIndex = -1;
            bestAsterisk = true;
            bestNarrow = narrow;
        }
        for (int i = 0; i < 43; i++) {
            double error = QC1DCode39MatchError(runs, QC1DCode39Encodings[i], ratios[r], &narrow);
            if (error < bestError) {
                bestError = error;
                bestIndex = i;
                bestAsterisk = false;
                bestNarrow = narrow;
            }
        }
    }
    if (bestIndex == -2 || bestError > 0.36) {
        return false;
    }
    if (outCharIndex) {
        *outCharIndex = bestIndex;
    }
    if (outIsAsterisk) {
        *outIsAsterisk = bestAsterisk;
    }
    if (outNarrow) {
        *outNarrow = bestNarrow;
    }
    return true;
}

/// 向解码缓冲区追加单字符，超限返回 false。
/// @param decoded 输出缓冲区。
/// @param length 当前长度。
/// @param capacity 缓冲区容量。
/// @param ch 待追加字符。
/// @return 容量足够返回 true。
static inline bool QC1DCode39Emit(char *decoded, int *length, int capacity, char ch) {
    if (*length >= capacity - 1) {
        return false;
    }
    decoded[(*length)++] = ch;
    return true;
}

/// 解码从起始符 '*' bar 开始的 Code 39 条空宽度序列。
/// @param runs 条空宽度数组，条、空交替且第 0 段为 bar。
/// @param runCount 可用段数。
/// @param outText 输出文本缓冲。
/// @param outCapacity 输出缓冲容量；至少 2。
/// @return 成功解码返回 true；失败返回 false。
static inline bool QC1DDecodeCode39Runs(const int *runs, int runCount,
                                        char *outText, int outCapacity) {
    if (!runs || !outText || outCapacity < 2 || runCount < 19) {
        return false;
    }
    int charIndex = -1;
    bool isAsterisk = false;
    double narrow = 0.0;
    if (!QC1DCode39MatchChar(runs, &charIndex, &isAsterisk, &narrow) || !isAsterisk) {
        return false;
    }

    char decoded[QC1D_CODE39_MAX_TEXT + 1];
    int length = 0;
    int runIndex = 9;
    bool foundStop = false;
    while (runIndex < runCount) {
        // 字符之间必须存在窄空格；过宽视为静区或噪声，避免误连读。
        if (runIndex >= runCount || runs[runIndex] <= 0) {
            return false;
        }
        double gapRatio = (double)runs[runIndex] / narrow;
        if (gapRatio < 0.25 || gapRatio > 2.5) {
            return false;
        }
        runIndex++;
        if (runIndex + 9 > runCount) {
            return false;
        }
        if (!QC1DCode39MatchChar(runs + runIndex, &charIndex, &isAsterisk, &narrow)) {
            return false;
        }
        runIndex += 9;
        if (isAsterisk) {
            if (length <= 0) {
                return false;
            }
            foundStop = true;
            break;
        }
        if (charIndex < 0 || charIndex >= 43) {
            return false;
        }
        if (!QC1DCode39Emit(decoded, &length, (int)sizeof(decoded), QC1DCode39Alphabet[charIndex])) {
            return false;
        }
    }
    if (!foundStop) {
        return false;
    }
    // 终止符 '*' 后必须有白色静区；避免斜线穿过其他条码时被截断误识别为短 Code 39。
    if (runIndex < runCount && (double)runs[runIndex] < narrow * 2.0) {
        return false;
    }
    if (length >= outCapacity) {
        return false;
    }
    for (int i = 0; i < length; i++) {
        outText[i] = decoded[i];
    }
    outText[length] = '\0';
    return true;
}

#endif /* QC1DCODE39_H */