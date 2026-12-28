//
//  QCNativeVisionPose.m
//  QcoreScanKit
//

#import "QCNativeVisionPose.h"
#import <Vision/Vision.h>
#import <math.h>
#import "QCNativeVisionInternal.h"

@interface QCNativeVisionPoseJoint ()
@property (nonatomic, copy, readwrite) NSString *name;
@property (nonatomic, assign, readwrite) CGPoint normalizedPoint;
@property (nonatomic, assign, readwrite) CGPoint pixelPoint;
@property (nonatomic, assign, readwrite) float confidence;
@end

@implementation QCNativeVisionPoseJoint
@end

@interface QCNativeVisionPoseResult ()
@property (nonatomic, copy, readwrite) NSArray<QCNativeVisionPoseJoint *> *joints;
@property (nonatomic, assign, readwrite) CGRect boundingBox;
@property (nonatomic, assign, readwrite) float confidence;
@end

@implementation QCNativeVisionPoseResult
@end

@implementation QCNativeVisionPoseDetector

- (nullable NSArray<QCNativeVisionPoseResult *> *)detectPosesInCGImage:(CGImageRef)image
                                                  minimumJointConfidence:(float)minimumJointConfidence
                                                                  error:(NSError **)error {
    if (!QCNativeVisionValidateImage(image, error)) {
        return nil;
    }

    VNDetectHumanBodyPoseRequest *request = [[VNDetectHumanBodyPoseRequest alloc] init];
    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    NSError *visionError = nil;
    if (![handler performRequests:@[request] error:&visionError]) {
        if (error != NULL) {
            *error = QCNativeVisionErrorFromVision(visionError, @"人体姿势检测请求失败");
        }
        return nil;
    }

    CGFloat width = (CGFloat)CGImageGetWidth(image);
    CGFloat height = (CGFloat)CGImageGetHeight(image);
    float threshold = (minimumJointConfidence > 0.0f) ? minimumJointConfidence : 0.3f;
    NSArray<VNHumanBodyPoseObservation *> *observations = request.results ?: @[];
    NSMutableArray<QCNativeVisionPoseResult *> *results = [NSMutableArray arrayWithCapacity:observations.count];

    for (VNHumanBodyPoseObservation *observation in observations) {
        NSError *pointsError = nil;
        NSDictionary<VNHumanBodyPoseObservationJointName, VNRecognizedPoint *> *points =
        [observation recognizedPointsForJointsGroupName:VNHumanBodyPoseObservationJointsGroupNameAll
                                                  error:&pointsError];
        if (points == nil) {
            continue;
        }

        NSMutableArray<QCNativeVisionPoseJoint *> *joints = [NSMutableArray array];
        CGFloat minX = CGFLOAT_MAX, minY = CGFLOAT_MAX, maxX = -CGFLOAT_MAX, maxY = -CGFLOAT_MAX;
        double confidenceSum = 0.0;

        NSArray<VNHumanBodyPoseObservationJointName> *keys = [points.allKeys sortedArrayUsingSelector:@selector(compare:)];
        for (VNHumanBodyPoseObservationJointName key in keys) {
            VNRecognizedPoint *point = points[key];
            if (point == nil || point.confidence < threshold) {
                continue;
            }
            CGPoint normalized = point.location;
            CGPoint pixel = QCNativeVisionPixelPointFromNormalized(normalized, width, height);
            QCNativeVisionPoseJoint *joint = [[QCNativeVisionPoseJoint alloc] init];
            joint.name = key;
            joint.normalizedPoint = normalized;
            joint.pixelPoint = pixel;
            joint.confidence = point.confidence;
            [joints addObject:joint];

            minX = MIN(minX, pixel.x);
            minY = MIN(minY, pixel.y);
            maxX = MAX(maxX, pixel.x);
            maxY = MAX(maxY, pixel.y);
            confidenceSum += point.confidence;
        }

        if (joints.count == 0) {
            continue;
        }
        QCNativeVisionPoseResult *result = [[QCNativeVisionPoseResult alloc] init];
        result.joints = [joints copy];
        result.boundingBox = CGRectMake(minX, minY, maxX - minX, maxY - minY);
        result.confidence = (float)(confidenceSum / (double)joints.count);
        [results addObject:result];
    }
    return [results copy];
}

@end