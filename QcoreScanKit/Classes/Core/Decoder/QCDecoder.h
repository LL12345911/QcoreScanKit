//
//  QCDecoder.h
//  QCore
//
//  QR 码矩阵解码：格式信息 / 版本信息 Golay 解码、Reed-Solomon 纠错（含软置信擦除）、
//  数据掩码、码字提取与位流解析。
//  由 Go 版 qcore/internal/decoder 等价迁移。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 纠错等级编码（ISO/IEC 18004 Table 12）。
typedef NS_ENUM(int, QCECLevel) {
    QCECLevelM = 0, // 00 -> M (~15%)
    QCECLevelL = 1, // 01 -> L (~7%)
    QCECLevelH = 2, // 10 -> H (~30%)
    QCECLevelQ = 3, // 11 -> Q (~25%)
};

/// 格式信息候选。
typedef struct {
    int ecLevel;      ///< QCECLevel 值（0..3）。
    int mask;         ///< 数据掩码 0..7。
    int hammingDist;  ///< 与输入格式位的最小汉明距离（0..15）。
} QCFormatInfo;

/// 解码结果（对应 Go decoder.DecodeResult）。
@interface QCDecodeResult : NSObject

/// 解码文本（UTF-8，可能经过 ECI 字符集转换）。
@property (nonatomic, readonly, copy) NSString *text;

/// 原始解码字节。
@property (nonatomic, readonly, copy) NSData *rawBytes;

/// QR 版本 1..40。
@property (nonatomic, readonly) int version;

/// 纠错等级名："L" / "M" / "Q" / "H"。
@property (nonatomic, readonly, copy) NSString *ecLevel;

/// 使用的数据掩码 0..7。
@property (nonatomic, readonly) int mask;

/// 是否按镜像（转置）方向解出。
@property (nonatomic, readonly) BOOL mirrored;

/// RS 纠错修正的比特错误总数。
@property (nonatomic, readonly) int bitErrors;

@end

#pragma mark - 格式 / 版本信息

/// 获取纠错等级对应的名称字符串。
/// @param ec 纠错等级编码（QCECLevel 值 0..3）。
/// @return 返回静态字符串 "L"/"M"/"Q"/"H"；非法编码返回空字符串 ""。
FOUNDATION_EXPORT const char *QCECLevelName(int ec);

/// 解码两份 15 位格式信息副本（同时检查加掩码与未加掩码形式）。
/// @param bits1 第一份 15 位格式信息（矩阵左上角副本，含或不含 0x5412 掩码）。
/// @param bits2 第二份 15 位格式信息（矩阵另一副本，含或不含 0x5412 掩码）。
/// @param outInfo 可选输出，解码成功时写入最佳格式候选（纠错等级、掩码与汉明距离）。
/// @return 最小汉明距离 <= 3（或完全匹配）时返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCDecodeFormatInformation(uint16_t bits1, uint16_t bits2, QCFormatInfo *_Nullable outInfo);

/// 返回按最小汉明距离排序的格式候选，供遮挡/污损时多候选尝试。
/// @param bits1 第一份 15 位格式信息。
/// @param bits2 第二份 15 位格式信息。
/// @param limit 最多返回的候选数量；<= 0 时返回全部 32 个候选。
/// @param outCandidates 输出数组，容量至少 32 个 QCFormatInfo。
/// @return 返回实际写入的候选数量（1..32）。
FOUNDATION_EXPORT int QCCandidateFormats(uint16_t bits1, uint16_t bits2, int limit, QCFormatInfo *_Nonnull outCandidates);

/// 计算版本号对应的模块边长。
/// @param version 二维码版本号（1..40）。
/// @return 返回边长 17 + 4*version；版本非法时返回 0。
FOUNDATION_EXPORT int QCDimensionForVersion(int version);

/// 版本 1..40 的对齐图案中心坐标数组（只读静态内存）；无对齐图案返回 NULL。
/// @param version 二维码版本号（1..40）。
/// @param outCount 可选输出，接收坐标数组的元素个数；无对齐图案时写 0。
/// @return 返回对齐图案中心坐标数组指针（模块单位）；无对齐图案或版本非法时返回 NULL。
FOUNDATION_EXPORT const int *_Nullable QCAlignmentPatternCenters(int version, int *_Nullable outCount);

/// 解码两份 18 位 Golay(18,6) 版本信息（版本 7..40）。
/// @param bits1 第一份 18 位版本信息（右上角副本）。
/// @param bits2 第二份 18 位版本信息（左下角副本）。
/// @param outVersion 可选输出，解码成功时写入版本号（7..40）。
/// @return 最小汉明距离 <= 3 时返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCDecodeVersionInformation(uint32_t bits1, uint32_t bits2, int *_Nullable outVersion);

/// 计算指定掩码在矩阵 (r, c) 模块上是否翻转数据模块。
/// @param mask 掩码编号（0..7）。
/// @param r 模块行索引（0 起）。
/// @param c 模块列索引（0 起）。
/// @return 该模块需要取反（异或 1）以还原数据时返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCApplyDataMask(int mask, int r, int c);

/// 构建 dim x dim 功能区掩码（true 表示非数据模块：定位/校正/时序/格式/版本等）。
/// @param version 二维码版本号（1..40）。
/// @param outMask 输出缓冲区，长度至少 dim*dim，按行优先写入 true/false。
/// @param outDim 可选输出，写入模块矩阵边长 dim（17 + 4*version）。
FOUNDATION_EXPORT void QCBuildFunctionPatternMask(int version, bool *_Nonnull outMask, int *_Nullable outDim);

