//
//  QCScannerROICache.m
//  QcoreScanKit
//
//  扫描页跨帧 ROI 跟踪与多帧最佳清晰度补丁缓存的实现。
//

#import "QCScannerROICache.h"
#import "QCScannerFrameUtils.h"
#import "QCImageProc.h"
#import <math.h>

NS_ASSUME_NONNULL_BEGIN

/// 跨帧 ROI 跟踪条目：保存归一化区域、帧间速度、置信度与连续命中/丢失次数。
@interface QCScannerROITrack : NSObject
/// 归一化坐标下的预测区域（x/y/w/h 均在 0..1）。
@property (nonatomic, assign) CGRect rect;
/// 归一化坐标下每帧中心位移速度（EMA 平滑）。
@property (nonatomic, assign) CGPoint velocity;
/// 跟踪置信度，范围 0..1；命中递增、丢失衰减。
@property (nonatomic, assign) double confidence;
/// 连续命中次数。
@property (nonatomic, assign) NSUInteger hitCount;
/// 连续丢失次数；达到上限后淘汰该跟踪条目。
@property (nonatomic, assign) NSUInteger missCount;
@end

@implementation QCScannerROITrack
@end

/// 多帧最佳 ROI 补丁：保存最近若干帧中清晰度最高的兴趣区域灰度块，限制尺寸与数量以控制内存。
@interface QCScannerBestROIPatch : NSObject
/// 补丁在原始帧中的归一化坐标（含运动外扩边距）。
@property (nonatomic, assign) CGRect normalizedRect;
/// 清晰度评分（梯度能量，越大越清晰）。
@property (nonatomic, assign) double sharpness;
/// 最近一次命中的帧序号。
@property (nonatomic, assign) NSUInteger lastFrameSerial;
/// 裁剪后的灰度补丁（长边不超过 384 像素）。
@property (nonatomic, strong, nullable) QCGrayImage *image;
@end

@implementation QCScannerBestROIPatch
@end

@interface QCScannerROICache ()
/// 跨帧 ROI 跟踪条目（最多 3 个）。
@property (nonatomic, strong) NSMutableArray<QCScannerROITrack *> *tracks;
/// 多帧最佳清晰度 ROI 补丁（最多 3 个）。
@property (nonatomic, strong) NSMutableArray<QCScannerBestROIPatch *> *patches;
/// 连续无新候选帧计数，达到 3 帧清空候选区域。
@property (nonatomic, assign) NSUInteger missFrameCount;
/// 视频帧序号，用于补丁过期淘汰。
@property (nonatomic, assign) NSUInteger frameSerial;

/// 回查同区域历史最佳补丁解码；失败或预算不足返回 nil。
- (nullable QCQRResult *)decodeBestCachedPatchForNormRect:(CGRect)norm
                                               targetGray:(QCGrayImage *)targetGray
                                               roiOptions:(QCQROptions)roiOptions
                                                 deadline:(CFAbsoluteTime)deadline;
@end

@implementation QCScannerROICache

/// 初始化缓存容器。
- (instancetype)init {
    self = [super init];
    if (self) {
        _tracks = [NSMutableArray array];
        _patches = [NSMutableArray array];
        _missFrameCount = 0;
        _frameSerial = 0;
    }
    return self;
}

/// 当前保留的候选区域数量。
- (NSUInteger)trackCount {
    return self.tracks.count;
}

/// 当前保留的最佳补丁数量。
- (NSUInteger)patchCount {
    return self.patches.count;
}

/// 递增帧序号，用于补丁过期淘汰。
- (void)advanceFrame {
    self.frameSerial += 1;
}

/// 清空候选区域并复位连续无候选计数。
- (void)clearTracks {
    [self.tracks removeAllObjects];
    self.missFrameCount = 0;
}

/// 清空最佳清晰度补丁缓存。
- (void)clearPatches {
    [self.patches removeAllObjects];
}

/// 清空全部 ROI 跟踪与补丁状态。
- (void)clearAll {
    [self clearTracks];
    [self clearPatches];
}

