//
//  QCQREncode.h
//  QCore
//
//  QR 图片编码内部实现入口：引入公开 API QCQRCodec.h，实现位于 QCQREncode.m。
//  公开函数 QCQRGenerateOptionsDefault / QCQRDecodeData / QCQRDecodeAllData /
//  QCQRCreateImage / QCQRGeneratePNGData / QCQRWritePNGDataToFile 的文档见 QCQRCodec.h。
//

#import "QCQRCodec.h"
#import "QCImage.h"
#import "QCDecoderInternal.h"
#import <ImageIO/ImageIO.h>
#import <time.h>
#import <limits.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

// 整个实现文件纳入 nullability 审计区域：内部缓冲指针默认非空，
// 明确可空的（opts/logoImage/error/失败返回值）在签名处单独标注 _Nullable。
NS_ASSUME_NONNULL_BEGIN

// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

#pragma mark - 内部类型与常量

/// 编码段模式指示符（ISO/IEC 18004）。
typedef NS_ENUM(int, QCQREncodeMode) {
    QCQREncodeModeNumeric = 0x1,
    QCQREncodeModeAlphanumeric = 0x2,
    QCQREncodeModeByte = 0x4,
    QCQREncodeModeECI = 0x7,
};

/// 动态位缓冲：按 MSB-first 写入比特，最终按字节输出。
typedef struct {
    uint8_t * _Nullable bytes;  // Init 分配、Free 后为 NULL，未初始化状态为 NULL。
    int bitLength;
    int byteCapacity;
} QCQRBitBuffer;

/// 混合分段优化后的单个数据段。
typedef struct {
    QCQREncodeMode mode;
    int startIndex;
    int count;
    int byteStart;
    int byteLength;
} QCQRSegment;

/// 二维码字母数字模式字符表（45 个字符，顺序不可变）。
static const char *const kQCQRAlnumAlphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:";

#pragma mark - 错误构造

