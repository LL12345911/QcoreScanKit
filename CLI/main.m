//
//  main.m
//  qore CLI
//
//  命令行 QR 解码工具，等价迁移自 Go 版 cmd/qore/main.go。
//  支持：-json / -multi / -raw / -unreadable / -batch-stdin，目录递归扫描。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "QCQR.h"
#import "QCBlindWatermark.h"
#import "QCBlindWatermarkAttack.h"
#import "QCBlindWatermarkRecovery.h"

#pragma mark - JSON 输出（字段顺序与 Go encoding/json 保持一致）

static NSString *QCJSONEscape(NSString *s) {
    NSMutableString *out = [NSMutableString stringWithCapacity:s.length + 2];
    [out appendString:@"\""];
    NSUInteger len = s.length;
    unichar *buf = (unichar *)malloc(sizeof(unichar) * (len ? len : 1));
    if (buf == NULL) { [out appendString:@"\""]; return out; }
    [s getCharacters:buf range:NSMakeRange(0, len)];
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = buf[i];
        // 代理对（如 emoji）必须整体输出，避免拆成两个非法 UTF-16 单元。
        if (CFStringIsSurrogateHighCharacter(c) && i + 1 < len &&
            CFStringIsSurrogateLowCharacter(buf[i + 1])) {
            [out appendString:[s substringWithRange:NSMakeRange(i, 2)]];
            i++;
            continue;
        }
        switch (c) {
            case '"': [out appendString:@"\\\""]; break;
            case '\\': [out appendString:@"\\\\"]; break;
            case '\n': [out appendString:@"\\n"]; break;
            case '\r': [out appendString:@"\\r"]; break;
            case '\t': [out appendString:@"\\t"]; break;
            default:
                if (c < 0x20) {
                    [out appendFormat:@"\\u%04x", (unsigned)c];
                } else if (c == '<') {
                    [out appendString:@"\\u003c"];
                } else if (c == '>') {
                    [out appendString:@"\\u003e"];
                } else if (c == '&') {
                    [out appendString:@"\\u0026"];
                } else if (c == 0x2028 || c == 0x2029) {
                    [out appendFormat:@"\\u%04x", (unsigned)c];
                } else {
                    [out appendFormat:@"%C", c];
                }
                break;
        }
    }
    free(buf);
    [out appendString:@"\""];
    return out;
}

/// 按 Go strconv.FormatFloat(x, 'g', -1, 64) 语义输出最短可往返表示。
static NSString *QCJSONFloat(double x) {
    if (isnan(x) || isinf(x)) { return @"0"; }
    if (x == 0) { return signbit(x) ? @"-0" : @"0"; }
    char tmp[64];
    NSString *best = nil;
    for (int prec = 1; prec <= 17; prec++) {
        snprintf(tmp, sizeof(tmp), "%.*g", prec, x);
        if (strtod(tmp, NULL) == x) {
            best = [NSString stringWithUTF8String:tmp];
            break;
        }
    }
    if (best == nil) {
        snprintf(tmp, sizeof(tmp), "%.17g", x);
        best = [NSString stringWithUTF8String:tmp];
    }
    // C %g 输出 "1e-07"，Go 输出 "1e-7"：去掉指数前导零。
    NSRange ePos = [best rangeOfString:@"e"];
    if (ePos.location != NSNotFound) {
        NSString *mant = [best substringToIndex:ePos.location];
        NSString *exp = [best substringFromIndex:ePos.location + 1];
        unichar sign = 0;
        NSUInteger idx = 0;
        if ([exp hasPrefix:@"+"] || [exp hasPrefix:@"-"]) {
            sign = [exp characterAtIndex:0];
            idx = 1;
        }
        while (idx + 1 < exp.length && [exp characterAtIndex:idx] == '0') { idx++; }
        NSMutableString *e = [NSMutableString stringWithString:@"e"];
        if (sign != 0) { [e appendFormat:@"%C", sign]; }
        [e appendString:[exp substringFromIndex:idx]];
        best = [mant stringByAppendingString:e];
    }
    return best;
}

static NSString *QCJSONResult(QCQRResult *r) {
    NSMutableString *s = [NSMutableString string];
    [s appendString:@"{"];
    [s appendFormat:@"\"text\":%@,", QCJSONEscape(r.text ?: @"")];
    if (r.rawBytes.length > 0) {
        [s appendFormat:@"\"raw_bytes\":\"%@\",", [r.rawBytes base64EncodedStringWithOptions:0]];
    }
    [s appendString:@"\"points\":["];
    for (int i = 0; i < 4; i++) {
        QCQRPoint p = [r pointAtIndex:i];
        [s appendFormat:@"{\"x\":%@,\"y\":%@}", QCJSONFloat(p.x), QCJSONFloat(p.y)];
        if (i != 3) { [s appendString:@","]; }
    }
    [s appendString:@"],"];
    if (r.version != 0) {
        [s appendFormat:@"\"version\":%d,", r.version];
    }
    if (r.ecLevel.length > 0) {
        [s appendFormat:@"\"ec_level\":%@,", QCJSONEscape(r.ecLevel)];
    }
    [s appendFormat:@"\"orientation\":%@,", QCJSONFloat(r.orientation)];
    [s appendFormat:@"\"decoded\":%@", r.decoded ? @"true" : @"false"];
    [s appendString:@"}"];
    return s;
}

