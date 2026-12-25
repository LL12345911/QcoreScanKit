//
//  QCVersion.h
//  QCore
//
//  QR 版本信息（Golay(18,6)）、对齐图案中心、功能区掩码与码字提取实现入口。
//  公开接口声明于 QCDecoder.h，实现位于 QCVersion.m。
//

#import "QCDecoderInternal.h"
#import <dispatch/dispatch.h>

// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

static const uint32_t QCVERSION_GOLAY_POLY = 0x1F25;

typedef struct {
    int version;
    int count;
    int centers[8];
} QCAlignmentRow;

static const QCAlignmentRow kAlignmentCenters[41] = {
    {0, 0, {0}},
    {1, 0, {0}},
    {2, 2, {6, 18}},
    {3, 2, {6, 22}},
    {4, 2, {6, 26}},
    {5, 2, {6, 30}},
    {6, 2, {6, 34}},
    {7, 3, {6, 22, 38}},
    {8, 3, {6, 24, 42}},
    {9, 3, {6, 26, 46}},
    {10, 3, {6, 28, 50}},
    {11, 3, {6, 30, 54}},
    {12, 3, {6, 32, 58}},
    {13, 3, {6, 34, 62}},
    {14, 4, {6, 26, 46, 66}},
    {15, 4, {6, 26, 48, 70}},
    {16, 4, {6, 26, 50, 74}},
    {17, 4, {6, 30, 54, 78}},
    {18, 4, {6, 30, 56, 82}},
    {19, 4, {6, 30, 58, 86}},
    {20, 4, {6, 34, 62, 90}},
    {21, 5, {6, 28, 50, 72, 94}},
    {22, 5, {6, 26, 50, 74, 98}},
    {23, 5, {6, 30, 54, 78, 102}},
    {24, 5, {6, 28, 54, 80, 106}},
    {25, 5, {6, 32, 58, 84, 110}},
    {26, 5, {6, 30, 58, 86, 114}},
    {27, 5, {6, 34, 62, 90, 118}},
    {28, 6, {6, 26, 50, 74, 98, 122}},
    {29, 6, {6, 30, 54, 78, 102, 126}},
    {30, 6, {6, 26, 52, 78, 104, 130}},
    {31, 6, {6, 30, 56, 82, 108, 134}},
    {32, 6, {6, 34, 60, 86, 112, 138}},
    {33, 6, {6, 30, 58, 86, 114, 142}},
    {34, 6, {6, 34, 62, 90, 118, 146}},
    {35, 7, {6, 30, 54, 78, 102, 126, 150}},
    {36, 7, {6, 24, 50, 76, 102, 128, 154}},
    {37, 7, {6, 28, 54, 80, 106, 132, 158}},
    {38, 7, {6, 32, 58, 84, 110, 136, 162}},
    {39, 7, {6, 26, 54, 82, 110, 138, 166}},
    {40, 7, {6, 30, 58, 86, 114, 142, 170}},
};

/// QCDimensionForVersion：二维码解码相关计算。
/// @param version 二维码版本号（1..40）。
/// @return 返回计算结果。
int QCDimensionForVersion(int version) {
    if (version < 1 || version > 40) { return 0; }
    return 17 + 4 * version;
}

const int *QCAlignmentPatternCenters(int version, int *outCount) {
    if (version < 1 || version > 40) { return NULL; }
    if (kAlignmentCenters[version].count == 0) {
        if (outCount) { *outCount = 0; }
        return NULL;
    }
    if (outCount) { *outCount = kAlignmentCenters[version].count; }
    return kAlignmentCenters[version].centers;
}

/// QCEncodeVersionGolay：二维码解码相关计算。
/// @param version 二维码版本号（1..40）。
/// @return 返回计算结果。
static inline uint32_t QCEncodeVersionGolay(int version) {
    uint32_t v = (uint32_t)version << 12;
    uint32_t rem = v;
    for (int i = 5; i >= 0; i--) {
        if ((rem & (1u << (i + 12))) != 0) {
            rem ^= QCVERSION_GOLAY_POLY << i;
        }
    }
    return v | rem;
}

static uint32_t kVersionGolayCodes[41];
static dispatch_once_t kVersionGolayOnce;

/// QCEnsureVersionGolayCodes：二维码解码相关计算。
static inline void QCEnsureVersionGolayCodes(void) {
    dispatch_once(&kVersionGolayOnce, ^{
        for (int v = 7; v <= 40; v++) {
            kVersionGolayCodes[v] = QCEncodeVersionGolay(v);
        }
    });
}

/// QCVersionGolayCode：二维码解码相关计算。
/// @param version 二维码版本号（1..40）。
/// @return 返回计算结果。
uint32_t QCVersionGolayCode(int version) {
    QCEnsureVersionGolayCodes();
    if (version < 0 || version > 40) { return 0; }
    return kVersionGolayCodes[version];
}

