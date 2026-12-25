//
//  QCDecoderTests.m
//  QCoreTests
//
//  decoder 模块单元测试，移植自 Go 版 internal/decoder/decoder_test.go。
//

#import <XCTest/XCTest.h>
#import "QCDecoder.h"
#import "QCDecoderInternal.h"
#import "QCQRTestEncoder.h"

#pragma mark - 简单确定性伪随机数生成器

typedef struct {
    uint32_t state;
} QCTestRNG;

static QCTestRNG QCTestRNGCreate(uint32_t seed) {
    QCTestRNG r = { seed };
    return r;
}

static uint32_t QCTestRNGNext(QCTestRNG *r) {
    r->state = r->state * 1664525u + 1013904223u;
    return r->state;
}

static int QCTestRNGIntn(QCTestRNG *r, int n) {
    return (int)(QCTestRNGNext(r) % (uint32_t)n);
}

static void QCTestRNGFill(QCTestRNG *r, uint8_t *buf, int len) {
    for (int i = 0; i < len; i++) {
        buf[i] = (uint8_t)(QCTestRNGNext(r) >> 24);
    }
}

static void QCTestRNGPerm(QCTestRNG *r, int *perm, int n) {
    for (int i = 0; i < n; i++) { perm[i] = i; }
    for (int i = n - 1; i > 0; i--) {
        int j = QCTestRNGIntn(r, i + 1);
        int t = perm[i]; perm[i] = perm[j]; perm[j] = t;
    }
}

static bool *QCTransposeBoolMatrix(const bool *m, int dim) {
    bool *out = (bool *)calloc((size_t)(dim * dim), sizeof(bool));
    for (int r = 0; r < dim; r++) {
        for (int c = 0; c < dim; c++) {
            out[r * dim + c] = m[c * dim + r];
        }
    }
    return out;
}

/// 向测试位缓冲写入指定长度比特。
/// @param bytes 目标字节缓冲。
/// @param bitPos 当前位偏移（读写）。
/// @param value 待写入值。
/// @param count 写入比特数。
static void QCDecoderAppendBits(uint8_t *bytes, int *bitPos, uint32_t value, int count) {
    for (int i = count - 1; i >= 0; i--) {
        if (((value >> i) & 1u) != 0) {
            bytes[*bitPos >> 3] |= (uint8_t)(0x80u >> (*bitPos & 7));
        }
        (*bitPos)++;
    }
}

/// 构造带单个 ECI 头与 Byte 段的二维码数据位流，用于验证字符集解码。
/// @param eci ECI 编号。
/// @param payload 字节段内容。
/// @param length 字节段长度。
/// @return 打包后的位流数据。
static NSData *QCDecoderECIByteStream(int eci, const uint8_t *payload, int length) {
    uint8_t bytes[256] = {0};
    int bitPos = 0;
    QCDecoderAppendBits(bytes, &bitPos, 0x7u, 4);
    QCDecoderAppendBits(bytes, &bitPos, (uint32_t)eci, 8);
    QCDecoderAppendBits(bytes, &bitPos, 0x4u, 4);
    QCDecoderAppendBits(bytes, &bitPos, (uint32_t)length, 8);
    for (int i = 0; i < length; i++) { QCDecoderAppendBits(bytes, &bitPos, payload[i], 8); }
    QCDecoderAppendBits(bytes, &bitPos, 0x0u, 4);
    return [NSData dataWithBytes:bytes length:(NSUInteger)((bitPos + 7) / 8)];
}

@interface QCDecoderTests : XCTestCase
@end

@implementation QCDecoderTests

#pragma mark - GF(256)

- (void)testGF256 {
    bool seen[256];
    memset(seen, 0, sizeof(seen));
    for (int i = 0; i < 255; i++) {
        uint8_t v = QCGFExp[i];
        XCTAssertTrue(v != 0 && !seen[v], @"duplicate/zero expTable[%d] = %d", i, v);
        seen[v] = true;
        XCTAssertEqual(QCGLog[v], (uint8_t)i, @"logTable[%d]", v);
        XCTAssertEqual(QCGFExp[i + 255], v, @"expTable[%d+255]", i);
    }
    XCTAssertEqual(QCGFExp[255], 1);

    for (int a = 1; a < 256; a++) {
        uint8_t inv = QCGFInv((uint8_t)a);
        XCTAssertEqual(QCGFMul((uint8_t)a, inv), 1, @"a=%d", a);
        XCTAssertEqual(QCGFDiv((uint8_t)a, (uint8_t)a), 1);
        XCTAssertEqual(QCGFPow((uint8_t)a, 255), 1);
        XCTAssertEqual(QCGFPow((uint8_t)a, -1), inv);
    }
    XCTAssertEqual(QCGFMul(0, 42), 0);
    XCTAssertEqual(QCGFDiv(0, 42), 0);
    XCTAssertEqual(QCGFPow(0, 0), 1);
    XCTAssertEqual(QCGFPow(0, 5), 0);
}

