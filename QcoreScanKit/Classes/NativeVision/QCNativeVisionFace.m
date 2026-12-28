//
//  QCNativeVisionFace.m
//  QcoreScanKit
//

#import "QCNativeVisionFace.h"
#import <Vision/Vision.h>
#import <CoreImage/CoreImage.h>
#import "QCNativeVisionInternal.h"

@interface QCNativeVisionFaceLandmark ()
@property (nonatomic, copy, readwrite) NSString *regionName;
@property (nonatomic, copy, readwrite) NSArray<NSValue *> *points;
@end

@implementation QCNativeVisionFaceLandmark
@end

@interface QCNativeVisionFaceResult ()
@property (nonatomic, assign, readwrite) CGRect boundingBox;
@property (nonatomic, assign, readwrite) float confidence;
@property (nonatomic, strong, readwrite, nullable) NSNumber *roll;
@property (nonatomic, strong, readwrite, nullable) NSNumber *yaw;
@property (nonatomic, strong, readwrite, nullable) NSNumber *pitch;
@property (nonatomic, assign, readwrite) BOOL hasExpressionData;
@property (nonatomic, assign, readwrite) BOOL hasSmile;
@property (nonatomic, assign, readwrite) BOOL leftEyeClosed;
@property (nonatomic, assign, readwrite) BOOL rightEyeClosed;
@property (nonatomic, copy, readwrite) NSArray<QCNativeVisionFaceLandmark *> *landmarks;
@end

@implementation QCNativeVisionFaceResult
@end

@implementation QCNativeVisionFaceDetector

- (nullable NSArray<QCNativeVisionFaceResult *> *)detectInCGImage:(CGImageRef)image
                                                   detectLandmarks:(BOOL)detectLandmarks
                                                 detectExpressions:(BOOL)detectExpressions
                                                             error:(NSError **)error {
    if (!QCNativeVisionValidateImage(image, error)) {
        return nil;
    }

    VNImageBasedRequest *request = nil;
    if (detectLandmarks) {
        VNDetectFaceLandmarksRequest *landmarksRequest = [[VNDetectFaceLandmarksRequest alloc] init];
        if ([VNDetectFaceLandmarksRequest revision:landmarksRequest.revision
                               supportsConstellation:VNRequestFaceLandmarksConstellation76Points]) {
            landmarksRequest.constellation = VNRequestFaceLandmarksConstellation76Points;
        }
        request = landmarksRequest;
    } else {
        request = [[VNDetectFaceRectanglesRequest alloc] init];
    }

    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    NSError *visionError = nil;
    if (![handler performRequests:@[request] error:&visionError]) {
        if (error != NULL) {
            *error = QCNativeVisionErrorFromVision(visionError, @"人脸检测请求失败");
        }
        return nil;
    }

    CGFloat width = (CGFloat)CGImageGetWidth(image);
    CGFloat height = (CGFloat)CGImageGetHeight(image);
    CGSize imageSize = CGSizeMake(width, height);

    NSArray<CIFaceFeature *> *ciFaces = nil;
    if (detectExpressions) {
        ciFaces = [self expressionFacesInImage:image];
    }

    NSArray<VNFaceObservation *> *observations = (NSArray<VNFaceObservation *> *)request.results ?: @[];
    NSMutableArray<QCNativeVisionFaceResult *> *results = [NSMutableArray arrayWithCapacity:observations.count];

    for (VNFaceObservation *observation in observations) {
        QCNativeVisionFaceResult *item = [[QCNativeVisionFaceResult alloc] init];
        item.boundingBox = QCNativeVisionPixelRectFromNormalized(observation.boundingBox, width, height);
        item.confidence = observation.confidence;
        item.roll = observation.roll;
        item.yaw = observation.yaw;
        item.pitch = observation.pitch;

        if (detectExpressions) {
            CIFaceFeature *matched = [self matchCIFaceForObservation:observation
                                                             ciFaces:ciFaces
                                                             imageSize:imageSize];
            if (matched != nil) {
                item.hasExpressionData = YES;
                item.hasSmile = matched.hasSmile;
                item.leftEyeClosed = matched.leftEyeClosed;
                item.rightEyeClosed = matched.rightEyeClosed;
            }
        }

        if (detectLandmarks && observation.landmarks != nil) {
            item.landmarks = [self landmarksFromFaceLandmarks:observation.landmarks imageSize:imageSize];
        } else {
            item.landmarks = @[];
        }
        [results addObject:item];
    }
    return [results copy];
}

#pragma mark - CoreImage 表情

