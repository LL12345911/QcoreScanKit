//
//  QCNativeVisionPose.h
//  QcoreScanKit
//
//  基于 Vision `VNDetectHumanBodyPoseRequest` 的人体姿势（17 个关键点）检测。
//  Apple Vision 只提供一套人体姿势模型，没有 ML Kit 的 fast / accurate 双模型区分。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// 人体关键点。
@interface QCNativeVisionPoseJoint : NSObject

/// 关键点名称（Vision 常量值，例如 @"left_shoulder"、"right_ankle"、"nose"）。
@property (nonatomic, copy, readonly) NSString *name;

/// 归一化坐标（左下角原点），与 Vision 一致。
@property (nonatomic, assign, readonly) CGPoint normalizedPoint;

/// 像素坐标（左上角原点，y 轴向下）。
@property (nonatomic, assign, readonly) CGPoint pixelPoint;

/// 关键点置信度，范围 [0, 1]。
@property (nonatomic, assign, readonly) float confidence;

@end

/// 单个人体姿势检测结果。
@interface QCNativeVisionPoseResult : NSObject

/// 全部关键点数组，按关键点名称字典序排序。
@property (nonatomic, copy, readonly) NSArray<QCNativeVisionPoseJoint *> *joints;

/// 所有有效关键点的外接矩形，像素坐标、左上角原点；无有效点时为空矩形。
@property (nonatomic, assign, readonly) CGRect boundingBox;

/// 该人体姿势的置信度（有效关键点置信度均值），范围 [0, 1]。
@property (nonatomic, assign, readonly) float confidence;

@end

/// 原生人体姿势检测器。
@interface QCNativeVisionPoseDetector : NSObject

/// 检测图片中的人体姿势。
/// @param image 待检测图片。
/// @param minimumJointConfidence 关键点最低置信度过滤阈值，范围 [0, 1]；传 0 使用默认 0.3。
/// @param error 失败时返回错误。
/// @return 每个人体对应一个结果；未检测到人体返回空数组，失败返回 nil。
- (nullable NSArray<QCNativeVisionPoseResult *> *)detectPosesInCGImage:(CGImageRef)image
                                                  minimumJointConfidence:(float)minimumJointConfidence
                                                                  error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END