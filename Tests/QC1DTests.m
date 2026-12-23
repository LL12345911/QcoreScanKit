//
//  QC1DTests.m
//  QCoreTests
//
//  OneD 一维码模块测试：公开选项、结果模型、错误语义与后续码制/扫描用例。
//

#import <XCTest/XCTest.h>
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>
#import "QC1D.h"
#import "QC1DEAN.h"
#import "QC1DCode128.h"
#import "QC1DCode39.h"
#import "QC1DITF.h"
#import "QC1DCodabar.h"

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

/// 将 ITF / ITF-14 数字编码为条空宽度数组（含起始符和终止符）。
/// @param digits 偶数位数字文本。
/// @param wide 宽元素宽度（窄固定为 1）。
/// @param runs 输出条空宽度。
/// @param runCount 输出段数。
static void QCTestEncodeITF(const char *digits, int wide, int *runs, int *runCount) {
    int length = (int)strlen(digits);
    int outCount = 0;
    runs[outCount++] = 1;
    runs[outCount++] = 1;
    runs[outCount++] = 1;
    runs[outCount++] = 1;
    for (int i = 0; i < length; i += 2) {
        int firstMask = QC1DITFDigitPatterns[digits[i] - '0'];
        int secondMask = QC1DITFDigitPatterns[digits[i + 1] - '0'];
        for (int j = 0; j < 5; j++) {
            runs[outCount++] = ((firstMask >> (4 - j)) & 1) ? wide : 1;
            runs[outCount++] = ((secondMask >> (4 - j)) & 1) ? wide : 1;
        }
    }
    runs[outCount++] = wide;
    runs[outCount++] = 1;
    runs[outCount++] = 1;
    *runCount = outCount;
}

/// 将 Codabar 文本编码为条空宽度数组（含起止符）。
/// @param fullText 含起止符文本，例如 "A123456B"。
/// @param wide 宽元素宽度（窄固定为 1）。
/// @param runs 输出条空宽度。
/// @param runCount 输出段数。
static void QCTestEncodeCodabar(const char *fullText, int wide, int *runs, int *runCount) {
    int length = (int)strlen(fullText);
    int outCount = 0;
    for (int i = 0; i < length; i++) {
        int index = 0;
        for (int k = 0; k < 20; k++) {
            if (QC1DCodabarAlphabet[k] == fullText[i]) {
                index = k;
                break;
            }
        }
        int encoding = QC1DCodabarEncodings[index];
        for (int j = 0; j < 7; j++) {
            runs[outCount++] = ((encoding >> (6 - j)) & 1) ? wide : 1;
        }
        if (i < length - 1) {
            runs[outCount++] = 1;
        }
    }
    *runCount = outCount;
}

/// 生成 EAN-2 / EAN-5 附加码模块位串（含 1011 起始符与 01 分隔符）。
/// @param digits 附加码数字文本。
/// @param count 附加码位数（2 或 5）。
/// @param bits 输出位串缓冲，至少 64 字节。
/// @return 返回位串长度。
static int QCTestEncodeEANAddonBits(const char *digits, int count, char *bits) {
    static const char *const L[10] = {
        "0001101", "0011001", "0010011", "0111101", "0100011",
        "0110001", "0101111", "0111011", "0110111", "0001011",
    };
    static const char *const G[10] = {
        "0100111", "0110011", "0011011", "0100001", "0011101",
        "0111001", "0000101", "0010001", "0001001", "0010111",
    };
    static const char *const parity2[4] = {"LL", "LG", "GL", "GG"};
    const char *parity = (count == 2) ? parity2[digits[0] - '0']
                                      : QC1DEANAddon5Parity[digits[0] - '0'];
    int pos = 0;
    strcpy(bits + pos, "1011");
    pos += 4;
    for (int i = 0; i < count; i++) {
        if (i > 0) {
            strcpy(bits + pos, "01");
            pos += 2;
        }
        int value = digits[i] - '0';
        const char *pattern = (parity[i] == 'G') ? G[value] : L[value];
        strcpy(bits + pos, pattern);
        pos += 7;
    }
    bits[pos] = '\0';
    return pos;
}

