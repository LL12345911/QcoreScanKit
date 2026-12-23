//
//  QC1DTests.m
//  QCoreTests
//
//  OneD 一维码模块测试：公开选项、结果模型、错误语义与后续码制/扫描用例。
//

#import <XCTest/XCTest.h>
#import <string.h>
#import "QC1D.h"
#import "QC1DEAN.h"
#import "QC1DCode128.h"
#import "QC1DCode39.h"

/// 将 0/1 位串追加为交替条空宽度；1 表示 bar，0 表示 space。
/// @param bits 位串。
/// @param length 位串长度。
/// @param runs 输出运行宽度数组。
/// @param runCount 输入当前段数，输出追加后的段数。
static void QCTestAppendBitRuns(const char *bits, int length, int *runs, int *runCount) {
    int index = 0;
    while (index < length) {
        char bit = bits[index];
        int width = 1;
        index++;
        while (index < length && bits[index] == bit) {
            width++;
            index++;
        }
        runs[(*runCount)++] = width;
    }
}

/// 将 13 位 EAN-13 数字编码为 95 模块位串。
/// @param digits 13 位数字字符串。
/// @param bits 输出位串缓冲，至少 96 字节。
static void QCTestEncodeEAN13Bits(const char *digits, char *bits) {
    static const char *const L[10] = {
        "0001101", "0011001", "0010011", "0111101", "0100011",
        "0110001", "0101111", "0111011", "0110111", "0001011",
    };
    static const char *const G[10] = {
        "0100111", "0110011", "0011011", "0100001", "0011101",
        "0111001", "0000101", "0010001", "0001001", "0010111",
    };
    static const char *const R[10] = {
        "1110010", "1100110", "1101100", "1000010", "1011100",
        "1001110", "1010000", "1000100", "1001000", "1110100",
    };
    static const char *const parity[10] = {
        "LLLLLL", "LLGLGG", "LLGGLG", "LLGGGL", "LGLLGG",
        "LGGLLG", "LGGGLL", "LGLGLG", "LGLGGL", "LGGLGL",
    };
    size_t pos = 0;
    strcpy(bits + pos, "101");
    pos += 3;
    int first = digits[0] - '0';
    for (int i = 1; i <= 6; i++) {
        int digit = digits[i] - '0';
        const char *pattern = (parity[first][i - 1] == 'L') ? L[digit] : G[digit];
        strcpy(bits + pos, pattern);
        pos += 7;
    }
    strcpy(bits + pos, "01010");
    pos += 5;
    for (int i = 7; i <= 12; i++) {
        int digit = digits[i] - '0';
        strcpy(bits + pos, R[digit]);
        pos += 7;
    }
    strcpy(bits + pos, "101");
    pos += 3;
    bits[pos] = '\0';
}

/// 将 Code 128 符号序列编码为条空宽度数组。
/// @param data 数据符号数组（不含 start/checksum/stop）。
/// @param count 数据符号数量。
/// @param startValue 起始符 103/104/105。
/// @param checksumDelta 校验位偏移；0 为合法，非 0 用于构造错误校验。
/// @param runs 输出条空宽度。
/// @param runCount 输出段数。
static void QCTestEncodeCode128(const int *data, int count, int startValue, int checksumDelta,
                                int *runs, int *runCount) {
    int symbols[256];
    int symbolCount = 0;
    symbols[symbolCount++] = startValue;
    int checksum = startValue % 103;
    for (int i = 0; i < count; i++) {
        symbols[symbolCount++] = data[i];
        checksum = (checksum + data[i] * (i + 1)) % 103;
    }
    symbols[symbolCount++] = (checksum + checksumDelta) % 103;
    symbols[symbolCount++] = 106;
    int outCount = 0;
    for (int i = 0; i < symbolCount; i++) {
        const char *pattern = QC1DCode128Patterns[symbols[i]];
        for (int j = 0; pattern[j] != '\0'; j++) {
            runs[outCount++] = pattern[j] - '0';
        }
    }
    *runCount = outCount;
}

/// 将 Code 39 字符转换为宽窄掩码。
/// @param ch 标准字符或 '*'。
/// @return 9 元素掩码，未知字符返回 -1。
static int QCTestCode39Encoding(char ch) {
    if (ch == '*') {
        return QC1D_CODE39_ASTERISK;
    }
    for (int i = 0; i < 43; i++) {
        if (QC1DCode39Alphabet[i] == ch) {
            return QC1DCode39Encodings[i];
        }
    }
    return -1;
}

/// 将 Code 39 文本编码为条空宽度数组（含起止符）。
/// @param text 数据文本。
/// @param wide 宽元素宽度（窄固定为 1）。
/// @param runs 输出条空宽度。
/// @param runCount 输出段数。
static void QCTestEncodeCode39(const char *text, int wide, int *runs, int *runCount) {
    size_t length = strlen(text);
    int outCount = 0;
    for (size_t i = 0; i < length + 2; i++) {
        char ch = (i == 0 || i == length + 1) ? '*' : text[i - 1];
        int encoding = QCTestCode39Encoding(ch);
        for (int bit = 0; bit < 9; bit++) {
            bool isWide = ((encoding >> (8 - bit)) & 1) != 0;
            runs[outCount++] = isWide ? wide : 1;
        }
        if (i < length + 1) {
            runs[outCount++] = 1;
        }
    }
    *runCount = outCount;
}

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

