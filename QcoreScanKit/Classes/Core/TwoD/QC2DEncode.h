//
//  QC2DEncode.h
//  QcoreScanKit
//
//  PDF417 / Data Matrix / Aztec 图片生成内部实现（公开声明见 QC2D.h）。
//  PDF417 与 Aztec 使用系统 CoreImage 生成器；Data Matrix 使用内置 ECC 200 编码器
//  （支持 10×10 至 52×52 标准正方形符号），与 Vision 解码后端解耦。
//  由 QC2D.m 唯一包含一次，避免与公开头声明冲突或产生重复符号。
//

#import "QC2D.h"
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <limits.h>
#include <stdbool.h>
#import <stdlib.h>
#import <string.h>

/// 生成图片允许的最大像素边长。
static const int QC2DGenerateMaxPixelEdge = 16384;

/// Data Matrix ECC 200 正方形符号规格。
typedef struct {
    int symbolSize;     ///< 符号边长（模块）。
    int dataRegionSize; ///< 单个数据区边长（模块，不含边框）。
    int regions;        ///< 每边数据区数量。
    int dataCapacity;   ///< 数据码字容量。
    int eccCapacity;    ///< 纠错码字容量。
    int rsBlocks;       ///< Reed-Solomon 分块数量；52×52 为 2 块，其余为 1 块。
} QC2DDMSSymbol;

/// 支持的标准正方形符号表（10×10 至 52×52）；按容量升序排列。
static const QC2DDMSSymbol QC2DDMSSymbols[] = {
    {10, 8, 1, 3, 5, 1},
    {12, 10, 1, 5, 7, 1},
    {14, 12, 1, 8, 10, 1},
    {16, 14, 1, 12, 12, 1},
    {18, 16, 1, 18, 14, 1},
    {20, 18, 1, 22, 18, 1},
    {22, 20, 1, 30, 20, 1},
    {24, 22, 1, 36, 24, 1},
    {26, 24, 1, 44, 28, 1},
    {32, 14, 2, 62, 36, 1},
    {36, 16, 2, 86, 42, 1},
    {40, 18, 2, 114, 48, 1},
    {44, 20, 2, 144, 56, 1},
    {48, 22, 2, 174, 68, 1},
    {52, 24, 2, 204, 84, 2},
};
static const int QC2DDMSSymbolCount = (int)(sizeof(QC2DDMSSymbols) / sizeof(QC2DDMSSymbols[0]));

/// 构造二维码生成错误。
/// @param code 错误码。
/// @param message 错误描述。
/// @return 返回 NSError 对象。
static inline NSError *QC2DEncodeError(QC2DErrorCode code, NSString *message) {
    return [NSError errorWithDomain:QC2DErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

#pragma mark - Data Matrix ECC 200

static int gQC2DDMExp[512];
static int gQC2DDMLog[256];

/// 初始化 GF(256) 指数/对数表，本原多项式 0x12D。
static inline void QC2DDMInitGF(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        memset(gQC2DDMLog, 0, sizeof(gQC2DDMLog));
        int p = 1;
        for (int i = 0; i < 255; i++) {
            gQC2DDMExp[i] = p;
            gQC2DDMLog[p] = i;
            p <<= 1;
            if (p & 0x100) {
                p ^= 0x12D;
            }
        }
        for (int i = 255; i < 512; i++) {
            gQC2DDMExp[i] = gQC2DDMExp[i - 255];
        }
    });
}

/// GF(256) 乘法。
/// @param a 乘数。
/// @param b 被乘数。
/// @return 返回乘积。
static inline int QC2DDMMul(int a, int b) {
    if (a == 0 || b == 0) {
        return 0;
    }
    return gQC2DDMExp[gQC2DDMLog[a] + gQC2DDMLog[b]];
}

