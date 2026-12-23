//
//  QC1D.m
//  QcoreScanKit
//
//  一维码模块公开 API 实现；底层码制与扫描逻辑位于 Core/OneD 内部头文件。
//

#import "QC1D.h"
#import "QC1DScan.h"
#import <limits.h>
#import <stdlib.h>

NSErrorDomain const QC1DErrorDomain = @"com.qcore.1d.error";

/// 返回码制短名称，用于日志与 JSON 输出。
/// @param type 码制枚举。
/// @return 返回稳定字符串名称；未知码制返回 "unknown"。
static NSString *QC1DBarcodeTypeName(QC1DBarcodeType type) {
    switch (type) {
        case QC1DBarcodeTypeEAN13: return @"EAN-13";
        case QC1DBarcodeTypeUPCA: return @"UPC-A";
        case QC1DBarcodeTypeCode128: return @"Code128";
        case QC1DBarcodeTypeCode39: return @"Code39";
        default: return @"unknown";
    }
}

@implementation QC1DResult

- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *)rawBytes
                   symbology:(QC1DBarcodeType)symbology
                        quad:(QC1DQuad)quad
                 orientation:(double)orientation {
    self = [super init];
    if (self) {
        _text = [text copy] ?: @"";
        _rawBytes = [rawBytes copy];
        _symbology = symbology;
        _quad = quad;
        _orientation = orientation;
        _decoded = YES;
    }
    return self;
}

- (QC1DPoint)pointAtIndex:(NSInteger)index {
    switch (index) {
        case 0: return self.quad.topLeft;
        case 1: return self.quad.topRight;
        case 2: return self.quad.bottomRight;
        case 3: return self.quad.bottomLeft;
        default: return (QC1DPoint){0.0, 0.0};
    }
}

- (NSDictionary<NSString *, id> *)jsonDictionary {
    NSArray<NSDictionary<NSString *, NSNumber *> *> *points = @[
        @{@"x": @(self.quad.topLeft.x), @"y": @(self.quad.topLeft.y)},
        @{@"x": @(self.quad.topRight.x), @"y": @(self.quad.topRight.y)},
        @{@"x": @(self.quad.bottomRight.x), @"y": @(self.quad.bottomRight.y)},
        @{@"x": @(self.quad.bottomLeft.x), @"y": @(self.quad.bottomLeft.y)},
    ];
    NSMutableDictionary<NSString *, id> *dict = [NSMutableDictionary dictionary];
    dict[@"text"] = self.text;
    dict[@"symbology"] = QC1DBarcodeTypeName(self.symbology);
    if (self.rawBytes.length > 0) {
        dict[@"raw_bytes"] = [self.rawBytes base64EncodedStringWithOptions:0];
    }
    dict[@"points"] = points;
    dict[@"orientation"] = @(self.orientation);
    dict[@"decoded"] = @(self.decoded);
    return dict;
}

@end

