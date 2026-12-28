//
//  QCNativeVisionFaceMeshTracker.m
//  QcoreScanKit
//

#import "QCNativeVisionFaceMeshTracker.h"
#import <UIKit/UIKit.h>
#import "QCNativeVisionInternal.h"

@interface QCNativeVisionFaceMeshResult ()
@property (nonatomic, assign, readwrite) NSUInteger vertexCount;
@property (nonatomic, copy, readwrite) NSArray<NSValue *> *projectedPoints;
@property (nonatomic, copy, readwrite) NSDictionary<NSString *, NSNumber *> *blendShapes;
@property (nonatomic, assign, readwrite) simd_float4x4 transform;
@property (nonatomic, assign, readwrite) BOOL isTracked;
@end

@implementation QCNativeVisionFaceMeshResult
@end

@interface QCNativeVisionFaceMeshTracker () <ARSessionDelegate>
@property (nonatomic, strong, nullable) ARSession *session;
@property (nonatomic, assign, readwrite, getter=isRunning) BOOL running;
@end

@implementation QCNativeVisionFaceMeshTracker

- (instancetype)init {
    self = [super init];
    if (self) {
        _viewportSize = CGSizeMake(375.0, 812.0);
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

+ (BOOL)isFaceMeshSupported {
    return [ARFaceTrackingConfiguration isSupported];
}

#pragma mark - 会话控制

- (BOOL)startWithError:(NSError **)error {
    if (![QCNativeVisionFaceMeshTracker isFaceMeshSupported]) {
        if (error != NULL) {
            *error = QCNativeVisionError(QCNativeVisionErrorUnsupported,
                                         @"当前设备不支持 ARKit 人脸追踪（需要 TrueDepth 相机真机）");
        }
        return NO;
    }
    if (self.session != nil) {
        return YES;
    }

    ARFaceTrackingConfiguration *configuration = [[ARFaceTrackingConfiguration alloc] init];
    configuration.lightEstimationEnabled = NO;
    if (@available(iOS 13.0, *)) {
        configuration.maximumNumberOfTrackedFaces = 1;
    }

    ARSession *session = [[ARSession alloc] init];
    session.delegate = self;
    self.session = session;
    self.running = YES;
    [session runWithConfiguration:configuration];
    return YES;
}

- (void)stop {
    if (self.session == nil) {
        self.running = NO;
        return;
    }
    self.session.delegate = nil;
    [self.session pause];
    self.session = nil;
    self.running = NO;
}

#pragma mark - ARSessionDelegate

- (void)session:(ARSession *)session didUpdateFrame:(ARFrame *)frame {
    ARFaceAnchor *faceAnchor = nil;
    for (ARAnchor *anchor in frame.anchors) {
        if ([anchor isKindOfClass:[ARFaceAnchor class]]) {
            faceAnchor = (ARFaceAnchor *)anchor;
            break;
        }
    }
    if (faceAnchor == nil) {
        if ([self.delegate respondsToSelector:@selector(faceMeshTrackerDidLoseFaceTracking:)]) {
            [self.delegate faceMeshTrackerDidLoseFaceTracking:self];
        }
        return;
    }

    QCNativeVisionFaceMeshResult *result = [self meshResultFromFaceAnchor:faceAnchor camera:frame.camera];
    if ([self.delegate respondsToSelector:@selector(faceMeshTracker:didUpdateFaceMesh:)]) {
        [self.delegate faceMeshTracker:self didUpdateFaceMesh:result];
    }
}

- (void)session:(ARSession *)session didFailWithError:(NSError *)error {
    self.running = NO;
    if ([self.delegate respondsToSelector:@selector(faceMeshTracker:didFailWithError:)]) {
        NSError *moduleError = QCNativeVisionErrorFromVision(error, @"ARKit 人脸追踪会话失败");
        [self.delegate faceMeshTracker:self didFailWithError:moduleError];
    }
}

#pragma mark - 网格转换

- (QCNativeVisionFaceMeshResult *)meshResultFromFaceAnchor:(ARFaceAnchor *)faceAnchor camera:(ARCamera *)camera {
    ARFaceGeometry *geometry = faceAnchor.geometry;
    NSUInteger vertexCount = geometry.vertexCount;
    const simd_float3 *vertices = geometry.vertices;
    CGSize viewport = self.viewportSize;
    if (viewport.width <= 0 || viewport.height <= 0) {
        viewport = CGSizeMake(375.0, 812.0);
    }

    NSMutableArray<NSValue *> *projected = [NSMutableArray arrayWithCapacity:vertexCount];
    for (NSUInteger index = 0; index < vertexCount; index++) {
        simd_float3 local = vertices[index];
        // 将人脸局部坐标转换到世界坐标后投影到视口。
        simd_float4 world4 = simd_mul(faceAnchor.transform, simd_make_float4(local.x, local.y, local.z, 1.0f));
        simd_float3 world = simd_make_float3(world4.x, world4.y, world4.z);
        CGPoint point = [camera projectPoint:world
                                 orientation:UIInterfaceOrientationPortrait
                                viewportSize:viewport];
        [projected addObject:QCNativeVisionPointValue(point)];
    }

    QCNativeVisionFaceMeshResult *result = [[QCNativeVisionFaceMeshResult alloc] init];
    result.vertexCount = vertexCount;
    result.projectedPoints = [projected copy];
    result.blendShapes = faceAnchor.blendShapes ?: @{};
    result.transform = faceAnchor.transform;
    result.isTracked = faceAnchor.isTracked;
    return result;
}

@end