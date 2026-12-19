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

/// QCGFAdd：二维码解码相关计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @return 返回计算结果。
static inline uint8_t QCGFAdd(uint8_t a, uint8_t b) { return a ^ b; }

/// QCGFMul：二维码解码相关计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @return 返回计算结果。
static inline uint8_t QCGFMul(uint8_t a, uint8_t b) {
    if (a == 0 || b == 0) { return 0; }
    return QCGFExp[(int)QCGLog[a] + (int)QCGLog[b]];
}

/// QCGFDiv：二维码解码相关计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @return 返回计算结果。
static inline uint8_t QCGFDiv(uint8_t a, uint8_t b) {
    if (a == 0) { return 0; }
    return QCGFExp[(int)QCGLog[a] - (int)QCGLog[b] + 255];
}

/// QCGFInv：二维码解码相关计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @return 返回计算结果。
static inline uint8_t QCGFInv(uint8_t a) {
    return QCGFExp[255 - (int)QCGLog[a]];
}

/// QCGFPow：二维码解码相关计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param n 元素数量或迭代次数。
/// @return 返回计算结果。
static inline uint8_t QCGFPow(uint8_t a, int n) {
    if (n == 0) { return 1; }
    if (a == 0) { return 0; }
    int m = n % 255;
    if (m < 0) { m += 255; }
    return QCGFExp[((int)QCGLog[a] * m) % 255];
}

/// QCOnesCount32：二维码解码相关计算。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
static inline int QCOnesCount32(uint32_t v) { return __builtin_popcount(v); }
/// QCOnesCount16：二维码解码相关计算。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
static inline int QCOnesCount16(uint16_t v) { return __builtin_popcount((unsigned)v); }
/// QCOnesCount8：二维码解码相关计算。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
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

/// 计算已采样矩阵两份格式信息副本的最小汉明距离；用于判断遮挡恢复是否值得信任。
/// @param matrix 已采样模块矩阵（行优先，true 表示黑模块）。
/// @param dim 模块矩阵边长（21..177）。
/// @return 返回 0..15 的最小汉明距离；无有效格式候选或参数非法返回 99。
FOUNDATION_EXPORT int QCFormatHammingDistanceForMatrix(const bool *_Nonnull matrix, int dim);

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
/// @param version 二维码版本号（1..40）。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT const QCVersionLayout *_Nullable QCGetVersionLayout(int version);

/// 版本号对应的 18 位 Golay 版本码（版本 7..40；其他返回 0）。
/// @param version 二维码版本号（1..40）。
/// @return 返回计算结果。
FOUNDATION_EXPORT uint32_t QCVersionGolayCode(int version);

/// 软置信 RS 缓冲解码：dstOut 至少 count 字节。
/// @param codewords 参数 codewords，用于控制当前方法的处理逻辑。
/// @param count 数量。
/// @param confidences 参数 confidences，用于控制当前方法的处理逻辑。
/// @param numECCodewords 数量参数 numECCodewords。
/// @param dstOut 参数 dstOut，用于控制当前方法的处理逻辑。
/// @param outNumErrors 输出参数 outNumErrors，用于接收处理结果。
/// @return -1 失败；0 无需纠错；1 成功（含纠错）。
FOUNDATION_EXPORT int QCDecodeRSSoftBuf(const uint8_t *_Nonnull codewords, int count,
                                        const uint8_t *_Nullable confidences, int numECCodewords,
                                        uint8_t *_Nonnull dstOut, int *_Nullable outNumErrors);

NS_ASSUME_NONNULL_END