//
//  QCNativeVisionInternal.h
//  QcoreScanKit
//
//  NativeVision 子模块内部工具声明，不对外暴露。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "QCNativeVisionCommon.h"

NS_ASSUME_NONNULL_BEGIN

/// 构造 QCNativeVisionErrorDomain 错误。
FOUNDATION_EXPORT NSError *QCNativeVisionError(QCNativeVisionErrorCode code, NSString *message);

/// 将 Vision 错误包装为模块错误；visionError 为空时使用 fallback 描述。
FOUNDATION_EXPORT NSError *QCNativeVisionErrorFromVision(NSError * _Nullable visionError, NSString *fallback);

/// 校验 CGImage 是否可处理，不可处理时填充错误并返回 NO。
FOUNDATION_EXPORT BOOL QCNativeVisionValidateImage(CGImageRef _Nullable image, NSError * _Nullable * _Nullable error);

/// 将 Vision 归一化坐标（左下原点）转换为像素坐标（左上原点，y 向下）。
FOUNDATION_EXPORT CGRect QCNativeVisionPixelRectFromNormalized(CGRect normalized, CGFloat width, CGFloat height);

/// 将单个 Vision 归一化点（左下原点）转换为像素点（左上原点）。
FOUNDATION_EXPORT CGPoint QCNativeVisionPixelPointFromNormalized(CGPoint normalized, CGFloat width, CGFloat height);

/// 将 CGPoint 包装为 NSValue，避免依赖 UIKit 的 valueWithCGPoint 分类。
FOUNDATION_EXPORT NSValue *QCNativeVisionPointValue(CGPoint point);

/// 批量将 Vision 归一化点数组转换为像素点数组，返回 NSValue 包装的 CGPoint。
FOUNDATION_EXPORT NSArray<NSValue *> *QCNativeVisionPixelPointsFromNormalized(const CGPoint * _Nullable points,
                                                                               NSUInteger count,
                                                                               CGFloat width,
                                                                               CGFloat height);

NS_ASSUME_NONNULL_END