static NSString *QCJSONOutput(NSString *file, NSArray<QCQRResult *> *results, double elapsedMs,
                              NSString *errorText, BOOL indent) {
    NSMutableString *s = [NSMutableString string];
    [s appendString:indent ? @"{\n  \"file\": " : @"{\"file\":"];
    [s appendString:QCJSONEscape(file)];
    [s appendString:indent ? @",\n  \"results\": " : @",\"results\":"];
    if (results.count == 0) {
        [s appendString:@"[]"];
    } else if (!indent) {
        [s appendString:@"["];
        for (NSUInteger i = 0; i < results.count; i++) {
            if (i > 0) { [s appendString:@","]; }
            [s appendString:QCJSONResult(results[i])];
        }
        [s appendString:@"]"];
    } else {
        [s appendString:@"[\n"];
        for (NSUInteger i = 0; i < results.count; i++) {
            NSString *one = QCJSONResult(results[i]);
            // 将单行结果展开缩进 4 空格
            [s appendString:@"    "];
            [s appendString:one];
            [s appendString:(i + 1 < results.count) ? @",\n" : @"\n"];
        }
        [s appendString:@"  ]"];
    }
    [s appendString:indent ? @",\n  \"elapsed_ms\": " : @",\"elapsed_ms\":"];
    [s appendString:QCJSONFloat(elapsedMs)];
    if (errorText.length > 0) {
        [s appendString:indent ? @",\n  \"error\": " : @",\"error\":"];
        [s appendString:QCJSONEscape(errorText)];
    }
    [s appendString:indent ? @"\n}" : @"}"];
    return s;
}

#pragma mark - 计时

static double QCNowMs(void) {
    return CFAbsoluteTimeGetCurrent() * 1000.0;
}

#pragma mark - 单文件解码

static NSArray<QCQRResult *> *QCDecodeOne(NSString *path, const QCQROptions *opts, BOOL raw,
                                          double *outElapsedMs, NSString **outError) {
    if (raw) {
        NSError *err = nil;
        QCGrayImage *gray = QCGrayImageReadFileRaw(path, QCChannelLuma, &err);
        if (gray == nil) {
            if (outError) {
                *outError = err.localizedDescription ?: [NSString stringWithFormat:@"open %@: failed", path];
            }
            if (outElapsedMs) { *outElapsedMs = 0; }
            return nil;
        }
        double start = QCNowMs();
        NSError *derr = nil;
        NSArray<QCQRResult *> *res = QCQRDecodeAllGray(gray, opts, &derr);
        double elapsed = QCNowMs() - start;
        if (outElapsedMs) { *outElapsedMs = elapsed; }
        if (res == nil) {
            if (outError) { *outError = derr.localizedDescription ?: @"qore: decode failed"; }
        }
        return res;
    }
    double start = QCNowMs();
    NSError *err = nil;
    NSArray<QCQRResult *> *res = QCQRDecodeFile(path, opts, &err);
    double elapsed = QCNowMs() - start;
    if (outElapsedMs) { *outElapsedMs = elapsed; }
    if (res == nil) {
        if (outError) {
            *outError = err.localizedDescription ?: [NSString stringWithFormat:@"open %@: failed", path];
        }
    }
    return res;
}

#pragma mark - 目录遍历

static BOOL QCIsImageExt(NSString *ext) {
    NSString *e = ext.lowercaseString;
    return [e isEqualToString:@"png"] || [e isEqualToString:@"jpg"] ||
           [e isEqualToString:@"jpeg"] || [e isEqualToString:@"gif"];
}

static void QCCollectDir(NSString *dir, NSMutableArray<NSString *> *files) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDirectoryEnumerator<NSString *> *en = [fm enumeratorAtPath:dir];
    for (NSString *rel in en) {
        NSString *full = [dir stringByAppendingPathComponent:rel];
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:full isDirectory:&isDir] && isDir) {
            continue;
        }
        if (QCIsImageExt(full.pathExtension)) {
            [files addObject:full];
        }
    }
}

#pragma mark - main

static void QCPrintErr(NSString *s) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    fwrite(d.bytes, 1, d.length, stderr);
}

static void QCPrintOut(NSString *s) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    fwrite(d.bytes, 1, d.length, stdout);
}

#pragma mark - 盲水印子命令（blind_watermark CLI 迁移）

