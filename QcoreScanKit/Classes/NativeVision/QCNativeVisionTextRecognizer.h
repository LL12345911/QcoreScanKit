//
//  QCNativeVisionTextRecognizer.h
//  QcoreScanKit
//
//  基于 Vision `VNRecognizeTextRequest` 的文字识别（支持中文、英文等多语言）。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// 文字识别速度/精度档位。
typedef NS_ENUM(NSInteger, QCNativeVisionTextRecognitionLevel) {
    /// 快速识别，适合实时预览；部分语言（如中文）仅支持 Accurate。
    QCNativeVisionTextRecognitionLevelFast = 0,
    /// 精确识别，支持中英文等更多语言。
    QCNativeVisionTextRecognitionLevelAccurate = 1
};

/// 单行文字识别结果。
@interface QCNativeVisionTextLine : NSObject

/// 识别出的文字内容。
@property (nonatomic, copy, readonly) NSString *text;

/// 识别置信度，范围 [0, 1]。
@property (nonatomic, assign, readonly) float confidence;

/// 文字行边界框，像素坐标、左上角原点、y 轴向下。
@property (nonatomic, assign, readonly) CGRect boundingBox;

@end

/// 整张图片的文字识别结果。
@interface QCNativeVisionTextResult : NSObject

/// 按行拼接的完整文字（行之间使用换行符连接）。
@property (nonatomic, copy, readonly) NSString *fullText;

/// 文字行数组，按 Vision 返回顺序。
@property (nonatomic, copy, readonly) NSArray<QCNativeVisionTextLine *> *lines;

@end

/// 原生文字识别器。
@interface QCNativeVisionTextRecognizer : NSObject

/// 使用指定配置识别图片中的文字。
/// @param image 待识别图片。
/// @param level 识别档位。
/// @param languages 期望语言代码（例如 @[@"zh-Hans", @"en-US"]）；传 nil 或空数组时默认中英文。
///                  不受当前设备支持的语言会被自动过滤。
/// @param usesLanguageCorrection 是否开启语言校正。
/// @param error 失败时返回错误。
/// @return 文字识别结果；图片中没有文字时 fullText 为空串、lines 为空数组；失败返回 nil。
- (nullable QCNativeVisionTextResult *)recognizeTextInCGImage:(CGImageRef)image
                                             recognitionLevel:(QCNativeVisionTextRecognitionLevel)level
                                                    languages:(nullable NSArray<NSString *> *)languages
                                       usesLanguageCorrection:(BOOL)usesLanguageCorrection
                                                        error:(NSError **)error;

/// 便捷方法：使用精确档位、语言校正识别中英文文字。
- (nullable QCNativeVisionTextResult *)recognizeChineseAndEnglishTextInCGImage:(CGImageRef)image
                                                                          error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END