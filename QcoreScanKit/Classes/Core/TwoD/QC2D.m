//
//  QC2D.m
//  QcoreScanKit
//
//  PDF417 / Data Matrix / Aztec 公开 API 实现；底层使用系统 Vision 条码识别能力，
//  与 QR / OneD 链路完全独立，仅在显式调用 QC2D API 时执行。
//

#import "QC2D.h"
#import "QC2DEncode.h"
#import "QCDMZXDetector.h"
#import <Vision/Vision.h>
#import <math.h>

NSErrorDomain const QC2DErrorDomain = @"com.qcore.2d.error";

static const int QC2DMaxResultsLimit = 32;

/// 返回码制短名称，用于日志与 JSON 输出。
/// @param type 码制枚举。
/// @return 返回稳定字符串名称；未知码制返回 "unknown"。
static NSString *QC2DBarcodeTypeName(QC2DBarcodeType type) {
    switch (type) {
        case QC2DBarcodeTypePDF417: return @"PDF417";
        case QC2DBarcodeTypeDataMatrix: return @"DataMatrix";
        case QC2DBarcodeTypeAztec: return @"Aztec";
        default: return @"unknown";
    }
}

/// 将 Vision 码制字符串映射为公开枚举。
/// @param symbology Vision 返回的码制标识。
/// @return 返回对应枚举；未支持码制返回 QC2DBarcodeTypeUnknown。
static QC2DBarcodeType QC2DBarcodeTypeFromVision(VNBarcodeSymbology symbology) {
    if ([symbology isEqualToString:VNBarcodeSymbologyPDF417]) {
        return QC2DBarcodeTypePDF417;
    }
    if ([symbology isEqualToString:VNBarcodeSymbologyDataMatrix]) {
        return QC2DBarcodeTypeDataMatrix;
    }
    if ([symbology isEqualToString:VNBarcodeSymbologyAztec]) {
        return QC2DBarcodeTypeAztec;
    }
    return QC2DBarcodeTypeUnknown;
}

