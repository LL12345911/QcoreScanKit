//
//  QCQRTestEncoder.h
//  QCoreTests
//
//  测试用 QR 码矩阵编码器，移植自 Go 版 internal/decoder/decoder_test.go。
//  仅用于单元测试生成合法 QR 矩阵（支持版本 1..40 / 全部纠错等级 / 全部掩码）。
//

#import <Foundation/Foundation.h>
#import "QCDecoder.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(int, QCBitMode) {
    QCBitModeNumeric = 0x1,
    QCBitModeAlphanumeric = 0x2,
    QCBitModeByte = 0x4,
    QCBitModeECI = 0x7,
    QCBitModeKanji = 0x8,
};

/// 位写入器。
@interface QCBitWriter : NSObject

- (void)writeValue:(uint32_t)val bits:(int)n;

/// 按 QR 规范补齐终止符 / 字节对齐 / 0xEC 0x11 填充字节，返回 totalDataBytes 字节。
- (NSData *)toBytes:(int)totalDataBytes;

@end

/// 计算 EN 模式下模式指示符字符计数位宽（对应 Go charCountBits）。
FOUNDATION_EXPORT int QCCharCountBits(int mode, int version);

/// 写入 Byte 段。
FOUNDATION_EXPORT void QCWriteByteSegment(QCBitWriter *bw, int version, NSData *data);

/// 写入 Numeric 段。
FOUNDATION_EXPORT void QCWriteNumericSegment(QCBitWriter *bw, int version, NSString *digits);

/// 写入 Alphanumeric 段。
FOUNDATION_EXPORT void QCWriteAlnumSegment(QCBitWriter *bw, int version, NSString *s);

/// 使用 QR 生成多项式计算 nEC 个 Reed-Solomon 校验字节。
/// 返回长度 len + nEC 的 NSData（前 len 字节为 data）。
FOUNDATION_EXPORT NSData *QCEncodeRSTest(const uint8_t *data, int len, int nEC);

/// 生成 dim x dim 行优先 QR 模块矩阵（true = 黑），调用方负责 free。
FOUNDATION_EXPORT bool *QCEncodeTestQR(int version, int ecLevel, int mask,
                                       void (^payload)(QCBitWriter *bw, int version));

NS_ASSUME_NONNULL_END