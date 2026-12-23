//
//  QC1DEncode.m
//  QcoreScanKit
//
//  一维码图片生成实现：将文本编码为条空模块序列并渲染为灰度 CGImage / PNG。
//  支持 EAN-13 / UPC-A / Code 128 / Code 39 / ITF / Codabar，不依赖 QR 核心。
//

#import "QC1D.h"
#import "QC1DEAN.h"
#import "QC1DCode128.h"
#import "QC1DCode39.h"
#import "QC1DITF.h"
#import "QC1DCodabar.h"
#import <ImageIO/ImageIO.h>
#import <limits.h>
#import <stdlib.h>
#import <string.h>

/// 单张生成图片允许的最大像素边长，避免异常参数导致超大内存分配。
static const int QC1DGenerateMaxPixelEdge = 16384;

/// 一维码模块位图缓冲；1 表示黑模块，0 表示白模块。
typedef struct {
    uint8_t *bits;   ///< 模块序列。
    size_t length;   ///< 当前模块数。
    size_t capacity; ///< 容量。
} QC1DEncodeBuffer;

/// 构造一维码生成错误。
/// @param code 错误码。
/// @param message 错误描述。
/// @return 返回 NSError 对象。
static NSError *QC1DEncodeError(QC1DErrorCode code, NSString *message) {
    return [NSError errorWithDomain:QC1DErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

/// 释放模块位图缓冲。
/// @param buffer 待释放缓冲。
static void QC1DEncodeBufferFree(QC1DEncodeBuffer *buffer) {
    if (!buffer) {
        return;
    }
    free(buffer->bits);
    buffer->bits = NULL;
    buffer->length = 0;
    buffer->capacity = 0;
}

/// 确保缓冲至少可再写入额外模块数。
/// @param buffer 模块缓冲。
/// @param extra 需要追加的模块数。
/// @return 扩容成功返回 YES。
static BOOL QC1DEncodeBufferReserve(QC1DEncodeBuffer *buffer, size_t extra) {
    if (!buffer) {
        return NO;
    }
    if (extra > SIZE_MAX - buffer->length) {
        return NO;
    }
    size_t required = buffer->length + extra;
    if (required <= buffer->capacity) {
        return YES;
    }
    size_t capacity = buffer->capacity > 0 ? buffer->capacity : 128;
    while (capacity < required) {
        if (capacity > SIZE_MAX / 2) {
            capacity = required;
            break;
        }
        capacity *= 2;
    }
    uint8_t *next = (uint8_t *)realloc(buffer->bits, capacity * sizeof(uint8_t));
    if (!next) {
        return NO;
    }
    buffer->bits = next;
    buffer->capacity = capacity;
    return YES;
}

/// 追加一段连续模块。
/// @param buffer 模块缓冲。
/// @param width 模块宽度（模块数）。
/// @param black 是否为黑色模块。
/// @return 成功返回 YES。
static BOOL QC1DEncodeAppendRun(QC1DEncodeBuffer *buffer, int width, BOOL black) {
    if (width <= 0) {
        return NO;
    }
    if (!QC1DEncodeBufferReserve(buffer, (size_t)width)) {
        return NO;
    }
    memset(buffer->bits + buffer->length, black ? 1 : 0, (size_t)width);
    buffer->length += (size_t)width;
    return YES;
}

/// 按条空宽度数组追加模块，条空交替且第 0 段为 bar。
/// @param buffer 模块缓冲。
/// @param widths 各段宽度（模块数）。
/// @param count 段数。
/// @param black 起始段是否为黑条；返回时更新为下一段颜色。
/// @return 成功返回 YES。
static BOOL QC1DEncodeAppendWidths(QC1DEncodeBuffer *buffer, const int *widths,
                                   int count, BOOL *black) {
    if (!buffer || !widths || !black || count <= 0) {
        return NO;
    }
    for (int i = 0; i < count; i++) {
        if (!QC1DEncodeAppendRun(buffer, widths[i], *black)) {
            return NO;
        }
        *black = !*black;
    }
    return YES;
}

/// 按 Code 128 等模板字符串追加模块，每个字符表示对应段的模块宽度。
/// @param buffer 模块缓冲。
/// @param pattern 模板字符串。
/// @param black 起始段是否为黑条；返回时更新为下一段颜色。
/// @return 成功返回 YES。
static BOOL QC1DEncodeAppendPattern(QC1DEncodeBuffer *buffer, const char *pattern, BOOL *black) {
    if (!buffer || !pattern || !black) {
        return NO;
    }
    for (size_t i = 0; pattern[i] != '\0'; i++) {
        int width = pattern[i] - '0';
        if (width <= 0 || !QC1DEncodeAppendRun(buffer, width, *black)) {
            return NO;
        }
        *black = !*black;
    }
    return YES;
}

/// 判断字符串是否为指定长度的纯数字 ASCII 文本。
/// @param text 输入文本。
/// @param minLength 最小长度。
/// @param maxLength 最大长度。
/// @param outLength 输出文本长度。
/// @return 合法返回 YES。
static BOOL QC1DEncodeValidateDigits(NSString *text, NSUInteger minLength, NSUInteger maxLength,
                                     NSUInteger *outLength) {
    if (![text isKindOfClass:[NSString class]] || text.length < minLength || text.length > maxLength) {
        return NO;
    }
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar ch = [text characterAtIndex:i];
        if (ch < '0' || ch > '9') {
            return NO;
        }
    }
    if (outLength) {
        *outLength = text.length;
    }
    return YES;
}

/// 将 ASCII 文本复制到 C 字符缓冲。
/// @param text 输入文本。
/// @param buffer 输出缓冲。
/// @param capacity 输出容量。
/// @return 成功返回 YES。
static BOOL QC1DEncodeCopyASCII(NSString *text, char *buffer, size_t capacity) {
    if (!text || !buffer || capacity == 0) {
        return NO;
    }
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar ch = [text characterAtIndex:i];
        if (ch > 0x7F || i + 1 >= capacity) {
            return NO;
        }
        buffer[i] = (char)ch;
    }
    buffer[text.length] = '\0';
    return YES;
}

