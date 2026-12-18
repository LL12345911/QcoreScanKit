//
//  QCVersion.h
//  QCore
//
//  QR 版本信息（Golay(18,6)）、对齐图案中心、功能区掩码与码字提取。
//

#import "QCDecoderInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// 版本号对应的模块边长（17 + 4*version）；版本非法返回 0。
/// @param version 二维码版本号（1..40）。
/// @return 返回计算结果。
FOUNDATION_EXPORT int QCDimensionForVersion(int version);

/// 版本 1..40 的对齐图案中心坐标数组（只读静态内存）；无对齐图案返回 NULL。
/// @param version 二维码版本号（1..40）。
/// @param outCount 接收坐标数（可为 NULL）。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT const int *_Nullable QCAlignmentPatternCenters(int version, int *_Nullable outCount);

/// 版本号对应的 18 位 Golay 版本码（版本 7..40；其他返回 0）。
/// @param version 二维码版本号（1..40）。
/// @return 返回计算结果。
FOUNDATION_EXPORT uint32_t QCVersionGolayCode(int version);

/// 解码两份 18 位 Golay(18,6) 版本信息（版本 7..40），汉明距离 <= 3 时有效。
/// @param bits1 参数 bits1，用于控制当前方法的处理逻辑。
/// @param bits2 参数 bits2，用于控制当前方法的处理逻辑。
/// @param outVersion 输出参数 outVersion，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCDecodeVersionInformation(uint32_t bits1, uint32_t bits2, int *_Nullable outVersion);

/// 数据掩码判定（mask 0..7，r 行 c 列）。
/// @param mask 掩码编号。
/// @param r 半径或行索引。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCApplyDataMask(int mask, int r, int c);

/// 获取（懒构建并缓存）指定版本的布局；非法版本返回 NULL。
/// @param version 二维码版本号（1..40）。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT const QCVersionLayout *_Nullable QCGetVersionLayout(int version);

/// 构建 dim x dim 功能区掩码（true 表示非数据模块）；写入 outMask（长度 dim*dim，行优先）。
/// @param version 二维码版本号（1..40）。
/// @param outMask 输出参数 outMask，用于接收处理结果。
/// @param outDim 输出参数 outDim，用于接收处理结果。
FOUNDATION_EXPORT void QCBuildFunctionPatternMask(int version, bool *_Nonnull outMask, int *_Nullable outDim);

/// 按标准之字形顺序遍历矩阵提取原始码字（跳过功能区）。
/// @param bits 输入比特流或位数据。
/// @param conf 参数 conf，用于控制当前方法的处理逻辑。
/// @param version 二维码版本号（1..40）。
/// @param outCodewords 码字输出，容量 totalCodewords
/// @param outCwConf 每个码字的最小模块置信度，可为 NULL
/// @param outBitPos 每个码字对应的模块坐标输出数组；可为 NULL。
/// @param outBitCount 输出参数 outBitCount，用于接收处理结果。
/// @return 提取到的码字数；参数非法返回 -1。
FOUNDATION_EXPORT int QCExtractRawCodewords(const bool *_Nonnull bits, const uint8_t *_Nullable conf, int version,
                                            uint8_t *_Nonnull outCodewords, uint8_t *_Nullable outCwConf,
                                            int (*_Nullable outBitPos)[2], int *_Nullable outBitCount);

NS_ASSUME_NONNULL_END