/// 将条空宽度序列（首段为黑条）转换为模块位串。
/// @param runs 条空宽度。
/// @param count 段数。
/// @param bits 输出位串缓冲。
/// @param capacity 输出容量。
/// @return 返回位串长度；容量不足返回 0。
static int QCTestBitsFromRuns(const int *runs, int count, char *bits, int capacity) {
    int pos = 0;
    for (int i = 0; i < count; i++) {
        char bit = (i % 2 == 0) ? '1' : '0';
        for (int j = 0; j < runs[i]; j++) {
            if (pos >= capacity - 1) {
                return 0;
            }
            bits[pos++] = bit;
        }
    }
    bits[pos] = '\0';
    return pos;
}

/// 在灰度画布指定中心绘制一维码模块位串；背景为白色。
/// @param gray 灰度画布。
/// @param width 画布宽度。
/// @param height 画布高度。
/// @param bits 模块位串，'1' 为黑条。
/// @param moduleCount 模块数量。
/// @param scale 每个模块像素宽度。
/// @param barcodeHeight 条码高度（像素）。
/// @param angleDegrees 旋转角（度）。
/// @param centerX 码中心 x。
/// @param centerY 码中心 y。
static void QCTestDrawBarcodeAt(uint8_t *gray, int width, int height, const char *bits,
                                int moduleCount, int scale, double barcodeHeight,
                                double angleDegrees, double centerX, double centerY) {
    memset(gray, 255, (size_t)width * (size_t)height);
    double rad = angleDegrees * M_PI / 180.0;
    double cs = cos(rad);
    double sn = sin(rad);
    double halfWidth = (double)moduleCount * (double)scale * 0.5;
    double halfHeight = barcodeHeight * 0.5;
    for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
            double dx = (double)x - centerX;
            double dy = (double)y - centerY;
            double lx = dx * cs + dy * sn;
            double ly = -dx * sn + dy * cs;
            if (fabs(ly) > halfHeight) {
                continue;
            }
            int module = (int)floor((lx + halfWidth) / (double)scale);
            if (module >= 0 && module < moduleCount && bits[module] == '1') {
                gray[(size_t)y * (size_t)width + (size_t)x] = 0;
            }
        }
    }
}

/// 对灰度图做简易盒式模糊，用于模拟失焦拍照。
/// @param source 输入灰度。
/// @param dest 输出灰度。
/// @param width 宽度。
/// @param height 高度。
/// @param radius 模糊半径。
static void QCTestBoxBlur(const uint8_t *source, uint8_t *dest, int width, int height, int radius) {
    for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
            int sum = 0;
            int count = 0;
            for (int oy = -radius; oy <= radius; oy++) {
                int yy = y + oy;
                if (yy < 0 || yy >= height) {
                    continue;
                }
                for (int ox = -radius; ox <= radius; ox++) {
                    int xx = x + ox;
                    if (xx < 0 || xx >= width) {
                        continue;
                    }
                    sum += source[(size_t)yy * (size_t)width + (size_t)xx];
                    count++;
                }
            }
            dest[(size_t)y * (size_t)width + (size_t)x] = (uint8_t)(count > 0 ? sum / count : 255);
        }
    }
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

