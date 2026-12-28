//
//  QCNativeVisionImageClassifier.h
//  QcoreScanKit
//
//  基于 Vision `VNClassifyImageRequest` 的图像标签识别（约 1300 类常见物体/场景/属性）。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// 图像分类标签。
@interface QCNativeVisionImageLabel : NSObject

/// 标签标识（英文 identifier，例如 @"dog"、"outdoor"）。
@property (nonatomic, copy, readonly) NSString *identifier;

/// 置信度，范围 [0, 1]。
@property (nonatomic, assign, readonly) float confidence;

@end

/// 原生图像分类器。
@interface QCNativeVisionImageClassifier : NSObject

/// 对整张图片分类。
/// @param image 待分类图片。
/// @param maximumResults 最多返回多少个标签；<= 0 默认返回 10 个。
/// @param minimumConfidence 最低置信度过滤阈值，范围 [0, 1]；建议 0.1 ~ 0.3。
/// @param error 失败时返回错误。
/// @return 按置信度从高到低排序的标签数组；失败返回 nil。
- (nullable NSArray<QCNativeVisionImageLabel *> *)classifyCGImage:(CGImageRef)image
                                                   maximumResults:(NSInteger)maximumResults
                                                minimumConfidence:(float)minimumConfidence
                                                            error:(NSError **)error;

/// 对图片中的指定矩形区域分类（矩形使用归一化坐标，左下角原点，与 Vision 一致）。
/// @param image 原图。
/// @param normalizedRect 感兴趣区域；传 CGRectNull 或空矩形时分类整张图片。
/// @param maximumResults 最多返回多少个标签；<= 0 默认 10 个。
/// @param minimumConfidence 最低置信度阈值。
/// @param error 失败时返回错误。
- (nullable NSArray<QCNativeVisionImageLabel *> *)classifyCGImage:(CGImageRef)image
                                                 inNormalizedRect:(CGRect)normalizedRect
                                                   maximumResults:(NSInteger)maximumResults
                                                minimumConfidence:(float)minimumConfidence
                                                            error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END