//
//  QCDecoderInternal.h
//  QCore
//
//  decoder 模块内部共享声明（GF(256)、版本表、格式表、版本布局缓存）。
//

#import "QCDecoder.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - GF(256)

extern uint8_t QCGFExp[512];
extern uint8_t QCGLog[256];

static inline uint8_t QCGFAdd(uint8_t a, uint8_t b) { return a ^ b; }

static inline uint8_t QCGFMul(uint8_t a, uint8_t b) {
    if (a == 0 || b == 0) { return 0; }
    return QCGFExp[(int)QCGLog[a] + (int)QCGLog[b]];
}

static inline uint8_t QCGFDiv(uint8_t a, uint8_t b) {
    if (a == 0) { return 0; }
    return QCGFExp[(int)QCGLog[a] - (int)QCGLog[b] + 255];
}

static inline uint8_t QCGFInv(uint8_t a) {
    return QCGFExp[255 - (int)QCGLog[a]];
}

static inline uint8_t QCGFPow(uint8_t a, int n) {
    if (n == 0) { return 1; }
    if (a == 0) { return 0; }
    int m = n % 255;
    if (m < 0) { m += 255; }
    return QCGFExp[((int)QCGLog[a] * m) % 255];
}

static inline int QCOnesCount32(uint32_t v) { return __builtin_popcount(v); }
static inline int QCOnesCount16(uint16_t v) { return __builtin_popcount((unsigned)v); }
static inline int QCOnesCount8(uint8_t v) { return __builtin_popcount((unsigned)v); }

#pragma mark - 版本与 RS 分块表

typedef struct {
    int count;
    int dataCodewords;
} QCECBlockGroup;

typedef struct {
    int totalCodewords;
    int ecPerBlock;
    QCECBlockGroup group1;
    QCECBlockGroup group2;
} QCECBlockSpec;

/// [version][ecLevel]，version 1..40，ecLevel 见 QCECLevel。
extern const QCECBlockSpec QCECBlocks[41][4];

#pragma mark - 格式表

typedef struct {
    int ecLevel;
    const char *ecName;
    int mask;
    uint16_t unmasked;
    uint16_t masked;
} QCFormatEntry;

extern QCFormatEntry QCFormatTable[32];

#pragma mark - 版本布局

typedef struct {
    bool *fnMask;           ///< dim*dim 功能区掩码
    int dim;
    int totalCodewords;
    uint8_t (*bitCoords)[8][2]; ///< totalCodewords 组 {row,col} 坐标
    uint8_t *maskXor;       ///< 8 * totalCodewords 个掩码字节
} QCVersionLayout;

/// 获取（懒构建并缓存）指定版本的布局；非法版本返回 NULL。
FOUNDATION_EXPORT const QCVersionLayout *_Nullable QCGetVersionLayout(int version);

/// 版本号对应的 18 位 Golay 版本码（版本 7..40；其他返回 0）。
FOUNDATION_EXPORT uint32_t QCVersionGolayCode(int version);

/// 软置信 RS 缓冲解码：dstOut 至少 count 字节。
/// @return -1 失败；0 无需纠错；1 成功（含纠错）。
FOUNDATION_EXPORT int QCDecodeRSSoftBuf(const uint8_t *_Nonnull codewords, int count,
                                        const uint8_t *_Nullable confidences, int numECCodewords,
                                        uint8_t *_Nonnull dstOut, int *_Nullable outNumErrors);

NS_ASSUME_NONNULL_END