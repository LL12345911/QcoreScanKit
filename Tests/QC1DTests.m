//
//  QC1DTests.m
//  QCoreTests
//
//  OneD 一维码模块测试：公开选项、结果模型、错误语义与后续码制/扫描用例。
//

#import <XCTest/XCTest.h>
#import "QC1D.h"

@interface QC1DTests : XCTestCase
@end

@implementation QC1DTests

- (void)testDefaultOptions {
    QC1DOptions options = QC1DOptionsDefault();
    XCTAssertFalse(options.multi);
    XCTAssertEqual(options.enabledTypes, (NSUInteger)QC1DBarcodeTypeMaskAll);
    XCTAssertEqual(options.maxResults, 1);
    XCTAssertEqual(options.timeBudgetMs, 0.0);
}

- (void)testNilGrayReturnsNilImageError {
    NSError *error = nil;
    QC1DResult *result = QC1DDecodeGray(NULL, 10, 10, 10, NULL, &error);
    XCTAssertNil(result);
    XCTAssertEqualObjects(error.domain, QC1DErrorDomain);
    XCTAssertEqual(error.code, QC1DErrorNilImage);
}

- (void)testInvalidGeometryReturnsInvalidArgumentError {
    uint8_t pixel = 0;
    NSError *error = nil;
    NSArray<QC1DResult *> *results = QC1DDecodeGrayAll(&pixel, 10, 10, 4, NULL, &error);
    XCTAssertNil(results);
    XCTAssertEqualObjects(error.domain, QC1DErrorDomain);
    XCTAssertEqual(error.code, QC1DErrorInvalidArgument);
}

- (void)testBlankGrayReturnsNotFoundError {
    uint8_t line[64] = {0};
    NSError *error = nil;
    QC1DResult *result = QC1DDecodeGray(line, 64, 1, 64, NULL, &error);
    XCTAssertNil(result);
    XCTAssertEqualObjects(error.domain, QC1DErrorDomain);
    XCTAssertEqual(error.code, QC1DErrorNotFound);
}

- (void)testResultModelAndJSONDictionary {
    QC1DQuad quad = {
        .topLeft = {1.0, 2.0},
        .topRight = {11.0, 2.0},
        .bottomRight = {11.0, 8.0},
        .bottomLeft = {1.0, 8.0},
    };
    NSData *raw = [@"1234567890128" dataUsingEncoding:NSUTF8StringEncoding];
    QC1DResult *result = [[QC1DResult alloc] initWithText:@"1234567890128"
                                                 rawBytes:raw
                                                symbology:QC1DBarcodeTypeEAN13
                                                     quad:quad
                                              orientation:0.0];
    XCTAssertEqual(result.symbology, QC1DBarcodeTypeEAN13);
    XCTAssertTrue(result.decoded);
    XCTAssertEqualObjects(result.text, @"1234567890128");
    XCTAssertEqual([result pointAtIndex:2].x, 11.0);
    XCTAssertEqual([result pointAtIndex:2].y, 8.0);
    NSDictionary<NSString *, id> *json = [result jsonDictionary];
    XCTAssertEqualObjects(json[@"text"], @"1234567890128");
    XCTAssertEqualObjects(json[@"symbology"], @"EAN-13");
    XCTAssertEqualObjects(json[@"orientation"], @0.0);
    XCTAssertEqualObjects(json[@"decoded"], @YES);
    XCTAssertNotNil(json[@"raw_bytes"]);
}

@end