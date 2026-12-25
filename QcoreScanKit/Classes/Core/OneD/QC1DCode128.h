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
#include <math.h>
#include <stddef.h>
#include <string.h>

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

/// 计算考虑条空展宽偏置的归一化误差，用于低分辨率或轻模糊场景：
/// 细模块条码经采样与模糊后，黑条常被系统性量宽、白空被量窄；普通归一化会因此错配符号。
/// 这里拟合 `runs[i] ≈ scale * pattern[i] + bias * (+1 黑条 / -1 白空)`，再返回平均残差。
/// @param runs 实测宽度数组。
/// @param pattern 模板字符串。
/// @param count 模板段数。
/// @param expectedTotal 模板模块总数。
/// @return 返回平均绝对残差（单位：模块）；拟合退化时返回 1e9。
static inline double QC1DCode128PatternBiasError(const int *runs, const char *pattern,
                                                 int count, int expectedTotal) {
    double a11 = 0.0;
    double a12 = 0.0;
    double b1 = 0.0;
    double b2 = 0.0;
    for (int i = 0; i < count; i++) {
        double p = (double)(pattern[i] - '0');
        double sign = (i % 2 == 0) ? 1.0 : -1.0;
        double r = (double)runs[i];
        a11 += p * p;
        a12 += p * sign;
        b1 += r * p;
        b2 += r * sign;
    }
    double a22 = (double)count;
    double det = a11 * a22 - a12 * a12;
    if (det <= 1e-6) {
        return 1e9;
    }
    double scale = (b1 * a22 - b2 * a12) / det;
    double bias = (a11 * b2 - a12 * b1) / det;
    if (scale <= 0.0 || expectedTotal <= 0) {
        return 1e9;
    }
    // 限制展宽偏置幅度，避免任意噪声靠极端偏置拟合模板。
    double maxBias = scale * 0.85;
    if (bias > maxBias) {
        bias = maxBias;
    } else if (bias < -maxBias) {
        bias = -maxBias;
    }
    double error = 0.0;
    for (int i = 0; i < count; i++) {
        double p = (double)(pattern[i] - '0');
        double sign = (i % 2 == 0) ? 1.0 : -1.0;
        double diff = (double)runs[i] - (scale * p + bias * sign);
        error += diff < 0.0 ? -diff : diff;
    }
    return error / (double)count / scale;
}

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
    double normalizedError = error / (double)count;
    // 正常清晰条码仍优先使用标准误差；仅当条空展宽拟合明显更优时采用偏置误差，
    // 避免放宽匹配后引入新的误检。
    double biasError = QC1DCode128PatternBiasError(runs, pattern, count, expectedTotal);
    return biasError < normalizedError ? biasError : normalizedError;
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