- (void)testScanEAN13AndUPCAFromGray {
    const int width = 560;
    const int height = 240;
    uint8_t *gray = (uint8_t *)malloc((size_t)width * (size_t)height);
    char bits[256];
    char digits[] = "4006381333931";
    QCTestEncodeEAN13Bits(digits, bits);
    int moduleCount = (int)strlen(bits);
    QCTestDrawBarcodeAt(gray, width, height, bits, moduleCount, 4, 100, 0, width * 0.5, height * 0.5);

    NSError *error = nil;
    QC1DResult *result = QC1DDecodeGray(gray, width, height, width, NULL, &error);
    XCTAssertNotNil(result, @"%@", error);
    XCTAssertEqual(result.symbology, QC1DBarcodeTypeEAN13);
    XCTAssertEqualObjects(result.text, @"4006381333931");
    XCTAssertEqualWithAccuracy(result.orientation, 0.0, 0.1);
    XCTAssertGreaterThan(result.quad.topRight.x, result.quad.topLeft.x);
    XCTAssertGreaterThan(result.quad.bottomLeft.y, result.quad.topLeft.y);

    char upcBits[256];
    QCTestEncodeEAN13Bits("0036000291452", upcBits);
    QCTestDrawBarcodeAt(gray, width, height, upcBits, (int)strlen(upcBits), 4, 100, 0,
                        width * 0.5, height * 0.5);
    QC1DOptions upcOptions = QC1DOptionsDefault();
    upcOptions.enabledTypes = QC1DBarcodeTypeMaskUPCA;
    QC1DResult *upc = QC1DDecodeGray(gray, width, height, width, &upcOptions, &error);
    XCTAssertNotNil(upc, @"%@", error);
    XCTAssertEqual(upc.symbology, QC1DBarcodeTypeUPCA);
    XCTAssertEqualObjects(upc.text, @"036000291452");
    free(gray);
}

- (void)testScanCode128AndCode39FromGray {
    const int width = 560;
    const int height = 240;
    uint8_t *gray = (uint8_t *)malloc((size_t)width * (size_t)height);
    int runs[512];
    int runCount = 0;
    char bits[1024];
    int data[] = {40, 69, 76, 76, 79};
    QCTestEncodeCode128(data, 5, 104, 0, runs, &runCount);
    int modules = QCTestBitsFromRuns(runs, runCount, bits, (int)sizeof(bits));
    XCTAssertGreaterThan(modules, 0);
    QCTestDrawBarcodeAt(gray, width, height, bits, modules, 4, 100, 0, width * 0.5, height * 0.5);
    NSError *error = nil;
    QC1DResult *code128 = QC1DDecodeGray(gray, width, height, width, NULL, &error);
    XCTAssertNotNil(code128, @"%@", error);
    XCTAssertEqual(code128.symbology, QC1DBarcodeTypeCode128);
    XCTAssertEqualObjects(code128.text, @"Hello");

    QCTestEncodeCode39("CODE39", 2, runs, &runCount);
    modules = QCTestBitsFromRuns(runs, runCount, bits, (int)sizeof(bits));
    XCTAssertGreaterThan(modules, 100);
    QCTestDrawBarcodeAt(gray, width, height, bits, modules, 3, 100, 0, width * 0.5, height * 0.5);
    QC1DResult *code39 = QC1DDecodeGray(gray, width, height, width, NULL, &error);
    XCTAssertNotNil(code39, @"%@", error);
    XCTAssertEqual(code39.symbology, QC1DBarcodeTypeCode39);
    XCTAssertEqualObjects(code39.text, @"CODE39");
    free(gray);
}

- (void)testScanRotatedAndBlurredBarcode {
    const int width = 520;
    const int height = 520;
    uint8_t *gray = (uint8_t *)malloc((size_t)width * (size_t)height);
    char bits[256];
    QCTestEncodeEAN13Bits("4006381333931", bits);
    int moduleCount = (int)strlen(bits);
    QCTestDrawBarcodeAt(gray, width, height, bits, moduleCount, 4, 100, 30, width * 0.5, height * 0.5);
    NSError *error = nil;
    QC1DResult *rotated = QC1DDecodeGray(gray, width, height, width, NULL, &error);
    XCTAssertNotNil(rotated, @"旋转 30 度识别失败：%@", error);
    XCTAssertEqualObjects(rotated.text, @"4006381333931");
    XCTAssertEqualWithAccuracy(fabs(rotated.orientation), 30.0, 12.0);

    // 失焦/模糊场景：先绘制再盒式模糊。
    uint8_t *blurred = (uint8_t *)malloc((size_t)width * (size_t)height);
    QCTestDrawBarcodeAt(gray, width, height, bits, moduleCount, 4, 120, 0, width * 0.5, height * 0.5);
    QCTestBoxBlur(gray, blurred, width, height, 1);
    QC1DResult *blurResult = QC1DDecodeGray(blurred, width, height, width, NULL, &error);
    XCTAssertNotNil(blurResult, @"模糊识别失败：%@", error);
    XCTAssertEqualObjects(blurResult.text, @"4006381333931");
    free(blurred);
    free(gray);
}