/// 打印盲水印 CLI 用法。
static void QCWMUsage(void) {
    QCPrintErr(@"usage:\n"
               @"  qore watermark --embed [options] <carrier> <wm> <output>\n"
               @"  qore watermark --extract [options] <image> [--wm-out <path>]\n"
               @"  qore watermark --attack <crop|resize|bright|shelter|salt-pepper|rotate|cut-height|cut-width|screenshot|pad|tile> [options] <input> <output>\n"
               @"  qore watermark --recover-crop [options] <template> <original> <output>\n"
               @"  qore watermark --recover-placement <template> <x1> <y1> <x2> <y2> <origW> <origH> <output>\n"
               @"\n"
               @"common options:\n"
               @"  --wm-mode str|bit|img       Watermark type (default: str)\n"
               @"  --pwd <n>                   password_img, default 1\n"
               @"  --wm-pwd <n>                password_wm, default 1\n"
               @"  --d1 <x> --d2 <x>           SVD quantization steps (default: 36 / 20)\n"
               @"  --fast                      Skip block coefficient shuffling and d2\n"
               @"  --wm_shape <n>              Bit count for str/bit extraction\n"
               @"  --wm-width <n> --wm-height <n>  Watermark image size for img extraction\n"
               @"  --wm-out <path>             Output image for img extraction\n"
               @"  --format png|jpeg --quality <0..1>  Output encoding (default: by extension, quality 0.92)\n"
               @"  --rect x,y,w,h              Normalized region for crop/screenshot\n"
               @"  --scale <x>                 Scale for crop (default 1)\n"
               @"  --ratio <x>                 Ratio for bright/shelter/salt-pepper/cut-height/cut-width/screenshot\n"
               @"  --count <n>                 Block count for shelter\n"
               @"  --seed <n>                  Random seed for shelter/salt-pepper\n"
               @"  --angle <deg>               Rotation angle (positive = counter-clockwise)\n"
               @"  --width <n> --height <n>    Target dimensions for resize/pad/tile\n"
               @"  --min-scale <x> --max-scale <x> --search <n>  Crop search options (0.5 / 2.0 / 200)\n");
}