/// 尝试用上一帧缓存的候选 ROI 解码当前帧：裁剪候选区域并提升到至少 Balanced 档，受帧预算限制。
/// @param gray 当前帧灰度图像。
/// @param baseOptions 当前帧基础选项（含总时间预算）。
/// @param frameStart 当前帧开始处理的绝对时间（CFAbsoluteTime）。
/// @param totalBudgetMs 当前帧总时间预算（毫秒）。
/// @return 解码成功且坐标已映射回原图的结果；否则返回 nil。
- (nullable QCQRResult *)decodeCachedROIsForGray:(QCGrayImage *)gray
                           baseOptions:(QCQROptions)baseOptions
                            frameStart:(CFAbsoluteTime)frameStart
                        totalBudgetMs:(double)totalBudgetMs {
    if (gray.width <= 0 || gray.height <= 0 || self.tracks.count == 0) {
        return nil;
    }
    double elapsedMs = (CFAbsoluteTimeGetCurrent() - frameStart) * 1000.0;
    double remainingMs = totalBudgetMs - elapsedMs;
    if (remainingMs <= 4.0) {
        return nil;
    }
    // ROI 尝试最多使用帧预算的 35%（且不超过 80ms），为当前帧全图识别保留足够时间。
    double roiBudgetMs = fmin(remainingMs * 0.35, 80.0);
    if (roiBudgetMs < 4.0) {
        return nil;
    }
    CFAbsoluteTime roiDeadline = CFAbsoluteTimeGetCurrent() + roiBudgetMs / 1000.0;
    QCQROptions roiOptions = baseOptions;
    roiOptions.multi = NO;
    roiOptions.maxResults = 1;
    roiOptions.returnUnreadableDetections = NO;
    if (roiOptions.effort == QCDetectorEffortFast) {
        roiOptions.effort = QCDetectorEffortBalanced;
    }
    // 按置信度从高到低尝试；高置信/连续命中候选优先占用有限的 ROI 时间预算。
    NSArray<QCScannerROITrack *> *tracks = [self.tracks sortedArrayUsingComparator:^NSComparisonResult(QCScannerROITrack *a, QCScannerROITrack *b) {
        if (a.confidence > b.confidence) { return NSOrderedAscending; }
        if (a.confidence < b.confidence) { return NSOrderedDescending; }
        if (a.hitCount > b.hitCount) { return NSOrderedAscending; }
        if (a.hitCount < b.hitCount) { return NSOrderedDescending; }
        return NSOrderedSame;
    }];
    int patchAttempts = 0;
    for (QCScannerROITrack *track in tracks) {
        double leftMs = (roiDeadline - CFAbsoluteTimeGetCurrent()) * 1000.0;
        if (leftMs <= 2.0) {
            break;
        }
        // 根据运动速度追加安全边距，覆盖帧间位移与倾斜变化；限制在 3%~12% 避免引入过多背景。
        double speed = hypot(track.velocity.x, track.velocity.y);
        CGFloat margin = (CGFloat)fmin(0.12, fmax(0.03, speed * 1.5));
        if (track.missCount > 0) {
            margin = (CGFloat)fmin(0.16, margin + 0.03 * (double)track.missCount);
        }
        CGRect norm = QCScannerExpandNormalizedRect(track.rect, margin);
        if (CGRectIsEmpty(norm)) {
            continue;
        }
        int x0 = (int)floor(norm.origin.x * (double)gray.width);
        int y0 = (int)floor(norm.origin.y * (double)gray.height);
        int x1 = (int)ceil((norm.origin.x + norm.size.width) * (double)gray.width);
        int y1 = (int)ceil((norm.origin.y + norm.size.height) * (double)gray.height);
        if (x0 < 0) { x0 = 0; }
        if (y0 < 0) { y0 = 0; }
        if (x1 > gray.width) { x1 = gray.width; }
        if (y1 > gray.height) { y1 = gray.height; }
        if (x1 - x0 < 12 || y1 - y0 < 12) {
            continue;
        }
        QCGrayImage *crop = [gray cropX0:x0 y0:y0 x1:x1 y1:y1];
        if (crop == nil || crop.width <= 0 || crop.height <= 0) {
            continue;
        }
        roiOptions.timeBudgetMs = leftMs;
        NSError *error = nil;
        QCQRResult *result = QCQRDecodeGray(crop, &roiOptions, &error);
        if (result != nil && result.decoded) {
            return QCScannerResultByOffset(result, x0, y0);
        }
        // 当前帧 ROI 可能因运动模糊/抖动退化：复用最近几帧清晰度最高的同区域补丁再试一次。
        if (patchAttempts < 2) {
            patchAttempts++;
            QCQRResult *cachedResult = [self decodeBestCachedPatchForNormRect:norm
                                                                   targetGray:gray
                                                                   roiOptions:roiOptions
                                                                     deadline:roiDeadline];
            if (cachedResult != nil && cachedResult.decoded) {
                return cachedResult;
            }
        }
    }
    return nil;
}