/// 按标准之字形顺序遍历矩阵提取原始码字（跳过功能区）。
/// @param bits 模块位矩阵（行优先，长度 dim*dim，true 表示黑模块）。
/// @param conf 可选每模块置信度数组（0..255，长度 dim*dim）；可为 NULL。
/// @param version 二维码版本号（1..40）。
/// @param outCodewords 输出缓冲区，容量至少 totalCodewords 字节。
/// @param outCwConf 可选输出，接收每个码字 8 位中的最小模块置信度（长度 totalCodewords）。
/// @param outBitPos 可选输出，接收每个码字 8 位对应的模块坐标 {row, col}（长度 totalCodewords）。
/// @param outBitCount 可选输出，接收实际提取到的总比特数。
/// @return 返回成功提取的码字数量；参数非法（版本/矩阵无效）返回 -1。
FOUNDATION_EXPORT int QCExtractRawCodewords(const bool *_Nonnull bits, const uint8_t *_Nullable conf, int version,
                                            uint8_t *_Nonnull outCodewords, uint8_t *_Nullable outCwConf,
                                            int (*_Nullable outBitPos)[2], int *_Nullable outBitCount);

#pragma mark - RS 纠错

/// 对码字块做硬判决 Reed-Solomon 解码（Berlekamp-Massey + Chien + Forney + 校验子验证）。
/// codewords[0] 对应 x^(n-1)，codewords[n-1] 对应 x^0，支持 2t + len(erasures) <= numECCodewords。
/// @param codewords 输入码字数组（长度至少 count）。
/// @param count 码字总数（数据 + 纠错码字）。
/// @param numECCodewords 纠错码字数量（决定可纠正 t = numEC/2 个错误）。
/// @param erasures 可选擦除位置数组（下标 0..count-1）；可为 NULL。
/// @param erasureCount 擦除位置数量（erasures 非 NULL 时有效）。
/// @param outCorrected 输出缓冲区（容量至少 count 字节），成功时写入修正后的码字。
/// @param outErrors 可选输出，成功时写入修正的错误符号数（含擦除）。
/// @return 纠错成功返回 YES；参数非法或无法纠正返回 NO。
FOUNDATION_EXPORT BOOL QCDecodeRS(const uint8_t *_Nonnull codewords, int count, int numECCodewords,
                                  const int *_Nullable erasures, int erasureCount,
                                  uint8_t *_Nonnull outCorrected, int *_Nullable outErrors);

/// 硬判决失败后按置信度从低到高标记 e = 2,4,6... 个擦除（上限 numECCodewords-2）重试。
/// @param codewords 输入码字数组（长度至少 count）。
/// @param confidences 每个码字的模块置信度数组（长度 count，越小越可疑）；为 NULL 时退化为硬判决。
/// @param count 码字总数（数据 + 纠错码字）。
/// @param numECCodewords 纠错码字数量。
/// @param outCorrected 输出缓冲区（容量至少 count 字节），成功时写入修正后的码字。
/// @param outErrors 可选输出，成功时写入修正的错误/擦除数。
/// @return 任一擦除尝试或硬判决成功返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCDecodeRSWithSoftConfidence(const uint8_t *_Nonnull codewords, const uint8_t *_Nullable confidences,
                                                    int count, int numECCodewords,
                                                    uint8_t *_Nonnull outCorrected, int *_Nullable outErrors);

#pragma mark - 位流解析

/// 解析去交织后的 QR 数据码字（数值 / 字母数字 / 字节 / Kanji / ECI / FNC1 / 结构化追加）。
/// @param data 数据码字字节数组（长度至少 length）。
/// @param length 数据码字数量。
/// @param version 二维码版本号（1..40），用于校验字符计数位宽。
/// @param outText 可选输出，成功时写入解析出的文本。
/// @param outRawBytes 可选输出，成功时写入解码出的原始字节序列。
/// @param outError 可选输出，失败时写入错误对象（域名 QCoreDecoderErrorDomain）。
/// @return 解析成功返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCDecodeBitstream(const uint8_t *_Nonnull data, int length, int version,
                                         NSString *_Nullable *_Nullable outText,
                                         NSData *_Nullable *_Nullable outRawBytes,
                                         NSError *_Nullable *_Nullable outError);

#pragma mark - 矩阵解码

/// 解码二值 QR 模块矩阵（bits 为 dim*dim 行优先，true = 黑；conf 可为 NULL，默认 255）。
/// 先尝试正常方向，失败后回退镜像（转置）方向。
/// @param bits 模块位矩阵（行优先，长度 dim*dim，true 表示黑模块）。
/// @param conf 可选每模块置信度数组（0..255，长度 dim*dim）；为 NULL 时按默认置信度 255 处理。
/// @param dim 二维码模块矩阵边长（21..177）。
/// @param error 可选输出，失败时写入错误对象（优先返回正常方向的错误）。
/// @return 成功返回 QCDecodeResult 对象；无法解码或参数无效返回 nil。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCDecodeMatrix(const bool *_Nonnull bits, const uint8_t *_Nullable conf,
                                                           int dim, NSError *_Nullable *_Nullable error);

NS_ASSUME_NONNULL_END