/// QCDecodeVersionInformation：二维码解码相关计算。
/// @param bits1 第一份 18 位版本信息比特拷贝。
/// @param bits2 第二份 18 位版本信息比特拷贝。
/// @param outVersion 解析出的二维码版本号输出指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCDecodeVersionInformation(uint32_t bits1, uint32_t bits2, int *outVersion) {
    QCEnsureVersionGolayCodes();
    uint32_t b1 = bits1 & 0x3FFFF;
    uint32_t b2 = bits2 & 0x3FFFF;

    int bestDist = 19;
    int bestVer = 0;
    for (int v = 7; v <= 40; v++) {
        uint32_t code = kVersionGolayCodes[v];
        if (b1 == code || b2 == code) {
            if (outVersion) { *outVersion = v; }
            return YES;
        }
        int d = QCOnesCount32(b1 ^ code);
        int d2 = QCOnesCount32(b2 ^ code);
        if (d2 < d) { d = d2; }
        if (d < bestDist) {
            bestDist = d;
            bestVer = v;
        }
    }
    if (bestDist <= 3) {
        if (outVersion) { *outVersion = bestVer; }
        return YES;
    }
    return NO;
}

/// QCApplyDataMask：二维码解码相关计算。
/// @param mask 掩码编号。
/// @param r 半径或行索引。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCApplyDataMask(int mask, int r, int c) {
    switch (mask) {
        case 0: return (r + c) % 2 == 0;
        case 1: return r % 2 == 0;
        case 2: return c % 3 == 0;
        case 3: return (r + c) % 3 == 0;
        case 4: return (r / 2 + c / 3) % 2 == 0;
        case 5: return (r * c) % 2 + (r * c) % 3 == 0;
        case 6: return ((r * c) % 2 + (r * c) % 3) % 2 == 0;
        case 7: return ((r + c) % 2 + (r * c) % 3) % 2 == 0;
        default: return NO;
    }
}

/// 构建 dim x dim 功能区掩码（true = 非数据模块）。
/// @param version 二维码版本号（1..40）。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param mask 掩码编号。
static inline void QCBuildRawFunctionMask(int version, int dim, bool *mask) {
    memset(mask, 0, (size_t)(dim * dim));

    // markRect(r0, c0, h, w)
    for (int r = 0; r < 9; r++) {
        for (int c = 0; c < 9; c++) { mask[r * dim + c] = true; }
    }
    for (int r = 0; r < 9; r++) {
        for (int c = dim - 8; c < dim; c++) { mask[r * dim + c] = true; }
    }
    for (int r = dim - 8; r < dim; r++) {
        for (int c = 0; c < 9; c++) { mask[r * dim + c] = true; }
    }

    // 定时图案（第 6 行与第 6 列）
    for (int i = 8; i < dim - 8; i++) {
        mask[6 * dim + i] = true;
        mask[i * dim + 6] = true;
    }

    // 对齐图案（5x5），跳过三个定位图案占用的角
    const QCAlignmentRow *row = &kAlignmentCenters[version];
    int k = row->count;
    for (int i = 0; i < k; i++) {
        int cy = row->centers[i];
        for (int j = 0; j < k; j++) {
            int cx = row->centers[j];
            if ((i == 0 && j == 0) || (i == 0 && j == k - 1) || (i == k - 1 && j == 0)) {
                continue;
            }
            for (int r = cy - 2; r < cy + 3; r++) {
                for (int c = cx - 2; c < cx + 3; c++) {
                    mask[r * dim + c] = true;
                }
            }
        }
    }

    // 版本信息块（>= 7）
    if (version >= 7) {
        for (int r = 0; r < 6; r++) {
            for (int c = dim - 11; c < dim - 8; c++) { mask[r * dim + c] = true; }
        }
        for (int r = dim - 11; r < dim - 8; r++) {
            for (int c = 0; c < 6; c++) { mask[r * dim + c] = true; }
        }
    }
}

static QCVersionLayout *kVersionLayoutCache[41];
static dispatch_once_t kVersionLayoutOnce[41];