- (void)testScanMultipleBarcodesAndCGImagePath {
    const int width = 1000;
    const int height = 240;
    uint8_t *gray = (uint8_t *)malloc((size_t)width * (size_t)height);
    memset(gray, 255, (size_t)width * (size_t)height);

    char bits[1024];
    char eanBits[256];
    QCTestEncodeEAN13Bits("4006381333931", eanBits);
    QCTestDrawBarcodeAt(gray, width, height, eanBits, (int)strlen(eanBits), 3, 100, 0, 220, 120);

    int runs[512];
    int runCount = 0;
    int data[] = {40, 69, 76, 76, 79};
    QCTestEncodeCode128(data, 5, 104, 0, runs, &runCount);
    int modules = QCTestBitsFromRuns(runs, runCount, bits, (int)sizeof(bits));
    XCTAssertGreaterThan(modules, 0);
    // 在右侧单独绘制 Code 128，保留左侧已绘制的 EAN 区域。
    for (int y = 0; y < height; y++) {
        double dy = (double)y - 120.0;
        if (fabs(dy) > 50.0) {
            continue;
        }
        for (int x = 520; x < width; x++) {
            int module = (int)floor((((double)x - 760.0) + (double)modules * 3.0 * 0.5) / 3.0);
            if (module >= 0 && module < modules && bits[module] == '1') {
                gray[(size_t)y * (size_t)width + (size_t)x] = 0;
            } else {
                gray[(size_t)y * (size_t)width + (size_t)x] = 255;
            }
        }
    }

    QC1DOptions options = QC1DOptionsDefault();
    options.multi = YES;
    options.maxResults = 2;
    NSError *error = nil;
    NSArray<QC1DResult *> *results = QC1DDecodeGrayAll(gray, width, height, width, &options, &error);
    XCTAssertEqual(results.count, 2u, @"%@", error);
    NSMutableSet<NSString *> *texts = [NSMutableSet set];
    for (QC1DResult *result in results) {
        [texts addObject:result.text];
    }
    XCTAssertTrue([texts containsObject:@"4006381333931"]);
    XCTAssertTrue([texts containsObject:@"Hello"]);

    // 验证 CGImage 路径。
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, gray, (size_t)width * (size_t)height, NULL);
    CGImageRef image = CGImageCreate(width, height, 8, 8, width, colorSpace,
                                     kCGBitmapByteOrderDefault, provider, NULL, false,
                                     kCGRenderingIntentDefault);
    QC1DOptions single = QC1DOptionsDefault();
    QC1DResult *fromImage = QC1DDecode(image, &single, &error);
    XCTAssertNotNil(fromImage, @"CGImage 路径识别失败：%@", error);
    XCTAssertEqualObjects(fromImage.text, @"4006381333931");
    CGImageRelease(image);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(colorSpace);
    free(gray);
}


- (void)testDecodeITFAndITF14Checksum {
    int runs[512];
    int runCount = 0;
    char text[128];
    bool isITF14 = false;
    QCTestEncodeITF("12345678901231", 2, runs, &runCount);
    XCTAssertEqual(runCount, 77);
    XCTAssertTrue(QC1DDecodeITFRuns(runs, runCount, text, sizeof(text), &isITF14));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"12345678901231");
    XCTAssertTrue(isITF14);

    QCTestEncodeITF("12345678901231", 3, runs, &runCount);
    XCTAssertTrue(QC1DDecodeITFRuns(runs, runCount, text, sizeof(text), &isITF14));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"12345678901231");

    QCTestEncodeITF("12345678", 2, runs, &runCount);
    XCTAssertTrue(QC1DDecodeITFRuns(runs, runCount, text, sizeof(text), &isITF14));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"12345678");
    XCTAssertFalse(isITF14);

    // ITF-14 校验位错误必须拒绝。
    QCTestEncodeITF("12345678901232", 2, runs, &runCount);
    XCTAssertFalse(QC1DDecodeITFRuns(runs, runCount, text, sizeof(text), &isITF14));
    XCTAssertFalse(QC1DDecodeITFRuns(runs, 20, text, sizeof(text), &isITF14));
    XCTAssertFalse(QC1DDecodeITFRuns(NULL, runCount, text, sizeof(text), &isITF14));
}

