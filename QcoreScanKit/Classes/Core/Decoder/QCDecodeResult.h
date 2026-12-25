//
//  QCDecodeResult.h
//  QCore
//
//  QR 解码结果模型（QCDecodeResult）实现与内部声明入口。
//  公开只读属性见 QCDecoder.h；本头仅暴露供 QCDecoder 使用的内部构造入口。
//

#import "QCDecoderInternal.h"

NS_ASSUME_NONNULL_BEGIN

@interface QCDecodeResult (QCInternal)
/// 内部构造：由矩阵解码入口在完成 RS 纠错与位流解析后调用。
/// @param text 解码文本（UTF-8 或经 ECI 字符集转换后的字符串）。
/// @param rawBytes 原始解码字节数据（用于保留不可直接文本化的数据）。
/// @param version 二维码版本号（1..40）。
/// @param ecLevel 纠错等级名称（"L"/"M"/"Q"/"H"）。
/// @param mask 使用的数据掩码编号（0..7）。
/// @param mirrored 是否按镜像（转置）方向解出。
/// @param bitErrors Reed-Solomon 纠错修正的比特错误总数。
/// @return 返回初始化解码结果对象；初始化失败时返回 nil。
- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *)rawBytes
                     version:(int)version
                     ecLevel:(NSString *)ecLevel
                        mask:(int)mask
                    mirrored:(BOOL)mirrored
                   bitErrors:(int)bitErrors;
@end

NS_ASSUME_NONNULL_END

NS_ASSUME_NONNULL_BEGIN
// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

@interface QCDecodeResult ()
@property (nonatomic, readwrite, copy) NSString *text;
@property (nonatomic, readwrite, copy, nullable) NSData *rawBytes;
@property (nonatomic, readwrite) int version;
@property (nonatomic, readwrite, copy) NSString *ecLevel;
@property (nonatomic, readwrite) int mask;
@property (nonatomic, readwrite) BOOL mirrored;
@property (nonatomic, readwrite) int bitErrors;
@end

@implementation QCDecodeResult
/// 内部构造：由矩阵解码入口在完成 RS 纠错与位流解析后调用。
/// @param text 解码文本（UTF-8 或经 ECI 字符集转换后的字符串）。
/// @param rawBytes 原始解码字节数据（用于保留不可直接文本化的数据）。
/// @param version 二维码版本号（1..40）。
/// @param ecLevel 纠错等级名称（"L"/"M"/"Q"/"H"）。
/// @param mask 使用的数据掩码编号（0..7）。
/// @param mirrored 是否按镜像（转置）方向解出。
/// @param bitErrors Reed-Solomon 纠错修正的比特错误总数。
/// @return 返回初始化解码结果对象；初始化失败时返回 nil。
- (instancetype)initWithText:(NSString *)text rawBytes:(NSData *)rawBytes version:(int)version
                     ecLevel:(NSString *)ecLevel mask:(int)mask mirrored:(BOOL)mirrored bitErrors:(int)bitErrors {
    self = [super init];
    if (self) {
        _text = [text copy];
        _rawBytes = [rawBytes copy];
        _version = version;
        _ecLevel = [ecLevel copy];
        _mask = mask;
        _mirrored = mirrored;
        _bitErrors = bitErrors;
    }
    return self;
}
@end
NS_ASSUME_NONNULL_END
