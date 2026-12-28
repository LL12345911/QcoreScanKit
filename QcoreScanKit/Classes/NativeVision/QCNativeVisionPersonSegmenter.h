//
//  QCNativeVisionPersonSegmenter.h
//  QcoreScanKit
//
//  基于 Vision `VNGeneratePersonSegmentationRequest` 的人像前景分割。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>

NS_ASSUME_NONNULL_BEGIN

/// 人像分割质量档位（对应 Vision 的三档质量）。
typedef NS_ENUM(NSInteger, QCNativeVisionSegmentationQuality) {
    /// 最快，适合实时预览。
    QCNativeVisionSegmentationQualityFast = 0,
    /// 均衡。
    QCNativeVisionSegmentationQualityBalanced = 1,
    /// 最准确，适合静态图。
    QCNativeVisionSegmentationQualityAccurate = 2
};

/// 人像分割遮罩结果。
@interface QCNativeVisionSegmentationMask : NSObject

/// 遮罩像素缓冲，像素格式为 OneComponent8（0 背景，255 前景）。
/// 返回值由 mask 对象持有，调用方无需释放；若需跨线程使用请先 CFRetain。
@property (nonatomic, readonly) CVPixelBufferRef pixelBuffer CF_RETURNS_NOT_RETAINED;

/// 遮罩宽度（像素）。
@property (nonatomic, assign, readonly) NSUInteger width;

/// 遮罩高度（像素）。
@property (nonatomic, assign, readonly) NSUInteger height;

/// 前景像素占比，范围 [0, 1]。
@property (nonatomic, assign, readonly) float foregroundRatio;

/// 将遮罩转换为 8 位灰度 CGImage，调用方负责 CGImageRelease。
- (nullable CGImageRef)createMaskCGImage CF_RETURNS_RETAINED;

@end

/// 原生人像分割器。
@interface QCNativeVisionPersonSegmenter : NSObject

/// 生成人像前景遮罩。
/// @param image 待分割图片。
/// @param quality 质量档位。
/// @param error 失败时返回错误。
/// @return 遮罩结果；失败返回 nil。
- (nullable QCNativeVisionSegmentationMask *)generateMaskForCGImage:(CGImageRef)image
                                                             quality:(QCNativeVisionSegmentationQuality)quality
                                                               error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END