#pragma mark - Reed-Solomon

- (void)testReedSolomonKnownVector {
    const uint8_t want[26] = {
        0x20, 0x5B, 0x0B, 0x78, 0xD1, 0x72, 0xDC, 0x4D,
        0x43, 0x40, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11,
        0xC4, 0x23, 0x27, 0x77, 0xEB, 0xD7, 0xE7, 0xE2,
        0x5D, 0x17,
    };
    NSData *enc = QCEncodeRSTest(want, 16, 10);
    XCTAssertEqual(enc.length, (NSUInteger)26);
    XCTAssertEqual(memcmp(enc.bytes, want, 26), 0, @"encodeRS mismatch");

    uint8_t out[26];
    int nErr = -1;
    XCTAssertTrue(QCDecodeRS(want, 26, 10, NULL, 0, out, &nErr), @"clean DecodeRS");
    XCTAssertEqual(nErr, 0);
    XCTAssertEqual(memcmp(out, want, 26), 0);

    uint8_t corrupted[26];
    memcpy(corrupted, want, 26);
    corrupted[0] ^= 0xFF;
    corrupted[5] ^= 0x3A;
    corrupted[15] ^= 0x80;
    corrupted[16] ^= 0x01;
    corrupted[25] ^= 0x55;
    XCTAssertTrue(QCDecodeRS(corrupted, 26, 10, NULL, 0, out, &nErr), @"5-error DecodeRS");
    XCTAssertEqual(nErr, 5);
    XCTAssertEqual(memcmp(out, want, 26), 0);

    corrupted[10] ^= 0x12;
    XCTAssertFalse(QCDecodeRS(corrupted, 26, 10, NULL, 0, out, &nErr), @"6-error must fail");
}

- (void)testReedSolomonErrorsAndErasures {
    QCTestRNG rng = QCTestRNGCreate(42);
    struct { int nData; int nEC; } cases[4] = { {19, 7}, {16, 10}, {43, 24}, {118, 30} };

    for (int c = 0; c < 4; c++) {
        int nData = cases[c].nData, nEC = cases[c].nEC;
        uint8_t data[256];
        QCTestRNGFill(&rng, data, nData);
        NSData *cwData = QCEncodeRSTest(data, nData, nEC);
        int n = (int)cwData.length;
        const uint8_t *cw = cwData.bytes;

        for (int e = 0; e <= nEC; e++) {
            int maxT = (nEC - e) / 2;
            for (int trial = 0; trial < 5; trial++) {
                // 全量零初始化，避免静态分析器无法追踪洗牌写入而报数组下标未初始化。
                int perm[512] = {0};
                QCTestRNGPerm(&rng, perm, n);
                uint8_t corrupted[512] = {0};
                memcpy(corrupted, cw, (size_t)n);
                int expectedDiffs = 0;
                for (int k = 0; k < e; k++) {
                    int idx = perm[k];
                    if (idx >= 0 && idx < n) {
                        corrupted[idx] ^= (uint8_t)(QCTestRNGIntn(&rng, 255) + 1);
                    }
                    expectedDiffs++;
                }
                for (int k = 0; k < maxT; k++) {
                    int idx = perm[e + k];
                    if (idx >= 0 && idx < n) {
                        corrupted[idx] ^= (uint8_t)(QCTestRNGIntn(&rng, 255) + 1);
                    }
                    expectedDiffs++;
                }
                uint8_t out[512];
                int nErr = -1;
                BOOL ok = QCDecodeRS(corrupted, n, nEC, perm, e, out, &nErr);
                XCTAssertTrue(ok, @"nEC=%d e=%d t=%d failed", nEC, e, maxT);
                XCTAssertEqual(nErr, expectedDiffs, @"nEC=%d e=%d nErr", nEC, e);
                XCTAssertEqual(memcmp(out, cw, (size_t)n), 0, @"nEC=%d e=%d data", nEC, e);
            }
        }

        if (nEC >= 4) {
            int perm[512] = {0};
            QCTestRNGPerm(&rng, perm, n);
            uint8_t corrupted[512] = {0};
            memcpy(corrupted, cw, (size_t)n);
            for (int k = 0; k < 2; k++) {
                int idx = perm[k];
                if (idx >= 0 && idx < n) { corrupted[idx] ^= 0xA5; }
            }
            int errCount = (nEC - 2) / 2 + 1;
            for (int k = 0; k < errCount; k++) {
                int idx = perm[2 + k];
                if (idx >= 0 && idx < n) { corrupted[idx] ^= 0x5A; }
            }
            uint8_t out[512];
            int nErr = 0;
            XCTAssertFalse(QCDecodeRS(corrupted, n, nEC, perm, 2, out, &nErr),
                           @"nEC=%d over-capacity must fail", nEC);
        }
    }

    // 随机不可纠向量（nEC=10，无擦除）：一旦返回成功，再次解码应保持稳定且零错误。
    for (int i = 0; i < 200; i++) {
        uint8_t garbage[26];
        QCTestRNGFill(&rng, garbage, 26);
        uint8_t out[26];
        int nErr = 0;
        if (QCDecodeRS(garbage, 26, 10, NULL, 0, out, &nErr)) {
            uint8_t out2[26];
            int nErr2 = 0;
            XCTAssertTrue(QCDecodeRS(out, 26, 10, NULL, 0, out2, &nErr2), @"decoded vector should re-decode");
            XCTAssertEqual(nErr2, 0);
        }
    }
}

