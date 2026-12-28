//
//  QCNativeVisionPersonSegmenter.m
//  QcoreScanKit
//

#import "QCNativeVisionPersonSegmenter.h"
#import <Vision/Vision.h>
#import <math.h>
#import <string.h>
#import "QCNativeVisionInternal.h"

static void QCNativeVisionFreeMaskData(void *info, const void *data, size_t size);

@interface QCNativeVisionSegmentationMask () {
    CVPixelBufferRef _pixelBuffer;
}
@property (nonatomic, assign, readwrite) NSUInteger width;
@property (nonatomic, assign, readwrite) NSUInteger height;
@property (nonatomic, assign, readwrite) float foregroundRatio;
@end

@implementation QCNativeVisionSegmentationMask

- (instancetype)initWithPixelBuffer:(CVPixelBufferRef)pixelBuffer {
    self = [super init];
    if (self) {
        _pixelBuffer = pixelBuffer;
        if (_pixelBuffer != NULL) {
            CVPixelBufferRetain(_pixelBuffer);
            _width = CVPixelBufferGetWidth(_pixelBuffer);
            _height = CVPixelBufferGetHeight(_pixelBuffer);
        }
    }
    return self;
}

- (void)dealloc {
    if (_pixelBuffer != NULL) {
        CVPixelBufferRelease(_pixelBuffer);
        _pixelBuffer = NULL;
    }
}

- (CVPixelBufferRef)pixelBuffer {
    return _pixelBuffer;
}

- (nullable CGImageRef)createMaskCGImage CF_RETURNS_RETAINED {
    if (_pixelBuffer == NULL || _width == 0 || _height == 0) {
        return NULL;
    }
    if (CVPixelBufferLockBaseAddress(_pixelBuffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        return NULL;
    }
    size_t pixelCount = (size_t)_width * (size_t)_height;
    uint8_t *gray = (uint8_t *)calloc(pixelCount, sizeof(uint8_t));
    if (gray == NULL) {
        CVPixelBufferUnlockBaseAddress(_pixelBuffer, kCVPixelBufferLock_ReadOnly);
        return NULL;
    }

    OSType format = CVPixelBufferGetPixelFormatType(_pixelBuffer);
    const uint8_t *base = (const uint8_t *)CVPixelBufferGetBaseAddress(_pixelBuffer);
    size_t bytesPerRow = CVPixelBufferGetBytesPerRow(_pixelBuffer);
    if (format == kCVPixelFormatType_OneComponent8) {
        for (NSUInteger row = 0; row < _height; row++) {
            memcpy(gray + row * _width, base + row * bytesPerRow, _width);
        }
    } else if (format == kCVPixelFormatType_OneComponent32Float) {
        for (NSUInteger row = 0; row < _height; row++) {
            const float *rowPtr = (const float *)(base + row * bytesPerRow);
            for (NSUInteger col = 0; col < _width; col++) {
                float value = rowPtr[col];
                if (value < 0.0f) value = 0.0f;
                if (value > 1.0f) value = 1.0f;
                gray[row * _width + col] = (uint8_t)lrintf(value * 255.0f);
            }
        }
    } else {
        free(gray);
        CVPixelBufferUnlockBaseAddress(_pixelBuffer, kCVPixelBufferLock_ReadOnly);
        return NULL;
    }
    CVPixelBufferUnlockBaseAddress(_pixelBuffer, kCVPixelBufferLock_ReadOnly);

    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, gray, pixelCount, QCNativeVisionFreeMaskData);
    CGImageRef maskImage = CGImageCreate(_width,
                                         _height,
                                         8,
                                         8,
                                         _width,
                                         colorSpace,
                                         kCGBitmapByteOrderDefault,
                                         provider,
                                         NULL,
                                         false,
                                         kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(colorSpace);
    return maskImage;
}

static void QCNativeVisionFreeMaskData(void *info, const void *data, size_t size) {
    (void)info;
    (void)size;
    free((void *)data);
}

@end

@implementation QCNativeVisionPersonSegmenter

- (nullable QCNativeVisionSegmentationMask *)generateMaskForCGImage:(CGImageRef)image
                                                             quality:(QCNativeVisionSegmentationQuality)quality
                                                               error:(NSError **)error {
    if (!QCNativeVisionValidateImage(image, error)) {
        return nil;
    }

    VNGeneratePersonSegmentationRequest *request = [[VNGeneratePersonSegmentationRequest alloc] init];
    switch (quality) {
        case QCNativeVisionSegmentationQualityFast:
            request.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelFast;
            break;
        case QCNativeVisionSegmentationQualityBalanced:
            request.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelBalanced;
            break;
        case QCNativeVisionSegmentationQualityAccurate:
        default:
            request.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelAccurate;
            break;
    }
    request.outputPixelFormat = kCVPixelFormatType_OneComponent8;

    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    NSError *visionError = nil;
    if (![handler performRequests:@[request] error:&visionError]) {
        if (error != NULL) {
            *error = QCNativeVisionErrorFromVision(visionError, @"人像分割请求失败");
        }
        return nil;
    }

    VNPixelBufferObservation *observation = request.results.firstObject;
    if (observation == nil || observation.pixelBuffer == NULL) {
        return nil;
    }

    QCNativeVisionSegmentationMask *mask = [[QCNativeVisionSegmentationMask alloc] initWithPixelBuffer:observation.pixelBuffer];
    mask.foregroundRatio = [self foregroundRatioForPixelBuffer:observation.pixelBuffer];
    return mask;
}

- (float)foregroundRatioForPixelBuffer:(CVPixelBufferRef)pixelBuffer {
    if (CVPixelBufferLockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        return 0.0f;
    }
    size_t width = CVPixelBufferGetWidth(pixelBuffer);
    size_t height = CVPixelBufferGetHeight(pixelBuffer);
    size_t bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer);
    const uint8_t *base = (const uint8_t *)CVPixelBufferGetBaseAddress(pixelBuffer);
    OSType format = CVPixelBufferGetPixelFormatType(pixelBuffer);
    size_t total = width * height;
    size_t foreground = 0;
    if (total > 0) {
        if (format == kCVPixelFormatType_OneComponent8) {
            for (size_t row = 0; row < height; row++) {
                const uint8_t *rowPtr = base + row * bytesPerRow;
                for (size_t col = 0; col < width; col++) {
                    if (rowPtr[col] >= 128) {
                        foreground++;
                    }
                }
            }
        } else if (format == kCVPixelFormatType_OneComponent32Float) {
            for (size_t row = 0; row < height; row++) {
                const float *rowPtr = (const float *)(base + row * bytesPerRow);
                for (size_t col = 0; col < width; col++) {
                    if (rowPtr[col] >= 0.5f) {
                        foreground++;
                    }
                }
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
    return total > 0 ? (float)((double)foreground / (double)total) : 0.0f;
}

@end