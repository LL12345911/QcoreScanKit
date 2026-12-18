//
//  QCBitstream.h
//  QCore
//
//  QR 数据位流解析：字符集、模式段、ECI、FNC1 与结构化追加。
//

#import "QCDecoder.h"

NS_ASSUME_NONNULL_BEGIN

/// 解析去交织后的 QR 数据码字（数值 / 字母数字 / 字节 / Kanji / ECI / FNC1 / 结构化追加）。
/// @param data 输入数据。
/// @param length 数据长度。
/// @param version 二维码版本号（1..40）。
/// @param outText 解码文本（可为 NULL）
/// @param outRawBytes 原始字节（可为 NULL）
/// @param outError 失败时填充错误
/// @return 成功返回 YES。
FOUNDATION_EXPORT BOOL QCDecodeBitstream(const uint8_t *_Nonnull data, int length, int version,
                                         NSString *_Nullable *_Nullable outText,
                                         NSData *_Nullable *_Nullable outRawBytes,
                                         NSError *_Nullable *_Nullable outError);

NS_ASSUME_NONNULL_END