/// 计算 Data Matrix ECC 200 纠错码字（单块 Reed-Solomon）。
/// @param data 数据码字。
/// @param dataLen 数据码字数量。
/// @param ecc 输出纠错码字缓冲。
/// @param eccLen 纠错码字数量。
static inline void QC2DDMComputeECC(const uint8_t *data, int dataLen, uint8_t *ecc, int eccLen) {
    QC2DDMInitGF();
    if (!data || !ecc || dataLen <= 0 || eccLen <= 0 || eccLen >= 255) {
        return;
    }
    int g[256];
    int next[256];
    memset(g, 0, sizeof(g));
    g[0] = 1;
    int gLen = 1;
    for (int k = 1; k <= eccLen; k++) {
        int root = gQC2DDMExp[k];
        memset(next, 0, sizeof(next));
        for (int i = 0; i < gLen; i++) {
            next[i] ^= g[i];
            next[i + 1] ^= QC2DDMMul(g[i], root);
        }
        memcpy(g, next, (size_t)(gLen + 1) * sizeof(int));
        gLen++;
    }
    memset(ecc, 0, (size_t)eccLen);
    for (int i = 0; i < dataLen; i++) {
        int factor = data[i] ^ ecc[0];
        if (eccLen > 1) {
            memmove(ecc, ecc + 1, (size_t)(eccLen - 1));
        }
        ecc[eccLen - 1] = 0;
        if (factor != 0) {
            for (int j = 0; j < eccLen; j++) {
                ecc[j] ^= (uint8_t)QC2DDMMul(g[j + 1], factor);
            }
        }
    }
}

/// Data Matrix 通用数据区放置状态（对应 ISO/IEC 16022 Annex F）。
typedef struct {
    int rows;              ///< 数据区矩阵行数。
    int cols;              ///< 数据区矩阵列数。
    int8_t *bits;          ///< rows*cols 放置结果，-1 表示尚未放置。
    const uint8_t *codewords; ///< 数据码字 + 纠错码字。
    int codewordCount;     ///< 码字总数。
} QC2DDMPlacement;

/// 读取指定列行是否已经放置。
/// @param p 放置状态。
/// @param col 列坐标。
/// @param row 行坐标。
/// @return 已放置返回 true。
static inline bool QC2DDMHasBit(const QC2DDMPlacement *p, int col, int row) {
    if (!p || !p->bits || col < 0 || row < 0 || col >= p->cols || row >= p->rows) {
        return true;
    }
    return p->bits[row * p->cols + col] >= 0;
}

/// 读取指定列行的位值。
/// @param p 放置状态。
/// @param col 列坐标。
/// @param row 行坐标。
/// @return 位值非 0 返回 1。
static inline uint8_t QC2DDMGetBit(const QC2DDMPlacement *p, int col, int row) {
    if (!p || !p->bits || col < 0 || row < 0 || col >= p->cols || row >= p->rows) {
        return 0;
    }
    return p->bits[row * p->cols + col] == 1 ? 1 : 0;
}

/// 写入指定列行的位值。
/// @param p 放置状态。
/// @param col 列坐标。
/// @param row 行坐标。
/// @param value 位值。
static inline void QC2DDMSetBit(QC2DDMPlacement *p, int col, int row, bool value) {
    if (!p || !p->bits || col < 0 || row < 0 || col >= p->cols || row >= p->rows) {
        return;
    }
    p->bits[row * p->cols + col] = value ? 1 : 0;
}

/// 放置单个数据位并按标准处理越界折返。
/// @param p 放置状态。
/// @param row 行坐标。
/// @param col 列坐标。
/// @param pos 码字序号。
/// @param bit 码字内位序号 1..8（1 为最高位）。
static inline void QC2DDMModule(QC2DDMPlacement *p, int row, int col, int pos, int bit) {
    if (!p || !p->bits || pos < 0 || pos >= p->codewordCount) {
        return;
    }
    if (row < 0) {
        row += p->rows;
        col += 4 - ((p->rows + 4) % 8);
    }
    if (col < 0) {
        col += p->cols;
        row += 4 - ((p->cols + 4) % 8);
    }
    if (row < 0 || row >= p->rows || col < 0 || col >= p->cols) {
        return;
    }
    int value = (p->codewords[pos] & (1 << (8 - bit))) != 0;
    p->bits[row * p->cols + col] = value ? 1 : 0;
}

/// 放置一个 8 位 utah 形状码字。
/// @param p 放置状态。
/// @param row 行坐标。
/// @param col 列坐标。
/// @param pos 码字序号。
static inline void QC2DDMUtah(QC2DDMPlacement *p, int row, int col, int pos) {
    QC2DDMModule(p, row - 2, col - 2, pos, 1);
    QC2DDMModule(p, row - 2, col - 1, pos, 2);
    QC2DDMModule(p, row - 1, col - 2, pos, 3);
    QC2DDMModule(p, row - 1, col - 1, pos, 4);
    QC2DDMModule(p, row - 1, col, pos, 5);
    QC2DDMModule(p, row, col - 2, pos, 6);
    QC2DDMModule(p, row, col - 1, pos, 7);
    QC2DDMModule(p, row, col, pos, 8);
}

