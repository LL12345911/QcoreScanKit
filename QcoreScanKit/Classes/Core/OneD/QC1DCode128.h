//
//  QC1DCode128.h
//  QcoreScanKit
//
//  Code 128 一维码条空宽度解码（header-only 纯 C 实现）
//  支持 A/B/C 字符集、SHIFT、校验位，输入从起始符的 bar 开始。
//

#ifndef QC1DCODE128_H
#define QC1DCODE128_H

#include <stdbool.h>
#include <stddef.h>

/// Code 128 最大输出字符数；超出时解码失败，避免静默截断。
#define QC1D_CODE128_MAX_TEXT 511

/// Code 128 符号 0..106 的条空宽度表；0..105 为 6 段，106 为 7 段 stop。
static const char *const QC1DCode128Patterns[107] = {
    "212222", "222122", "222221", "121223", "121322", "131222", "122213", "122312", "132212", "221213",
    "221312", "231212", "112232", "122132", "122231", "113222", "123122", "123221", "223211", "221132",
    "221231", "213212", "223112", "312131", "311222", "321122", "321221", "312212", "322112", "322211",
    "212123", "212321", "232121", "111323", "131123", "131321", "112313", "132113", "132311", "211313",
    "231113", "231311", "112133", "112331", "132131", "113123", "113321", "133121", "313121", "211331",
    "231131", "213113", "213311", "213131", "311123", "311321", "331121", "312113", "312311", "332111",
    "314111", "221411", "431111", "111224", "111422", "121124", "121421", "141122", "141221", "112214",
    "112412", "122114", "122411", "142112", "142211", "241211", "221114", "413111", "241112", "134111",
    "111242", "121142", "121241", "114212", "124112", "124211", "411212", "421112", "421211", "212141",
    "214121", "412121", "111143", "111341", "131141", "114113", "114311", "411113", "411311", "113141",
    "114131", "311141", "411131", "211412", "211214", "211232", "2331112",
};

/// 比较实测宽度序列与 Code 128 符号模板的归一化误差。
/// @param runs 实测宽度数组。
/// @param pattern 模板字符串，每个字符表示对应段的模块数。
/// @return 返回平均绝对误差（单位：模块）；越小越匹配。
static inline double QC1DCode128PatternError(const int *runs, const char *pattern) {
    int count = 0;
    int expectedTotal = 0;
    while (pattern[count] != '\0') {
        expectedTotal += pattern[count] - '0';
        count++;
    }
    if (count <= 0 || expectedTotal <= 0) {
        return 1e9;
    }
    double total = 0.0;
    for (int i = 0; i < count; i++) {
        if (runs[i] <= 0) {
            return 1e9;
        }
        total += (double)runs[i];
    }
    if (total <= 0.0) {
        return 1e9;
    }
    double scale = total / (double)expectedTotal;
    double error = 0.0;
    for (int i = 0; i < count; i++) {
        double diff = (double)runs[i] / scale - (double)(pattern[i] - '0');
        error += diff < 0.0 ? -diff : diff;
    }
    return error / (double)count;
}

/// 在 0..102 的普通符号表中匹配当前 6 段条空，返回最小误差符号。
/// @param runs 条空宽度数组，至少 6 段。
/// @param outValue 输出匹配到的符号值。
/// @param outError 可为 NULL；输出匹配误差。
/// @return 匹配误差低于阈值返回 true。
static inline bool QC1DCode128MatchSymbol(const int *runs, int *outValue, double *outError) {
    int bestValue = -1;
    double bestError = 1e9;
    for (int value = 0; value <= 102; value++) {
        double error = QC1DCode128PatternError(runs, QC1DCode128Patterns[value]);
        if (error < bestError) {
            bestError = error;
            bestValue = value;
        }
    }
    if (bestValue < 0 || bestError > 0.62) {
        return false;
    }
    if (outValue) {
        *outValue = bestValue;
    }
    if (outError) {
        *outError = bestError;
    }
    return true;
}

/// 匹配 Code 128 起始符 103/104/105。
/// @param runs 条空宽度数组，至少 6 段。
/// @param outStart 输出起始符值。
/// @return 匹配成功返回 true。
static inline bool QC1DCode128MatchStart(const int *runs, int *outStart) {
    int bestStart = -1;
    double bestError = 1e9;
    for (int value = 103; value <= 105; value++) {
        double error = QC1DCode128PatternError(runs, QC1DCode128Patterns[value]);
        if (error < bestError) {
            bestError = error;
            bestStart = value;
        }
    }
    if (bestStart < 0 || bestError > 0.62) {
        return false;
    }
    *outStart = bestStart;
    return true;
}

/// 判断当前 7 段是否为 stop 符号。
/// @param runs 条空宽度数组，至少 7 段。
/// @return 匹配返回 true。
static inline bool QC1DCode128IsStop(const int *runs) {
    return QC1DCode128PatternError(runs, QC1DCode128Patterns[106]) <= 0.62;
}

/// 向解码缓冲区追加单字符，超限返回 false。
/// @param decoded 输出缓冲区。
/// @param length 当前长度。
/// @param capacity 缓冲区容量。
/// @param ch 待追加字符。
/// @return 容量足够返回 true。
static inline bool QC1DCode128Emit(char *decoded, int *length, int capacity, char ch) {
    if (*length >= capacity - 1) {
        return false;
    }
    decoded[(*length)++] = ch;
    return true;
}

