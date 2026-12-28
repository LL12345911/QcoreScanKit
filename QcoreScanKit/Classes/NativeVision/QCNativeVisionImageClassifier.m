//
//  QCNativeVisionImageClassifier.m
//  QcoreScanKit
//

#import "QCNativeVisionImageClassifier.h"
#import <Vision/Vision.h>
#import "QCNativeVisionInternal.h"

@interface QCNativeVisionImageLabel ()
@property (nonatomic, copy, readwrite) NSString *identifier;
@property (nonatomic, assign, readwrite) float confidence;
@end

@implementation QCNativeVisionImageLabel
@end

@implementation QCNativeVisionImageClassifier

- (nullable NSArray<QCNativeVisionImageLabel *> *)classifyCGImage:(CGImageRef)image
                                                   maximumResults:(NSInteger)maximumResults
                                                minimumConfidence:(float)minimumConfidence
                                                            error:(NSError **)error {
    return [self classifyCGImage:image
                inNormalizedRect:CGRectNull
                  maximumResults:maximumResults
               minimumConfidence:minimumConfidence
                           error:error];
}

- (nullable NSArray<QCNativeVisionImageLabel *> *)classifyCGImage:(CGImageRef)image
                                                 inNormalizedRect:(CGRect)normalizedRect
                                                   maximumResults:(NSInteger)maximumResults
                                                minimumConfidence:(float)minimumConfidence
                                                            error:(NSError **)error {
    if (!QCNativeVisionValidateImage(image, error)) {
        return nil;
    }

    VNClassifyImageRequest *request = [[VNClassifyImageRequest alloc] init];
    if (!CGRectIsNull(normalizedRect) && normalizedRect.size.width > 0 && normalizedRect.size.height > 0) {
        request.regionOfInterest = normalizedRect;
    }

    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    NSError *visionError = nil;
    if (![handler performRequests:@[request] error:&visionError]) {
        if (error != NULL) {
            *error = QCNativeVisionErrorFromVision(visionError, @"图像分类请求失败");
        }
        return nil;
    }

    NSInteger limit = maximumResults > 0 ? maximumResults : 10;
    NSArray<VNClassificationObservation *> *observations = request.results ?: @[];
    NSMutableArray<QCNativeVisionImageLabel *> *results = [NSMutableArray array];
    for (VNClassificationObservation *observation in observations) {
        if (observation.confidence < minimumConfidence) {
            continue;
        }
        QCNativeVisionImageLabel *label = [[QCNativeVisionImageLabel alloc] init];
        label.identifier = observation.identifier;
        label.confidence = observation.confidence;
        [results addObject:label];
        if ((NSInteger)results.count >= limit) {
            break;
        }
    }
    return [results copy];
}

@end