/// 构造二维码编解码错误对象。
/// @param code 错误码。
/// @param message 错误描述文本。
/// @return 返回错误对象。
static inline NSError *QCQRCodecError(QCoreErrorCode code, NSString *message) {
    return [NSError errorWithDomain:QCoreErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

#pragma mark - 参数与容量工具

/// 将公开纠错等级映射为 decoder 内部 QCECLevel 枚举值。
/// @param level 公开纠错等级。
/// @param outValue 输出内部纠错等级值。
/// @return 映射成功返回 YES；非法等级返回 NO。
static inline BOOL QCQRMapECLevel(QCQRErrorCorrectionLevel level, int *outValue) {
    switch (level) {
        case QCQRErrorCorrectionLevelL: *outValue = QCECLevelL; return YES;
        case QCQRErrorCorrectionLevelM: *outValue = QCECLevelM; return YES;
        case QCQRErrorCorrectionLevelQ: *outValue = QCECLevelQ; return YES;
        case QCQRErrorCorrectionLevelH: *outValue = QCECLevelH; return YES;
    }
    return NO;
}

/// 返回指定模式与版本下的字符计数指示符位宽。
/// @param mode 编码段模式。
/// @param version QR 版本 1..40。
/// @return 字符计数位宽（位数）。
static inline int QCQRCharCountBits(QCQREncodeMode mode, int version) {
    int t = version <= 9 ? 0 : (version <= 26 ? 1 : 2);
    switch (mode) {
        case QCQREncodeModeNumeric: return (int[]){10, 12, 14}[t];
        case QCQREncodeModeAlphanumeric: return (int[]){9, 11, 13}[t];
        case QCQREncodeModeByte: return (int[]){8, 16, 16}[t];
        default: return 0;
    }
}

/// 返回指定版本与纠错等级的总数据码字数（不含纠错码字）。
/// @param version QR 版本 1..40。
/// @param ecValue 内部纠错等级值。
/// @return 总数据码字数。
static inline int QCQRDataCodewordCount(int version, int ecValue) {
    const QCECBlockSpec spec = QCECBlocks[version][ecValue];
    return spec.group1.count * spec.group1.dataCodewords +
           spec.group2.count * spec.group2.dataCodewords;
}

/// 返回字符在字母数字模式表中的下标；不在表中返回 -1。
/// @param c UTF-16 字符。
/// @return 下标 0..44，或 -1。
static inline int QCQRAlnumIndex(unichar c) {
    if (c > 127) { return -1; }
    for (int i = 0; kQCQRAlnumAlphabet[i] != '\0'; i++) {
        if (kQCQRAlnumAlphabet[i] == (char)c) { return i; }
    }
    return -1;
}

#pragma mark - 位缓冲

/// 初始化位缓冲。
/// @param buf 目标缓冲。
/// @param byteCapacity 可容纳字节数（额外预留 8 字节余量）。
/// @return 内存分配成功返回 YES。
static inline BOOL QCQRBitBufferInit(QCQRBitBuffer *buf, int byteCapacity) {
    memset(buf, 0, sizeof(*buf));
    int cap = byteCapacity + 8;
    buf->bytes = (uint8_t *)calloc((size_t)cap, 1);
    if (!buf->bytes) { return NO; }
    buf->byteCapacity = cap;
    buf->bitLength = 0;
    return YES;
}

/// 释放位缓冲内存。
/// @param buf 位缓冲。
static inline void QCQRBitBufferFree(QCQRBitBuffer *buf) {
    free(buf->bytes);
    buf->bytes = NULL;
    buf->bitLength = 0;
    buf->byteCapacity = 0;
}

/// 向位缓冲按 MSB-first 写入若干位。
/// @param buf 目标缓冲。
/// @param value 待写入的低位对齐数值。
/// @param bitCount 写入位数（1..32）。
/// @return 容量不足或缓冲非法返回 NO。
static inline BOOL QCQRBitBufferAppend(QCQRBitBuffer *buf, uint32_t value, int bitCount) {
    if (!buf->bytes || bitCount < 0 || bitCount > 32) { return NO; }
    int neededBytes = (buf->bitLength + bitCount + 7) / 8;
    if (neededBytes > buf->byteCapacity) { return NO; }
    for (int i = bitCount - 1; i >= 0; i--) {
        if (((value >> i) & 1u) != 0) {
            buf->bytes[buf->bitLength >> 3] |= (uint8_t)(1u << (7 - (buf->bitLength & 7)));
        }
        buf->bitLength++;
    }
    return YES;
}

#pragma mark - 数据段与 Reed-Solomon 编码

/// 判断 Unicode 码点是否为数字。
/// @param cp Unicode 码点。
/// @return 是 0..9 返回 YES。
static inline BOOL QCQRCodePointIsDigit(int cp) {
    return cp >= '0' && cp <= '9';
}

/// 返回 Unicode 码点在字母数字模式表中的下标；不适用于表外字符。
/// @param cp Unicode 码点。
/// @return 下标 0..44，或 -1。
static inline int QCQRCodePointAlnumIndex(int cp) {
    if (cp < 0 || cp > 127) { return -1; }
    return QCQRAlnumIndex((unichar)cp);
}

/// 对文本做 Numeric / Alphanumeric / Byte 最优混合分段。
/// 采用与 Nayuki QrSegmentAdvanced 相同的逆向动态规划，最小化给定版本字符计数位宽下的总比特数。
/// @param codePoints Unicode 码点数组。
/// @param utf8Lengths 每个码点对应的 UTF-8 字节数。
/// @param byteOffsets 每个码点在 UTF-8 数据中的起始偏移（长度 codePointCount + 1）。
/// @param codePointCount 码点数量。
/// @param version QR 版本 1..40。
/// @param outSegments 输出分配的分段数组（调用方 free）。
/// @param outSegmentCount 输出分段数量。
/// @return 成功返回 YES；内存不足返回 NO。
static inline BOOL QCQRBuildOptimalSegments(const int *codePoints, const int *utf8Lengths,
                                            const int *byteOffsets, int codePointCount,
                                            int version, QCQRSegment * _Nullable * _Nonnull outSegments,
                                            int *outSegmentCount) {
    if (!codePoints || !utf8Lengths || !byteOffsets || !outSegments || !outSegmentCount ||
        codePointCount <= 0) {
        return NO;
    }
    *outSegments = NULL;
    *outSegmentCount = 0;

    // 模式顺序：0=Byte，1=Alphanumeric，2=Numeric。
    int headCosts[3] = {
        (4 + QCQRCharCountBits(QCQREncodeModeByte, version)) * 6,
        (4 + QCQRCharCountBits(QCQREncodeModeAlphanumeric, version)) * 6,
        (4 + QCQRCharCountBits(QCQREncodeModeNumeric, version)) * 6,
    };
    uint8_t *charModes = (uint8_t *)malloc((size_t)codePointCount * 3u);
    QCQRSegment *segments = (QCQRSegment *)malloc((size_t)codePointCount * sizeof(QCQRSegment));
    if (!charModes || !segments) {
        free(charModes);
        free(segments);
        return NO;
    }

    int rightCosts[3] = {headCosts[0], headCosts[1], headCosts[2]};
    for (int i = codePointCount - 1; i >= 0; i--) {
        const int cp = codePoints[i];
        int leftCosts[3] = {INT_MAX, INT_MAX, INT_MAX};
        for (int rightMode = 0; rightMode < 3; rightMode++) {
            int baseCost = rightCosts[rightMode];
            if (rightMode == 0) {
                baseCost += utf8Lengths[i] * 8 * 6;
            } else if (rightMode == 1) {
                if (QCQRCodePointAlnumIndex(cp) < 0) { continue; }
                baseCost += 33; // 5.5 bit/字符，按 1/6 bit 定点。
            } else {
                if (!QCQRCodePointIsDigit(cp)) { continue; }
                baseCost += 20; // 3.33 bit/数字，按 1/6 bit 定点。
            }
            for (int leftMode = 0; leftMode < 3; leftMode++) {
                int cost = baseCost;
                if (leftMode != rightMode) {
                    cost = (cost + 5) / 6 * 6 + headCosts[leftMode];
                }
                if (cost < leftCosts[leftMode]) {
                    leftCosts[leftMode] = cost;
                    charModes[i * 3 + leftMode] = (uint8_t)rightMode;
                }
            }
        }
        rightCosts[0] = leftCosts[0];
        rightCosts[1] = leftCosts[1];
        rightCosts[2] = leftCosts[2];
    }

    int prevMode = 0;
    for (int m = 1; m < 3; m++) {
        if (rightCosts[m] < rightCosts[prevMode]) { prevMode = m; }
    }

    int segmentCount = 0;
    int runStart = 0;
    for (int i = 1; ; i++) {
        int curMode = -1;
        if (i < codePointCount) {
            curMode = (int)charModes[i * 3 + prevMode];
        }
        if (i >= codePointCount || curMode != prevMode) {
            QCQRSegment seg;
            memset(&seg, 0, sizeof(seg));
            seg.mode = prevMode == 0 ? QCQREncodeModeByte
                      : (prevMode == 1 ? QCQREncodeModeAlphanumeric : QCQREncodeModeNumeric);
            seg.startIndex = runStart;
            seg.count = i - runStart;
            seg.byteStart = byteOffsets[runStart];
            seg.byteLength = byteOffsets[i] - byteOffsets[runStart];
            segments[segmentCount++] = seg;
            if (i >= codePointCount) { break; }
            prevMode = curMode;
            runStart = i;
        }
    }
    free(charModes);
    *outSegments = segments;
    *outSegmentCount = segmentCount;
    return YES;
}

/// 计算混合分段在指定版本下的总比特数（含可选的 ECI 26 头）。
/// @param segments 分段数组。
/// @param segmentCount 分段数量。
/// @param version QR 版本 1..40。
/// @param needsECI 是否在数据段前写入 ECI 26。
/// @return 总比特数。
static inline int QCQRSegmentsBitLength(const QCQRSegment *segments, int segmentCount,
                                        int version, BOOL needsECI) {
    int bits = needsECI ? 12 : 0;
    for (int i = 0; i < segmentCount; i++) {
        const QCQRSegment *seg = &segments[i];
        int ccBits = QCQRCharCountBits(seg->mode, version);
        bits += 4 + ccBits;
        if (seg->mode == QCQREncodeModeByte) {
            bits += seg->byteLength * 8;
        } else if (seg->mode == QCQREncodeModeNumeric) {
            bits += (seg->count / 3) * 10;
            int rem = seg->count % 3;
            if (rem == 2) { bits += 7; }
            else if (rem == 1) { bits += 4; }
        } else {
            bits += (seg->count / 2) * 11 + (seg->count % 2 ? 6 : 0);
        }
    }
    return bits;
}

/// 将混合分段写入位缓冲。
/// @param buf 目标位缓冲。
/// @param segments 分段数组。
/// @param segmentCount 分段数量。
/// @param codePoints Unicode 码点数组。
/// @param utf8Bytes UTF-8 字节数组。
/// @param version QR 版本。
/// @param needsECI 是否写入 ECI 26。
/// @return 写入成功返回 YES。
static inline BOOL QCQRWriteOptimalSegments(QCQRBitBuffer *buf, const QCQRSegment *segments,
                                            int segmentCount, const int *codePoints,
                                            const uint8_t *utf8Bytes, int version,
                                            BOOL needsECI) {
    if (needsECI) {
        if (!QCQRBitBufferAppend(buf, QCQREncodeModeECI, 4)) { return NO; }
        if (!QCQRBitBufferAppend(buf, 26, 8)) { return NO; }
    }
    for (int i = 0; i < segmentCount; i++) {
        const QCQRSegment *seg = &segments[i];
        int ccBits = QCQRCharCountBits(seg->mode, version);
        if (!QCQRBitBufferAppend(buf, (uint32_t)seg->mode, 4)) { return NO; }
        uint32_t countValue = seg->mode == QCQREncodeModeByte
                                  ? (uint32_t)seg->byteLength
                                  : (uint32_t)seg->count;
        if (!QCQRBitBufferAppend(buf, countValue, ccBits)) { return NO; }
        if (seg->mode == QCQREncodeModeByte) {
            for (int j = 0; j < seg->byteLength; j++) {
                if (!QCQRBitBufferAppend(buf, utf8Bytes[seg->byteStart + j], 8)) { return NO; }
            }
        } else if (seg->mode == QCQREncodeModeNumeric) {
            int j = 0;
            while (j + 3 <= seg->count) {
                uint32_t v = (uint32_t)(codePoints[seg->startIndex + j] - '0') * 100u +
                             (uint32_t)(codePoints[seg->startIndex + j + 1] - '0') * 10u +
                             (uint32_t)(codePoints[seg->startIndex + j + 2] - '0');
                if (!QCQRBitBufferAppend(buf, v, 10)) { return NO; }
                j += 3;
            }
            int rem = seg->count - j;
            if (rem == 2) {
                uint32_t v = (uint32_t)(codePoints[seg->startIndex + j] - '0') * 10u +
                             (uint32_t)(codePoints[seg->startIndex + j + 1] - '0');
                if (!QCQRBitBufferAppend(buf, v, 7)) { return NO; }
            } else if (rem == 1) {
                if (!QCQRBitBufferAppend(buf,
                        (uint32_t)(codePoints[seg->startIndex + j] - '0'), 4)) { return NO; }
            }
        } else {
            int j = 0;
            while (j + 2 <= seg->count) {
                int a = QCQRCodePointAlnumIndex(codePoints[seg->startIndex + j]);
                int b = QCQRCodePointAlnumIndex(codePoints[seg->startIndex + j + 1]);
                if (a < 0 || b < 0) { return NO; }
                if (!QCQRBitBufferAppend(buf, (uint32_t)(a * 45 + b), 11)) { return NO; }
                j += 2;
            }
            if (j < seg->count) {
                int a = QCQRCodePointAlnumIndex(codePoints[seg->startIndex + j]);
                if (a < 0) { return NO; }
                if (!QCQRBitBufferAppend(buf, (uint32_t)a, 6)) { return NO; }
            }
        }
    }
    return YES;
}

/// 计算一组的 Reed-Solomon 纠错码字（GF(256)，生成多项式 ∏(x - α^i)）。
/// @param data 数据码字指针。
/// @param length 数据码字数量。
/// @param nEC 纠错码字数（1..30）。
/// @param outEC 输出缓冲，至少 nEC 字节。
static inline void QCQRComputeEC(const uint8_t *data, int length, int nEC, uint8_t *outEC) {
    uint8_t gen[64];
    uint8_t next[65];
    memset(gen, 0, sizeof(gen));
    gen[0] = 1;
    int genLen = 1;
    for (int i = 0; i < nEC; i++) {
        memset(next, 0, sizeof(next));
        uint8_t root = QCGFExp[i];
        for (int j = 0; j < genLen; j++) {
            next[j] ^= gen[j];
            next[j + 1] ^= QCGFMul(gen[j], root);
        }
        memcpy(gen, next, (size_t)(genLen + 1));
        genLen++;
    }

    uint8_t rem[64];
    memset(rem, 0, sizeof(rem));
    for (int i = 0; i < length; i++) {
        uint8_t factor = (uint8_t)(data[i] ^ rem[0]);
        for (int j = 0; j < nEC - 1; j++) { rem[j] = rem[j + 1]; }
        rem[nEC - 1] = 0;
        if (factor != 0) {
            for (int j = 0; j < nEC; j++) {
                rem[j] ^= QCGFMul(gen[j + 1], factor);
            }
        }
    }
    memcpy(outEC, rem, (size_t)nEC);
}

/// 将数据码字按版本分块、计算纠错并交织为最终码字序列。
/// @param payload 补齐后的数据码字（totalDataCodewords 字节）。
/// @param version QR 版本 1..40。
/// @param ecValue 内部纠错等级值。
/// @param totalDataCodewords 数据码字总数。
/// @param outTotalCodewords 输出最终码字总数（可为 NULL）。
/// @return 新分配的交织码字数组（调用方 free）；失败返回 NULL。
static inline uint8_t * _Nullable QCQRInterleaveCodewords(const uint8_t *payload, int version, int ecValue,
                                        int totalDataCodewords, int * _Nullable outTotalCodewords) {
    const QCECBlockSpec spec = QCECBlocks[version][ecValue];
    int numBlocks = spec.group1.count + spec.group2.count;
    if (numBlocks <= 0 || spec.ecPerBlock <= 0) { return NULL; }

    int maxData = spec.group1.dataCodewords;
    if (spec.group2.count > 0 && spec.group2.dataCodewords > maxData) {
        maxData = spec.group2.dataCodewords;
    }
    uint8_t *blockData = (uint8_t *)calloc((size_t)numBlocks * (size_t)maxData, 1);
    uint8_t *blockEC = (uint8_t *)calloc((size_t)numBlocks * (size_t)spec.ecPerBlock, 1);
    if (!blockData || !blockEC) {
        free(blockData);
        free(blockEC);
        return NULL;
    }

    int offset = 0;
    for (int b = 0; b < numBlocks; b++) {
        int dLen = b < spec.group1.count ? spec.group1.dataCodewords : spec.group2.dataCodewords;
        if (offset + dLen > totalDataCodewords) {
            free(blockData);
            free(blockEC);
            return NULL;
        }
        memcpy(blockData + (size_t)b * (size_t)maxData, payload + offset, (size_t)dLen);
        QCQRComputeEC(payload + offset, dLen, spec.ecPerBlock,
                      blockEC + (size_t)b * (size_t)spec.ecPerBlock);
        offset += dLen;
    }

    uint8_t *interleaved = (uint8_t *)calloc((size_t)spec.totalCodewords, 1);
    if (!interleaved) {
        free(blockData);
        free(blockEC);
        return NULL;
    }
    int idx = 0;
    for (int i = 0; i < maxData; i++) {
        for (int b = 0; b < numBlocks; b++) {
            int dLen = b < spec.group1.count ? spec.group1.dataCodewords : spec.group2.dataCodewords;
            if (i < dLen && idx < spec.totalCodewords) {
                interleaved[idx++] = blockData[(size_t)b * (size_t)maxData + (size_t)i];
            }
        }
    }
    for (int i = 0; i < spec.ecPerBlock; i++) {
        for (int b = 0; b < numBlocks; b++) {
            if (idx < spec.totalCodewords) {
                interleaved[idx++] = blockEC[(size_t)b * (size_t)spec.ecPerBlock + (size_t)i];
            }
        }
    }
    free(blockData);
    free(blockEC);
    if (idx != spec.totalCodewords) {
        free(interleaved);
        return NULL;
    }
    if (outTotalCodewords) { *outTotalCodewords = spec.totalCodewords; }
    return interleaved;
}

#pragma mark - 矩阵构造

/// 计算 15 位格式信息 BCH 码（未加掩码）。
/// @param data 5 位格式数据（3 位纠错等级 + 3 位掩码中的低 5 位组合）。
/// @return 15 位 BCH 编码。
static inline uint16_t QCQRFormatBCH(uint16_t data) {
    uint16_t v = (uint16_t)(data << 10);
    for (int i = 4; i >= 0; i--) {
        if ((v & (1u << (i + 10))) != 0) {
            v ^= (uint16_t)(0x537u << i);
        }
    }
    return (uint16_t)((data << 10) | v);
}

/// 在矩阵中绘制一个 7x7 定位图案（含白边与 3x3 黑心）。
/// @param mat 行优先矩阵。
/// @param dim 矩阵边长。
/// @param r0 图案左上角行号。
/// @param c0 图案左上角列号。
static inline void QCQRDrawFinder(bool *mat, int dim, int r0, int c0) {
    for (int dr = 0; dr < 7; dr++) {
        for (int dc = 0; dc < 7; dc++) {
            bool dark = dr == 0 || dr == 6 || dc == 0 || dc == 6 ||
                        (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4);
            mat[(r0 + dr) * dim + (c0 + dc)] = dark;
        }
    }
}

/// 构建指定掩码的 QR 模块矩阵（true = 黑）。
/// @param interleaved 交织后的完整码字序列。
/// @param totalCodewords 完整码字数。
/// @param version QR 版本 1..40。
/// @param ecValue 内部纠错等级值。
/// @param mask 掩码编号 0..7。
/// @return 新分配的 dim*dim 矩阵（调用方 free）；失败返回 NULL。
static inline bool * _Nullable QCQRBuildMatrix(const uint8_t *interleaved, int totalCodewords,
                             int version, int ecValue, int mask) {
    int dim = QCDimensionForVersion(version);
    if (dim <= 0) { return NULL; }
    const QCVersionLayout *layout = QCGetVersionLayout(version);
    if (layout == NULL || totalCodewords != layout->totalCodewords) { return NULL; }

    bool *mat = (bool *)calloc((size_t)dim * (size_t)dim, sizeof(bool));
    if (!mat) { return NULL; }

    // 1. 定位图案（左上、右上、左下），分隔符由 calloc 保持白色。
    QCQRDrawFinder(mat, dim, 0, 0);
    QCQRDrawFinder(mat, dim, 0, dim - 7);
    QCQRDrawFinder(mat, dim, dim - 7, 0);

    // 2. 对齐图案（跳过与三个定位图案重叠的角）。
    int centerCount = 0;
    const int *centers = QCAlignmentPatternCenters(version, &centerCount);
    if (centers != NULL) {
        for (int i = 0; i < centerCount; i++) {
            for (int j = 0; j < centerCount; j++) {
                if ((i == 0 && j == 0) || (i == 0 && j == centerCount - 1) ||
                    (i == centerCount - 1 && j == 0)) {
                    continue;
                }
                int cy = centers[i];
                int cx = centers[j];
                for (int dr = -2; dr <= 2; dr++) {
                    for (int dc = -2; dc <= 2; dc++) {
                        bool dark = dr == -2 || dr == 2 || dc == -2 || dc == 2 || (dr == 0 && dc == 0);
                        mat[(cy + dr) * dim + (cx + dc)] = dark;
                    }
                }
            }
        }
    }

    // 3. 时序图案（第 6 行与第 6 列）与固定黑模块。
    for (int i = 8; i < dim - 8; i++) {
        bool dark = (i % 2 == 0);
        mat[6 * dim + i] = dark;
        mat[i * dim + 6] = dark;
    }
    mat[(4 * version + 9) * dim + 8] = true;

    // 4. 版本信息块（版本 >= 7，18 位 Golay 码分两处写入）。
    if (version >= 7) {
        uint32_t vCode = QCVersionGolayCode(version);
        for (int bit = 0; bit < 18; bit++) {
            bool dark = ((vCode >> bit) & 1u) != 0;
            int i = bit / 3;
            int j = bit % 3;
            mat[i * dim + (dim - 11 + j)] = dark;
            mat[(dim - 11 + j) * dim + i] = dark;
        }
    }

    // 5. 格式信息（15 位，加 0x5412 掩码后写入两份副本）。
    uint16_t fCode = (uint16_t)(QCQRFormatBCH((uint16_t)((ecValue << 3) | mask)) ^ 0x5412u);
    const int f1Coords[15][2] = {
        {8, 0}, {8, 1}, {8, 2}, {8, 3}, {8, 4}, {8, 5}, {8, 7}, {8, 8},
        {7, 8}, {5, 8}, {4, 8}, {3, 8}, {2, 8}, {1, 8}, {0, 8},
    };
    const int f2Coords[15][2] = {
        {dim - 1, 8}, {dim - 2, 8}, {dim - 3, 8}, {dim - 4, 8}, {dim - 5, 8}, {dim - 6, 8}, {dim - 7, 8},
        {8, dim - 8}, {8, dim - 7}, {8, dim - 6}, {8, dim - 5}, {8, dim - 4}, {8, dim - 3}, {8, dim - 2}, {8, dim - 1},
    };
    for (int b = 0; b < 15; b++) {
        bool dark = ((fCode >> (14 - b)) & 1u) != 0;
        mat[f1Coords[b][0] * dim + f1Coords[b][1]] = dark;
        mat[f2Coords[b][0] * dim + f2Coords[b][1]] = dark;
    }

    // 6. 数据位按版本布局给定的之字形坐标写入，再按掩码取反。
    for (int cw = 0; cw < totalCodewords; cw++) {
        uint8_t value = interleaved[cw];
        for (int b = 0; b < 8; b++) {
            int r = (int)layout->bitCoords[cw][b][0];
            int c = (int)layout->bitCoords[cw][b][1];
            bool bit = ((value >> (7 - b)) & 1u) != 0;
            if (QCApplyDataMask(mask, r, c)) { bit = !bit; }
            mat[r * dim + c] = bit;
        }
    }
    return mat;
}

#pragma mark - 掩码评分

/// 统计最近 7 段游程中满足 1:1:3:1:1 定位图案比例且两侧白边足够的次数。
/// @param history 最近 7 段游程长度记录，history[0] 为最新一段。
/// @return 返回匹配的规则 3 罚分次数（0..2）。
static inline int QCQRFinderPenaltyCountPatterns(const int history[_Nonnull 7]) {
    int n = history[1];
    BOOL core = n > 0 && history[2] == n && history[3] == n * 3 &&
                history[4] == n && history[5] == n;
    return (core && history[0] >= n * 4 && history[6] >= n ? 1 : 0) +
           (core && history[6] >= n * 4 && history[0] >= n ? 1 : 0);
}

/// 将当前游程长度写入游程历史记录并整体后移。
/// @param currentRunLength 当前连续同色游程长度。
/// @param history 最近 7 段游程长度记录数组。
/// @param dim 二维码矩阵边长，用于行首/列首补静区白边。
static inline void QCQRFinderPenaltyAddHistory(int currentRunLength, int history[_Nonnull 7], int dim) {
    if (history[0] == 0) {
        currentRunLength += dim; // 行首/列首补上静区白边。
    }
    for (int i = 6; i >= 1; i--) {
        history[i] = history[i - 1];
    }
    history[0] = currentRunLength;
}

/// 结束当前扫描线的游程统计并对尾部静区白边补记历史。
/// @param currentRunColor 当前游程颜色（YES 为黑，NO 为白）。
/// @param currentRunLength 当前连续同色游程长度。
/// @param history 最近 7 段游程长度记录数组。
/// @param dim 二维码矩阵边长，用于行尾/列尾补静区白边。
/// @return 返回当前行/列的规则 3 罚分次数。
static inline int QCQRFinderPenaltyTerminateAndCount(BOOL currentRunColor,
                                                      int currentRunLength,
                                                      int history[_Nonnull 7], int dim) {
    if (currentRunColor) {
        QCQRFinderPenaltyAddHistory(currentRunLength, history, dim);
        currentRunLength = 0;
    }
    currentRunLength += dim; // 行尾/列尾补上静区白边。
    QCQRFinderPenaltyAddHistory(currentRunLength, history, dim);
    return QCQRFinderPenaltyCountPatterns(history);
}

/// 计算单行或单列的规则 1 与规则 3 罚分（参考 Nayuki 的 finder-like 图案检测）。
/// @param mat 行优先模块矩阵。
/// @param dim 矩阵边长。
/// @param horizontal YES 计算行，NO 计算列。
/// @param index 行号或列号。
/// @return 罚分。
static inline int QCQRMatrixLinePenalty(const bool *mat, int dim, BOOL horizontal, int index) {
    int penalty = 0;
    BOOL runColor = NO;
    int runLength = 0;
    int history[7] = {0, 0, 0, 0, 0, 0, 0};
    for (int k = 0; k < dim; k++) {
        BOOL color = horizontal ? mat[index * dim + k] : mat[k * dim + index];
        if (color == runColor) {
            runLength++;
            if (runLength == 5) { penalty += 3; }
            else if (runLength > 5) { penalty += 1; }
        } else {
            QCQRFinderPenaltyAddHistory(runLength, history, dim);
            if (!runColor) {
                penalty += QCQRFinderPenaltyCountPatterns(history) * 40;
            }
            runColor = color;
            runLength = 1;
        }
    }
    penalty += QCQRFinderPenaltyTerminateAndCount(runColor, runLength, history, dim) * 40;
    return penalty;
}

/// 按 ISO/IEC 18004 四条规则计算矩阵掩码罚分，分值越低越优。
/// 规则 3 使用完整 run-history 判断 1:1:3:1:1 定位图案相似片段（更精确）。
/// @param mat 行优先模块矩阵（true = 黑）。
/// @param dim 矩阵边长。
/// @return 罚分总和。
static inline int QCQRMatrixPenalty(const bool *mat, int dim) {
    int penalty = 0;
    for (int r = 0; r < dim; r++) {
        penalty += QCQRMatrixLinePenalty(mat, dim, YES, r);
    }
    for (int c = 0; c < dim; c++) {
        penalty += QCQRMatrixLinePenalty(mat, dim, NO, c);
    }

    // 规则 2：2x2 同色块每块罚 3 分。
    for (int r = 0; r + 1 < dim; r++) {
        for (int c = 0; c + 1 < dim; c++) {
            bool v = mat[r * dim + c];
            if (mat[r * dim + c + 1] == v &&
                mat[(r + 1) * dim + c] == v &&
                mat[(r + 1) * dim + c + 1] == v) {
                penalty += 3;
            }
        }
    }

    // 规则 4：黑色模块占比偏离 50%，每偏离 5% 罚 10 分。
    int dark = 0;
    for (int i = 0; i < dim * dim; i++) {
        if (mat[i]) { dark++; }
    }
    int total = dim * dim;
    int k = (int)((abs(dark * 20 - total * 10) + total - 1) / total) - 1;
    if (k < 0) { k = 0; }
    penalty += k * 10;
    return penalty;
}

#pragma mark - 位图光栅化

/// CGDataProvider 释放回调：释放光栅像素缓冲。
/// @param info 未使用的上下文。
/// @param data 像素数据指针。
/// @param size 数据长度（未使用）。
static inline void QCQRReleasePixelData(void *info, const void *data, size_t size) {
    (void)info;
    (void)size;
    free((void *)data);
}

/// 将模块矩阵按整数倍率放大并居中绘制到正方形 RGBA 位图。
/// @param mat 行优先模块矩阵（true = 黑）。
/// @param dim 模块矩阵边长。
/// @param quietZone 静区宽度（模块）。
/// @param pixelSize 目标边长（像素）。
/// @param error 失败时写入错误对象。
/// @return 新创建的 CGImageRef（需 CGImageRelease）；失败返回 NULL。
static inline CGImageRef _Nullable QCQRRasterizeMatrix(const bool *mat, int dim, int quietZone,
                                                 int pixelSize, NSError * _Nullable * _Nullable error) CF_RETURNS_RETAINED {
    int totalModules = dim + quietZone * 2;
    int scale = pixelSize / totalModules;
    if (scale < 1) { scale = 1; }
    int contentSize = totalModules * scale;
    int side = contentSize > pixelSize ? contentSize : pixelSize;
    int offset = (side - contentSize) / 2;

    size_t bytesPerRow = (size_t)side * 4;
    uint8_t *pixels = (uint8_t *)malloc((size_t)side * bytesPerRow);
    if (!pixels) {
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: failed to allocate image buffer"); }
        return NULL;
    }
    memset(pixels, 0xFF, (size_t)side * bytesPerRow);

    // 仅遍历黑色模块并填充对应放大方块，其余保持白色。
    for (int r = 0; r < dim; r++) {
        for (int c = 0; c < dim; c++) {
            if (!mat[r * dim + c]) { continue; }
            int x0 = offset + (c + quietZone) * scale;
            int y0 = offset + (r + quietZone) * scale;
            for (int y = y0; y < y0 + scale; y++) {
                uint8_t *row = pixels + (size_t)y * bytesPerRow;
                for (int x = x0; x < x0 + scale; x++) {
                    uint8_t *p = row + (size_t)x * 4;
                    p[0] = 0;
                    p[1] = 0;
                    p[2] = 0;
                    p[3] = 255;
                }
            }
        }
    }

    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, pixels,
                                                               (size_t)side * bytesPerRow,
                                                               QCQRReleasePixelData);
    if (!provider) {
        free(pixels);
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: failed to create image provider"); }
        return NULL;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = CGImageCreate((size_t)side, (size_t)side, 8, 32, bytesPerRow, colorSpace,
                                     ((CGBitmapInfo)kCGImageAlphaPremultipliedLast | (CGBitmapInfo)kCGBitmapByteOrder32Big),
                                     provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(colorSpace);
    CGDataProviderRelease(provider);
    if (!image) {
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: failed to create image"); }
    }
    return image;
}

#pragma mark - 花式二维码光栅化

/// 将一个预乘 RGBA 的 Logo 像素按指定不透明度叠加到白色背景，输出不透明 RGB 颜色。
/// @param src Logo 的预乘 RGBA 像素（R、G、B 已乘以 alpha）。
/// @param strengthPercent Logo 不透明度百分比（0..100）；100 表示完全使用 Logo 像素，40 对应参考实现的 0x66 透明度底纹。
/// @param outRGB 输出 RGB 三通道（0..255）。
static inline void QCQRBlendLogoOverWhite(const uint8_t *src, int strengthPercent, uint8_t outRGB[_Nonnull 3]) {
    int strength = strengthPercent < 0 ? 0 : (strengthPercent > 100 ? 100 : strengthPercent);
    // 预乘 RGB 乘以强度后即为叠加部分的颜色贡献；未覆盖部分由白色补齐。
    int effectiveAlpha = (src[3] * strength + 50) / 100;
    int whiteWeight = 255 - effectiveAlpha;
    int whiteContribution = (255 * whiteWeight + 127) / 255;
    for (int i = 0; i < 3; i++) {
        int value = (src[i] * strength + 50) / 100 + whiteContribution;
        outRGB[i] = (uint8_t)(value > 255 ? 255 : value);
    }
}

/// 把 Logo 位图按最近邻方式缩放到目标像素尺寸，并解码为顶行优先的预乘 RGBA 缓冲。
/// @param logoImage 原始 Logo 位图，宽高必须大于 0。
/// @param targetWidth 缩放后的像素宽度（> 0）。
/// @param targetHeight 缩放后的像素高度（> 0）。
/// @param outPixels 输出：新分配的 RGBA 缓冲（调用方 free）；失败时不修改。
/// @param error 失败时写入错误对象。
/// @return 解码成功返回 YES；内存或位图上下文创建失败返回 NO。
static inline BOOL QCQRDecodeScaledLogo(CGImageRef _Nullable logoImage, int targetWidth, int targetHeight,
                                        uint8_t * _Nullable * _Nonnull outPixels, NSError * _Nullable * _Nullable error) {
    if (!logoImage || targetWidth <= 0 || targetHeight <= 0 || !outPixels) {
        if (error) { *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: invalid logo image"); }
        return NO;
    }
    *outPixels = NULL;
    size_t bytesPerRow = (size_t)targetWidth * 4;
    uint8_t *buffer = (uint8_t *)calloc((size_t)targetHeight, bytesPerRow);
    if (!buffer) {
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: failed to allocate logo buffer"); }
        return NO;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(buffer, (size_t)targetWidth, (size_t)targetHeight, 8,
                                                 bytesPerRow, colorSpace,
                                                 ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                                  (CGBitmapInfo)kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(buffer);
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: failed to create logo context"); }
        return NO;
    }
    // 关闭插值与抗锯齿，保持参考实现 createScaledBitmap(..., false) 的最近邻缩放效果。
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    CGContextSetShouldAntialias(context, false);
    CGContextTranslateCTM(context, 0.0, (CGFloat)targetHeight);
    CGContextScaleCTM(context, 1.0, -1.0);
    CGContextDrawImage(context, CGRectMake(0.0, 0.0, (CGFloat)targetWidth, (CGFloat)targetHeight), logoImage);
    CGContextRelease(context);
    *outPixels = buffer;
    return YES;
}

/// 将 Logo 按最近邻缩放并叠加到已分配的 RGBA 画布缓冲上（样式 2–4 共用，避免额外分配整张 Logo 画布）。
/// @param pixels 输出 RGBA 缓冲（预乘 alpha，应已初始化为不透明底色：样式 2/4 为黑底，样式 3 为白底）。
/// @param width 画布像素宽度（> 0）。
/// @param height 画布像素高度（> 0）。
/// @param bytesPerRow 每行字节数（至少 width * 4）。
/// @param logoImage 原始 Logo 位图。
/// @param alpha 绘制 Logo 时使用的全局不透明度（0..1）；样式 3 使用 0.4，其余使用 1.0。
/// @param error 失败时写入错误对象。
/// @return 绘制成功返回 YES；位图上下文创建失败返回 NO。
static inline BOOL QCQRDrawLogoOverBuffer(uint8_t *pixels, int width, int height,
                                          size_t bytesPerRow, CGImageRef logoImage,
                                          CGFloat alpha, NSError * _Nullable * _Nullable error) {
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, (size_t)width, (size_t)height, 8,
                                                 bytesPerRow, colorSpace,
                                                 ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                                  (CGBitmapInfo)kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: failed to create logo context"); }
        return NO;
    }
    // 关闭插值与抗锯齿，保持参考实现 createScaledBitmap(..., false) 的最近邻缩放效果。
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    CGContextSetShouldAntialias(context, false);
    CGContextSetAlpha(context, alpha);
    CGContextTranslateCTM(context, 0.0, (CGFloat)height);
    CGContextScaleCTM(context, 1.0, -1.0);
    CGContextDrawImage(context, CGRectMake(0.0, 0.0, (CGFloat)width, (CGFloat)height), logoImage);
    CGContextRelease(context);
    return YES;
}

/// 将模块矩阵渲染为花式二维码位图（样式 2–6）。
/// @param mat 行优先模块矩阵（true = 黑）。
/// @param dim 模块矩阵边长。
/// @param quietZone 静区宽度（模块）。
/// @param pixelSize 目标边长（像素）。
/// @param style 花式样式（QCQRImageStyleLogoModules 至 QCQRImageStyleCornerAccentWithCenterLogo）。
/// @param logoImage 用于填充 / 底纹 / 中心贴图的 Logo 位图。
/// @param error 失败时写入错误对象。
/// @return 新创建的 CGImageRef（调用方需 CGImageRelease）；失败返回 NULL。
static inline CGImageRef _Nullable QCQRRasterizeStyledMatrix(const bool *mat, int dim, int quietZone,
                                                   int pixelSize, QCQRImageStyle style,
                                                   CGImageRef _Nullable logoImage,
                                                   NSError * _Nullable * _Nullable error) CF_RETURNS_RETAINED {
    int totalModules = dim + quietZone * 2;
    int scale = pixelSize / totalModules;
    if (scale < 1) { scale = 1; }
    int contentSize = totalModules * scale;
    int side = contentSize > pixelSize ? contentSize : pixelSize;
    int offset = (side - contentSize) / 2;

    size_t bytesPerRow = (size_t)side * 4;
    size_t totalBytes = (size_t)side * bytesPerRow;
    uint8_t *pixels = (uint8_t *)malloc(totalBytes);
    if (!pixels) {
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: failed to allocate image buffer"); }
        return NULL;
    }
    // 样式 2/4 的黑色模块由 Logo 替换：先铺不透明黑色底，透明 Logo 区域在合成后仍保持黑色模块对比度；
    // 其余样式铺不透明白底，Logo 透明区域保持浅色背景。
    if (style == QCQRImageStyleLogoModules || style == QCQRImageStyleAlternatingLogoModules) {
        for (size_t offsetBytes = 0; offsetBytes < totalBytes; offsetBytes += 4) {
            pixels[offsetBytes] = 0;
            pixels[offsetBytes + 1] = 0;
            pixels[offsetBytes + 2] = 0;
            pixels[offsetBytes + 3] = 255;
        }
    } else {
        memset(pixels, 0xFF, totalBytes);
    }

    // 样式 5/6 的中心 Logo 边长为画布边长的 20%（对应参考实现 IMAGE_HALFWIDTH = size / 10）。
    int logoHalf = side / 10;
    int centerLogoSide = logoHalf > 0 ? logoHalf * 2 : 2;
    int centerLogoOrigin = (side - centerLogoSide) / 2;
    BOOL needsCenterLogo = (style == QCQRImageStyleTealWithCenterLogo ||
                            style == QCQRImageStyleCornerAccentWithCenterLogo);

    if (needsCenterLogo) {
        // 仅解码中心小尺寸 Logo，避免大尺寸输出时再分配一整张画布大小的 Logo 缓冲。
        uint8_t *logoPixels = NULL;
        if (!QCQRDecodeScaledLogo(logoImage, centerLogoSide, centerLogoSide, &logoPixels, error)) {
            free(pixels);
            return NULL;
        }
        for (int ly = 0; ly < centerLogoSide; ly++) {
            int dy = centerLogoOrigin + ly;
            if (dy < 0 || dy >= side) { continue; }
            const uint8_t *logoRow = logoPixels + (size_t)ly * (size_t)centerLogoSide * 4;
            uint8_t *dstRow = pixels + (size_t)dy * bytesPerRow;
            for (int lx = 0; lx < centerLogoSide; lx++) {
                int dx = centerLogoOrigin + lx;
                if (dx < 0 || dx >= side) { continue; }
                uint8_t rgb[3];
                QCQRBlendLogoOverWhite(logoRow + (size_t)lx * 4, 100, rgb);
                uint8_t *dst = dstRow + (size_t)dx * 4;
                dst[0] = rgb[0];
                dst[1] = rgb[1];
                dst[2] = rgb[2];
                dst[3] = 255;
            }
        }
        free(logoPixels);
    } else {
        // 样式 2–4 直接把整张 Logo 以最近邻方式绘制到已有的输出缓冲上：
        // 样式 3 使用 40% 透明度作为底纹（叠加于白底）；样式 2/4 使用 100% 透明度叠加于黑底，
        // 使不透明 Logo 正常显示、透明区域仍保持黑色模块。
        CGFloat logoAlpha = (style == QCQRImageStyleRedWithLogoBackground) ? 0.4 : 1.0;
        if (!QCQRDrawLogoOverBuffer(pixels, side, side, bytesPerRow, logoImage, logoAlpha, error)) {
            free(pixels);
            return NULL;
        }
    }

    int matrixX0 = offset + quietZone * scale;
    int matrixY0 = offset + quietZone * scale;
    int matrixPixelSize = dim * scale;
    // 样式 6 三个定位角染色区域：与参考实现 x < 115（在 500px 画布下）等比例换算为画布边长的 23%。
    int cornerSize = (side * 115 + 250) / 500;
    BOOL alternateLogo = YES; // 样式 4：按像素遍历到黑色模块时在黑 / Logo 之间交替。
    const uint8_t white[3] = { 0xFF, 0xFF, 0xFF };
    const uint8_t red[3] = { 0xF9, 0x27, 0x36 };
    const uint8_t teal[3] = { 0x37, 0xB1, 0x9E };
    const uint8_t dark[3] = { 0x11, 0x11, 0x11 };
    const uint8_t black[3] = { 0x00, 0x00, 0x00 };

    for (int y = 0; y < side; y++) {
        uint8_t *row = pixels + (size_t)y * bytesPerRow;
        BOOL inMatrixY = (y >= matrixY0 && y < matrixY0 + matrixPixelSize);
        int mr = inMatrixY ? (y - matrixY0) / scale : -1;
        for (int x = 0; x < side; x++) {
            uint8_t *dst = row + (size_t)x * 4;
            BOOL inMatrixX = (x >= matrixX0 && x < matrixX0 + matrixPixelSize);
            int mc = inMatrixX ? (x - matrixX0) / scale : -1;
            BOOL darkModule = (inMatrixY && inMatrixX && mr < dim && mc < dim && mat[mr * dim + mc]);

            if (style == QCQRImageStyleLogoModules) {
                // 样式 2：黑色模块保留已绘制的 Logo 像素，白色模块恢复纯白。
                if (!darkModule) {
                    dst[0] = white[0]; dst[1] = white[1]; dst[2] = white[2]; dst[3] = 255;
                }
            } else if (style == QCQRImageStyleRedWithLogoBackground) {
                // 样式 3：黑色模块统一红色，其余区域保留 40% 透明度 Logo 底纹。
                if (darkModule) {
                    dst[0] = red[0]; dst[1] = red[1]; dst[2] = red[2]; dst[3] = 255;
                }
            } else if (style == QCQRImageStyleAlternatingLogoModules) {
                // 样式 4：黑色模块按像素逐个交替纯黑与 Logo 像素，白色模块保持纯白。
                if (!darkModule) {
                    dst[0] = white[0]; dst[1] = white[1]; dst[2] = white[2]; dst[3] = 255;
                } else {
                    if (alternateLogo) {
                        dst[0] = black[0]; dst[1] = black[1]; dst[2] = black[2]; dst[3] = 255;
                    }
                    alternateLogo = !alternateLogo;
                }
            } else if (style == QCQRImageStyleTealWithCenterLogo) {
                // 样式 5：中心区域已贴 Logo，其余模块为青绿色 / 白色。
                BOOL inCenterLogo = (x >= centerLogoOrigin && x < centerLogoOrigin + centerLogoSide &&
                                     y >= centerLogoOrigin && y < centerLogoOrigin + centerLogoSide);
                if (!inCenterLogo && darkModule) {
                    dst[0] = teal[0]; dst[1] = teal[1]; dst[2] = teal[2]; dst[3] = 255;
                }
            } else if (style == QCQRImageStyleCornerAccentWithCenterLogo) {
                // 样式 6：中心区域已贴 Logo，其余模块为深灰，三个定位角区域为红色。
                BOOL inCenterLogo = (x >= centerLogoOrigin && x < centerLogoOrigin + centerLogoSide &&
                                     y >= centerLogoOrigin && y < centerLogoOrigin + centerLogoSide);
                if (!inCenterLogo && darkModule) {
                    BOOL inTop = (y < cornerSize);
                    BOOL inBottom = (y >= side - cornerSize);
                    BOOL inLeft = (x < cornerSize);
                    BOOL inRight = (x >= side - cornerSize);
                    BOOL accent = ((inLeft && (inTop || inBottom)) || (inTop && inRight));
                    const uint8_t *color = accent ? red : dark;
                    dst[0] = color[0]; dst[1] = color[1]; dst[2] = color[2]; dst[3] = 255;
                }
            }
        }
    }

    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, pixels,
                                                               (size_t)side * bytesPerRow,
                                                               QCQRReleasePixelData);
    if (!provider) {
        free(pixels);
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: failed to create image provider"); }
        return NULL;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = CGImageCreate((size_t)side, (size_t)side, 8, 32, bytesPerRow, colorSpace,
                                     ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                      (CGBitmapInfo)kCGBitmapByteOrder32Big),
                                     provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(colorSpace);
    CGDataProviderRelease(provider);
    if (!image) {
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: failed to create image"); }
    }
    return image;
}

#pragma mark - 公开入口

/// 默认生成选项：纠错等级 M、版本自动、静区 4 模块、输出边长 300 像素。
/// @return 返回初始化后的选项结构体。
QCQRGenerateOptions QCQRGenerateOptionsDefault(void) {
    QCQRGenerateOptions o = {
        .errorCorrectionLevel = QCQRErrorCorrectionLevelM,
        .version = 0,
        .quietZone = 4,
        .pixelSize = 300,
        .minVersion = 0,
        .maxVersion = 0,
        .maskPattern = -1,
        .boostErrorCorrection = NO,
    };
    return o;
}

/// 读取单调时钟毫秒数，用于内存数据复合解码共享时间预算。
/// @return 单调时钟毫秒数。
static inline double QCQRCodecMonotonicMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1000000.0;
}

/// 生成内存数据复合解码的截止时间。
/// @param opts 检测与解码选项；可为 NULL。
/// @return 截止时间（毫秒）；未设置预算时返回 0。
static inline double QCQRCodecDeadlineFromOptions(const QCQROptions * _Nullable opts) {
    if (opts == NULL || opts->timeBudgetMs <= 0.0) { return 0.0; }
    return QCQRCodecMonotonicMs() + opts->timeBudgetMs;
}

/// 按截止时间计算当前通道尝试的剩余预算选项。
/// @param opts 原始选项；可为 NULL。
/// @param deadline 复合调用截止时间；0 表示不限制。
/// @param scratch 临时选项存储。
/// @param outOptions 输出本次尝试选项。
/// @return YES 表示仍可尝试；NO 表示预算已耗尽。
static inline BOOL QCQRCodecPrepareAttemptOptions(const QCQROptions * _Nullable opts, double deadline,
                                           QCQROptions *scratch, const QCQROptions * _Nullable * _Nonnull outOptions) {
    if (opts == NULL) {
        *outOptions = NULL;
        return YES;
    }
    if (deadline <= 0.0) {
        *outOptions = opts;
        return YES;
    }
    double remaining = deadline - QCQRCodecMonotonicMs();
    if (remaining <= 0.0) {
        return NO;
    }
    *scratch = *opts;
    scratch->timeBudgetMs = remaining;
    *outOptions = scratch;
    return YES;
}

/// 从内存图片数据检测并解码第一个可读二维码。
/// @param data 图片文件数据。
/// @param opts 检测与解码选项；可为 NULL 使用默认单码选项。
/// @param error 失败时写入错误对象。
/// @return 第一个成功解码的结果；失败返回 nil。
QCQRResult * _Nullable QCQRDecodeData(NSData *data, const QCQROptions * _Nullable opts, NSError * _Nullable * _Nullable error) {
    if (data == nil || data.length == 0) {
        if (error) { *error = QCQRCodecError(QCoreErrorImageRead, @"qore: invalid image data"); }
        return nil;
    }
    double deadline = QCQRCodecDeadlineFromOptions(opts);
    // 非 Fast 档保留通道源用于彩色通道兜底；Fast 档保持单通道快速路径。
    BOOL useChannelFallback = (opts == NULL || opts->effort != QCDetectorEffortFast);
    NSError *readError = nil;
    QCGrayChannelSource *channelSource = nil;
    QCGrayImage *gray = nil;
    if (useChannelFallback) {
        // 只解码图片数据一次，先提取亮度通道；仅在失败时按需提取 R/G/B。
        channelSource = QCGrayChannelSourceReadData(data, YES, &readError);
        if (channelSource != nil) {
            gray = [channelSource grayImageForChannel:QCChannelLuma error:&readError];
        }
    } else {
        gray = QCGrayImageReadDataWithOrientation(data, &readError);
    }
    if (gray == nil) {
        if (error) {
            NSString *message = readError.localizedDescription ?: @"qore: image read failed";
            NSMutableDictionary *info = [NSMutableDictionary dictionary];
            info[NSLocalizedDescriptionKey] = message;
            if (readError != nil) { info[NSUnderlyingErrorKey] = readError; }
            *error = [NSError errorWithDomain:QCoreErrorDomain
                                         code:QCoreErrorImageRead
                                     userInfo:info];
        }
        return nil;
    }
    QCQROptions scratch;
    const QCQROptions *attemptOptions = opts;
    if (!QCQRCodecPrepareAttemptOptions(opts, deadline, &scratch, &attemptOptions)) {
        return nil;
    }
    QCQRResult *result = QCQRDecodeGray(gray, attemptOptions, error);
    if (result != nil || !useChannelFallback || channelSource == nil) {
        return result;
    }
    QCChannelMode fallbackModes[3] = { QCChannelRed, QCChannelGreen, QCChannelBlue };
    for (int i = 0; i < 3; i++) {
        if (!QCQRCodecPrepareAttemptOptions(opts, deadline, &scratch, &attemptOptions)) { break; }
        QCGrayImage *channel = [channelSource grayImageForChannel:fallbackModes[i] error:NULL];
        if (channel == nil || channel.width <= 0) { continue; }
        QCQRResult *r = QCQRDecodeGray(channel, attemptOptions, NULL);
        if (r != nil) {
            if (error) { *error = nil; }
            return r;
        }
    }
    return result;
}

/// 从内存图片数据检测并解码全部二维码。
/// @param data 图片文件数据。
/// @param opts 检测与解码选项；可为 NULL 使用默认多码选项。
/// @param error 图片读取失败时写入错误对象。
/// @return 解码结果数组；无结果时为空数组，读取失败返回 nil。
NSArray<QCQRResult *> * _Nullable QCQRDecodeAllData(NSData *data, const QCQROptions * _Nullable opts, NSError * _Nullable * _Nullable error) {
    if (data == nil || data.length == 0) {
        if (error) { *error = QCQRCodecError(QCoreErrorImageRead, @"qore: invalid image data"); }
        return nil;
    }
    double deadline = QCQRCodecDeadlineFromOptions(opts);
    // 非 Fast 档保留通道源用于彩色通道兜底；Fast 档保持单通道快速路径。
    BOOL useChannelFallback = (opts == NULL || opts->effort != QCDetectorEffortFast);
    NSError *readError = nil;
    QCGrayChannelSource *channelSource = nil;
    QCGrayImage *gray = nil;
    if (useChannelFallback) {
        channelSource = QCGrayChannelSourceReadData(data, YES, &readError);
        if (channelSource != nil) {
            gray = [channelSource grayImageForChannel:QCChannelLuma error:&readError];
        }
    } else {
        gray = QCGrayImageReadDataWithOrientation(data, &readError);
    }
    if (gray == nil) {
        if (error) {
            NSString *message = readError.localizedDescription ?: @"qore: image read failed";
            NSMutableDictionary *info = [NSMutableDictionary dictionary];
            info[NSLocalizedDescriptionKey] = message;
            if (readError != nil) { info[NSUnderlyingErrorKey] = readError; }
            *error = [NSError errorWithDomain:QCoreErrorDomain
                                         code:QCoreErrorImageRead
                                     userInfo:info];
        }
        return nil;
    }
    QCQROptions scratch;
    const QCQROptions *attemptOptions = opts;
    if (!QCQRCodecPrepareAttemptOptions(opts, deadline, &scratch, &attemptOptions)) {
        return @[];
    }
    NSArray<QCQRResult *> *res = QCQRDecodeAllGray(gray, attemptOptions, error);
    if (res.count > 0 || !useChannelFallback || channelSource == nil) {
        return res;
    }
    QCChannelMode fallbackModes[3] = { QCChannelRed, QCChannelGreen, QCChannelBlue };
    for (int i = 0; i < 3; i++) {
        if (!QCQRCodecPrepareAttemptOptions(opts, deadline, &scratch, &attemptOptions)) { break; }
        QCGrayImage *channel = [channelSource grayImageForChannel:fallbackModes[i] error:NULL];
        if (channel == nil || channel.width <= 0) { continue; }
        NSArray<QCQRResult *> *r = QCQRDecodeAllGray(channel, attemptOptions, NULL);
        if (r.count > 0) {
            if (error) { *error = nil; }
            return r;
        }
    }
    return res;
}

/// 执行文本分段、版本选择、纠错提升、码字交织与掩码选择，返回调用方需 free 的模块矩阵。
/// @param text 待编码文本（调用方已校验非空）。
/// @param options 生成选项（已校验纠错等级）。
/// @param ecValue 内部纠错等级值。
/// @param outDim 输出模块矩阵边长。
/// @param error 失败时写入错误对象。
/// @return 新分配的模块矩阵（调用方 free）；失败返回 NULL。
static inline bool *_Nullable QCQRBuildBestMatrixInternal(NSString *text,
                                                          QCQRGenerateOptions options,
                                                          int ecValue,
                                                          int *_Nullable outDim,
                                                          NSError *_Nullable *_Nullable error) CF_RETURNS_RETAINED {
    if (options.version < 0 || options.version > 40) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: version must be 0 or 1..40");
        }
        return NULL;
    }
    int firstVersion = 1;
    int lastVersion = 40;
    if (options.version > 0) {
        firstVersion = options.version;
        lastVersion = options.version;
    } else {
        if (options.minVersion < 0 || options.minVersion > 40 ||
            options.maxVersion < 0 || options.maxVersion > 40) {
            if (error) {
                *error = QCQRCodecError(QCoreErrorInvalidArgument,
                                        @"qore: minVersion and maxVersion must be 0 or 1..40");
            }
            return NULL;
        }
        firstVersion = options.minVersion > 0 ? options.minVersion : 1;
        lastVersion = options.maxVersion > 0 ? options.maxVersion : 40;
        if (firstVersion > lastVersion) {
            if (error) {
                *error = QCQRCodecError(QCoreErrorInvalidArgument,
                                        @"qore: minVersion must not exceed maxVersion");
            }
            return NULL;
        }
    }
    if (options.maskPattern < -1 || options.maskPattern > 7) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: maskPattern must be -1 or 0..7");
        }
        return NULL;
    }
    if (options.quietZone < 0 || options.quietZone > 64) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: quietZone must be 0..64");
        }
        return NULL;
    }
    if (options.pixelSize < 1 || options.pixelSize > 8192) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: pixelSize must be 1..8192");
        }
        return NULL;
    }

    NSData *utf8Data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8Data == nil || utf8Data.length == 0) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: text is not valid UTF-8");
        }
        return NULL;
    }

    // 将 NSString 拆为 Unicode 码点，并预计算每个码点的 UTF-8 字节长度与偏移。
    int utf16Length = (int)text.length;
    int *codePoints = (int *)malloc((size_t)(utf16Length + 1) * sizeof(int));
    int *utf8Lengths = (int *)malloc((size_t)(utf16Length + 1) * sizeof(int));
    int *byteOffsets = (int *)malloc((size_t)(utf16Length + 2) * sizeof(int));
    if (!codePoints || !utf8Lengths || !byteOffsets) {
        free(codePoints);
        free(utf8Lengths);
        free(byteOffsets);
        if (error) {
            *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: out of memory");
        }
        return NULL;
    }
    int codePointCount = 0;
    int byteOffset = 0;
    BOOL needsECI = NO;
    for (int i = 0; i < utf16Length; i++) {
        unichar ch = [text characterAtIndex:(NSUInteger)i];
        int cp = (int)ch;
        if (ch >= 0xD800 && ch <= 0xDBFF && i + 1 < utf16Length) {
            unichar low = [text characterAtIndex:(NSUInteger)(i + 1)];
            if (low >= 0xDC00 && low <= 0xDFFF) {
                cp = 0x10000 + (((int)ch - 0xD800) << 10) + ((int)low - 0xDC00);
                i++;
            }
        }
        int bytes = cp < 0x80 ? 1 : (cp < 0x800 ? 2 : (cp < 0x10000 ? 3 : 4));
        if (cp > 0x7F) { needsECI = YES; }
        codePoints[codePointCount] = cp;
        utf8Lengths[codePointCount] = bytes;
        byteOffsets[codePointCount] = byteOffset;
        byteOffset += bytes;
        codePointCount++;
    }
    byteOffsets[codePointCount] = byteOffset;

    if (byteOffset != (int)utf8Data.length) {
        free(codePoints);
        free(utf8Lengths);
        free(byteOffsets);
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: text is not valid UTF-8");
        }
        return NULL;
    }
    if (codePointCount > 7089) {
        free(codePoints);
        free(utf8Lengths);
        free(byteOffsets);
        if (error) {
            *error = QCQRCodecError(QCoreErrorEncodeTooLong, @"qore: text exceeds QR version capacity");
        }
        return NULL;
    }

    // 按版本桶做最优混合分段：字符计数位宽在 version 1..9 / 10..26 / 27..40 三档内一致。
    QCQRSegment *chosenSegments = NULL;
    int chosenSegmentCount = 0;
    int chosenVersion = 0;
    int chosenBits = 0;
    QCQRSegment *cachedSegments = NULL;
    int cachedSegmentCount = 0;
    int cachedBucket = -1;
    BOOL segmentBuildFailed = NO;
    for (int v = firstVersion; v <= lastVersion; v++) {
        int bucket = v <= 9 ? 0 : (v <= 26 ? 1 : 2);
        if (bucket != cachedBucket) {
            free(cachedSegments);
            cachedSegments = NULL;
            cachedSegmentCount = 0;
            if (!QCQRBuildOptimalSegments(codePoints, utf8Lengths, byteOffsets,
                                          codePointCount, v, &cachedSegments,
                                          &cachedSegmentCount)) {
                segmentBuildFailed = YES;
                break;
            }
            cachedBucket = bucket;
        }
        int bits = QCQRSegmentsBitLength(cachedSegments, cachedSegmentCount, v, needsECI);
        int capacityBits = QCQRDataCodewordCount(v, ecValue) * 8;
        if (bits <= capacityBits) {
            chosenVersion = v;
            chosenBits = bits;
            chosenSegments = cachedSegments;
            chosenSegmentCount = cachedSegmentCount;
            cachedSegments = NULL;
            break;
        }
    }
    free(cachedSegments);
    if (chosenVersion == 0) {
        free(codePoints);
        free(utf8Lengths);
        free(byteOffsets);
        if (error) {
            *error = QCQRCodecError(segmentBuildFailed ? QCoreErrorImageWrite : QCoreErrorEncodeTooLong,
                                    segmentBuildFailed ? @"qore: out of memory"
                                                       : @"qore: text exceeds QR version capacity");
        }
        return NULL;
    }

    // 可选纠错等级自动提升：版本不变的前提下尽量提升到更高纠错等级。
    if (options.boostErrorCorrection) {
        static const int levels[4] = {
            QCECLevelL, QCECLevelM, QCECLevelQ, QCECLevelH
        };
        int rank = 0;
        for (int i = 0; i < 4; i++) {
            if (levels[i] == ecValue) { rank = i; break; }
        }
        for (int i = rank + 1; i < 4; i++) {
            int bits = QCQRSegmentsBitLength(chosenSegments, chosenSegmentCount,
                                             chosenVersion, needsECI);
            if (chosenBits > bits) { chosenBits = bits; }
            if (chosenBits <= QCQRDataCodewordCount(chosenVersion, levels[i]) * 8) {
                ecValue = levels[i];
            }
        }
    }

    int totalDataCodewords = QCQRDataCodewordCount(chosenVersion, ecValue);
    int capacityBits = totalDataCodewords * 8;
    QCQRBitBuffer bitBuf;
    if (!QCQRBitBufferInit(&bitBuf, totalDataCodewords)) {
        free(chosenSegments);
        free(codePoints);
        free(utf8Lengths);
        free(byteOffsets);
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: out of memory"); }
        return NULL;
    }

    // 写入混合数据段、4 位终止符、字节对齐零位。
    BOOL ok = QCQRWriteOptimalSegments(&bitBuf, chosenSegments, chosenSegmentCount,
                                       codePoints, (const uint8_t *)utf8Data.bytes,
                                       chosenVersion, needsECI);
    free(chosenSegments);
    free(codePoints);
    free(utf8Lengths);
    free(byteOffsets);
    if (ok) {
        int remaining = capacityBits - bitBuf.bitLength;
        int terminator = remaining > 4 ? 4 : remaining;
        if (terminator > 0) { ok = QCQRBitBufferAppend(&bitBuf, 0, terminator); }
    }
    if (ok) {
        int padBits = (8 - (bitBuf.bitLength & 7)) & 7;
        if (padBits > 0) { ok = QCQRBitBufferAppend(&bitBuf, 0, padBits); }
    }
    if (!ok) {
        QCQRBitBufferFree(&bitBuf);
        if (error) { *error = QCQRCodecError(QCoreErrorEncodeTooLong, @"qore: text exceeds QR version capacity"); }
        return NULL;
    }

    uint8_t *payload = (uint8_t *)calloc((size_t)totalDataCodewords, 1);
    if (!payload) {
        QCQRBitBufferFree(&bitBuf);
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: out of memory"); }
        return NULL;
    }
    int writtenBytes = bitBuf.bitLength / 8;
    if (writtenBytes > totalDataCodewords) { writtenBytes = totalDataCodewords; }
    memcpy(payload, bitBuf.bytes, (size_t)writtenBytes);
    QCQRBitBufferFree(&bitBuf);

    // 交替填充 0xEC / 0x11 直至填满数据容量。
    const uint8_t padBytes[2] = { 0xEC, 0x11 };
    for (int i = writtenBytes; i < totalDataCodewords; i++) {
        payload[i] = padBytes[(i - writtenBytes) % 2];
    }

    int totalCodewords = 0;
    uint8_t *interleaved = QCQRInterleaveCodewords(payload, chosenVersion, ecValue,
                                                   totalDataCodewords, &totalCodewords);
    free(payload);
    if (!interleaved) {
        if (error) { *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: failed to encode codewords"); }
        return NULL;
    }

    // 自动模式枚举 8 种掩码取罚分最低者；手动模式只构建指定掩码。
    bool *bestMatrix = NULL;
    int bestPenalty = INT_MAX;
    int dim = QCDimensionForVersion(chosenVersion);
    int maskStart = options.maskPattern >= 0 ? options.maskPattern : 0;
    int maskEnd = options.maskPattern >= 0 ? options.maskPattern : 7;
    for (int mask = maskStart; mask <= maskEnd; mask++) {
        bool *candidate = QCQRBuildMatrix(interleaved, totalCodewords, chosenVersion, ecValue, mask);
        if (!candidate) { continue; }
        int penalty = QCQRMatrixPenalty(candidate, dim);
        if (bestMatrix == NULL || penalty < bestPenalty) {
            free(bestMatrix);
            bestMatrix = candidate;
            bestPenalty = penalty;
        } else {
            free(candidate);
        }
    }
    free(interleaved);
    if (!bestMatrix) {
        if (error) { *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: failed to build QR matrix"); }
        return NULL;
    }

    if (outDim) { *outDim = dim; }
    return bestMatrix;
}

static inline CGImageRef _Nullable QCQRCreateStyledImageInternal(NSString *text,
                                                        const QCQRGenerateOptions * _Nullable opts,
                                                        QCQRImageStyle style,
                                                        CGImageRef _Nullable logoImage,
                                                        NSError * _Nullable * _Nullable error) CF_RETURNS_RETAINED {
    if (style < QCQRImageStyleClassic || style > QCQRImageStyleCornerAccentWithCenterLogo) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: invalid QR image style");
        }
        return NULL;
    }
    if (text == nil || text.length == 0) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: text must not be empty");
        }
        return NULL;
    }
    if (style != QCQRImageStyleClassic && logoImage == NULL) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: logo image is required for fancy QR style");
        }
        return NULL;
    }

    QCQRGenerateOptions options = opts != NULL ? *opts : QCQRGenerateOptionsDefault();
    int ecValue = 0;
    if (!QCQRMapECLevel(options.errorCorrectionLevel, &ecValue)) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: invalid error correction level");
        }
        return NULL;
    }
    BOOL forceHigh = (style != QCQRImageStyleClassic);
    if (forceHigh) {
        options.errorCorrectionLevel = QCQRErrorCorrectionLevelH;
        ecValue = QCECLevelH;
    }
    int dim = 0;
    bool *bestMatrix = QCQRBuildBestMatrixInternal(text, options, ecValue, &dim, error);
    if (!bestMatrix) {
        return NULL;
    }
    CGImageRef image = NULL;
    if (style == QCQRImageStyleClassic) {
        image = QCQRRasterizeMatrix(bestMatrix, dim, options.quietZone, options.pixelSize, error);
    } else {
        image = QCQRRasterizeStyledMatrix(bestMatrix, dim, options.quietZone, options.pixelSize,
                                          style, logoImage, error);
    }
    free(bestMatrix);
    return image;
}


