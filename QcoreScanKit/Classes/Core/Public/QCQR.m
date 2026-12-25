//
//  QCQR.m
//  QCore
//
//  顶层 QR 码检测与解码公开 API 实现，对应 Go 版 qore.go。
//

#import "QCQR.h"
#import "QCGeom.h"
#import "QCImage.h"
#import "QCDetector.h"
#import "../Encoder/QCQREncode.h"
#import <time.h>

NSErrorDomain const QCoreErrorDomain = @"QCoreErrorDomain";

/// 读取单调时钟毫秒数，用于复合解码入口在亮度与彩色通道间共享同一份时间预算。
/// @return 单调时钟毫秒数。
static double QCQRMonotonicMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1000000.0;
}

/// 根据调用方选项计算复合解码的截止时间。
/// @param opts 检测与解码选项；可为 NULL。
/// @return 截止时间（毫秒）；未设置预算时返回 0。
static double QCQRDeadlineFromOptions(const QCQROptions *opts) {
    if (opts == NULL || opts->timeBudgetMs <= 0.0) { return 0.0; }
    return QCQRMonotonicMs() + opts->timeBudgetMs;
}

/// 基于原始预算生成本次尝试的剩余预算选项，避免亮度与多个彩色通道重复获得完整预算。
/// @param opts 原始选项；可为 NULL。
/// @param deadline 复合调用截止时间；0 表示不限制。
/// @param scratch 用于写入剩余预算的临时选项。
/// @param outOptions 输出本次尝试实际使用的选项指针。
/// @return YES 表示仍可尝试；NO 表示预算已耗尽。
static BOOL QCQRPrepareAttemptOptions(const QCQROptions *opts, double deadline,
                                      QCQROptions *scratch, const QCQROptions **outOptions) {
    if (opts == NULL) {
        *outOptions = NULL;
        return YES;
    }
    if (deadline <= 0.0) {
        *outOptions = opts;
        return YES;
    }
    double remaining = deadline - QCQRMonotonicMs();
    if (remaining <= 0.0) {
        return NO;
    }
    *scratch = *opts;
    scratch->timeBudgetMs = remaining;
    *outOptions = scratch;
    return YES;
}

/// QCQROptionsDefault：二维码检测与解码公开接口。
/// @return 返回计算结果结构体。
QCQROptions QCQROptionsDefault(void) {
    QCQROptions o = { YES, NO, 0, NO, QCDetectorEffortBalanced, 0.0 };
    return o;
}