/// 使用当前帧未解码候选更新跨帧 ROI 缓存；连续 3 帧无新候选时清空缓存，避免陈旧区域影响实时性。
/// @param results 当前帧检测结果数组。
/// @param gray 当前帧灰度图像。
- (void)updateTracksWithResults:(NSArray<QCQRResult *> * _Nullable)results gray:(QCGrayImage * _Nullable)gray {
    NSArray<NSValue *> *candidates = QCScannerNormalizedROIsFromResults(results, gray);
    NSMutableArray<QCScannerROITrack *> *unmatched = [self.tracks mutableCopy];
    NSMutableArray<QCScannerROITrack *> *updated = [NSMutableArray array];

    // 1. 将当前帧候选与已有跟踪按 IoU 关联：命中则 EMA 平滑位置/尺寸并更新速度与置信度。
    for (NSValue *value in candidates) {
        CGRect cand = value.CGRectValue;
        QCScannerROITrack *best = nil;
        double bestIoU = 0.0;
        for (QCScannerROITrack *track in unmatched) {
            double iou = QCScannerRectIoU(cand, track.rect);
            if (iou > bestIoU) {
                bestIoU = iou;
                best = track;
            }
        }
        if (best != nil && bestIoU >= 0.12) {
            CGRect old = best.rect;
            CGFloat oldCx = CGRectGetMidX(old), oldCy = CGRectGetMidY(old);
            CGFloat newCx = CGRectGetMidX(cand), newCy = CGRectGetMidY(cand);
            // 位置与尺寸 EMA 平滑，抑制单帧抖动；速度按中心位移做 EMA 平滑并限幅。
            CGFloat alpha = 0.45;
            CGFloat cx = oldCx + (newCx - oldCx) * alpha;
            CGFloat cy = oldCy + (newCy - oldCy) * alpha;
            CGFloat w = old.size.width + (cand.size.width - old.size.width) * alpha;
            CGFloat h = old.size.height + (cand.size.height - old.size.height) * alpha;
            best.rect = QCScannerClampNormalizedRect(CGRectMake(cx - w * 0.5, cy - h * 0.5, w, h));
            CGFloat vx = best.velocity.x * 0.55 + (newCx - oldCx) * 0.45;
            CGFloat vy = best.velocity.y * 0.55 + (newCy - oldCy) * 0.45;
            vx = MAX((CGFloat)-0.08, MIN((CGFloat)0.08, vx));
            vy = MAX((CGFloat)-0.08, MIN((CGFloat)0.08, vy));
            best.velocity = CGPointMake(vx, vy);
            best.confidence = MIN(1.0, best.confidence + 0.18 + 0.10 * bestIoU);
            best.hitCount += 1;
            best.missCount = 0;
            [updated addObject:best];
            [unmatched removeObjectIdenticalTo:best];
        } else {
            QCScannerROITrack *track = [[QCScannerROITrack alloc] init];
            track.rect = cand;
            track.velocity = CGPointZero;
            track.confidence = 0.45;
            track.hitCount = 1;
            track.missCount = 0;
            [updated addObject:track];
        }
    }

    // 2. 未命中的条目按速度做一帧运动外推并衰减置信度；连续丢失超过 2 帧后淘汰。
    for (QCScannerROITrack *track in unmatched) {
        track.missCount += 1;
        CGFloat vx = MAX((CGFloat)-0.06, MIN((CGFloat)0.06, track.velocity.x));
        CGFloat vy = MAX((CGFloat)-0.06, MIN((CGFloat)0.06, track.velocity.y));
        CGRect predicted = track.rect;
        predicted.origin.x += vx;
        predicted.origin.y += vy;
        track.rect = QCScannerClampNormalizedRect(predicted);
        track.velocity = CGPointMake(vx, vy);
        track.confidence *= 0.82;
        if (track.missCount <= 2 && track.confidence >= 0.15 && !CGRectIsEmpty(track.rect)) {
            [updated addObject:track];
        }
    }

    // 3. 保留置信度最高的最多 3 个候选区域，避免 ROI 尝试发散。
    [updated sortUsingComparator:^NSComparisonResult(QCScannerROITrack *a, QCScannerROITrack *b) {
        if (a.confidence > b.confidence) { return NSOrderedAscending; }
        if (a.confidence < b.confidence) { return NSOrderedDescending; }
        if (a.hitCount > b.hitCount) { return NSOrderedAscending; }
        if (a.hitCount < b.hitCount) { return NSOrderedDescending; }
        return NSOrderedSame;
    }];
    while (updated.count > 3) {
        [updated removeLastObject];
    }
    self.tracks = updated;
    if (candidates.count > 0) {
        self.missFrameCount = 0;
    } else if (self.tracks.count > 0) {
        self.missFrameCount += 1;
        if (self.missFrameCount >= 3) {
            [self.tracks removeAllObjects];
            self.missFrameCount = 0;
        }
    } else {
        self.missFrameCount = 0;
    }
}