/// 计算 EAN-13 校验位（输入前 12 位数字）。
/// @param digits 前 12 位数字字符。
/// @return 返回校验位 0..9。
static int QC1DEncodeEAN13CheckDigit(const char *digits) {
    int sum = 0;
    for (int i = 0; i < 12; i++) {
        sum += (digits[i] - '0') * ((i % 2 == 0) ? 1 : 3);
    }
    return (10 - (sum % 10)) % 10;
}

/// 计算 UPC-A 校验位（输入前 11 位数字）。
/// @param digits 前 11 位数字字符。
/// @return 返回校验位 0..9。
static int QC1DEncodeUPCACheckDigit(const char *digits) {
    int sum = 0;
    for (int i = 0; i < 11; i++) {
        sum += (digits[i] - '0') * ((i % 2 == 0) ? 3 : 1);
    }
    return (10 - (sum % 10)) % 10;
}

/// 计算 ITF-14 / GTIN-14 校验位（输入前 13 位数字）。
/// @param digits 前 13 位数字字符。
/// @return 返回校验位 0..9。
static int QC1DEncodeITF14CheckDigit(const char *digits) {
    int sum = 0;
    for (int i = 0; i < 13; i++) {
        sum += (digits[i] - '0') * ((i % 2 == 0) ? 3 : 1);
    }
    return (10 - (sum % 10)) % 10;
}