/// 验证当前收集符号序列的校验位（最后一个普通符号为校验位）。
/// @param symbols 符号值数组，首元素为起始符。
/// @param count 符号数量，至少 2。
/// @return 校验通过返回 true。
static inline bool QC1DCode128VerifyChecksum(const int *symbols, int count) {
    if (!symbols || count < 2) {
        return false;
    }
    int calculated = symbols[0] % 103;
    for (int i = 1; i <= count - 2; i++) {
        calculated = (calculated + symbols[i] * i) % 103;
    }
    return calculated == symbols[count - 1];
}

/// 解码从起始符 bar 开始的 Code 128 条空宽度序列。
/// @param runs 条空宽度数组，条、空交替且第 0 段为 bar。
/// @param runCount 可用段数。
/// @param outText 输出文本缓冲。
/// @param outCapacity 输出缓冲容量；至少 2。
/// @return 成功解码且校验通过返回 true；失败返回 false。
static inline bool QC1DDecodeCode128Runs(const int *runs, int runCount,
                                         char *outText, int outCapacity) {
    if (!runs || !outText || outCapacity < 2 || runCount < 13) {
        return false;
    }
    int startValue = 0;
    if (!QC1DCode128MatchStart(runs, &startValue)) {
        return false;
    }

    int symbols[256];
    int symbolCount = 0;
    symbols[symbolCount++] = startValue;
    int runIndex = 6;
    bool foundStop = false;
    while (runIndex < runCount && symbolCount < 255) {
        // 先按 stop 模板试探，但必须同时通过校验位，避免普通符号前缀被误判为 stop。
        if (runIndex + 7 <= runCount && QC1DCode128IsStop(runs + runIndex) &&
            QC1DCode128VerifyChecksum(symbols, symbolCount)) {
            runIndex += 7;
            foundStop = true;
            break;
        }
        if (runIndex + 6 > runCount) {
            break;
        }
        int value = 0;
        if (!QC1DCode128MatchSymbol(runs + runIndex, &value, NULL)) {
            break;
        }
        symbols[symbolCount++] = value;
        runIndex += 6;
    }
    if (!foundStop || symbolCount < 2 || !QC1DCode128VerifyChecksum(symbols, symbolCount)) {
        return false;
    }
    // stop（2331112）后应有白色静区，过滤斜线采样产生的短误识别。
    if (runIndex < runCount) {
        double stopScale = ((double)runs[runIndex - 7] + runs[runIndex - 6] + runs[runIndex - 5] +
                            runs[runIndex - 4] + runs[runIndex - 3] + runs[runIndex - 2] +
                            runs[runIndex - 1]) / 14.0;
        if (stopScale > 0.0 && (double)runs[runIndex] < stopScale * 2.0) {
            return false;
        }
    }

    char decoded[QC1D_CODE128_MAX_TEXT + 1];
    int length = 0;
    int codeSet = startValue - 103; // 0=A, 1=B, 2=C
    int shiftSet = -1;
    for (int i = 1; i <= symbolCount - 2; i++) {
        int value = symbols[i];
        int activeSet = shiftSet >= 0 ? shiftSet : codeSet;
        shiftSet = -1;

        if (activeSet == 2) {
            if (value <= 99) {
                if (!QC1DCode128Emit(decoded, &length, (int)sizeof(decoded), (char)('0' + value / 10)) ||
                    !QC1DCode128Emit(decoded, &length, (int)sizeof(decoded), (char)('0' + value % 10))) {
                    return false;
                }
            } else if (value == 100) {
                codeSet = 1;
            } else if (value == 101) {
                codeSet = 0;
            } else if (value == 102) {
                // FNC1：数据中间作为 GS 分隔符输出；起始 FNC1 不输出。
                if (length > 0 &&
                    !QC1DCode128Emit(decoded, &length, (int)sizeof(decoded), (char)0x1D)) {
                    return false;
                }
            } else {
                return false;
            }
            continue;
        }

        if (activeSet == 0) {
            if (value <= 63) {
                if (!QC1DCode128Emit(decoded, &length, (int)sizeof(decoded), (char)(' ' + value))) {
                    return false;
                }
            } else if (value <= 95) {
                if (!QC1DCode128Emit(decoded, &length, (int)sizeof(decoded), (char)(value - 64))) {
                    return false;
                }
            } else if (value == 98) {
                shiftSet = 1;
            } else if (value == 99) {
                codeSet = 2;
            } else if (value == 100) {
                codeSet = 1;
            } else if (value == 101) {
                // FNC4：不改变输出文本。
            } else if (value == 102) {
                if (length > 0 &&
                    !QC1DCode128Emit(decoded, &length, (int)sizeof(decoded), (char)0x1D)) {
                    return false;
                }
            } else {
                return false;
            }
            continue;
        }

        // Code B
        if (value <= 95) {
            if (!QC1DCode128Emit(decoded, &length, (int)sizeof(decoded), (char)(' ' + value))) {
                return false;
            }
        } else if (value == 98) {
            shiftSet = 0;
        } else if (value == 99) {
            codeSet = 2;
        } else if (value == 100) {
            // FNC4：不改变输出文本。
        } else if (value == 101) {
            codeSet = 0;
        } else if (value == 102) {
            if (length > 0 &&
                !QC1DCode128Emit(decoded, &length, (int)sizeof(decoded), (char)0x1D)) {
                return false;
            }
        } else {
            return false;
        }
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

#endif /* QC1DCODE128_H */