- (void)testDecodeEAN13Runs {
    char bits[128] = {0};
    QCTestEncodeEAN13Bits("4006381333931", bits);
    int runs[128] = {0};
    int runCount = 0;
    QCTestAppendBitRuns(bits, (int)strlen(bits), runs, &runCount);
    XCTAssertEqual(runCount, 59);
    char text[32] = {0};
    bool isUPC = false;
    XCTAssertTrue(QC1DDecodeEANRuns(runs, runCount, text, sizeof(text), &isUPC));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"4006381333931");
    XCTAssertFalse(isUPC);
}

- (void)testDecodeUPCAAsLeadingZeroEAN13 {
    char bits[128] = {0};
    QCTestEncodeEAN13Bits("0036000291452", bits);
    int runs[128] = {0};
    int runCount = 0;
    QCTestAppendBitRuns(bits, (int)strlen(bits), runs, &runCount);
    char text[32] = {0};
    bool isUPC = false;
    XCTAssertTrue(QC1DDecodeEANRuns(runs, runCount, text, sizeof(text), &isUPC));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"0036000291452");
    XCTAssertTrue(isUPC);
}

- (void)testDecodeEAN13RejectsBadChecksumAndShortRuns {
    char bits[128] = {0};
    QCTestEncodeEAN13Bits("4006381333932", bits);
    int runs[128] = {0};
    int runCount = 0;
    QCTestAppendBitRuns(bits, (int)strlen(bits), runs, &runCount);
    char text[32] = {0};
    bool isUPC = false;
    XCTAssertFalse(QC1DDecodeEANRuns(runs, runCount, text, sizeof(text), &isUPC));
    XCTAssertFalse(QC1DDecodeEANRuns(runs, 50, text, sizeof(text), &isUPC));
    XCTAssertFalse(QC1DDecodeEANRuns(NULL, runCount, text, sizeof(text), &isUPC));
}

- (void)testDecodeCode128StartB {
    int data[] = {40, 69, 76, 76, 79}; // "Hello"
    int runs[256] = {0};
    int runCount = 0;
    QCTestEncodeCode128(data, 5, 104, 0, runs, &runCount);
    char text[128] = {0};
    XCTAssertTrue(QC1DDecodeCode128Runs(runs, runCount, text, sizeof(text)));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"Hello");
}

- (void)testDecodeCode128StartCAndSwitch {
    int dataC[] = {12, 34, 56};
    int runs[256] = {0};
    int runCount = 0;
    QCTestEncodeCode128(dataC, 3, 105, 0, runs, &runCount);
    char text[128] = {0};
    XCTAssertTrue(QC1DDecodeCode128Runs(runs, runCount, text, sizeof(text)));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"123456");

    int dataSwitch[] = {99, 12, 34, 56};
    QCTestEncodeCode128(dataSwitch, 4, 104, 0, runs, &runCount);
    XCTAssertTrue(QC1DDecodeCode128Runs(runs, runCount, text, sizeof(text)));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"123456");
}

- (void)testDecodeCode128ShiftAndRejectBadChecksum {
    int dataShift[] = {33, 98, 65}; // A + SHIFT + a
    int runs[256] = {0};
    int runCount = 0;
    QCTestEncodeCode128(dataShift, 3, 103, 0, runs, &runCount);
    char text[128] = {0};
    XCTAssertTrue(QC1DDecodeCode128Runs(runs, runCount, text, sizeof(text)));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"Aa");

    int dataBad[] = {40, 69};
    QCTestEncodeCode128(dataBad, 2, 104, 1, runs, &runCount);
    XCTAssertFalse(QC1DDecodeCode128Runs(runs, runCount, text, sizeof(text)));
    XCTAssertFalse(QC1DDecodeCode128Runs(runs, 10, text, sizeof(text)));
}

- (void)testDecodeCode39StandardAndWideRatio {
    int runs[512];
    int runCount = 0;
    char text[256];
    QCTestEncodeCode39("CODE39 A-1", 2, runs, &runCount);
    XCTAssertTrue(QC1DDecodeCode39Runs(runs, runCount, text, sizeof(text)));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"CODE39 A-1");

    QCTestEncodeCode39("WIDE3", 3, runs, &runCount);
    XCTAssertTrue(QC1DDecodeCode39Runs(runs, runCount, text, sizeof(text)));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"WIDE3");

    QCTestEncodeCode39("A + $ / - . %", 2, runs, &runCount);
    XCTAssertTrue(QC1DDecodeCode39Runs(runs, runCount, text, sizeof(text)));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"A + $ / - . %");
}

- (void)testDecodeCode39RejectInvalid {
    int runs[512];
    int runCount = 0;
    char text[256];
    QCTestEncodeCode39("CODE39", 2, runs, &runCount);
    XCTAssertFalse(QC1DDecodeCode39Runs(runs, runCount, text, 3));
    XCTAssertFalse(QC1DDecodeCode39Runs(runs, 10, text, sizeof(text)));
    XCTAssertFalse(QC1DDecodeCode39Runs(NULL, runCount, text, sizeof(text)));

    // 裁掉起始符，缺少起点 '*' 应拒绝。
    QCTestEncodeCode39("A", 2, runs, &runCount);
    XCTAssertFalse(QC1DDecodeCode39Runs(runs + 10, runCount - 10, text, sizeof(text)));

    // 裁掉结束符应拒绝。
    QCTestEncodeCode39("A", 2, runs, &runCount);
    XCTAssertFalse(QC1DDecodeCode39Runs(runs, runCount - 10, text, sizeof(text)));
}

@end