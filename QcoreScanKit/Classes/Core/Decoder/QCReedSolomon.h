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

/// 软置信 RS 缓冲解码：dstOut 至少 count 字节。
/// @return -1 失败；0 无需纠错；1 成功（含纠错）。
FOUNDATION_EXPORT int QCDecodeRSSoftBuf(const uint8_t *_Nonnull codewords, int count,
                                        const uint8_t *_Nullable confidences, int numECCodewords,
                                        uint8_t *_Nonnull dstOut, int *_Nullable outNumErrors);

NS_ASSUME_NONNULL_END
