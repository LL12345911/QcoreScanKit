//
//  QCWatermarkInternal.h
//  QcoreScanKit
//
//  水印模块内部协作接口（不属于公开 Pod 头文件），仅供同模块裁剪恢复模块使用。
//

#ifndef QCWatermarkInternal_h
#define QCWatermarkInternal_h

#import <Foundation/Foundation.h>
#import "QCWatermark.h"

NS_ASSUME_NONNULL_BEGIN

/// 高鲁棒核心重复帧的编码比特数（127 字节数据 + 128 字节 RS 校验）。
FOUNDATION_EXPORT const NSUInteger QCWatermarkCoreFrameEncodedBitsInternal;

/// 高鲁棒核心重复帧嵌入/提取使用的盲水印标准强度（对应 d1 = 42、d2 = 28 × 5/6、仅亮度通道）。
FOUNDATION_EXPORT const double QCWatermarkCoreBlindStrengthInternal;

/// 使用多个候选恢复图的软投票均值解析高鲁棒核心重复帧。
/// 依次以普通均值与可选可靠性加权均值、多组阈值重建 2040 bit 候选流，并执行 RS(127,128) 纠错、
/// magic/version/长度与 CRC 校验；用于裁剪叠加缩放攻击后的多假设恢复融合解码。
/// @param averages 普通软投票均值数组，长度至少为 QCWatermarkCoreFrameEncodedBitsInternal。
/// @param weightedAverages 可靠性加权软投票均值数组，可为 nil；非空时长度至少为 2040。
/// @param blockCount 参与融合的原始投票分块总数。
/// @param error 未解出有效核心帧或参数非法时写入错误对象；成功时可传 NULL。
/// @return 解析成功返回水印结果；失败返回 nil。
FOUNDATION_EXPORT QCWatermarkResult *_Nullable QCWatermarkExtractCoreFromVoteAverages(
    NSArray<NSNumber *> *_Nullable averages,
    NSArray<NSNumber *> *_Nullable weightedAverages,
    NSUInteger blockCount,
    NSError *_Nullable *_Nullable error);

/// 内部扩展：填充高鲁棒核心重复帧的前 32 个固定头部比特（magic0、magic1、version、载荷长度高字节 0）。
/// @param outBits 输出 32 字节数组，每字节为 0 或 1，按核心帧比特流原始顺序排列。
FOUNDATION_EXPORT void QCWatermarkGetCoreHeaderBitsInternal(uint8_t * _Nonnull outBits);

NS_ASSUME_NONNULL_END

#endif /* QCWatermarkInternal_h */