#pragma mark - 可配置二维码样式渲染

/// 将颜色分量限制在 0...1。
static inline CGFloat QCQRClamp01(CGFloat value) {
    if (value < 0.0) { return 0.0; }
    if (value > 1.0) { return 1.0; }
    return value;
}

QCQRColor QCQRColorMake(CGFloat red, CGFloat green, CGFloat blue, CGFloat alpha) {
    QCQRColor color;
    color.red = QCQRClamp01(red);
    color.green = QCQRClamp01(green);
    color.blue = QCQRClamp01(blue);
    color.alpha = QCQRClamp01(alpha);
    return color;
}

/// 由 0xRRGGBB 十六进制值与透明度创建颜色。
static inline QCQRColor QCQRHexColor(uint32_t rgb, CGFloat alpha) {
    return QCQRColorMake((CGFloat)((rgb >> 16) & 0xFF) / 255.0,
                         (CGFloat)((rgb >> 8) & 0xFF) / 255.0,
                         (CGFloat)(rgb & 0xFF) / 255.0,
                         alpha);
}

QCQRColorFill QCQRColorFillSolid(QCQRColor color) {
    QCQRColorFill fill;
    fill.mode = QCQRColorFillModeSolid;
    fill.startColor = color;
    fill.endColor = color;
    fill.angle = 0.0;
    fill.patternIndex = -1;
    return fill;
}

