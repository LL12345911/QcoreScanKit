//
//  QC1DEAN.h
//  QcoreScanKit
//
//  EAN-13 / UPC-A 一维码条空宽度解码（header-only 纯 C 实现）
//  输入为从起始 guard 的 bar 开始的交替条空宽度数组，不依赖 QR 核心。
//

#ifndef QC1DEAN_H
#define QC1DEAN_H

#include <stdbool.h>
#include <stddef.h>

/// 每个数字 4 段条空的标准宽度（L/R 码共用；G 码单独存表）。
/// 宽度按 7 模块归一化后比较，允许一定模糊与采样误差。
static const int QC1DEANLWidths[10][4] = {
    {3, 2, 1, 1}, {2, 2, 2, 1}, {2, 1, 2, 2}, {1, 4, 1, 1}, {1, 1, 3, 2},
    {1, 2, 3, 1}, {1, 1, 1, 4}, {1, 3, 1, 2}, {1, 2, 1, 3}, {3, 1, 1, 2},
};

static const int QC1DEANGWidths[10][4] = {
    {1, 1, 2, 3}, {1, 2, 2, 2}, {2, 2, 1, 2}, {1, 1, 4, 1}, {2, 3, 1, 1},
    {1, 3, 2, 1}, {4, 1, 1, 1}, {2, 1, 3, 1}, {3, 1, 2, 1}, {2, 1, 1, 3},
};

/// EAN-13 首位数字对应的 6 位奇偶模式：L 表示奇码，G 表示偶码。
static const char *const QC1DEANParityPatterns[10] = {
    "LLLLLL", "LLGLGG", "LLGGLG", "LLGGGL", "LGLLGG",
    "LGGLLG", "LGGGLL", "LGLGLG", "LGLGGL", "LGGLGL",
};

/// EAN-5 附加码 5 位数字对应的 L/G 奇偶模式。
static const char *const QC1DEANAddon5Parity[10] = {
    "GGLLL", "GLGLL", "GLLGL", "GLLLG", "LGGLL",
    "LLGGL", "LLLGG", "LGLGL", "LGLLG", "LLGLG",
};

/// 比较 4 段实测宽度与 7 模块标准宽度的归一化误差。
/// @param widths 4 段宽度；必须为正数。
/// @param expected 4 段标准宽度。
/// @return 返回平均绝对误差（单位：模块）；越小越匹配。
static inline double QC1DEANWidthError(const int *widths, const int *expected) {
    double total = 0.0;
    for (int i = 0; i < 4; i++) {
        total += (double)widths[i];
    }
    if (total <= 0.0) {
        return 1e9;
    }
    double scale = total / 7.0;
    double error = 0.0;
    for (int i = 0; i < 4; i++) {
        double normalized = (double)widths[i] / scale;
        double diff = normalized - (double)expected[i];
        error += diff < 0.0 ? -diff : diff;
    }
    return error / 4.0;
}

/// 在 L/G 码表中匹配左侧数字。
/// @param widths 4 段实测宽度。
/// @param outDigit 输出数字 0..9。
/// @param outIsG 输出是否为 G 码。
/// @return 匹配误差低于阈值返回 true。
static inline bool QC1DEANMatchLeftDigit(const int *widths, int *outDigit, bool *outIsG) {
    int bestDigit = -1;
    bool bestIsG = false;
    double bestError = 1e9;
    for (int digit = 0; digit < 10; digit++) {
        double errL = QC1DEANWidthError(widths, QC1DEANLWidths[digit]);
        if (errL < bestError) {
            bestError = errL;
            bestDigit = digit;
            bestIsG = false;
        }
        double errG = QC1DEANWidthError(widths, QC1DEANGWidths[digit]);
        if (errG < bestError) {
            bestError = errG;
            bestDigit = digit;
            bestIsG = true;
        }
    }
    if (bestDigit < 0 || bestError > 0.62) {
        return false;
    }
    *outDigit = bestDigit;
    *outIsG = bestIsG;
    return true;
}

/// 在 R 码宽度表中匹配右侧数字（R 与 L 条空宽度序列一致）。
/// @param widths 4 段实测宽度。
/// @param outDigit 输出数字 0..9。
/// @return 匹配误差低于阈值返回 true。
static inline bool QC1DEANMatchRightDigit(const int *widths, int *outDigit) {
    int bestDigit = -1;
    double bestError = 1e9;
    for (int digit = 0; digit < 10; digit++) {
        double err = QC1DEANWidthError(widths, QC1DEANLWidths[digit]);
        if (err < bestError) {
            bestError = err;
            bestDigit = digit;
        }
    }
    if (bestDigit < 0 || bestError > 0.62) {
        return false;
    }
    *outDigit = bestDigit;
    return true;
}

