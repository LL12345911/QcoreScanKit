//
//  QCFormat.h
//  QCore
//
//  QR 格式信息（15 位 BCH(15,5) + 掩码 0x5412）编解码。
//

#import "QCDecoderInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// 纠错等级名（"L"/"M"/"Q"/"H"），非法值返回 ""。
/// @param ec 纠错等级或纠错编码数据。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT const char *QCECLevelName(int ec);

/// 解码两份 15 位格式信息副本（同时检查加掩码与未加掩码形式），汉明距离 <= 3 时有效。
/// @param bits1 参数 bits1，用于控制当前方法的处理逻辑。
/// @param bits2 参数 bits2，用于控制当前方法的处理逻辑。
/// @param outInfo 输出参数 outInfo，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCDecodeFormatInformation(uint16_t bits1, uint16_t bits2, QCFormatInfo *_Nullable outInfo);

/// 返回按最小汉明距离排序的格式候选（最多 32 个，limit > 0 时截断）。
/// @param bits1 参数 bits1，用于控制当前方法的处理逻辑。
/// @param bits2 参数 bits2，用于控制当前方法的处理逻辑。
/// @param limit 参数 limit，用于控制当前方法的处理逻辑。
/// @param outCandidates 输出参数 outCandidates，用于接收处理结果。
/// @return 返回计算结果。
FOUNDATION_EXPORT int QCCandidateFormats(uint16_t bits1, uint16_t bits2, int limit, QCFormatInfo *_Nonnull outCandidates);

/// 格式信息查表（由构造器初始化）。
extern QCFormatEntry QCFormatTable[32];

NS_ASSUME_NONNULL_END