- (void)testReedSolomonSoftConfidence {
    const char *payload = "Soft-confidence RS test payload!";
    int dataLen = (int)strlen(payload);
    int nEC = 16;
    NSData *cwData = QCEncodeRSTest((const uint8_t *)payload, dataLen, nEC);
    int n = (int)cwData.length;
    const uint8_t *cw = cwData.bytes;

    uint8_t corrupted[128];
    uint8_t conf[128];
    memcpy(corrupted, cw, (size_t)n);
    for (int i = 0; i < n; i++) { conf[i] = 240; }
    const int badIndices[12] = {0, 3, 7, 11, 14, 19, 22, 27, 31, 35, 40, 47};
    for (int i = 0; i < 12; i++) {
        corrupted[badIndices[i]] ^= 0xC3;
        conf[badIndices[i]] = 10;
    }
    uint8_t out[128];
    int nErr = 0;
    XCTAssertFalse(QCDecodeRS(corrupted, n, nEC, NULL, 0, out, &nErr), @"hard RS must fail");

    XCTAssertTrue(QCDecodeRSWithSoftConfidence(corrupted, conf, n, nEC, out, &nErr),
                  @"soft RS should recover");
    XCTAssertEqual(nErr, 12);
    XCTAssertEqual(memcmp(out, cw, (size_t)n), 0);
}

#pragma mark - 版本与格式

- (void)testVersionTablesAndMasksAll40 {
    for (int v = 1; v <= 40; v++) {
        int dim = QCDimensionForVersion(v);
        XCTAssertEqual(dim, 17 + 4 * v, @"v=%d dim", v);
        bool *fnMask = (bool *)calloc((size_t)(dim * dim), sizeof(bool));
        int outDim = 0;
        QCBuildFunctionPatternMask(v, fnMask, &outDim);
        XCTAssertEqual(outDim, dim, @"v=%d mask dim", v);
        int dataMods = 0;
        for (int r = 0; r < dim; r++) {
            for (int c = 0; c < dim; c++) {
                if (!fnMask[r * dim + c]) { dataMods++; }
            }
        }
        int expectedTotal = QCECBlocks[v][QCECLevelL].totalCodewords;
        XCTAssertEqual(dataMods / 8, expectedTotal, @"v=%d dataMods", v);
        for (int ec = 0; ec < 4; ec++) {
            QCECBlockSpec spec = QCECBlocks[v][ec];
            XCTAssertEqual(spec.totalCodewords, expectedTotal, @"v=%d ec=%d total", v, ec);
            int sum = spec.group1.count * (spec.group1.dataCodewords + spec.ecPerBlock) +
                      spec.group2.count * (spec.group2.dataCodewords + spec.ecPerBlock);
            XCTAssertEqual(sum, spec.totalCodewords, @"v=%d ec=%d block sum", v, ec);
        }
        free(fnMask);
    }
}

- (void)testVersionInformationGolay {
    for (int v = 7; v <= 40; v++) {
        uint32_t code = QCVersionGolayCode(v);
        int got = 0;
        XCTAssertTrue(QCDecodeVersionInformation(code, 0, &got), @"v=%d exact", v);
        XCTAssertEqual(got, v);
        uint32_t damaged = code ^ 0x00105;
        XCTAssertTrue(QCDecodeVersionInformation(0x3FFFF ^ code, damaged, &got), @"v=%d 3-bit error", v);
        XCTAssertEqual(got, v);
    }
}

- (void)testFormatInformation {
    for (int ec = 0; ec < 4; ec++) {
        for (int mask = 0; mask < 8; mask++) {
            // 通过 QCFormatTable 取得 unmasked/masked（表中 ecLevel 为内部编码）。
            uint16_t unmasked = 0, masked = 0;
            for (int i = 0; i < 32; i++) {
                if (QCFormatTable[i].ecLevel == ec && QCFormatTable[i].mask == mask) {
                    unmasked = QCFormatTable[i].unmasked;
                    masked = QCFormatTable[i].masked;
                    break;
                }
            }
            for (int flips = 0; flips <= 3; flips++) {
                uint16_t corrupted = (uint16_t)(masked ^ (uint16_t)((1 << flips) - 1));
                QCFormatInfo info;
                XCTAssertTrue(QCDecodeFormatInformation(corrupted, corrupted, &info),
                              @"ec=%d mask=%d flips=%d", ec, mask, flips);
                XCTAssertEqual(info.ecLevel, ec);
                XCTAssertEqual(info.mask, mask);
                XCTAssertEqual(info.hammingDist, flips);
            }
            QCFormatInfo info;
            XCTAssertTrue(QCDecodeFormatInformation(unmasked, unmasked, &info));
            XCTAssertEqual(info.ecLevel, ec);
            XCTAssertEqual(info.mask, mask);
            XCTAssertEqual(info.hammingDist, 0);
        }
    }

    QCFormatInfo cands[4];
    int n = QCCandidateFormats(0, 0, 4, cands);
    XCTAssertEqual(n, 4);
    for (int i = 1; i < n; i++) {
        XCTAssertGreaterThanOrEqual(cands[i].hammingDist, cands[i - 1].hammingDist);
    }
}