QCQRColorFill QCQRColorFillGradient(QCQRColor startColor, QCQRColor endColor, CGFloat angle) {
    QCQRColorFill fill;
    fill.mode = QCQRColorFillModeLinearGradient;
    fill.startColor = startColor;
    fill.endColor = endColor;
    fill.angle = angle;
    fill.patternIndex = -1;
    return fill;
}

QCQRColorFill QCQRColorFillRadialGradient(QCQRColor centerColor, QCQRColor edgeColor) {
    QCQRColorFill fill;
    fill.mode = QCQRColorFillModeRadialGradient;
    fill.startColor = centerColor;
    fill.endColor = edgeColor;
    fill.angle = 0.0;
    fill.patternIndex = -1;
    return fill;
}

QCQRColorFill QCQRColorFillImage(NSInteger patternIndex, QCQRColor fallbackColor) {
    QCQRColorFill fill;
    fill.mode = QCQRColorFillModeImage;
    fill.startColor = fallbackColor;
    fill.endColor = fallbackColor;
    fill.angle = 0.0;
    fill.patternIndex = patternIndex;
    return fill;
}

QCQRCodeStyle QCQRCodeStyleDefault(void) {
    QCQRCodeStyle style;
    memset(&style, 0, sizeof(style));
    QCQRColor black = QCQRColorMake(0.0, 0.0, 0.0, 1.0);
    QCQRColor white = QCQRColorMake(1.0, 1.0, 1.0, 1.0);
    style.moduleShape = QCQRModuleShapeSquare;
    style.eyeFrameShape = QCQREyeShapeSquare;
    style.eyeBallShape = QCQREyeShapeSquare;
    style.dotFill = QCQRColorFillSolid(black);
    style.customEyeColors = NO;
    style.eyeFrameFill = QCQRColorFillSolid(black);
    style.eyeBallFill = QCQRColorFillSolid(black);
    style.backgroundFill = QCQRColorFillSolid(white);
    style.logoShape = QCQRLogoShapeRounded;
    style.logoScale = 0.22;
    style.logoPadding = 0.06;
    style.logoCornerRadius = 0.42;
    style.logoBackgroundColor = white;
    return style;
}