/// 校验 EAN-13 的 13 位数字校验位。
/// @param digits 13 位数字，最后一位为校验位。
/// @return 校验通过返回 true。
static inline bool QC1DEANVerifyChecksum(const int *digits) {
    int sum = 0;
    for (int i = 0; i < 12; i++) {
        int weight = ((11 - i) % 2 == 0) ? 3 : 1;
        sum += digits[i] * weight;
    }
    int expected = (10 - (sum % 10)) % 10;
    return digits[12] == expected;
}

/// 检查 guard 宽度是否近似均分且总宽符合预期模块数。
/// @param runs 段宽度起始指针。
/// @param count 段数量。
/// @param expectedModules guard 总模块数（3 或 5）。
/// @return 比例合法返回 true。
static inline bool QC1DEANCheckGuard(const int *runs, int count, int expectedModules) {
    if (count <= 0) {
        return false;
    }
    double total = 0.0;
    for (int i = 0; i < count; i++) {
        if (runs[i] <= 0) {
            return false;
        }
        total += (double)runs[i];
    }
    double average = total / (double)expectedModules;
    if (average <= 0.0) {
        return false;
    }
    for (int i = 0; i < count; i++) {
        double ratio = (double)runs[i] / average;
        if (ratio < 0.55 || ratio > 1.75) {
            return false;
        }
    }
    return true;
}

/// 解码从起始 guard bar 开始的 EAN-13 / UPC-A 条空宽度序列。
/// @param runs 条空宽度数组，条、空交替且第 0 段为 bar。
/// @param runCount 可用段数，至少 59。
/// @param outText 输出缓冲；成功写入 13 位 EAN-13 数字字符串并 NUL 结尾。
/// @param outCapacity 输出缓冲容量，至少 14。
/// @param outIsUPC 可为 NULL；输出首位是否为 0（即物理条码可视为 UPC-A）。
/// @return 成功解码且校验通过返回 true；失败返回 false。
static inline bool QC1DDecodeEANRuns(const int *runs, int runCount,
                                     char *outText, int outCapacity, bool *outIsUPC) {
    if (!runs || !outText || outCapacity < 14 || runCount < 59) {
        return false;
    }
    for (int i = 0; i < 59; i++) {
        if (runs[i] <= 0) {
            return false;
        }
    }
    if (!QC1DEANCheckGuard(runs, 3, 3) ||
        !QC1DEANCheckGuard(runs + 27, 5, 5) ||
        !QC1DEANCheckGuard(runs + 56, 3, 3)) {
        return false;
    }

    // 以起始 guard 估计全局模块宽度，并限制各段总宽在合理范围，过滤纹理误匹配。
    double module = ((double)runs[0] + runs[1] + runs[2]) / 3.0;
    if (module <= 0.0) {
        return false;
    }
    int digits[13];
    char parity[7];
    parity[6] = '\0';

    for (int left = 0; left < 6; left++) {
        const int *w = runs + 3 + left * 4;
        double sum = (double)w[0] + w[1] + w[2] + w[3];
        if (sum < module * 4.5 || sum > module * 9.5) {
            return false;
        }
        int digit = 0;
        bool isG = false;
        if (!QC1DEANMatchLeftDigit(w, &digit, &isG)) {
            return false;
        }
        digits[left + 1] = digit;
        parity[left] = isG ? 'G' : 'L';
    }

    int firstDigit = -1;
    for (int candidate = 0; candidate < 10; candidate++) {
        bool match = true;
        for (int i = 0; i < 6; i++) {
            if (parity[i] != QC1DEANParityPatterns[candidate][i]) {
                match = false;
                break;
            }
        }
        if (match) {
            firstDigit = candidate;
            break;
        }
    }
    if (firstDigit < 0) {
        return false;
    }
    digits[0] = firstDigit;

    for (int right = 0; right < 6; right++) {
        const int *w = runs + 32 + right * 4;
        double sum = (double)w[0] + w[1] + w[2] + w[3];
        if (sum < module * 4.5 || sum > module * 9.5) {
            return false;
        }
        int digit = 0;
        if (!QC1DEANMatchRightDigit(w, &digit)) {
            return false;
        }
        digits[right + 7] = digit;
    }

    if (!QC1DEANVerifyChecksum(digits)) {
        return false;
    }
    for (int i = 0; i < 13; i++) {
        outText[i] = (char)('0' + digits[i]);
    }
    outText[13] = '\0';
    if (outIsUPC) {
        *outIsUPC = (digits[0] == 0);
    }
    return true;
}

