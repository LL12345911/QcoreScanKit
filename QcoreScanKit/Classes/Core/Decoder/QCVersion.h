//
//  QCVersion.h
//  QCore
//
//  QR 版本信息（Golay(18,6)）、对齐图案中心、功能区掩码与码字提取。
//

#import "QCDecoderInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// 版本号对应的模块边长（17 + 4*version）；版本非法返回 0。
FOUNDATION_EXPORT int QCDimensionForVersion(int version);

/// 版本 1..40 的对齐图案中心坐标数组（只读静态内存）；无对齐图案返回 NULL。
/// @param outCount 接收坐标数（可为 NULL）。
FOUNDATION_EXPORT const int *_Nullable QCAlignmentPatternCenters(int version, int *_Nullable outCount);

/// 版本号对应的 18 位 Golay 版本码（版本 7..40；其他返回 0）。
FOUNDATION_EXPORT uint32_t QCVersionGolayCode(int version);

/// 解码两份 18 位 Golay(18,6) 版本信息（版本 7..40），汉明距离 <= 3 时有效。
FOUNDATION_EXPORT BOOL QCDecodeVersionInformation(uint32_t bits1, uint32_t bits2, int *_Nullable outVersion);

/// 数据掩码判定（mask 0..7，r 行 c 列）。
FOUNDATION_EXPORT BOOL QCApplyDataMask(int mask, int r, int c);

/// 获取（懒构建并缓存）指定版本的布局；非法版本返回 NULL。
FOUNDATION_EXPORT const QCVersionLayout *_Nullable QCGetVersionLayout(int version);

/// 构建 dim x dim 功能区掩码（true 表示非数据模块）；写入 outMask（长度 dim*dim，行优先）。
FOUNDATION_EXPORT void QCBuildFunctionPatternMask(int version, bool *_Nonnull outMask, int *_Nullable outDim);

/// 按标准之字形顺序遍历矩阵提取原始码字（跳过功能区）。
/// @param outCodewords  码字输出，容量 totalCodewords
/// @param outCwConf     每个码字的最小模块置信度，可为 NULL
/// @param outBitPos     每个码字 8 个模块的 {row, col} 坐标（MSB 在前），可为 NULL
/// @return 提取到的码字数；参数非法返回 -1。
FOUNDATION_EXPORT int QCExtractRawCodewords(const bool *_Nonnull bits, const uint8_t *_Nullable conf, int version,
                                            uint8_t *_Nonnull outCodewords, uint8_t *_Nullable outCwConf,
                                            int (*_Nullable outBitPos)[2], int *_Nullable outBitCount);

NS_ASSUME_NONNULL_END