- (void)testDecodeCodabarAndRejectInvalid {
    int runs[512];
    int runCount = 0;
    char text[128];
    char startStop[4] = {0};
    QCTestEncodeCodabar("A123456B", 2, runs, &runCount);
    XCTAssertTrue(QC1DDecodeCodabarRuns(runs, runCount, text, sizeof(text), startStop));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"123456");
    XCTAssertEqualObjects([NSString stringWithUTF8String:startStop], @"AB");

    QCTestEncodeCodabar("C12-34$:/.+A", 3, runs, &runCount);
    XCTAssertTrue(QC1DDecodeCodabarRuns(runs, runCount, text, sizeof(text), startStop));
    XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"12-34$:/.+");
    XCTAssertEqualObjects([NSString stringWithUTF8String:startStop], @"CA");

    // 缺少终止符或宽度数组过短应拒绝。
    QCTestEncodeCodabar("A123B", 2, runs, &runCount);
    XCTAssertFalse(QC1DDecodeCodabarRuns(runs, runCount - 7, text, sizeof(text), startStop));
    XCTAssertFalse(QC1DDecodeCodabarRuns(runs, 12, text, sizeof(text), startStop));
    XCTAssertFalse(QC1DDecodeCodabarRuns(NULL, runCount, text, sizeof(text), startStop));
}

- (void)testScanITFAndCodabarFromGray {
    const int width = 760;
    const int height = 300;
    uint8_t *gray = (uint8_t *)malloc((size_t)width * (size_t)height);
    int runs[512];
    int runCount = 0;
    char bits[1024];
    NSError *error = nil;

    QCTestEncodeITF("12345678901231", 2, runs, &runCount);
    int modules = QCTestBitsFromRuns(runs, runCount, bits, (int)sizeof(bits));
    XCTAssertGreaterThan(modules, 0);
    QCTestDrawBarcodeAt(gray, width, height, bits, modules, 3, 110, 0, width * 0.5, height * 0.5);
    QC1DResult *itf = QC1DDecodeGray(gray, width, height, width, NULL, &error);
    XCTAssertNotNil(itf, @"ITF-14 识别失败：%@", error);
    XCTAssertEqual(itf.symbology, QC1DBarcodeTypeITF);
    XCTAssertEqualObjects(itf.text, @"12345678901231");

    QCTestEncodeCodabar("A123456B", 2, runs, &runCount);
    modules = QCTestBitsFromRuns(runs, runCount, bits, (int)sizeof(bits));
    QCTestDrawBarcodeAt(gray, width, height, bits, modules, 3, 110, 90, width * 0.5, height * 0.5);
    QC1DResult *codabar = QC1DDecodeGray(gray, width, height, width, NULL, &error);
    XCTAssertNotNil(codabar, @"Codabar 旋转 90 度识别失败：%@", error);
    XCTAssertEqual(codabar.symbology, QC1DBarcodeTypeCodabar);
    XCTAssertEqualObjects(codabar.text, @"123456");
    free(gray);
}

