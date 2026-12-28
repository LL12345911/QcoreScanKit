//
//  QCNativeVisionTextRecognizer.m
//  QcoreScanKit
//

#import "QCNativeVisionTextRecognizer.h"
#import <Vision/Vision.h>
#import "QCNativeVisionInternal.h"

@interface QCNativeVisionTextLine ()
@property (nonatomic, copy, readwrite) NSString *text;
@property (nonatomic, assign, readwrite) float confidence;
@property (nonatomic, assign, readwrite) CGRect boundingBox;
@end

@implementation QCNativeVisionTextLine
@end

@interface QCNativeVisionTextResult ()
@property (nonatomic, copy, readwrite) NSString *fullText;
@property (nonatomic, copy, readwrite) NSArray<QCNativeVisionTextLine *> *lines;
@end

@implementation QCNativeVisionTextResult
@end

@implementation QCNativeVisionTextRecognizer

- (nullable QCNativeVisionTextResult *)recognizeChineseAndEnglishTextInCGImage:(CGImageRef)image
                                                                            error:(NSError **)error {
    return [self recognizeTextInCGImage:image
                       recognitionLevel:QCNativeVisionTextRecognitionLevelAccurate
                              languages:@[@"zh-Hans", @"en-US"]
                 usesLanguageCorrection:YES
                                  error:error];
}

- (nullable QCNativeVisionTextResult *)recognizeTextInCGImage:(CGImageRef)image
                                             recognitionLevel:(QCNativeVisionTextRecognitionLevel)level
                                                    languages:(nullable NSArray<NSString *> *)languages
                                       usesLanguageCorrection:(BOOL)usesLanguageCorrection
                                                        error:(NSError **)error {
    if (!QCNativeVisionValidateImage(image, error)) {
        return nil;
    }

    VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] init];
    request.recognitionLevel = (level == QCNativeVisionTextRecognitionLevelFast)
        ? VNRequestTextRecognitionLevelFast
        : VNRequestTextRecognitionLevelAccurate;
    request.usesLanguageCorrection = usesLanguageCorrection;
    request.minimumTextHeight = 0.0f;

    NSError *languageError = nil;
    NSArray<NSString *> *supportedLanguages = [request supportedRecognitionLanguagesAndReturnError:&languageError];
    NSArray<NSString *> *requestedLanguages = (languages.count > 0) ? languages : @[@"zh-Hans", @"en-US"];
    NSMutableArray<NSString *> *effectiveLanguages = [NSMutableArray array];
    if (supportedLanguages.count > 0) {
        for (NSString *language in requestedLanguages) {
            if ([supportedLanguages containsObject:language]) {
                [effectiveLanguages addObject:language];
            }
        }
        // 语言代码可能使用下划线或区域变体，做一次前缀兼容匹配。
        if (effectiveLanguages.count == 0) {
            for (NSString *language in requestedLanguages) {
                NSString *prefix = [[language componentsSeparatedByString:@"-"] firstObject];
                for (NSString *supported in supportedLanguages) {
                    if ([supported hasPrefix:prefix]) {
                        [effectiveLanguages addObject:supported];
                        break;
                    }
                }
            }
        }
    }
    if (effectiveLanguages.count > 0) {
        request.recognitionLanguages = [effectiveLanguages copy];
    } else if (languages.count > 0 && supportedLanguages.count == 0) {
        request.recognitionLanguages = languages;
    }

    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    NSError *visionError = nil;
    if (![handler performRequests:@[request] error:&visionError]) {
        if (error != NULL) {
            *error = QCNativeVisionErrorFromVision(visionError, @"文字识别请求失败");
        }
        return nil;
    }

    CGFloat width = (CGFloat)CGImageGetWidth(image);
    CGFloat height = (CGFloat)CGImageGetHeight(image);
    NSArray<VNRecognizedTextObservation *> *observations = request.results ?: @[];
    NSMutableArray<QCNativeVisionTextLine *> *lines = [NSMutableArray arrayWithCapacity:observations.count];
    NSMutableArray<NSString *> *textParts = [NSMutableArray arrayWithCapacity:observations.count];

    for (VNRecognizedTextObservation *observation in observations) {
        VNRecognizedText *candidate = [observation topCandidates:1].firstObject;
        if (candidate == nil || candidate.string.length == 0) {
            continue;
        }
        QCNativeVisionTextLine *line = [[QCNativeVisionTextLine alloc] init];
        line.text = candidate.string;
        line.confidence = candidate.confidence;
        line.boundingBox = QCNativeVisionPixelRectFromNormalized(observation.boundingBox, width, height);
        [lines addObject:line];
        [textParts addObject:candidate.string];
    }

    QCNativeVisionTextResult *result = [[QCNativeVisionTextResult alloc] init];
    result.lines = [lines copy];
    result.fullText = [textParts componentsJoinedByString:@"\n"];
    return result;
}

@end