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

NS_ASSUME_NONNULL_END

#endif /* QCBlindWatermarkInternal_h */
