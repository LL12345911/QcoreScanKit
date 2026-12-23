//
//  QC1DITF.h
//  QcoreScanKit
//
//  ITF（Interleaved 2 of 5）/ ITF-14 一维码条空宽度解码（header-only 纯 C 实现）
//  输入为从起始符开始的交替条空宽度数组，不依赖 QR 核心。
//

#ifndef QC1DITF_H
#define QC1DITF_H

#include <stdbool.h>
#include <stddef.h>

/// ITF 交叉 2-of-5 数字编码表；每位由 5 个元素组成，bit=1 表示 wide（5 bit 从高到低对应元素 1..5）。
static const int QC1DITFDigitPatterns[10] = {
    0x06, /* 0: N N W W N */
    0x11, /* 1: W N N N W */
    0x09, /* 2: N W N N W */
    0x18, /* 3: W W N N N */
    0x05, /* 4: N N W N W */
    0x14, /* 5: W N W N N */
    0x0C, /* 6: N W W N N */
    0x03, /* 7: N N N W W */
    0x12, /* 8: W N N W N */
    0x0A, /* 9: N W N W N */
};

/// 校验 ITF-14 / GTIN-14 的 14 位数字校验位。
/// @param digits 14 位数字，最后一位为校验位。
/// @return 校验通过返回 true。
static inline bool QC1DITF14VerifyChecksum(const int *digits) {
    if (!digits) {
        return false;
    }
    int sum = 0;
    for (int i = 0; i < 13; i++) {
        sum += digits[i] * ((i % 2 == 0) ? 3 : 1);
    }
    int expected = (10 - (sum % 10)) % 10;
    return digits[13] == expected;
}

/// 检查 ITF 起始符 4 段是否均为窄元素。
/// @param runs 起始符 4 段宽度。
/// @param outNarrow 输出估计窄元素宽度。
/// @return 合法返回 true。
static inline bool QC1DITFCheckStart(const int *runs, double *outNarrow) {
    if (!runs) {
        return false;
    }
    double total = 0.0;
    int minWidth = runs[0];
    int maxWidth = runs[0];
    for (int i = 0; i < 4; i++) {
        if (runs[i] <= 0) {
            return false;
        }
        total += (double)runs[i];
        if (runs[i] < minWidth) minWidth = runs[i];
        if (runs[i] > maxWidth) maxWidth = runs[i];
    }
    double narrow = total / 4.0;
    if (narrow <= 0.0 || (double)maxWidth > (double)minWidth * 2.2) {
        return false;
    }
    double error = 0.0;
    for (int i = 0; i < 4; i++) {
        double diff = (double)runs[i] / narrow - 1.0;
        error += diff < 0.0 ? -diff : diff;
    }
    if (error / 4.0 > 0.42) {
        return false;
    }
    if (outNarrow) {
        *outNarrow = narrow;
    }
    return true;
}

/// 匹配一对交叉编码的 ITF 数字（5 个 bar + 5 个 space）。
/// @param runs 10 段实测条空宽度，偶数索引为 bar（第一位数字），奇数索引为 space（第二位数字）。
/// @param outFirst 输出第一位数字 0..9。
/// @param outSecond 输出第二位数字 0..9。
/// @param outNarrow 输出估计窄元素宽度。
/// @return 匹配成功返回 true。
static inline bool QC1DITFMatchPair(const int *runs, int *outFirst, int *outSecond,
                                    double *outNarrow) {
    static const double ratios[3] = {2.0, 2.5, 3.0};
    if (!runs) {
        return false;
    }
    double total = 0.0;
    for (int i = 0; i < 10; i++) {
        if (runs[i] <= 0) {
            return false;
        }
        total += (double)runs[i];
    }
    if (total <= 0.0) {
        return false;
    }
    int bestFirst = -1;
    int bestSecond = -1;
    double bestError = 1e9;
    double bestNarrow = 0.0;
    for (int r = 0; r < 3; r++) {
        double narrow = total / (6.0 + 4.0 * ratios[r]);
        if (narrow <= 0.0) {
            continue;
        }
        int firstMask = 0;
        int secondMask = 0;
        double error = 0.0;
        for (int i = 0; i < 10; i++) {
            double normalized = (double)runs[i] / narrow;
            bool wide = normalized > (1.0 + ratios[r]) * 0.5;
            double expected = wide ? ratios[r] : 1.0;
            double diff = normalized - expected;
            error += diff < 0.0 ? -diff : diff;
            if (wide) {
                if (i % 2 == 0) {
                    firstMask |= 1 << (4 - i / 2);
                } else {
                    secondMask |= 1 << (4 - (i - 1) / 2);
                }
            }
        }
        int first = -1;
        int second = -1;
        for (int d = 0; d < 10; d++) {
            if (QC1DITFDigitPatterns[d] == firstMask) {
                first = d;
            }
            if (QC1DITFDigitPatterns[d] == secondMask) {
                second = d;
            }
        }
        if (first < 0 || second < 0) {
            continue;
        }
        error /= 10.0;
        if (error < bestError) {
            bestError = error;
            bestFirst = first;
            bestSecond = second;
            bestNarrow = narrow;
        }
    }
    if (bestFirst < 0 || bestSecond < 0 || bestError > 0.44) {
        return false;
    }
    if (outFirst) *outFirst = bestFirst;
    if (outSecond) *outSecond = bestSecond;
    if (outNarrow) *outNarrow = bestNarrow;
    return true;
}