#pragma mark - 位流

- (void)testBitstreamModesAndErrors {
    QCBitWriter *bw = [[QCBitWriter alloc] init];
    QCWriteNumericSegment(bw, 1, @"1234567");
    QCWriteAlnumSegment(bw, 1, @"AB-9");
    [bw writeValue:QCBitModeECI bits:4];
    [bw writeValue:26 bits:8];
    NSData *piData = [@"π" dataUsingEncoding:NSUTF8StringEncoding];
    QCWriteByteSegment(bw, 1, piData);
    [bw writeValue:QCBitModeKanji bits:4];
    [bw writeValue:2 bits:8];
    [bw writeValue:0x12 * 0xC0 + 0xBA bits:13];
    [bw writeValue:0x15 * 0xC0 + 0x3B bits:13];

    NSData *data = [bw toBytes:26];
    NSString *text = nil;
    NSData *raw = nil;
    NSError *err = nil;
    XCTAssertTrue(QCDecodeBitstream(data.bytes, (int)data.length, 1, &text, &raw, &err),
                  @"DecodeBitstream failed: %@", err);
    XCTAssertEqualObjects(text, @"1234567AB-9π日本");

    QCBitWriter *bwSJIS = [[QCBitWriter alloc] init];
    [bwSJIS writeValue:QCBitModeECI bits:4];
    [bwSJIS writeValue:20 bits:8];
    const uint8_t sjisBytes[5] = {0x93, 0xFA, 0x96, 0x7B, 0xB1};
    QCWriteByteSegment(bwSJIS, 1, [NSData dataWithBytes:sjisBytes length:5]);
    NSData *sjisData = [bwSJIS toBytes:16];
    text = nil;
    err = nil;
    XCTAssertTrue(QCDecodeBitstream(sjisData.bytes, (int)sjisData.length, 1, &text, &raw, &err),
                  @"Shift-JIS failed: %@", err);
    XCTAssertEqualObjects(text, @"日本ｱ");

    // 终止符后按 0xEC/0x11 重启填充（BoofCV 生成器风格）。
    NSMutableData *restarted = [data mutableCopy];
    ((uint8_t *)restarted.mutableBytes)[restarted.length - 2] = 0xEC;
    ((uint8_t *)restarted.mutableBytes)[restarted.length - 1] = 0xEC;
    text = nil;
    err = nil;
    XCTAssertTrue(QCDecodeBitstream(restarted.bytes, (int)restarted.length, 1, &text, &raw, &err),
                  @"restarted padding failed: %@", err);
    XCTAssertEqualObjects(text, @"1234567AB-9π日本");

    const uint8_t truncated[4] = {0x40, 0xFF, 0xEC, 0x11};
    XCTAssertFalse(QCDecodeBitstream(truncated, 4, 1, &text, &raw, &err), @"truncated must fail");

    uint8_t zeros[16];
    memset(zeros, 0, sizeof(zeros));
    XCTAssertFalse(QCDecodeBitstream(zeros, 16, 1, &text, &raw, &err), @"all-zero must fail");
}

#pragma mark - 矩阵解码