/// 构造一维码模块错误。
/// @param code 错误码。
/// @param message 错误描述。
/// @return 返回 NSError 对象。
static NSError *QC1DMakeError(QC1DErrorCode code, NSString *message) {
    return [NSError errorWithDomain:QC1DErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

/// 将 CGImageRef 转为 8 位灰度缓冲区，供 OneD 扫描使用。
/// @param image 输入图像。
/// @param outWidth 输出宽度。
/// @param outHeight 输出高度。
/// @return 成功返回新分配的灰度缓冲区（调用方 free）；失败返回 NULL。
static uint8_t *QC1DCopyGrayFromImage(CGImageRef image, int *outWidth, int *outHeight) {
    if (!image) {
        return NULL;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (width == 0 || height == 0 || width > (size_t)INT_MAX || height > (size_t)INT_MAX) {
        return NULL;
    }
    uint8_t *buffer = (uint8_t *)calloc(height, width);
    if (!buffer) {
        return NULL;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(buffer,
                                                 width,
                                                 height,
                                                 8,
                                                 width,
                                                 colorSpace,
                                                 (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(buffer);
        return NULL;
    }
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
    CGContextRelease(context);
    *outWidth = (int)width;
    *outHeight = (int)height;
    return buffer;
}

QC1DOptions QC1DOptionsDefault(void) {
    QC1DOptions options;
    options.multi = NO;
    options.enabledTypes = QC1DBarcodeTypeMaskAll;
    options.maxResults = 1;
    options.timeBudgetMs = 0.0;
    return options;
}

QC1DResult *QC1DDecode(CGImageRef image, const QC1DOptions *options, NSError **error) {
    NSArray<QC1DResult *> *results = QC1DDecodeAll(image, options, error);
    return results.firstObject;
}

NSArray<QC1DResult *> *QC1DDecodeAll(CGImageRef image, const QC1DOptions *options, NSError **error) {
    if (!image) {
        if (error) {
            *error = QC1DMakeError(QC1DErrorNilImage, @"一维码识别失败：输入图像为空。");
        }
        return nil;
    }
    int width = 0;
    int height = 0;
    uint8_t *gray = QC1DCopyGrayFromImage(image, &width, &height);
    if (!gray) {
        if (error) {
            *error = QC1DMakeError(QC1DErrorImageRead, @"一维码识别失败：无法读取图像像素。");
        }
        return nil;
    }
    NSArray<QC1DResult *> *results = QC1DDecodeGrayAll(gray, width, height, width, options, error);
    free(gray);
    return results;
}

QC1DResult *QC1DDecodeGray(const uint8_t *gray,
                           int width,
                           int height,
                           int bytesPerRow,
                           const QC1DOptions *options,
                           NSError **error) {
    NSArray<QC1DResult *> *results = QC1DDecodeGrayAll(gray, width, height, bytesPerRow, options, error);
    return results.firstObject;
}

NSArray<QC1DResult *> *QC1DDecodeGrayAll(const uint8_t *gray,
                                         int width,
                                         int height,
                                         int bytesPerRow,
                                         const QC1DOptions *options,
                                         NSError **error) {
    if (!gray) {
        if (error) {
            *error = QC1DMakeError(QC1DErrorNilImage, @"一维码识别失败：灰度数据为空。");
        }
        return nil;
    }
    if (width <= 0 || height <= 0 || bytesPerRow < width) {
        if (error) {
            *error = QC1DMakeError(QC1DErrorInvalidArgument, @"一维码识别失败：图像尺寸或行跨度非法。");
        }
        return nil;
    }
    QC1DOptions resolved = options ? *options : QC1DOptionsDefault();
    unsigned int mask = (unsigned int)(resolved.enabledTypes & QC1DBarcodeTypeMaskAll);
    if (mask == 0) {
        mask = 0xFu;
    }
    int maxResults = resolved.maxResults;
    if (maxResults <= 0) {
        maxResults = resolved.multi ? 8 : 1;
    }
    if (!resolved.multi && maxResults > 1) {
        maxResults = 1;
    }
    if (maxResults > QC1D_SCAN_MAX_RESULTS) {
        maxResults = QC1D_SCAN_MAX_RESULTS;
    }

    QC1DScanResults scanResults;
    int count = QC1DScanGray(gray, width, height, bytesPerRow, mask, maxResults,
                             resolved.timeBudgetMs, &scanResults);
    if (count <= 0) {
        if (error) {
            *error = QC1DMakeError(QC1DErrorNotFound, @"一维码识别失败：未找到可用的一维码。");
        }
        return @[];
    }
    NSMutableArray<QC1DResult *> *results = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    for (int i = 0; i < count; i++) {
        const QC1DScanResult *item = &scanResults.items[i];
        NSString *text = [NSString stringWithUTF8String:item->text] ?: @"";
        NSData *rawBytes = [text dataUsingEncoding:NSUTF8StringEncoding];
        QC1DQuad quad = {
            .topLeft = {item->x[0], item->y[0]},
            .topRight = {item->x[1], item->y[1]},
            .bottomRight = {item->x[2], item->y[2]},
            .bottomLeft = {item->x[3], item->y[3]},
        };
        QC1DResult *result = [[QC1DResult alloc] initWithText:text
                                                     rawBytes:rawBytes
                                                    symbology:(QC1DBarcodeType)item->type
                                                         quad:quad
                                                  orientation:item->orientation];
        [results addObject:result];
    }
    return results;
}