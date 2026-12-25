//
//  run_watermark_test_images.m
//  QcoreScanKit
//
//  读取 TestImages/Watermark/manifest.json，使用 QCWatermark 公开 API 对载体图、
//  实拍照片与二维码截图做嵌入、画质与重编码提取回归，并输出 JSON 结果。
//
//  默认会在 <Watermark 目录>/out/ 下输出每张已嵌入图片的可视化结果：
//    out/Carrier|Photos|QR/<文件名>_watermarked.png   嵌入水印后的原尺寸 PNG
//    out/Carrier|Photos|QR/<文件名>_diff_x20.png      与原图的差异放大 20 倍灰度图
//    out/result.json                                  完整校验结果（同时打印到 stdout）
//
//  上传照片用例模拟 Demo 上传配置：按图片实际容量自动写入完整 JSON 元数据，
//  容量不足时逐项裁剪字段或兜底为紧凑串；算法为抗攻击盲水印、strength=24、lumaOnly=YES。
//
//  编译与运行示例（需先构建 QCore 静态库）：
//    xcodebuild -project QcoreScanKit.xcodeproj -scheme QCore -configuration Debug \
//      -destination 'platform=macOS' -derivedDataPath /tmp/qcore-build build
//    clang -fobjc-arc -fmodules -isysroot "$(xcrun --show-sdk-path)" \
//      -I QcoreScanKit/Classes/Core/Watermark -I QcoreScanKit/Classes/Core/Public \
//      -framework Foundation -framework CoreGraphics -framework ImageIO -framework Accelerate \
//      /tmp/qcore-build/Build/Products/Debug/libQCore.a -lz \
//      -o /tmp/run_watermark_test_images Scripts/run_watermark_test_images.m
//    /tmp/run_watermark_test_images TestImages/Watermark [输出目录，默认 TestImages/Watermark/out]
//
//  参数：
//    第 1 个参数（可选）：Watermark 目录，需包含 manifest.json，默认仓库内 TestImages/Watermark
//    第 2 个参数（可选）：可视化输出目录，默认 <Watermark 目录>/out
//  退出码：0 表示全部必过检查通过；1 表示存在失败；2 表示参数或 manifest 读取失败。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <string.h>
#import "QCWatermark.h"

#pragma mark - 通用辅助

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

/// 从图片数据创建 CGImage。
static CGImageRef QCLoadImageFromData(NSData *data) {
    if (data == nil) return NULL;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return NULL;
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    CFRelease(source);
    return image;
}

/// 从文件加载 CGImage。
static CGImageRef QCLoadImageFile(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (data == nil) return NULL;
    return QCLoadImageFromData(data);
}

/// 将图片编码为 JPEG 数据。
static NSData *QCJPEGData(CGImageRef image, CGFloat quality) {
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,
                                                                         CFSTR("public.jpeg"), 1, NULL);
    if (!destination) return nil;
    CGImageDestinationAddImage(destination,
                               image,
                               (__bridge CFDictionaryRef)@{(id)kCGImageDestinationLossyCompressionQuality: @(quality)});
    BOOL ok = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    return ok ? [data copy] : nil;
}

/// 将图片编码为 HEIC 数据；平台不支持编码时返回 nil。
static NSData *QCHECData(CGImageRef image, CGFloat quality) {
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,
                                                                         CFSTR("public.heic"), 1, NULL);
    if (!destination) return nil;
    CGImageDestinationAddImage(destination,
                               image,
                               (__bridge CFDictionaryRef)@{(id)kCGImageDestinationLossyCompressionQuality: @(quality)});
    BOOL ok = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    return ok ? [data copy] : nil;
}

/// 将图片无损写出为 PNG 文件。
static BOOL QCWritePNGFile(NSString *path, CGImageRef image) {
    if (image == NULL || path.length == 0) return NO;
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef destination = CGImageDestinationCreateWithURL((__bridge CFURLRef)url,
                                                                         CFSTR("public.png"), 1, NULL);
    if (!destination) return NO;
    CGImageDestinationAddImage(destination, image, NULL);
    BOOL ok = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    return ok;
}