/// 编码 EAN-13 / UPC-A 为 95 模块序列。
/// @param text 输入数字文本。
/// @param isUPC 是否为 UPC-A。
/// @param buffer 输出模块缓冲。
/// @param error 错误输出。
/// @return 成功返回 YES。
static BOOL QC1DEncodeEAN(NSString *text, BOOL isUPC, QC1DEncodeBuffer *buffer, NSError **error) {
    char digits[14] = {0};
    if (isUPC) {
        NSUInteger length = 0;
        if (!QC1DEncodeValidateDigits(text, 11, 12, &length)) {
            if (error) {
                *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                         @"UPC-A 生成失败：文本必须为 11 或 12 位数字。");
            }
            return NO;
        }
        char upc[13] = {0};
        for (NSUInteger i = 0; i < length; i++) {
            upc[i] = (char)[text characterAtIndex:i];
        }
        if (length == 11) {
            upc[11] = (char)('0' + QC1DEncodeUPCACheckDigit(upc));
            upc[12] = '\0';
        } else {
            upc[12] = '\0';
            int expected = QC1DEncodeUPCACheckDigit(upc);
            if (upc[11] - '0' != expected) {
                if (error) {
                    *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                             @"UPC-A 生成失败：12 位文本校验位不正确。");
                }
                return NO;
            }
        }
        // UPC-A 等价于首位为 0 的 EAN-13 编码。
        digits[0] = '0';
        memcpy(digits + 1, upc, 12);
        digits[13] = '\0';
    } else {
        NSUInteger length = 0;
        if (!QC1DEncodeValidateDigits(text, 12, 13, &length)) {
            if (error) {
                *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                         @"EAN-13 生成失败：文本必须为 12 或 13 位数字。");
            }
            return NO;
        }
        for (NSUInteger i = 0; i < length; i++) {
            digits[i] = (char)[text characterAtIndex:i];
        }
        if (length == 12) {
            digits[12] = (char)('0' + QC1DEncodeEAN13CheckDigit(digits));
            digits[13] = '\0';
        } else {
            digits[13] = '\0';
            if (digits[12] - '0' != QC1DEncodeEAN13CheckDigit(digits)) {
                if (error) {
                    *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                             @"EAN-13 生成失败：13 位文本校验位不正确。");
                }
                return NO;
            }
        }
    }

    if (!QC1DEncodeBufferReserve(buffer, 95)) {
        return NO;
    }
    BOOL black = YES;
    static const int startGuard[3] = {1, 1, 1};
    static const int middleGuard[5] = {1, 1, 1, 1, 1};
    static const int endGuard[3] = {1, 1, 1};
    if (!QC1DEncodeAppendWidths(buffer, startGuard, 3, &black)) {
        return NO;
    }
    int firstDigit = (int)digits[0] - (int)'0';
    if (firstDigit < 0 || firstDigit > 9) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                     @"EAN-13 生成失败：首位数字非法。");
        }
        return NO;
    }
    const char *parity = QC1DEANParityPatterns[firstDigit];
    for (int i = 0; i < 6; i++) {
        int digit = digits[1 + i] - '0';
        const int *widths = parity[i] == 'G' ? QC1DEANGWidths[digit] : QC1DEANLWidths[digit];
        if (!QC1DEncodeAppendWidths(buffer, widths, 4, &black)) {
            return NO;
        }
    }
    if (!QC1DEncodeAppendWidths(buffer, middleGuard, 5, &black)) {
        return NO;
    }
    for (int i = 0; i < 6; i++) {
        int digit = digits[7 + i] - '0';
        if (!QC1DEncodeAppendWidths(buffer, QC1DEANLWidths[digit], 4, &black)) {
            return NO;
        }
    }
    if (!QC1DEncodeAppendWidths(buffer, endGuard, 3, &black)) {
        return NO;
    }
    return buffer->length == 95;
}

/// 编码 Code 128（Start B + 数据 + 校验 + Stop）模块序列。
/// @param text 输入文本。
/// @param buffer 输出模块缓冲。
/// @param error 错误输出。
/// @return 成功返回 YES。
static BOOL QC1DEncodeCode128(NSString *text, QC1DEncodeBuffer *buffer, NSError **error) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                     @"Code 128 生成失败：文本不能为空。");
        }
        return NO;
    }
    if (text.length > 160) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorEncodeTooLong,
                                     @"Code 128 生成失败：文本长度不能超过 160 个字符。");
        }
        return NO;
    }
    if (!QC1DEncodeBufferReserve(buffer, 2048)) {
        return NO;
    }
    BOOL black = YES;
    if (!QC1DEncodeAppendPattern(buffer, QC1DCode128Patterns[104], &black)) {
        return NO;
    }
    int checksum = 104;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar ch = [text characterAtIndex:i];
        if (ch < 0x20 || ch > 0x7E) {
            if (error) {
                *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                         @"Code 128 生成失败：仅支持 ASCII 0x20..0x7E 可打印字符。");
            }
            return NO;
        }
        int value = (int)ch - 32;
        checksum = (checksum + value * (int)(i + 1)) % 103;
        if (!QC1DEncodeAppendPattern(buffer, QC1DCode128Patterns[value], &black)) {
            return NO;
        }
    }
    if (!QC1DEncodeAppendPattern(buffer, QC1DCode128Patterns[checksum], &black) ||
        !QC1DEncodeAppendPattern(buffer, QC1DCode128Patterns[106], &black)) {
        return NO;
    }
    return YES;
}

