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
        case QC1DBarcodeTypeITF: return @"ITF";
        case QC1DBarcodeTypeCodabar: return @"Codabar";
        default: return @"unknown";
    }
}

@implementation QC1DResult

- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *)rawBytes
                   symbology:(QC1DBarcodeType)symbology
                        quad:(QC1DQuad)quad
                 orientation:(double)orientation {
    return [self initWithText:text
                     rawBytes:rawBytes
                    symbology:symbology
                         quad:quad
                  orientation:orientation
                    addonText:nil];
}

- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *)rawBytes
                   symbology:(QC1DBarcodeType)symbology
                        quad:(QC1DQuad)quad
                 orientation:(double)orientation
                   addonText:(NSString *)addonText {
    self = [super init];
    if (self) {
        _text = [text copy] ?: @"";
        _rawBytes = [rawBytes copy];
        _symbology = symbology;
        _quad = quad;
        _orientation = orientation;
        _addonText = [addonText copy];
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
    if (self.addonText.length > 0) {
        dict[@"addon_text"] = self.addonText;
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

#pragma mark - ISBN / ISSN 业务辅助

/// 判断归一化编号是否只包含数字与可选的大写 X 末位。
/// @param code 归一化编号。
/// @param allowXLast 是否允许末位为 X。
/// @return 字符集合合法返回 YES。
static BOOL QC1DBookCodeCharactersValid(NSString *code, BOOL allowXLast) {
    if (code.length == 0) {
        return NO;
    }
    for (NSUInteger i = 0; i < code.length; i++) {
        unichar ch = [code characterAtIndex:i];
        BOOL isDigit = (ch >= '0' && ch <= '9');
        BOOL isLastX = allowXLast && i == code.length - 1 && ch == 'X';
        if (!isDigit && !isLastX) {
            return NO;
        }
    }
    return YES;
}

/// 计算 13 位 EAN/ISBN 的数字校验位。
/// @param digits 前 12 位数字。
/// @return 返回 0..9 校验位。
static int QC1DBookEAN13CheckDigit(const char *digits) {
    int sum = 0;
    for (int i = 0; i < 12; i++) {
        int value = digits[i] - '0';
        sum += value * ((i % 2 == 0) ? 1 : 3);
    }
    return (10 - (sum % 10)) % 10;
}

NSString *QC1DNormalizeBookCode(NSString *code) {
    if (![code isKindOfClass:[NSString class]] || code.length == 0) {
        return nil;
    }
    NSMutableString *normalized = [NSMutableString stringWithCapacity:code.length];
    NSCharacterSet *separators = [NSCharacterSet characterSetWithCharactersInString:@"- \t\r\n"];
    for (NSUInteger i = 0; i < code.length; i++) {
        unichar ch = [code characterAtIndex:i];
        if ([separators characterIsMember:ch]) {
            continue;
        }
        if (ch == 'x') {
            ch = 'X';
        }
        if (!((ch >= '0' && ch <= '9') || ch == 'X')) {
            return nil;
        }
        [normalized appendFormat:@"%C", ch];
    }
    return normalized.length > 0 ? [normalized copy] : nil;
}

BOOL QC1DValidateISBN10(NSString *code) {
    NSString *normalized = QC1DNormalizeBookCode(code);
    if (normalized.length != 10 || !QC1DBookCodeCharactersValid(normalized, YES)) {
        return NO;
    }
    int sum = 0;
    for (int i = 0; i < 10; i++) {
        unichar ch = [normalized characterAtIndex:(NSUInteger)i];
        int value = (ch == 'X') ? 10 : (int)(ch - '0');
        sum += value * (10 - i);
    }
    return (sum % 11) == 0;
}

NSString *QC1DConvertISBN10ToISBN13(NSString *isbn10) {
    NSString *normalized = QC1DNormalizeBookCode(isbn10);
    if (!QC1DValidateISBN10(normalized)) {
        return nil;
    }
    char digits[14];
    digits[0] = '9';
    digits[1] = '7';
    digits[2] = '8';
    for (int i = 0; i < 9; i++) {
        digits[3 + i] = (char)[normalized characterAtIndex:(NSUInteger)i];
    }
    digits[12] = (char)('0' + QC1DBookEAN13CheckDigit(digits));
    digits[13] = '\0';
    return [NSString stringWithUTF8String:digits];
}

BOOL QC1DValidateISBN13(NSString *code) {
    NSString *normalized = QC1DNormalizeBookCode(code);
    if (normalized.length != 13 || !QC1DBookCodeCharactersValid(normalized, NO)) {
        return NO;
    }
    const char *digits = normalized.UTF8String;
    if (!digits) {
        return NO;
    }
    if (!((digits[0] == '9' && digits[1] == '7' && (digits[2] == '8' || digits[2] == '9')))) {
        return NO;
    }
    return digits[12] - '0' == QC1DBookEAN13CheckDigit(digits);
}

BOOL QC1DValidateISSN(NSString *code) {
    NSString *normalized = QC1DNormalizeBookCode(code);
    if (normalized.length != 8 || !QC1DBookCodeCharactersValid(normalized, YES)) {
        return NO;
    }
    int sum = 0;
    for (int i = 0; i < 8; i++) {
        unichar ch = [normalized characterAtIndex:(NSUInteger)i];
        if (i == 7 && ch == 'X') {
            sum += 10;
        } else {
            sum += (int)(ch - '0') * (8 - i);
        }
    }
    return (sum % 11) == 0;
}

QC1DBookCodeKind QC1DClassifyBookCode(NSString *code) {
    NSString *normalized = QC1DNormalizeBookCode(code);
    if (normalized.length == 10 && QC1DValidateISBN10(normalized)) {
        return QC1DBookCodeKindISBN10;
    }
    if (normalized.length == 13 && QC1DValidateISBN13(normalized)) {
        return QC1DBookCodeKindISBN13;
    }
    if (normalized.length == 8 && QC1DValidateISSN(normalized)) {
        return QC1DBookCodeKindISSN;
    }
    return QC1DBookCodeKindUnknown;
}

NSString *QC1DISSNFromEAN13(NSString *ean13) {
    NSString *normalized = QC1DNormalizeBookCode(ean13);
    if (normalized.length != 13 || !QC1DBookCodeCharactersValid(normalized, NO)) {
        return nil;
    }
    const char *digits = normalized.UTF8String;
    if (!digits) {
        return nil;
    }
    if (!(digits[0] == '9' && digits[1] == '7' && digits[2] == '7')) {
        return nil;
    }
    if (digits[12] - '0' != QC1DBookEAN13CheckDigit(digits)) {
        return nil;
    }
    int sum = 0;
    for (int i = 0; i < 7; i++) {
        sum += (digits[3 + i] - '0') * (8 - i);
    }
    int check = 11 - (sum % 11);
    if (check == 11) {
        check = 0;
    }
    char issn[10];
    for (int i = 0; i < 7; i++) {
        issn[i] = digits[3 + i];
    }
    issn[7] = (check == 10) ? 'X' : (char)('0' + check);
    issn[8] = '\0';
    return [NSString stringWithUTF8String:issn];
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
        mask = (unsigned int)QC1DBarcodeTypeMaskAll;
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
        NSString *addonText = item->addonText[0] != '\0'
            ? [NSString stringWithUTF8String:item->addonText]
            : nil;
        QC1DResult *result = [[QC1DResult alloc] initWithText:text
                                                     rawBytes:rawBytes
                                                    symbology:(QC1DBarcodeType)item->type
                                                         quad:quad
                                                  orientation:item->orientation
                                                    addonText:addonText];
        [results addObject:result];
    }
    return results;
}