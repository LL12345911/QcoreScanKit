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

QCQROptions QCQROptionsDefault(void) {
    QCQROptions o = { YES, NO, 0, NO };
    return o;
}

static NSError *QCMakeError(QCoreErrorCode code, NSString *message) {
    return [NSError errorWithDomain:QCoreErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

@implementation QCQRResult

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

- (QCQRPoint)pointAtIndex:(NSInteger)index {
    if (index < 0 || index > 3) {
        return (QCQRPoint){ 0, 0 };
    }
    QCPoint p = _quad.p[index];
    return (QCQRPoint){ p.x, p.y };
}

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
    return d;
}

static QCQRResult *QCQRConvert(QCDetectorResult *r) {
    return [[QCQRResult alloc] initWithText:r.text
                                   rawBytes:r.rawBytes
                                       quad:r.quad
                                    version:r.version
                                    ecLevel:r.ecLevel
                                orientation:r.orientation
                                    decoded:r.decoded];
}

static NSArray<QCQRResult *> *QCQRConvertAll(NSArray<QCDetectorResult *> *in) {
    NSMutableArray<QCQRResult *> *out = [NSMutableArray arrayWithCapacity:in.count];
    for (QCDetectorResult *r in in) {
        [out addObject:QCQRConvert(r)];
    }
    return out;
}

#pragma mark - 公开入口

QCQRResult *QCQRDecodeGray(QCGrayImage *gray, const QCQROptions *opts, NSError **error) {
    if (gray == nil) {
        if (error) { *error = QCMakeError(QCoreErrorNilImage, @"qore: nil image"); }
        return nil;
    }
    QCDetectorOptions dOpts = QCQRToDetectorOptions(opts, NO);
    if (opts == NULL) {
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

NSArray<QCQRResult *> *QCQRDecodeAllGray(QCGrayImage *gray, const QCQROptions *opts, NSError **error) {
    if (gray == nil) {
        if (error) { *error = QCMakeError(QCoreErrorNilImage, @"qore: nil image"); }
        return nil;
    }
    QCDetectorOptions dOpts = QCQRToDetectorOptions(opts, YES);
    return QCQRConvertAll(QCDetectAndDecodeGray(gray, dOpts));
}

QCQRResult *QCQRDecode(CGImageRef image, const QCQROptions *opts, NSError **error) {
    if (image == NULL) {
        if (error) { *error = QCMakeError(QCoreErrorNilImage, @"qore: nil image"); }
        return nil;
    }
    QCGrayImage *gray = [QCGrayImage imageFromCGImage:image mode:QCChannelLuma];
    return QCQRDecodeGray(gray, opts, error);
}

NSArray<QCQRResult *> *QCQRDecodeAll(CGImageRef image, const QCQROptions *opts, NSError **error) {
    if (image == NULL) {
        if (error) { *error = QCMakeError(QCoreErrorNilImage, @"qore: nil image"); }
        return nil;
    }
    QCGrayImage *gray = [QCGrayImage imageFromCGImage:image mode:QCChannelLuma];
    return QCQRDecodeAllGray(gray, opts, error);
}

NSArray<QCQRResult *> *QCQRDecodeFile(NSString *path, const QCQROptions *opts, NSError **error) {
    QCGrayImage *gray = QCGrayImageReadFileWithOrientation(path, error);
    if (gray == nil) {
        return nil;
    }
    return QCQRDecodeAllGray(gray, opts, error);
}

NSArray<QCQRResult *> *QCQRDecodeRawFile(NSString *path, const QCQROptions *opts, NSError **error) {
    QCGrayImage *gray = QCGrayImageReadFileRaw(path, QCChannelLuma, error);
    if (gray == nil) {
        return nil;
    }
    return QCQRDecodeAllGray(gray, opts, error);
}