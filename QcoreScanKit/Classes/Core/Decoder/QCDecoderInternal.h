//
//  QCDecoderInternal.h
//  QCore
//
//  decoder 模块内部共享声明（GF(256)、版本表、格式表、版本布局缓存）。
//

#import "QCDecoder.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - GF(256)

/// GF(2^8) 指数表（本原多项式 0x11D）：长度 512，前 255 项为本原元幂次，后段重复以支持直接下标相加。
extern uint8_t QCGFExp[512];

/// GF(2^8) 对数表：下标为域元素 0..255，值为其相对于本原元的离散对数（0 位置未使用）。
extern uint8_t QCGLog[256];

/// GF(2^8) 加法（与按位异或等价）。
/// @param a 加数，GF(256) 元素（0..255）。
/// @param b 另一个加数，GF(256) 元素（0..255）。
/// @return 返回 a 与 b 的域加法结果（a ^ b）。
static inline uint8_t QCGFAdd(uint8_t a, uint8_t b) { return a ^ b; }

/// GF(2^8) 乘法（查指数/对数表）。
/// @param a 因子，GF(256) 元素（0..255）。
/// @param b 因子，GF(256) 元素（0..255）。
/// @return 返回 a 与 b 的域乘积；任一因子为 0 时返回 0。
static inline uint8_t QCGFMul(uint8_t a, uint8_t b) {
    if (a == 0 || b == 0) { return 0; }
    return QCGFExp[(int)QCGLog[a] + (int)QCGLog[b]];
}

/// GF(2^8) 除法（查指数/对数表）。
/// @param a 被除数，GF(256) 元素（0..255）。
/// @param b 除数，应为非零 GF(256) 元素（1..255）。
/// @return 返回 a / b 的域商；被除数为 0 时返回 0。
static inline uint8_t QCGFDiv(uint8_t a, uint8_t b) {
    if (a == 0) { return 0; }
    return QCGFExp[(int)QCGLog[a] - (int)QCGLog[b] + 255];
}

/// GF(2^8) 乘法逆元。
/// @param a 待求逆的 GF(256) 元素，调用方应保证非零。
/// @return 返回 a 的乘法逆元（满足 a * a^-1 = 1）。
static inline uint8_t QCGFInv(uint8_t a) {
    return QCGFExp[255 - (int)QCGLog[a]];
}

/// GF(2^8) 幂运算。
/// @param a 底数，GF(256) 元素（0..255）。
/// @param n 指数，可为负数（按模 255 归约）。
/// @return 返回 a^n；n 为 0 时返回 1，a 为 0 且 n 非零时返回 0。
static inline uint8_t QCGFPow(uint8_t a, int n) {
    if (n == 0) { return 1; }
    if (a == 0) { return 0; }
    int m = n % 255;
    if (m < 0) { m += 255; }
    return QCGFExp[((int)QCGLog[a] * m) % 255];
}

/// 统计 32 位无符号整数中置 1 的比特数量。
/// @param v 待统计的 32 位整数。
/// @return 返回 v 中值为 1 的二进制位数（0..32）。
static inline int QCOnesCount32(uint32_t v) { return __builtin_popcount(v); }

/// 统计 16 位无符号整数中置 1 的比特数量。
/// @param v 待统计的 16 位整数。
/// @return 返回 v 中值为 1 的二进制位数（0..16）。
static inline int QCOnesCount16(uint16_t v) { return __builtin_popcount((unsigned)v); }

/// 统计 8 位无符号整数中置 1 的比特数量。
/// @param v 待统计的 8 位整数。
/// @return 返回 v 中值为 1 的二进制位数（0..8）。
static inline int QCOnesCount8(uint8_t v) { return __builtin_popcount((unsigned)v); }

#pragma mark - 版本与 RS 分块表

/// Reed-Solomon 纠错分块组：一组规格相同的 RS 数据块。
typedef struct {
    int count;          ///< 该组包含的 RS 块数量。
    int dataCodewords;  ///< 每个块承载的数据码字数（不含纠错码字）。
} QCECBlockGroup;