/// QCMakeError：二维码检测与解码公开接口。
/// @param code 错误码。
/// @param message 提示文本。
/// @return 返回错误对象；无错误时返回 nil。
static NSError *QCMakeError(QCoreErrorCode code, NSString *message) {
    return [NSError errorWithDomain:QCoreErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

@implementation QCQRResult

/// 使用指定参数初始化对象实例。
/// @param text 输入文本。
/// @param rawBytes 原始字节数据。
/// @param quad 二维码四角坐标。
/// @param version 二维码版本号（1..40）。
/// @param ecLevel 纠错等级。
/// @param orientation 方向角（度）。
/// @param decoded 是否已成功解码。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *)rawBytes
                        quad:(QCQuad)quad
                     version:(int)version
                     ecLevel:(NSString *)ecLevel
                 orientation:(double)orientation
                     decoded:(BOOL)decoded {
    self = [super init];
    if (self) {
        _text = [text copy];
        _rawBytes = [rawBytes copy];
        _quad = quad;
        _version = version;
        _ecLevel = [ecLevel copy];
        _orientation = orientation;
        _decoded = decoded;
    }
    return self;
}

/// 执行 pointAtIndex: 对应的业务逻辑。
/// @param index 索引值。
/// @return 返回计算结果结构体。
- (QCQRPoint)pointAtIndex:(NSInteger)index {
    if (index < 0 || index > 3) {
        return (QCQRPoint){ 0, 0 };
    }
    QCPoint p = _quad.p[index];
    return (QCQRPoint){ p.x, p.y };
}

/// 执行 jsonDictionary 对应的业务逻辑。
/// @return 返回结果字典；失败时返回 nil。
- (NSDictionary<NSString *, id> *)jsonDictionary {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"text"] = _text ?: @"";
    if (_rawBytes.length > 0) {
        d[@"raw_bytes"] = [_rawBytes base64EncodedStringWithOptions:0];
    }
    NSMutableArray *pts = [NSMutableArray arrayWithCapacity:4];
    for (NSInteger i = 0; i < 4; i++) {
        QCQRPoint p = [self pointAtIndex:i];
        [pts addObject:@{ @"x": @(p.x), @"y": @(p.y) }];
    }
    d[@"points"] = pts;
    if (_version != 0) {
        d[@"version"] = @(_version);
    }
    if (_ecLevel.length > 0) {
        d[@"ec_level"] = _ecLevel;
    }
    d[@"orientation"] = @(_orientation);
    d[@"decoded"] = @(_decoded);
    return d;
}

@end

#pragma mark - 转换

/// QCQRToDetectorOptions：二维码检测与解码公开接口。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param multiDefault 参数 multiDefault，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
static QCDetectorOptions QCQRToDetectorOptions(const QCQROptions *_Nullable opts, BOOL multiDefault) {
    QCDetectorOptions d = QCDetectorOptionsDefault();
    if (opts == NULL) {
        d.multi = multiDefault;
        return d;
    }
    d.multi = opts->multi;
    d.pureBarcode = opts->pureBarcode;
    d.maxResults = opts->maxResults;
    d.returnUnreadableDetections = opts->returnUnreadableDetections;
    d.effort = opts->effort;
    d.timeBudgetMs = opts->timeBudgetMs;
    return d;
}

/// QCQRConvert：二维码检测与解码公开接口。
/// @param r 半径或行索引。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static QCQRResult *QCQRConvert(QCDetectorResult *r) {
    return [[QCQRResult alloc] initWithText:r.text
                                   rawBytes:r.rawBytes
                                       quad:r.quad
                                    version:r.version
                                    ecLevel:r.ecLevel
                                orientation:r.orientation
                                    decoded:r.decoded];
}

/// QCQRConvertAll：二维码检测与解码公开接口。
/// @param in 输入数据。
/// @return 返回结果数组；未找到二维码时返回空数组，输入无效或读取失败时返回 nil。
static NSArray<QCQRResult *> *QCQRConvertAll(NSArray<QCDetectorResult *> *in) {
    NSMutableArray<QCQRResult *> *out = [NSMutableArray arrayWithCapacity:in.count];
    for (QCDetectorResult *r in in) {
        [out addObject:QCQRConvert(r)];
    }
    return out;
}

#pragma mark - 公开入口

/// QCQRDecodeGray：二维码检测与解码公开接口。
/// @param gray 预提取的灰度图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCQRResult *QCQRDecodeGray(QCGrayImage *gray, const QCQROptions *opts, NSError **error) {
    if (gray == nil) {
        if (error) { *error = QCMakeError(QCoreErrorNilImage, @"qore: nil image"); }
        return nil;
    }
    QCDetectorOptions dOpts = QCQRToDetectorOptions(opts, NO);
    if (opts == NULL) {
        // Go Decode 默认只取首个结果；显式写入 multi 便于阅读，避免依赖助手函数的默认值。
        dOpts.multi = NO;
        dOpts.maxResults = 1;
    }
    NSArray<QCDetectorResult *> *res = QCDetectAndDecodeGray(gray, dOpts);
    for (QCDetectorResult *r in res) {
        if (r.decoded) {
            return QCQRConvert(r);
        }
    }
    if (error) { *error = QCMakeError(QCoreErrorNotFound, @"qore: no QR code found"); }
    return nil;
}

/// QCQRDecodeAllGray：二维码检测与解码公开接口。
/// @param gray 预提取的灰度图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回结果数组；未找到二维码时返回空数组，输入无效或读取失败时返回 nil。
NSArray<QCQRResult *> *QCQRDecodeAllGray(QCGrayImage *gray, const QCQROptions *opts, NSError **error) {
    if (gray == nil) {
        if (error) { *error = QCMakeError(QCoreErrorNilImage, @"qore: nil image"); }
        return nil;
    }
    QCDetectorOptions dOpts = QCQRToDetectorOptions(opts, YES);
    return QCQRConvertAll(QCDetectAndDecodeGray(gray, dOpts));
}

