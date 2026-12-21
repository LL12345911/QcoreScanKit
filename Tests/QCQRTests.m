//
//  QCQRTests.m
//  QCoreTests
//
//  顶层 API 集成测试，移植自 Go 版 qore_test.go。
//

#import <XCTest/XCTest.h>
#import "QCQR.h"

static NSString *QCTestGoRepoPath(NSString *relative) {
    // 测试源码位于 <repo>/Tests/QCQRTests.m；Go 参考仓库通常位于用户桌面的 qcore-main。
    // 兼容仓库位于 Desktop 下或更深层子目录（如 Desktop/CarolApp/General-Library/QcoreScanKit）。
    NSString *thisFile = [NSString stringWithUTF8String:__FILE__];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *desktop = [NSHomeDirectory() stringByAppendingPathComponent:@"Desktop"];
    NSString *candidate = [[desktop stringByAppendingPathComponent:@"qcore-main"] stringByAppendingPathComponent:relative];
    if ([fm fileExistsAtPath:candidate]) {
        return candidate;
    }
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    NSString *dir = [thisFile stringByDeletingLastPathComponent];
    for (int i = 0; i < 6; i++) {
        dir = [dir stringByDeletingLastPathComponent];
        if (dir.length == 0 || [dir isEqualToString:@"/"]) { break; }
        [dirs addObject:dir];
    }
    for (NSString *base in dirs) {
        NSString *p = [[base stringByAppendingPathComponent:@"qcore-main"] stringByAppendingPathComponent:relative];
        if ([fm fileExistsAtPath:p]) {
            return p;
        }
    }
    return candidate;
}

@interface QCQRTests : XCTestCase
@end

@implementation QCQRTests

- (void)testDecodeSyntheticSample {
    NSString *sample = QCTestGoRepoPath(@"benchmark/synthetic/test_images/url__A01_doc_center.png");
    if (![NSFileManager.defaultManager fileExistsAtPath:sample]) {
        return; // 合成基准图未生成时跳过
    }
    NSError *err = nil;
    NSArray<QCQRResult *> *res = QCQRDecodeFile(sample, NULL, &err);
    XCTAssertNotNil(res, @"DecodeFile error: %@", err);
    XCTAssertEqual(res.count, (NSUInteger)1);
    XCTAssertTrue(res.firstObject.decoded);
    XCTAssertEqualObjects(res.firstObject.text, @"https://example.com/product/12345");
}

- (void)testDecodeBarrelDistortion {
    NSString *filename = @"dense_600__C10_barrel.png";
    NSString *dir = QCTestGoRepoPath(@"benchmark/synthetic/test_images");
    NSString *sample = [dir stringByAppendingPathComponent:filename];
    if (![NSFileManager.defaultManager fileExistsAtPath:sample]) {
        return; // 合成基准图未生成时跳过
    }
    NSData *manifestData = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"manifest.json"]];
    if (manifestData == nil) {
        XCTFail(@"missing manifest.json");
        return;
    }
    NSArray *entries = [NSJSONSerialization JSONObjectWithData:manifestData options:0 error:nil];
    NSString *want = nil;
    for (NSDictionary *entry in entries) {
        if ([entry[@"filename"] isEqual:filename]) {
            id exp = entry[@"expected"];
            if ([exp isKindOfClass:NSString.class]) {
                want = exp;
            } else if ([exp isKindOfClass:NSArray.class] && [exp count] == 1) {
                want = exp[0];
            }
            break;
        }
    }
    XCTAssertNotNil(want, @"missing expected payload in synthetic manifest");
    if (want == nil) { return; }
    for (int mi = 0; mi < 2; mi++) {
        QCQROptions opts = QCQROptionsDefault();
        opts.multi = (mi == 1);
        NSError *err = nil;
        NSArray<QCQRResult *> *results = QCQRDecodeRawFile(sample, &opts, &err);
        XCTAssertNotNil(results, @"DecodeRawFile error: %@", err);
        XCTAssertEqual(results.count, (NSUInteger)1, @"multi=%d count", mi);
        XCTAssertTrue(results.firstObject.decoded, @"multi=%d decoded", mi);
        XCTAssertEqualObjects(results.firstObject.text, want, @"multi=%d text", mi);
    }
}

- (void)testDecodeNilAndBlank {
    NSError *err = nil;
    XCTAssertNil(QCQRDecode(NULL, NULL, &err), @"expected error for NULL image");
    XCTAssertEqualObjects(err.domain, QCoreErrorDomain);
    XCTAssertEqual(err.code, QCoreErrorNilImage);
    XCTAssertEqualObjects(err.localizedDescription, @"qore: nil image");

    // 100x100 纯白图像
    QCGrayImage *blank = [[QCGrayImage alloc] initWithWidth:100 height:100];
    for (int i = 0; i < 100 * 100; i++) { blank.mutablePix[i] = 255; }
    err = nil;
    QCQRResult *one = QCQRDecodeGray(blank, NULL, &err);
    XCTAssertNil(one);
    XCTAssertEqualObjects(err.domain, QCoreErrorDomain);
    XCTAssertEqual(err.code, QCoreErrorNotFound);
    XCTAssertEqualObjects(err.localizedDescription, @"qore: no QR code found");

    err = nil;
    QCQROptions multi = QCQROptionsDefault();
    NSArray<QCQRResult *> *all = QCQRDecodeAllGray(blank, &multi, &err);
    XCTAssertNil(err);
    XCTAssertEqual(all.count, (NSUInteger)0, @"blank should yield 0 results");

    // 32x32 白底单黑点
    QCGrayImage *dot = [[QCGrayImage alloc] initWithWidth:32 height:32];
    for (int i = 0; i < 32 * 32; i++) { dot.mutablePix[i] = 255; }
    dot.mutablePix[10 * 32 + 10] = 0;
    err = nil;
    all = QCQRDecodeAllGray(dot, NULL, &err);
    XCTAssertNil(err);
    XCTAssertEqual(all.count, (NSUInteger)0, @"noise dot should yield 0 results");
}

- (void)testIssue1 {
    NSString *path = QCTestGoRepoPath(@"testdata/issue1.png");
    XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:path], @"missing %@", path);
    for (int mi = 0; mi < 2; mi++) {
        NSError *err = nil;
        NSArray<QCQRResult *> *res = nil;
        if (mi == 0) {
            res = QCQRDecodeFile(path, NULL, &err);
        } else {
            QCQROptions opts = QCQROptionsDefault();
            res = QCQRDecodeFile(path, &opts, &err);
        }
        XCTAssertNil(err, @"opts=%d err", mi);
        XCTAssertEqual(res.count, (NSUInteger)1, @"opts=%d count", mi);
        XCTAssertEqualObjects(res.firstObject.text, @"https://example.com", @"opts=%d text", mi);
    }
}

@end