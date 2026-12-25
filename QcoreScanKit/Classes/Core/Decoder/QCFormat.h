//
//  QCFormat.h
//  QCore
//
//  QR 格式信息（15 位 BCH(15,5) + 掩码 0x5412）编解码实现入口。
//  公开接口声明于 QCDecoder.h，实现位于 QCFormat.m。
//

#import "QCDecoderInternal.h"

// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

static const uint16_t QCFormatMask = 0x5412;
static const uint16_t QCFormatBCHPoly = 0x537;

QCFormatEntry QCFormatTable[32];

/// QCEncodeFormatBCH：二维码解码相关计算。
/// @param data 输入数据。
/// @return 返回计算结果。
static inline uint16_t QCEncodeFormatBCH(uint16_t data) {
    uint16_t v = (uint16_t)(data << 10);
    for (int i = 4; i >= 0; i--) {
        if ((v & (1u << (i + 10))) != 0) {
            v ^= (uint16_t)(QCFormatBCHPoly << i);
        }
    }
    return (uint16_t)((data << 10) | v);
}

__attribute__((constructor)) static void QCFormatInitTable(void) {
    int idx = 0;
    for (int ec = 0; ec < 4; ec++) {
        const char *name = QCECLevelName(ec);
        for (int mask = 0; mask < 8; mask++) {
            uint16_t data = (uint16_t)((ec << 3) | mask);
            uint16_t unmasked = QCEncodeFormatBCH(data);
            QCFormatEntry e;
            e.ecLevel = ec;
            e.ecName = name;
            e.mask = mask;
            e.unmasked = unmasked;
            e.masked = (uint16_t)(unmasked ^ QCFormatMask);
            QCFormatTable[idx++] = e;
        }
    }
}

const char *QCECLevelName(int ec) {
    switch (ec) {
        case QCECLevelL: return "L";
        case QCECLevelM: return "M";
        case QCECLevelQ: return "Q";
        case QCECLevelH: return "H";
        default: return "";
    }
}

/// QCDecodeFormatInformation：二维码解码相关计算。
/// @param bits1 第一份 15 位格式信息比特拷贝。
/// @param bits2 第二份 15 位格式信息比特拷贝。
/// @param outInfo 解析出的格式信息输出结构体指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCDecodeFormatInformation(uint16_t bits1, uint16_t bits2, QCFormatInfo *outInfo) {
    uint16_t b1 = (uint16_t)(bits1 & 0x7FFF);
    uint16_t b2 = (uint16_t)(bits2 & 0x7FFF);

    int bestDist = 16;
    QCFormatInfo best = {0, 0, 0};
    BOOL found = NO;

    for (int i = 0; i < 32; i++) {
        const QCFormatEntry *entry = &QCFormatTable[i];
        if (b1 == entry->masked || b2 == entry->masked || b1 == entry->unmasked || b2 == entry->unmasked) {
            if (outInfo) {
                outInfo->ecLevel = entry->ecLevel;
                outInfo->mask = entry->mask;
                outInfo->hammingDist = 0;
            }
            return YES;
        }

        int d = QCOnesCount16((uint16_t)(b1 ^ entry->masked));
        int d2 = QCOnesCount16((uint16_t)(b2 ^ entry->masked));
        if (d2 < d) { d = d2; }
        int d1u = QCOnesCount16((uint16_t)(b1 ^ entry->unmasked));
        if (d1u < d) { d = d1u; }
        int d2u = QCOnesCount16((uint16_t)(b2 ^ entry->unmasked));
        if (d2u < d) { d = d2u; }

        if (d < bestDist) {
            bestDist = d;
            best.ecLevel = entry->ecLevel;
            best.mask = entry->mask;
            best.hammingDist = d;
            found = YES;
        }
    }

    if (found && bestDist <= 3) {
        if (outInfo) { *outInfo = best; }
        return YES;
    }
    return NO;
}

/// QCCandidateFormats：二维码解码相关计算。
/// @param bits1 第一份 15 位格式信息比特拷贝。
/// @param bits2 第二份 15 位格式信息比特拷贝。
/// @param limit 最多返回的候选格式数量。
/// @param outCandidates 候选格式输出数组。
/// @return 返回计算结果。
int QCCandidateFormats(uint16_t bits1, uint16_t bits2, int limit, QCFormatInfo *outCandidates) {
    uint16_t b1 = (uint16_t)(bits1 & 0x7FFF);
    uint16_t b2 = (uint16_t)(bits2 & 0x7FFF);

    QCFormatInfo cands[32];
    for (int i = 0; i < 32; i++) {
        const QCFormatEntry *entry = &QCFormatTable[i];
        int d = QCOnesCount16((uint16_t)(b1 ^ entry->masked));
        int d2 = QCOnesCount16((uint16_t)(b2 ^ entry->masked));
        if (d2 < d) { d = d2; }
        int du = QCOnesCount16((uint16_t)(b1 ^ entry->unmasked));
        int d2u = QCOnesCount16((uint16_t)(b2 ^ entry->unmasked));
        if (d2u < du) { du = d2u; }
        if (du <= 3 && du < d) { d = du; }
        cands[i].ecLevel = entry->ecLevel;
        cands[i].mask = entry->mask;
        cands[i].hammingDist = d;
    }

    // 稳定排序：距离、ecLevel、mask（原始顺序已按 ecLevel/mask 升序，插入排序保持稳定）。
    for (int i = 1; i < 32; i++) {
        QCFormatInfo key = cands[i];
        int j = i - 1;
        while (j >= 0) {
            QCFormatInfo *a = &cands[j];
            BOOL greater = (a->hammingDist > key.hammingDist) ||
                           (a->hammingDist == key.hammingDist && a->ecLevel > key.ecLevel) ||
                           (a->hammingDist == key.hammingDist && a->ecLevel == key.ecLevel && a->mask > key.mask);
            if (!greater) { break; }
            cands[j + 1] = *a;
            j--;
        }
        cands[j + 1] = key;
    }

    int n = 32;
    if (limit > 0 && limit < n) { n = limit; }
    for (int i = 0; i < n; i++) {
        outCandidates[i] = cands[i];
    }
    return n;
}