/// 编码 Code 39（起止符 * + 数据 + 终止符 *）模块序列。
/// @param text 输入文本。
/// @param buffer 输出模块缓冲。
/// @param error 错误输出。
/// @return 成功返回 YES。
static BOOL QC1DEncodeCode39(NSString *text, QC1DEncodeBuffer *buffer, NSError **error) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                     @"Code 39 生成失败：文本不能为空。");
        }
        return NO;
    }
    if (text.length > 100) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorEncodeTooLong,
                                     @"Code 39 生成失败：文本长度不能超过 100 个字符。");
        }
        return NO;
    }
    NSString *upper = [text uppercaseString];
    char chars[101] = {0};
    if (!QC1DEncodeCopyASCII(upper, chars, sizeof(chars))) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                     @"Code 39 生成失败：仅支持标准 43 字符集合。");
        }
        return NO;
    }
    if (!QC1DEncodeBufferReserve(buffer, 4096)) {
        return NO;
    }
    BOOL black = YES;
    int asterisk = QC1D_CODE39_ASTERISK;
    for (int pass = 0; pass < 2; pass++) {
        size_t total = pass == 0 ? 1 : text.length;
        for (size_t n = 0; n < total; n++) {
            int mask = asterisk;
            if (pass == 1) {
                const char *found = strchr(QC1DCode39Alphabet, chars[n]);
                if (!found || chars[n] == '\0') {
                    if (error) {
                        *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                                 @"Code 39 生成失败：包含不支持的字符。");
                    }
                    return NO;
                }
                int index = (int)(found - QC1DCode39Alphabet);
                mask = QC1DCode39Encodings[index];
            }
            for (int i = 0; i < 9; i++) {
                BOOL wide = ((mask >> (8 - i)) & 1) != 0;
                if (!QC1DEncodeAppendRun(buffer, wide ? 3 : 1, black)) {
                    return NO;
                }
                black = !black;
            }
            // 字符之间与起始符后使用 1 模块窄空白间隔。
            if (!QC1DEncodeAppendRun(buffer, 1, NO)) {
                return NO;
            }
            black = YES;
        }
        if (pass == 1) {
            for (int i = 0; i < 9; i++) {
                BOOL wide = ((asterisk >> (8 - i)) & 1) != 0;
                if (!QC1DEncodeAppendRun(buffer, wide ? 3 : 1, black)) {
                    return NO;
                }
                black = !black;
            }
        }
    }
    return YES;
}

/// 编码 ITF / ITF-14 模块序列。
/// @param text 输入数字文本。
/// @param buffer 输出模块缓冲。
/// @param error 错误输出。
/// @return 成功返回 YES。
static BOOL QC1DEncodeITF(NSString *text, QC1DEncodeBuffer *buffer, NSError **error) {
    NSUInteger length = 0;
    if (!QC1DEncodeValidateDigits(text, 4, 120, &length)) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                     @"ITF 生成失败：文本必须为 4 到 120 位数字。");
        }
        return NO;
    }
    char digits[122] = {0};
    for (NSUInteger i = 0; i < length; i++) {
        digits[i] = (char)[text characterAtIndex:i];
    }
    if (length == 13) {
        digits[13] = (char)('0' + QC1DEncodeITF14CheckDigit(digits));
        length = 14;
        digits[14] = '\0';
    } else if (length == 14) {
        if (digits[13] - '0' != QC1DEncodeITF14CheckDigit(digits)) {
            if (error) {
                *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                         @"ITF 生成失败：14 位 ITF-14 校验位不正确。");
            }
            return NO;
        }
    } else if ((length % 2) != 0) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                     @"ITF 生成失败：通用 ITF 文本必须为偶数位数字。");
        }
        return NO;
    }
    if (!QC1DEncodeBufferReserve(buffer, 2048)) {
        return NO;
    }
    BOOL black = YES;
    // 起始符：narrow bar, narrow space, narrow bar, narrow space。
    static const int startPattern[4] = {1, 1, 1, 1};
    if (!QC1DEncodeAppendWidths(buffer, startPattern, 4, &black)) {
        return NO;
    }
    for (NSUInteger i = 0; i < length; i += 2) {
        int first = digits[i] - '0';
        int second = digits[i + 1] - '0';
        int firstPattern = QC1DITFDigitPatterns[first];
        int secondPattern = QC1DITFDigitPatterns[second];
        for (int j = 0; j < 5; j++) {
            int barWidth = ((firstPattern >> (4 - j)) & 1) ? 3 : 1;
            int spaceWidth = ((secondPattern >> (4 - j)) & 1) ? 3 : 1;
            if (!QC1DEncodeAppendRun(buffer, barWidth, black)) {
                return NO;
            }
            black = !black;
            if (!QC1DEncodeAppendRun(buffer, spaceWidth, black)) {
                return NO;
            }
            black = !black;
        }
    }
    // 终止符：wide bar, narrow space, narrow bar。
    static const int stopPattern[3] = {3, 1, 1};
    if (!QC1DEncodeAppendWidths(buffer, stopPattern, 3, &black)) {
        return NO;
    }
    return YES;
}

