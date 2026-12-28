//
//  QCNativeVisionFace.h
//  QcoreScanKit
//
//  基于 Vision 人脸关键点/人脸矩形请求与 CoreImage 表情分类的人脸检测封装。
//  完全不依赖第三方 SDK。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// 单个面部关键点区域。
@interface QCNativeVisionFaceLandmark : NSObject

/// 区域名称：faceContour / leftEye / rightEye / leftEyebrow / rightEyebrow /
/// noseCrest / medianLine / outerLips / innerLips / leftPupil / rightPupil。
@property (nonatomic, copy, readonly) NSString *regionName;

/// 区域内的关键点数组，元素为 NSValue 包装的 CGPoint；像素坐标、左上角原点、y 轴向下。
@property (nonatomic, copy, readonly) NSArray<NSValue *> *points;

@end

/// 单张人脸检测结果。
@interface QCNativeVisionFaceResult : NSObject

/// 人脸边界框，像素坐标、左上角原点、y 轴向下。
@property (nonatomic, assign, readonly) CGRect boundingBox;

/// 人脸检测置信度，范围 [0, 1]（Vision 未提供时为 1.0）。
@property (nonatomic, assign, readonly) float confidence;

/// 头部横滚角（弧度），nil 表示未计算。
@property (nonatomic, strong, readonly, nullable) NSNumber *roll;

/// 头部偏航角（弧度），nil 表示未计算。
@property (nonatomic, strong, readonly, nullable) NSNumber *yaw;

/// 头部俯仰角（弧度），nil 表示未计算。
@property (nonatomic, strong, readonly, nullable) NSNumber *pitch;

/// 是否检测到面部表情数据（CoreImage 成功匹配到该人脸时为 YES）。
@property (nonatomic, assign, readonly) BOOL hasExpressionData;

/// 是否微笑；hasExpressionData 为 NO 时无意义。
@property (nonatomic, assign, readonly) BOOL hasSmile;

/// 左眼是否闭合；hasExpressionData 为 NO 时无意义。
@property (nonatomic, assign, readonly) BOOL leftEyeClosed;

/// 右眼是否闭合；hasExpressionData 为 NO 时无意义。
@property (nonatomic, assign, readonly) BOOL rightEyeClosed;

/// 关键点区域数组，仅在 detectLandmarks 为 YES 时非空。
@property (nonatomic, copy, readonly) NSArray<QCNativeVisionFaceLandmark *> *landmarks;

@end

/// 原生人脸检测器。
@interface QCNativeVisionFaceDetector : NSObject

/// 检测图片中的人脸。
/// @param image 待检测图片。
/// @param detectLandmarks 是否同时输出面部关键点（76 点体系，区域可按需遍历）。
/// @param detectExpressions 是否使用 CoreImage 检测微笑与闭眼；会额外增加一次检测耗时。
/// @param error 失败时返回错误。
/// @return 人脸结果数组；未检测到人脸返回空数组，失败返回 nil。
- (nullable NSArray<QCNativeVisionFaceResult *> *)detectInCGImage:(CGImageRef)image
                                                   detectLandmarks:(BOOL)detectLandmarks
                                                 detectExpressions:(BOOL)detectExpressions
                                                             error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END