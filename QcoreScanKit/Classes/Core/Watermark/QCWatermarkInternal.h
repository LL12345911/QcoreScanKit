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

/// 扩展自由水印（version = 4/5）内部使用的抗重编码强度：仅写亮度通道 Y，
/// 在 HEIC/JPEG 重编码后仍可通过 RS 纠错恢复，同时控制平滑区域块状痕迹。
/// 与 Python 端 watermark.EXTENDED_BLIND_STRENGTH 对齐。
FOUNDATION_EXPORT const double QCWatermarkExtendedBlindStrengthInternal;

/// 旧版扩展水印固定强度（三通道，兼容历史已上传图片提取）。
/// 与 Python 端 watermark.EXTENDED_LEGACY_BLIND_STRENGTH 对齐。
FOUNDATION_EXPORT const double QCWatermarkExtendedLegacyBlindStrengthInternal;

/// 标准 DCT 提取回退搜索的总分块处理预算，避免大尺寸非水印图片长时间占用后台线程。
/// 与 Python 端 watermark.DCT_BLOCK_BUDGET 对齐。
FOUNDATION_EXPORT const long long QCWatermarkDCTBlockBudgetInternal;

/// 标准 DCT 等比缩放回退候选档位个数。
FOUNDATION_EXPORT const NSUInteger QCWatermarkDCTFallbackScaleCountInternal;

/// 标准 DCT 等比缩放回退候选档位（覆盖截图/转发造成的常见缩放）。
/// 与 Python 端 watermark.DCT_FALLBACK_SCALES 逐项对齐。
FOUNDATION_EXPORT const double QCWatermarkDCTFallbackScalesInternal[];

/// 标准 DCT 像素级嵌入的分片并行开关（默认 YES）。
/// 置 NO 可强制串行回退，用于排查并行相关问题；并行与串行输出必须逐字节一致。
FOUNDATION_EXPORT BOOL QCWatermarkEmbedParallelEnabledInternal;

/// 带时间预算/取消回调的提取入口（回退链在阶段边界检查并短路返回 nil）。
/// @param image 输入图像。
/// @param deadline CFAbsoluteTime 绝对截止时间；0 表示不限时（与公开 QCWatermarkExtract 行为一致）。
/// @param cancelCheck 返回 YES 时在下一阶段边界中止提取；nil 表示不取消。
/// @param error 失败时写入错误对象；主动取消/超时返回 nil 且不设置 error。
FOUNDATION_EXPORT QCWatermarkResult *_Nullable QCWatermarkExtractWithRunControl(CGImageRef image,
                                                                                CFAbsoluteTime deadline,
                                                                                BOOL (^_Nullable cancelCheck)(void),
                                                                                NSError *_Nullable *_Nullable error);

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