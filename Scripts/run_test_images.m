//
//  run_test_images.m
//  QcoreScanKit
//
//  读取 TestImages/manifest.json，使用 QCore 公开 API 对测试图片做
//  Fast / Balanced / Deep 三档识别能力矩阵验证，并输出 JSON 结果。
//
//  编译与运行示例：
//    clang -fobjc-arc -fmodules -isysroot "$(xcrun --show-sdk-path)" \
//      -F /tmp/qcore-build/Build/Products/Debug -framework QCore \
//      -I QcoreScanKit/Classes/Core/Public -I QcoreScanKit/Classes/Core/Geom \
//      -I QcoreScanKit/Classes/Core/ImageProc -I QcoreScanKit/Classes/Core/Decoder \
//      -I QcoreScanKit/Classes/Core/Detector \
//      -framework Foundation -framework CoreGraphics -framework ImageIO \
//      -o /tmp/run_test_images Scripts/run_test_images.m
//    DYLD_FRAMEWORK_PATH=/tmp/qcore-build/Build/Products/Debug \
//      /tmp/run_test_images TestImages > /tmp/qcore_testimages_result.json
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import "QCQR.h"
#import "QCQRCodec.h"
#import "QCDetector.h"
#import "QCImage.h"

/// 将 JSON 兼容对象写出到标准输出。
static void QCPrintJSON(id obj) {
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:obj
                                                   options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                     error:&err];
    if (data == nil) {
        fprintf(stderr, "JSON 序列化失败: %s\n", err.localizedDescription.UTF8String ?: "unknown");
        return;
    }
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
}

/// 统计结果数组中成功解码的文本（去重保持顺序）。
static NSArray<NSString *> *QCDecodedTexts(NSArray<QCQRResult *> *results) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (QCQRResult *r in results) {
        if (r.decoded && r.text.length > 0 && ![seen containsObject:r.text]) {
            [seen addObject:r.text];
            [out addObject:r.text];
        }
    }
    return out;
}

/// 比较解码文本集合是否符合期望。
static BOOL QCMatchesExpected(NSArray<NSString *> *decoded, NSArray<NSString *> *expected) {
    NSMutableSet<NSString *> *d = [NSMutableSet setWithArray:decoded];
    NSMutableSet<NSString *> *e = [NSMutableSet setWithArray:expected];
    return [d isEqualToSet:e];
}

static QCQROptions QCMakeOpts(QCDetectorEffort effort, BOOL multi, BOOL pureBarcode) {
    QCQROptions o = QCQROptionsDefault();
    o.effort = effort;
    o.multi = multi;
    o.pureBarcode = pureBarcode;
    return o;
}