- (void)testDecodeMatrixVersionsLevelsMasks {
    int versions[7] = {1, 2, 5, 7, 10, 20, 40};
    int ecs[4] = {QCECLevelL, QCECLevelM, QCECLevelQ, QCECLevelH};
    const char *ecNames[4] = {"L", "M", "Q", "H"};

    for (int vi = 0; vi < 7; vi++) {
        int v = versions[vi];
        for (int i = 0; i < 4; i++) {
            int ec = ecs[i];
            int mask = (v + i * 3) % 8;
            NSString *msg = nil;
            if (v == 1) {
                msg = @"v01:测";
            } else if (v == 2) {
                msg = @"v02:测试🚀";
            } else {
                msg = [NSString stringWithFormat:@"Qore QR v%02d UTF-8: 测试🚀", v];
            }
            NSData *msgData = [msg dataUsingEncoding:NSUTF8StringEncoding];
            bool *mat = QCEncodeTestQR(v, ec, mask, ^(QCBitWriter *bw, int ver) {
                QCWriteByteSegment(bw, ver, msgData);
            });
            int dim = QCDimensionForVersion(v);
            NSError *err = nil;
            QCDecodeResult *res = QCDecodeMatrix(mat, NULL, dim, &err);
            free(mat);
            XCTAssertNotNil(res, @"v=%d ec=%s mask=%d failed: %@", v, ecNames[i], mask, err);
            XCTAssertEqualObjects(res.text, msg, @"v=%d ec=%s text", v, ecNames[i]);
            XCTAssertEqual(res.version, v);
            XCTAssertEqualObjects(res.ecLevel, [NSString stringWithUTF8String:ecNames[i]]);
            XCTAssertEqual(res.mask, mask);
            XCTAssertFalse(res.mirrored);
            XCTAssertEqual(res.bitErrors, 0);
        }
    }

    // 版本 5-Q（Group 1 + Group 2 不等长块）遍历全部 8 个掩码。
    NSString *msg = @"ALL-8-MASKS-TEST-12345";
    for (int mask = 0; mask < 8; mask++) {
        bool *mat = QCEncodeTestQR(5, QCECLevelQ, mask, ^(QCBitWriter *bw, int ver) {
            QCWriteAlnumSegment(bw, ver, msg);
        });
        int dim = QCDimensionForVersion(5);
        NSError *err = nil;
        QCDecodeResult *res = QCDecodeMatrix(mat, NULL, dim, &err);
        free(mat);
        XCTAssertNotNil(res, @"mask=%d failed: %@", mask, err);
        XCTAssertEqualObjects(res.text, msg);
        XCTAssertEqual(res.mask, mask);
        XCTAssertEqualObjects(res.ecLevel, @"Q");
    }
}

- (void)testDecodeMatrixMirroredAndModes {
    bool *matNum = QCEncodeTestQR(2, QCECLevelM, 3, ^(QCBitWriter *bw, int v) {
        QCWriteNumericSegment(bw, v, @"0123456789876543210");
    });
    int dim = QCDimensionForVersion(2);
    bool *mirrored = QCTransposeBoolMatrix(matNum, dim);
    free(matNum);
    NSError *err = nil;
    QCDecodeResult *res = QCDecodeMatrix(mirrored, NULL, dim, &err);
    free(mirrored);
    XCTAssertNotNil(res, @"mirrored decode failed: %@", err);
    XCTAssertEqualObjects(res.text, @"0123456789876543210");
    XCTAssertTrue(res.mirrored);
    XCTAssertEqual(res.version, 2);

    bool *matKanji = QCEncodeTestQR(3, QCECLevelH, 5, ^(QCBitWriter *bw, int v) {
        [bw writeValue:QCBitModeKanji bits:4];
        [bw writeValue:2 bits:QCCharCountBits(QCBitModeKanji, v)];
        [bw writeValue:0x12 * 0xC0 + 0xBA bits:13];
        [bw writeValue:0x15 * 0xC0 + 0x3B bits:13];
    });
    int dim3 = QCDimensionForVersion(3);
    err = nil;
    res = QCDecodeMatrix(matKanji, NULL, dim3, &err);
    free(matKanji);
    XCTAssertNotNil(res, @"kanji decode failed: %@", err);
    XCTAssertEqualObjects(res.text, @"日本");
    XCTAssertEqualObjects(res.ecLevel, @"H");
}