/// 放置右上角特殊码字。
/// @param p 放置状态。
/// @param pos 码字序号。
static inline void QC2DDMCorner1(QC2DDMPlacement *p, int pos) {
    QC2DDMModule(p, p->rows - 1, 0, pos, 1);
    QC2DDMModule(p, p->rows - 1, 1, pos, 2);
    QC2DDMModule(p, p->rows - 1, 2, pos, 3);
    QC2DDMModule(p, 0, p->cols - 2, pos, 4);
    QC2DDMModule(p, 0, p->cols - 1, pos, 5);
    QC2DDMModule(p, 1, p->cols - 1, pos, 6);
    QC2DDMModule(p, 2, p->cols - 1, pos, 7);
    QC2DDMModule(p, 3, p->cols - 1, pos, 8);
}

/// 放置右下角特殊码字（条件 A）。
/// @param p 放置状态。
/// @param pos 码字序号。
static inline void QC2DDMCorner2(QC2DDMPlacement *p, int pos) {
    QC2DDMModule(p, p->rows - 3, 0, pos, 1);
    QC2DDMModule(p, p->rows - 2, 0, pos, 2);
    QC2DDMModule(p, p->rows - 1, 0, pos, 3);
    QC2DDMModule(p, 0, p->cols - 4, pos, 4);
    QC2DDMModule(p, 0, p->cols - 3, pos, 5);
    QC2DDMModule(p, 0, p->cols - 2, pos, 6);
    QC2DDMModule(p, 0, p->cols - 1, pos, 7);
    QC2DDMModule(p, 1, p->cols - 1, pos, 8);
}

/// 放置左下角特殊码字（条件 B）。
/// @param p 放置状态。
/// @param pos 码字序号。
static inline void QC2DDMCorner3(QC2DDMPlacement *p, int pos) {
    QC2DDMModule(p, p->rows - 3, 0, pos, 1);
    QC2DDMModule(p, p->rows - 2, 0, pos, 2);
    QC2DDMModule(p, p->rows - 1, 0, pos, 3);
    QC2DDMModule(p, 0, p->cols - 2, pos, 4);
    QC2DDMModule(p, 0, p->cols - 1, pos, 5);
    QC2DDMModule(p, 1, p->cols - 1, pos, 6);
    QC2DDMModule(p, 2, p->cols - 1, pos, 7);
    QC2DDMModule(p, 3, p->cols - 1, pos, 8);
}

/// 放置左下角特殊码字（条件 C）。
/// @param p 放置状态。
/// @param pos 码字序号。
static inline void QC2DDMCorner4(QC2DDMPlacement *p, int pos) {
    QC2DDMModule(p, p->rows - 1, 0, pos, 1);
    QC2DDMModule(p, p->rows - 1, p->cols - 1, pos, 2);
    QC2DDMModule(p, 0, p->cols - 3, pos, 3);
    QC2DDMModule(p, 0, p->cols - 2, pos, 4);
    QC2DDMModule(p, 0, p->cols - 1, pos, 5);
    QC2DDMModule(p, 1, p->cols - 3, pos, 6);
    QC2DDMModule(p, 1, p->cols - 2, pos, 7);
    QC2DDMModule(p, 1, p->cols - 1, pos, 8);
}

/// 执行 Data Matrix 数据区码字放置。
/// @param p 放置状态；bits 需预先分配并填充 -1。
static inline void QC2DDMPlace(QC2DDMPlacement *p) {
    int pos = 0;
    int row = 4;
    int col = 0;
    int rows = p->rows;
    int cols = p->cols;
    do {
        if (row == rows && col == 0) {
            QC2DDMCorner1(p, pos++);
        }
        if (row == rows - 2 && col == 0 && (cols % 4) != 0) {
            QC2DDMCorner2(p, pos++);
        }
        if (row == rows - 2 && col == 0 && (cols % 8) == 4) {
            QC2DDMCorner3(p, pos++);
        }
        if (row == rows + 4 && col == 2 && (cols % 8) == 0) {
            QC2DDMCorner4(p, pos++);
        }
        do {
            if (row < rows && col >= 0 && !QC2DDMHasBit(p, col, row)) {
                QC2DDMUtah(p, row, col, pos++);
            }
            row -= 2;
            col += 2;
        } while (row >= 0 && col < cols);
        row += 1;
        col += 3;
        do {
            if (row >= 0 && col < cols && !QC2DDMHasBit(p, col, row)) {
                QC2DDMUtah(p, row, col, pos++);
            }
            row += 2;
            col -= 2;
        } while (row < rows && col >= 0);
        row += 3;
        col += 1;
    } while (row < rows || col < cols);
    if (!QC2DDMHasBit(p, cols - 1, rows - 1)) {
        QC2DDMSetBit(p, cols - 1, rows - 1, true);
        QC2DDMSetBit(p, cols - 2, rows - 2, true);
    }
}