static NSString *QCEffortName(QCDetectorEffort effort) {
    switch (effort) {
        case QCDetectorEffortFast: return @"Fast";
        case QCDetectorEffortBalanced: return @"Balanced";
        case QCDetectorEffortDeep: return @"Deep";
    }
    return @"Unknown";
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *dir = (argc > 1) ? [NSString stringWithUTF8String:argv[1]]
                                   : @"/Users/mars/Desktop/CarolApp/General-Library/QcoreScanKit/TestImages";
        NSString *manifestPath = [dir stringByAppendingPathComponent:@"manifest.json"];
        NSData *raw = [NSData dataWithContentsOfFile:manifestPath];
        if (raw == nil) {
            fprintf(stderr, "无法读取 manifest: %s\n", manifestPath.UTF8String);
            return 2;
        }
        NSError *jsonErr = nil;
        NSArray *manifest = [NSJSONSerialization JSONObjectWithData:raw options:0 error:&jsonErr];
        if (![manifest isKindOfClass:NSArray.class]) {
            fprintf(stderr, "manifest 解析失败: %s\n", jsonErr.localizedDescription.UTF8String ?: "invalid");
            return 2;
        }

        QCDetectorEffort efforts[3] = {
            QCDetectorEffortFast, QCDetectorEffortBalanced, QCDetectorEffortDeep
        };

        NSMutableArray *itemsOut = [NSMutableArray array];
        int totalChecks = 0;
        int passedChecks = 0;

        for (NSDictionary *entry in manifest) {
            @autoreleasepool {
                NSString *file = entry[@"file"];
                NSString *path = [dir stringByAppendingPathComponent:file];
                NSArray<NSString *> *expected = entry[@"expected"] ?: @[];
                BOOL expectNoDecode = [entry[@"expect_no_decode"] boolValue];
                BOOL pureBarcode = [entry[@"pure_barcode"] boolValue];
                BOOL cgImageOnly = [entry[@"cgimage_only"] boolValue];
                NSArray<NSString *> *recommended = [entry[@"recommended_efforts"] componentsSeparatedByString:@","] ?: @[];

                NSMutableDictionary *item = [NSMutableDictionary dictionary];
                item[@"file"] = file;
                item[@"category"] = entry[@"category"] ?: @"";
                item[@"scenario"] = entry[@"scenario"] ?: @"";
                item[@"expected"] = expected;
                item[@"expect_no_decode"] = @(expectNoDecode);
                item[@"cgimage_only"] = @(cgImageOnly);

                NSMutableDictionary *effortResults = [NSMutableDictionary dictionary];
                NSMutableDictionary *singleResults = [NSMutableDictionary dictionary];

                for (int ei = 0; ei < 3; ei++) {
                    QCDetectorEffort effort = efforts[ei];
                    NSString *ename = QCEffortName(effort);

                    // 1) 文件 API + multi 模式
                    BOOL required = [recommended containsObject:ename];
                    QCQROptions opts = QCMakeOpts(effort, YES, pureBarcode);
                    NSError *err = nil;
                    double t0 = CFAbsoluteTimeGetCurrent();
                    NSArray<QCQRResult *> *res = nil;
                    if (cgImageOnly) {
                        // 彩色通道兜底仅 CGImage 路径具备，单独在下方 CGImage API 中验证；
                        // 此处仍执行文件 API，记录实际行为供审查。
                        res = QCQRDecodeFile(path, &opts, &err);
                    } else {
                        res = QCQRDecodeFile(path, &opts, &err);
                    }
                    double ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0;
                    NSArray<NSString *> *decoded = QCDecodedTexts(res);
                    BOOL rawOk = expectNoDecode ? (decoded.count == 0) : QCMatchesExpected(decoded, expected);
                    BOOL ok = required ? rawOk : YES;

                    NSMutableDictionary *r = [NSMutableDictionary dictionary];
                    r[@"required"] = @(required);
                    r[@"multi_ok"] = @(rawOk);
                    r[@"multi_decoded"] = decoded;
                    r[@"multi_ms"] = @(round(ms * 100.0) / 100.0);
                    if (err != nil) {
                        r[@"error"] = err.localizedDescription ?: @"";
                    }

                    // 2) 单码模式（仅期望单码的图片）：文件 API + multi=NO
                    if (expected.count == 1) {
                        QCQROptions sopts = QCMakeOpts(effort, NO, pureBarcode);
                        NSError *serr = nil;
                        double st0 = CFAbsoluteTimeGetCurrent();
                        NSArray<QCQRResult *> *sres = QCQRDecodeFile(path, &sopts, &serr);
                        double sms = (CFAbsoluteTimeGetCurrent() - st0) * 1000.0;
                        NSArray<NSString *> *sdecoded = QCDecodedTexts(sres);
                        BOOL sok = expectNoDecode ? (sdecoded.count == 0)
                                                  : QCMatchesExpected(sdecoded, expected);
                        NSMutableDictionary *sr = [NSMutableDictionary dictionary];
                        sr[@"ok"] = @(sok);
                        sr[@"decoded"] = sdecoded;
                        sr[@"ms"] = @(round(sms * 100.0) / 100.0);
                        singleResults[ename] = sr;
                        if (required) {
                            totalChecks++;
                            if (sok) { passedChecks++; }
                        }
                    }

                    // 3) 彩色 CGImage 通道兜底验证（仅 cgImageOnly 条目，Deep 档执行）
                    if (cgImageOnly && effort == QCDetectorEffortDeep) {
                        NSData *fileData = [NSData dataWithContentsOfFile:path];
                        CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)fileData, NULL);
                        CGImageRef cg = (src != NULL) ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
                        if (src != NULL) { CFRelease(src); }
                        NSError *cerr = nil;
                        double ct0 = CFAbsoluteTimeGetCurrent();
                        QCQRResult *cres = (cg != NULL) ? QCQRDecode(cg, &opts, &cerr) : nil;
                        double cms = (CFAbsoluteTimeGetCurrent() - ct0) * 1000.0;
                        if (cg != NULL) { CGImageRelease(cg); }
                        NSArray<NSString *> *cdecoded = (cres != nil && cres.decoded) ? @[cres.text] : @[];
                        BOOL cok = expectNoDecode ? (cdecoded.count == 0) : QCMatchesExpected(cdecoded, expected);
                        r[@"cgimage_ok"] = @(cok);
                        r[@"cgimage_decoded"] = cdecoded;
                        r[@"cgimage_ms"] = @(round(cms * 100.0) / 100.0);
                        if (required) {
                            totalChecks++;
                            if (cok) { passedChecks++; }
                        }
                    }

                    // 4) 数据 API（Balanced 档，验证内存图片数据路径）
                    if (effort == QCDetectorEffortBalanced) {
                        NSData *fileData = [NSData dataWithContentsOfFile:path];
                        NSError *derr = nil;
                        double dt0 = CFAbsoluteTimeGetCurrent();
                        NSArray<QCQRResult *> *dres = QCQRDecodeAllData(fileData, &opts, &derr);
                        double dms = (CFAbsoluteTimeGetCurrent() - dt0) * 1000.0;
                        NSArray<NSString *> *ddecoded = QCDecodedTexts(dres);
                        BOOL dok = expectNoDecode ? (ddecoded.count == 0) : QCMatchesExpected(ddecoded, expected);
                        r[@"data_ok"] = @(dok);
                        r[@"data_decoded"] = ddecoded;
                        r[@"data_ms"] = @(round(dms * 100.0) / 100.0);
                        if (required) {
                            totalChecks++;
                            if (dok) { passedChecks++; }
                        }
                    }

                    // 5) 负样本：同时检查不可读检测数量（确认是解码被拒绝而非完全未检测）
                    if (expectNoDecode && effort == QCDetectorEffortBalanced) {
                        QCGrayImage *gray = QCGrayImageReadFileWithOrientation(path, NULL);
                        if (gray != nil) {
                            QCDetectorOptions dopts = QCDetectorOptionsDefault();
                            dopts.multi = YES;
                            dopts.returnUnreadableDetections = YES;
                            dopts.effort = effort;
                            NSArray<QCDetectorResult *> *dets = QCDetectAndDecodeGray(gray, dopts);
                            int unreadable = 0;
                            int decodedCount = 0;
                            for (QCDetectorResult *one in dets) {
                                if (one.decoded) { decodedCount++; } else { unreadable++; }
                            }
                            r[@"unreadable_detections"] = @(unreadable);
                            r[@"raw_decoded_count"] = @(decodedCount);
                        }
                    }

                    effortResults[ename] = r;
                    if (required) {
                        totalChecks++;
                        if (ok) { passedChecks++; }
                    }
                }

                item[@"efforts"] = effortResults;
                if (singleResults.count > 0) {
                    item[@"single_mode"] = singleResults;
                }
                [itemsOut addObject:item];
            }
        }

        NSMutableDictionary *summary = [NSMutableDictionary dictionary];
        summary[@"image_count"] = @(manifest.count);
        summary[@"total_checks"] = @(totalChecks);
        summary[@"passed_checks"] = @(passedChecks);
        summary[@"failed_checks"] = @(totalChecks - passedChecks);
        summary[@"items"] = itemsOut;
        QCPrintJSON(summary);
        return (passedChecks == totalChecks) ? 0 : 1;
    }
}