//
//  main.m
//  qore CLI
//
//  命令行 QR 解码工具，等价迁移自 Go 版 cmd/qore/main.go。
//  支持：-json / -multi / -raw / -unreadable / -batch-stdin，目录递归扫描。
//

#import <Foundation/Foundation.h>
#import "QCQR.h"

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

int main(int argc, const char *argv[]) {
    @autoreleasepool {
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