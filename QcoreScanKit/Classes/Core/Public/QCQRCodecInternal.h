//
//  QCQRCodecInternal.h
//  QcoreScanKit
//
//  QR 图片编解码内部实现（公开声明见 QCQRCodec.h）。
//  由 QCDecoder.m 唯一包含一次，避免与公开头声明冲突或产生重复符号。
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

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"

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
    uint8_t *bytes;
    int bitLength;
    int byteCapacity;
} QCQRBitBuffer;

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

/// 判断字符串是否全部由 ASCII 数字组成。
/// @param text 输入字符串。
/// @return YES 表示可走 Numeric 模式。
static inline BOOL QCQRIsNumericText(NSString *text) {
    if (text.length == 0) { return NO; }
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c < '0' || c > '9') { return NO; }
    }
    return YES;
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

/// 判断字符串是否全部为 QR 字母数字模式字符。
/// @param text 输入字符串。
/// @return YES 表示可走 Alphanumeric 模式。
static inline BOOL QCQRIsAlnumText(NSString *text) {
    if (text.length == 0) { return NO; }
    for (NSUInteger i = 0; i < text.length; i++) {
        if (QCQRAlnumIndex([text characterAtIndex:i]) < 0) { return NO; }
    }
    return YES;
}

/// 判断字符串是否包含非 ASCII 字符（决定 Byte 段是否需要 ECI 26）。
/// @param text 输入字符串。
/// @return YES 表示需要写出 ECI 26。
static inline BOOL QCQRNeedsUTF8ECI(NSString *text) {
    for (NSUInteger i = 0; i < text.length; i++) {
        if ([text characterAtIndex:i] > 0x7F) { return YES; }
    }
    return NO;
}

