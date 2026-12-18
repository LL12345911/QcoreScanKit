//
//  main.m
//  qore-bench
//
//  基准评测工具，等价迁移自 Go 版 cmd/qore-bench/main.go。
//  用法：qore-bench -synthetic <dir> [-out <outdir>] / -boofcv <dir>
//

#import <Foundation/Foundation.h>
#import "QCQR.h"
#import "QCGeom.h"

#pragma mark - 通用

static double QCBenchNowMs(void) {
    return CFAbsoluteTimeGetCurrent() * 1000.0;
}

static QCGrayImage *QCLoadRawImage(NSString *path) {
    return QCGrayImageReadFileRaw(path, QCChannelLuma, nil);
}

static NSString *QCLowerExt(NSString *name) {
    return name.pathExtension.lowercaseString;
}

static BOOL QCIsImageExt(NSString *ext) {
    return [ext isEqualToString:@"png"] || [ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"];
}

static NSString *QCTrim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

#pragma mark - Synthetic

typedef struct {
    int pi, gi;
    double iou;
} QCPair;

static int QCComparePairDesc(const void *a, const void *b) {
    const QCPair *pa = (const QCPair *)a;
    const QCPair *pb = (const QCPair *)b;
    if (pa->iou < pb->iou) { return 1; }
    if (pa->iou > pb->iou) { return -1; }
    return 0;
}

static void QCRunSynthetic(NSString *dir, NSString *outDir) {
    NSString *manifestPath = [dir stringByAppendingPathComponent:@"manifest.json"];
    NSData *raw = [NSData dataWithContentsOfFile:manifestPath];
    if (raw == nil) {
        fprintf(stderr, "synthetic manifest error: cannot open %s\n", manifestPath.UTF8String);
        return;
    }
    NSError *jsonErr = nil;
    NSArray *manifest = [NSJSONSerialization JSONObjectWithData:raw options:0 error:&jsonErr];
    if (![manifest isKindOfClass:NSArray.class]) {
        fprintf(stderr, "synthetic parse error: %s\n", jsonErr.localizedDescription.UTF8String ?: "invalid");
        return;
    }

    QCQROptions opts = QCQROptionsDefault();

    NSMutableDictionary<NSString *, NSNumber *> *scenarioCorrect = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *scenarioTotal = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *catCorrect = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *catTotal = [NSMutableDictionary dictionary];
    NSMutableArray<NSArray<NSString *> *> *failRows = [NSMutableArray array];

    int totalCorrect = 0;
    double totalMs = 0;

    for (NSDictionary *entry in manifest) {
        @autoreleasepool {
            NSString *filename = entry[@"filename"];
            NSString *scenario = entry[@"scenario"];
            NSString *dataName = entry[@"data_name"];
            if (![filename isKindOfClass:NSString.class]) { continue; }
            if (![scenario isKindOfClass:NSString.class]) { scenario = @""; }
            if (![dataName isKindOfClass:NSString.class]) { dataName = @""; }
            NSString *imgPath = [dir stringByAppendingPathComponent:filename];
            QCGrayImage *img = QCLoadRawImage(imgPath);
            if (img == nil) {
                fprintf(stderr, "load %s: failed\n", filename.UTF8String);
                continue;
            }
            NSMutableArray<NSString *> *expected = [NSMutableArray array];
            id exp = entry[@"expected"];
            if ([exp isKindOfClass:NSString.class]) {
                [expected addObject:exp];
            } else if ([exp isKindOfClass:NSArray.class]) {
                for (id item in (NSArray *)exp) {
                    if ([item isKindOfClass:NSString.class]) { [expected addObject:item]; }
                }
            }
            [expected sortUsingSelector:@selector(compare:)];

            double start = QCBenchNowMs();
            NSArray<QCQRResult *> *res = QCQRDecodeAllGray(img, &opts, nil);
            double elapsed = QCBenchNowMs() - start;
            totalMs += elapsed;

            NSMutableSet<NSString *> *decodedSet = [NSMutableSet set];
            NSMutableArray<NSString *> *decodedList = [NSMutableArray array];
            for (QCQRResult *r in res) {
                if (r.decoded && r.text.length > 0) {
                    [decodedSet addObject:r.text];
                    [decodedList addObject:r.text];
                }
            }
            int found = 0;
            for (NSString *e in expected) {
                if ([decodedSet containsObject:e]) { found++; }
            }
            BOOL ok = (found == (int)expected.count && expected.count > 0);
            if (ok) {
                totalCorrect++;
                scenarioCorrect[scenario] = @(scenarioCorrect[scenario].intValue + 1);
            } else {
                [failRows addObject:@[
                    filename, scenario, dataName,
                    [NSString stringWithFormat:@"%d/%lu", found, (unsigned long)expected.count],
                    [decodedList componentsJoinedByString:@" | "],
                    [NSString stringWithFormat:@"%.2f", elapsed],
                ]];
            }
            scenarioTotal[scenario] = @(scenarioTotal[scenario].intValue + 1);
            NSString *cat = scenario.length > 0 ? [scenario substringToIndex:1] : @"?";
            catTotal[cat] = @(catTotal[cat].intValue + 1);
            if (ok) {
                catCorrect[cat] = @(catCorrect[cat].intValue + 1);
            }
        }
    }

    int total = (int)manifest.count;
    int denom = total < 1 ? 1 : total;
    printf("\n=== QORE Synthetic Benchmark ===\n");
    printf("Total: %d/%d (%.2f%%), Total Time: %.1f ms, Avg Time: %.2f ms\n",
           totalCorrect, total, (double)totalCorrect / (double)denom * 100.0, totalMs, totalMs / (double)denom);

    NSArray<NSString *> *cats = [catTotal.allKeys sortedArrayUsingSelector:@selector(compare:)];
    printf("\nBy Category:\n");
    for (NSString *c in cats) {
        int ct = catTotal[c].intValue, cc = catCorrect[c].intValue;
        printf("  %s: %d/%d (%.1f%%)\n", c.UTF8String, cc, ct, (double)cc / (double)(ct < 1 ? 1 : ct) * 100.0);
    }

    NSArray<NSString *> *scenarios = [scenarioTotal.allKeys sortedArrayUsingSelector:@selector(compare:)];
    printf("\nIncomplete Scenarios (< 100%%):\n");
    for (NSString *s in scenarios) {
        int st = scenarioTotal[s].intValue, sc = scenarioCorrect[s].intValue;
        if (sc < st) {
            printf("  %-26s %2d/%2d\n", s.UTF8String, sc, st);
        }
    }

    if (outDir.length > 0) {
        [NSFileManager.defaultManager createDirectoryAtPath:outDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *csvPath = [outDir stringByAppendingPathComponent:@"qore_synthetic_failures.csv"];
        NSMutableString *csv = [NSMutableString stringWithString:@"filename,scenario,data_name,found,decoded,ms\n"];
        for (NSArray<NSString *> *r in failRows) {
            NSMutableArray<NSString *> *escaped = [NSMutableArray array];
            for (NSString *f in r) {
                if ([f containsString:@","] || [f containsString:@"\""] || [f containsString:@"\n"]) {
                    [escaped addObject:[NSString stringWithFormat:@"\"%@\"", [f stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""]]];
                } else {
                    [escaped addObject:f];
                }
            }
            [csv appendFormat:@"%@\n", [escaped componentsJoinedByString:@","]];
        }
        [csv writeToFile:csvPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

#pragma mark - BoofCV

static NSArray<NSValue *> *QCParseGTQuads(NSString *txtPath) {
    NSString *content = [NSString stringWithContentsOfFile:txtPath encoding:NSUTF8StringEncoding error:nil];
    if (content == nil) { return nil; }
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *l in [content componentsSeparatedByString:@"\n"]) {
        NSString *t = QCTrim(l);
        if (t.length == 0 || [t hasPrefix:@"#"]) { continue; }
        [lines addObject:t];
    }
    if (lines.count == 0) { return @[]; }
    NSMutableArray<NSValue *> *quads = [NSMutableArray array];
    if ([lines[0] isEqualToString:@"SETS"]) {
        for (NSUInteger i = 1; i < lines.count; i++) {
            NSArray<NSString *> *fields = [lines[i] componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            NSMutableArray<NSString *> *nonEmpty = [NSMutableArray array];
            for (NSString *f in fields) { if (f.length > 0) { [nonEmpty addObject:f]; } }
            if (nonEmpty.count != 8) { continue; }
            double vals[8];
            for (int k = 0; k < 8; k++) { vals[k] = nonEmpty[k].doubleValue; }
            QCQuad q = QCQuadMake(QCPointMake(vals[0], vals[1]), QCPointMake(vals[2], vals[3]),
                                  QCPointMake(vals[4], vals[5]), QCPointMake(vals[6], vals[7]));
            [quads addObject:[NSValue valueWithBytes:&q objCType:@encode(QCQuad)]];
        }
    } else {
        NSMutableArray<NSValue *> *pts = [NSMutableArray array];
        for (NSString *line in lines) {
            NSArray<NSString *> *fields = [line componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            NSMutableArray<NSString *> *nonEmpty = [NSMutableArray array];
            for (NSString *f in fields) { if (f.length > 0) { [nonEmpty addObject:f]; } }
            if (nonEmpty.count != 2) { continue; }
            QCPoint p = QCPointMake(nonEmpty[0].doubleValue, nonEmpty[1].doubleValue);
            [pts addObject:[NSValue valueWithBytes:&p objCType:@encode(QCPoint)]];
        }
        for (NSUInteger i = 0; i + 3 < pts.count; i += 4) {
            QCPoint p0, p1, p2, p3;
            [pts[i] getValue:&p0]; [pts[i + 1] getValue:&p1];
            [pts[i + 2] getValue:&p2]; [pts[i + 3] getValue:&p3];
            QCQuad q = QCQuadMake(p0, p1, p2, p3);
            [quads addObject:[NSValue valueWithBytes:&q objCType:@encode(QCQuad)]];
        }
    }
    return quads;
}

static QCQuad QCGetQuad(NSValue *v) {
    QCQuad q;
    [v getValue:&q];
    return q;
}

static int QCMatchQuads(NSArray<NSValue *> *predArr, NSArray<NSValue *> *gtArr) {
    NSUInteger pn = predArr.count, gn = gtArr.count;
    if (pn == 0 || gn == 0) { return 0; }
    NSMutableArray<NSValue *> *pred = [NSMutableArray arrayWithCapacity:pn];
    NSMutableArray<NSValue *> *gt = [NSMutableArray arrayWithCapacity:gn];
    for (NSValue *v in predArr) {
        QCQuad q = QCGetQuad(v);
        [pred addObject:[NSValue valueWithBytes:&q objCType:@encode(QCQuad)]];
    }
    for (NSValue *v in gtArr) {
        QCQuad q = QCGetQuad(v);
        [gt addObject:[NSValue valueWithBytes:&q objCType:@encode(QCQuad)]];
    }
    QCPair *cands = (QCPair *)malloc(sizeof(QCPair) * pn * gn);
    int candCount = 0;
    for (NSUInteger pi = 0; pi < pn; pi++) {
        QCQuad pq = QCGetQuad(pred[pi]);
        QCPoint pc = QCQuadCenter(pq);
        for (NSUInteger gi = 0; gi < gn; gi++) {
            QCQuad gq = QCGetQuad(gt[gi]);
            double iou = QCQuadPolygonIoU(pq, gq);
            QCPoint gc = QCQuadCenter(gq);
            BOOL mutualCenter = QCQuadContainsPoint(gq, pc) && QCQuadContainsPoint(pq, gc);
            if (iou >= 0.3 || mutualCenter) {
                cands[candCount++] = (QCPair){(int)pi, (int)gi, iou};
            }
        }
    }
    qsort(cands, (size_t)candCount, sizeof(QCPair), QCComparePairDesc);
    BOOL *usedP = (BOOL *)calloc(pn, sizeof(BOOL));
    BOOL *usedG = (BOOL *)calloc(gn, sizeof(BOOL));
    int matched = 0;
    for (int i = 0; i < candCount; i++) {
        if (!usedP[cands[i].pi] && !usedG[cands[i].gi]) {
            usedP[cands[i].pi] = YES;
            usedG[cands[i].gi] = YES;
            matched++;
        }
    }
    free(cands);
    free(usedP);
    free(usedG);
    return matched;
}

static void QCRunBoofCV(NSString *dir) {
    NSString *boofDir = dir;
    if ([NSFileManager.defaultManager fileExistsAtPath:[dir stringByAppendingPathComponent:@"boofcv-v3"]]) {
        boofDir = [dir stringByAppendingPathComponent:@"boofcv-v3"];
    }
    QCQROptions opts = QCQROptionsDefault();
    opts.returnUnreadableDetections = YES;

    // 1. 解码子集
    NSString *decDir = [boofDir stringByAppendingPathComponent:@"decoding"];
    NSArray<NSString *> *decEntries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:decDir error:nil];
    if (decEntries != nil) {
        decEntries = [decEntries sortedArrayUsingSelector:@selector(compare:)];
        int decTotal = 0, decNormOK = 0, decRawOK = 0;
        double decMs = 0;
        for (NSString *name in decEntries) {
            NSString *ext = QCLowerExt(name);
            if (!QCIsImageExt(ext)) { continue; }
            NSString *stem = [name stringByDeletingPathExtension];
            if ([stem isEqualToString:@"readme"]) { continue; }
            NSString *gtPath = [[decDir stringByAppendingPathComponent:stem] stringByAppendingPathExtension:@"txt"];
            NSData *gtData = [NSData dataWithContentsOfFile:gtPath];
            if (gtData == nil) { continue; }
            QCGrayImage *img = QCLoadRawImage([decDir stringByAppendingPathComponent:name]);
            if (img == nil) { continue; }
            decTotal++;
            double start = QCBenchNowMs();
            NSArray<QCQRResult *> *res = QCQRDecodeAllGray(img, &opts, nil);
            decMs += QCBenchNowMs() - start;

            NSString *gtStr = [[NSString alloc] initWithData:gtData encoding:NSUTF8StringEncoding] ?: @"";
            NSString *gtNorm = QCTrim([gtStr stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]);
            BOOL matchedNorm = NO, matchedRaw = NO;
            for (QCQRResult *r in res) {
                if (!r.decoded) { continue; }
                if ([r.text isEqualToString:gtStr]) { matchedRaw = YES; }
                NSString *rn = QCTrim([r.text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]);
                if ([rn isEqualToString:gtNorm]) { matchedNorm = YES; }
            }
            if (matchedNorm) {
                decNormOK++;
            } else {
                printf("  [decoding FAIL] %s\n", name.UTF8String);
            }
            if (matchedRaw) { decRawOK++; }
        }
        printf("\n=== QORE BoofCV Decoding ===\n");
        printf("Norm: %d/%d (%.1f%%), Raw: %d/%d, Total: %.1f ms, Avg: %.2f ms\n",
               decNormOK, decTotal, (double)decNormOK / (double)(decTotal < 1 ? 1 : decTotal) * 100.0,
               decRawOK, decTotal, decMs, decMs / (double)(decTotal < 1 ? 1 : decTotal));
    }

    // 2. 检测子集
    NSString *detDir = [boofDir stringByAppendingPathComponent:@"detection"];
    NSArray<NSString *> *catEntries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:detDir error:nil];
    if (catEntries == nil) {
        fprintf(stderr, "boofcv detection dir error: cannot open %s\n", detDir.UTF8String);
        return;
    }
    NSMutableArray<NSString *> *catNames = [NSMutableArray array];
    for (NSString *c in catEntries) {
        BOOL isDir = NO;
        if ([NSFileManager.defaultManager fileExistsAtPath:[detDir stringByAppendingPathComponent:c] isDirectory:&isDir] && isDir) {
            [catNames addObject:c];
        }
    }
    [catNames sortUsingSelector:@selector(compare:)];

    printf("\n=== QORE BoofCV Detection ===\n");
    printf("%-15s %5s %7s %13s %13s %9s\n", "Category", "Imgs", "GT", "Decoded", "Detected", "AvgMs");

    int totalImgs = 0, totalGT = 0, totalDecoded = 0, totalDetected = 0;
    double totalMs = 0;

    for (NSString *cat in catNames) {
        @autoreleasepool {
            NSString *cDir = [detDir stringByAppendingPathComponent:cat];
            NSArray<NSString *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:cDir error:nil] ?: @[];
            NSMutableArray<NSString *> *imgs = [NSMutableArray array];
            for (NSString *e in entries) {
                if (QCIsImageExt(QCLowerExt(e))) { [imgs addObject:e]; }
            }
            [imgs sortUsingSelector:@selector(compare:)];

            int cImgs = 0, cGT = 0, cDecoded = 0, cDetected = 0;
            double cMs = 0;

            for (NSString *name in imgs) {
                NSString *stem = [name stringByDeletingPathExtension];
                NSArray<NSValue *> *gtQuads = QCParseGTQuads([[cDir stringByAppendingPathComponent:stem] stringByAppendingPathExtension:@"txt"]);
                if (gtQuads == nil) { continue; }
                QCGrayImage *img = QCLoadRawImage([cDir stringByAppendingPathComponent:name]);
                if (img == nil) { continue; }
                cImgs++;
                cGT += (int)gtQuads.count;

                double start = QCBenchNowMs();
                NSArray<QCQRResult *> *res = QCQRDecodeAllGray(img, &opts, nil);
                cMs += QCBenchNowMs() - start;

                int decCount = 0;
                NSMutableArray<NSValue *> *predQuads = [NSMutableArray array];
                for (QCQRResult *r in res) {
                    QCQuad q = r.quad;
                    [predQuads addObject:[NSValue valueWithBytes:&q objCType:@encode(QCQuad)]];
                    if (r.decoded) { decCount++; }
                }
                if (decCount > (int)gtQuads.count) { decCount = (int)gtQuads.count; }
                cDecoded += decCount;
                cDetected += QCMatchQuads(predQuads, gtQuads);
            }

            totalImgs += cImgs;
            totalGT += cGT;
            totalDecoded += cDecoded;
            totalDetected += cDetected;
            totalMs += cMs;

            printf("%-15s %5d %7d %6d (%5.1f%%) %6d (%5.1f%%) %8.2f\n",
                   cat.UTF8String, cImgs, cGT,
                   cDecoded, (double)cDecoded / (double)(cGT < 1 ? 1 : cGT) * 100.0,
                   cDetected, (double)cDetected / (double)(cGT < 1 ? 1 : cGT) * 100.0,
                   cMs / (double)(cImgs < 1 ? 1 : cImgs));
        }
    }

    printf("%-15s %5d %7d %6d (%5.1f%%) %6d (%5.1f%%) %8.2f (Total %.1fms)\n",
           "TOTAL", totalImgs, totalGT,
           totalDecoded, (double)totalDecoded / (double)(totalGT < 1 ? 1 : totalGT) * 100.0,
           totalDetected, (double)totalDetected / (double)(totalGT < 1 ? 1 : totalGT) * 100.0,
           totalMs / (double)(totalImgs < 1 ? 1 : totalImgs), totalMs);
}

#pragma mark - main

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *syntheticDir = @"";
        NSString *boofcvDir = @"";
        NSString *outDir = @"benchmark/results";

        for (int i = 1; i < argc; i++) {
            NSString *a = [NSString stringWithUTF8String:argv[i]];
            NSString *name = [a hasPrefix:@"--"] ? [a substringFromIndex:2] : ([a hasPrefix:@"-"] ? [a substringFromIndex:1] : a);
            NSString *val = nil;
            NSRange eq = [name rangeOfString:@"="];
            if (eq.location != NSNotFound) {
                val = [name substringFromIndex:eq.location + 1];
                name = [name substringToIndex:eq.location];
            }
            BOOL needsVal = [name isEqualToString:@"synthetic"] || [name isEqualToString:@"boofcv"] || [name isEqualToString:@"out"];
            if (needsVal && val == nil && i + 1 < argc) {
                val = [NSString stringWithUTF8String:argv[++i]];
            }
            if ([name isEqualToString:@"synthetic"]) {
                syntheticDir = val ?: @"";
            } else if ([name isEqualToString:@"boofcv"]) {
                boofcvDir = val ?: @"";
            } else if ([name isEqualToString:@"out"]) {
                outDir = val ?: @"";
            }
        }

        if (syntheticDir.length > 0) {
            QCRunSynthetic(syntheticDir, outDir);
        }
        if (boofcvDir.length > 0) {
            QCRunBoofCV(boofcvDir);
        }
    }
    return 0;
}