//
//  QCReedSolomon.h
//  QCore
//
//  Reed-Solomon 纠错（硬判决与软置信擦除重试）。
//

#import "QCDecoderInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// 对码字块做硬判决 Reed-Solomon 解码（Berlekamp-Massey + Chien + Forney + 校验子验证）。
/// codewords[0] 对应 x^(n-1)，codewords[n-1] 对应 x^0，支持 2t + len(erasures) <= numECCodewords。
/// @param codewords 参数 codewords，用于控制当前方法的处理逻辑。
/// @param count 数量。
/// @param numECCodewords 数量参数 numECCodewords。
/// @param erasures 参数 erasures，用于控制当前方法的处理逻辑。
/// @param erasureCount 数量参数 erasureCount。
/// @param outCorrected 至少 capacity 字节，成功时写入修正后的码字
/// @param outErrors 成功时写入修正的符号数
/// @return 成功返回 YES。
FOUNDATION_EXPORT BOOL QCDecodeRS(const uint8_t *_Nonnull codewords, int count, int numECCodewords,
                                  const int *_Nullable erasures, int erasureCount,
                                  uint8_t *_Nonnull outCorrected, int *_Nullable outErrors);

/// 硬判决失败后按置信度从低到高标记 e = 2,4,6... 个擦除（上限 numECCodewords-2）重试。
/// @param codewords 参数 codewords，用于控制当前方法的处理逻辑。
/// @param confidences 参数 confidences，用于控制当前方法的处理逻辑。
/// @param count 数量。
/// @param numECCodewords 数量参数 numECCodewords。
/// @param outCorrected 至少 count 字节。
/// @param outErrors 输出参数 outErrors，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCDecodeRSWithSoftConfidence(const uint8_t *_Nonnull codewords, const uint8_t *_Nullable confidences,
                                                    int count, int numECCodewords,
                                                    uint8_t *_Nonnull outCorrected, int *_Nullable outErrors);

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