/// 将文本按 ECC 200 ASCII 编码为数据码字，并补齐填充码字。
/// @param text 输入文本。
/// @param symbol 目标符号。
/// @param outCodewords 输出数据区码字（dataCapacity 字节），调用方分配。
/// @return 成功返回 YES；超长或编码失败返回 NO。
static inline BOOL QC2DDMEncodeDataCodewords(NSString *text, const QC2DDMSSymbol *symbol,
                                      uint8_t *outCodewords) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!data || data.length == 0 || data.length > 408) {
        return NO;
    }
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;
    BOOL hasNonASCII = NO;
    for (NSUInteger i = 0; i < length; i++) {
        if (bytes[i] > 127) {
            hasNonASCII = YES;
            break;
        }
    }
    uint8_t *temp = (uint8_t *)malloc(length * 2 + 3);
    if (!temp) {
        return NO;
    }
    int count = 0;
    if (hasNonASCII) {
        // ECI 26 声明 UTF-8 载荷，避免解码端按 Latin-1 解释非 ASCII 字节。
        temp[count++] = 241;
        temp[count++] = 27;
    }
    for (NSUInteger i = 0; i < length; i++) {
        uint8_t value = bytes[i];
        if (value >= '0' && value <= '9' && i + 1 < length &&
            bytes[i + 1] >= '0' && bytes[i + 1] <= '9') {
            int number = (value - '0') * 10 + (bytes[i + 1] - '0');
            temp[count++] = (uint8_t)(130 + number);
            i++;
        } else if (value <= 127) {
            temp[count++] = (uint8_t)(value + 1);
        } else {
            temp[count++] = 235;
            temp[count++] = (uint8_t)(value - 128 + 1);
        }
        if (count > 408) {
            break;
        }
    }
    if (count > symbol->dataCapacity) {
        free(temp);
        return NO;
    }
    int capacity = symbol->dataCapacity;
    memset(outCodewords, 0, (size_t)capacity);
    memcpy(outCodewords, temp, (size_t)count);
    free(temp);
    int pos = count;
    if (pos < capacity) {
        // 首填充固定为 129，后续按 253-state 伪随机规则生成。
        outCodewords[pos++] = 129;
        while (pos < capacity) {
            int position = pos + 1;
            int pseudoRandom = ((149 * position) % 253) + 1;
            int value = 129 + pseudoRandom;
            if (value > 254) {
                value -= 254;
            }
            outCodewords[pos++] = (uint8_t)value;
        }
    }
    return YES;
}