- (void)testDecodeMatrixSoftErasuresAndFormatFallback {
    // 版本 2-M：1 块 28 数据 + 16 EC（硬判决 t=8，软擦除最多 16）。
    NSString *msg = @"Soft-confidence recovery!";
    NSData *msgData = [msg dataUsingEncoding:NSUTF8StringEncoding];
    bool *mat = QCEncodeTestQR(2, QCECLevelM, 2, ^(QCBitWriter *bw, int v) {
        QCWriteByteSegment(bw, v, msgData);
    });
    int dim = QCDimensionForVersion(2);
    uint8_t *conf = (uint8_t *)malloc((size_t)(dim * dim));
    for (int i = 0; i < dim * dim; i++) { conf[i] = 250; }

    // 提取码字位坐标，翻转 12 个不同字节（超过硬判决 t=8）。
    bool *fnMask = (bool *)calloc((size_t)(dim * dim), sizeof(bool));
    int outDim = 0;
    QCBuildFunctionPatternMask(2, fnMask, &outDim);
    bool *unmasked = (bool *)calloc((size_t)(dim * dim), sizeof(bool));
    for (int r = 0; r < dim; r++) {
        for (int c = 0; c < dim; c++) {
            bool v = mat[r * dim + c];
            if (!fnMask[r * dim + c] && QCApplyDataMask(2, r, c)) { v = !v; }
            unmasked[r * dim + c] = v;
        }
    }
    uint8_t cw[128];
    uint8_t cwConf[128];
    int bitPos[1024][2];
    int bitCount = 0;
    QCExtractRawCodewords(unmasked, conf, 2, cw, cwConf, bitPos, &bitCount);
    for (int cwIdx = 0; cwIdx < 12; cwIdx++) {
        int r = bitPos[cwIdx * 8][0];
        int c = bitPos[cwIdx * 8][1];
        mat[r * dim + c] = !mat[r * dim + c];
        conf[r * dim + c] = 15;
    }

    NSError *err = nil;
    XCTAssertNil(QCDecodeMatrix(mat, NULL, dim, &err), @"hard must fail with 12 byte errors");
    err = nil;
    QCDecodeResult *res = QCDecodeMatrix(mat, conf, dim, &err);
    XCTAssertNotNil(res, @"soft DecodeMatrix failed: %@", err);
    XCTAssertEqualObjects(res.text, msg);
    XCTAssertEqual(res.bitErrors, 12);

    // 格式信息回退：主副本 4 位错误 + 副副本 4 位错误，迫使走 CandidateFormats 回退。
    NSData *fbData = [@"FALLBACK" dataUsingEncoding:NSUTF8StringEncoding];
    bool *matFmt = QCEncodeTestQR(1, QCECLevelL, 4, ^(QCBitWriter *bw, int v) {
        QCWriteByteSegment(bw, v, fbData);
    });
    int dim1 = QCDimensionForVersion(1);
    for (int c = 0; c < 4; c++) {
        matFmt[8 * dim1 + c] = !matFmt[8 * dim1 + c];
    }
    for (int r = 20; r >= 17; r--) {
        matFmt[r * dim1 + 8] = !matFmt[r * dim1 + 8];
    }
    err = nil;
    QCDecodeResult *resFmt = QCDecodeMatrix(matFmt, NULL, dim1, &err);
    XCTAssertNotNil(resFmt, @"CandidateFormats fallback failed: %@", err);
    XCTAssertEqualObjects(resFmt.text, @"FALLBACK");
    XCTAssertEqualObjects(resFmt.ecLevel, @"L");
    XCTAssertEqual(resFmt.mask, 4);

    free(mat);
    free(conf);
    free(fnMask);
    free(unmasked);
    free(matFmt);
}

- (void)testDecodeMatrixExternalReferenceVector {
    // python-qrcode 独立生成的 Version 7-Q 矩阵："https://example.com/qore?v=7&msg=测试"
    static const char *rows[45] = {
        "#######.#####...##.######..#..#.#...#.#######",
        "#.....#.#.###..###...#.#...###.#...#..#.....#",
        "#.###.#..##.#...##.##.##......##...#..#.###.#",
        "#.###.#..#.#.####.###..####.#...##.##.#.###.#",
        "#.###.#.....#....#.######....###.####.#.###.#",
        "#.....#..#.#.##...#.#...##............#.....#",
        "#######.#.#.#.#.#.#.#.#.#.#.#.#.#.#.#.#######",
        ".........##..#####..#...#..........#.........",
        ".#....###.#..#.##...######..#.###....#.....##",
        "#.#.#..###.#.#...#.##...#.#.......##.##.#.#..",
        "#####.###..#.##..#..#.##.#..#..##..####..##..",
        "..##.#.#.#....##.##....#######.#.###...#..###",
        "....#.#..##.#.####.##.##.#.###.###.#...##.#.#",
        "..##...#..###.##..###..#.##.##.#.##.##.#.#..#",
        "..#####.#......##.#..#.#......#..#.##.##...#.",
        "#..#...###.#..##..#.####..##..#....#..#.##..#",
        ".#.##.##..#.....#...######...#######.##.#.###",
        "....##.#####.####.#.....#..#..###...##..#.#.#",
        ".#.##.#..#...##.#.#.......#...##.#...#....#.#",
        "######.#........###.#.#####..#.####.####..###",
        "##.########.##.##########.#.#..#..##########.",
        "##.##...##.##.#.#...#...##...#.#.##.#...#...#",
        ".####.#.##.######.###.#.#...#.###.#.#.#.#.###",
        "....#...#.#..#....###...####....##..#...###.#",
        "#...#####..#..#..#..#####.#####.##..#####....",
        ".#.#.#.##.#....##.#...#..###.####.#.#.#..###.",
        "#..#.###.######..#.###.#.#.#...##.#.###..##..",
        "#.#..#...#..#.#.......#...#.###.#.#...#.#.###",
        "#..####...#####...##....#...#####..##...#....",
        "#.#.##.##.#...#.####..##..#.#.#.#..#.#.#.##..",
        "..#...#.#...#..#....#....#........#..##.##...",
        "..###.....#..#.....##.#.##...#.#.##.##.####.#",
        "###.####..#.##.###.##.##.#.#.#...##..####..##",
        ".#####.#.#.##.#.###........##..###..#..###.#.",
        "....#.###.......#.#.##...##..##..#...####....",
        ".####..#.##.....#.#.####...##.#....##..###.#.",
        "#..##.#...#...#####.######..#.#...#########..",
        "........##...##.....#...##.##.#.#..##...#.#.#",
        "#######.#.#.##.#.#.##.#.##..#####..##.#.####.",
        "#.....#....######.#.#...#.#..#..##.##...#.#.#",
        "#.###.#...#.###..########.......#.#.#######..",
        "#.###.#..####.##.##.#...#.##.#.#.......###..#",
        "#.###.#..###...##....#...######.##..###.##.##",
        "#.....#.###..#######..###..#..#.#..#.#...#...",
        "#######....##.#...#..####.##.###...#.##...##.",
    };
    int dim = 45;
    bool *mat = (bool *)calloc((size_t)(dim * dim), sizeof(bool));
    for (int r = 0; r < 45; r++) {
        const char *row = rows[r];
        int len = (int)strlen(row);
        for (int c = 0; c < len; c++) {
            mat[r * dim + c] = (row[c] == '#');
        }
    }
    NSError *err = nil;
    QCDecodeResult *res = QCDecodeMatrix(mat, NULL, dim, &err);
    free(mat);
    XCTAssertNotNil(res, @"external reference decode failed: %@", err);
    XCTAssertEqualObjects(res.text, @"https://example.com/qore?v=7&msg=测试");
    XCTAssertEqual(res.version, 7);
    XCTAssertEqualObjects(res.ecLevel, @"Q");
    XCTAssertFalse(res.mirrored);
    XCTAssertEqual(res.bitErrors, 0);
}