/// 指定版本与纠错等级下的 RS 分块规格。
typedef struct {
    int totalCodewords;      ///< 该版本二维码的总码字数（数据 + 纠错）。
    int ecPerBlock;          ///< 每个 RS 块包含的纠错码字数。
    QCECBlockGroup group1;   ///< 第一组分块规格（总是存在）。
    QCECBlockGroup group2;   ///< 第二组分块规格（count 为 0 表示不存在）。
} QCECBlockSpec;

/// RS 分块规格表，下标为 `[version][ecLevel]`：version 为 1..40，ecLevel 见 QCECLevel。
extern const QCECBlockSpec QCECBlocks[41][4];

/// 计算已采样矩阵两份格式信息副本的最小汉明距离；用于判断遮挡恢复是否值得信任。
/// @param matrix 已采样模块矩阵（行优先，true 表示黑模块）。
/// @param dim 模块矩阵边长（21..177）。
/// @return 返回 0..15 的最小汉明距离；无有效格式候选或参数非法返回 99。
FOUNDATION_EXPORT int QCFormatHammingDistanceForMatrix(const bool *_Nonnull matrix, int dim);

#pragma mark - 格式表

/// 格式信息表项：纠错等级与掩码组合及其 BCH 编码结果。
typedef struct {
    int ecLevel;        ///< 纠错等级编码（QCECLevel 值）。
    const char *ecName; ///< 纠错等级名称（"L"/"M"/"Q"/"H"）。
    int mask;           ///< 数据掩码编号（0..7）。
    uint16_t unmasked;  ///< 未异或格式掩码的 15 位 BCH 编码。
    uint16_t masked;    ///< 与 0x5412 异或后的 15 位格式信息（实际写入矩阵的形式）。
} QCFormatEntry;

/// 格式信息表（32 项，按 ecLevel 从 0..3、mask 从 0..7 顺序排列），由模块加载时的构造函数填充。
extern QCFormatEntry QCFormatTable[32];

#pragma mark - 版本布局

/// 单个 QR 版本的模块布局缓存。
typedef struct {
    bool *fnMask;               ///< dim*dim 的功能区掩码（true 表示非数据模块）。
    int dim;                    ///< 模块矩阵边长（17 + 4*version）。
    int totalCodewords;         ///< 该版本的总码字数。
    uint8_t (*bitCoords)[8][2]; ///< totalCodewords 组 {row, col} 模块坐标，按之字形读取顺序排列。
    uint8_t *maskXor;           ///< 8 * totalCodewords 个掩码位（按 mask 分组，每组 totalCodewords 字节）。
} QCVersionLayout;

/// 获取（懒构建并缓存）指定版本的布局。
/// @param version 二维码版本号（1..40）。
/// @return 返回该版本的布局缓存指针；版本非法或内存分配失败时返回 NULL。
FOUNDATION_EXPORT const QCVersionLayout *_Nullable QCGetVersionLayout(int version);

/// 计算版本号对应的 18 位 Golay(18,6) 版本信息码字。
/// @param version 二维码版本号（7..40 有效）。
/// @return 返回 18 位版本信息码（含 6 位版本号与 12 位校验位）；version 不在 7..40 范围时返回 0。
FOUNDATION_EXPORT uint32_t QCVersionGolayCode(int version);

/// 软置信 RS 缓冲解码：在硬判决失败后按置信度尝试少量擦除重试。
/// @param codewords 输入码字数组（长度至少 count）。
/// @param count 码字总数（数据 + 纠错）。
/// @param confidences 每个码字的最小模块置信度数组（可为 NULL；为 NULL 时不做软信息重试）。
/// @param numECCodewords 纠错码字数量，决定最大可纠正错误/擦除能力。
/// @param dstOut 输出缓冲区（长度至少 count），成功时写入纠正后的码字。
/// @param outNumErrors 可选输出，成功时写入修正的符号/擦除数。
/// @return -1 表示参数非法或失败；0 表示无需纠错（校验子全零）；1 表示纠错成功。
FOUNDATION_EXPORT int QCDecodeRSSoftBuf(const uint8_t *_Nonnull codewords, int count,
                                        const uint8_t *_Nullable confidences, int numECCodewords,
                                        uint8_t *_Nonnull dstOut, int *_Nullable outNumErrors);

NS_ASSUME_NONNULL_END