/// 将已匹配的 Code 128 符号序列（首元素为起始符，末元素为校验位）解码为文本。
/// @param symbols 符号值数组。
/// @param symbolCount 符号数量，至少 2。
/// @param outText 输出文本缓冲。
/// @param outCapacity 输出缓冲容量；至少 2。
/// @return 成功解码返回 true。
static inline bool QC1DCode128DecodeSymbols(const int *symbols, int symbolCount,
                                            char *outText, int outCapacity) {
    if (!symbols || !outText || outCapacity < 2 || symbolCount < 2) {
        return false;
    }
    int startValue = symbols[0];
    if (startValue < 103 || startValue > 105) {
        return false;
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

    return QC1DCode128DecodeSymbols(symbols, symbolCount, outText, outCapacity);
}

/// 像素域模糊模板拟合误差：把候选码字按模块宽度渲染成理想条空，再做 3 点平滑，
/// 与扫描线灰度做线性最小二乘拟合，返回残差 RMSE。用于区分条空误差接近、
/// 但校验位恰好碰撞的多个候选序列（低分辨率模糊 Code128 场景）。
/// @param symbols 完整符号序列（含起始符与校验符）。
/// @param length 符号数量。
/// @param line 扫描线灰度。
/// @param lineLength 扫描线长度。
/// @param startX 起始符左边界像素坐标。
/// @param moduleWidth 单模块像素宽度。
/// @return 返回最小 RMSE；参数不足返回 1e9。
static inline double QC1DCode128PixelFitError(const int *symbols, int length,
                                              const uint8_t *line, int lineLength,
                                              double startX, double moduleWidth) {
    if (!symbols || !line || lineLength < 16 || length < 2 || moduleWidth < 0.25) {
        return 1e9;
    }
    double edges[512];
    int edgeCount = 0;
    edges[edgeCount++] = 0.0;
    double acc = 0.0;
    for (int i = 0; i < length; i++) {
        int value = symbols[i];
        if (value < 0 || value > 105) {
            return 1e9;
        }
        const char *pattern = QC1DCode128Patterns[value];
        for (int k = 0; k < 6 && pattern[k]; k++) {
            acc += (double)(pattern[k] - '0');
            if (edgeCount >= 512) {
                return 1e9;
            }
            edges[edgeCount++] = acc;
        }
    }
    const char *stopPattern = QC1DCode128Patterns[106];
    for (int k = 0; k < 7 && stopPattern[k]; k++) {
        acc += (double)(stopPattern[k] - '0');
        if (edgeCount >= 512) {
            return 1e9;
        }
        edges[edgeCount++] = acc;
    }
    double totalModules = acc;
    double widthPx = totalModules * moduleWidth;
    int xBegin = (int)floor(startX) - 2;
    int xEnd = (int)ceil(startX + widthPx) + 2;
    if (xBegin < 0) xBegin = 0;
    if (xEnd > lineLength - 1) xEnd = lineLength - 1;
    int pixelCount = xEnd - xBegin + 1;
    if (pixelCount < 16 || pixelCount > 2048) {
        return 1e9;
    }
    const double offsets[3] = {-0.5, 0.0, 0.5};
    double best = 1e9;
    double cover[2048];
    double smooth[2048];
    for (int oi = 0; oi < 3; oi++) {
        double origin = startX + offsets[oi];
        int run = 0;
        for (int i = 0; i < pixelCount; i++) {
            double px = (double)(xBegin + i);
            double sum = 0.0;
            for (int s = 0; s < 4; s++) {
                double sample = px + ((double)s + 0.5) * 0.25;
                double md = (sample - origin) / moduleWidth;
                if (md < 0.0 || md >= totalModules) {
                    continue;
                }
                while (run + 1 < edgeCount && md >= edges[run + 1]) {
                    run++;
                }
                // 对于每个 offset 重新推进时 run 需单调，但从小到大的采样点天然单调；
                // 仅在超出范围回退，保证跨像素不越界。
                if ((run & 1) == 0) {
                    sum += 1.0;
                }
            }
            cover[i] = sum * 0.25;
        }
        for (int pass = 0; pass < 2; pass++) {
            for (int i = 0; i < pixelCount; i++) {
                double l = cover[i > 0 ? i - 1 : 0];
                double c = cover[i];
                double r = cover[i + 1 < pixelCount ? i + 1 : pixelCount - 1];
                smooth[i] = (l + 2.0 * c + r) * 0.25;
            }
            double sumO = 0.0, sumM = 0.0, sumMM = 0.0, sumOM = 0.0;
            for (int i = 0; i < pixelCount; i++) {
                double m = smooth[i];
                double o = (double)line[xBegin + i];
                sumO += o;
                sumM += m;
                sumMM += m * m;
                sumOM += o * m;
            }
            double n = (double)pixelCount;
            double var = sumMM - sumM * sumM / n;
            if (var > 1e-6) {
                double slope = (sumOM - sumO * sumM / n) / var;
                double intercept = (sumO - slope * sumM) / n;
                double sse = 0.0;
                for (int i = 0; i < pixelCount; i++) {
                    double diff = (double)line[xBegin + i] - (slope * smooth[i] + intercept);
                    sse += diff * diff;
                }
                double rmse = sqrt(sse / n);
                if (rmse < best) best = rmse;
            }
            memcpy(cover, smooth, sizeof(double) * (size_t)pixelCount);
        }
    }
    return best;
}

/// 宽松解码：低分辨率细模块 Code128 中个别符号会因采样误差选错，
/// 保留每个符号的若干候选并在校验位约束下做动态规划，取出多组校验通过的候选，
/// 再用像素域模糊模板拟合误差选出最贴合原始灰度的一条。
/// 仅在严格解码失败后用于亚像素兜底，不参与正常扫码路径。
/// @param runs 条空宽度数组，条 0 段为 bar。
/// @param runCount 可用段数。
/// @param lines 多条扫描线灰度；为 NULL 时只按条空误差选择。
/// @param lineCount 扫描线条数。
/// @param lineLength 每条扫描线长度。
/// @param startX 起始符左边界像素坐标（runs[0] 对应位置）。
/// @param endX 条码右边界像素坐标；<= startX + 2 时按本次 runs 宽度估算。
/// @param outText 输出文本缓冲。
/// @param outCapacity 输出缓冲容量；至少 2。
/// @param outScore 输出评分；可为 NULL。
/// @param outSymbols 输出符号序列；可为 NULL。
/// @param outCount 输出符号数量；可为 NULL。
/// @return 找到校验通过且可解码的序列返回 true。
static inline bool QC1DDecodeCode128RunsLenientPixelLinesFull(const int *runs, int runCount,
                                                              const uint8_t *const *lines,
                                                              int lineCount, int lineLength,
                                                              double startX, double endX,
                                                              char *outText, int outCapacity,
                                                              double *outScore, int *outSymbols,
                                                              int *outCount) {
    if (!runs || !outText || outCapacity < 2 || runCount < 25) {
        return false;
    }
    int startValue = 0;
    if (!QC1DCode128MatchStart(runs, &startValue)) {
        return false;
    }
    double startError = QC1DCode128PatternError(runs, QC1DCode128Patterns[startValue]);
    int maxSymbols = (runCount - 7) / 6;
    if (maxSymbols > 64) {
        maxSymbols = 64;
    }
    if (maxSymbols < 3) {
        return false;
    }
    // 每个数据位置保留误差最小的前若干个候选，后续用校验位约束挑选组合。
    int candidates[64][4];
    double candidateError[64][4];
    int candidateCount[64];
    for (int pos = 1; pos < maxSymbols; pos++) {
        int offset = pos * 6;
        if (offset + 6 > runCount) {
            return false;
        }
        int top[4] = {-1, -1, -1, -1};
        double errs[4] = {1e9, 1e9, 1e9, 1e9};
        for (int value = 0; value <= 102; value++) {
            double e = QC1DCode128PatternError(runs + offset, QC1DCode128Patterns[value]);
            for (int k = 0; k < 4; k++) {
                if (e < errs[k]) {
                    for (int m = 3; m > k; m--) {
                        errs[m] = errs[m - 1];
                        top[m] = top[m - 1];
                    }
                    errs[k] = e;
                    top[k] = value;
                    break;
                }
            }
        }
        int keep = 0;
        for (int k = 0; k < 4; k++) {
            if (top[k] < 0 || errs[k] > 0.85) {
                break;
            }
            if (k > 0 && errs[k] > errs[0] + 0.38) {
                break;
            }
            candidates[pos][keep] = top[k];
            candidateError[pos][keep] = errs[k];
            keep++;
        }
        if (keep == 0) {
            return false;
        }
        candidateCount[pos] = keep;
    }

    const int KEEP = 4;
    const int MAX_SOLUTIONS = 12;
    int bestLength = 0;
    int bestSymbols[64];
    double bestAverage = 1e9;
    double bestPixel = 1e9;
    bool found = false;
    for (int length = 3; length <= maxSymbols; length++) {
        int stopOffset = length * 6;
        if (stopOffset + 7 > runCount) {
            break;
        }
        // stop 之后只允许极少量的静区段，防止把条码前缀误当成完整短码。
        if (runCount - (stopOffset + 7) > 12) {
            continue;
        }
        double stopError = QC1DCode128PatternError(runs + stopOffset, QC1DCode128Patterns[106]);
        if (stopError > 0.62) {
            continue;
        }
        double curCost[103][4];
        unsigned char curPath[103][4][64];
        int curCnt[103];
        double nextCost[103][4];
        unsigned char nextPath[103][4][64];
        int nextCnt[103];
        for (int r = 0; r < 103; r++) {
            curCnt[r] = 0;
            for (int k = 0; k < KEEP; k++) {
                curCost[r][k] = 1e9;
            }
        }
        curCost[0][0] = 0.0;
        curCnt[0] = 1;
        for (int pos = 1; pos <= length - 2; pos++) {
            for (int r = 0; r < 103; r++) {
                nextCnt[r] = 0;
                for (int k = 0; k < KEEP; k++) {
                    nextCost[r][k] = 1e9;
                }
            }
            int count = candidateCount[pos];
            for (int r = 0; r < 103; r++) {
                for (int rank = 0; rank < curCnt[r]; rank++) {
                    for (int k = 0; k < count; k++) {
                        int value = candidates[pos][k];
                        int nr = (r + pos * value) % 103;
                        double cost = curCost[r][rank] + candidateError[pos][k];
                        int slot = -1;
                        for (int s = 0; s < KEEP; s++) {
                            if (cost < nextCost[nr][s]) {
                                slot = s;
                                break;
                            }
                        }
                        if (slot < 0) {
                            continue;
                        }
                        int last = nextCnt[nr] < KEEP ? nextCnt[nr] : KEEP - 1;
                        for (int m = last; m > slot; m--) {
                            nextCost[nr][m] = nextCost[nr][m - 1];
                            memcpy(nextPath[nr][m], nextPath[nr][m - 1],
                                   (size_t)pos);
                        }
                        nextCost[nr][slot] = cost;
                        if (pos > 1) {
                            memcpy(nextPath[nr][slot], curPath[r][rank],
                                   (size_t)(pos - 1));
                        }
                        nextPath[nr][slot][pos - 1] = (unsigned char)value;
                        if (nextCnt[nr] < KEEP) {
                            nextCnt[nr]++;
                        }
                    }
                }
            }
            for (int r = 0; r < 103; r++) {
                curCnt[r] = nextCnt[r];
                for (int k = 0; k < KEEP; k++) {
                    curCost[r][k] = nextCost[r][k];
                    if (nextCnt[r] > k) {
                        memcpy(curPath[r][k], nextPath[r][k], (size_t)(pos > 0 ? pos : 0));
                    }
                }
            }
        }
        int checkPos = length - 1;
        int checkOffset = checkPos * 6;
        double checkError[103];
        for (int value = 0; value <= 102; value++) {
            checkError[value] = QC1DCode128PatternError(runs + checkOffset,
                                                        QC1DCode128Patterns[value]);
        }
        int solR[12];
        int solRank[12];
        int solCheck[12];
        double solCost[12];
        for (int s = 0; s < MAX_SOLUTIONS; s++) {
            solCost[s] = 1e9;
            solR[s] = -1;
            solRank[s] = -1;
            solCheck[s] = 0;
        }
        int solCount = 0;
        for (int r = 0; r < 103; r++) {
            int checkValue = (startValue % 103 + r) % 103;
            for (int rank = 0; rank < curCnt[r]; rank++) {
                double total = startError + curCost[r][rank] + checkError[checkValue] + stopError;
                int slot = -1;
                for (int s = 0; s < MAX_SOLUTIONS; s++) {
                    if (total < solCost[s]) {
                        slot = s;
                        break;
                    }
                }
                if (slot < 0) {
                    continue;
                }
                int last = solCount < MAX_SOLUTIONS ? solCount : MAX_SOLUTIONS - 1;
                for (int m = last; m > slot; m--) {
                    solCost[m] = solCost[m - 1];
                    solR[m] = solR[m - 1];
                    solRank[m] = solRank[m - 1];
                    solCheck[m] = solCheck[m - 1];
                }
                solCost[slot] = total;
                solR[slot] = r;
                solRank[slot] = rank;
                solCheck[slot] = checkValue;
                if (solCount < MAX_SOLUTIONS) {
                    solCount++;
                }
            }
        }
        for (int si = 0; si < solCount; si++) {
            double average = solCost[si] / (double)(length + 1);
            if (average > 0.32) {
                continue;
            }
            int symbols[64];
            symbols[0] = startValue;
            for (int i = 0; i < length - 2; i++) {
                symbols[1 + i] = (int)curPath[solR[si]][solRank[si]][i];
            }
            symbols[length - 1] = solCheck[si];
            char decoded[QC1D_CODE128_MAX_TEXT + 1];
            if (!QC1DCode128DecodeSymbols(symbols, length, decoded, (int)sizeof(decoded)) ||
                strlen(decoded) < 6) {
                continue;
            }
            double pixelError = 1e9;
            if (lines && lineCount > 0 && lineLength > 0) {
                double totalModules = 11.0 * (double)length + 13.0;
                double moduleWidth = 0.0;
                if (endX > startX + 2.0) {
                    moduleWidth = (endX - startX) / totalModules;
                } else {
                    int widthSum16 = 0;
                    for (int i = 0; i < length * 6 + 7 && i < runCount; i++) {
                        widthSum16 += runs[i];
                    }
                    moduleWidth = ((double)widthSum16 / 16.0) / totalModules;
                }
                double sumError = 0.0;
                int validLines = 0;
                for (int li = 0; li < lineCount; li++) {
                    if (!lines[li]) {
                        continue;
                    }
                    double e = QC1DCode128PixelFitError(symbols, length, lines[li],
                                                        lineLength, startX, moduleWidth);
                    if (e < 1e8) {
                        sumError += e;
                        validLines++;
                    }
                }
                if (validLines > 0) {
                    pixelError = sumError / (double)validLines;
                }
            }
            if (lines && pixelError < 1e8) {
                if (!found || pixelError < bestPixel) {
                    found = true;
                    bestPixel = pixelError;
                    bestAverage = average;
                    bestLength = length;
                    memcpy(bestSymbols, symbols, sizeof(int) * (size_t)length);
                }
            } else if (!found || average < bestAverage) {
                found = true;
                bestAverage = average;
                bestPixel = pixelError;
                bestLength = length;
                memcpy(bestSymbols, symbols, sizeof(int) * (size_t)length);
            }
        }
    }
    if (!found || bestLength < 3) {
        return false;
    }
    if (!QC1DCode128DecodeSymbols(bestSymbols, bestLength, outText, outCapacity)) {
        return false;
    }
    if (outScore) {
        *outScore = bestPixel < 1e8 ? bestPixel : bestAverage;
    }
    if (outSymbols && outCount) {
        for (int i = 0; i < bestLength; i++) {
            outSymbols[i] = bestSymbols[i];
        }
        *outCount = bestLength;
    }
    return true;
}

static inline bool QC1DDecodeCode128RunsLenientPixelFull(const int *runs, int runCount,
                                                         const uint8_t *line, int lineLength,
                                                         double startX,
                                                         char *outText, int outCapacity,
                                                         double *outScore, int *outSymbols,
                                                         int *outCount) {
    const uint8_t *lines[1];
    lines[0] = line;
    return QC1DDecodeCode128RunsLenientPixelLinesFull(runs, runCount, line ? lines : NULL,
                                                     line ? 1 : 0, lineLength, startX, 0.0,
                                                     outText, outCapacity, outScore,
                                                     outSymbols, outCount);
}

static inline bool QC1DDecodeCode128RunsLenientFull(const int *runs, int runCount,
                                                    char *outText, int outCapacity,
                                                    double *outScore, int *outSymbols,
                                                    int *outCount) {
    return QC1DDecodeCode128RunsLenientPixelFull(runs, runCount, NULL, 0, 0.0, outText,
                                                 outCapacity, outScore, outSymbols, outCount);
}

/// 宽松解码并返回命中的符号序列与评分。
/// @param runs 条空宽度数组。
/// @param runCount 可用段数。
/// @param outText 输出文本缓冲。
/// @param outCapacity 输出缓冲容量。
/// @param outScore 输出平均误差评分；可为 NULL。
/// @param outSymbols 输出符号序列；可为 NULL。
/// @param outCount 输出符号数量；可为 NULL。
/// @return 成功解码返回 true。
static inline bool QC1DDecodeCode128RunsLenientSymbols(const int *runs, int runCount,
                                                       char *outText, int outCapacity,
                                                       double *outScore, int *outSymbols,
                                                       int *outCount) {
    return QC1DDecodeCode128RunsLenientFull(runs, runCount, outText, outCapacity, outScore,
                                            outSymbols, outCount);
}

/// 宽松解码并返回误差评分。
/// @param runs 条空宽度数组。
/// @param runCount 可用段数。
/// @param outText 输出文本缓冲。
/// @param outCapacity 输出缓冲容量。
/// @param outScore 输出平均误差评分；可为 NULL。
/// @return 成功解码返回 true。
static inline bool QC1DDecodeCode128RunsLenientEx(const int *runs, int runCount,
                                                  char *outText, int outCapacity,
                                                  double *outScore) {
    return QC1DDecodeCode128RunsLenientFull(runs, runCount, outText, outCapacity, outScore,
                                            NULL, NULL);
}

/// 宽松解码的便捷封装，不返回误差评分。
/// @param runs 条空宽度数组。
/// @param runCount 可用段数。
/// @param outText 输出文本缓冲。
/// @param outCapacity 输出缓冲容量。
/// @return 成功解码返回 true。
static inline bool QC1DDecodeCode128RunsLenient(const int *runs, int runCount,
                                                char *outText, int outCapacity) {
    return QC1DDecodeCode128RunsLenientEx(runs, runCount, outText, outCapacity, NULL);
}

#endif /* QC1DCODE128_H */