QCQRCodeStyle QCQRCodeStylePreset(NSString * _Nullable name) {
    QCQRCodeStyle style = QCQRCodeStyleDefault();
    NSString *key = name != nil ? name : @"classic";
    QCQRColor black = QCQRColorMake(0.0, 0.0, 0.0, 1.0);
    QCQRColor white = QCQRColorMake(1.0, 1.0, 1.0, 1.0);
    if ([key isEqualToString:@"rounded"]) {
        style.moduleShape = QCQRModuleShapeRounded;
        style.eyeFrameShape = QCQREyeShapeRounded;
        style.eyeBallShape = QCQREyeShapeRounded;
        style.dotFill = QCQRColorFillGradient(QCQRHexColor(0x111827, 1.0), QCQRHexColor(0x1F2937, 1.0), 45.0);
    } else if ([key isEqualToString:@"ocean"]) {
        style.moduleShape = QCQRModuleShapeCircle;
        style.eyeFrameShape = QCQREyeShapeRounded;
        style.eyeBallShape = QCQREyeShapeCircle;
        style.dotFill = QCQRColorFillGradient(QCQRHexColor(0x0EA5E9, 1.0), QCQRHexColor(0x2563EB, 1.0), 35.0);
        style.customEyeColors = YES;
        style.eyeFrameFill = QCQRColorFillGradient(QCQRHexColor(0x0369A1, 1.0), QCQRHexColor(0x1D4ED8, 1.0), 35.0);
        style.eyeBallFill = QCQRColorFillSolid(QCQRHexColor(0x0F172A, 1.0));
        style.backgroundFill = QCQRColorFillSolid(QCQRHexColor(0xF0F9FF, 1.0));
    } else if ([key isEqualToString:@"sunset"]) {
        style.moduleShape = QCQRModuleShapeDiamond;
        style.eyeFrameShape = QCQREyeShapeRounded;
        style.eyeBallShape = QCQREyeShapeDiamond;
        style.dotFill = QCQRColorFillGradient(QCQRHexColor(0xF97316, 1.0), QCQRHexColor(0xDB2777, 1.0), 60.0);
        style.customEyeColors = YES;
        style.eyeFrameFill = QCQRColorFillGradient(QCQRHexColor(0xEA580C, 1.0), QCQRHexColor(0xBE185D, 1.0), 60.0);
        style.eyeBallFill = QCQRColorFillSolid(QCQRHexColor(0x7C2D12, 1.0));
        style.backgroundFill = QCQRColorFillSolid(QCQRHexColor(0xFFF7ED, 1.0));
    } else if ([key isEqualToString:@"forest"]) {
        style.moduleShape = QCQRModuleShapeStar;
        style.eyeFrameShape = QCQREyeShapeCircle;
        style.eyeBallShape = QCQREyeShapeCircle;
        style.dotFill = QCQRColorFillGradient(QCQRHexColor(0x059669, 1.0), QCQRHexColor(0x0D9488, 1.0), 20.0);
        style.customEyeColors = YES;
        style.eyeFrameFill = QCQRColorFillSolid(QCQRHexColor(0x065F46, 1.0));
        style.eyeBallFill = QCQRColorFillSolid(QCQRHexColor(0x022C22, 1.0));
        style.backgroundFill = QCQRColorFillSolid(QCQRHexColor(0xECFDF5, 1.0));
    } else if ([key isEqualToString:@"violet"]) {
        style.moduleShape = QCQRModuleShapeRounded;
        style.eyeFrameShape = QCQREyeShapeDiamond;
        style.eyeBallShape = QCQREyeShapeRounded;
        style.dotFill = QCQRColorFillGradient(QCQRHexColor(0x7C3AED, 1.0), QCQRHexColor(0xC026D3, 1.0), 30.0);
        style.customEyeColors = YES;
        style.eyeFrameFill = QCQRColorFillGradient(QCQRHexColor(0x5B21B6, 1.0), QCQRHexColor(0xA21CAF, 1.0), 30.0);
        style.eyeBallFill = QCQRColorFillSolid(QCQRHexColor(0x312E81, 1.0));
        style.backgroundFill = QCQRColorFillSolid(QCQRHexColor(0xF5F3FF, 1.0));
        style.logoShape = QCQRLogoShapeCircle;
    } else if ([key isEqualToString:@"bars"]) {
        style.moduleShape = QCQRModuleShapeBar;
        style.eyeFrameShape = QCQREyeShapeRounded;
        style.eyeBallShape = QCQREyeShapeRounded;
        style.dotFill = QCQRColorFillGradient(QCQRHexColor(0x1D4ED8, 1.0), QCQRHexColor(0x0891B2, 1.0), 0.0);
        style.backgroundFill = QCQRColorFillSolid(white);
    } else if ([key isEqualToString:@"midnight"]) {
        style.moduleShape = QCQRModuleShapeRounded;
        style.eyeFrameShape = QCQREyeShapeRounded;
        style.eyeBallShape = QCQREyeShapeCircle;
        style.dotFill = QCQRColorFillGradient(QCQRHexColor(0x38BDF8, 1.0), QCQRHexColor(0xA78BFA, 1.0), 40.0);
        style.customEyeColors = YES;
        style.eyeFrameFill = QCQRColorFillGradient(QCQRHexColor(0x38BDF8, 1.0), QCQRHexColor(0x818CF8, 1.0), 40.0);
        style.eyeBallFill = QCQRColorFillSolid(QCQRHexColor(0xF8FAFC, 1.0));
        style.backgroundFill = QCQRColorFillSolid(QCQRHexColor(0x0B1020, 1.0));
        style.logoShape = QCQRLogoShapeCircle;
    } else {
        style.dotFill = QCQRColorFillSolid(black);
        style.backgroundFill = QCQRColorFillSolid(white);
    }
    return style;
}

/// 内部 RGB 浮点颜色，用于内置前景图逐像素生成。
typedef struct {
    double r;
    double g;
    double b;
} QCQRRGB;

static inline QCQRRGB QCQRRGBFromHex(uint32_t rgb) {
    QCQRRGB c;
    c.r = (double)((rgb >> 16) & 0xFF) / 255.0;
    c.g = (double)((rgb >> 8) & 0xFF) / 255.0;
    c.b = (double)(rgb & 0xFF) / 255.0;
    return c;
}

static inline double QCQRClamp01Double(double v) {
    if (v < 0.0) { return 0.0; }
    if (v > 1.0) { return 1.0; }
    return v;
}

static inline double QCQRPosMod(double a, double b) {
    double r = fmod(a, b);
    return r < 0.0 ? r + b : r;
}

static inline QCQRRGB QCQRBlendRGB(QCQRRGB a, QCQRRGB b, double t) {
    double tt = QCQRClamp01Double(t);
    QCQRRGB out;
    out.r = a.r + (b.r - a.r) * tt;
    out.g = a.g + (b.g - a.g) * tt;
    out.b = a.b + (b.b - a.b) * tt;
    return out;
}

static inline QCQRRGB QCQRThreeRGB(QCQRRGB c1, QCQRRGB c2, QCQRRGB c3, double t) {
    double tt = QCQRClamp01Double(t);
    if (tt < 0.5) {
        return QCQRBlendRGB(c1, c2, tt * 2.0);
    }
    return QCQRBlendRGB(c2, c3, tt * 2.0 - 1.0);
}

/// 14 种内置前景图的归一化像素颜色，公式与 Python `_pattern_field` 保持一致。
static inline QCQRRGB QCQRPatternRGB(NSInteger index, double u, double v) {
    NSInteger idx = index % 14;
    if (idx < 0) { idx += 14; }
    QCQRRGB out = QCQRRGBFromHex(0xFFFFFF);
    switch (idx) {
        case 0: {
            double d = hypot(u - 0.5, v - 0.48) / 0.62;
            out = QCQRBlendRGB(QCQRRGBFromHex(0x1E7BFF), QCQRRGBFromHex(0x062B63), d);
            break;
        }
        case 1: {
            double r = hypot(u - 0.5, v - 0.5);
            double ang = atan2(v - 0.5, u - 0.5);
            double t = 0.5 + 0.5 * sin(ang * 3.0 + r * 12.0);
            out = QCQRBlendRGB(QCQRRGBFromHex(0x061422), QCQRRGBFromHex(0x174A66), t * 0.75);
            break;
        }
        case 2: {
            double d = fabs(u - 0.5) + fabs(v - 0.5);
            double band = fmod(floor(d * 9.0), 3.0) / 2.0;
            out = QCQRThreeRGB(QCQRRGBFromHex(0x0553B8), QCQRRGBFromHex(0x0A84E8),
                               QCQRRGBFromHex(0x063B86), band);
            break;
        }
        case 3: {
            double d = hypot(u - 0.5, v - 0.5);
            double ring = QCQRClamp01Double(1.0 - fabs(d - 0.28) / 0.09);
            double outer = QCQRClamp01Double(1.0 - fabs(d - 0.47) / 0.025) * 0.55;
            out = QCQRBlendRGB(QCQRRGBFromHex(0x18406E), QCQRRGBFromHex(0x58AEFF), fmax(ring, outer));
            break;
        }
        case 4: {
            double t = 0.5 + 0.5 * sin((u * 2.2 + v * 1.1 + 0.14 * sin(v * 9.0)) * 6.283185307 * 1.6);
            out = QCQRBlendRGB(QCQRRGBFromHex(0x2AA198), QCQRRGBFromHex(0x126B66), t * 0.85 + v * 0.15);
            break;
        }
        case 5: {
            double t = 0.5 + 0.5 * sin((u * 1.3 - v * 1.1) * 6.283185307 * 2.0 + 0.7);
            out = QCQRThreeRGB(QCQRRGBFromHex(0x6FC49A), QCQRRGBFromHex(0x2C8C63),
                               QCQRRGBFromHex(0x164C37), t);
            break;
        }
        case 6: {
            static const double circles[6][3] = {
                {0.22, 0.24, 0.20}, {0.64, 0.18, 0.16}, {0.40, 0.56, 0.21},
                {0.80, 0.62, 0.18}, {0.56, 0.84, 0.14}, {0.12, 0.78, 0.15},
            };
            double mask = 0.0;
            for (int i = 0; i < 6; i++) {
                double dd = hypot(u - circles[i][0], v - circles[i][1]);
                double m = QCQRClamp01Double((circles[i][2] - dd) / 0.015);
                if (m > mask) { mask = m; }
            }
            out = QCQRBlendRGB(QCQRRGBFromHex(0x33441A), QCQRRGBFromHex(0x9BB248), mask);
            break;
        }
        case 7: {
            double d = hypot(u - 0.5, v - 0.48) / 0.62;
            out = QCQRThreeRGB(QCQRRGBFromHex(0xFFD166), QCQRRGBFromHex(0xFB5607),
                               QCQRRGBFromHex(0x9D1B1B), d);
            break;
        }
        case 8:
            out = QCQRBlendRGB(QCQRRGBFromHex(0xFFB703), QCQRRGBFromHex(0xD62828), u * 0.35 + v * 0.65);
            break;
        case 9: {
            double sband = QCQRPosMod(u + v, 0.34) < 0.17 ? 1.0 : 0.0;
            out = QCQRBlendRGB(QCQRRGBFromHex(0xE76F51), QCQRRGBFromHex(0x2A9D8F), sband);
            break;
        }
        case 10: {
            double sband = QCQRPosMod(u - v + 1.0, 0.32) < 0.16 ? 1.0 : 0.0;
            out = QCQRBlendRGB(QCQRRGBFromHex(0xF4A261), QCQRRGBFromHex(0x2A9D8F), sband);
            break;
        }
        case 11:
            out = QCQRBlendRGB(QCQRRGBFromHex(0xD7263D), QCQRRGBFromHex(0x1B3B8B), (u + v) * 0.5);
            break;
        case 12: {
            double band = fmod(floor((u * 1.3 + v * 0.7) * 6.0), 3.0) / 2.0;
            out = QCQRThreeRGB(QCQRRGBFromHex(0xC1121F), QCQRRGBFromHex(0xF77F00),
                               QCQRRGBFromHex(0x6A040F), band);
            break;
        }
        default: {
            double variation = (sin(u * 48.0) * cos(v * 48.0) + 1.0) * 0.5;
            out = QCQRBlendRGB(QCQRRGBFromHex(0x0B1F33), QCQRRGBFromHex(0x163A55), variation * 0.65);
            break;
        }
    }
    return out;
}