- (nullable NSArray<CIFaceFeature *> *)expressionFacesInImage:(CGImageRef)image {
    CIDetector *detector = [CIDetector detectorOfType:CIDetectorTypeFace
                                               context:nil
                                               options:@{
                                                   CIDetectorAccuracy : CIDetectorAccuracyHigh,
                                                   CIDetectorSmile : @YES,
                                                   CIDetectorEyeBlink : @YES
                                               }];
    if (detector == nil) {
        return nil;
    }
    CIImage *ciImage = [CIImage imageWithCGImage:image];
    NSArray<CIFeature *> *features = [detector featuresInImage:ciImage] ?: @[];
    NSMutableArray<CIFaceFeature *> *faces = [NSMutableArray arrayWithCapacity:features.count];
    for (CIFeature *feature in features) {
        if ([feature isKindOfClass:[CIFaceFeature class]]) {
            [faces addObject:(CIFaceFeature *)feature];
        }
    }
    return [faces copy];
}

- (nullable CIFaceFeature *)matchCIFaceForObservation:(VNFaceObservation *)observation
                                              ciFaces:(nullable NSArray<CIFaceFeature *> *)ciFaces
                                            imageSize:(CGSize)imageSize {
    if (ciFaces.count == 0 || imageSize.width <= 0 || imageSize.height <= 0) {
        return nil;
    }
    CGPoint visionCenter = CGPointMake(CGRectGetMidX(observation.boundingBox),
                                       CGRectGetMidY(observation.boundingBox));

    CIFaceFeature *bestFace = nil;
    CGFloat bestDistance = CGFLOAT_MAX;
    for (CIFaceFeature *face in ciFaces) {
        CGRect bounds = face.bounds;
        CGPoint ciCenter = CGPointMake((CGRectGetMidX(bounds)) / imageSize.width,
                                       (CGRectGetMidY(bounds)) / imageSize.height);
        CGFloat dx = ciCenter.x - visionCenter.x;
        CGFloat dy = ciCenter.y - visionCenter.y;
        CGFloat distance = sqrt(dx * dx + dy * dy);
        if (distance < bestDistance) {
            bestDistance = distance;
            bestFace = face;
        }
    }
    // 中心距离超过画面归一化尺寸的 20% 视为未匹配，避免把表情数据错配到其他人脸。
    return (bestDistance <= 0.20) ? bestFace : nil;
}

#pragma mark - 关键点

- (NSArray<QCNativeVisionFaceLandmark *> *)landmarksFromFaceLandmarks:(VNFaceLandmarks2D *)faceLandmarks
                                                            imageSize:(CGSize)imageSize {
    if (faceLandmarks == nil) {
        return @[];
    }
    NSMutableArray<QCNativeVisionFaceLandmark *> *regions = [NSMutableArray array];

    void (^appendRegion)(VNFaceLandmarkRegion2D * _Nullable, NSString *) =
    ^(VNFaceLandmarkRegion2D *region, NSString *name) {
        if (region == nil || region.pointCount == 0) {
            return;
        }
        NSUInteger count = region.pointCount;
        NSMutableArray<NSValue *> *points = [NSMutableArray arrayWithCapacity:count];
        const CGPoint *imagePoints = [region pointsInImageOfSize:imageSize];
        if (imagePoints != NULL) {
            for (NSUInteger index = 0; index < count; index++) {
                CGPoint point = imagePoints[index];
                // Vision 使用左下角原点，统一转为左上角原点的像素坐标。
                CGPoint pixelPoint = CGPointMake(point.x, imageSize.height - point.y);
                [points addObject:QCNativeVisionPointValue(pixelPoint)];
            }
        } else {
            points = [NSMutableArray arrayWithArray:QCNativeVisionPixelPointsFromNormalized(region.normalizedPoints,
                                                                                             count,
                                                                                             imageSize.width,
                                                                                             imageSize.height)];
        }
        QCNativeVisionFaceLandmark *landmark = [[QCNativeVisionFaceLandmark alloc] init];
        landmark.regionName = name;
        landmark.points = [points copy];
        [regions addObject:landmark];
    };

    appendRegion(faceLandmarks.faceContour, @"faceContour");
    appendRegion(faceLandmarks.leftEye, @"leftEye");
    appendRegion(faceLandmarks.rightEye, @"rightEye");
    appendRegion(faceLandmarks.leftEyebrow, @"leftEyebrow");
    appendRegion(faceLandmarks.rightEyebrow, @"rightEyebrow");
    appendRegion(faceLandmarks.noseCrest, @"noseCrest");
    appendRegion(faceLandmarks.medianLine, @"medianLine");
    appendRegion(faceLandmarks.outerLips, @"outerLips");
    appendRegion(faceLandmarks.innerLips, @"innerLips");
    appendRegion(faceLandmarks.leftPupil, @"leftPupil");
    appendRegion(faceLandmarks.rightPupil, @"rightPupil");
    return [regions copy];
}

@end