/// 编码 Codabar 模块序列。
/// @param text 输入文本。
/// @param buffer 输出模块缓冲。
/// @param error 错误输出。
/// @return 成功返回 YES。
static BOOL QC1DEncodeCodabar(NSString *text, QC1DEncodeBuffer *buffer, NSError **error) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                     @"Codabar 生成失败：文本不能为空。");
        }
        return NO;
    }
    NSString *work = text;
    char start = 'A';
    char stop = 'A';
    if (text.length >= 2) {
        unichar first = [text characterAtIndex:0];
        unichar last = [text characterAtIndex:text.length - 1];
        BOOL firstGuard = (first >= 'A' && first <= 'D');
        BOOL lastGuard = (last >= 'A' && last <= 'D');
        if (firstGuard || lastGuard) {
            if (!(firstGuard && lastGuard) || text.length < 3) {
                if (error) {
                    *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                             @"Codabar 生成失败：起止符必须成对出现且中间包含数据。");
                }
                return NO;
            }
            start = (char)first;
            stop = (char)last;
            work = [text substringWithRange:NSMakeRange(1, text.length - 2)];
        }
    }
    if (work.length == 0 || work.length > 120) {
        if (error) {
            *error = QC1DEncodeError(work.length > 120 ? QC1DErrorEncodeTooLong : QC1DErrorEncodeInvalidText,
                                     @"Codabar 生成失败：数据长度必须为 1 到 120 个字符。");
        }
        return NO;
    }
    char chars[123] = {0};
    if (!QC1DEncodeCopyASCII(work, chars, sizeof(chars))) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                     @"Codabar 生成失败：仅支持 0-9-$:/.+ 数据字符与 A-D 起止符。");
        }
        return NO;
    }
    if (!QC1DEncodeBufferReserve(buffer, 2048)) {
        return NO;
    }
    BOOL black = YES;
    char full[124];
    full[0] = start;
    memcpy(full + 1, chars, work.length);
    full[work.length + 1] = stop;
    full[work.length + 2] = '\0';
    size_t total = work.length + 2;
    for (size_t n = 0; n < total; n++) {
        // 数据字符不允许出现 A-D，起止符仅允许位于首尾。
        const char *found = strchr(QC1DCodabarAlphabet, full[n]);
        if (!found) {
            if (error) {
                *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                         @"Codabar 生成失败：数据中包含不支持的字符或起止符。");
            }
            return NO;
        }
        int index = (int)(found - QC1DCodabarAlphabet);
        if (n > 0 && n + 1 < total && index >= 16) {
            if (error) {
                *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                         @"Codabar 生成失败：数据中间不能包含 A-D 起止符。");
            }
            return NO;
        }
        int mask = QC1DCodabarEncodings[index];
        for (int i = 0; i < 7; i++) {
            BOOL wide = ((mask >> (6 - i)) & 1) != 0;
            if (!QC1DEncodeAppendRun(buffer, wide ? 3 : 1, black)) {
                return NO;
            }
            black = !black;
        }
        if (n + 1 < total) {
            // 字符间 1 模块窄空白间隔。
            if (!QC1DEncodeAppendRun(buffer, 1, NO)) {
                return NO;
            }
            black = YES;
        }
    }
    return YES;
}