/// 构造二维码模块错误。
/// @param code 错误码。
/// @param message 错误描述。
/// @return 返回 NSError 对象。
static NSError *QC2DMakeError(QC2DErrorCode code, NSString *message) {
    return [NSError errorWithDomain:QC2DErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

/// 将 Vision 归一化坐标转换为图像像素坐标（原点左上）。
/// @param point Vision 归一化坐标。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @return 返回像素坐标点。
static QC2DPoint QC2DConvertVisionPoint(CGPoint point, size_t width, size_t height) {
    return (QC2DPoint){
        .x = point.x * (double)width,
        .y = (1.0 - point.y) * (double)height,
    };
}

/// 归一化角度到 (-180, 180]。
/// @param degrees 原始角度（度）。
/// @return 返回归一化后的角度。
static double QC2DNormalizeDegrees(double degrees) {
    double value = fmod(degrees, 360.0);
    if (value > 180.0) {
        value -= 360.0;
    } else if (value <= -180.0) {
        value += 360.0;
    }
    return value;
}

/// Vision 对未声明 ECI 的 UTF-8 载荷通常按 Latin-1 返回字符串；
/// 若其 Latin-1 字节可还原为合法 UTF-8 文本，则恢复为原始 UTF-8 字符串。
/// @param value Vision 返回的载荷字符串。
/// @return 归一化后的文本；无需转换时返回原字符串。
static NSString *QC2DNormalizePayloadString(NSString *value) {
    if (value.length == 0) {
        return value ?: @"";
    }
    BOOL hasNonASCII = NO;
    for (NSUInteger i = 0; i < value.length; i++) {
        if ([value characterAtIndex:i] > 0x7F) {
            hasNonASCII = YES;
            break;
        }
    }
    if (!hasNonASCII) {
        return value;
    }
    NSData *latin1 = [value dataUsingEncoding:NSISOLatin1StringEncoding allowLossyConversion:NO];
    if (!latin1 || latin1.length == 0) {
        return value;
    }
    NSString *utf8 = [[NSString alloc] initWithData:latin1 encoding:NSUTF8StringEncoding];
    if (!utf8 || [utf8 isEqualToString:value]) {
        return value;
    }
    return utf8;
}

@implementation QC2DResult

- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *)rawBytes
                   symbology:(QC2DBarcodeType)symbology
                        quad:(QC2DQuad)quad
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

- (QC2DPoint)pointAtIndex:(NSInteger)index {
    switch (index) {
        case 0: return self.quad.topLeft;
        case 1: return self.quad.topRight;
        case 2: return self.quad.bottomRight;
        case 3: return self.quad.bottomLeft;
        default: return (QC2DPoint){0.0, 0.0};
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
    dict[@"symbology"] = QC2DBarcodeTypeName(self.symbology);
    if (self.rawBytes.length > 0) {
        dict[@"raw_bytes"] = [self.rawBytes base64EncodedStringWithOptions:0];
    }
    dict[@"points"] = points;
    dict[@"orientation"] = @(self.orientation);
    dict[@"decoded"] = @(self.decoded);
    return dict;
}

@end

QC2DOptions QC2DOptionsDefault(void) {
    QC2DOptions options;
    options.multi = NO;
    options.enabledTypes = QC2DBarcodeTypeMaskAll;
    options.maxResults = 0;
    options.timeBudgetMs = 0.0;
    return options;
}

/// 根据码制掩码生成 Vision 码制数组。
/// @param mask 已归一化的码制掩码。
/// @return 返回 Vision 码制数组。
static NSArray<VNBarcodeSymbology> *QC2DVisionSymbologies(NSUInteger mask) {
    NSMutableArray<VNBarcodeSymbology> *symbologies = [NSMutableArray arrayWithCapacity:3];
    if ((mask & QC2DBarcodeTypeMaskPDF417) != 0) {
        [symbologies addObject:VNBarcodeSymbologyPDF417];
    }
    if ((mask & QC2DBarcodeTypeMaskDataMatrix) != 0) {
        [symbologies addObject:VNBarcodeSymbologyDataMatrix];
    }
    if ((mask & QC2DBarcodeTypeMaskAztec) != 0) {
        [symbologies addObject:VNBarcodeSymbologyAztec];
    }
    return symbologies;
}

/// 执行 Vision 条码识别请求，并在 timeBudgetMs > 0 时提供超时返回。
/// @param image 输入图像。
/// @param request 已配置的条码请求。
/// @param timeBudgetMs 时间预算（毫秒）；<= 0 表示同步执行不限制。
/// @param error 失败时返回错误。
/// @return 成功返回请求观察结果数组；失败或超时返回 nil。
static NSArray<VNBarcodeObservation *> *QC2DExecuteRequest(CGImageRef image,
                                                           VNDetectBarcodesRequest *request,
                                                           double timeBudgetMs,
                                                           NSError **error) {
    if (timeBudgetMs <= 0.0) {
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
        NSError *visionError = nil;
        if (![handler performRequests:@[request] error:&visionError]) {
            if (error) {
                NSString *detail = visionError.localizedDescription ?: @"未知错误";
                *error = QC2DMakeError(QC2DErrorUnavailable,
                                       [NSString stringWithFormat:@"二维码识别失败：Vision 解码不可用（%@）。", detail]);
            }
            return nil;
        }
        return request.results ?: @[];
    }

    // Vision 没有同步取消接口；放到后台队列执行，主调用方超时后 cancel 请求并立即返回，
    // 避免单帧识别卡住扫描/相册超时逻辑。后台请求最多再运行到系统返回。
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block BOOL success = NO;
    __block NSError *visionError = nil;
    // CGImageRef 不是 ARC 管理对象，超时返回后调用方可能立刻释放 image；
    // 后台请求必须自行持有到 Vision 完成，避免悬空图像指针。
    CGImageRef retainedImage = CGImageRetain(image);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:retainedImage options:@{}];
            success = [handler performRequests:@[request] error:&visionError];
            CGImageRelease(retainedImage);
            dispatch_semaphore_signal(semaphore);
        }
    });
    double clamped = timeBudgetMs > 86400000.0 ? 86400000.0 : timeBudgetMs;
    dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(clamped * (double)NSEC_PER_MSEC));
    if (dispatch_semaphore_wait(semaphore, deadline) != 0) {
        [request cancel];
        if (error) {
            *error = QC2DMakeError(QC2DErrorTimeout, @"二维码识别失败：超过本次识别时间预算。");
        }
        return nil;
    }
    if (!success) {
        if (error) {
            NSString *detail = visionError.localizedDescription ?: @"未知错误";
            *error = QC2DMakeError(QC2DErrorUnavailable,
                                   [NSString stringWithFormat:@"二维码识别失败：Vision 解码不可用（%@）。", detail]);
        }
        return nil;
    }
    return request.results ?: @[];
}