- (void)testScanEAN13WithAddon {
    const int width = 760;
    const int height = 280;
    uint8_t *gray = (uint8_t *)malloc((size_t)width * (size_t)height);
    char mainBits[256];
    char addonBits[128];
    char combined[512];
    QCTestEncodeEAN13Bits("9787115428028", mainBits);
    int mainModules = (int)strlen(mainBits);
    NSError *error = nil;

    int addonModules = QCTestEncodeEANAddonBits("25900", 5, addonBits);
    int pos = 0;
    memcpy(combined + pos, mainBits, (size_t)mainModules);
    pos += mainModules;
    memset(combined + pos, '0', 9);
    pos += 9;
    memcpy(combined + pos, addonBits, (size_t)addonModules);
    pos += addonModules;
    combined[pos] = '\0';
    QCTestDrawBarcodeAt(gray, width, height, combined, pos, 4, 120, 0, width * 0.5, height * 0.5);
    QC1DResult *five = QC1DDecodeGray(gray, width, height, width, NULL, &error);
    XCTAssertNotNil(five, @"5 位附加码识别失败：%@", error);
    XCTAssertEqualObjects(five.text, @"9787115428028");
    XCTAssertEqualObjects(five.addonText, @"25900");
    XCTAssertEqualObjects(five.jsonDictionary[@"addon_text"], @"25900");

    addonModules = QCTestEncodeEANAddonBits("05", 2, addonBits);
    pos = 0;
    memcpy(combined + pos, mainBits, (size_t)mainModules);
    pos += mainModules;
    memset(combined + pos, '0', 9);
    pos += 9;
    memcpy(combined + pos, addonBits, (size_t)addonModules);
    pos += addonModules;
    combined[pos] = '\0';
    QCTestDrawBarcodeAt(gray, width, height, combined, pos, 4, 120, 0, width * 0.5, height * 0.5);
    QC1DResult *two = QC1DDecodeGray(gray, width, height, width, NULL, &error);
    XCTAssertNotNil(two, @"2 位附加码识别失败：%@", error);
    XCTAssertEqualObjects(two.text, @"9787115428028");
    XCTAssertEqualObjects(two.addonText, @"05");

    // 无附加码时 addonText 应为 nil。
    QCTestDrawBarcodeAt(gray, width, height, mainBits, mainModules, 4, 120, 0,
                        width * 0.5, height * 0.5);
    QC1DResult *plain = QC1DDecodeGray(gray, width, height, width, NULL, &error);
    XCTAssertNotNil(plain, @"%@", error);
    XCTAssertNil(plain.addonText);
    free(gray);
}

- (void)testBookCodeValidationAndConversion {
    XCTAssertEqualObjects(QC1DNormalizeBookCode(@"7-115-42802-6"), @"7115428026");
    XCTAssertEqualObjects(QC1DNormalizeBookCode(@" 1234-567x "), @"1234567X");
    XCTAssertNil(QC1DNormalizeBookCode(@"7-115-42802-A"));

    XCTAssertTrue(QC1DValidateISBN10(@"7-115-42802-6"));
    XCTAssertFalse(QC1DValidateISBN10(@"7-115-42802-7"));
    XCTAssertEqualObjects(QC1DConvertISBN10ToISBN13(@"7-115-42802-6"), @"9787115428028");
    XCTAssertNil(QC1DConvertISBN10ToISBN13(@"7-115-42802-7"));

    XCTAssertTrue(QC1DValidateISBN13(@"978-7-115-42802-8"));
    XCTAssertFalse(QC1DValidateISBN13(@"978-7-115-42802-7"));
    XCTAssertFalse(QC1DValidateISBN13(@"9771234567003"));
    XCTAssertEqual(QC1DClassifyBookCode(@"7-115-42802-6"), QC1DBookCodeKindISBN10);
    XCTAssertEqual(QC1DClassifyBookCode(@"978-7-115-42802-8"), QC1DBookCodeKindISBN13);
    XCTAssertEqual(QC1DClassifyBookCode(@"1234-5679"), QC1DBookCodeKindISSN);
    XCTAssertEqual(QC1DClassifyBookCode(@"12345670"), QC1DBookCodeKindUnknown);

    XCTAssertTrue(QC1DValidateISSN(@"1234-5679"));
    XCTAssertFalse(QC1DValidateISSN(@"1234-5678"));
    XCTAssertEqualObjects(QC1DISSNFromEAN13(@"9771234567003"), @"12345679");
    XCTAssertNil(QC1DISSNFromEAN13(@"4006381333931"));
    XCTAssertNil(QC1DISSNFromEAN13(@"9771234567004"));
}

@end