/// 将模块位图渲染为带白色静区的 8 位灰度 CGImage。
/// @param buffer 模块位图。
/// @param opts 生成选项。
/// @param error 错误输出。
/// @return 新创建的 CGImageRef；失败返回 NULL。
static CGImageRef QC1DEncodeRenderImage(const QC1DEncodeBuffer *buffer,
                                        const QC1DGenerateOptions *opts,
                                        NSError **error) CF_RETURNS_RETAINED {
    if (!buffer || buffer->length == 0 || buffer->length > (size_t)INT_MAX) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorInvalidArgument, @"一维码生成失败：模块序列无效。");
        }
        return NULL;
    }
    if (buffer->length > (size_t)(INT_MAX / (opts->quietZone * 2 + 1))) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorEncodeTooLong, @"一维码生成失败：输出宽度超出限制。");
        }
        return NULL;
    }
    int totalModules = (int)buffer->length + opts->quietZone * 2;
    if (totalModules <= 0 || totalModules > QC1DGenerateMaxPixelEdge / opts->moduleWidth) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorEncodeTooLong, @"一维码生成失败：输出图片尺寸超出限制。");
        }
        return NULL;
    }
    size_t width = (size_t)totalModules * (size_t)opts->moduleWidth;
    size_t height = (size_t)opts->height;
    if (width == 0 || height == 0 || width > (size_t)QC1DGenerateMaxPixelEdge ||
        height > (size_t)QC1DGenerateMaxPixelEdge) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorInvalidArgument, @"一维码生成失败：输出尺寸超出限制。");
        }
        return NULL;
    }
    if (height > SIZE_MAX / width) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorInvalidArgument, @"一维码生成失败：缓冲区尺寸溢出。");
        }
        return NULL;
    }
    uint8_t *pixels = (uint8_t *)malloc(width * height);
    if (!pixels) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorInvalidArgument, @"一维码生成失败：内存分配失败。");
        }
        return NULL;
    }
    memset(pixels, 255, width * height);
    size_t quietPixels = (size_t)opts->quietZone * (size_t)opts->moduleWidth;
    for (size_t i = 0; i < buffer->length; i++) {
        if (buffer->bits[i] == 0) {
            continue;
        }
        size_t x0 = quietPixels + i * (size_t)opts->moduleWidth;
        for (size_t y = 0; y < height; y++) {
            memset(pixels + y * width + x0, 0, (size_t)opts->moduleWidth);
        }
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(pixels,
                                                 width,
                                                 height,
                                                 8,
                                                 width,
                                                 colorSpace,
                                                 (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(pixels);
        if (error) {
            *error = QC1DEncodeError(QC1DErrorImageWrite, @"一维码生成失败：无法创建位图上下文。");
        }
        return NULL;
    }
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    free(pixels);
    if (!image && error) {
        *error = QC1DEncodeError(QC1DErrorImageWrite, @"一维码生成失败：无法创建 CGImage。");
    }
    return image;
}

/// 生成模块位图；调用方释放 buffer。
/// @param text 输入文本。
/// @param symbology 码制。
/// @param buffer 输出缓冲。
/// @param error 错误输出。
/// @return 成功返回 YES。
static BOOL QC1DEncodeModules(NSString *text, QC1DBarcodeType symbology,
                              QC1DEncodeBuffer *buffer, NSError **error) {
    memset(buffer, 0, sizeof(*buffer));
    switch (symbology) {
        case QC1DBarcodeTypeEAN13:
            return QC1DEncodeEAN(text, NO, buffer, error);
        case QC1DBarcodeTypeUPCA:
            return QC1DEncodeEAN(text, YES, buffer, error);
        case QC1DBarcodeTypeCode128:
            return QC1DEncodeCode128(text, buffer, error);
        case QC1DBarcodeTypeCode39:
            return QC1DEncodeCode39(text, buffer, error);
        case QC1DBarcodeTypeITF:
            return QC1DEncodeITF(text, buffer, error);
        case QC1DBarcodeTypeCodabar:
            return QC1DEncodeCodabar(text, buffer, error);
        default:
            if (error) {
                *error = QC1DEncodeError(QC1DErrorInvalidArgument,
                                         @"一维码生成失败：不支持的码制。");
            }
            return NO;
    }
}

/// 校验并补全生成选项。
/// @param opts 输入选项；可为 NULL。
/// @param outOptions 输出有效选项。
/// @param error 错误输出。
/// @return 参数合法返回 YES。
static BOOL QC1DEncodeResolveOptions(const QC1DGenerateOptions *opts,
                                     QC1DGenerateOptions *outOptions,
                                     NSError **error) {
    QC1DGenerateOptions resolved = opts ? *opts : QC1DGenerateOptionsDefault();
    if (resolved.quietZone < 0 || resolved.quietZone > 64 ||
        resolved.moduleWidth < 1 || resolved.moduleWidth > 16 ||
        resolved.height < 1 || resolved.height > 1024) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorInvalidArgument,
                                     @"一维码生成失败：quietZone 需在 0..64，moduleWidth 需在 1..16，height 需在 1..1024。");
        }
        return NO;
    }
    *outOptions = resolved;
    return YES;
}

