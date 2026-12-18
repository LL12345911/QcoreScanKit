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
    int ecLevel;      ///< QCECLevel 值
    int mask;         ///< 数据掩码 0..7
    int hammingDist;  ///< 与输入的最小汉明距离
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

/// 纠错等级名（"L"/"M"/"Q"/"H"），非法值返回 ""。
FOUNDATION_EXPORT const char *QCECLevelName(int ec);

/// 解码两份 15 位格式信息副本（同时检查加掩码与未加掩码形式），汉明距离 <= 3 时有效。
FOUNDATION_EXPORT BOOL QCDecodeFormatInformation(uint16_t bits1, uint16_t bits2, QCFormatInfo *_Nullable outInfo);

/// 返回按最小汉明距离排序的格式候选（最多 32 个，limit > 0 时截断）。
FOUNDATION_EXPORT int QCCandidateFormats(uint16_t bits1, uint16_t bits2, int limit, QCFormatInfo *_Nonnull outCandidates);

/// 版本号对应的模块边长（17 + 4*version）；版本非法返回 0。
FOUNDATION_EXPORT int QCDimensionForVersion(int version);

/// 版本 1..40 的对齐图案中心坐标数组（只读静态内存）；无对齐图案返回 NULL。
/// @param outCount 接收坐标数（可为 NULL）。
FOUNDATION_EXPORT const int *_Nullable QCAlignmentPatternCenters(int version, int *_Nullable outCount);

/// 解码两份 18 位 Golay(18,6) 版本信息（版本 7..40），汉明距离 <= 3 时有效。
FOUNDATION_EXPORT BOOL QCDecodeVersionInformation(uint32_t bits1, uint32_t bits2, int *_Nullable outVersion);

/// 数据掩码判定（mask 0..7，r 行 c 列）。
FOUNDATION_EXPORT BOOL QCApplyDataMask(int mask, int r, int c);

/// 构建 dim x dim 功能区掩码（true 表示非数据模块）；写入 outMask（长度 dim*dim，行优先）。
FOUNDATION_EXPORT void QCBuildFunctionPatternMask(int version, bool *_Nonnull outMask, int *_Nullable outDim);

/// 按标准之字形顺序遍历矩阵提取原始码字（跳过功能区）。
/// @param outCodewords  码字输出，容量 totalCodewords
/// @param outCwConf     每个码字的最小模块置信度，可为 NULL
/// @param outBitPos     每个码字 8 个模块的 {row, col} 坐标（MSB 在前），可为 NULL
/// @return 提取到的码字数；参数非法返回 -1。
FOUNDATION_EXPORT int QCExtractRawCodewords(const bool *_Nonnull bits, const uint8_t *_Nullable conf, int version,
                                            uint8_t *_Nonnull outCodewords, uint8_t *_Nullable outCwConf,
                                            int (*_Nullable outBitPos)[2], int *_Nullable outBitCount);

#pragma mark - RS 纠错

/// 对码字块做硬判决 Reed-Solomon 解码（Berlekamp-Massey + Chien + Forney + 校验子验证）。
/// codewords[0] 对应 x^(n-1)，codewords[n-1] 对应 x^0，支持 2t + len(erasures) <= numECCodewords。
/// @param outCorrected 至少 capacity 字节，成功时写入修正后的码字
/// @param outErrors    成功时写入修正的符号数
/// @return 成功返回 YES。
FOUNDATION_EXPORT BOOL QCDecodeRS(const uint8_t *_Nonnull codewords, int count, int numECCodewords,
                                  const int *_Nullable erasures, int erasureCount,
                                  uint8_t *_Nonnull outCorrected, int *_Nullable outErrors);

/// 硬判决失败后按置信度从低到高标记 e = 2,4,6... 个擦除（上限 numECCodewords-2）重试。
/// @param outCorrected 至少 count 字节。
FOUNDATION_EXPORT BOOL QCDecodeRSWithSoftConfidence(const uint8_t *_Nonnull codewords, const uint8_t *_Nullable confidences,
                                                    int count, int numECCodewords,
                                                    uint8_t *_Nonnull outCorrected, int *_Nullable outErrors);

#pragma mark - 位流解析

/// 解析去交织后的 QR 数据码字（数值 / 字母数字 / 字节 / Kanji / ECI / FNC1 / 结构化追加）。
/// @param outText    解码文本（可为 NULL）
/// @param outRawBytes 原始字节（可为 NULL）
/// @param outError   失败时填充错误
/// @return 成功返回 YES。
FOUNDATION_EXPORT BOOL QCDecodeBitstream(const uint8_t *_Nonnull data, int length, int version,
                                         NSString *_Nullable *_Nullable outText,
                                         NSData *_Nullable *_Nullable outRawBytes,
                                         NSError *_Nullable *_Nullable outError);

#pragma mark - 矩阵解码

/// 解码二值 QR 模块矩阵（bits 为 dim*dim 行优先，true = 黑；conf 可为 NULL，默认 255）。
/// 先尝试正常方向，失败后回退镜像（转置）方向。
/// @param error 失败时填充错误（优先返回正常方向的错误）。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCDecodeMatrix(const bool *_Nonnull bits, const uint8_t *_Nullable conf,
                                                           int dim, NSError *_Nullable *_Nullable error);

NS_ASSUME_NONNULL_END