/// 将 Data Matrix 模块矩阵渲染为带静区的灰度 CGImage。
/// @param modules 模块矩阵，1 为黑、0 为白。
/// @param moduleCount 符号边长（模块）。
/// @param opts 生成选项。
/// @param error 错误输出。
/// @return 新创建的 CGImageRef；失败返回 NULL。
static inline CGImageRef QC2DDMRenderMatrix(const uint8_t *modules, int moduleCount,
                                     const QC2DGenerateOptions *opts, NSError **error) CF_RETURNS_RETAINED {
    long long totalModules = (long long)moduleCount + (long long)opts->quietZone * 2;
    long long pixelEdgeLL = totalModules * opts->scale;
    if (totalModules <= 0 || pixelEdgeLL <= 0 || pixelEdgeLL > QC2DGenerateMaxPixelEdge) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorInvalidArgument, @"Data Matrix 生成失败：输出尺寸超出限制。");
        }
        return NULL;
    }
    size_t edge = (size_t)pixelEdgeLL;
    if (edge > SIZE_MAX / edge) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorInvalidArgument, @"Data Matrix 生成失败：缓冲区尺寸溢出。");
        }
        return NULL;
    }
    uint8_t *pixels = (uint8_t *)malloc(edge * edge);
    if (!pixels) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorInvalidArgument, @"Data Matrix 生成失败：内存分配失败。");
        }
        return NULL;
    }
    memset(pixels, 255, edge * edge);
    size_t margin = (size_t)opts->quietZone * (size_t)opts->scale;
    size_t scale = (size_t)opts->scale;
    for (int row = 0; row < moduleCount; row++) {
        for (int col = 0; col < moduleCount; col++) {
            if (modules[row * moduleCount + col] == 0) {
                continue;
            }
            size_t x0 = margin + (size_t)col * scale;
            size_t y0 = margin + (size_t)row * scale;
            for (size_t dy = 0; dy < scale; dy++) {
                memset(pixels + (y0 + dy) * edge + x0, 0, scale);
            }
        }
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(pixels,
                                                 edge,
                                                 edge,
                                                 8,
                                                 edge,
                                                 colorSpace,
                                                 (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(pixels);
        if (error) {
            *error = QC2DEncodeError(QC2DErrorImageWrite, @"Data Matrix 生成失败：无法创建位图上下文。");
        }
        return NULL;
    }
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    free(pixels);
    if (!image && error) {
        *error = QC2DEncodeError(QC2DErrorImageWrite, @"Data Matrix 生成失败：无法创建 CGImage。");
    }
    return image;
}

/// 生成 Data Matrix ECC 200 图片。
/// @param text 输入文本。
/// @param opts 生成选项。
/// @param error 错误输出。
/// @return 新创建的 CGImageRef；失败返回 NULL。
static inline CGImageRef QC2DDMCreateImage(NSString *text, const QC2DGenerateOptions *opts, NSError **error) {
    NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8 || utf8.length == 0) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorEncodeInvalidText, @"Data Matrix 生成失败：文本无法编码为 UTF-8。");
        }
        return NULL;
    }
    // 先估算 ASCII 编码后的码字数，选出最小可容纳的标准符号。
    const uint8_t *bytes = (const uint8_t *)utf8.bytes;
    NSUInteger length = utf8.length;
    int initialCount = 0;
    BOOL hasNonASCII = NO;
    for (NSUInteger i = 0; i < length; i++) {
        uint8_t value = bytes[i];
        if (value >= '0' && value <= '9' && i + 1 < length &&
            bytes[i + 1] >= '0' && bytes[i + 1] <= '9') {
            initialCount++;
            i++;
        } else if (value <= 127) {
            initialCount++;
        } else {
            initialCount += 2;
            hasNonASCII = YES;
        }
    }
    if (hasNonASCII) {
        initialCount += 2;
    }
    const QC2DDMSSymbol *symbol = NULL;
    for (int i = 0; i < QC2DDMSSymbolCount; i++) {
        if (QC2DDMSSymbols[i].dataCapacity >= initialCount) {
            symbol = &QC2DDMSSymbols[i];
            break;
        }
    }
    if (!symbol) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorEncodeTooLong,
                                     @"Data Matrix 生成失败：文本超出 52×52 符号数据容量。");
        }
        return NULL;
    }
    int dataCapacity = symbol->dataCapacity;
    int eccCapacity = symbol->eccCapacity;
    uint8_t *dataCodewords = (uint8_t *)calloc((size_t)dataCapacity, sizeof(uint8_t));
    uint8_t *allCodewords = (uint8_t *)calloc((size_t)(dataCapacity + eccCapacity), sizeof(uint8_t));
    if (!dataCodewords || !allCodewords) {
        free(dataCodewords);
        free(allCodewords);
        if (error) {
            *error = QC2DEncodeError(QC2DErrorInvalidArgument, @"Data Matrix 生成失败：内存分配失败。");
        }
        return NULL;
    }
    if (!QC2DDMEncodeDataCodewords(text, symbol, dataCodewords)) {
        free(dataCodewords);
        free(allCodewords);
        if (error) {
            *error = QC2DEncodeError(QC2DErrorEncodeTooLong, @"Data Matrix 生成失败：文本编码码字超出容量。");
        }
        return NULL;
    }
    int rsBlocks = symbol->rsBlocks;
    if (rsBlocks <= 1) {
        memcpy(allCodewords, dataCodewords, (size_t)dataCapacity);
        QC2DDMComputeECC(dataCodewords, dataCapacity, allCodewords + dataCapacity, eccCapacity);
    } else {
        // 多 RS 块符号（52×52）：数据码字保持顺序，各块纠错码字交错写入放置码字流。
        int blockData = dataCapacity / rsBlocks;
        int blockEcc = eccCapacity / rsBlocks;
        uint8_t **dataBlocks = (uint8_t **)calloc((size_t)rsBlocks, sizeof(uint8_t *));
        uint8_t **eccBlocks = (uint8_t **)calloc((size_t)rsBlocks, sizeof(uint8_t *));
        BOOL allocOK = (dataBlocks != NULL && eccBlocks != NULL);
        for (int b = 0; allocOK && b < rsBlocks; b++) {
            dataBlocks[b] = (uint8_t *)malloc((size_t)blockData);
            eccBlocks[b] = (uint8_t *)malloc((size_t)blockEcc);
            if (!dataBlocks[b] || !eccBlocks[b]) {
                allocOK = NO;
            }
        }
        if (allocOK) {
            memcpy(allCodewords, dataCodewords, (size_t)dataCapacity);
            // 数据码字按块序号轮询分块计算纠错，纠错码字再按块交错回写到数据码字之后。
            for (int b = 0; b < rsBlocks; b++) {
                for (int i = 0; i < blockData; i++) {
                    dataBlocks[b][i] = dataCodewords[b + i * rsBlocks];
                }
                QC2DDMComputeECC(dataBlocks[b], blockData, eccBlocks[b], blockEcc);
            }
            for (int i = 0; i < blockEcc; i++) {
                for (int b = 0; b < rsBlocks; b++) {
                    allCodewords[dataCapacity + i * rsBlocks + b] = eccBlocks[b][i];
                }
            }
        }
        if (dataBlocks) {
            for (int b = 0; b < rsBlocks; b++) {
                free(dataBlocks[b]);
            }
            free(dataBlocks);
        }
        if (eccBlocks) {
            for (int b = 0; b < rsBlocks; b++) {
                free(eccBlocks[b]);
            }
            free(eccBlocks);
        }
        if (!allocOK) {
            free(dataCodewords);
            free(allCodewords);
            if (error) {
                *error = QC2DEncodeError(QC2DErrorInvalidArgument, @"Data Matrix 生成失败：内存分配失败。");
            }
            return NULL;
        }
    }
    free(dataCodewords);

    int region = symbol->dataRegionSize;
    int regions = symbol->regions;
    int dataRows = region * regions;
    int dataCols = region * regions;
    int8_t *placementBits = (int8_t *)malloc((size_t)dataRows * (size_t)dataCols);
    if (!placementBits) {
        free(allCodewords);
        if (error) {
            *error = QC2DEncodeError(QC2DErrorInvalidArgument, @"Data Matrix 生成失败：内存分配失败。");
        }
        return NULL;
    }
    memset(placementBits, -1, (size_t)dataRows * (size_t)dataCols);
    QC2DDMPlacement placement;
    placement.rows = dataRows;
    placement.cols = dataCols;
    placement.bits = placementBits;
    placement.codewords = allCodewords;
    placement.codewordCount = dataCapacity + eccCapacity;
    QC2DDMPlace(&placement);

    int symbolSize = symbol->symbolSize;
    uint8_t *modules = (uint8_t *)calloc((size_t)symbolSize * (size_t)symbolSize, sizeof(uint8_t));
    if (!modules) {
        free(placementBits);
        free(allCodewords);
        if (error) {
            *error = QC2DEncodeError(QC2DErrorInvalidArgument, @"Data Matrix 生成失败：内存分配失败。");
        }
        return NULL;
    }
    int matrixY = 0;
    for (int y = 0; y < dataRows; y++) {
        if (y % region == 0) {
            for (int x = 0; x < symbolSize; x++) {
                modules[matrixY * symbolSize + x] = (x % 2 == 0) ? 1 : 0;
            }
            matrixY++;
        }
        int matrixX = 0;
        for (int x = 0; x < dataCols; x++) {
            if (x % region == 0) {
                modules[matrixY * symbolSize + matrixX] = 1;
                matrixX++;
            }
            modules[matrixY * symbolSize + matrixX] = QC2DDMGetBit(&placement, x, y);
            matrixX++;
            if ((x + 1) % region == 0) {
                modules[matrixY * symbolSize + matrixX] = (y % 2 == 0) ? 1 : 0;
                matrixX++;
            }
        }
        matrixY++;
        if ((y + 1) % region == 0) {
            for (int x = 0; x < symbolSize; x++) {
                modules[matrixY * symbolSize + x] = 1;
            }
            matrixY++;
        }
    }
    CGImageRef image = QC2DDMRenderMatrix(modules, symbolSize, opts, error);
    free(modules);
    free(placementBits);
    free(allCodewords);
    return image;
}