- (void)testHighVersionsV15ToV40Thorough {
    int highVers[5] = {15, 25, 27, 35, 40};
    int ecs[4] = {QCECLevelL, QCECLevelM, QCECLevelQ, QCECLevelH};
    const char *ecNames[4] = {"L", "M", "Q", "H"};

    for (int vi = 0; vi < 5; vi++) {
        int v = highVers[vi];
        uint32_t vCode = QCVersionGolayCode(v);
        int gotV = 0;
        XCTAssertTrue(QCDecodeVersionInformation(vCode, vCode, &gotV), @"v=%d version info", v);
        XCTAssertEqual(gotV, v);

        int centerCount = 0;
        const int *centers = QCAlignmentPatternCenters(v, &centerCount);
        int dim = QCDimensionForVersion(v);
        XCTAssertTrue(centerCount >= 4 && centers[0] == 6 && centers[centerCount - 1] == dim - 7,
                      @"v=%d alignment centers", v);
        for (int i = 1; i < centerCount; i++) {
            XCTAssertGreaterThan(centers[i], centers[i - 1], @"v=%d centers increasing", v);
        }

        for (int idx = 0; idx < 4; idx++) {
            int ec = ecs[idx];
            int mask = (v * 3 + idx) % 8;
            NSMutableString *payload = [NSMutableString string];
            for (int k = 0; k < 4; k++) { [payload appendString:@"QORE-HIGH-VERSION-TEST-0123456789/"]; }
            [payload appendFormat:@"%C", (unichar)('A' + v - 15)];
            NSData *payloadData = [payload dataUsingEncoding:NSUTF8StringEncoding];

            bool *mat = QCEncodeTestQR(v, ec, mask, ^(QCBitWriter *bw, int ver) {
                QCWriteByteSegment(bw, ver, payloadData);
            });
            NSError *err = nil;
            QCDecodeResult *res = QCDecodeMatrix(mat, NULL, dim, &err);
            XCTAssertNotNil(res, @"v=%d ec=%s mask=%d normal failed: %@", v, ecNames[idx], mask, err);
            XCTAssertEqualObjects(res.text, payload, @"v=%d ec=%s text", v, ecNames[idx]);
            XCTAssertEqual(res.version, v);
            XCTAssertEqualObjects(res.ecLevel, [NSString stringWithUTF8String:ecNames[idx]]);
            XCTAssertEqual(res.mask, mask);
            XCTAssertFalse(res.mirrored);

            if (idx == v % 4) {
                bool *mir = QCTransposeBoolMatrix(mat, dim);
                err = nil;
                QCDecodeResult *resM = QCDecodeMatrix(mir, NULL, dim, &err);
                free(mir);
                XCTAssertNotNil(resM, @"v=%d ec=%s mask=%d mirrored failed: %@", v, ecNames[idx], mask, err);
                XCTAssertEqualObjects(resM.text, payload);
                XCTAssertTrue(resM.mirrored);
                XCTAssertEqual(resM.version, v);
                XCTAssertEqual(resM.mask, mask);
            }
            free(mat);
        }
    }
}

#pragma mark - ZXing ECI 字符集与编码猜测

/// 验证 ECI 3 ISO-8859-1 字节段按 Latin-1 解码。
- (void)testECIISO88591 {
    const uint8_t payload[] = { 'c', 'a', 'f', 0xE9 };
    NSData *data = QCDecoderECIByteStream(3, payload, 4);
    NSString *text = nil; NSData *raw = nil; NSError *err = nil;
    XCTAssertTrue(QCDecodeBitstream(data.bytes, (int)data.length, 1, &text, &raw, &err), @"%@", err);
    XCTAssertEqualObjects(text, @"caf\u00E9");
}