/// 计算某模式下单一数据段的比特长度（含模式指示符、字符计数与 ECI 头）。
/// @param mode 编码段模式。
/// @param version QR 版本 1..40。
/// @param text 输入字符串。
/// @param byteLength UTF-8 字节数。
/// @param needsECI 是否写入 ECI 26。
/// @return 段比特数；字符数超过计数指示符上限时返回 -1。
static inline int QCQRSegmentBitLength(QCQREncodeMode mode, int version, NSString *text,
                                int byteLength, BOOL needsECI) {
    int ccBits = QCQRCharCountBits(mode, version);
    uint32_t charCount = mode == QCQREncodeModeByte ? (uint32_t)byteLength : (uint32_t)text.length;
    uint32_t countLimit = (ccBits >= 31) ? UINT32_MAX : (1u << ccBits);
    if (charCount >= countLimit) { return -1; }

    int bits = 4 + ccBits;
    if (mode == QCQREncodeModeByte) {
        if (needsECI) { bits += 12; } // ECI 模式指示符 4 位 + 赋值 26（8 位）
        bits += byteLength * 8;
    } else if (mode == QCQREncodeModeNumeric) {
        int rem = (int)(text.length % 3);
        bits += (int)(text.length / 3) * 10;
        if (rem == 2) { bits += 7; }
        else if (rem == 1) { bits += 4; }
    } else {
        int len = (int)text.length;
        bits += (len / 2) * 11 + (len % 2 ? 6 : 0);
    }
    return bits;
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

/// 写入单个 QR 数据段（Numeric / Alphanumeric / Byte，Byte 非 ASCII 时带 ECI 26）。
/// @param buf 位缓冲。
/// @param mode 编码段模式。
/// @param text 原始字符串。
/// @param utf8Data 原始字符串的 UTF-8 字节。
/// @param needsECI 是否使用 ECI 26。
/// @param version QR 版本。
/// @return 写入成功返回 YES。
static inline BOOL QCQRWriteSegment(QCQRBitBuffer *buf, QCQREncodeMode mode, NSString *text,
                             NSData *utf8Data, BOOL needsECI, int version) {
    int ccBits = QCQRCharCountBits(mode, version);
    if (mode == QCQREncodeModeByte) {
        if (needsECI) {
            if (!QCQRBitBufferAppend(buf, QCQREncodeModeECI, 4)) { return NO; }
            if (!QCQRBitBufferAppend(buf, 26, 8)) { return NO; }
        }
        if (!QCQRBitBufferAppend(buf, QCQREncodeModeByte, 4)) { return NO; }
        if (!QCQRBitBufferAppend(buf, (uint32_t)utf8Data.length, ccBits)) { return NO; }
        const uint8_t *bytes = (const uint8_t *)utf8Data.bytes;
        for (NSUInteger i = 0; i < utf8Data.length; i++) {
            if (!QCQRBitBufferAppend(buf, bytes[i], 8)) { return NO; }
        }
        return YES;
    }

    if (!QCQRBitBufferAppend(buf, (uint32_t)mode, 4)) { return NO; }
    if (!QCQRBitBufferAppend(buf, (uint32_t)text.length, ccBits)) { return NO; }

    if (mode == QCQREncodeModeNumeric) {
        const char *s = text.UTF8String;
        int len = (int)strlen(s);
        int i = 0;
        while (i + 3 <= len) {
            uint32_t v = (uint32_t)(s[i] - '0') * 100u +
                         (uint32_t)(s[i + 1] - '0') * 10u +
                         (uint32_t)(s[i + 2] - '0');
            if (!QCQRBitBufferAppend(buf, v, 10)) { return NO; }
            i += 3;
        }
        if (len - i == 2) {
            uint32_t v = (uint32_t)(s[i] - '0') * 10u + (uint32_t)(s[i + 1] - '0');
            if (!QCQRBitBufferAppend(buf, v, 7)) { return NO; }
        } else if (len - i == 1) {
            if (!QCQRBitBufferAppend(buf, (uint32_t)(s[i] - '0'), 4)) { return NO; }
        }
        return YES;
    }

    // Alphanumeric：成对编码为 11 位，末尾单字符编码为 6 位。
    int len = (int)text.length;
    int i = 0;
    while (i + 2 <= len) {
        int a = QCQRAlnumIndex([text characterAtIndex:(NSUInteger)i]);
        int b = QCQRAlnumIndex([text characterAtIndex:(NSUInteger)(i + 1)]);
        if (a < 0 || b < 0) { return NO; }
        if (!QCQRBitBufferAppend(buf, (uint32_t)(a * 45 + b), 11)) { return NO; }
        i += 2;
    }
    if (i < len) {
        int a = QCQRAlnumIndex([text characterAtIndex:(NSUInteger)i]);
        if (a < 0) { return NO; }
        if (!QCQRBitBufferAppend(buf, (uint32_t)a, 6)) { return NO; }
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
static inline uint8_t *QCQRInterleaveCodewords(const uint8_t *payload, int version, int ecValue,
                                        int totalDataCodewords, int *outTotalCodewords) {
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
static inline bool *QCQRBuildMatrix(const uint8_t *interleaved, int totalCodewords,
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

/// 按 ISO/IEC 18004 四条规则计算矩阵掩码罚分，分值越低越优。
/// @param mat 行优先模块矩阵（true = 黑）。
/// @param dim 矩阵边长。
/// @return 罚分总和。
static inline int QCQRMatrixPenalty(const bool *mat, int dim) {
    int penalty = 0;

    // 规则 1：行/列中连续同色长度 >= 5，罚分 3 + (长度 - 5)。
    for (int r = 0; r < dim; r++) {
        int run = 1;
        for (int c = 1; c < dim; c++) {
            if (mat[r * dim + c] == mat[r * dim + c - 1]) { run++; }
            else {
                if (run >= 5) { penalty += 3 + (run - 5); }
                run = 1;
            }
        }
        if (run >= 5) { penalty += 3 + (run - 5); }
    }
    for (int c = 0; c < dim; c++) {
        int run = 1;
        for (int r = 1; r < dim; r++) {
            if (mat[r * dim + c] == mat[(r - 1) * dim + c]) { run++; }
            else {
                if (run >= 5) { penalty += 3 + (run - 5); }
                run = 1;
            }
        }
        if (run >= 5) { penalty += 3 + (run - 5); }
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

    // 规则 3：出现 1011101 且一侧带 4 个浅色模块，每种方向罚 40 分。
    static const uint8_t kPat[2][11] = {
        {1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0},
        {0, 0, 0, 0, 1, 0, 1, 1, 1, 0, 1},
    };
    for (int r = 0; r < dim; r++) {
        for (int c = 0; c + 11 <= dim; c++) {
            for (int p = 0; p < 2; p++) {
                BOOL match = YES;
                for (int k = 0; k < 11; k++) {
                    if ((mat[r * dim + c + k] ? 1 : 0) != kPat[p][k]) { match = NO; break; }
                }
                if (match) { penalty += 40; }
            }
        }
    }
    for (int c = 0; c < dim; c++) {
        for (int r = 0; r + 11 <= dim; r++) {
            for (int p = 0; p < 2; p++) {
                BOOL match = YES;
                for (int k = 0; k < 11; k++) {
                    if ((mat[(r + k) * dim + c] ? 1 : 0) != kPat[p][k]) { match = NO; break; }
                }
                if (match) { penalty += 40; }
            }
        }
    }

    // 规则 4：黑色模块占比偏离 50% 每 5% 罚 10 分。
    int dark = 0;
    for (int i = 0; i < dim * dim; i++) {
        if (mat[i]) { dark++; }
    }
    int percent = dark * 100 / (dim * dim);
    penalty += (abs(percent - 50) / 5) * 10;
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
                                                 int pixelSize, NSError **error) CF_RETURNS_RETAINED {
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

#pragma mark - 公开入口

/// 默认生成选项：纠错等级 M、版本自动、静区 4 模块、输出边长 300 像素。
/// @return 返回初始化后的选项结构体。
QCQRGenerateOptions QCQRGenerateOptionsDefault(void) {
    QCQRGenerateOptions o = {
        .errorCorrectionLevel = QCQRErrorCorrectionLevelM,
        .version = 0,
        .quietZone = 4,
        .pixelSize = 300,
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
static inline double QCQRCodecDeadlineFromOptions(const QCQROptions *opts) {
    if (opts == NULL || opts->timeBudgetMs <= 0.0) { return 0.0; }
    return QCQRCodecMonotonicMs() + opts->timeBudgetMs;
}

/// 按截止时间计算当前通道尝试的剩余预算选项。
/// @param opts 原始选项；可为 NULL。
/// @param deadline 复合调用截止时间；0 表示不限制。
/// @param scratch 临时选项存储。
/// @param outOptions 输出本次尝试选项。
/// @return YES 表示仍可尝试；NO 表示预算已耗尽。
static inline BOOL QCQRCodecPrepareAttemptOptions(const QCQROptions *opts, double deadline,
                                           QCQROptions *scratch, const QCQROptions **outOptions) {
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
QCQRResult *QCQRDecodeData(NSData *data, const QCQROptions *opts, NSError **error) {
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
NSArray<QCQRResult *> *QCQRDecodeAllData(NSData *data, const QCQROptions *opts, NSError **error) {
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

/// 根据文本生成 QR Code 位图。
/// @param text 待编码文本。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象。
/// @return 新创建的 CGImageRef（调用方需 CGImageRelease）；失败返回 NULL。
CGImageRef QCQRCreateImage(NSString *text, const QCQRGenerateOptions *opts, NSError **error) {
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
    if (options.version < 0 || options.version > 40) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorInvalidArgument, @"qore: version must be 0 or 1..40");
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

    QCQREncodeMode mode = QCQREncodeModeByte;
    if (QCQRIsNumericText(text)) {
        mode = QCQREncodeModeNumeric;
    } else if (QCQRIsAlnumText(text)) {
        mode = QCQREncodeModeAlphanumeric;
    }
    BOOL needsECI = (mode == QCQREncodeModeByte && QCQRNeedsUTF8ECI(text));

    // 选择版本：0 为自动选择最小可容纳版本；固定版本则直接校验容量。
    int firstVersion = options.version > 0 ? options.version : 1;
    int lastVersion = options.version > 0 ? options.version : 40;
    int chosenVersion = 0;
    int segmentBits = 0;
    for (int v = firstVersion; v <= lastVersion; v++) {
        int bits = QCQRSegmentBitLength(mode, v, text, (int)utf8Data.length, needsECI);
        if (bits < 0) { continue; }
        int capacityBits = QCQRDataCodewordCount(v, ecValue) * 8;
        if (bits <= capacityBits) {
            chosenVersion = v;
            segmentBits = bits;
            break;
        }
    }
    if (chosenVersion == 0) {
        if (error) {
            *error = QCQRCodecError(QCoreErrorEncodeTooLong, @"qore: text exceeds QR version capacity");
        }
        return NULL;
    }
    (void)segmentBits;

    int totalDataCodewords = QCQRDataCodewordCount(chosenVersion, ecValue);
    int capacityBits = totalDataCodewords * 8;
    QCQRBitBuffer bitBuf;
    if (!QCQRBitBufferInit(&bitBuf, totalDataCodewords)) {
        if (error) { *error = QCQRCodecError(QCoreErrorImageWrite, @"qore: out of memory"); }
        return NULL;
    }

    // 写入数据段、4 位终止符、字节对齐零位。
    BOOL ok = QCQRWriteSegment(&bitBuf, mode, text, utf8Data, needsECI, chosenVersion);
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

    // 枚举 8 种掩码，取罚分最低者。
    bool *bestMatrix = NULL;
    int bestPenalty = INT_MAX;
    int dim = QCDimensionForVersion(chosenVersion);
    for (int mask = 0; mask < 8; mask++) {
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

    CGImageRef image = QCQRRasterizeMatrix(bestMatrix, dim, options.quietZone, options.pixelSize, error);
    free(bestMatrix);
    return image;
}

/// 根据文本生成 QR Code 的 PNG 图片数据。
/// @param text 待编码文本。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象。
/// @return PNG 图片数据；失败返回 nil。
NSData *QCQRGeneratePNGData(NSString *text, const QCQRGenerateOptions *opts, NSError **error) {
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
BOOL QCQRWritePNGDataToFile(NSString *text, NSString *filePath, const QCQRGenerateOptions *opts, NSError **error) {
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

#pragma clang diagnostic pop
