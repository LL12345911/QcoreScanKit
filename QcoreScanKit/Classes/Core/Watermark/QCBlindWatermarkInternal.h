//
//  QCBlindWatermarkInternal.h
//  QcoreScanKit
//
//  盲水印模块内部扩展接口（不属于公开 Pod 头文件），仅供同模块 QCWatermark 使用。
//

#ifndef QCBlindWatermarkInternal_h
#define QCBlindWatermarkInternal_h

#import "QCBlindWatermark.h"

NS_ASSUME_NONNULL_BEGIN

/// 内部扩展：QCBlindWatermarkRawResult 额外携带按分块可靠性加权的软投票均值，用于扩展水印提取失败时的候选重试。
@interface QCBlindWatermarkRawResult (QCInternalWeightedVotes)
/// 与 averages 等长、原始比特顺序的可靠性加权平均值数组；旧调用路径未生成时可为 nil。
@property (nonatomic, readonly, copy, nullable) NSArray<NSNumber *> *weightedAverages;
@end

/// 可见性优化量化判决安全余量（相对 0.5 判决边界，单位为量化步长比例）。
/// 与 Python 端 blind.BLIND_VISIBILITY_DECISION_MARGIN 对齐。
FOUNDATION_EXPORT const double QCBlindVisibilityDecisionMarginInternal;

/// P5 纹理块可见性优化判决余量（textureVisibility 开启时 detail>=4 的块使用）。
/// 与 Python blind.BLIND_VISIBILITY_TEXTURE_DECISION_MARGIN 对齐。
FOUNDATION_EXPORT const double QCBlindVisibilityTextureDecisionMarginInternal;

/// 软投票固定阈值/k-means 均失败后的回退阈值序列个数。
FOUNDATION_EXPORT const NSUInteger QCBlindDecodeFallbackThresholdCountInternal;

/// 软投票回退阈值序列：几何恢复/重编码后分布整体偏移时依次尝试，
/// 依靠帧头、版本与 CRC16 严格校验避免误识别。与 Python 端 blind.BLIND_DECODE_FALLBACK_THRESHOLDS 逐项对齐。
FOUNDATION_EXPORT const double QCBlindDecodeFallbackThresholdsInternal[];

/// 亮度攻击补偿增益候选个数（提取端附加回退，不改嵌入位流）。
FOUNDATION_EXPORT const NSUInteger QCBlindDecodeGainCandidateCountInternal;

/// 亮度攻击补偿增益候选序列：整体亮度乘以 g 后用 d1*g/d2*g 重新解调恢复量化相位。
/// 与 Python 端 blind.BLIND_DECODE_GAIN_CANDIDATES 逐项对齐。
FOUNDATION_EXPORT const double QCBlindDecodeGainCandidatesInternal[];

/// 盲水印固定帧缩放恢复候选个数。
FOUNDATION_EXPORT const NSUInteger QCBlindScaleRecoveryFactorCountInternal;

/// 盲水印固定帧缩放恢复候选：常见整体缩放攻击的逆比例。
/// 与 Python 端 watermark.BLIND_SCALE_RECOVERY_FACTORS 逐项对齐。
FOUNDATION_EXPORT const double QCBlindScaleRecoveryFactorsInternal[];

/// 内部扩展：盲水印提取，tryGains=YES 时标准候选链失败后追加亮度增益补偿候选。
/// 公开 QCBlindWatermarkExtract 等价于 tryGains=NO；水印回退链固定帧阶段使用 YES。
FOUNDATION_EXPORT QCBlindWatermarkResult *QCBlindWatermarkExtractWithGains(CGImageRef image,
                                                                           const QCBlindWatermarkOptions *opts,
                                                                           BOOL tryGains,
                                                                           NSError **error);

/// 双线性重采样 RGBA8 像素（与 Python _image.resize_rgba_bilinear 逐像素一致）。
/// 供盲水印缩放恢复候选使用；src/dst 均为调用方管理的 w*h*4 缓冲。
FOUNDATION_EXPORT void QCBlindRecoveryResizeRGBA(const uint8_t *src,
                                                 size_t srcWidth,
                                                 size_t srcHeight,
                                                 uint8_t *dst,
                                                 size_t dstWidth,
                                                 size_t dstHeight);

/// 盲水印条带嵌入的分片并行开关（默认 YES）。
/// 置 NO 可强制串行回退，用于排查并行相关问题；并行与串行输出必须逐字节一致。
FOUNDATION_EXPORT BOOL QCBlindEmbedParallelEnabledInternal;

/// 内部扩展：按指定密码生成盲水印比特置乱排列。
/// @param passwordWatermark 水印比特置乱密码。
/// @param outPerm 输出数组，长度至少为 bitCount，满足 shuffledBits[i] = originalBits[outPerm[i]]。
/// @param bitCount 帧比特数。
FOUNDATION_EXPORT void QCBlindWatermarkBuildPermutationInternal(uint32_t passwordWatermark,
                                                                int *outPerm,
                                                                int bitCount);

