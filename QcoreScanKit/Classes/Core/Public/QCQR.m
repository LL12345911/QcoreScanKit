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

NSErrorDomain const QCoreErrorDomain = @"QCoreErrorDomain";

/// QCQROptionsDefault：二维码检测与解码公开接口。
/// @return 返回计算结果结构体。
QCQROptions QCQROptionsDefault(void) {
    QCQROptions o = { YES, NO, 0, NO, QCDetectorEffortBalanced };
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
    QCGrayImage *gray = [QCGrayImage imageFromCGImage:image mode:QCChannelLuma];
    QCQRResult *res = QCQRDecodeGray(gray, opts, error);
    if (res != nil) { return res; }
    // Deep 档下亮度通道可能因彩色反光同时过曝，按红/绿/蓝单通道兜底寻找保留对比的通道。
    if (opts != NULL && opts->effort == QCDetectorEffortDeep) {
        QCChannelMode modes[3] = { QCChannelRed, QCChannelGreen, QCChannelBlue };
        for (int i = 0; i < 3; i++) {
            QCGrayImage *channel = [QCGrayImage imageFromCGImage:image mode:modes[i]];
            if (channel == nil || channel.width <= 0) { continue; }
            QCQRResult *r = QCQRDecodeGray(channel, opts, NULL);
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
    QCGrayImage *gray = [QCGrayImage imageFromCGImage:image mode:QCChannelLuma];
    NSArray<QCQRResult *> *res = QCQRDecodeAllGray(gray, opts, error);
    if (res.count > 0) { return res; }
    if (opts != NULL && opts->effort == QCDetectorEffortDeep) {
        QCChannelMode modes[3] = { QCChannelRed, QCChannelGreen, QCChannelBlue };
        for (int i = 0; i < 3; i++) {
            QCGrayImage *channel = [QCGrayImage imageFromCGImage:image mode:modes[i]];
            if (channel == nil || channel.width <= 0) { continue; }
            NSArray<QCQRResult *> *r = QCQRDecodeAllGray(channel, opts, NULL);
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
    NSError *readErr = nil;
    QCGrayImage *gray = QCGrayImageReadFileWithOrientation(path, &readErr);
    if (gray == nil) {
        if (error) { *error = readErr; }
        return nil;
    }
    NSArray<QCQRResult *> *res = QCQRDecodeAllGray(gray, opts, error);
    if (res.count == 0 && opts != NULL && opts->effort == QCDetectorEffortDeep) {
        QCChannelMode modes[3] = { QCChannelRed, QCChannelGreen, QCChannelBlue };
        for (int i = 0; i < 3; i++) {
            QCGrayImage *channel = QCGrayImageReadFileWithOrientationMode(path, modes[i], NULL);
            if (channel == nil || channel.width <= 0) { continue; }
            NSArray<QCQRResult *> *r = QCQRDecodeAllGray(channel, opts, NULL);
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
    QCGrayImage *gray = QCGrayImageReadFileRaw(path, QCChannelLuma, error);
    if (gray == nil) {
        return nil;
    }
    NSArray<QCQRResult *> *res = QCQRDecodeAllGray(gray, opts, error);
    if (res.count == 0 && opts != NULL && opts->effort == QCDetectorEffortDeep) {
        QCChannelMode modes[3] = { QCChannelRed, QCChannelGreen, QCChannelBlue };
        for (int i = 0; i < 3; i++) {
            QCGrayImage *channel = QCGrayImageReadFileRaw(path, modes[i], NULL);
            if (channel == nil || channel.width <= 0) { continue; }
            NSArray<QCQRResult *> *r = QCQRDecodeAllGray(channel, opts, NULL);
            if (r.count > 0) {
                if (error) { *error = nil; }
                return r;
            }
        }
    }
    return res;
}