/// 生成 512×512 的内置前景图纹理（调用方需 CGImageRelease）。
static inline CGImageRef _Nullable QCQRCreatePatternImage(NSInteger index) {
    const int texSide = 512;
    size_t bytesPerRow = (size_t)texSide * 4;
    uint8_t *pixels = (uint8_t *)malloc(bytesPerRow * (size_t)texSide);
    if (!pixels) { return NULL; }
    for (int y = 0; y < texSide; y++) {
        double v = ((double)y + 0.5) / (double)texSide;
        uint8_t *row = pixels + (size_t)y * bytesPerRow;
        for (int x = 0; x < texSide; x++) {
            double u = ((double)x + 0.5) / (double)texSide;
            QCQRRGB c = QCQRPatternRGB(index, u, v);
            row[x * 4 + 0] = (uint8_t)lround(QCQRClamp01(c.r) * 255.0);
            row[x * 4 + 1] = (uint8_t)lround(QCQRClamp01(c.g) * 255.0);
            row[x * 4 + 2] = (uint8_t)lround(QCQRClamp01(c.b) * 255.0);
            row[x * 4 + 3] = 255;
        }
    }
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef bitmap = CGBitmapContextCreate(pixels, (size_t)texSide, (size_t)texSide, 8,
                                                bytesPerRow, space,
                                                ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                                 (CGBitmapInfo)kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(space);
    CGImageRef image = NULL;
    if (bitmap) {
        image = CGBitmapContextCreateImage(bitmap);
        CGContextRelease(bitmap);
    }
    free(pixels);
    return image;
}

/// 在当前已翻转（左上角为原点）的上下文中正向绘制 CGImage 至指定矩形。
static inline void QCQRDrawImageUpright(CGContextRef ctx, CGImageRef image, CGRect rect) {
    if (!image || rect.size.width <= 0.0 || rect.size.height <= 0.0) { return; }
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, CGRectGetMinX(rect), CGRectGetMaxY(rect));
    CGContextScaleCTM(ctx, 1.0, -1.0);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextSetShouldAntialias(ctx, true);
    CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, rect.size.width, rect.size.height), image);
    CGContextRestoreGState(ctx);
}

