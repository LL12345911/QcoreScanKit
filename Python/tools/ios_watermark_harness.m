//
//  ios_watermark_harness.m
//  QcoreScanKit Python 跨端一致性验证用 Objective-C 命令行驱动（macOS）。
//
//  由 Python/scripts/verify_ios_parity.py 自动编译与调用，不属于库目标源文件。
//  支持命令：
//  - carrier <kind> <width> <height> <outRaw>       输出确定性载体 RGBA 原始字节
//  - bblank <width> <height> <outPng>               输出中性灰空白载体 PNG
//  - wgen <payloadFile> <outPng> <w> <h> <algo> <luma>  生成 QCWatermark 载体图片
//  - wextract <inImage>                             提取 QCWatermark 载荷并输出 Base64
//  - bgen <payloadFile> <outPng> <w> <h> <luma>     生成 QCBlindWatermark 载体图片
//  - bembed <inImage> <payloadFile> <outPng> <luma>  在现有图片上嵌入盲水印
//  - bextract <inImage>                             提取盲水印载荷并输出 Base64
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import "QCWatermark.h"
#import "QCBlindWatermark.h"
#import "QCBlindWatermarkRecovery.h"
#import "QCCarrierRender.h"

static CGImageRef QCHarnessLoadImage(NSString *path) {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!source) {
        return NULL;
    }
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    CFRelease(source);
    return image;
}

static BOOL QCHarnessSavePNG(CGImageRef image, NSString *path) {
    if (!image) {
        return NO;
    }
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],
                                                                 CFSTR("public.png"), 1, NULL);
    if (!dest) {
        return NO;
    }
    CGImageDestinationAddImage(dest, image, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    return ok;
}

