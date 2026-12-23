//
//  run_twod_test_images.m
//  QcoreScanKit
//
//  读取 TestImages/TwoD/manifest.json，使用 QC2D 公开 API 校验全部二维码测试图。
//
//  编译与运行示例：
//    xcrun clang -fobjc-arc -fmodules -isysroot "$(xcrun --show-sdk-path)" \
//      -I QcoreScanKit/Classes/Core/TwoD \
//      -framework Foundation -framework CoreGraphics -framework ImageIO -framework Vision \
//      QcoreScanKit/Classes/Core/TwoD/QC2D.m Scripts/run_twod_test_images.m \
//      -o /tmp/run_twod_test_images
//    /tmp/run_twod_test_images TestImages/TwoD
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import "QC2D.h"

/// 返回码制名称，用于核对 manifest 的 expected_type。
/// @param type 码制枚举。
/// @return 返回稳定名称。
static NSString *QCRunTypeName(QC2DBarcodeType type) {
    switch (type) {
        case QC2DBarcodeTypePDF417: return @"PDF417";
        case QC2DBarcodeTypeDataMatrix: return @"DataMatrix";
        case QC2DBarcodeTypeAztec: return @"Aztec";
        default: return @"unknown";
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "用法: run_twod_test_images <TestImages/TwoD 目录>\n");
            return 2;
        }
        NSString *directory = [NSString stringWithUTF8String:argv[1]];
        NSString *manifestPath = [directory stringByAppendingPathComponent:@"manifest.json"];
        NSData *manifestData = [NSData dataWithContentsOfFile:manifestPath];
        if (!manifestData) {
            fprintf(stderr, "无法读取 manifest: %s\n", manifestPath.UTF8String ?: "unknown");
            return 2;
        }
        NSError *jsonError = nil;
        NSArray<NSDictionary *> *entries =
            [NSJSONSerialization JSONObjectWithData:manifestData options:0 error:&jsonError];
        if (![entries isKindOfClass:[NSArray class]]) {
            fprintf(stderr, "manifest 解析失败: %s\n", jsonError.localizedDescription.UTF8String ?: "unknown");
            return 2;
        }

        int failures = 0;
        int passed = 0;
        for (NSDictionary *entry in entries) {
            NSString *file = entry[@"file"];
            if (![file isKindOfClass:[NSString class]]) {
                continue;
            }
            NSString *path = [directory stringByAppendingPathComponent:file];
            NSURL *url = [NSURL fileURLWithPath:path];
            CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
            CGImageRef image = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;

            QC2DOptions options = QC2DOptionsDefault();
            options.multi = [entry[@"multi"] boolValue];
            options.maxResults = options.multi ? 8 : 1;
            NSError *error = nil;
            NSArray<QC2DResult *> *results =
                image ? QC2DDecodeAll(image, &options, &error) : nil;
            NSMutableArray<NSString *> *texts = [NSMutableArray array];
            NSMutableArray<NSString *> *types = [NSMutableArray array];
            for (QC2DResult *result in results) {
                [texts addObject:result.text];
                [types addObject:QCRunTypeName(result.symbology)];
            }
            NSArray<NSString *> *expected = entry[@"expected"];
            BOOL expectNoDecode = [entry[@"expect_no_decode"] boolValue];
            NSSet<NSString *> *gotSet = [NSSet setWithArray:texts];
            NSSet<NSString *> *wantSet = [NSSet setWithArray:expected];
            BOOL ok = expectNoDecode
                ? (results != nil && results.count == 0 && error.code == QC2DErrorNotFound)
                : (results != nil && [gotSet isEqualToSet:wantSet] && results.count == expected.count);
            NSString *expectedType = entry[@"expected_type"];
            if (ok && !expectNoDecode && [expectedType isKindOfClass:[NSString class]] &&
                expectedType.length > 0) {
                for (NSString *type in types) {
                    if (![type isEqualToString:expectedType]) {
                        ok = NO;
                        break;
                    }
                }
            }

            printf("%s %s -> %s%s%s\n",
                   ok ? "PASS" : "FAIL",
                   file.UTF8String ?: "unknown",
                   [types componentsJoinedByString:@","].UTF8String ?: "",
                   types.count > 0 ? " : " : "",
                   [texts componentsJoinedByString:@","].UTF8String ?: "");
            if (ok) {
                passed++;
            } else {
                failures++;
            }
            if (image) {
                CGImageRelease(image);
            }
            if (source) {
                CFRelease(source);
            }
        }
        printf("TwoD 测试图校验完成：%d 通过，%d 失败\n", passed, failures);
        return failures > 0 ? 1 : 0;
    }
}
