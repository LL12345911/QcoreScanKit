//
//  QCNativeVisionObjectDetector.h
//  QcoreScanKit
//
//  基于 Vision 显著性对象检测（VNGenerateObjectnessBasedSaliencyImageRequest）与
//  图像分类（VNClassifyImageRequest）组合的通用对象检测/分类封装。
//
//  说明：Apple 原生 Vision 没有与 Google ML Kit Object Detection 完全等价的
//  通用目标检测内置模型。本封装用“显著性候选框 + 裁剪区域分类”近似实现，
//  能给出显著对象的位置与类别标签；若需要特定类别的精确定位，可扩展 Core ML 模型。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "QCNativeVisionImageClassifier.h"

NS_ASSUME_NONNULL_BEGIN

/// 单个检测到的对象。
@interface QCNativeVisionDetectedObject : NSObject

/// 对象边界框，像素坐标、左上角原点、y 轴向下。
@property (nonatomic, assign, readonly) CGRect boundingBox;

/// 对象显著性/检测置信度，范围 [0, 1]。
@property (nonatomic, assign, readonly) float confidence;

/// 该对象区域的分类标签，按置信度从高到低排序，最多 3 个。
@property (nonatomic, copy, readonly) NSArray<QCNativeVisionImageLabel *> *labels;

@end

/// 原生对象检测器。
@interface QCNativeVisionObjectDetector : NSObject

/// 检测图片中的显著对象并输出分类标签。
/// @param image 待检测图片。
/// @param maximumObjects 最多返回多少个对象；<= 0 默认 5 个（上限 20）。
/// @param minimumConfidence 标签置信度过滤阈值，范围 [0, 1]。
/// @param error 失败时返回错误。
/// @return 对象数组；没有显著对象且整图分类也无结果时返回空数组，失败返回 nil。
- (nullable NSArray<QCNativeVisionDetectedObject *> *)detectObjectsInCGImage:(CGImageRef)image
                                                               maximumObjects:(NSInteger)maximumObjects
                                                          minimumConfidence:(float)minimumConfidence
                                                                      error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END