/// 更新多帧最佳 ROI 补丁缓存：对当前帧每个候选区域裁剪并计算清晰度，只保留更清晰的版本。
/// 缓存上限 3 个、单个补丁长边不超过 384 像素、超过 6 帧未命中即淘汰，保证内存与耗时可控。
/// @param gray 当前帧灰度图像。
- (void)updatePatchesWithGray:(QCGrayImage * _Nullable)gray reuseEnabled:(BOOL)reuseEnabled {
    if (!reuseEnabled || !gray || gray.width <= 0 || gray.height <= 0) {
        return;
    }
    if (self.tracks.count == 0) {
        [self.patches removeAllObjects];
        return;
    }
    // 淘汰超过 6 帧未命中的历史补丁。
    NSMutableArray<QCScannerBestROIPatch *> *alive = [NSMutableArray array];
    for (QCScannerBestROIPatch *patch in self.patches) {
        if (self.frameSerial - patch.lastFrameSerial <= 6) {
            [alive addObject:patch];
        }
    }
    [self.patches setArray:alive];

    for (QCScannerROITrack *track in self.tracks) {
        double speed = hypot(track.velocity.x, track.velocity.y);
        CGFloat margin = (CGFloat)fmin(0.12, fmax(0.03, speed * 1.5));
        CGRect norm = QCScannerExpandNormalizedRect(track.rect, margin);
        if (CGRectIsEmpty(norm)) {
            continue;
        }
        int x0 = (int)floor(norm.origin.x * (double)gray.width);
        int y0 = (int)floor(norm.origin.y * (double)gray.height);
        int x1 = (int)ceil((norm.origin.x + norm.size.width) * (double)gray.width);
        int y1 = (int)ceil((norm.origin.y + norm.size.height) * (double)gray.height);
        x0 = MAX(0, x0);
        y0 = MAX(0, y0);
        x1 = MIN(gray.width, x1);
        y1 = MIN(gray.height, y1);
        if (x1 - x0 < 12 || y1 - y0 < 12) {
            continue;
        }
        QCGrayImage *crop = [gray cropX0:x0 y0:y0 x1:x1 y1:y1];
        if (!crop || crop.width <= 0 || crop.height <= 0) {
            continue;
        }
        int maxSide = MAX(crop.width, crop.height);
        if (maxSide > 384) {
            double scale = 384.0 / (double)maxSide;
            QCGrayImage *small = QCDownscaleArea(crop, scale);
            if (small && small.width > 0 && small.height > 0) {
                crop = small;
            }
        }
        double sharpness = QCScannerPatchSharpness(crop);
        if (sharpness <= 0.0) {
            continue;
        }
        QCScannerBestROIPatch *best = nil;
        for (QCScannerBestROIPatch *patch in self.patches) {
            if (QCScannerRectIoU(norm, patch.normalizedRect) >= 0.25) {
                best = patch;
                break;
            }
        }
        if (best != nil) {
            best.lastFrameSerial = self.frameSerial;
            if (sharpness > best.sharpness * 1.02) {
                // 仅在清晰度明显提升时替换，抑制噪声帧覆盖最佳帧。
                best.normalizedRect = norm;
                best.sharpness = sharpness;
                best.image = crop;
            }
        } else {
            QCScannerBestROIPatch *patch = [[QCScannerBestROIPatch alloc] init];
            patch.normalizedRect = norm;
            patch.sharpness = sharpness;
            patch.lastFrameSerial = self.frameSerial;
            patch.image = crop;
            [self.patches addObject:patch];
        }
    }
    // 最多保留清晰度最高的 3 个补丁。
    [self.patches sortUsingComparator:^NSComparisonResult(QCScannerBestROIPatch *a, QCScannerBestROIPatch *b) {
        if (a.sharpness > b.sharpness) { return NSOrderedAscending; }
        if (a.sharpness < b.sharpness) { return NSOrderedDescending; }
        return NSOrderedSame;
    }];
    while (self.patches.count > 3) {
        [self.patches removeLastObject];
    }
}