#pragma mark - CoreImage 生成（PDF417 / Aztec）

/// 将 CoreImage 输出的条码图以最近邻放大并添加白色静区，输出灰度 CGImage。
/// @param source CoreImage 生成的原始码图。
/// @param opts 生成选项。
/// @param error 错误输出。
/// @return 新创建的 CGImageRef；失败返回 NULL。
static inline CGImageRef QC2DRenderCoreImageSource(CGImageRef source,
                                            const QC2DGenerateOptions *opts,
                                            NSError **error) {
    if (!source) {
        return NULL;
    }
    size_t srcW = CGImageGetWidth(source);
    size_t srcH = CGImageGetHeight(source);
    if (srcW == 0 || srcH == 0 || srcW > (size_t)INT_MAX || srcH > (size_t)INT_MAX) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorUnavailable, @"二维码生成失败：CoreImage 输出尺寸无效。");
        }
        return NULL;
    }
    long long scale = opts->scale;
    long long margin = (long long)opts->quietZone * scale;
    long long outWLL = (long long)srcW * scale + margin * 2;
    long long outHLL = (long long)srcH * scale + margin * 2;
    if (outWLL <= 0 || outHLL <= 0 || outWLL > QC2DGenerateMaxPixelEdge ||
        outHLL > QC2DGenerateMaxPixelEdge) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorInvalidArgument, @"二维码生成失败：输出尺寸超出限制。");
        }
        return NULL;
    }
    size_t outW = (size_t)outWLL;
    size_t outH = (size_t)outHLL;
    if (outH > SIZE_MAX / outW) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorInvalidArgument, @"二维码生成失败：缓冲区尺寸溢出。");
        }
        return NULL;
    }
    uint8_t *pixels = (uint8_t *)malloc(outW * outH);
    if (!pixels) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorInvalidArgument, @"二维码生成失败：内存分配失败。");
        }
        return NULL;
    }
    memset(pixels, 255, outW * outH);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(pixels,
                                                 outW,
                                                 outH,
                                                 8,
                                                 outW,
                                                 colorSpace,
                                                 (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(pixels);
        if (error) {
            *error = QC2DEncodeError(QC2DErrorImageWrite, @"二维码生成失败：无法创建位图上下文。");
        }
        return NULL;
    }
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    CGContextSetGrayFillColor(context, 1.0, 1.0);
    CGContextFillRect(context, CGRectMake(0.0, 0.0, (CGFloat)outW, (CGFloat)outH));
    CGContextDrawImage(context,
                       CGRectMake((CGFloat)margin,
                                  (CGFloat)margin,
                                  (CGFloat)srcW * (CGFloat)scale,
                                  (CGFloat)srcH * (CGFloat)scale),
                       source);
    CGImageRef output = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    free(pixels);
    if (!output && error) {
        *error = QC2DEncodeError(QC2DErrorImageWrite, @"二维码生成失败：无法创建 CGImage。");
    }
    return output;
}