/// 判断当前位置是否为 ITF 终止符（wide bar, narrow space, narrow bar）且后面有静区。
/// @param runs 条空宽度数组。
/// @param runCount 可用段数。
/// @param position 终止符起始段索引。
/// @param narrow 当前窄元素像素宽度参考值。
/// @return 合法终止符返回 true。
static inline bool QC1DITFCheckStop(const int *runs, int runCount, int position,
                                    double narrow) {
    if (!runs || narrow <= 0.0 || position < 0 || position + 3 > runCount) {
        return false;
    }
    double stopBar = (double)runs[position];
    double stopSpace = (double)runs[position + 1];
    double stopEndBar = (double)runs[position + 2];
    if (stopBar <= 0.0 || stopSpace <= 0.0 || stopEndBar <= 0.0) {
        return false;
    }
    if (stopBar < narrow * 1.45 || stopBar > narrow * 4.5) {
        return false;
    }
    if (stopSpace / narrow < 0.45 || stopSpace / narrow > 1.9) {
        return false;
    }
    if (stopEndBar / narrow < 0.45 || stopEndBar / narrow > 1.9) {
        return false;
    }
    // 若终止符后还有数据，则必须是明显宽于宽元素的白色静区；
    // 既避免把普通数字对前缀误判为 stop，也兼容恰好结束于条空数组末尾的输入。
    if (position + 3 < runCount) {
        return (double)runs[position + 3] >= narrow * 4.0;
    }
    return true;
}

/// 解码从起始符开始的 ITF / ITF-14 条空宽度序列。
/// @param runs 条空宽度数组，条、空交替且第 0 段为 bar。
/// @param runCount 可用段数。
/// @param outText 输出数字文本缓冲；ITF-14 输出 14 位，通用 ITF 输出偶数位数字。
/// @param outCapacity 输出缓冲容量；至少 6。
/// @param outIsITF14 可为 NULL；输出是否为 14 位 ITF-14。
/// @return 成功解码返回 true；14 位时同时要求校验位通过。
static inline bool QC1DDecodeITFRuns(const int *runs, int runCount,
                                     char *outText, int outCapacity, bool *outIsITF14) {
    if (!runs || !outText || outCapacity < 6 || runCount < 27) {
        return false;
    }
    double narrow = 0.0;
    if (!QC1DITFCheckStart(runs, &narrow)) {
        return false;
    }
    int digits[128];
    int digitCount = 0;
    int position = 4;
    bool foundStop = false;
    while (position < runCount) {
        if (digitCount >= 4 && QC1DITFCheckStop(runs, runCount, position, narrow)) {
            foundStop = true;
            break;
        }
        if (digitCount >= 120 || position + 10 > runCount) {
            return false;
        }
        int first = 0;
        int second = 0;
        double pairNarrow = 0.0;
        if (!QC1DITFMatchPair(runs + position, &first, &second, &pairNarrow)) {
            return false;
        }
        // 同一扫描线上模块尺度应连续，显著跳变通常来自相邻纹理或伪起始符。
        if (pairNarrow < narrow * 0.55 || pairNarrow > narrow * 1.85) {
            return false;
        }
        digits[digitCount++] = first;
        digits[digitCount++] = second;
        position += 10;
    }
    if (!foundStop || digitCount < 4) {
        return false;
    }
    bool isITF14 = (digitCount == 14);
    if (isITF14 && !QC1DITF14VerifyChecksum(digits)) {
        return false;
    }
    if (digitCount >= outCapacity) {
        return false;
    }
    for (int i = 0; i < digitCount; i++) {
        outText[i] = (char)('0' + digits[i]);
    }
    outText[digitCount] = '\0';
    if (outIsITF14) {
        *outIsITF14 = isITF14;
    }
    return true;
}

#endif /* QC1DITF_H */