/// 对已构造的 CGImage 执行完整识别流程。
/// @param image 输入图像。
/// @param options 识别选项；可为 NULL。
/// @param error 失败时返回错误。
/// @return 成功返回结果数组（未找到为空数组并填充 NotFound）；执行失败返回 nil。
static NSArray<QC2DResult *> *QC2DDecodeImageAll(CGImageRef image,
                                                 const QC2DOptions *options,
                                                 NSError **error) {
    QC2DOptions resolved = options ? *options : QC2DOptionsDefault();
    NSUInteger mask = resolved.enabledTypes & QC2DBarcodeTypeMaskAll;
    if (mask == 0) {
        mask = QC2DBarcodeTypeMaskAll;
    }
    int maxResults = resolved.maxResults;
    if (maxResults <= 0) {
        maxResults = resolved.multi ? 8 : 1;
    }
    if (!resolved.multi && maxResults > 1) {
        maxResults = 1;
    }
    if (maxResults > QC2DMaxResultsLimit) {
        maxResults = QC2DMaxResultsLimit;
    }

    CFAbsoluteTime startTime = CFAbsoluteTimeGetCurrent();
    VNDetectBarcodesRequest *request = [[VNDetectBarcodesRequest alloc] init];
    request.symbologies = QC2DVisionSymbologies(mask);
    NSError *executeError = nil;
    NSArray<VNBarcodeObservation *> *observations =
        QC2DExecuteRequest(image, request, resolved.timeBudgetMs, &executeError);
    if (!observations) {
        if (error) {
            *error = executeError;
        }
        return nil;
    }

    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    NSMutableArray<QC2DResult *> *results = [NSMutableArray arrayWithCapacity:observations.count];
    for (id item in observations) {
        if (![item isKindOfClass:[VNBarcodeObservation class]]) {
            continue;
        }
        VNBarcodeObservation *observation = (VNBarcodeObservation *)item;
        QC2DBarcodeType type = QC2DBarcodeTypeFromVision(observation.symbology);
        if (type == QC2DBarcodeTypeUnknown) {
            continue;
        }
        // payloadStringValue 在 iOS 11+ 可用；旧系统没有 payloadData，按公开 API 约定转 UTF-8 字节。
        NSString *text = QC2DNormalizePayloadString(observation.payloadStringValue ?: @"");
        NSData *rawBytes = [text dataUsingEncoding:NSUTF8StringEncoding];
        QC2DQuad quad = {
            .topLeft = QC2DConvertVisionPoint(observation.topLeft, width, height),
            .topRight = QC2DConvertVisionPoint(observation.topRight, width, height),
            .bottomRight = QC2DConvertVisionPoint(observation.bottomRight, width, height),
            .bottomLeft = QC2DConvertVisionPoint(observation.bottomLeft, width, height),
        };
        double angle = atan2(quad.topRight.y - quad.topLeft.y,
                             quad.topRight.x - quad.topLeft.x) * 180.0 / M_PI;
        QC2DResult *result = [[QC2DResult alloc] initWithText:text
                                                     rawBytes:rawBytes
                                                    symbology:type
                                                         quad:quad
                                                  orientation:QC2DNormalizeDegrees(angle)];
        [results addObject:result];
    }

    // ZXing Data Matrix 检测兜底：仅当启用 DataMatrix 且当前结果未达到上限时执行。
    // 透视校正图交给 Vision 再次校验，只有 Vision 成功解码才接受结果，不引入新的误识别。
    BOOL dataMatrixEnabled = (mask & QC2DBarcodeTypeMaskDataMatrix) != 0;
    if (dataMatrixEnabled && results.count < (NSUInteger)maxResults) {
        double remainingBudget = resolved.timeBudgetMs > 0.0
            ? resolved.timeBudgetMs - (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0
            : 0.0;
        BOOL budgetAllowsFallback = resolved.timeBudgetMs <= 0.0 || remainingBudget > 1.0;
        if (budgetAllowsFallback) {
            QCDMZXDataMatrixDetection detection;
            memset(&detection, 0, sizeof(detection));
            CGImageRef rectified = QCDMZXCreateRectifiedDataMatrixImage(image, &detection);
            // 检测与校正本身会消耗时间，进入兜底 Vision 前重新计算剩余预算，避免总耗时突破 timeBudgetMs。
            remainingBudget = resolved.timeBudgetMs > 0.0
                ? resolved.timeBudgetMs - (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0
                : 0.0;
            if (rectified && (resolved.timeBudgetMs <= 0.0 || remainingBudget > 1.0)) {
                VNDetectBarcodesRequest *dmRequest = [[VNDetectBarcodesRequest alloc] init];
                dmRequest.symbologies = @[VNBarcodeSymbologyDataMatrix];
                NSError *dmError = nil;
                double fallbackBudget = resolved.timeBudgetMs > 0.0 ? remainingBudget : 0.0;
                NSArray<VNBarcodeObservation *> *dmObservations =
                    QC2DExecuteRequest(rectified, dmRequest, fallbackBudget, &dmError);
                size_t rectWidth = CGImageGetWidth(rectified);
                size_t rectHeight = CGImageGetHeight(rectified);
                CGImageRelease(rectified);
                for (id item in dmObservations) {
                    if (![item isKindOfClass:[VNBarcodeObservation class]] || results.count >= (NSUInteger)maxResults) {
                        break;
                    }
                    VNBarcodeObservation *observation = (VNBarcodeObservation *)item;
                    if (![observation.symbology isEqualToString:VNBarcodeSymbologyDataMatrix]) {
                        continue;
                    }
                    NSString *text = QC2DNormalizePayloadString(observation.payloadStringValue ?: @"");
                    // Vision 点在校正图上的归一化坐标（原点左下），先转校正图像素再逆映射回原图。
                    CGPoint pTL = { observation.topLeft.x * (double)rectWidth,
                                    (1.0 - observation.topLeft.y) * (double)rectHeight };
                    CGPoint pTR = { observation.topRight.x * (double)rectWidth,
                                    (1.0 - observation.topRight.y) * (double)rectHeight };
                    CGPoint pBR = { observation.bottomRight.x * (double)rectWidth,
                                    (1.0 - observation.bottomRight.y) * (double)rectHeight };
                    CGPoint pBL = { observation.bottomLeft.x * (double)rectWidth,
                                    (1.0 - observation.bottomLeft.y) * (double)rectHeight };
                    QCDMZXPoint sTL = QCDMZXRectifiedPointToSource(pTL, &detection);
                    QCDMZXPoint sTR = QCDMZXRectifiedPointToSource(pTR, &detection);
                    QCDMZXPoint sBR = QCDMZXRectifiedPointToSource(pBR, &detection);
                    QCDMZXPoint sBL = QCDMZXRectifiedPointToSource(pBL, &detection);
                    QC2DQuad quad = {
                        .topLeft = { sTL.x, sTL.y },
                        .topRight = { sTR.x, sTR.y },
                        .bottomRight = { sBR.x, sBR.y },
                        .bottomLeft = { sBL.x, sBL.y },
                    };
                    // 仅当码值与空间位置都重叠时才视为主检测已返回的同一码；
                    // 避免把画面中两个码值相同但位置不同的 Data Matrix 误去重。
                    BOOL duplicate = NO;
                    QC2DPoint candCenter = { (quad.topLeft.x + quad.topRight.x + quad.bottomRight.x + quad.bottomLeft.x) * 0.25,
                                             (quad.topLeft.y + quad.topRight.y + quad.bottomRight.y + quad.bottomLeft.y) * 0.25 };
                    double candEdge1 = hypot(quad.topRight.x - quad.topLeft.x, quad.topRight.y - quad.topLeft.y);
                    double candEdge2 = hypot(quad.bottomRight.x - quad.topRight.x, quad.bottomRight.y - quad.topRight.y);
                    double candSpan = fmax(fmax(candEdge1, candEdge2), 4.0);
                    for (QC2DResult *existing in results) {
                        if (existing.symbology != QC2DBarcodeTypeDataMatrix || ![existing.text isEqualToString:text]) {
                            continue;
                        }
                        QC2DQuad eq = existing.quad;
                        QC2DPoint existCenter = { (eq.topLeft.x + eq.topRight.x + eq.bottomRight.x + eq.bottomLeft.x) * 0.25,
                                                  (eq.topLeft.y + eq.topRight.y + eq.bottomRight.y + eq.bottomLeft.y) * 0.25 };
                        double dx = candCenter.x - existCenter.x;
                        double dy = candCenter.y - existCenter.y;
                        double dist = hypot(dx, dy);
                        if (dist <= 0.25 * candSpan) {
                            duplicate = YES;
                            break;
                        }
                    }
                    if (duplicate) {
                        continue;
                    }
                    double angle = atan2(quad.topRight.y - quad.topLeft.y,
                                         quad.topRight.x - quad.topLeft.x) * 180.0 / M_PI;
                    NSData *rawBytes = [text dataUsingEncoding:NSUTF8StringEncoding];
                    QC2DResult *result = [[QC2DResult alloc] initWithText:text
                                                                 rawBytes:rawBytes
                                                                symbology:QC2DBarcodeTypeDataMatrix
                                                                     quad:quad
                                                              orientation:QC2DNormalizeDegrees(angle)];
                    [results addObject:result];
                }
            } else if (rectified) {
                CGImageRelease(rectified);
            }
        }
    }

    // 统一为从上到下、从左到右的阅读顺序，多码输出稳定可复现。
    [results sortUsingComparator:^NSComparisonResult(QC2DResult *a, QC2DResult *b) {
        if (fabs(a.quad.topLeft.y - b.quad.topLeft.y) > 2.0) {
            return a.quad.topLeft.y < b.quad.topLeft.y ? NSOrderedAscending : NSOrderedDescending;
        }
        if (fabs(a.quad.topLeft.x - b.quad.topLeft.x) > 2.0) {
            return a.quad.topLeft.x < b.quad.topLeft.x ? NSOrderedAscending : NSOrderedDescending;
        }
        return NSOrderedSame;
    }];
    if (results.count > (NSUInteger)maxResults) {
        [results removeObjectsInRange:NSMakeRange((NSUInteger)maxResults, results.count - (NSUInteger)maxResults)];
    }
    if (results.count == 0) {
        if (error) {
            *error = QC2DMakeError(QC2DErrorNotFound, @"二维码识别失败：未找到可用的 PDF417 / Data Matrix / Aztec 码。");
        }
        return @[];
    }
    return [results copy];
}

NSArray<QC2DResult *> *QC2DDecodeAll(CGImageRef image, const QC2DOptions *options, NSError **error) {
    if (!image) {
        if (error) {
            *error = QC2DMakeError(QC2DErrorNilImage, @"二维码识别失败：输入图像为空。");
        }
        return nil;
    }
    return QC2DDecodeImageAll(image, options, error);
}

QC2DResult *QC2DDecode(CGImageRef image, const QC2DOptions *options, NSError **error) {
    NSArray<QC2DResult *> *results = QC2DDecodeAll(image, options, error);
    return results.firstObject;
}

NSArray<QC2DResult *> *QC2DDecodeGrayAll(const uint8_t *gray,
                                         int width,
                                         int height,
                                         int bytesPerRow,
                                         const QC2DOptions *options,
                                         NSError **error) {
    if (!gray) {
        if (error) {
            *error = QC2DMakeError(QC2DErrorNilImage, @"二维码识别失败：灰度数据为空。");
        }
        return nil;
    }
    if (width <= 0 || height <= 0 || bytesPerRow < width) {
        if (error) {
            *error = QC2DMakeError(QC2DErrorInvalidArgument, @"二维码识别失败：图像尺寸或行跨度非法。");
        }
        return nil;
    }
    // 复制灰度数据供 CGImage 持有：timeBudgetMs 超时后请求可能仍在后台运行，
    // 不能依赖调用方在函数返回后继续保证 gray 缓冲区存活。
    CFDataRef grayData = CFDataCreate(NULL, gray, (CFIndex)((size_t)bytesPerRow * (size_t)height));
    CGDataProviderRef provider = grayData ? CGDataProviderCreateWithCFData(grayData) : NULL;
    if (grayData) {
        CFRelease(grayData);
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGImageRef grayImage = NULL;
    if (colorSpace && provider) {
        grayImage = CGImageCreate((size_t)width,
                                  (size_t)height,
                                  8,
                                  8,
                                  (size_t)bytesPerRow,
                                  colorSpace,
                                  (CGBitmapInfo)kCGImageAlphaNone,
                                  provider,
                                  NULL,
                                  false,
                                  kCGRenderingIntentDefault);
    }
    if (provider) {
        CGDataProviderRelease(provider);
    }
    if (colorSpace) {
        CGColorSpaceRelease(colorSpace);
    }
    if (!grayImage) {
        if (error) {
            *error = QC2DMakeError(QC2DErrorImageRead, @"二维码识别失败：无法构造灰度图像。");
        }
        return nil;
    }
    NSArray<QC2DResult *> *results = QC2DDecodeImageAll(grayImage, options, error);
    CGImageRelease(grayImage);
    return results;
}

QC2DResult *QC2DDecodeGray(const uint8_t *gray,
                           int width,
                           int height,
                           int bytesPerRow,
                           const QC2DOptions *options,
                           NSError **error) {
    NSArray<QC2DResult *> *results = QC2DDecodeGrayAll(gray, width, height, bytesPerRow, options, error);
    return results.firstObject;
}