/// 验证 ECI 23 windows-1252 的欧元符号解码。
- (void)testECIWindows1252 {
    const uint8_t payload[] = { '1', '0', 0x80 };
    NSData *data = QCDecoderECIByteStream(23, payload, 3);
    NSString *text = nil; NSError *err = nil;
    XCTAssertTrue(QCDecodeBitstream(data.bytes, (int)data.length, 1, &text, NULL, &err), @"%@", err);
    XCTAssertEqualObjects(text, @"10\u20AC");
}

/// 验证 ECI 29 GB18030 中文字符集解码。
- (void)testECIGB18030 {
    const uint8_t payload[] = { 0xD6, 0xD0, 0xCE, 0xC4 };
    NSData *data = QCDecoderECIByteStream(29, payload, 4);
    NSString *text = nil; NSError *err = nil;
    XCTAssertTrue(QCDecodeBitstream(data.bytes, (int)data.length, 1, &text, NULL, &err), @"%@", err);
    XCTAssertEqualObjects(text, @"中文");
}

/// 验证 ECI 28 Big5 中文字符集解码。
- (void)testECIBig5 {
    const uint8_t payload[] = { 0xA4, 0xA4, 0xA4, 0xE5 };
    NSData *data = QCDecoderECIByteStream(28, payload, 4);
    NSString *text = nil; NSError *err = nil;
    XCTAssertTrue(QCDecodeBitstream(data.bytes, (int)data.length, 1, &text, NULL, &err), @"%@", err);
    XCTAssertEqualObjects(text, @"中文");
}

/// 验证 ECI 25 UTF-16BE 解码。
- (void)testECIUTF16BE {
    const uint8_t payload[] = { 0x00, 0x41, 0x4E, 0x2D };
    NSData *data = QCDecoderECIByteStream(25, payload, 4);
    NSString *text = nil; NSError *err = nil;
    XCTAssertTrue(QCDecodeBitstream(data.bytes, (int)data.length, 1, &text, NULL, &err), @"%@", err);
    XCTAssertEqualObjects(text, @"A中");
}

/// 验证 ECI 2 CP437 解码（0x82 = é）。
- (void)testECICP437 {
    const uint8_t payload[] = { 0x82 };
    NSData *data = QCDecoderECIByteStream(2, payload, 1);
    NSString *text = nil; NSError *err = nil;
    XCTAssertTrue(QCDecodeBitstream(data.bytes, (int)data.length, 1, &text, NULL, &err), @"%@", err);
    XCTAssertEqualObjects(text, @"\u00E9");
}

/// 验证无 ECI 时 ZXing 启发式：单个 Latin-1 高位字节不误判为 Shift_JIS。
- (void)testNoECILatin1Heuristic {
    uint8_t bytes[16] = {0};
    int bitPos = 0;
    QCDecoderAppendBits(bytes, &bitPos, 0x4u, 4);
    QCDecoderAppendBits(bytes, &bitPos, 1u, 8);
    QCDecoderAppendBits(bytes, &bitPos, 0xE9u, 8);
    QCDecoderAppendBits(bytes, &bitPos, 0x0u, 4);
    NSData *plain = [NSData dataWithBytes:bytes length:(NSUInteger)((bitPos + 7) / 8)];
    NSString *text = nil; NSError *err = nil;
    XCTAssertTrue(QCDecodeBitstream(plain.bytes, (int)plain.length, 1, &text, NULL, &err), @"%@", err);
    XCTAssertEqualObjects(text, @"\u00E9");
}

/// 验证无 ECI 时 ZXing 启发式：连续片假名 Shift_JIS 字节按 Shift_JIS 解码。
- (void)testNoECIShiftJISHeuristic {
    uint8_t bytes[16] = {0};
    int bitPos = 0;
    QCDecoderAppendBits(bytes, &bitPos, 0x4u, 4);
    QCDecoderAppendBits(bytes, &bitPos, 3u, 8);
    QCDecoderAppendBits(bytes, &bitPos, 0xB1u, 8);
    QCDecoderAppendBits(bytes, &bitPos, 0xB2u, 8);
    QCDecoderAppendBits(bytes, &bitPos, 0xB3u, 8);
    QCDecoderAppendBits(bytes, &bitPos, 0x0u, 4);
    NSData *plain = [NSData dataWithBytes:bytes length:(NSUInteger)((bitPos + 7) / 8)];
    NSString *text = nil; NSError *err = nil;
    XCTAssertTrue(QCDecodeBitstream(plain.bytes, (int)plain.length, 1, &text, NULL, &err), @"%@", err);
    XCTAssertEqualObjects(text, @"ｱｲｳ");
}

@end