/// 内部扩展：按指定虚拟分块序号映射提取整图逐块软投票值，用于无原图裁剪恢复。
///
/// 图像自身按 8×8 像素分块，第 (bi, bj) 块使用虚拟分块序号
/// `blockIndexBase + bi * blockIndexStride + bj` 计算逐块系数置换，
/// 从而把裁剪后错位的分块映射回原图的分块序号。纯色填充块与无效块写入 NAN。
///
/// @param image 输入图像。
/// @param opts 盲水印选项（与嵌入端保持一致的 d1/d2/lumaOnly/adaptiveStrength/passwordImage）。
/// @param blockIndexStride 虚拟分块序号的行步长（通常为原图分块列数）。
/// @param blockIndexBase 虚拟分块序号基址（通常为原图起始块列偏移 + 起始块行偏移 × 原图分块列数）。
/// @param outBlockCols 输出图像自身分块列数，可为 NULL。
/// @param outBlockRows 输出图像自身分块行数，可为 NULL。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 成功返回 malloc 分配、按行优先排列的逐块投票值数组（长度 blockRows × blockCols，调用方 free）；失败返回 NULL。
FOUNDATION_EXPORT double * _Nullable QCBlindWatermarkExtractGridValuesInternal(CGImageRef image,
                                                                              const QCBlindWatermarkOptions *opts,
                                                                              int blockIndexStride,
                                                                              int blockIndexBase,
                                                                              int * _Nullable outBlockCols,
                                                                              int * _Nullable outBlockRows,
                                                                              NSError * _Nullable * _Nullable error);


/// 内部扩展：逐块网格提取上下文（预计算整图分块 DCT 系数，供候选分块序号快速试算）。
typedef struct QCBlindWatermarkGridContext *QCBlindWatermarkGridContextRef;

/// 创建逐块网格提取上下文。
/// @param image 输入图像。
/// @param opts 盲水印选项（仅支持 lumaOnly = YES 的亮度通道模式）。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 成功返回上下文句柄（调用方调用 QCBlindWatermarkGridContextFree 释放）；失败返回 NULL。
FOUNDATION_EXPORT QCBlindWatermarkGridContextRef _Nullable QCBlindWatermarkGridContextCreate(CGImageRef image,
                                                                                             const QCBlindWatermarkOptions *opts,
                                                                                             NSError * _Nullable * _Nullable error);

/// 获取上下文对应的图像分块列数。
/// @param context 网格提取上下文。
/// @return 返回分块列数。
FOUNDATION_EXPORT int QCBlindWatermarkGridContextBlockCols(QCBlindWatermarkGridContextRef context);

/// 获取上下文对应的图像分块行数。
/// @param context 网格提取上下文。
/// @return 返回分块行数。
FOUNDATION_EXPORT int QCBlindWatermarkGridContextBlockRows(QCBlindWatermarkGridContextRef context);

/// 判断指定图像分块是否有效（非纯色填充）。
/// @param context 网格提取上下文。
/// @param bi 图像内分块行号。
/// @param bj 图像内分块列号。
/// @return 有效返回 YES；越界、上下文为空或纯色填充返回 NO。
FOUNDATION_EXPORT BOOL QCBlindWatermarkGridContextBlockIsValid(QCBlindWatermarkGridContextRef context,
                                                               int bi,
                                                               int bj);

/// 按指定虚拟分块序号计算单个分块的软投票值。
/// @param context 网格提取上下文。
/// @param bi 图像内分块行号。
/// @param bj 图像内分块列号。
/// @param virtualBlockIndex 原图分块序号（用于系数置换）。
/// @return 返回 0..1 软投票值；纯色填充或参数非法返回 NAN。
FOUNDATION_EXPORT double QCBlindWatermarkGridContextEvaluateBlock(QCBlindWatermarkGridContextRef context,
                                                                  int bi,
                                                                  int bj,
                                                                  int virtualBlockIndex);

/// 对整幅图按 8 像素行对齐的横带 [firstBlockRow, lastBlockRow) 累计 256/512 固定帧投票；
/// 块索引仍按整幅图计算，只读取横带覆盖的条带，供几何搜索打分使用。
/// @param image 输入图像，不能为 NULL。
/// @param opts 已校验的提取选项。
/// @param firstBlockRow 起始块行（含），按整幅图计。
/// @param lastBlockRow 结束块行（不含），超出图像块行数时自动截断。
/// @param outSums256 接收长度 256 的投票总和数组。
/// @param outCounts256 接收长度 256 的投票计数数组。
/// @param outSums512 接收长度 512 的投票总和数组（可传 NULL）。
/// @param outCounts512 接收长度 512 的投票计数数组（可传 NULL）。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 成功返回 YES；尺寸非法、内存分配失败或读取像素失败返回 NO。
FOUNDATION_EXPORT BOOL QCBlindAccumulateVotesInBlockRows(CGImageRef image,
                                                         const QCBlindWatermarkOptions *opts,
                                                         size_t firstBlockRow,
                                                         size_t lastBlockRow,
                                                         double *outSums256,
                                                         uint32_t *outCounts256,
                                                         double * _Nullable outSums512,
                                                         uint32_t * _Nullable outCounts512,
                                                         NSError * _Nullable * _Nullable error);

/// 释放逐块网格提取上下文。
/// @param context 上下文句柄，可为 NULL。
FOUNDATION_EXPORT void QCBlindWatermarkGridContextFree(QCBlindWatermarkGridContextRef _Nullable context);

NS_ASSUME_NONNULL_END

#endif /* QCBlindWatermarkInternal_h */
