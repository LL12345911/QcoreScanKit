//
//  QCScannerROICache.h
//  QcoreScanKit
//
//  扫描页跨帧 ROI 状态管理：维护不可读候选跟踪、运动预测与多帧最佳清晰度补丁缓存，
//  负责 ROI 裁剪解码与最佳补丁回查。所有方法应在扫描页串行视频输出队列调用，内部无锁且不接触界面。
//

#import <Foundation/Foundation.h>
#import "QCQR.h"

NS_ASSUME_NONNULL_BEGIN

/// 跨帧 ROI 缓存管理器。
@interface QCScannerROICache : NSObject

/// 当前保留的候选区域数量（最多 3 个）。
- (NSUInteger)trackCount;

/// 当前保留的最佳补丁数量（最多 3 个）。
- (NSUInteger)patchCount;

/// 帧序号递增，用于补丁过期淘汰；每个视频帧调用一次。
- (void)advanceFrame;

/// 清空候选区域并复位连续无候选计数。
- (void)clearTracks;

/// 清空最佳清晰度补丁缓存。
- (void)clearPatches;

/// 清空候选区域、补丁缓存与计数（识别成功或重新开始扫描时调用）。
- (void)clearAll;

/// 使用当前帧检测结果更新跨帧 ROI 跟踪；连续 3 帧无新候选时自动清空。
- (void)updateTracksWithResults:(NSArray<QCQRResult *> * _Nullable)results gray:(QCGrayImage * _Nullable)gray;

/// 使用当前帧候选区域更新最佳清晰度补丁缓存；reuseEnabled 为 NO 时不保留补丁。
- (void)updatePatchesWithGray:(QCGrayImage * _Nullable)gray reuseEnabled:(BOOL)reuseEnabled;

/// 尝试用缓存 ROI 解码当前帧（含最佳补丁回查），受 ROI 阶段预算约束。
- (nullable QCQRResult *)decodeCachedROIsForGray:(QCGrayImage *)gray
                                      baseOptions:(QCQROptions)baseOptions
                                       frameStart:(CFAbsoluteTime)frameStart
                                   totalBudgetMs:(double)totalBudgetMs;

@end

NS_ASSUME_NONNULL_END