static NSString *QCHarnessReadPayload(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) {
        return nil;
    }
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static void QCHarnessPrintBase64(NSData *data) {
    if (!data) {
        return;
    }
    printf("%s\n", [data base64EncodedStringWithOptions:0].UTF8String);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "usage: ios_watermark_harness <command> ...\n");
            return 2;
        }
        NSString *cmd = [NSString stringWithUTF8String:argv[1]];
        if ([cmd isEqualToString:@"carrier"]) {
            if (argc < 6) return 2;
            int kind = atoi(argv[2]);
            int w = atoi(argv[3]);
            int h = atoi(argv[4]);
            NSString *out = [NSString stringWithUTF8String:argv[5]];
            if (w <= 0 || h <= 0) return 2;
            uint8_t *pixels = (uint8_t *)calloc((size_t)h, (size_t)w * 4);
            if (!pixels) return 1;
            QCCarrierRenderPixels(w, h, kind, pixels);
            NSData *data = [NSData dataWithBytes:pixels length:(size_t)h * (size_t)w * 4];
            free(pixels);
            if (![data writeToFile:out atomically:YES]) {
                fprintf(stderr, "write raw failed\n");
                return 1;
            }
            printf("OK\n");
            return 0;
        }
        if ([cmd isEqualToString:@"bblank"]) {
            if (argc < 5) return 2;
            int w = atoi(argv[2]);
            int h = atoi(argv[3]);
            NSString *out = [NSString stringWithUTF8String:argv[4]];
            NSError *err = nil;
            CGImageRef img = QCBlindWatermarkCreateBlankCarrierImage(w, h, &err);
            if (!img) {
                fprintf(stderr, "bblank fail: %s\n", err.localizedDescription.UTF8String);
                return 1;
            }
            BOOL ok = QCHarnessSavePNG(img, out);
            CGImageRelease(img);
            if (!ok) return 1;
            printf("OK\n");
            return 0;
        }
        if ([cmd isEqualToString:@"wgen"]) {
            if (argc < 8) return 2;
            NSString *payload = QCHarnessReadPayload([NSString stringWithUTF8String:argv[2]]);
            NSString *out = [NSString stringWithUTF8String:argv[3]];
            int w = atoi(argv[4]);
            int h = atoi(argv[5]);
            int algo = atoi(argv[6]);
            int luma = atoi(argv[7]);
            if (!payload) return 1;
            QCWatermarkOptions opts = QCWatermarkOptionsDefault();
            opts.algorithm = (QCWatermarkAlgorithm)algo;
            opts.lumaOnly = luma ? YES : NO;
            // P5 可选开关（缺省关闭）：argv[8]=adaptiveStrength argv[9]=textureVisibility
            // P6 可选开关（缺省关闭）：argv[10]=frameEcc argv[11]=saturationHeadroom
            if (argc >= 9) opts.adaptiveStrength = atoi(argv[8]) ? YES : NO;
            if (argc >= 10) opts.textureVisibility = atoi(argv[9]) ? YES : NO;
            if (argc >= 11) opts.frameEcc = atoi(argv[10]) ? YES : NO;
            if (argc >= 12) opts.saturationHeadroom = atoi(argv[11]) ? YES : NO;
            if (argc >= 13) opts.highlightHeadroom = atoi(argv[12]) ? YES : NO;
            // P13 可选开关（缺省关闭）：argv[13]=downscaleRobust
            if (argc >= 14) opts.downscaleRobust = atoi(argv[13]) ? YES : NO;
            NSError *err = nil;
            CGImageRef img = QCWatermarkCreateCarrierImage(payload, w, h, &opts, &err);
            if (!img) {
                fprintf(stderr, "wgen fail: %s\n", err.localizedDescription.UTF8String);
                return 1;
            }
            BOOL ok = QCHarnessSavePNG(img, out);
            CGImageRelease(img);
            if (!ok) return 1;
            printf("OK\n");
            return 0;
        }
        if ([cmd isEqualToString:@"wextract"]) {
            if (argc < 3) return 2;
            CGImageRef img = QCHarnessLoadImage([NSString stringWithUTF8String:argv[2]]);
            if (!img) {
                fprintf(stderr, "load failed\n");
                return 1;
            }
            NSError *err = nil;
            QCWatermarkResult *result = QCWatermarkExtract(img, &err);
            CGImageRelease(img);
            if (!result) {
                fprintf(stderr, "wextract fail: %s\n", err.localizedDescription.UTF8String);
                return 1;
            }
            NSData *data = [result.text dataUsingEncoding:NSUTF8StringEncoding];
            QCHarnessPrintBase64(data);
            return 0;
        }
        if ([cmd isEqualToString:@"bgen"]) {
            if (argc < 7) return 2;
            NSString *payload = QCHarnessReadPayload([NSString stringWithUTF8String:argv[2]]);
            NSString *out = [NSString stringWithUTF8String:argv[3]];
            int w = atoi(argv[4]);
            int h = atoi(argv[5]);
            int luma = atoi(argv[6]);
            if (!payload) return 1;
            QCBlindWatermarkOptions opts = QCBlindWatermarkOptionsDefault();
            opts.lumaOnly = luma ? YES : NO;
            // P5 可选开关（缺省关闭）：argv[7]=visibilityOptimized argv[8]=adaptiveStrength argv[9]=textureVisibility
            // P6 可选开关（缺省关闭）：argv[10]=frameEcc argv[11]=saturationHeadroom
            if (argc >= 8) opts.visibilityOptimized = atoi(argv[7]) ? YES : NO;
            if (argc >= 9) opts.adaptiveStrength = atoi(argv[8]) ? YES : NO;
            if (argc >= 10) opts.textureVisibility = atoi(argv[9]) ? YES : NO;
            if (argc >= 11) opts.frameEcc = atoi(argv[10]) ? YES : NO;
            if (argc >= 12) opts.saturationHeadroom = atoi(argv[11]) ? YES : NO;
            if (argc >= 13) opts.highlightHeadroom = atoi(argv[12]) ? YES : NO;
            // P13 可选开关（缺省关闭）：argv[13]=downscaleRobust
            if (argc >= 14) opts.downscaleRobust = atoi(argv[13]) ? YES : NO;
            NSError *err = nil;
            CGImageRef img = QCBlindWatermarkCreateCarrierImage(payload, w, h, &opts, &err);
            if (!img) {
                fprintf(stderr, "bgen fail: %s\n", err.localizedDescription.UTF8String);
                return 1;
            }
            BOOL ok = QCHarnessSavePNG(img, out);
            CGImageRelease(img);
            if (!ok) return 1;
            printf("OK\n");
            return 0;
        }
        if ([cmd isEqualToString:@"bembed"]) {
            if (argc < 6) return 2;
            CGImageRef src = QCHarnessLoadImage([NSString stringWithUTF8String:argv[2]]);
            NSString *payload = QCHarnessReadPayload([NSString stringWithUTF8String:argv[3]]);
            NSString *out = [NSString stringWithUTF8String:argv[4]];
            int luma = atoi(argv[5]);
            if (!src || !payload) return 1;
            QCBlindWatermarkOptions opts = QCBlindWatermarkOptionsDefault();
            opts.lumaOnly = luma ? YES : NO;
            // P6 可选开关（缺省关闭）：argv[6]=frameEcc argv[7]=saturationHeadroom argv[8]=highlightHeadroom
            if (argc >= 7) opts.frameEcc = atoi(argv[6]) ? YES : NO;
            if (argc >= 8) opts.saturationHeadroom = atoi(argv[7]) ? YES : NO;
            if (argc >= 9) opts.highlightHeadroom = atoi(argv[8]) ? YES : NO;
            // P13 可选开关（缺省关闭）：argv[9]=downscaleRobust
            if (argc >= 10) opts.downscaleRobust = atoi(argv[9]) ? YES : NO;
            NSError *err = nil;
            CGImageRef img = QCBlindWatermarkEmbedImage(src, payload, &opts, &err);
            CGImageRelease(src);
            if (!img) {
                fprintf(stderr, "bembed fail: %s\n", err.localizedDescription.UTF8String);
                return 1;
            }
            BOOL ok = QCHarnessSavePNG(img, out);
            CGImageRelease(img);
            if (!ok) return 1;
            printf("OK\n");
            return 0;
        }
        if ([cmd isEqualToString:@"wlayers"]) {
            if (argc < 6) return 2;
            CGImageRef src = QCHarnessLoadImage([NSString stringWithUTF8String:argv[2]]);
            NSString *dctPayload = QCHarnessReadPayload([NSString stringWithUTF8String:argv[3]]);
            NSString *blindPayload = QCHarnessReadPayload([NSString stringWithUTF8String:argv[4]]);
            NSString *out = [NSString stringWithUTF8String:argv[5]];
            if (!src || !dctPayload || !blindPayload) return 1;
            NSArray<QCWatermarkLayer *> *layers = @[
                [QCWatermarkLayer layerWithPayload:dctPayload algorithm:QCWatermarkAlgorithmDCTDifferential],
                [QCWatermarkLayer layerWithPayload:blindPayload algorithm:QCWatermarkAlgorithmBlindDWT],
            ];
            NSError *err = nil;
            CGImageRef result = QCWatermarkEmbedLayers(src, layers, &err);
            CGImageRelease(src);
            if (!result) {
                fprintf(stderr, "wlayers fail: %s\n", err.localizedDescription.UTF8String);
                return 1;
            }
            BOOL ok = QCHarnessSavePNG(result, out);
            CGImageRelease(result);
            if (!ok) return 1;
            printf("OK\n");
            return 0;
        }
        if ([cmd isEqualToString:@"wlayersextract"]) {
            if (argc < 3) return 2;
            CGImageRef img = QCHarnessLoadImage([NSString stringWithUTF8String:argv[2]]);
            if (!img) return 1;
            NSError *err = nil;
            NSArray<QCWatermarkResult *> *results = QCWatermarkExtractLayers(img, &err);
            CGImageRelease(img);
            if (!results) {
                fprintf(stderr, "wlayersextract fail: %s\n", err.localizedDescription.UTF8String);
                return 1;
            }
            for (QCWatermarkResult *r in results) {
                NSData *textData = [r.text dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
                printf("%ld\t%s\n", (long)r.algorithm,
                       [textData base64EncodedStringWithOptions:0].UTF8String ?: "");
            }
            return 0;
        }
        if ([cmd isEqualToString:@"wgeomsearch"]) {
            if (argc < 4) return 2;
            CGImageRef img = QCHarnessLoadImage([NSString stringWithUTF8String:argv[2]]);
            if (!img) return 1;
            NSTimeInterval timeout = atof(argv[3]);
            NSError *err = nil;
            QCWatermarkResult *result = QCWatermarkExtractWithGeometrySearch(img, timeout, &err);
            CGImageRelease(img);
            if (!result) {
                fprintf(stderr, "wgeomsearch fail: %s\n", err.localizedDescription.UTF8String);
                return 1;
            }
            NSData *data = [result.text dataUsingEncoding:NSUTF8StringEncoding];
            QCHarnessPrintBase64(data);
            return 0;
        }
        if ([cmd isEqualToString:@"bextract"]) {
            if (argc < 3) return 2;
            CGImageRef img = QCHarnessLoadImage([NSString stringWithUTF8String:argv[2]]);
            if (!img) {
                fprintf(stderr, "load failed\n");
                return 1;
            }
            NSError *err = nil;
            QCBlindWatermarkResult *result = QCBlindWatermarkExtract(img, NULL, &err);
            CGImageRelease(img);
            if (!result) {
                fprintf(stderr, "bextract fail: %s\n", err.localizedDescription.UTF8String);
                return 1;
            }
            QCHarnessPrintBase64(result.payloadData);
            return 0;
        }
        if ([cmd isEqualToString:@"bextract_adaptive"]) {
            if (argc < 3) return 2;
            CGImageRef img = QCHarnessLoadImage([NSString stringWithUTF8String:argv[2]]);
            if (!img) {
                fprintf(stderr, "load failed\n");
                return 1;
            }
            NSError *err = nil;
            QCBlindWatermarkResult *result = QCBlindWatermarkExtractAdaptive(img, NULL, &err);
            CGImageRelease(img);
            if (!result) {
                fprintf(stderr, "bextract_adaptive fail: %s\n", err.localizedDescription.UTF8String);
                return 1;
            }
            QCHarnessPrintBase64(result.payloadData);
            return 0;
        }
        if ([cmd isEqualToString:@"brecover"]) {
            if (argc < 4) return 2;
            CGImageRef attacked = QCHarnessLoadImage([NSString stringWithUTF8String:argv[2]]);
            CGImageRef reference = QCHarnessLoadImage([NSString stringWithUTF8String:argv[3]]);
            if (!attacked || !reference) {
                if (attacked) CGImageRelease(attacked);
                if (reference) CGImageRelease(reference);
                fprintf(stderr, "load failed\n");
                return 1;
            }
            QCBlindWatermarkRegistrationOptions regOpts = QCBlindWatermarkRegistrationOptionsDefault();
            regOpts.enabled = YES;
            NSError *err = nil;
            QCBlindWatermarkResult *result = QCBlindWatermarkRecoverWithReference(attacked, reference, &regOpts, &err);
            CGImageRelease(attacked);
            CGImageRelease(reference);
            if (!result) {
                fprintf(stderr, "brecover fail: %s\n", err.localizedDescription.UTF8String);
                return 1;
            }
            QCHarnessPrintBase64(result.payloadData);
            return 0;
        }
        fprintf(stderr, "unknown command\n");
        return 2;
    }
}