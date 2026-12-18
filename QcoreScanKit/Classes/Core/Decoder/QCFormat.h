//
//  QCFormat.h
//  QCore
//
//  QR 格式信息（15 位 BCH(15,5) + 掩码 0x5412）编解码。
//

#import "QCDecoderInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// 纠错等级名（"L"/"M"/"Q"/"H"），非法值返回 ""。
FOUNDATION_EXPORT const char *QCECLevelName(int ec);

/// 解码两份 15 位格式信息副本（同时检查加掩码与未加掩码形式），汉明距离 <= 3 时有效。
FOUNDATION_EXPORT BOOL QCDecodeFormatInformation(uint16_t bits1, uint16_t bits2, QCFormatInfo *_Nullable outInfo);

/// 返回按最小汉明距离排序的格式候选（最多 32 个，limit > 0 时截断）。
FOUNDATION_EXPORT int QCCandidateFormats(uint16_t bits1, uint16_t bits2, int limit, QCFormatInfo *_Nonnull outCandidates);

/// 格式信息查表（由构造器初始化）。
extern QCFormatEntry QCFormatTable[32];

NS_ASSUME_NONNULL_END