/// QCQRDecode：二维码检测与解码公开接口。
/// @param image 输入图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCQRResult *QCQRDecode(CGImageRef image, const QCQROptions *opts, NSError **error) {
    if (image == NULL) {
        if (error) { *error = QCMakeError(QCoreErrorNilImage, @"qore: nil image"); }
        return nil;
    }
    double deadline = QCQRDeadlineFromOptions(opts);
    QCQROptions scratch;
    const QCQROptions *attemptOptions = opts;
    if (!QCQRPrepareAttemptOptions(opts, deadline, &scratch, &attemptOptions)) {
        if (error) { *error = QCMakeError(QCoreErrorNotFound, @"qore: no QR code found"); }
        return nil;
    }
    QCGrayImage *gray = [QCGrayImage imageFromCGImage:image mode:QCChannelLuma];
    QCQRResult *res = QCQRDecodeGray(gray, attemptOptions, error);
    if (res != nil) { return res; }
    // 亮度通道可能因彩色反光/互补色同时过曝；非 Fast 档（含默认 Balanced/Deep）按红/绿/蓝单通道兜底寻找保留对比的通道。
    if (opts == NULL || opts->effort != QCDetectorEffortFast) {
        QCChannelMode modes[3] = { QCChannelRed, QCChannelGreen, QCChannelBlue };
        for (int i = 0; i < 3; i++) {
            if (!QCQRPrepareAttemptOptions(opts, deadline, &scratch, &attemptOptions)) { break; }
            QCGrayImage *channel = [QCGrayImage imageFromCGImage:image mode:modes[i]];
            if (channel == nil || channel.width <= 0) { continue; }
            QCQRResult *r = QCQRDecodeGray(channel, attemptOptions, NULL);
            if (r != nil) {
                if (error) { *error = nil; }
                return r;
            }
        }
    }
    return nil;
}

/// QCQRDecodeAll：二维码检测与解码公开接口。
/// @param image 输入图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回结果数组；未找到二维码时返回空数组，输入无效或读取失败时返回 nil。
NSArray<QCQRResult *> *QCQRDecodeAll(CGImageRef image, const QCQROptions *opts, NSError **error) {
    if (image == NULL) {
        if (error) { *error = QCMakeError(QCoreErrorNilImage, @"qore: nil image"); }
        return nil;
    }
    double deadline = QCQRDeadlineFromOptions(opts);
    QCQROptions scratch;
    const QCQROptions *attemptOptions = opts;
    if (!QCQRPrepareAttemptOptions(opts, deadline, &scratch, &attemptOptions)) {
        return @[];
    }
    QCGrayImage *gray = [QCGrayImage imageFromCGImage:image mode:QCChannelLuma];
    NSArray<QCQRResult *> *res = QCQRDecodeAllGray(gray, attemptOptions, error);
    if (res.count > 0) { return res; }
    if (opts == NULL || opts->effort != QCDetectorEffortFast) {
        QCChannelMode modes[3] = { QCChannelRed, QCChannelGreen, QCChannelBlue };
        for (int i = 0; i < 3; i++) {
            if (!QCQRPrepareAttemptOptions(opts, deadline, &scratch, &attemptOptions)) { break; }
            QCGrayImage *channel = [QCGrayImage imageFromCGImage:image mode:modes[i]];
            if (channel == nil || channel.width <= 0) { continue; }
            NSArray<QCQRResult *> *r = QCQRDecodeAllGray(channel, attemptOptions, NULL);
            if (r.count > 0) {
                if (error) { *error = nil; }
                return r;
            }
        }
    }
    return res;
}