/// 尝试用最近若干帧缓存的最佳清晰度 ROI 补丁解码；仅在当前帧 ROI 解码失败后占用少量剩余预算。
/// @param norm 当前 ROI（已含运动外扩）的归一化矩形。
/// @param targetGray 当前帧灰度图，用于坐标映射。
/// @param roiOptions 已提升至 Balanced 的 ROI 选项。
/// @param deadline 当前 ROI 阶段截止时间。
/// @return 解码成功且坐标映射回当前帧的结果；否则 nil。
- (nullable QCQRResult *)decodeBestCachedPatchForNormRect:(CGRect)norm
                                               targetGray:(QCGrayImage *)targetGray
                                               roiOptions:(QCQROptions)roiOptions
                                                 deadline:(CFAbsoluteTime)deadline {
    if (self.patches.count == 0) {
        return nil;
    }
    QCScannerBestROIPatch *best = nil;
    double bestIoU = 0.0;
    for (QCScannerBestROIPatch *patch in self.patches) {
        if (!patch.image || patch.image.width <= 0 || patch.image.height <= 0) {
            continue;
        }
        double iou = QCScannerRectIoU(norm, patch.normalizedRect);
        if (iou > bestIoU) {
            bestIoU = iou;
            best = patch;
        }
    }
    if (best == nil || bestIoU < 0.25) {
        return nil;
    }
    double leftMs = (deadline - CFAbsoluteTimeGetCurrent()) * 1000.0;
    if (leftMs <= 6.0) {
        return nil;
    }
    QCQROptions patchOptions = roiOptions;
    patchOptions.returnUnreadableDetections = NO;
    patchOptions.timeBudgetMs = MIN(leftMs, 30.0);
    NSError *error = nil;
    QCQRResult *result = QCQRDecodeGray(best.image, &patchOptions, &error);
    if (result != nil && result.decoded) {
        // 补丁图像按 best.normalizedRect 裁剪（可能经过等比缩放），必须用该矩形映射回当前帧；
        // 使用当前 ROI 的 norm 会在两者位置不完全重合（IoU 0.25~1.0）时产生坐标偏移。
        return QCScannerResultMappedFromPatch(result, best.image.width, best.image.height, best.normalizedRect, targetGray);
    }
    return nil;
}

@end

NS_ASSUME_NONNULL_END