QC1DGenerateOptions QC1DGenerateOptionsDefault(void) {
    QC1DGenerateOptions options;
    options.quietZone = 10;
    options.moduleWidth = 2;
    options.height = 80;
    return options;
}

CGImageRef QC1DCreateImage(NSString *text, QC1DBarcodeType symbology,
                           const QC1DGenerateOptions *options, NSError **error) {
    if (error) {
        *error = nil;
    }
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorEncodeInvalidText,
                                     @"一维码生成失败：待编码文本不能为空。");
        }
        return NULL;
    }
    QC1DGenerateOptions resolved;
    if (!QC1DEncodeResolveOptions(options, &resolved, error)) {
        return NULL;
    }
    QC1DEncodeBuffer buffer = {NULL, 0, 0};
    if (!QC1DEncodeModules(text, symbology, &buffer, error)) {
        QC1DEncodeBufferFree(&buffer);
        return NULL;
    }
    CGImageRef image = QC1DEncodeRenderImage(&buffer, &resolved, error);
    QC1DEncodeBufferFree(&buffer);
    return image;
}

NSData *QC1DGeneratePNGData(NSString *text, QC1DBarcodeType symbology,
                            const QC1DGenerateOptions *options, NSError **error) {
    CGImageRef image = QC1DCreateImage(text, symbology, options, error);
    if (!image) {
        return nil;
    }
    NSMutableData *pngData = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)pngData,
                                                                         CFSTR("public.png"),
                                                                         1,
                                                                         NULL);
    if (!destination) {
        CGImageRelease(image);
        if (error) {
            *error = QC1DEncodeError(QC1DErrorImageWrite, @"一维码 PNG 生成失败：无法创建图片输出。");
        }
        return nil;
    }
    CGImageDestinationAddImage(destination, image, NULL);
    BOOL ok = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    CGImageRelease(image);
    if (!ok || pngData.length == 0) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorImageWrite, @"一维码 PNG 生成失败：图片编码失败。");
        }
        return nil;
    }
    return [pngData copy];
}

BOOL QC1DWritePNGDataToFile(NSString *text, QC1DBarcodeType symbology,
                            NSString *filePath, const QC1DGenerateOptions *options, NSError **error) {
    if (error) {
        *error = nil;
    }
    if (![filePath isKindOfClass:[NSString class]] || filePath.length == 0) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorInvalidArgument, @"一维码 PNG 保存失败：文件路径不能为空。");
        }
        return NO;
    }
    NSData *pngData = QC1DGeneratePNGData(text, symbology, options, error);
    if (!pngData) {
        return NO;
    }
    NSError *writeError = nil;
    if (![pngData writeToFile:filePath options:NSDataWritingAtomic error:&writeError]) {
        if (error) {
            *error = QC1DEncodeError(QC1DErrorImageWrite,
                                     writeError.localizedDescription ?: @"一维码 PNG 保存失败：写文件失败。");
        }
        return NO;
    }
    return YES;
}