/// 使用 CoreImage 生成 PDF417 或 Aztec 图片。
/// @param text 输入文本。
/// @param symbology 目标码制。
/// @param opts 生成选项。
/// @param error 错误输出。
/// @return 新创建的 CGImageRef；失败返回 NULL。
static inline CGImageRef QC2DCreateCoreImageBarcode(NSString *text, QC2DBarcodeType symbology,
                                             const QC2DGenerateOptions *opts, NSError **error) CF_RETURNS_RETAINED {
    NSString *filterName = symbology == QC2DBarcodeTypePDF417
        ? @"CIPDF417BarcodeGenerator"
        : @"CIAztecCodeGenerator";
    CIFilter *filter = [CIFilter filterWithName:filterName];
    if (!filter) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorUnavailable,
                                     [NSString stringWithFormat:@"二维码生成失败：系统不支持 %@。", filterName]);
        }
        return NULL;
    }
    NSData *messageData = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!messageData || messageData.length == 0) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorEncodeInvalidText, @"二维码生成失败：文本无法编码为 UTF-8。");
        }
        return NULL;
    }
    [filter setValue:messageData forKey:@"inputMessage"];
    CIImage *output = filter.outputImage;
    if (!output) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorEncodeTooLong, @"二维码生成失败：文本超出系统生成器容量。");
        }
        return NULL;
    }
    CGRect extent = output.extent;
    if (CGRectIsInfinite(extent) || CGRectIsEmpty(extent)) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorEncodeTooLong, @"二维码生成失败：系统生成器输出范围无效。");
        }
        return NULL;
    }
    CIContext *ciContext = [CIContext context];
    CGImageRef source = [ciContext createCGImage:output fromRect:extent];
    if (!source) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorUnavailable, @"二维码生成失败：无法渲染 CoreImage 输出。");
        }
        return NULL;
    }
    CGImageRef result = QC2DRenderCoreImageSource(source, opts, error);
    CGImageRelease(source);
    return result;
}