/// 以纯色 / 线性渐变 / 径向渐变 / 内置图案 / 自定义前景图填充指定矩形（调用方负责裁剪区域）。
/// patternImage 为按需生成的内置图案纹理；customImage 为调用方传入的自定义图片（优先于 patternImage）。
static inline void QCQRDrawColorFillConfigured(CGContextRef ctx, QCQRColorFill fill, CGRect rect,
                                               CGImageRef _Nullable patternImage,
                                               CGImageRef _Nullable customImage) {
    if (fill.mode == QCQRColorFillModeImage) {
        if (customImage) {
            QCQRDrawImageUpright(ctx, customImage, rect);
            return;
        }
        if (patternImage) {
            QCQRDrawImageUpright(ctx, patternImage, rect);
            return;
        }
        CGContextSetRGBFillColor(ctx, fill.startColor.red, fill.startColor.green,
                                 fill.startColor.blue, fill.startColor.alpha);
        CGContextFillRect(ctx, rect);
        return;
    }
    BOOL sameColor = (fill.startColor.red == fill.endColor.red &&
                      fill.startColor.green == fill.endColor.green &&
                      fill.startColor.blue == fill.endColor.blue);
    if ((fill.mode != QCQRColorFillModeLinearGradient &&
         fill.mode != QCQRColorFillModeRadialGradient) || sameColor) {
        CGContextSetRGBFillColor(ctx, fill.startColor.red, fill.startColor.green,
                                 fill.startColor.blue, fill.startColor.alpha);
        CGContextFillRect(ctx, rect);
        return;
    }
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    if (!space) {
        CGContextSetRGBFillColor(ctx, fill.startColor.red, fill.startColor.green,
                                 fill.startColor.blue, fill.startColor.alpha);
        CGContextFillRect(ctx, rect);
        return;
    }
    CGFloat comps[8] = {
        fill.startColor.red, fill.startColor.green, fill.startColor.blue, fill.startColor.alpha,
        fill.endColor.red, fill.endColor.green, fill.endColor.blue, fill.endColor.alpha,
    };
    CGGradientRef grad = CGGradientCreateWithColorComponents(space, comps, NULL, 2);
    CGColorSpaceRelease(space);
    if (!grad) {
        CGContextSetRGBFillColor(ctx, fill.startColor.red, fill.startColor.green,
                                 fill.startColor.blue, fill.startColor.alpha);
        CGContextFillRect(ctx, rect);
        return;
    }
    CGPoint center = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    if (fill.mode == QCQRColorFillModeRadialGradient) {
        CGFloat radius = (CGFloat)hypot((double)rect.size.width * 0.5, (double)rect.size.height * 0.5);
        CGContextDrawRadialGradient(ctx, grad, center, 0.0, center, radius,
                                    kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(grad);
        return;
    }
    double radians = (double)fill.angle * 3.14159265358979323846 / 180.0;
    CGFloat dx = (CGFloat)cos(radians);
    CGFloat dy = (CGFloat)sin(radians);
    CGFloat halfProjection = (CGFloat)(fabs((double)dx) * rect.size.width * 0.5 +
                                      fabs((double)dy) * rect.size.height * 0.5);
    CGPoint start = CGPointMake(center.x - dx * halfProjection, center.y - dy * halfProjection);
    CGPoint end = CGPointMake(center.x + dx * halfProjection, center.y + dy * halfProjection);
    CGContextDrawLinearGradient(ctx, grad, start, end,
                                kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(grad);
}

/// 兼容旧调用：纯色 / 线性渐变填充。
static inline void QCQRDrawColorFill(CGContextRef ctx, QCQRColorFill fill, CGRect rect) {
    QCQRDrawColorFillConfigured(ctx, fill, rect, NULL, NULL);
}

/// 向路径追加四角星（24 段幂次凹边多边形），几何与 Python `_draw_star_polygon` 一致。
static inline void QCQRAddStarSubpath(CGMutablePathRef path, CGFloat cx, CGFloat cy,
                                      CGFloat radius, double exponent) {
    const int steps = 24;
    for (int i = 0; i < steps; i++) {
        double t = 2.0 * 3.14159265358979323846 * (double)i / (double)steps;
        double c = cos(t);
        double s = sin(t);
        CGFloat x = cx + radius * (CGFloat)(copysign(pow(fabs(c), exponent), c));
        CGFloat y = cy + radius * (CGFloat)(copysign(pow(fabs(s), exponent), s));
        if (i == 0) {
            CGPathMoveToPoint(path, NULL, x, y);
        } else {
            CGPathAddLineToPoint(path, NULL, x, y);
        }
    }
    CGPathCloseSubpath(path);
}

/// 向路径追加可分别指定四角圆角半径的矩形轮廓（与 Python `_rrect_points` 对齐）。
static inline void QCQRAddRoundedRectSubpath(CGMutablePathRef path, CGRect rect,
                                             CGFloat rTL, CGFloat rTR, CGFloat rBR, CGFloat rBL) {
    CGFloat x0 = CGRectGetMinX(rect), y0 = CGRectGetMinY(rect);
    CGFloat x1 = CGRectGetMaxX(rect), y1 = CGRectGetMaxY(rect);
    CGFloat limit = MIN(rect.size.width, rect.size.height) * 0.5;
    if (limit < 0.0) { limit = 0.0; }
    rTL = MIN(MAX(0.0, rTL), limit);
    rTR = MIN(MAX(0.0, rTR), limit);
    rBR = MIN(MAX(0.0, rBR), limit);
    rBL = MIN(MAX(0.0, rBL), limit);
    const int steps = 8;
    struct { CGFloat cx, cy, r, a0, a1; } corners[4] = {
        {x0 + rTL, y0 + rTL, rTL, 180.0, 270.0},
        {x1 - rTR, y0 + rTR, rTR, 270.0, 360.0},
        {x1 - rBR, y1 - rBR, rBR, 0.0, 90.0},
        {x0 + rBL, y1 - rBL, rBL, 90.0, 180.0},
    };
    BOOL first = YES;
    for (int ci = 0; ci < 4; ci++) {
        if (corners[ci].r <= 1e-6) {
            CGPoint p = CGPointMake(corners[ci].cx, corners[ci].cy);
            if (first) { CGPathMoveToPoint(path, NULL, p.x, p.y); first = NO; }
            else { CGPathAddLineToPoint(path, NULL, p.x, p.y); }
            continue;
        }
        for (int i = 0; i <= steps; i++) {
            double ang = (double)(corners[ci].a0 + (corners[ci].a1 - corners[ci].a0) * (double)i / (double)steps)
                         * 3.14159265358979323846 / 180.0;
            CGFloat px = corners[ci].cx + corners[ci].r * (CGFloat)cos(ang);
            CGFloat py = corners[ci].cy + corners[ci].r * (CGFloat)sin(ang);
            if (first) { CGPathMoveToPoint(path, NULL, px, py); first = NO; }
            else { CGPathAddLineToPoint(path, NULL, px, py); }
        }
    }
    CGPathCloseSubpath(path);
}

/// 向路径追加横向透镜（眼睛）轮廓。
static inline void QCQRAddLensSubpath(CGMutablePathRef path, CGRect rect) {
    CGFloat x0 = CGRectGetMinX(rect), x1 = CGRectGetMaxX(rect);
    CGFloat cy = CGRectGetMidY(rect);
    CGFloat ry = rect.size.height * 0.5;
    const int steps = 24;
    BOOL first = YES;
    for (int i = 0; i <= steps; i++) {
        double s = (double)i / (double)steps;
        double taper = pow(sin(3.14159265358979323846 * s), 0.72);
        CGFloat x = x0 + (x1 - x0) * (CGFloat)s;
        CGFloat y = cy - ry * (CGFloat)taper;
        if (first) { CGPathMoveToPoint(path, NULL, x, y); first = NO; }
        else { CGPathAddLineToPoint(path, NULL, x, y); }
    }
    for (int i = steps; i >= 0; i--) {
        double s = (double)i / (double)steps;
        double taper = pow(sin(3.14159265358979323846 * s), 0.72);
        CGFloat x = x0 + (x1 - x0) * (CGFloat)s;
        CGFloat y = cy + ry * (CGFloat)taper;
        CGPathAddLineToPoint(path, NULL, x, y);
    }
    CGPathCloseSubpath(path);
}

static inline void QCQRAddDiamondSubpath(CGMutablePathRef path, CGRect rect, CGFloat half) {
    CGFloat cx = CGRectGetMidX(rect);
    CGFloat cy = CGRectGetMidY(rect);
    CGPathMoveToPoint(path, NULL, cx, cy - half);
    CGPathAddLineToPoint(path, NULL, cx + half, cy);
    CGPathAddLineToPoint(path, NULL, cx, cy + half);
    CGPathAddLineToPoint(path, NULL, cx - half, cy);
    CGPathCloseSubpath(path);
}

/// 向路径追加单个形状子路径：0 方形、1 圆角、2 圆形、3 菱形。
static inline void QCQRAddShapeSubpath(CGMutablePathRef path, CGRect rect, NSInteger shape, CGFloat roundedRadius) {
    switch (shape) {
        case 1: {
            // 圆角半径为 0 时保持直角；仅对正值做上限收敛，避免把 0 误当作默认圆角。
            CGFloat radius = (isfinite((double)roundedRadius) && roundedRadius > 0.0) ? roundedRadius : 0.0;
            CGFloat limit = MIN(rect.size.width, rect.size.height) * 0.5;
            if (radius > limit) { radius = limit; }
            if (radius <= 0.0) {
                CGPathAddRect(path, NULL, rect);
            } else {
                CGPathAddRoundedRect(path, NULL, rect, radius, radius);
            }
            break;
        }
        case 2:
            CGPathAddEllipseInRect(path, NULL, rect);
            break;
        case 3: {
            CGFloat half = MIN(rect.size.width, rect.size.height) * 0.5;
            QCQRAddDiamondSubpath(path, rect, half);
            break;
        }
        default:
            CGPathAddRect(path, NULL, rect);
            break;
    }
}

/// 向路径追加单个数据码点形状（14 种 + 兼容别名）。
/// darkRight / darkDown 用于液化、网格等需要读取相邻深色模块的连通形状。
static inline void QCQRAddModuleSubpath(CGMutablePathRef path, CGRect rect, QCQRModuleShape shape,
                                        CGFloat cell, int row, int col,
                                        BOOL darkRight, BOOL darkDown) {
    CGFloat cx = CGRectGetMidX(rect), cy = CGRectGetMidY(rect);
    switch (shape) {
        case QCQRModuleShapeRounded: {
            CGFloat radius = MAX(1.0, cell * 0.24);
            CGFloat limit = cell * 0.5;
            if (radius > limit) { radius = limit; }
            CGPathAddRoundedRect(path, NULL, rect, radius, radius);
            break;
        }
        case QCQRModuleShapeCircle: {
            CGFloat inset = cell * 0.08;
            CGPathAddEllipseInRect(path, NULL, CGRectInset(rect, inset, inset));
            break;
        }
        case QCQRModuleShapeDotSmall: {
            CGFloat inset = cell * 0.22;
            CGPathAddEllipseInRect(path, NULL, CGRectInset(rect, inset, inset));
            break;
        }
        case QCQRModuleShapeDotSquare: {
            CGFloat inset = cell * 0.24;
            CGPathAddRect(path, NULL, CGRectInset(rect, inset, inset));
            break;
        }
        case QCQRModuleShapeDiamond: {
            CGFloat half = cell * 0.5 - MAX(0.5, cell * 0.02);
            QCQRAddDiamondSubpath(path, rect, half);
            break;
        }
        case QCQRModuleShapeStar: {
            QCQRAddStarSubpath(path, cx, cy, cell * 0.5, 2.5);
            break;
        }
        case QCQRModuleShapeStarThin: {
            QCQRAddStarSubpath(path, cx, cy, cell * 0.48, 2.9);
            break;
        }
        case QCQRModuleShapeTile: {
            CGFloat inset = cell * 0.11;
            CGRect box = CGRectInset(rect, inset, inset);
            CGFloat radius = MIN(cell * 0.24, box.size.width * 0.5);
            CGPathAddRoundedRect(path, NULL, box, radius, radius);
            break;
        }
        case QCQRModuleShapeStripe:
        case QCQRModuleShapeHStripe:
        case QCQRModuleShapeVStripe: {
            BOOL horiz = (shape == QCQRModuleShapeHStripe) ||
                         (shape == QCQRModuleShapeStripe && ((row * 5 + col * 3) % 3) == 0);
            CGFloat bw = horiz ? cell * 0.78 : cell * 0.38;
            CGFloat bh = horiz ? cell * 0.38 : cell * 0.78;
            CGRect bar = CGRectMake(cx - bw * 0.5, cy - bh * 0.5, bw, bh);
            CGFloat radius = MIN(bw, bh) * 0.5;
            CGPathAddRoundedRect(path, NULL, bar, radius, radius);
            break;
        }
        case QCQRModuleShapeLiquid:
        case QCQRModuleShapeLiquidRound: {
            CGFloat connectW = cell * 0.62;
            if (darkRight) {
                CGRect h = CGRectMake(cx, cy - connectW * 0.5, cell, connectW);
                CGPathAddRoundedRect(path, NULL, h, connectW * 0.5, connectW * 0.5);
                CGPathAddEllipseInRect(path, NULL, CGRectMake(cx + cell - connectW * 0.5,
                                                              cy - connectW * 0.5,
                                                              connectW, connectW));
            }
            if (darkDown) {
                CGRect v = CGRectMake(cx - connectW * 0.5, cy, connectW, cell);
                CGPathAddRoundedRect(path, NULL, v, connectW * 0.5, connectW * 0.5);
                CGPathAddEllipseInRect(path, NULL, CGRectMake(cx - connectW * 0.5,
                                                              cy + cell - connectW * 0.5,
                                                              connectW, connectW));
            }
            if (shape == QCQRModuleShapeLiquidRound) {
                CGPathAddEllipseInRect(path, NULL, CGRectInset(rect, -cell * 0.05, -cell * 0.05));
            } else {
                int kind = (row * 7 + col * 13) % 3;
                if (kind == 0) {
                    CGFloat r = MIN(cell * 0.36, cell * 0.5);
                    CGPathAddRoundedRect(path, NULL, rect, r, r);
                } else if (kind == 1) {
                    CGPathAddEllipseInRect(path, NULL, CGRectInset(rect, cell * 0.04, cell * 0.04));
                } else {
                    CGFloat r = MIN(cell * 0.22, cell * 0.5);
                    CGPathAddRoundedRect(path, NULL, rect, r, r);
                }
            }
            break;
        }
        case QCQRModuleShapeGrid: {
            CGFloat inset = cell * 0.16;
            CGPathAddRect(path, NULL, CGRectInset(rect, inset, inset));
            CGFloat bar = MAX(1.0, (CGFloat)lround((double)(cell * 0.24)));
            if (darkRight) {
                CGPathAddRect(path, NULL, CGRectMake(cx, cy - bar * 0.5, cell, bar));
            }
            if (darkDown) {
                CGPathAddRect(path, NULL, CGRectMake(cx - bar * 0.5, cy, bar, cell));
            }
            break;
        }
        default:
            CGPathAddRect(path, NULL, rect);
            break;
    }
}

/// 判断模块是否位于三个 7×7 定位码眼区域。
static inline BOOL QCQRModuleIsEye(int row, int col, int dim) {
    return (row < 7 && col < 7) ||
           (row < 7 && col >= dim - 7) ||
           (row >= dim - 7 && col < 7);
}

/// 向路径追加一个定位码眼外框（外形状 + 内孔，配合奇偶填充规则）。
/// 按码眼方位镜像四角圆角半径：右列水平翻转、下行垂直翻转（基准为左上码眼朝向）。
static inline void QCQRMirrorEyeRadii(CGFloat *rTL, CGFloat *rTR, CGFloat *rBR, CGFloat *rBL,
                                      BOOL mirrorH, BOOL mirrorV) {
    CGFloat tl = *rTL, tr = *rTR, br = *rBR, bl = *rBL;
    if (mirrorH) {
        CGFloat t = tl; tl = tr; tr = t;
        t = bl; bl = br; br = t;
    }
    if (mirrorV) {
        CGFloat t = tl; tl = bl; bl = t;
        t = tr; tr = br; br = t;
    }
    *rTL = tl; *rTR = tr; *rBR = br; *rBL = bl;
}

static inline void QCQRAddEyeFrameSubpaths(CGMutablePathRef path, CGFloat x, CGFloat y,
                                           CGFloat cell, QCQREyeShape shape,
                                           BOOL mirrorH, BOOL mirrorV) {
    CGRect outer = CGRectMake(x, y, 7.0 * cell, 7.0 * cell);
    CGFloat inset = 1.0 * cell;
    switch (shape) {
        case QCQREyeShapeRoundedBold: inset = 1.35 * cell; break;
        case QCQREyeShapeRoundedMedium: inset = 1.05 * cell; break;
        case QCQREyeShapeRoundedThin: inset = 0.72 * cell; break;
        case QCQREyeShapeCircleBold: inset = 1.15 * cell; break;
        case QCQREyeShapeCircleThin: inset = 0.65 * cell; break;
        case QCQREyeShapeStar: inset = 1.05 * cell; break;
        default: inset = 1.0 * cell; break;
    }
    CGRect inner = CGRectInset(outer, inset, inset);
    switch (shape) {
        case QCQREyeShapeRounded:
            CGPathAddRoundedRect(path, NULL, outer, cell * 1.15, cell * 1.15);
            CGPathAddRoundedRect(path, NULL, inner, cell * 0.65, cell * 0.65);
            break;
        case QCQREyeShapeRoundedBold:
            CGPathAddRoundedRect(path, NULL, outer, cell * 1.55, cell * 1.55);
            CGPathAddRoundedRect(path, NULL, inner, cell * 1.0, cell * 1.0);
            break;
        case QCQREyeShapeRoundedMedium:
            CGPathAddRoundedRect(path, NULL, outer, cell * 1.15, cell * 1.15);
            CGPathAddRoundedRect(path, NULL, inner, cell * 0.72, cell * 0.72);
            break;
        case QCQREyeShapeRoundedThin:
            CGPathAddRoundedRect(path, NULL, outer, cell * 0.85, cell * 0.85);
            CGPathAddRoundedRect(path, NULL, inner, cell * 0.5, cell * 0.5);
            break;
        case QCQREyeShapeCircle:
        case QCQREyeShapeCircleBold:
        case QCQREyeShapeCircleThin:
            CGPathAddEllipseInRect(path, NULL, outer);
            CGPathAddEllipseInRect(path, NULL, inner);
            break;
        case QCQREyeShapeDiamond:
            QCQRAddDiamondSubpath(path, outer, 3.5 * cell);
            QCQRAddDiamondSubpath(path, inner, 2.5 * cell);
            break;
        case QCQREyeShapeStar: {
            CGFloat cx = CGRectGetMidX(outer), cy = CGRectGetMidY(outer);
            QCQRAddStarSubpath(path, cx, cy, 3.5 * cell, 2.5);
            QCQRAddStarSubpath(path, cx, cy, inner.size.width * 0.5, 2.5);
            break;
        }
        case QCQREyeShapeBubble: {
            CGFloat tl = cell * 1.85, tr = cell * 0.15, br = cell * 1.85, bl = cell * 1.85;
            QCQRMirrorEyeRadii(&tl, &tr, &br, &bl, mirrorH, mirrorV);
            QCQRAddRoundedRectSubpath(path, outer, tl, tr, br, bl);
            tl = cell * 1.0; tr = cell * 0.10; br = cell * 1.0; bl = cell * 1.0;
            QCQRMirrorEyeRadii(&tl, &tr, &br, &bl, mirrorH, mirrorV);
            QCQRAddRoundedRectSubpath(path, inner, tl, tr, br, bl);
            break;
        }
        case QCQREyeShapeEye: {
            CGFloat tl = 0.0, tr = cell * 1.85, br = 0.0, bl = cell * 1.85;
            QCQRMirrorEyeRadii(&tl, &tr, &br, &bl, mirrorH, mirrorV);
            QCQRAddRoundedRectSubpath(path, outer, tl, tr, br, bl);
            tl = 0.0; tr = cell * 1.0; br = 0.0; bl = cell * 1.0;
            QCQRMirrorEyeRadii(&tl, &tr, &br, &bl, mirrorH, mirrorV);
            QCQRAddRoundedRectSubpath(path, inner, tl, tr, br, bl);
            break;
        }
        case QCQREyeShapeSingleRounded: {
            CGFloat tl = cell * 1.85, tr = 0.0, br = 0.0, bl = 0.0;
            QCQRMirrorEyeRadii(&tl, &tr, &br, &bl, mirrorH, mirrorV);
            QCQRAddRoundedRectSubpath(path, outer, tl, tr, br, bl);
            tl = cell * 1.0; tr = 0.0; br = 0.0; bl = 0.0;
            QCQRMirrorEyeRadii(&tl, &tr, &br, &bl, mirrorH, mirrorV);
            QCQRAddRoundedRectSubpath(path, inner, tl, tr, br, bl);
            break;
        }
        default:
            CGPathAddRect(path, NULL, outer);
            CGPathAddRect(path, NULL, inner);
            break;
    }
}

/// 向路径追加定位码眼内点（3×3 模块；四码眼使用更小的 2.4×2.4 模块方点）。
static inline void QCQRAddEyeBallSubpath(CGMutablePathRef path, CGFloat x, CGFloat y,
                                         CGFloat cell, QCQREyeShape shape,
                                         BOOL mirrorH, BOOL mirrorV) {
    BOOL fourEye = (shape == QCQREyeShapeFourEye);
    CGRect box = fourEye
        ? CGRectMake(x + 2.3 * cell, y + 2.3 * cell, 2.4 * cell, 2.4 * cell)
        : CGRectMake(x + 2.0 * cell, y + 2.0 * cell, 3.0 * cell, 3.0 * cell);
    switch (shape) {
        case QCQREyeShapeRounded:
            CGPathAddRoundedRect(path, NULL, box, cell * 0.22, cell * 0.22);
            break;
        case QCQREyeShapeRoundedBold:
            CGPathAddRoundedRect(path, NULL, box, cell * 0.34, cell * 0.34);
            break;
        case QCQREyeShapeRoundedMedium:
            CGPathAddRoundedRect(path, NULL, box, cell * 0.26, cell * 0.26);
            break;
        case QCQREyeShapeRoundedThin:
            CGPathAddRoundedRect(path, NULL, box, cell * 0.18, cell * 0.18);
            break;
        case QCQREyeShapeCircle:
        case QCQREyeShapeCircleBold:
        case QCQREyeShapeCircleThin:
            CGPathAddEllipseInRect(path, NULL, box);
            break;
        case QCQREyeShapeBubble: {
            CGFloat tl = cell * 0.90, tr = cell * 0.18, br = cell * 0.90, bl = cell * 0.90;
            QCQRMirrorEyeRadii(&tl, &tr, &br, &bl, mirrorH, mirrorV);
            QCQRAddRoundedRectSubpath(path, box, tl, tr, br, bl);
            break;
        }
        case QCQREyeShapeEye: {
            CGFloat tl = 0.0, tr = cell * 0.90, br = 0.0, bl = cell * 0.90;
            QCQRMirrorEyeRadii(&tl, &tr, &br, &bl, mirrorH, mirrorV);
            QCQRAddRoundedRectSubpath(path, box, tl, tr, br, bl);
            break;
        }
        case QCQREyeShapeSingleRounded: {
            CGFloat tl = cell * 0.90, tr = 0.0, br = 0.0, bl = 0.0;
            QCQRMirrorEyeRadii(&tl, &tr, &br, &bl, mirrorH, mirrorV);
            QCQRAddRoundedRectSubpath(path, box, tl, tr, br, bl);
            break;
        }
        case QCQREyeShapeDiamond:
            QCQRAddDiamondSubpath(path, box, MIN(box.size.width, box.size.height) * 0.5);
            break;
        case QCQREyeShapeStar:
            QCQRAddStarSubpath(path, CGRectGetMidX(box), CGRectGetMidY(box),
                               MIN(box.size.width, box.size.height) * 0.5, 2.6);
            break;
        default:
            CGPathAddRect(path, NULL, box);
            break;
    }
}

/// 以指定路径裁剪并填充颜色（evenOdd 为 YES 时使用奇偶规则处理码眼镂空）。
static inline void QCQRFillPathWithStyle(CGContextRef ctx, CGPathRef path, QCQRColorFill fill,
                                         CGRect fullRect, BOOL evenOdd,
                                         CGImageRef _Nullable patternImage,
                                         CGImageRef _Nullable customImage) {
    if (CGPathIsEmpty(path)) { return; }
    CGContextSaveGState(ctx);
    CGContextAddPath(ctx, path);
    if (evenOdd) {
        CGContextEOClip(ctx);
    } else {
        CGContextClip(ctx);
    }
    QCQRDrawColorFillConfigured(ctx, fill, fullRect, patternImage, customImage);
    CGContextRestoreGState(ctx);
}

/// 在已翻转（左上角为原点）的上下文中绘制中心 Logo（含底色留白与形状裁剪）。
static inline void QCQRDrawConfiguredLogo(CGContextRef ctx, CGImageRef _Nullable logoImage,
                                          QCQRCodeStyle style, int side) {
    if (!logoImage || style.logoScale <= 0.0) { return; }
    CGFloat scaleFactor = style.logoScale;
    if (scaleFactor < 0.06) { scaleFactor = 0.06; }
    if (scaleFactor > 0.35) { scaleFactor = 0.35; }
    CGFloat paddingRatio = style.logoPadding;
    if (paddingRatio < 0.0) { paddingRatio = 0.0; }
    if (paddingRatio > 0.25) { paddingRatio = 0.25; }
    CGFloat cornerRadiusRatio = style.logoCornerRadius;
    if (cornerRadiusRatio < 0.0) { cornerRadiusRatio = 0.0; }
    if (cornerRadiusRatio > 0.5) { cornerRadiusRatio = 0.5; }

    int logoBox = (int)lround((double)side * (double)scaleFactor);
    if (logoBox < 8) { logoBox = 8; }
    int pad = (int)lround((double)logoBox * (double)paddingRatio);
    int backingSide = logoBox + pad * 2;
    if (backingSide > side) { backingSide = side; }
    logoBox = backingSide - pad * 2;
    if (logoBox <= 0) { return; }
    CGFloat centerX = (CGFloat)side * 0.5;
    CGFloat centerY = (CGFloat)side * 0.5;
    CGFloat backX = floor(centerX - (CGFloat)backingSide * 0.5);
    CGFloat backY = floor(centerY - (CGFloat)backingSide * 0.5);
    CGRect backRect = CGRectMake(backX, backY, (CGFloat)backingSide, (CGFloat)backingSide);

    NSInteger shapeCode = 0;
    if (style.logoShape == QCQRLogoShapeRounded) { shapeCode = 1; }
    else if (style.logoShape == QCQRLogoShapeCircle) { shapeCode = 2; }

    if (pad > 0 || shapeCode != 0) {
        CGMutablePathRef backPath = CGPathCreateMutable();
        if (backPath) {
            QCQRAddShapeSubpath(backPath, backRect, shapeCode,
                                (CGFloat)backingSide * (shapeCode == 1 ? cornerRadiusRatio : 0.22));
            CGContextSaveGState(ctx);
            CGContextAddPath(ctx, backPath);
            CGContextClip(ctx);
            CGContextSetRGBFillColor(ctx, style.logoBackgroundColor.red, style.logoBackgroundColor.green,
                                     style.logoBackgroundColor.blue, style.logoBackgroundColor.alpha);
            CGContextFillRect(ctx, backRect);
            CGContextRestoreGState(ctx);
            CGPathRelease(backPath);
        }
    }

    size_t imageW = CGImageGetWidth(logoImage);
    size_t imageH = CGImageGetHeight(logoImage);
    if (imageW == 0 || imageH == 0) { return; }
    CGFloat drawScale = MIN((CGFloat)logoBox / (CGFloat)imageW,
                            (CGFloat)logoBox / (CGFloat)imageH);
    CGFloat drawW = (CGFloat)imageW * drawScale;
    CGFloat drawH = (CGFloat)imageH * drawScale;
    if (drawW < 1.0) { drawW = 1.0; }
    if (drawH < 1.0) { drawH = 1.0; }
    CGFloat drawX = floor(centerX - drawW * 0.5);
    CGFloat drawY = floor(centerY - drawH * 0.5);
    CGRect drawRect = CGRectMake(drawX, drawY, drawW, drawH);

    CGContextSaveGState(ctx);
    if (shapeCode != 0) {
        CGMutablePathRef clipPath = CGPathCreateMutable();
        if (clipPath) {
            QCQRAddShapeSubpath(clipPath, drawRect, shapeCode,
                                MIN(drawW, drawH) * (shapeCode == 1 ? cornerRadiusRatio : 0.22));
            CGContextAddPath(ctx, clipPath);
            CGContextClip(ctx);
            CGPathRelease(clipPath);
        }
    }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextSetShouldAntialias(ctx, true);
    CGContextTranslateCTM(ctx, drawX, drawY + drawH);
    CGContextScaleCTM(ctx, 1.0, -1.0);
    CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, drawW, drawH), logoImage);
    CGContextRestoreGState(ctx);
}

/// 判断颜色四个分量是否均为有限值，避免 NaN/Inf 写入 CoreGraphics 渐变导致整块背景或码眼漏绘。
static inline BOOL QCQRColorIsFinite(QCQRColor color) {
    return isfinite((double)color.red) && isfinite((double)color.green) &&
           isfinite((double)color.blue) && isfinite((double)color.alpha);
}

/// 判断矩阵单元格是否为非码眼深色模块。
static inline BOOL QCQRMatrixModuleIsDark(const bool *mat, int dim, int row, int col) {
    if (row < 0 || row >= dim || col < 0 || col >= dim) { return NO; }
    return mat[row * dim + col] && !QCQRModuleIsEye(row, col, dim);
}

