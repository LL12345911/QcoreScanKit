//
//  QCNativeVisionObjectDetector.m
//  QcoreScanKit
//

#import "QCNativeVisionObjectDetector.h"
#import <Vision/Vision.h>
#import "QCNativeVisionInternal.h"

@interface QCNativeVisionDetectedObject ()
@property (nonatomic, assign, readwrite) CGRect boundingBox;
@property (nonatomic, assign, readwrite) float confidence;
@property (nonatomic, copy, readwrite) NSArray<QCNativeVisionImageLabel *> *labels;
@end

@implementation QCNativeVisionDetectedObject
@end

@implementation QCNativeVisionObjectDetector

- (nullable NSArray<QCNativeVisionDetectedObject *> *)detectObjectsInCGImage:(CGImageRef)image
                                                               maximumObjects:(NSInteger)maximumObjects
                                                          minimumConfidence:(float)minimumConfidence
                                                                      error:(NSError **)error {
    if (!QCNativeVisionValidateImage(image, error)) {
        return nil;
    }

    VNGenerateObjectnessBasedSaliencyImageRequest *saliencyRequest = [[VNGenerateObjectnessBasedSaliencyImageRequest alloc] init];
    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    NSError *visionError = nil;
    if (![handler performRequests:@[saliencyRequest] error:&visionError]) {
        if (error != NULL) {
            *error = QCNativeVisionErrorFromVision(visionError, @"显著性对象检测请求失败");
        }
        return nil;
    }

    NSInteger limit = maximumObjects > 0 ? MIN(maximumObjects, 20) : 5;
    CGFloat width = (CGFloat)CGImageGetWidth(image);
    CGFloat height = (CGFloat)CGImageGetHeight(image);
    NSArray<VNSaliencyImageObservation *> *observations = saliencyRequest.results ?: @[];
    NSMutableArray<QCNativeVisionDetectedObject *> *results = [NSMutableArray array];

    QCNativeVisionImageClassifier *classifier = [[QCNativeVisionImageClassifier alloc] init];
    for (VNSaliencyImageObservation *observation in observations) {
        NSArray<VNRectangleObservation *> *salientObjects = observation.salientObjects ?: @[];
        for (VNRectangleObservation *rectangle in salientObjects) {
            if ((NSInteger)results.count >= limit) {
                break;
            }
            CGRect pixelRect = QCNativeVisionPixelRectFromNormalized(rectangle.boundingBox, width, height);
            CGRect integralRect = CGRectIntegral(CGRectIntersection(pixelRect, CGRectMake(0, 0, width, height)));
            if (integralRect.size.width < 1 || integralRect.size.height < 1) {
                continue;
            }

            QCNativeVisionDetectedObject *object = [[QCNativeVisionDetectedObject alloc] init];
            object.boundingBox = integralRect;
            object.confidence = rectangle.confidence > 0 ? rectangle.confidence : observation.confidence;

            CGImageRef crop = CGImageCreateWithImageInRect(image, integralRect);
            if (crop != NULL) {
                object.labels = [self topLabelsForCGImage:crop classifier:classifier
                                         minimumConfidence:minimumConfidence] ?: @[];
                CGImageRelease(crop);
            } else {
                object.labels = @[];
            }
            [results addObject:object];
        }
        if ((NSInteger)results.count >= limit) {
            break;
        }
    }

    // 显著性未找到对象时，退化为整图分类结果，保证至少能给出场景/物体标签。
    if (results.count == 0) {
        NSArray<QCNativeVisionImageLabel *> *labels = [self topLabelsForCGImage:image
                                                                   classifier:classifier
                                                             minimumConfidence:minimumConfidence] ?: @[];
        if (labels.count > 0) {
            QCNativeVisionDetectedObject *object = [[QCNativeVisionDetectedObject alloc] init];
            object.boundingBox = CGRectMake(0, 0, width, height);
            object.confidence = labels.firstObject.confidence;
            object.labels = labels;
            [results addObject:object];
        }
    }
    return [results copy];
}

- (nullable NSArray<QCNativeVisionImageLabel *> *)topLabelsForCGImage:(CGImageRef)image
                                                           classifier:(QCNativeVisionImageClassifier *)classifier
                                                    minimumConfidence:(float)minimumConfidence {
    NSError *classifyError = nil;
    NSArray<QCNativeVisionImageLabel *> *labels = [classifier classifyCGImage:image
                                                               maximumResults:3
                                                            minimumConfidence:minimumConfidence
                                                                        error:&classifyError];
    return labels;
}

@end