const QCVersionLayout *QCGetVersionLayout(int version) {
    if (version < 1 || version > 40) { return NULL; }
    dispatch_once(&kVersionLayoutOnce[version], ^{
        int dim = 17 + 4 * version;
        bool *fnMask = (bool *)calloc((size_t)(dim * dim), sizeof(bool));
        int totalCodewords = QCECBlocks[version][QCECLevelL].totalCodewords;
        uint8_t (*bitCoords)[8][2] = (uint8_t (*)[8][2])calloc((size_t)totalCodewords, sizeof(*bitCoords));
        if (!fnMask || !bitCoords) {
            free(fnMask);
            free(bitCoords);
            return;
        }
        QCBuildRawFunctionMask(version, dim, fnMask);
        int count = 0;
        int bitCount = 0;
        uint8_t cur[8][2];
        BOOL readingUp = YES;
        BOOL done = NO;

        for (int col = dim - 1; col > 0 && !done; col -= 2) {
            if (col == 6) { col--; }
            for (int i = 0; i < dim && !done; i++) {
                int r = readingUp ? (dim - 1 - i) : i;
                for (int cOffset = 0; cOffset < 2; cOffset++) {
                    int c = col - cOffset;
                    if (fnMask[r * dim + c]) { continue; }
                    cur[bitCount][0] = (uint8_t)r;
                    cur[bitCount][1] = (uint8_t)c;
                    bitCount++;
                    if (bitCount == 8) {
                        memcpy(bitCoords[count], cur, sizeof(cur));
                        count++;
                        if (count == totalCodewords) {
                            done = YES;
                            break;
                        }
                        bitCount = 0;
                    }
                }
            }
            readingUp = !readingUp;
        }

        uint8_t *maskXor = (uint8_t *)calloc((size_t)(8 * totalCodewords), 1);
        if (!maskXor) {
            free(fnMask);
            free(bitCoords);
            return;
        }
        for (int m = 0; m < 8; m++) {
            uint8_t *xorSlice = maskXor + (size_t)m * (size_t)totalCodewords;
            for (int cw = 0; cw < totalCodewords; cw++) {
                uint8_t x = 0;
                for (int b = 0; b < 8; b++) {
                    x = (uint8_t)(x << 1);
                    if (QCApplyDataMask(m, (int)bitCoords[cw][b][0], (int)bitCoords[cw][b][1])) {
                        x |= 1;
                    }
                }
                xorSlice[cw] = x;
            }
        }

        QCVersionLayout *layout = (QCVersionLayout *)calloc(1, sizeof(QCVersionLayout));
        if (!layout) {
            free(fnMask);
            free(bitCoords);
            free(maskXor);
            return;
        }
        layout->fnMask = fnMask;
        layout->dim = dim;
        layout->totalCodewords = totalCodewords;
        layout->bitCoords = bitCoords;
        layout->maskXor = maskXor;
        kVersionLayoutCache[version] = layout;
    });
    return kVersionLayoutCache[version];
}

/// QCBuildFunctionPatternMask：二维码解码相关计算。
/// @param version 二维码版本号（1..40）。
/// @param outMask 解析出的数据掩码编号输出指针。
/// @param outDim 二维码矩阵维度输出指针。
void QCBuildFunctionPatternMask(int version, bool *outMask, int *outDim) {
    const QCVersionLayout *layout = QCGetVersionLayout(version);
    if (layout == NULL) {
        if (outDim) { *outDim = 0; }
        return;
    }
    memcpy(outMask, layout->fnMask, (size_t)(layout->dim * layout->dim) * sizeof(bool));
    if (outDim) { *outDim = layout->dim; }
}

/// QCExtractRawCodewords：二维码解码相关计算。
/// @param bits 输入比特流或位数据。
/// @param conf 每个模块的置信度数组。
/// @param version 二维码版本号（1..40）。
/// @param outCodewords 提取出的原始码字数组输出指针。
/// @param outCwConf 码字置信度数组输出指针。
/// @param outBitPos 每个码字对应的模块坐标输出数组；可为 NULL。
/// @param outBitCount 提取的比特数量输出指针。
/// @return 返回计算结果。
int QCExtractRawCodewords(const bool *bits, const uint8_t *conf, int version,
                          uint8_t *outCodewords, uint8_t *outCwConf,
                          int (*outBitPos)[2], int *outBitCount) {
    int dim = QCDimensionForVersion(version);
    if (dim == 0) { return -1; }
    const QCVersionLayout *layout = QCGetVersionLayout(version);
    if (layout == NULL) { return -1; }
    int totalCodewords = layout->totalCodewords;

    for (int cw = 0; cw < totalCodewords; cw++) {
        uint8_t b = 0;
        uint8_t minC = 255;
        for (int i = 0; i < 8; i++) {
            int r = (int)layout->bitCoords[cw][i][0];
            int c = (int)layout->bitCoords[cw][i][1];
            b = (uint8_t)(b << 1);
            if (bits[r * dim + c]) { b |= 1; }
            if (outBitPos) {
                outBitPos[cw * 8 + i][0] = r;
                outBitPos[cw * 8 + i][1] = c;
            }
            if (conf != NULL) {
                uint8_t cv = conf[r * dim + c];
                if (cv < minC) { minC = cv; }
            }
        }
        if (outCodewords) { outCodewords[cw] = b; }
        if (outCwConf) { outCwConf[cw] = minC; }
    }
    if (outBitCount) { *outBitCount = totalCodewords; }
    return totalCodewords;
}
