//
//  run_oned_test_images.m
//  QcoreScanKit
//
//  读取 TestImages/OneD/manifest.json，使用 QC1D 公开 API 校验全部一维码测试图。
//
//  编译与运行示例：
//    clang -fobjc-arc -fmodules -isysroot "$(xcrun --show-sdk-path)" \
//      -I QcoreScanKit/Classes/Core/Public -I QcoreScanKit/Classes/Core/OneD \
//      -framework Foundation -framework CoreGraphics -framework ImageIO \
//      QcoreScanKit/Classes/Core/OneD/QC1D.m Scripts/run_oned_test_images.m \
//      -o /tmp/run_oned_test_images
//    /tmp/run_oned_test_images TestImages/OneD
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import "QC1D.h"

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "用法: run_oned_test_images <TestImages/OneD 目录>\n");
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

            QC1DOptions options = QC1DOptionsDefault();
            options.multi = [entry[@"multi"] boolValue];
            options.maxResults = options.multi ? 4 : 1;
            NSError *error = nil;
            NSArray<QC1DResult *> *results =
                image ? QC1DDecodeAll(image, &options, &error) : nil;
            NSMutableArray<NSString *> *texts = [NSMutableArray array];
            for (QC1DResult *result in results) {
                [texts addObject:result.text];
            }
            NSArray<NSString *> *expected = entry[@"expected"];
            BOOL expectNoDecode = [entry[@"expect_no_decode"] boolValue];
            NSSet<NSString *> *gotSet = [NSSet setWithArray:texts];
            NSSet<NSString *> *wantSet = [NSSet setWithArray:expected];
            BOOL ok = expectNoDecode
                ? (results != nil && results.count == 0)
                : (results != nil && [gotSet isEqualToSet:wantSet] && results.count == expected.count);
            QC1DResult *first = results.firstObject;
            NSString *expectedAddon = entry[@"expected_addon"];
            if (ok && [expectedAddon isKindOfClass:[NSString class]]) {
                ok = [first.addonText isEqualToString:expectedAddon];
            }
            NSString *expectedISSN = entry[@"expected_issn"];
            if (ok && [expectedISSN isKindOfClass:[NSString class]]) {
                ok = [[QC1DISSNFromEAN13(first.text) copy] isEqualToString:expectedISSN];
            }
            NSString *expectedBookKind = entry[@"expected_book_kind"];
            if (ok && [expectedBookKind isKindOfClass:[NSString class]]) {
                QC1DBookCodeKind kind = QC1DClassifyBookCode(first.text);
                NSString *kindName = kind == QC1DBookCodeKindISBN13 ? @"ISBN13"
                    : kind == QC1DBookCodeKindISBN10 ? @"ISBN10"
                    : kind == QC1DBookCodeKindISSN ? @"ISSN" : @"Unknown";
                ok = [kindName isEqualToString:expectedBookKind];
            }

            NSString *summary = [texts componentsJoinedByString:@","];
            if (first.addonText.length > 0) {
                summary = [summary stringByAppendingFormat:@" +%@", first.addonText];
            }
            printf("%s %s -> %s\n",
                   ok ? "PASS" : "FAIL",
                   file.UTF8String ?: "unknown",
                   summary.UTF8String ?: "");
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
        printf("OneD 测试图校验完成：%d 通过，%d 失败\n", passed, failures);
        return failures > 0 ? 1 : 0;
    }
}