/// 按指定位数解析 EAN-2 / EAN-5 附加码条空序列。
/// @param runs 附加码条空宽度数组，第 0 段为起始符 bar。
/// @param runCount 可用段数。
/// @param module 主码估计的模块像素宽度。
/// @param digitCount 2 或 5。
/// @param outText 输出数字文本缓冲。
/// @param outCapacity 输出缓冲容量，至少 digitCount + 1。
/// @return 结构、奇偶模式与静区均合法时返回 true。
static inline bool QC1DDecodeEANAddonCount(const int *runs, int runCount, double module,
                                           int digitCount, char *outText, int outCapacity) {
    if (!runs || !outText || module <= 0.0 || (digitCount != 2 && digitCount != 5) ||
        outCapacity < digitCount + 1) {
        return false;
    }
    int neededRuns = 5 * digitCount + 3;
    if (runCount < neededRuns) {
        return false;
    }
    // 附加码起始符固定为 1011：narrow bar、narrow space、wide bar。
    double startBar = (double)runs[0];
    double startSpace = (double)runs[1];
    double startWideBar = (double)runs[2];
    if (startBar < module * 0.35 || startBar > module * 2.1 ||
        startSpace < module * 0.35 || startSpace > module * 2.1 ||
        startWideBar < module * 1.2 || startWideBar > module * 3.4) {
        return false;
    }
    int digits[5];
    char parity[6];
    parity[5] = '\0';
    int position = 3;
    for (int i = 0; i < digitCount; i++) {
        if (i > 0) {
            if (runs[position] < module * 0.35 || runs[position] > module * 2.1 ||
                runs[position + 1] < module * 0.35 || runs[position + 1] > module * 2.1) {
                return false;
            }
            position += 2;
        }
        if (position + 4 > runCount) {
            return false;
        }
        const int *w = runs + position;
        double sum = (double)w[0] + w[1] + w[2] + w[3];
        if (sum < module * 4.2 || sum > module * 9.8) {
            return false;
        }
        int digit = 0;
        bool isG = false;
        if (!QC1DEANMatchLeftDigit(w, &digit, &isG)) {
            return false;
        }
        digits[i] = digit;
        if (digitCount == 5) {
            parity[i] = isG ? 'G' : 'L';
        } else if (i == 0) {
            parity[0] = isG ? 'G' : 'L';
        } else {
            parity[1] = isG ? 'G' : 'L';
        }
        position += 4;
    }
    // 末尾必须是白色静区；EAN-2 前缀匹配到 EAN-5 时这里只有 1 模块间隔，会在此被拒绝。
    if (position < runCount && (double)runs[position] < module * 1.8) {
        return false;
    }
    int value = -1;
    if (digitCount == 2) {
        if (parity[0] == 'L' && parity[1] == 'L') value = 0;
        else if (parity[0] == 'L' && parity[1] == 'G') value = 1;
        else if (parity[0] == 'G' && parity[1] == 'L') value = 2;
        else if (parity[0] == 'G' && parity[1] == 'G') value = 3;
    } else {
        for (int candidate = 0; candidate < 10; candidate++) {
            bool match = true;
            for (int i = 0; i < 5; i++) {
                if (parity[i] != QC1DEANAddon5Parity[candidate][i]) {
                    match = false;
                    break;
                }
            }
            if (match) {
                value = candidate;
                break;
            }
        }
    }
    if (value < 0) {
        return false;
    }
    for (int i = 0; i < digitCount; i++) {
        outText[i] = (char)('0' + digits[i]);
    }
    outText[digitCount] = '\0';
    return true;
}

/// 解码 EAN-13 / UPC-A 右侧的 2 位或 5 位附加码。
/// @param runs 附加码条空宽度数组，第 0 段为起始符 bar。
/// @param runCount 可用段数。
/// @param module 主码估计的模块像素宽度。
/// @param outText 输出数字文本缓冲。
/// @param outCapacity 输出缓冲容量，至少 6。
/// @param outDigitCount 可为 NULL；输出 2 或 5。
/// @return 成功解码返回 true；优先尝试 5 位以避免把长附加码截断为 2 位。
static inline bool QC1DDecodeEANAddonRuns(const int *runs, int runCount, double module,
                                          char *outText, int outCapacity,
                                          int *outDigitCount) {
    if (!runs || !outText || outCapacity < 6 || module <= 0.0) {
        return false;
    }
    if (runCount >= 31) {
        if (QC1DDecodeEANAddonCount(runs, runCount, module, 5, outText, outCapacity)) {
            if (outDigitCount) {
                *outDigitCount = 5;
            }
            return true;
        }
    }
    if (runCount >= 13 &&
        QC1DDecodeEANAddonCount(runs, runCount, module, 2, outText, outCapacity)) {
        if (outDigitCount) {
            *outDigitCount = 2;
        }
        return true;
    }
    return false;
}

#endif /* QC1DEAN_H */