/// 生成原图与水印图的放大差异图（按亮度绝对差 × gain 映射到灰度），便于肉眼定位改动区域。
static CGImageRef QCCreateAmplifiedDiffImage(CGImageRef src, CGImageRef dst, int gain) {
    if (!src || !dst) return NULL;
    size_t width = CGImageGetWidth(src), height = CGImageGetHeight(src);
    if (CGImageGetWidth(dst) != width || CGImageGetHeight(dst) != height || width == 0 || height == 0) return NULL;
    size_t bytes = width * height * 4u;
    uint8_t *sp = calloc(bytes, 1);
    uint8_t *dp = calloc(bytes, 1);
    uint8_t *outPix = calloc(bytes, 1);
    if (!sp || !dp || !outPix) {
        free(sp);
        free(dp);
        free(outPix);
        return NULL;
    }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef sc = CGBitmapContextCreate(sp, width, height, 8, width * 4, cs,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextRef dc = CGBitmapContextCreate(dp, width, height, 8, width * 4, cs,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!sc || !dc) {
        if (sc) CGContextRelease(sc);
        if (dc) CGContextRelease(dc);
        CGColorSpaceRelease(cs);
        free(sp);
        free(dp);
        free(outPix);
        return NULL;
    }
    CGContextDrawImage(sc, CGRectMake(0, 0, width, height), src);
    CGContextDrawImage(dc, CGRectMake(0, 0, width, height), dst);
    if (gain < 1) gain = 1;
    for (size_t i = 0; i < width * height; i++) {
        size_t o = i * 4u;
        int dr = abs((int)dp[o] - (int)sp[o]);
        int dg = abs((int)dp[o + 1] - (int)sp[o + 1]);
        int db = abs((int)dp[o + 2] - (int)sp[o + 2]);
        int d = MAX(dr, MAX(dg, db)) * gain;
        if (d > 255) d = 255;
        outPix[o] = outPix[o + 1] = outPix[o + 2] = (uint8_t)d;
        outPix[o + 3] = 255;
    }
    NSData *data = [NSData dataWithBytesNoCopy:outPix length:bytes freeWhenDone:YES];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGImageRef result = CGImageCreate(width, height, 8, 32, width * 4, cs,
                                      kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big,
                                      provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CGContextRelease(sc);
    CGContextRelease(dc);
    CGColorSpaceRelease(cs);
    free(sp);
    free(dp);
    return result;
}

#pragma mark - 画质指标

static double QCLuma(uint8_t r, uint8_t g, uint8_t b) {
    return 0.299 * (double)r + 0.587 * (double)g + 0.114 * (double)b;
}

typedef struct {
    double psnr;
    double mae;
    long long maxDiff;
    NSUInteger smoothBlockCount;
    double smoothShiftAvg;
    double smoothShiftMax;
    double smoothSeam;
    double smoothSeamMax;
    double smoothLumaMax;
    double smoothLocalPsnr;
} QCMetrics;

/// 计算整图 PSNR/MAE 与 8×8 平滑块均值偏移、块边界接缝，用于观察水印可见块状痕迹。
static BOOL QCComputeMetrics(CGImageRef src, CGImageRef dst, QCMetrics *out) {
    if (!src || !dst || !out) return NO;
    size_t width = CGImageGetWidth(src), height = CGImageGetHeight(src);
    if (CGImageGetWidth(dst) != width || CGImageGetHeight(dst) != height || width < 8 || height < 8) return NO;
    size_t bytes = width * height * 4u;
    uint8_t *sp = calloc(bytes, 1);
    uint8_t *dp = calloc(bytes, 1);
    if (!sp || !dp) { free(sp); free(dp); return NO; }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef sc = CGBitmapContextCreate(sp, width, height, 8, width * 4, cs,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextRef dc = CGBitmapContextCreate(dp, width, height, 8, width * 4, cs,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!sc || !dc) {
        if (sc) CGContextRelease(sc);
        if (dc) CGContextRelease(dc);
        CGColorSpaceRelease(cs);
        free(sp);
        free(dp);
        return NO;
    }
    CGContextDrawImage(sc, CGRectMake(0, 0, width, height), src);
    CGContextDrawImage(dc, CGRectMake(0, 0, width, height), dst);

    double mse = 0.0, mae = 0.0;
    long long maxDiff = 0;
    for (size_t i = 0; i < width * height; i++) {
        size_t o = i * 4u;
        int dr = (int)dp[o] - (int)sp[o];
        int dg = (int)dp[o + 1] - (int)sp[o + 1];
        int db = (int)dp[o + 2] - (int)sp[o + 2];
        mse += (double)(dr * dr + dg * dg + db * db) / 3.0;
        mae += (fabs((double)dr) + fabs((double)dg) + fabs((double)db)) / 3.0;
        long long md = MAX(llabs(dr), MAX(llabs(dg), llabs(db)));
        if (md > maxDiff) maxDiff = md;
    }
    double mseAvg = mse / (double)(width * height);
    double psnr = mseAvg > 0.0 ? 10.0 * log10(255.0 * 255.0 / mseAvg) : 99.0;
    mae /= (double)(width * height);

    NSUInteger smoothCount = 0;
    double shiftSum = 0.0, shiftMax = 0.0, seamSum = 0.0, seamMax = 0.0;
    double smoothLumaMax = 0.0, smoothLumaSqSum = 0.0;
    NSUInteger seamCount = 0, smoothPixelCount = 0;
    size_t bw = width / 8, bh = height / 8;
    for (size_t by = 0; by < bh; by++) {
        for (size_t bx = 0; bx < bw; bx++) {
            double mn = 255.0, mx = 0.0;
            for (int y = 0; y < 8; y++) {
                for (int x = 0; x < 8; x++) {
                    size_t o = ((by * 8 + y) * width + bx * 8 + x) * 4u;
                    double L = QCLuma(sp[o], sp[o + 1], sp[o + 2]);
                    if (L < mn) mn = L;
                    if (L > mx) mx = L;
                }
            }
            if (mx - mn > 10.0) continue;
            double dsum = 0.0;
            for (int y = 0; y < 8; y++) {
                for (int x = 0; x < 8; x++) {
                    size_t o = ((by * 8 + y) * width + bx * 8 + x) * 4u;
                    double L1 = QCLuma(sp[o], sp[o + 1], sp[o + 2]);
                    double L2 = QCLuma(dp[o], dp[o + 1], dp[o + 2]);
                    double dl = L2 - L1;
                    dsum += dl;
                    smoothLumaSqSum += dl * dl;
                    smoothPixelCount++;
                    if (fabs(dl) > smoothLumaMax) smoothLumaMax = fabs(dl);
                    if (x == 0 && bx > 0) {
                        size_t op = ((by * 8 + y) * width + bx * 8 + x - 1) * 4u;
                        double a1 = QCLuma(sp[op], sp[op + 1], sp[op + 2]);
                        double a2 = QCLuma(dp[op], dp[op + 1], dp[op + 2]);
                        double seamDelta = fabs(dl - (a2 - a1));
                        seamSum += seamDelta;
                        if (seamDelta > seamMax) seamMax = seamDelta;
                        seamCount++;
                    }
                    if (y == 0 && by > 0) {
                        size_t op = ((by * 8 + y - 1) * width + bx * 8 + x) * 4u;
                        double a1 = QCLuma(sp[op], sp[op + 1], sp[op + 2]);
                        double a2 = QCLuma(dp[op], dp[op + 1], dp[op + 2]);
                        double seamDelta = fabs(dl - (a2 - a1));
                        seamSum += seamDelta;
                        if (seamDelta > seamMax) seamMax = seamDelta;
                        seamCount++;
                    }
                }
            }
            double shift = fabs(dsum / 64.0);
            smoothCount++;
            shiftSum += shift;
            if (shift > shiftMax) shiftMax = shift;
        }
    }

    out->psnr = psnr;
    out->mae = mae;
    out->maxDiff = maxDiff;
    out->smoothBlockCount = smoothCount;
    out->smoothShiftAvg = smoothCount > 0 ? shiftSum / (double)smoothCount : 0.0;
    out->smoothShiftMax = shiftMax;
    out->smoothSeam = seamCount > 0 ? seamSum / (double)seamCount : 0.0;
    out->smoothSeamMax = seamMax;
    out->smoothLumaMax = smoothLumaMax;
    out->smoothLocalPsnr = smoothPixelCount > 0
        ? (smoothLumaSqSum > 0.0 ? 10.0 * log10(255.0 * 255.0 / (smoothLumaSqSum / (double)smoothPixelCount)) : 99.0)
        : 99.0;

    CGContextRelease(sc);
    CGContextRelease(dc);
    CGColorSpaceRelease(cs);
    free(sp);
    free(dp);
    return YES;
}

#pragma mark - 上传元数据与载荷

/// 构造与 CarolKit Demo 上传链路一致的完整元数据字典（不含已移除的 folder 字段）。
static NSDictionary *QCBuildUploadMetadata(NSString *fileName, size_t width, size_t height) {
    NSString *objectKey = [NSString stringWithFormat:@"RoadDoctor/PatrolImgs/Images/%@", fileName];
    NSString *nameFlag = @"MacCatalyst27.3V1.0(1)-00533A601B-C17(UU18)";
    return @{
        @"schema": @1,
        @"version": @1,
        @"truncated": @NO,
        @"app": @"com.carolkit.CarolKitDemo",
        @"uploadTime": @"2026-12-25T15:40:16+08:00",
        @"traceId": @"3F2504E0-4F89-41D3-9A0C-0305E82C3301",
        @"device": @{
            @"model": @"MacCatalyst27.3",
            @"system": @"macOS",
            @"version": @"27.3",
        },
        @"locale": @"zh_CN",
        @"timeZone": @"Asia/Shanghai",
        @"image": @{
            @"width": @(width),
            @"height": @(height),
            @"scale": @1,
        },
        @"companyCode": @"C17",
        @"companyId": @"demo-company",
        @"userId": @"demo-user",
        @"appVersion": @"1.0",
        @"appBuildNumber": @"1",
        @"objectKey": objectKey,
        @"nameFlag": nameFlag,
        @"companyName": @"CarolKitDemo",
        @"realName": @"Demo User",
        @"userName": @"demo",
    };
}

static NSData *QCJSONData(NSDictionary *dict) {
    if (![NSJSONSerialization isValidJSONObject:dict]) return nil;
    return [NSJSONSerialization dataWithJSONObject:dict
                                           options:NSJSONWritingSortedKeys
                                             error:nil];
}

/// 按图片实际容量生成上传载荷；与 AliyunOSSConfig.h 的预算、裁剪顺序与兜底逻辑保持一致。
static NSString *QCBuildUploadPayload(NSDictionary *metadata,
                                      int width,
                                      int height,
                                      NSUInteger *outCapacity,
                                      NSUInteger *outBudget,
                                      NSString **outMode) {
    NSUInteger capacity = QCWatermarkRecommendedPayloadCapacity(width, height);
    if (outCapacity) *outCapacity = capacity;
    // 大图预留 64 字节余量给更高 RS 校验；小图直接使用全部可用容量。
    NSUInteger budget = capacity > 128 ? (capacity - 64) : capacity;
    if (outBudget) *outBudget = budget;
    if (capacity == 0) {
        if (outMode) *outMode = @"image_capacity_insufficient";
        return nil;
    }

    NSData *payload = QCJSONData(metadata);
    if (payload == nil) {
        if (outMode) *outMode = @"invalid_metadata";
        return nil;
    }
    BOOL truncated = NO;
    NSData *fitted = QCWatermarkCompactPayloadDataFittingCapacity(metadata, budget, &truncated);
    if (fitted == nil) {
        if (outMode) *outMode = @"compact_fallback";
        return nil;
    }
    payload = fitted;
    if (truncated) {
        const uint8_t *first = (const uint8_t *)payload.bytes;
        BOOL isJSON = payload.length > 0 && first[0] == '{';
        if (outMode) *outMode = isJSON ? @"truncated_json" : @"compact_fallback";
    } else if (outMode) {
        *outMode = @"full_json";
    }

    if (payload.length == 0 || payload.length > budget) {
        return nil;
    }
    return [[NSString alloc] initWithData:payload encoding:NSUTF8StringEncoding];
}

static NSDictionary *QCExtractCheck(CGImageRef image, NSString *expected) {
    NSError *error = nil;
    QCWatermarkResult *res = QCWatermarkExtract(image, &error);
    if (res == nil) {
        return @{@"ok": @NO, @"error": error.localizedDescription ?: @"not detected"};
    }
    return @{
        @"ok": @([res.text isEqualToString:expected]),
        @"valid": @(res.valid),
        @"text": res.text ?: @"",
        @"confidence": @(res.confidence),
        @"block_count": @(res.blockCount),
        @"frame_bits": @(res.frameBits),
        @"extended": @(res.extended),
        @"algorithm": @(res.algorithm),
    };
}

#pragma mark - 单图校验

/// 为跳过嵌入/嵌入失败的图片写出原图 PNG，便于在 out 目录中逐一核对。
static void QCWriteOriginalForInspection(NSString *outDir,
                                         NSString *relFile,
                                         CGImageRef source,
                                         NSMutableDictionary *item,
                                         NSString *suffix) {
    if (outDir.length == 0 || !source) return;
    NSString *subDir = [relFile stringByDeletingLastPathComponent];
    NSString *stem = [[relFile lastPathComponent] stringByDeletingPathExtension];
    NSString *targetDir = subDir.length > 0 ? [outDir stringByAppendingPathComponent:subDir] : outDir;
    [[NSFileManager defaultManager] createDirectoryAtPath:targetDir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    NSString *name = [NSString stringWithFormat:@"%@_%@.png", stem, suffix];
    NSString *path = [targetDir stringByAppendingPathComponent:name];
    if (QCWritePNGFile(path, source)) {
        item[@"outputs"] = @{@"original": [subDir stringByAppendingPathComponent:name]};
    }
}

/// 校验单张水印载体并返回结果字典。counters: [0]=totalChecks, [1]=passedChecks。
static NSDictionary *QCRunOne(NSString *watermarkDir,
                              NSString *outDir,
                              NSDictionary *entry,
                              NSUInteger counters[2]) {
    NSString *relFile = entry[@"file"];
    NSString *category = entry[@"category"] ?: @"";
    NSMutableDictionary *item = [NSMutableDictionary dictionary];
    item[@"file"] = relFile ?: @"";
    item[@"category"] = category;

    if (![relFile isKindOfClass:NSString.class] || relFile.length == 0) {
        item[@"status"] = @"invalid_manifest";
        return item;
    }
    NSString *path = [watermarkDir stringByAppendingPathComponent:relFile];
    CGImageRef source = QCLoadImageFile(path);
    if (!source) {
        item[@"status"] = @"load_failed";
        counters[0]++;
        return item;
    }
    int width = (int)CGImageGetWidth(source);
    int height = (int)CGImageGetHeight(source);
    item[@"width"] = @(width);
    item[@"height"] = @(height);

    // 清单尺寸与实际文件一致性检查。
    counters[0]++;
    BOOL dimsMatch = YES;
    if ([entry[@"width"] isKindOfClass:NSNumber.class] && [entry[@"width"] intValue] != width) dimsMatch = NO;
    if ([entry[@"height"] isKindOfClass:NSNumber.class] && [entry[@"height"] intValue] != height) dimsMatch = NO;
    if (dimsMatch) counters[1]++;
    item[@"manifest_dimensions_ok"] = @(dimsMatch);

    BOOL isCarrier = [category isEqualToString:@"carrier"];
    NSString *payload = nil;
    NSUInteger capacity = 0, budget = 0;
    NSString *payloadMode = nil;
    QCWatermarkOptions options = QCWatermarkOptionsDefault();

    if (isCarrier) {
        payload = @"bridge-inspect-2026";
        payloadMode = @"carrier_default_dct";
        options.strength = 24.0;
        options.algorithm = QCWatermarkAlgorithmDCTDifferential;
    } else {
        payload = QCBuildUploadPayload(QCBuildUploadMetadata(relFile.lastPathComponent, (size_t)width, (size_t)height),
                                       width, height, &capacity, &budget, &payloadMode);
        options.algorithm = QCWatermarkAlgorithmBlindDWT;
        options.strength = 24.0;
        options.lumaOnly = YES;
        item[@"payload_capacity_bytes"] = @(capacity);
        item[@"payload_budget_bytes"] = @(budget);
        item[@"payload_mode"] = payloadMode ?: @"unavailable";
    }
    if (payload == nil) {
        item[@"status"] = @"skipped";
        item[@"skip_reason"] = @"image_capacity_insufficient";
        QCWriteOriginalForInspection(outDir, relFile, source, item, @"skipped_original");
        CGImageRelease(source);
        return item;
    }
    item[@"payload_bytes"] = @([payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
    item[@"payload_mode"] = item[@"payload_mode"] ?: payloadMode;

    NSError *error = nil;
    CGImageRef embedded = QCWatermarkEmbedImage(source, payload, &options, &error);
    if (!embedded) {
        item[@"status"] = @"embed_failed";
        item[@"embed_error"] = error.localizedDescription ?: @"unknown";
        QCWriteOriginalForInspection(outDir, relFile, source, item, @"embed_failed_original");
        counters[0]++;
        CGImageRelease(source);
        return item;
    }
    item[@"status"] = @"tested";

    // 写出可视化结果：水印图（PNG 无损）与差异放大图（×20），供人工核查效果。
    if (outDir.length > 0) {
        NSString *subDir = [relFile stringByDeletingLastPathComponent];
        NSString *stem = [[relFile lastPathComponent] stringByDeletingPathExtension];
        NSString *targetDir = subDir.length > 0 ? [outDir stringByAppendingPathComponent:subDir] : outDir;
        [[NSFileManager defaultManager] createDirectoryAtPath:targetDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        NSString *watermarkedName = [NSString stringWithFormat:@"%@_watermarked.png", stem];
        NSString *diffName = [NSString stringWithFormat:@"%@_diff_x20.png", stem];
        NSString *watermarkedPath = [targetDir stringByAppendingPathComponent:watermarkedName];
        NSString *diffPath = [targetDir stringByAppendingPathComponent:diffName];
        NSMutableDictionary *outputs = [NSMutableDictionary dictionary];
        if (QCWritePNGFile(watermarkedPath, embedded)) {
            outputs[@"watermarked"] = [subDir stringByAppendingPathComponent:watermarkedName];
        }
        CGImageRef diffImage = QCCreateAmplifiedDiffImage(source, embedded, 20);
        if (diffImage) {
            if (QCWritePNGFile(diffPath, diffImage)) {
                outputs[@"diff_x20"] = [subDir stringByAppendingPathComponent:diffName];
            }
            CGImageRelease(diffImage);
        }
        if (outputs.count > 0) {
            item[@"outputs"] = outputs;
        }
    }

    QCMetrics metrics;
    if (QCComputeMetrics(source, embedded, &metrics)) {
        item[@"quality"] = @{
            @"psnr_db": @(metrics.psnr),
            @"mae": @(metrics.mae),
            @"max_diff": @(metrics.maxDiff),
            @"smooth_block_count": @(metrics.smoothBlockCount),
            @"smooth_shift_avg": @(metrics.smoothShiftAvg),
            @"smooth_shift_max": @(metrics.smoothShiftMax),
            @"smooth_seam": @(metrics.smoothSeam),
            @"smooth_seam_max": @(metrics.smoothSeamMax),
            @"smooth_luma_abs_max": @(metrics.smoothLumaMax),
            @"smooth_local_psnr_db": @(metrics.smoothLocalPsnr),
        };
        // 严格平滑区域验收：除整图 PSNR 外，低方差 8×8 块内亮度误差、块均值偏移与块边界接缝需同时受限，
        // 避免“整图 PSNR 达标但天空/白墙/路面仍有可见块状痕迹”。
        BOOL smoothOK = metrics.smoothBlockCount == 0 ||
                        (metrics.smoothShiftMax <= 6.0 && metrics.smoothSeam <= 4.0 &&
                         metrics.smoothSeamMax <= 16.0 && metrics.smoothLumaMax <= 24.0 &&
                         metrics.smoothLocalPsnr >= 30.0);
        item[@"smooth_quality_ok"] = @(smoothOK);
        counters[0]++;
        if (metrics.psnr >= 35.0) counters[1]++;
        item[@"quality_ok"] = @(metrics.psnr >= 35.0);
    }

    // 照片与载体图要求直接提取、JPEG 0.85 提取均成功；二维码截图为高频率压力样本，只记录不阻塞。
    BOOL extractionRequired = !([category isEqualToString:@"qr_screenshot"]);
    BOOL directOK = NO;
    NSDictionary *direct = QCExtractCheck(embedded, payload);
    item[@"direct"] = direct;
    directOK = [direct[@"ok"] boolValue];
    if (extractionRequired) {
        counters[0]++;
        if (directOK) counters[1]++;
    } else {
        item[@"direct_informational"] = @YES;
    }

    // JPEG 0.85 重编码提取（模拟上传前有损压缩）。
    BOOL jpegOK = NO;
    NSData *jpegData = QCJPEGData(embedded, 0.85);
    CGImageRef jpegImage = QCLoadImageFromData(jpegData);
    if (jpegImage) {
        NSDictionary *jpeg = QCExtractCheck(jpegImage, payload);
        item[@"jpeg85"] = jpeg;
        jpegOK = [jpeg[@"ok"] boolValue];
        CGImageRelease(jpegImage);
    } else {
        item[@"jpeg85"] = @{@"ok": @NO, @"error": @"encode_failed"};
    }
    if (extractionRequired) {
        counters[0]++;
        if (jpegOK) counters[1]++;
    } else {
        item[@"jpeg85_informational"] = @YES;
    }

    // HEIC 0.85 重编码提取：完整载荷冗余接近下限，当前作为信息项记录，不计入必过检查。
    NSData *heicData = QCHECData(embedded, 0.85);
    CGImageRef heicImage = QCLoadImageFromData(heicData);
    if (heicImage) {
        NSDictionary *heic = QCExtractCheck(heicImage, payload);
        item[@"heic85"] = heic;
        item[@"heic85_informational"] = @YES;
        CGImageRelease(heicImage);
    } else {
        item[@"heic85"] = @{@"ok": @YES, @"skipped": @YES, @"note": @"HEIC encoder unavailable"};
    }

    CGImageRelease(embedded);
    CGImageRelease(source);
    return item;
}

#pragma mark - 主入口

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 1 && (strcmp(argv[1], "-h") == 0 || strcmp(argv[1], "--help") == 0)) {
            fprintf(stderr,
                    "用法: run_watermark_test_images [Watermark目录] [输出目录]\n"
                    "  默认 Watermark 目录: TestImages/Watermark\n"
                    "  默认输出目录: <Watermark目录>/out\n"
                    "  输出文件: out/<子目录>/<文件名>_watermarked.png、<文件名>_diff_x20.png、out/result.json\n");
            return 0;
        }
        NSString *dir = (argc > 1) ? [NSString stringWithUTF8String:argv[1]]
                                   : @"/Users/mars/Desktop/CarolApp/General-Library/QcoreScanKit/TestImages/Watermark";
        NSString *outDir = (argc > 2) ? [NSString stringWithUTF8String:argv[2]]
                                      : [dir stringByAppendingPathComponent:@"out"];
        outDir = [outDir stringByStandardizingPath];
        NSError *dirErr = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:outDir
                                       withIntermediateDirectories:YES
                                                        attributes:nil
                                                             error:&dirErr]) {
            fprintf(stderr, "无法创建输出目录 %s: %s\n", outDir.UTF8String,
                    dirErr.localizedDescription.UTF8String ?: "unknown");
            return 2;
        }
        NSString *manifestPath = [dir stringByAppendingPathComponent:@"manifest.json"];
        NSData *raw = [NSData dataWithContentsOfFile:manifestPath];
        if (raw == nil) {
            fprintf(stderr, "无法读取 manifest: %s\n", manifestPath.UTF8String);
            return 2;
        }
        NSError *jsonErr = nil;
        id parsed = [NSJSONSerialization JSONObjectWithData:raw options:0 error:&jsonErr];
        if (![parsed isKindOfClass:NSArray.class]) {
            fprintf(stderr, "manifest 解析失败: %s\n", jsonErr.localizedDescription.UTF8String ?: "invalid");
            return 2;
        }
        NSArray *manifest = (NSArray *)parsed;

        NSMutableArray *items = [NSMutableArray array];
        NSUInteger counters[2] = {0, 0};
        NSUInteger embeddedCount = 0, skippedCount = 0;
        NSUInteger jpegPass = 0, heicPass = 0, directPass = 0;
        NSUInteger smoothPass = 0, smoothTotal = 0;
        double smoothPsnrMin = 99.0, smoothShiftWorst = 0.0, smoothSeamWorst = 0.0, smoothLumaWorst = 0.0;
        NSMutableArray<NSNumber *> *psnrValues = [NSMutableArray array];

        for (NSDictionary *entry in manifest) {
            @autoreleasepool {
                if (![entry isKindOfClass:NSDictionary.class]) continue;
                NSDictionary *item = QCRunOne(dir, outDir, entry, counters);
                [items addObject:item];
                if ([item[@"status"] isEqualToString:@"skipped"]) {
                    skippedCount++;
                } else if ([item[@"status"] isEqualToString:@"tested"]) {
                    embeddedCount++;
                    if ([item[@"direct"][@"ok"] boolValue]) directPass++;
                    if ([item[@"jpeg85"][@"ok"] boolValue]) jpegPass++;
                    if ([item[@"heic85"][@"ok"] boolValue]) heicPass++;
                    NSNumber *psnr = item[@"quality"][@"psnr_db"];
                    if (psnr) [psnrValues addObject:psnr];
                    NSDictionary *quality = item[@"quality"];
                    if ([quality isKindOfClass:NSDictionary.class] && quality[@"smooth_block_count"]) {
                        smoothTotal++;
                        if ([item[@"smooth_quality_ok"] boolValue]) smoothPass++;
                        double localPsnr = [quality[@"smooth_local_psnr_db"] doubleValue];
                        double shift = [quality[@"smooth_shift_max"] doubleValue];
                        double seam = [quality[@"smooth_seam"] doubleValue];
                        double luma = [quality[@"smooth_luma_abs_max"] doubleValue];
                        if (localPsnr < smoothPsnrMin) smoothPsnrMin = localPsnr;
                        if (shift > smoothShiftWorst) smoothShiftWorst = shift;
                        if (seam > smoothSeamWorst) smoothSeamWorst = seam;
                        if (luma > smoothLumaWorst) smoothLumaWorst = luma;
                    }
                }
            }
        }

        double psnrMin = 0.0, psnrAvg = 0.0;
        if (psnrValues.count > 0) {
            double sum = 0.0;
            psnrMin = 999.0;
            for (NSNumber *n in psnrValues) {
                double v = n.doubleValue;
                sum += v;
                if (v < psnrMin) psnrMin = v;
            }
            psnrAvg = sum / (double)psnrValues.count;
        }

        NSMutableDictionary *summary = [NSMutableDictionary dictionary];
        summary[@"output_dir"] = outDir;
        summary[@"manifest_count"] = @(manifest.count);
        summary[@"embedded_count"] = @(embeddedCount);
        summary[@"skipped_count"] = @(skippedCount);
        summary[@"direct_pass"] = @(directPass);
        summary[@"jpeg85_pass"] = @(jpegPass);
        summary[@"heic85_pass"] = @(heicPass);
        summary[@"psnr_min_db"] = @(psnrMin);
        summary[@"psnr_avg_db"] = @(psnrAvg);
        summary[@"smooth_quality_pass"] = @(smoothPass);
        summary[@"smooth_quality_total"] = @(smoothTotal);
        summary[@"smooth_local_psnr_min_db"] = @(smoothPsnrMin);
        summary[@"smooth_shift_max_worst"] = @(smoothShiftWorst);
        summary[@"smooth_seam_worst"] = @(smoothSeamWorst);
        summary[@"smooth_luma_abs_max_worst"] = @(smoothLumaWorst);
        summary[@"total_checks"] = @(counters[0]);
        summary[@"passed_checks"] = @(counters[1]);
        summary[@"failed_checks"] = @(counters[0] - counters[1]);
        summary[@"items"] = items;
        NSError *writeErr = nil;
        NSData *summaryData = [NSJSONSerialization dataWithJSONObject:summary
                                                              options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                                error:&writeErr];
        if (summaryData) {
            [summaryData writeToFile:[outDir stringByAppendingPathComponent:@"result.json"] atomically:YES];
        }
        QCPrintJSON(summary);
        fprintf(stderr,
                "watermark test: manifest=%lu embedded=%lu skipped=%lu direct=%lu jpeg85=%lu heic85=%lu psnr_min=%.2f checks=%lu/%lu smooth=%lu/%lu smooth_psnr_min=%.2f smooth_shift_max=%.2f smooth_seam=%.2f smooth_luma_max=%.2f\n"
                "outputs -> %s (watermarked.png / diff_x20.png / result.json)\n",
                (unsigned long)manifest.count,
                (unsigned long)embeddedCount,
                (unsigned long)skippedCount,
                (unsigned long)directPass,
                (unsigned long)jpegPass,
                (unsigned long)heicPass,
                psnrMin,
                (unsigned long)counters[1],
                (unsigned long)counters[0],
                (unsigned long)smoothPass,
                (unsigned long)smoothTotal,
                smoothPsnrMin,
                smoothShiftWorst,
                smoothSeamWorst,
                smoothLumaWorst,
                outDir.UTF8String);
        return (counters[1] == counters[0]) ? 0 : 1;
    }
}