/// 校验并补全生成选项。
/// @param opts 输入选项；可为 NULL。
/// @param outOptions 输出有效选项。
/// @param error 错误输出。
/// @return 参数合法返回 YES。
static inline BOOL QC2DEncodeResolveOptions(const QC2DGenerateOptions *opts,
                                     QC2DGenerateOptions *outOptions,
                                     NSError **error) {
    QC2DGenerateOptions resolved = opts ? *opts : QC2DGenerateOptionsDefault();
    if (resolved.scale < 1 || resolved.scale > 32 ||
        resolved.quietZone < 0 || resolved.quietZone > 64) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorInvalidArgument,
                                     @"二维码生成失败：scale 需在 1..32，quietZone 需在 0..64。");
        }
        return NO;
    }
    *outOptions = resolved;
    return YES;
}

QC2DGenerateOptions QC2DGenerateOptionsDefault(void) {
    QC2DGenerateOptions options;
    options.scale = 4;
    options.quietZone = 4;
    return options;
}

CGImageRef QC2DCreateImage(NSString *text, QC2DBarcodeType symbology,
                           const QC2DGenerateOptions *options, NSError **error) {
    if (error) {
        *error = nil;
    }
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorEncodeInvalidText, @"二维码生成失败：待编码文本不能为空。");
        }
        return NULL;
    }
    QC2DGenerateOptions resolved;
    if (!QC2DEncodeResolveOptions(options, &resolved, error)) {
        return NULL;
    }
    switch (symbology) {
        case QC2DBarcodeTypePDF417:
        case QC2DBarcodeTypeAztec:
            return QC2DCreateCoreImageBarcode(text, symbology, &resolved, error);
        case QC2DBarcodeTypeDataMatrix:
            return QC2DDMCreateImage(text, &resolved, error);
        default:
            if (error) {
                *error = QC2DEncodeError(QC2DErrorInvalidArgument, @"二维码生成失败：不支持的码制。");
            }
            return NULL;
    }
}

NSData *QC2DGeneratePNGData(NSString *text, QC2DBarcodeType symbology,
                            const QC2DGenerateOptions *options, NSError **error) {
    CGImageRef image = QC2DCreateImage(text, symbology, options, error);
    if (!image) {
        return nil;
    }
    NSMutableData *pngData = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)pngData,
                                                                         CFSTR("public.png"),
                                                                         1,
                                                                         NULL);
    if (!destination) {
        CGImageRelease(image);
        if (error) {
            *error = QC2DEncodeError(QC2DErrorImageWrite, @"二维码 PNG 生成失败：无法创建图片输出。");
        }
        return nil;
    }
    CGImageDestinationAddImage(destination, image, NULL);
    BOOL ok = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    CGImageRelease(image);
    if (!ok || pngData.length == 0) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorImageWrite, @"二维码 PNG 生成失败：图片编码失败。");
        }
        return nil;
    }
    return [pngData copy];
}

BOOL QC2DWritePNGDataToFile(NSString *text, QC2DBarcodeType symbology,
                            NSString *filePath, const QC2DGenerateOptions *options, NSError **error) {
    if (error) {
        *error = nil;
    }
    if (![filePath isKindOfClass:[NSString class]] || filePath.length == 0) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorInvalidArgument, @"二维码 PNG 保存失败：文件路径不能为空。");
        }
        return NO;
    }
    NSData *pngData = QC2DGeneratePNGData(text, symbology, options, error);
    if (!pngData) {
        return NO;
    }
    NSError *writeError = nil;
    if (![pngData writeToFile:filePath options:NSDataWritingAtomic error:&writeError]) {
        if (error) {
            *error = QC2DEncodeError(QC2DErrorImageWrite,
                                     writeError.localizedDescription ?: @"二维码 PNG 保存失败：写文件失败。");
        }
        return NO;
    }
    return YES;
}
