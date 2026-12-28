//
//  QCNativeVisionCommon.m
//  QcoreScanKit
//

#import "QCNativeVisionCommon.h"
#import "QCNativeVisionInternal.h"

NSErrorDomain const QCNativeVisionErrorDomain = @"com.qcorescankit.nativevision.error";

NSValue *QCNativeVisionPointValue(CGPoint point) {
    return [NSValue valueWithBytes:&point objCType:@encode(CGPoint)];
}

NSError *QCNativeVisionError(QCNativeVisionErrorCode code, NSString *message) {
    NSString *desc = message.length > 0 ? message : @"原生视觉处理失败";
    return [NSError errorWithDomain:QCNativeVisionErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey : desc}];
}

NSError *QCNativeVisionErrorFromVision(NSError *visionError, NSString *fallback) {
    if (visionError != nil) {
        NSString *desc = visionError.localizedDescription.length > 0 ? visionError.localizedDescription : fallback;
        return [NSError errorWithDomain:QCNativeVisionErrorDomain
                                   code:QCNativeVisionErrorVisionFailed
                               userInfo:@{
                                   NSLocalizedDescriptionKey : desc.length > 0 ? desc : @"Vision 请求失败",
                                   NSUnderlyingErrorKey : visionError
                               }];
    }
    return QCNativeVisionError(QCNativeVisionErrorVisionFailed, fallback);
}

BOOL QCNativeVisionValidateImage(CGImageRef image, NSError **error) {
    if (image == NULL || CGImageGetWidth(image) == 0 || CGImageGetHeight(image) == 0) {
        if (error != NULL) {
            *error = QCNativeVisionError(QCNativeVisionErrorInvalidImage, @"输入图片为空或尺寸非法");
        }
        return NO;
    }
    return YES;
}

CGRect QCNativeVisionPixelRectFromNormalized(CGRect normalized, CGFloat width, CGFloat height) {
    CGFloat x = normalized.origin.x * width;
    CGFloat w = normalized.size.width * width;
    CGFloat h = normalized.size.height * height;
    CGFloat y = (1.0 - normalized.origin.y - normalized.size.height) * height;
    return CGRectMake(x, y, w, h);
}

CGPoint QCNativeVisionPixelPointFromNormalized(CGPoint normalized, CGFloat width, CGFloat height) {
    return CGPointMake(normalized.x * width, (1.0 - normalized.y) * height);
}

NSArray<NSValue *> *QCNativeVisionPixelPointsFromNormalized(const CGPoint *points,
                                                            NSUInteger count,
                                                            CGFloat width,
                                                            CGFloat height) {
    if (points == NULL || count == 0) {
        return @[];
    }
    NSMutableArray<NSValue *> *result = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger index = 0; index < count; index++) {
        CGPoint pixelPoint = QCNativeVisionPixelPointFromNormalized(points[index], width, height);
        [result addObject:QCNativeVisionPointValue(pixelPoint)];
    }
    return [result copy];
}