/// 将模块矩阵按可配置样式渲染为 RGBA 位图（支持自定义前景图 / 背景图）。
static inline CGImageRef _Nullable QCQRRenderConfiguredStyleMatrixWithFillImages(
    const bool *mat, int dim, int quietZone, int pixelSize, QCQRCodeStyle style,
    CGImageRef _Nullable logoImage,
    CGImageRef _Nullable foregroundImage,
    CGImageRef _Nullable backgroundImage,
    NSError * _Nullable * _Nullable error) CF_RETURNS_RETAINED {
    QCQRColorFillMode fgMode = style.dotFill.mode;
    QCQRColorFillMode bgMode = style.backgroundFill.mode;
    if (style.moduleShape < QCQRModuleShapeSquare || style.moduleShape > QCQRModuleShapeDotSquare ||
        style.eyeFrameShape < QCQREyeShapeSquare || style.eyeFrameShape > QCQREyeShapeFourEye ||
        style.eyeBallShape < QCQREyeShapeSquare || style.eyeBallShape > QCQREyeShapeFourEye ||
        style.logoShape < QCQRLogoShapeOriginal || style.logoShape > QCQRLogoShapeCircle ||
        style.dotFill.mode < QCQRColorFillModeSolid || style.dotFill.mode > QCQRColorFillModeRadialGradient ||
        style.eyeFrameFill.mode < QCQRColorFillModeSolid || style.eyeFrameFill.mode > QCQRColorFillModeRadialGradient ||
        style.eyeBallFill.mode < QCQRColorFillModeSolid || style.eyeBallFill.mode > QCQRColorFillModeRadialGradient ||
        style.backgroundFill.mode < QCQRColorFillModeSolid || style.backgroundFill.mode > QCQRColorFillModeRadialGradient ||
        style.dotFill.patternIndex < -1 || style.dotFill.patternIndex > 13 ||
        style.eyeFrameFill.patternIndex < -1 || style.eyeFrameFill.patternIndex > 13 ||
        style.eyeBallFill.patternIndex < -1 || style.eyeBallFill.patternIndex > 13 ||
        style.backgroundFill.patternIndex < -1 || style.backgroundFill.patternIndex > 13 ||
        !isfinite((double)style.logoScale) || !isfinite((double)style.logoPadding) ||
        !isfinite((double)style.logoCornerRadius) ||
        !isfinite((double)style.dotFill.angle) || !isfinite((double)style.eyeFrameFill.angle) ||
        !isfinite((double)style.eyeBallFill.angle) || !isfinite((double)style.backgroundFill.angle) ||
        !QCQRColorIsFinite(style.dotFill.startColor) || !QCQRColorIsFinite(style.dotFill.endColor) ||
        !QCQRColorIsFinite(style.eyeFrameFill.startColor) || !QCQRColorIsFinite(style.eyeFrameFill.endColor) ||
        !QCQRColorIsFinite(style.eyeBallFill.startColor) || !QCQRColorIsFinite(style.eyeBallFill.endColor) ||
        !QCQRColorIsFinite(style.backgroundFill.startColor) || !QCQRColorIsFinite(style.backgroundFill.endColor) ||
        !QCQRColorIsFinite(style.logoBackgroundColor)) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: invalid QR code style");
        }
        return NULL;
    }
    (void)fgMode;
    (void)bgMode;
    int totalModules = dim + quietZone * 2;
    int scale = pixelSize / totalModules;
    if (scale < 1) { scale = 1; }
    int contentSize = totalModules * scale;
    int side = contentSize > pixelSize ? contentSize : pixelSize;
    int offset = (side - contentSize) / 2;
    CGFloat cell = (CGFloat)scale;

    size_t bytesPerRow = (size_t)side * 4;
    uint8_t *pixels = (uint8_t *)calloc((size_t)side, bytesPerRow);
    if (!pixels) {
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: out of memory"); }
        return NULL;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixels, (size_t)side, (size_t)side, 8,
                                             bytesPerRow, colorSpace,
                                             ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                              (CGBitmapInfo)kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(colorSpace);
    if (!ctx) {
        free(pixels);
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: failed to create QR style context"); }
        return NULL;
    }
    // 统一使用左上角为原点的绘图坐标，便于与模块网格对齐。
    CGContextTranslateCTM(ctx, 0.0, (CGFloat)side);
    CGContextScaleCTM(ctx, 1.0, -1.0);
    CGContextSetShouldAntialias(ctx, true);
    CGRect fullRect = CGRectMake(0.0, 0.0, (CGFloat)side, (CGFloat)side);

    // 1. 背景（纯色 / 线性渐变 / 径向渐变 / 前景图）
    // 内置图案与自定义图片互斥：指定 patternIndex >= 0 时优先内置图案，否则使用自定义图片。
    CGImageRef bgCustomImage = (style.backgroundFill.mode == QCQRColorFillModeImage &&
                                style.backgroundFill.patternIndex < 0) ? backgroundImage : NULL;
    CGImageRef dotCustomImage = (style.dotFill.mode == QCQRColorFillModeImage &&
                                 style.dotFill.patternIndex < 0) ? foregroundImage : NULL;
    CGImageRef bgPattern = NULL;
    if (style.backgroundFill.mode == QCQRColorFillModeImage &&
        style.backgroundFill.patternIndex >= 0) {
        bgPattern = QCQRCreatePatternImage(style.backgroundFill.patternIndex);
    }
    QCQRDrawColorFillConfigured(ctx, style.backgroundFill, fullRect, bgPattern, bgCustomImage);

    // 2. 收集数据码点、码眼外框与码眼内点路径
    CGMutablePathRef dotPath = CGPathCreateMutable();
    CGMutablePathRef framePath = CGPathCreateMutable();
    CGMutablePathRef ballPath = CGPathCreateMutable();
    if (!dotPath || !framePath || !ballPath) {
        if (dotPath) { CGPathRelease(dotPath); }
        if (framePath) { CGPathRelease(framePath); }
        if (ballPath) { CGPathRelease(ballPath); }
        if (bgPattern) { CGImageRelease(bgPattern); }
        CGContextRelease(ctx);
        free(pixels);
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: out of memory"); }
        return NULL;
    }
    CGFloat originX = (CGFloat)offset + (CGFloat)quietZone * cell;
    CGFloat originY = originX;
    if (style.moduleShape == QCQRModuleShapeBar) {
        CGFloat barHeight = cell * 0.62;
        CGFloat insetY = (cell - barHeight) * 0.5;
        for (int row = 0; row < dim; row++) {
            int col = 0;
            while (col < dim) {
                if (QCQRModuleIsEye(row, col, dim) || !mat[row * dim + col]) {
                    col++;
                    continue;
                }
                int start = col;
                while (col < dim && !QCQRModuleIsEye(row, col, dim) && mat[row * dim + col]) {
                    col++;
                }
                int end = col;
                CGFloat x0 = originX + (CGFloat)start * cell;
                CGFloat x1 = originX + (CGFloat)end * cell;
                CGFloat y0 = originY + (CGFloat)row * cell + insetY;
                CGRect barRect = CGRectMake(x0, y0, x1 - x0, barHeight);
                CGPathAddRoundedRect(dotPath, NULL, barRect, barHeight * 0.5, barHeight * 0.5);
            }
        }
    } else {
        for (int row = 0; row < dim; row++) {
            for (int col = 0; col < dim; col++) {
                if (!mat[row * dim + col] || QCQRModuleIsEye(row, col, dim)) { continue; }
                CGRect rect = CGRectMake(originX + (CGFloat)col * cell,
                                         originY + (CGFloat)row * cell, cell, cell);
                BOOL darkRight = QCQRMatrixModuleIsDark(mat, dim, row, col + 1);
                BOOL darkDown = QCQRMatrixModuleIsDark(mat, dim, row + 1, col);
                QCQRAddModuleSubpath(dotPath, rect, style.moduleShape, cell, row, col, darkRight, darkDown);
            }
        }
    }
    int eyeRows[3] = {0, 0, dim - 7};
    int eyeCols[3] = {0, dim - 7, 0};
    for (int i = 0; i < 3; i++) {
        CGFloat x = originX + (CGFloat)eyeCols[i] * cell;
        CGFloat y = originY + (CGFloat)eyeRows[i] * cell;
        QCQRAddEyeFrameSubpaths(framePath, x, y, cell, style.eyeFrameShape,
                                eyeCols[i] > 0, eyeRows[i] > 0);
        QCQRAddEyeBallSubpath(ballPath, x, y, cell, style.eyeBallShape,
                              eyeCols[i] > 0, eyeRows[i] > 0);
    }

    // 3. 分别按填充配置绘制码点、码眼外框（奇偶镂空）与码眼内点
    CGImageRef dotPattern = NULL;
    if (style.dotFill.mode == QCQRColorFillModeImage && style.dotFill.patternIndex >= 0) {
        dotPattern = QCQRCreatePatternImage(style.dotFill.patternIndex);
    }
    QCQRFillPathWithStyle(ctx, dotPath, style.dotFill, fullRect, NO, dotPattern, dotCustomImage);

    QCQRColorFill frameFill = style.customEyeColors ? style.eyeFrameFill : style.dotFill;
    QCQRColorFill ballFill = style.customEyeColors ? style.eyeBallFill : style.dotFill;
    CGImageRef framePattern = NULL;
    CGImageRef ballPattern = NULL;
    CGImageRef frameImage = NULL;
    CGImageRef ballImage = NULL;
    if (style.customEyeColors) {
        if (frameFill.mode == QCQRColorFillModeImage && frameFill.patternIndex >= 0) {
            framePattern = QCQRCreatePatternImage(frameFill.patternIndex);
        }
        if (ballFill.mode == QCQRColorFillModeImage && ballFill.patternIndex >= 0) {
            ballPattern = QCQRCreatePatternImage(ballFill.patternIndex);
        }
    } else {
        framePattern = (dotPattern != NULL) ? (CGImageRef)CFRetain(dotPattern) : NULL;
        ballPattern = (dotPattern != NULL) ? (CGImageRef)CFRetain(dotPattern) : NULL;
        frameImage = dotCustomImage;
        ballImage = dotCustomImage;
    }
    QCQRFillPathWithStyle(ctx, framePath, frameFill, fullRect, YES, framePattern, frameImage);
    QCQRFillPathWithStyle(ctx, ballPath, ballFill, fullRect, NO, ballPattern, ballImage);
    CGPathRelease(dotPath);
    CGPathRelease(framePath);
    CGPathRelease(ballPath);
    if (bgPattern) { CGImageRelease(bgPattern); }
    if (dotPattern) { CGImageRelease(dotPattern); }
    if (framePattern) { CGImageRelease(framePattern); }
    if (ballPattern) { CGImageRelease(ballPattern); }

    // 4. 中心 Logo
    QCQRDrawConfiguredLogo(ctx, logoImage, style, side);

    CGImageRef result = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    free(pixels);
    if (!result && error) {
        *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: failed to create QR style image");
    }
    return result;
}

/// 将模块矩阵按可配置样式渲染为 RGBA 位图（兼容旧接口）。
static inline CGImageRef _Nullable QCQRRenderConfiguredStyleMatrix(const bool *mat, int dim, int quietZone,
                                                                   int pixelSize, QCQRCodeStyle style,
                                                                   CGImageRef _Nullable logoImage,
                                                                   NSError * _Nullable * _Nullable error) CF_RETURNS_RETAINED {
    return QCQRRenderConfiguredStyleMatrixWithFillImages(mat, dim, quietZone, pixelSize, style,
                                                         logoImage, NULL, NULL, error);
}

/// 根据文本与样式配置生成花式二维码位图。
/// @param text 待编码文本。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param style 样式配置。
/// @param logoImage 可选中心 Logo 位图。
/// @param error 失败时写入错误对象。
/// @return 新创建的 CGImageRef（调用方需 CGImageRelease）；失败返回 NULL。
CGImageRef _Nullable QCQRCreateConfiguredStyleImageWithFillImages(
    NSString * _Nonnull text,
    const QCQRGenerateOptions * _Nullable opts,
    QCQRCodeStyle style,
    CGImageRef _Nullable logoImage,
    CGImageRef _Nullable foregroundImage,
    CGImageRef _Nullable backgroundImage,
    NSError * _Nullable * _Nullable error) {
    if (text == nil || text.length == 0) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: text must not be empty");
        }
        return NULL;
    }
    QCQRGenerateOptions options = opts != NULL ? *opts : QCQRGenerateOptionsDefault();
    int ecValue = 0;
    if (!QCQRMapECLevel(options.errorCorrectionLevel, &ecValue)) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: invalid error correction level");
        }
        return NULL;
    }
    int dim = 0;
    bool *matrix = QCQRBuildBestMatrixInternal(text, options, ecValue, &dim, error);
    if (!matrix) {
        return NULL;
    }
    CGImageRef image = QCQRRenderConfiguredStyleMatrixWithFillImages(matrix, dim, options.quietZone,
                                                                     options.pixelSize, style, logoImage,
                                                                     foregroundImage, backgroundImage, error);
    free(matrix);
    return image;
}

CGImageRef _Nullable QCQRCreateConfiguredStyleImage(NSString * _Nonnull text,
                                                     const QCQRGenerateOptions * _Nullable opts,
                                                     QCQRCodeStyle style,
                                                     CGImageRef _Nullable logoImage,
                                                     NSError * _Nullable * _Nullable error) {
    return QCQRCreateConfiguredStyleImageWithFillImages(text, opts, style, logoImage, NULL, NULL, error);
}

/// 根据文本与内置预设名称生成花式二维码位图。
CGImageRef _Nullable QCQRCreatePresetStyleImage(NSString * _Nonnull text,
                                                 const QCQRGenerateOptions * _Nullable opts,
                                                 NSString * _Nonnull presetName,
                                                 CGImageRef _Nullable logoImage,
                                                 NSError * _Nullable * _Nullable error) {
    QCQRCodeStyle style = QCQRCodeStylePreset(presetName);
    return QCQRCreateConfiguredStyleImage(text, opts, style, logoImage, error);
}

/// 根据文本生成标准黑白 QR Code 位图。
/// @param text 待编码文本。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象。
/// @return 新创建的 CGImageRef（调用方需 CGImageRelease）；失败返回 NULL。
CGImageRef _Nullable QCQRCreateImage(NSString *text, const QCQRGenerateOptions * _Nullable opts, NSError * _Nullable * _Nullable error) {
    return QCQRCreateStyledImageInternal(text, opts, QCQRImageStyleClassic, NULL, error);
}

/// 根据文本生成指定花式样式的 QR Code 位图。
/// @param text 待编码文本。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param style 花式样式。
/// @param logoImage 样式 2–6 使用的 Logo 位图；经典样式可传 NULL。
/// @param error 失败时写入错误对象。
/// @return 新创建的 CGImageRef（调用方需 CGImageRelease）；失败返回 NULL。
CGImageRef _Nullable QCQRCreateStyleImage(NSString * _Nonnull text,
                                          const QCQRGenerateOptions * _Nullable opts,
                                          QCQRImageStyle style,
                                          CGImageRef _Nullable logoImage,
                                          NSError * _Nullable * _Nullable error) {
    return QCQRCreateStyledImageInternal(text, opts, style, logoImage, error);
}

/// 根据文本生成 QR Code 的 PNG 图片数据。
/// @param text 待编码文本。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象。
/// @return PNG 图片数据；失败返回 nil。
NSData * _Nullable QCQRGeneratePNGData(NSString *text, const QCQRGenerateOptions * _Nullable opts, NSError * _Nullable * _Nullable error) {
    CGImageRef image = QCQRCreateImage(text, opts, error);
    if (image == NULL) { return nil; }

    NSMutableData *pngData = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)pngData,
                                                                         CFSTR("public.png"), 1, NULL);
    if (destination == NULL) {
        CGImageRelease(image);
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: failed to create PNG destination"); }
        return nil;
    }
    CGImageDestinationAddImage(destination, image, NULL);
    BOOL finalized = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    CGImageRelease(image);
    if (!finalized) {
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: failed to finalize PNG data"); }
        return nil;
    }
    return [pngData copy];
}

/// 根据文本直接生成 QR Code 图片并保存为 PNG 文件。
/// @param text 待编码文本。
/// @param filePath 输出 PNG 文件路径。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象。
/// @return 保存成功返回 YES；失败返回 NO。
BOOL QCQRWritePNGDataToFile(NSString *text, NSString *filePath, const QCQRGenerateOptions * _Nullable opts, NSError * _Nullable * _Nullable error) {
    if (filePath == nil || filePath.length == 0) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: file path must not be empty");
        }
        return NO;
    }
    NSData *pngData = QCQRGeneratePNGData(text, opts, error);
    if (pngData == nil) { return NO; }
    NSError *writeError = nil;
    BOOL success = [pngData writeToFile:filePath options:NSDataWritingAtomic error:&writeError];
    if (!success) {
        if (error) {
            NSString *message = writeError.localizedDescription ?: @"qore: failed to write PNG file";
            NSMutableDictionary *info = [NSMutableDictionary dictionary];
            info[NSLocalizedDescriptionKey] = message;
            if (writeError != nil) { info[NSUnderlyingErrorKey] = writeError; }
            *error = [NSError errorWithDomain:QCoreErrorDomain
                                         code:QCoreErrorImageWrite
                                     userInfo:info];
        }
        return NO;
    }
    return YES;
}

NS_ASSUME_NONNULL_END