/// 按输出路径扩展名或显式格式写出图片。
/// @param image 待写出的图片。
/// @param path 输出路径。
/// @param format 显式格式（png/jpeg）；nil 时按扩展名推断。
/// @param quality JPEG 压缩质量（0..1）。
/// @param error 失败时写入错误对象。
/// @return 写出成功返回 YES。
static BOOL QCWMWriteImage(CGImageRef image, NSString *path, NSString *format, double quality, NSError **error) {
    NSString *fmt = format.lowercaseString;
    if (fmt.length == 0) {
        NSString *ext = path.pathExtension.lowercaseString;
        fmt = ([ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"]) ? @"jpeg" : @"png";
    }
    NSString *uti = [fmt isEqualToString:@"jpeg"] ? @"public.jpeg" : @"public.png";
    NSData *data = QCBlindWatermarkEncodeImageData(image, uti, quality, error);
    if (data == nil) {
        return NO;
    }
    return [data writeToFile:path options:NSDataWritingAtomic error:error];
}

/// 将 "x,y,w,h" 解析为 CGRect。
/// @param text 输入字符串。
/// @param outRect 接收解析结果。
/// @return 解析成功且四个数值均有效返回 YES。
static BOOL QCWMParseRect(NSString *text, CGRect *outRect) {
    NSArray<NSString *> *parts = [text componentsSeparatedByString:@","];
    if (parts.count != 4) {
        return NO;
    }
    double v[4];
    for (int i = 0; i < 4; i++) {
        NSScanner *scanner = [NSScanner scannerWithString:parts[i]];
        if (![scanner scanDouble:&v[i]] || !scanner.isAtEnd) {
            return NO;
        }
    }
    if (outRect != NULL) {
        *outRect = CGRectMake(v[0], v[1], v[2], v[3]);
    }
    return YES;
}

/// 读取选项值并校验存在性。
/// @param argv 参数数组。
/// @param count 参数数量。
/// @param index 当前选项下标（读取后自增）。
/// @param outValue 接收选项值。
/// @return 成功返回 YES；缺值返回 NO。
static BOOL QCWMNextValue(const char *const *argv, int count, int *index, NSString **outValue) {
    if (*index + 1 >= count) {
        return NO;
    }
    *index += 1;
    *outValue = [NSString stringWithUTF8String:argv[*index]] ?: @"";
    return YES;
}

/// 盲水印子命令入口。
/// @param argc 子命令参数数量（含 "watermark"）。
/// @param argv 子命令参数数组。
/// @return 进程退出码。
static int QCWatermarkCLI(int argc, const char *const *argv) {
    if (argc < 2) {
        QCWMUsage();
        return 2;
    }
    NSString *mode = nil;
    NSString *wmMode = @"str";
    NSString *format = nil;
    NSString *wmOut = nil;
    NSString *attack = nil;
    NSInteger pwd = 1;
    NSInteger wmPwd = 1;
    double d1 = 36.0;
    double d2 = 20.0;
    BOOL fast = NO;
    NSInteger wmShape = -1;
    NSInteger wmWidth = -1;
    NSInteger wmHeight = -1;
    double quality = 0.92;
    double ratio = -1.0;
    double scale = 1.0;
    double angle = 0.0;
    double minScale = 0.5;
    double maxScale = 2.0;
    NSInteger count = -1;
    NSInteger search = 200;
    NSInteger width = -1;
    NSInteger height = -1;
    uint64_t seed = 1;
    CGRect rect = CGRectZero;
    BOOL hasRect = NO;
    NSMutableArray<NSString *> *args = [NSMutableArray array];

    for (int i = 1; i < argc; i++) {
        NSString *a = [NSString stringWithUTF8String:argv[i]] ?: @"";
        if (![a hasPrefix:@"--"]) {
            [args addObject:a];
            continue;
        }
        NSString *name = [a substringFromIndex:2];
        NSString *inlineVal = nil;
        NSRange eq = [name rangeOfString:@"="];
        if (eq.location != NSNotFound) {
            inlineVal = [name substringFromIndex:eq.location + 1];
            name = [name substringToIndex:eq.location];
        }
        if ([name isEqualToString:@"embed"] || [name isEqualToString:@"extract"]) {
            mode = name;
            continue;
        }
        if ([name isEqualToString:@"recover-crop"] || [name isEqualToString:@"recover-placement"]) {
            mode = name;
            continue;
        }
        if ([name isEqualToString:@"fast"]) {
            fast = YES;
            continue;
        }
        if ([name isEqualToString:@"help"] || [name isEqualToString:@"h"]) {
            QCWMUsage();
            return 0;
        }
        NSString *val = inlineVal;
        if (val == nil && ![name isEqualToString:@"embed"] && ![name isEqualToString:@"extract"] && ![name isEqualToString:@"fast"]) {
            if (!QCWMNextValue(argv, argc, &i, &val)) {
                QCPrintErr([NSString stringWithFormat:@"watermark: option --%@ requires a value\n", name]);
                return 2;
            }
        }
        if ([name isEqualToString:@"wm-mode"]) {
            wmMode = val.lowercaseString;
        } else if ([name isEqualToString:@"pwd"]) {
            pwd = val.integerValue;
        } else if ([name isEqualToString:@"wm-pwd"]) {
            wmPwd = val.integerValue;
        } else if ([name isEqualToString:@"d1"]) {
            d1 = val.doubleValue;
        } else if ([name isEqualToString:@"d2"]) {
            d2 = val.doubleValue;
        } else if ([name isEqualToString:@"wm_shape"]) {
            wmShape = val.integerValue;
        } else if ([name isEqualToString:@"wm-width"]) {
            wmWidth = val.integerValue;
        } else if ([name isEqualToString:@"wm-height"]) {
            wmHeight = val.integerValue;
        } else if ([name isEqualToString:@"wm-out"]) {
            wmOut = val;
        } else if ([name isEqualToString:@"format"]) {
            format = val;
        } else if ([name isEqualToString:@"quality"]) {
            quality = val.doubleValue;
        } else if ([name isEqualToString:@"ratio"]) {
            ratio = val.doubleValue;
        } else if ([name isEqualToString:@"scale"]) {
            scale = val.doubleValue;
        } else if ([name isEqualToString:@"angle"]) {
            angle = val.doubleValue;
        } else if ([name isEqualToString:@"count"]) {
            count = val.integerValue;
        } else if ([name isEqualToString:@"seed"]) {
            seed = strtoull(val.UTF8String, NULL, 10);
        } else if ([name isEqualToString:@"width"]) {
            width = val.integerValue;
        } else if ([name isEqualToString:@"height"]) {
            height = val.integerValue;
        } else if ([name isEqualToString:@"min-scale"]) {
            minScale = val.doubleValue;
        } else if ([name isEqualToString:@"max-scale"]) {
            maxScale = val.doubleValue;
        } else if ([name isEqualToString:@"search"]) {
            search = val.integerValue;
        } else if ([name isEqualToString:@"rect"]) {
            if (!QCWMParseRect(val, &rect)) {
                QCPrintErr(@"watermark: --rect must be x,y,w,h\n");
                return 2;
            }
            hasRect = YES;
        } else if ([name isEqualToString:@"attack"]) {
            attack = val.lowercaseString;
            mode = @"attack";
        } else {
            QCPrintErr([NSString stringWithFormat:@"watermark: unknown option --%@\n", name]);
            return 2;
        }
    }

    NSError *error = nil;
    QCBlindWatermarkOptions opts = QCBlindWatermarkOptionsDefault();
    opts.d1 = d1;
    opts.d2 = d2;
    opts.passwordImage = (uint32_t)pwd;
    opts.passwordWatermark = (uint32_t)wmPwd;
    opts.fastMode = fast;

    if ([mode isEqualToString:@"embed"]) {
        if (args.count != 3) {
            QCWMUsage();
            return 2;
        }
        CGImageRef carrier = QCBlindWatermarkCreateImageWithContentsOfFile(args[0], &error);
        if (carrier == NULL) {
            QCPrintErr([NSString stringWithFormat:@"watermark: read %@ failed: %@\n", args[0], error.localizedDescription ?: @"unknown"]);
            return 1;
        }
        CGImageRef embedded = NULL;
        NSUInteger bitCount = 0;
        if ([wmMode isEqualToString:@"str"]) {
            bitCount = QCBlindWatermarkRawStringBitCount(args[1]);
            embedded = QCBlindWatermarkEmbedRawString(carrier, args[1], &opts, &error);
        } else if ([wmMode isEqualToString:@"bit"]) {
            NSMutableData *bits = [NSMutableData dataWithLength:args[1].length];
            uint8_t *buf = bits.mutableBytes;
            BOOL valid = args[1].length > 0;
            for (NSUInteger i = 0; i < args[1].length; i++) {
                unichar c = [args[1] characterAtIndex:i];
                if (c != '0' && c != '1') {
                    valid = NO;
                    break;
                }
                buf[i] = (c == '1') ? 1 : 0;
            }
            if (!valid) {
                QCPrintErr(@"watermark: bit watermark must be a non-empty 0/1 string\n");
                CGImageRelease(carrier);
                return 2;
            }
            bitCount = bits.length;
            embedded = QCBlindWatermarkEmbedBits(carrier, bits, &opts, &error);
        } else if ([wmMode isEqualToString:@"img"]) {
            CGImageRef wmImage = QCBlindWatermarkCreateImageWithContentsOfFile(args[1], &error);
            if (wmImage == NULL) {
                QCPrintErr([NSString stringWithFormat:@"watermark: read watermark %@ failed: %@\n", args[1], error.localizedDescription ?: @"unknown"]);
                CGImageRelease(carrier);
                return 1;
            }
            bitCount = CGImageGetWidth(wmImage) * CGImageGetHeight(wmImage);
            embedded = QCBlindWatermarkEmbedWatermarkImage(carrier, wmImage, &opts, &error);
            CGImageRelease(wmImage);
        } else {
            QCPrintErr(@"watermark: --wm-mode must be str, bit or img\n");
            CGImageRelease(carrier);
            return 2;
        }
        CGImageRelease(carrier);
        if (embedded == NULL) {
            QCPrintErr([NSString stringWithFormat:@"watermark: embed failed: %@\n", error.localizedDescription ?: @"unknown"]);
            return 1;
        }
        BOOL ok = QCWMWriteImage(embedded, args[2], format, quality, &error);
        CGImageRelease(embedded);
        if (!ok) {
            QCPrintErr([NSString stringWithFormat:@"watermark: write %@ failed: %@\n", args[2], error.localizedDescription ?: @"unknown"]);
            return 1;
        }
        QCPrintOut([NSString stringWithFormat:@"Embed succeed! to file %@\nPut down watermark size: %lu\n",
                    args[2], (unsigned long)bitCount]);
        return 0;
    }

    if ([mode isEqualToString:@"extract"]) {
        if (args.count != 1) {
            QCWMUsage();
            return 2;
        }
        CGImageRef image = QCBlindWatermarkCreateImageWithContentsOfFile(args[0], &error);
        if (image == NULL) {
            QCPrintErr([NSString stringWithFormat:@"watermark: read %@ failed: %@\n", args[0], error.localizedDescription ?: @"unknown"]);
            return 1;
        }
        if ([wmMode isEqualToString:@"str"]) {
            if (wmShape <= 0) {
                QCPrintErr(@"watermark: --wm_shape is required for str extraction\n");
                CGImageRelease(image);
                return 2;
            }
            NSString *text = QCBlindWatermarkExtractRawString(image, (NSUInteger)wmShape, &opts, &error);
            CGImageRelease(image);
            if (text == nil) {
                QCPrintErr([NSString stringWithFormat:@"watermark: extract failed: %@\n", error.localizedDescription ?: @"unknown"]);
                return 1;
            }
            QCPrintOut([NSString stringWithFormat:@"Extract succeed! watermark is:\n%@\n", text]);
            return 0;
        }
        if ([wmMode isEqualToString:@"bit"]) {
            if (wmShape <= 0) {
                QCPrintErr(@"watermark: --wm_shape is required for bit extraction\n");
                CGImageRelease(image);
                return 2;
            }
            NSData *bits = QCBlindWatermarkExtractRawBits(image, (NSUInteger)wmShape, &opts, &error);
            CGImageRelease(image);
            if (bits == nil) {
                QCPrintErr([NSString stringWithFormat:@"watermark: extract failed: %@\n", error.localizedDescription ?: @"unknown"]);
                return 1;
            }
            NSMutableString *out = [NSMutableString stringWithCapacity:bits.length];
            const uint8_t *buf = bits.bytes;
            for (NSUInteger i = 0; i < bits.length; i++) {
                [out appendString:(buf[i] ? @"1" : @"0")];
            }
            QCPrintOut([NSString stringWithFormat:@"Extract succeed! watermark bits is:\n%@\n", out]);
            return 0;
        }
        if ([wmMode isEqualToString:@"img"]) {
            if (wmWidth <= 0 || wmHeight <= 0) {
                QCPrintErr(@"watermark: --wm-width and --wm-height are required for img extraction\n");
                CGImageRelease(image);
                return 2;
            }
            CGImageRef wm = QCBlindWatermarkExtractWatermarkImage(image, wmWidth, wmHeight, &opts, &error);
            CGImageRelease(image);
            if (wm == NULL) {
                QCPrintErr([NSString stringWithFormat:@"watermark: extract failed: %@\n", error.localizedDescription ?: @"unknown"]);
                return 1;
            }
            NSString *outPath = wmOut ?: ([args[0] stringByDeletingPathExtension].length > 0
                                          ? [[args[0] stringByDeletingPathExtension] stringByAppendingString:@"_wm.png"]
                                          : @"watermark_out.png");
            BOOL ok = QCWMWriteImage(wm, outPath, @"png", 1.0, &error);
            CGImageRelease(wm);
            if (!ok) {
                QCPrintErr([NSString stringWithFormat:@"watermark: write %@ failed: %@\n", outPath, error.localizedDescription ?: @"unknown"]);
                return 1;
            }
            QCPrintOut([NSString stringWithFormat:@"Extract succeed! watermark image saved to %@\n", outPath]);
            return 0;
        }
        QCPrintErr(@"watermark: --wm-mode must be str, bit or img\n");
        CGImageRelease(image);
        return 2;
    }

    if ([mode isEqualToString:@"attack"]) {
        if (attack.length == 0 || args.count != 2) {
            QCWMUsage();
            return 2;
        }
        CGImageRef input = QCBlindWatermarkCreateImageWithContentsOfFile(args[0], &error);
        if (input == NULL) {
            QCPrintErr([NSString stringWithFormat:@"watermark: read %@ failed: %@\n", args[0], error.localizedDescription ?: @"unknown"]);
            return 1;
        }
        CGImageRef output = NULL;
        if ([attack isEqualToString:@"crop"]) {
            if (!hasRect) {
                QCPrintErr(@"watermark: --attack crop requires --rect x,y,w,h\n");
                CGImageRelease(input);
                return 2;
            }
            output = QCBlindWatermarkAttackCrop(input, rect, scale, &error);
        } else if ([attack isEqualToString:@"resize"]) {
            if (width <= 0 || height <= 0) {
                QCPrintErr(@"watermark: --attack resize requires --width and --height\n");
                CGImageRelease(input);
                return 2;
            }
            output = QCBlindWatermarkAttackResize(input, width, height, &error);
        } else if ([attack isEqualToString:@"bright"]) {
            output = QCBlindWatermarkAttackBright(input, ratio, &error);
        } else if ([attack isEqualToString:@"shelter"]) {
            if (count <= 0) {
                QCPrintErr(@"watermark: --attack shelter requires --count\n");
                CGImageRelease(input);
                return 2;
            }
            output = QCBlindWatermarkAttackShelter(input, ratio, count, seed, &error);
        } else if ([attack isEqualToString:@"salt-pepper"]) {
            output = QCBlindWatermarkAttackSaltPepper(input, ratio, seed, &error);
        } else if ([attack isEqualToString:@"rotate"]) {
            output = QCBlindWatermarkAttackRotate(input, angle, &error);
        } else if ([attack isEqualToString:@"cut-height"]) {
            output = QCBlindWatermarkAttackCutHeight(input, ratio, &error);
        } else if ([attack isEqualToString:@"cut-width"]) {
            output = QCBlindWatermarkAttackCutWidth(input, ratio, &error);
        } else if ([attack isEqualToString:@"screenshot"]) {
            if (!hasRect) {
                QCPrintErr(@"watermark: --attack screenshot requires --rect x,y,w,h\n");
                CGImageRelease(input);
                return 2;
            }
            output = QCBlindWatermarkAttackCutScreenshot(input, rect, ratio, &error);
        } else if ([attack isEqualToString:@"pad"]) {
            if (width <= 0 || height <= 0) {
                QCPrintErr(@"watermark: --attack pad requires --width and --height\n");
                CGImageRelease(input);
                return 2;
            }
            output = QCBlindWatermarkAttackPadToSize(input, width, height, &error);
        } else if ([attack isEqualToString:@"tile"]) {
            if (width <= 0 || height <= 0) {
                QCPrintErr(@"watermark: --attack tile requires --width and --height\n");
                CGImageRelease(input);
                return 2;
            }
            output = QCBlindWatermarkAttackTileToSize(input, width, height, &error);
        } else {
            QCPrintErr([NSString stringWithFormat:@"watermark: unknown attack %@\n", attack]);
            CGImageRelease(input);
            return 2;
        }
        CGImageRelease(input);
        if (output == NULL) {
            QCPrintErr([NSString stringWithFormat:@"watermark: attack %@ failed: %@\n", attack, error.localizedDescription ?: @"unknown"]);
            return 1;
        }
        BOOL ok = QCWMWriteImage(output, args[1], format, quality, &error);
        CGImageRelease(output);
        if (!ok) {
            QCPrintErr([NSString stringWithFormat:@"watermark: write %@ failed: %@\n", args[1], error.localizedDescription ?: @"unknown"]);
            return 1;
        }
        QCPrintOut([NSString stringWithFormat:@"Attack %@ succeed! to file %@\n", attack, args[1]]);
        return 0;
    }

    if ([mode isEqualToString:@"recover-crop"]) {
        if (args.count != 3) {
            QCWMUsage();
            return 2;
        }
        CGImageRef original = QCBlindWatermarkCreateImageWithContentsOfFile(args[1], &error);
        CGImageRef template = QCBlindWatermarkCreateImageWithContentsOfFile(args[0], &error);
        if (original == NULL || template == NULL) {
            QCPrintErr([NSString stringWithFormat:@"watermark: read image failed: %@\n", error.localizedDescription ?: @"unknown"]);
            if (original != NULL) { CGImageRelease(original); }
            if (template != NULL) { CGImageRelease(template); }
            return 1;
        }
        QCBlindWatermarkCropSearchOptions searchOpts = QCBlindWatermarkCropSearchOptionsDefault();
        searchOpts.minScale = minScale;
        searchOpts.maxScale = maxScale;
        searchOpts.searchCount = (NSUInteger)(search > 0 ? search : 200);
        QCBlindWatermarkCropMatch *match = QCBlindWatermarkEstimateCropParameters(original, template, &searchOpts, &error);
        if (match == nil) {
            QCPrintErr([NSString stringWithFormat:@"watermark: estimate failed: %@\n", error.localizedDescription ?: @"unknown"]);
            CGImageRelease(original);
            CGImageRelease(template);
            return 1;
        }
        CGImageRef recovered = QCBlindWatermarkRecoverCrop(template, match.cropRect, match.originalSize, &error);
        CGImageRelease(original);
        CGImageRelease(template);
        if (recovered == NULL) {
            QCPrintErr([NSString stringWithFormat:@"watermark: recover failed: %@\n", error.localizedDescription ?: @"unknown"]);
            return 1;
        }
        BOOL ok = QCWMWriteImage(recovered, args[2], format, quality, &error);
        CGImageRelease(recovered);
        if (!ok) {
            QCPrintErr([NSString stringWithFormat:@"watermark: write %@ failed: %@\n", args[2], error.localizedDescription ?: @"unknown"]);
            return 1;
        }
        QCPrintOut([NSString stringWithFormat:@"Recover succeed! to file %@\nx1=%.2f y1=%.2f x2=%.2f y2=%.2f scale=%.4f score=%.4f\n",
                    args[2], CGRectGetMinX(match.cropRect), CGRectGetMinY(match.cropRect),
                    CGRectGetMaxX(match.cropRect), CGRectGetMaxY(match.cropRect), match.scale, match.score]);
        return 0;
    }

    if ([mode isEqualToString:@"recover-placement"]) {
        if (args.count != 8) {
            QCWMUsage();
            return 2;
        }
        CGImageRef template = QCBlindWatermarkCreateImageWithContentsOfFile(args[0], &error);
        if (template == NULL) {
            QCPrintErr([NSString stringWithFormat:@"watermark: read %@ failed: %@\n", args[0], error.localizedDescription ?: @"unknown"]);
            return 1;
        }
        double x1 = args[1].doubleValue;
        double y1 = args[2].doubleValue;
        double x2 = args[3].doubleValue;
        double y2 = args[4].doubleValue;
        double ow = args[5].doubleValue;
        double oh = args[6].doubleValue;
        CGRect cropRect = CGRectMake(x1, y1, x2 - x1, y2 - y1);
        CGImageRef recovered = QCBlindWatermarkRecoverCrop(template, cropRect, CGSizeMake(ow, oh), &error);
        CGImageRelease(template);
        if (recovered == NULL) {
            QCPrintErr([NSString stringWithFormat:@"watermark: recover failed: %@\n", error.localizedDescription ?: @"unknown"]);
            return 1;
        }
        BOOL ok = QCWMWriteImage(recovered, args[7], format, quality, &error);
        CGImageRelease(recovered);
        if (!ok) {
            QCPrintErr([NSString stringWithFormat:@"watermark: write %@ failed: %@\n", args[7], error.localizedDescription ?: @"unknown"]);
            return 1;
        }
        QCPrintOut([NSString stringWithFormat:@"Recover succeed! to file %@\n", args[7]]);
        return 0;
    }

    QCWMUsage();
    return 2;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc >= 2 && strcmp(argv[1], "watermark") == 0) {
            return QCWatermarkCLI(argc - 1, argv + 1);
        }
        BOOL jsonOut = NO;
        BOOL multi = YES;
        BOOL raw = NO;
        BOOL unreadable = NO;
        BOOL batchStdin = NO;
        NSMutableArray<NSString *> *args = [NSMutableArray array];

        for (int i = 1; i < argc; i++) {
            NSString *a = [NSString stringWithUTF8String:argv[i]];
            if ([a isEqualToString:@"--"]) {
                for (int j = i + 1; j < argc; j++) {
                    [args addObject:[NSString stringWithUTF8String:argv[j]]];
                }
                break;
            }
            if ([a hasPrefix:@"-"]) {
                NSString *name = [a hasPrefix:@"--"] ? [a substringFromIndex:2] : [a substringFromIndex:1];
                NSString *val = nil;
                NSRange eq = [name rangeOfString:@"="];
                if (eq.location != NSNotFound) {
                    val = [name substringFromIndex:eq.location + 1];
                    name = [name substringToIndex:eq.location];
                }
                BOOL boolVal = YES;
                if (val != nil) {
                    NSString *lv = val.lowercaseString;
                    boolVal = ([lv isEqualToString:@"1"] || [lv isEqualToString:@"t"] ||
                               [lv isEqualToString:@"true"] || [lv isEqualToString:@"yes"]);
                }
                if ([name isEqualToString:@"json"]) {
                    jsonOut = val ? boolVal : YES;
                } else if ([name isEqualToString:@"multi"]) {
                    multi = val ? boolVal : YES;
                } else if ([name isEqualToString:@"raw"]) {
                    raw = val ? boolVal : YES;
                } else if ([name isEqualToString:@"unreadable"]) {
                    unreadable = val ? boolVal : YES;
                } else if ([name isEqualToString:@"batch-stdin"]) {
                    batchStdin = val ? boolVal : YES;
                } else if ([name isEqualToString:@"h"] || [name isEqualToString:@"help"]) {
                    QCPrintErr(@"usage: qore [flags] <image-or-dir>...\n");
                    return 0;
                } else {
                    QCPrintErr([NSString stringWithFormat:@"flag provided but not defined: -%@\n", name]);
                    return 2;
                }
                continue;
            }
            [args addObject:a];
        }

        QCQROptions opts = QCQROptionsDefault();
        opts.multi = multi;
        opts.returnUnreadableDetections = unreadable;

        if (batchStdin) {
            NSFileHandle *inHandle = [NSFileHandle fileHandleWithStandardInput];
            NSMutableData *pending = [NSMutableData data];
            while (YES) {
                @autoreleasepool {
                    NSData *chunk = [inHandle availableData];
                    if (chunk.length == 0) {
                        break;
                    }
                    [pending appendData:chunk];
                    while (YES) {
                        NSRange nl = [pending rangeOfData:[NSData dataWithBytes:"\n" length:1]
                                                  options:0
                                            range:NSMakeRange(0, pending.length)];
                        if (nl.location == NSNotFound) { break; }
                        NSData *lineData = [pending subdataWithRange:NSMakeRange(0, nl.location)];
                        [pending replaceBytesInRange:NSMakeRange(0, nl.location + 1) withBytes:NULL length:0];
                        NSString *line = [[NSString alloc] initWithData:lineData encoding:NSUTF8StringEncoding];
                        if (line == nil) {
                            line = [[NSString alloc] initWithData:lineData encoding:NSISOLatin1StringEncoding] ?: @"";
                        }
                        line = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                        if (line.length == 0) { continue; }
                        double elapsed = 0;
                        NSString *errText = nil;
                        NSArray<QCQRResult *> *res = QCDecodeOne(line, &opts, raw, &elapsed, &errText);
                        QCPrintOut([QCJSONOutput(line, res, elapsed, errText, NO) stringByAppendingString:@"\n"]);
                    }
                }
            }
            if (pending.length > 0) {
                NSString *line = [[NSString alloc] initWithData:pending encoding:NSUTF8StringEncoding] ?: @"";
                line = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if (line.length > 0) {
                    double elapsed = 0;
                    NSString *errText = nil;
                    NSArray<QCQRResult *> *res = QCDecodeOne(line, &opts, raw, &elapsed, &errText);
                    QCPrintOut([QCJSONOutput(line, res, elapsed, errText, NO) stringByAppendingString:@"\n"]);
                }
            }
            return 0;
        }

        if (args.count == 0) {
            QCPrintErr(@"usage: qore [flags] <image-or-dir>...\n");
            return 2;
        }

        NSMutableArray<NSString *> *files = [NSMutableArray array];
        for (NSString *arg in args) {
            BOOL isDir = NO;
            if (![NSFileManager.defaultManager fileExistsAtPath:arg isDirectory:&isDir]) {
                QCPrintErr([NSString stringWithFormat:@"error: stat %@: no such file or directory\n", arg]);
                return 1;
            }
            if (isDir) {
                QCCollectDir(arg, files);
            } else {
                [files addObject:arg];
            }
        }

        // 与 Go filepath.WalkDir 保持一致，按路径字典序输出，避免目录枚举顺序不稳定
        [files sortUsingSelector:@selector(compare:)];

        if (jsonOut) {
            NSMutableString *all = [NSMutableString stringWithString:@"["];
            for (NSUInteger i = 0; i < files.count; i++) {
                NSString *f = files[i];
                double elapsed = 0;
                NSString *errText = nil;
                NSArray<QCQRResult *> *res = QCDecodeOne(f, &opts, raw, &elapsed, &errText);
                // 顶层数组元素的缩进：Go SetIndent("", "  ") 下每个对象内部再缩进 2 级
                NSString *obj = QCJSONOutput(f, res, elapsed, errText, YES);
                NSArray<NSString *> *lines = [obj componentsSeparatedByString:@"\n"];
                NSMutableArray<NSString *> *indented = [NSMutableArray arrayWithCapacity:lines.count];
                for (NSString *ln in lines) {
                    [indented addObject:[@"  " stringByAppendingString:ln]];
                }
                [all appendString:(i > 0 ? @",\n" : @"\n")];
                [all appendString:[indented componentsJoinedByString:@"\n"]];
            }
            if (files.count > 0) { [all appendString:@"\n"]; }
            [all appendString:@"]\n"];
            QCPrintOut(all);
            return 0;
        }

        for (NSString *f in files) {
            double elapsed = 0;
            NSString *errText = nil;
            NSArray<QCQRResult *> *res = QCDecodeOne(f, &opts, raw, &elapsed, &errText);
            if (errText != nil) {
                QCPrintErr([NSString stringWithFormat:@"%@: error: %@\n", f, errText]);
                continue;
            }
            if (res.count == 0) {
                QCPrintOut([NSString stringWithFormat:@"%@: (none) [%.2fms]\n", f, elapsed]);
                continue;
            }
            for (NSUInteger i = 0; i < res.count; i++) {
                QCQRResult *r = res[i];
                QCPrintOut([NSString stringWithFormat:@"%@ [%lu] %@ (%.2fms): %@\n",
                            f, (unsigned long)i, r.decoded ? @"DECODED" : @"DETECTED", elapsed,
                            r.text ?: @""]);
            }
        }
        return 0;
    }
}