/// QCQRDecodeFile：二维码检测与解码公开接口。
/// @param path 文件路径。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回结果数组；未找到二维码时返回空数组，输入无效或读取失败时返回 nil。
NSArray<QCQRResult *> *QCQRDecodeFile(NSString *path, const QCQROptions *opts, NSError **error) {
    double deadline = QCQRDeadlineFromOptions(opts);
    // 非 Fast 档需要保留通道源，亮度失败后按需提取 R/G/B；Fast 档保持单通道快速路径。
    BOOL useChannelFallback = (opts == NULL || opts->effort != QCDetectorEffortFast);
    NSError *readErr = nil;
    QCGrayChannelSource *channelSource = nil;
    QCGrayImage *gray = nil;
    if (useChannelFallback) {
        // 只解码文件一次，先提取亮度通道；仅在亮度失败时按需提取 R/G/B 单通道兜底。
        channelSource = QCGrayChannelSourceReadFile(path, YES, &readErr);
        if (channelSource != nil) {
            gray = [channelSource grayImageForChannel:QCChannelLuma error:&readErr];
        }
    } else {
        gray = QCGrayImageReadFileWithOrientation(path, &readErr);
    }
    if (gray == nil) {
        if (error) { *error = readErr; }
        return nil;
    }
    QCQROptions scratch;
    const QCQROptions *attemptOptions = opts;
    if (!QCQRPrepareAttemptOptions(opts, deadline, &scratch, &attemptOptions)) {
        return @[];
    }
    NSArray<QCQRResult *> *res = QCQRDecodeAllGray(gray, attemptOptions, error);
    if (res.count == 0 && useChannelFallback && channelSource != nil) {
        QCChannelMode fallbackModes[3] = { QCChannelRed, QCChannelGreen, QCChannelBlue };
        for (int i = 0; i < 3; i++) {
            if (!QCQRPrepareAttemptOptions(opts, deadline, &scratch, &attemptOptions)) { break; }
            QCGrayImage *channel = [channelSource grayImageForChannel:fallbackModes[i] error:NULL];
            if (channel == nil || channel.width <= 0) { continue; }
            NSArray<QCQRResult *> *r = QCQRDecodeAllGray(channel, attemptOptions, NULL);
            if (r.count > 0) {
                if (error) { *error = nil; }
                return r;
            }
        }
    }
    return res;
}

/// QCQRDecodeRawFile：二维码检测与解码公开接口。
/// @param path 文件路径。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回结果数组；未找到二维码时返回空数组，输入无效或读取失败时返回 nil。
NSArray<QCQRResult *> *QCQRDecodeRawFile(NSString *path, const QCQROptions *opts, NSError **error) {
    double deadline = QCQRDeadlineFromOptions(opts);
    BOOL useChannelFallback = (opts == NULL || opts->effort != QCDetectorEffortFast);
    QCGrayChannelSource *channelSource = nil;
    QCGrayImage *gray = nil;
    if (useChannelFallback) {
        channelSource = QCGrayChannelSourceReadFile(path, NO, error);
        if (channelSource != nil) {
            gray = [channelSource grayImageForChannel:QCChannelLuma error:error];
        }
    } else {
        gray = QCGrayImageReadFileRaw(path, QCChannelLuma, error);
    }
    if (gray == nil) {
        return nil;
    }
    QCQROptions scratch;
    const QCQROptions *attemptOptions = opts;
    if (!QCQRPrepareAttemptOptions(opts, deadline, &scratch, &attemptOptions)) {
        return @[];
    }
    NSArray<QCQRResult *> *res = QCQRDecodeAllGray(gray, attemptOptions, error);
    if (res.count == 0 && useChannelFallback && channelSource != nil) {
        QCChannelMode fallbackModes[3] = { QCChannelRed, QCChannelGreen, QCChannelBlue };
        for (int i = 0; i < 3; i++) {
            if (!QCQRPrepareAttemptOptions(opts, deadline, &scratch, &attemptOptions)) { break; }
            QCGrayImage *channel = [channelSource grayImageForChannel:fallbackModes[i] error:NULL];
            if (channel == nil || channel.width <= 0) { continue; }
            NSArray<QCQRResult *> *r = QCQRDecodeAllGray(channel, attemptOptions, NULL);
            if (r.count > 0) {
                if (error) { *error = nil; }
                return r;
            }
        }
    }
    return res;
}