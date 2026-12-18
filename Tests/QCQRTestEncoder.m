//
//  QCQRTestEncoder.m
//  QCoreTests
//
//  测试用 QR 矩阵编码器实现，移植自 Go 版 internal/decoder/decoder_test.go。
//

#import "QCQRTestEncoder.h"
#import "QCDecoderInternal.h"

@interface QCBitWriter () {
    uint8_t *_bits;
    int _count;
    int _capacity;
}
@end

@implementation QCBitWriter

- (instancetype)init {
    self = [super init];
    if (self) {
        _capacity = 1024;
        _bits = (uint8_t *)malloc((size_t)_capacity);
        _count = 0;
    }
    return self;
}

- (void)dealloc {
    free(_bits);
}

- (void)appendBit:(uint8_t)b {
    if (_count >= _capacity) {
        _capacity *= 2;
        _bits = (uint8_t *)realloc(_bits, (size_t)_capacity);
    }
    _bits[_count++] = b;
}

- (void)writeValue:(uint32_t)val bits:(int)n {
    for (int i = n - 1; i >= 0; i--) {
        [self appendBit:(uint8_t)((val >> i) & 1)];
    }
}

- (NSData *)toBytes:(int)totalDataBytes {
    int rem = totalDataBytes * 8 - _count;
    if (rem > 4) { rem = 4; }
    for (int i = 0; i < rem; i++) { [self appendBit:0]; }
    while (_count % 8 != 0) { [self appendBit:0]; }
    uint8_t *out = (uint8_t *)calloc((size_t)(totalDataBytes > 0 ? totalDataBytes : 1), 1);
    int nBytes = _count / 8;
    for (int i = 0; i < nBytes && i < totalDataBytes; i++) {
        uint8_t b = 0;
        for (int bit = 0; bit < 8; bit++) {
            b <<= 1;
            if (_bits[i * 8 + bit]) { b |= 1; }
        }
        out[i] = b;
    }
    const uint8_t padBytes[2] = { 0xEC, 0x11 };
    for (int i = nBytes; i < totalDataBytes; i++) {
        out[i] = padBytes[(i - nBytes) % 2];
    }
    return [NSData dataWithBytesNoCopy:out length:(NSUInteger)(totalDataBytes > 0 ? totalDataBytes : 0) freeWhenDone:YES];
}

@end

int QCCharCountBits(int mode, int version) {
    int t = version <= 9 ? 0 : (version <= 26 ? 1 : 2);
    switch (mode) {
        case QCBitModeNumeric: return (int[]){10, 12, 14}[t];
        case QCBitModeAlphanumeric: return (int[]){9, 11, 13}[t];
        case QCBitModeByte: return (int[]){8, 16, 16}[t];
        case QCBitModeKanji: return (int[]){8, 10, 12}[t];
        default: return 0;
    }
}

static NSData *QCPolyMul(const uint8_t *a, int na, const uint8_t *b, int nb) {
    uint8_t *out = (uint8_t *)calloc((size_t)(na + nb), 1);
    for (int i = 0; i < na; i++) {
        if (a[i] == 0) { continue; }
        for (int j = 0; j < nb; j++) {
            out[i + j] ^= QCGFMul(a[i], b[j]);
        }
    }
    return [NSData dataWithBytesNoCopy:out length:(NSUInteger)(na + nb - 1) freeWhenDone:YES];
}

NSData *QCEncodeRSTest(const uint8_t *data, int len, int nEC) {
    uint8_t *gen = (uint8_t *)malloc(1);
    gen[0] = 1;
    int genLen = 1;
    for (int i = 0; i < nEC; i++) {
        uint8_t factor[2] = { QCGFExp[i], 1 };
        NSData *prod = QCPolyMul(gen, genLen, factor, 2);
        free(gen);
        genLen = (int)prod.length;
        gen = (uint8_t *)malloc((size_t)genLen);
        memcpy(gen, prod.bytes, (size_t)genLen);
    }
    uint8_t *genDesc = (uint8_t *)malloc((size_t)genLen);
    for (int i = 0; i < genLen; i++) {
        genDesc[i] = gen[genLen - 1 - i];
    }

    uint8_t *buf = (uint8_t *)calloc((size_t)(len + nEC), 1);
    memcpy(buf, data, (size_t)len);
    for (int i = 0; i < len; i++) {
        uint8_t coef = buf[i];
        if (coef == 0) { continue; }
        for (int j = 0; j < genLen; j++) {
            buf[i + j] ^= QCGFMul(genDesc[j], coef);
        }
    }
    uint8_t *out = (uint8_t *)calloc((size_t)(len + nEC), 1);
    memcpy(out, data, (size_t)len);
    memcpy(out + len, buf + len, (size_t)nEC);
    free(buf);
    free(gen);
    free(genDesc);
    return [NSData dataWithBytesNoCopy:out length:(NSUInteger)(len + nEC) freeWhenDone:YES];
}

void QCWriteByteSegment(QCBitWriter *bw, int version, NSData *data) {
    [bw writeValue:QCBitModeByte bits:4];
    [bw writeValue:(uint32_t)data.length bits:QCCharCountBits(QCBitModeByte, version)];
    const uint8_t *p = data.bytes;
    for (NSUInteger i = 0; i < data.length; i++) {
        [bw writeValue:p[i] bits:8];
    }
}

void QCWriteNumericSegment(QCBitWriter *bw, int version, NSString *digits) {
    [bw writeValue:QCBitModeNumeric bits:4];
    [bw writeValue:(uint32_t)digits.length bits:QCCharCountBits(QCBitModeNumeric, version)];
    const char *s = digits.UTF8String;
    int len = (int)strlen(s);
    int i = 0;
    while (i + 3 <= len) {
        uint32_t v = (uint32_t)(s[i] - '0') * 100 + (uint32_t)(s[i + 1] - '0') * 10 + (uint32_t)(s[i + 2] - '0');
        [bw writeValue:v bits:10];
        i += 3;
    }
    if (len - i == 2) {
        uint32_t v = (uint32_t)(s[i] - '0') * 10 + (uint32_t)(s[i + 1] - '0');
        [bw writeValue:v bits:7];
    } else if (len - i == 1) {
        [bw writeValue:(uint32_t)(s[i] - '0') bits:4];
    }
}

void QCWriteAlnumSegment(QCBitWriter *bw, int version, NSString *str) {
    static const char *alnumAlphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:";
    [bw writeValue:QCBitModeAlphanumeric bits:4];
    [bw writeValue:(uint32_t)str.length bits:QCCharCountBits(QCBitModeAlphanumeric, version)];
    const char *s = str.UTF8String;
    int len = (int)strlen(s);
    int i = 0;
    while (i + 2 <= len) {
        uint32_t a = (uint32_t)(strchr(alnumAlphabet, s[i]) - alnumAlphabet);
        uint32_t b = (uint32_t)(strchr(alnumAlphabet, s[i + 1]) - alnumAlphabet);
        [bw writeValue:a * 45 + b bits:11];
        i += 2;
    }
    if (len - i == 1) {
        uint32_t a = (uint32_t)(strchr(alnumAlphabet, s[i]) - alnumAlphabet);
        [bw writeValue:a bits:6];
    }
}

static uint16_t QCEncodeFormatBCH(uint16_t data) {
    uint16_t v = (uint16_t)(data << 10);
    const uint16_t formatBCHPoly = 0x537;
    for (int i = 4; i >= 0; i--) {
        if (v & (1 << (i + 10))) {
            v ^= (uint16_t)(formatBCHPoly << i);
        }
    }
    return (uint16_t)((data << 10) | v);
}

bool *QCEncodeTestQR(int version, int ecLevel, int mask, void (^payload)(QCBitWriter *, int)) {
    const QCECBlockSpec spec = QCECBlocks[version][ecLevel];
    QCBitWriter *bw = [[QCBitWriter alloc] init];
    payload(bw, version);
    int totalDataCodewords = spec.group1.count * spec.group1.dataCodewords +
                             spec.group2.count * spec.group2.dataCodewords;
    NSData *dataBytes = [bw toBytes:totalDataCodewords];

    int numBlocks = spec.group1.count + spec.group2.count;
    NSMutableArray<NSData *> *blocks = [NSMutableArray arrayWithCapacity:(NSUInteger)numBlocks];
    const uint8_t *db = dataBytes.bytes;
    int offset = 0;
    for (int b = 0; b < numBlocks; b++) {
        int dLen = spec.group1.dataCodewords;
        if (b >= spec.group1.count) {
            dLen = spec.group2.dataCodewords;
        }
        [blocks addObject:QCEncodeRSTest(db + offset, dLen, spec.ecPerBlock)];
        offset += dLen;
    }

    NSMutableData *interleaved = [NSMutableData dataWithCapacity:(NSUInteger)spec.totalCodewords];
    int maxData = spec.group1.dataCodewords;
    if (spec.group2.count > 0 && spec.group2.dataCodewords > maxData) {
        maxData = spec.group2.dataCodewords;
    }
    for (int i = 0; i < maxData; i++) {
        for (int b = 0; b < numBlocks; b++) {
            const uint8_t *bp = blocks[b].bytes;
            int dLen = (int)blocks[b].length - spec.ecPerBlock;
            if (i < dLen) {
                uint8_t v = bp[i];
                [interleaved appendBytes:&v length:1];
            }
        }
    }
    for (int i = 0; i < spec.ecPerBlock; i++) {
        for (int b = 0; b < numBlocks; b++) {
            const uint8_t *bp = blocks[b].bytes;
            int dLen = (int)blocks[b].length - spec.ecPerBlock;
            uint8_t v = bp[dLen + i];
            [interleaved appendBytes:&v length:1];
        }
    }

    int dim = QCDimensionForVersion(version);
    bool *mat = (bool *)calloc((size_t)(dim * dim), sizeof(bool));
    #define MAT(r, c) mat[(r) * dim + (c)]

    // 定位图案 7x7
    int finderPos[3][2] = { {0, 0}, {0, dim - 7}, {dim - 7, 0} };
    for (int f = 0; f < 3; f++) {
        int r0 = finderPos[f][0], c0 = finderPos[f][1];
        for (int dr = 0; dr < 7; dr++) {
            for (int dc = 0; dc < 7; dc++) {
                bool dark = dr == 0 || dr == 6 || dc == 0 || dc == 6 ||
                            (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4);
                MAT(r0 + dr, c0 + dc) = dark;
            }
        }
    }

    // 对齐图案 5x5
    int k = 0;
    const int *centers = QCAlignmentPatternCenters(version, &k);
    for (int i = 0; i < k; i++) {
        for (int j = 0; j < k; j++) {
            if ((i == 0 && j == 0) || (i == 0 && j == k - 1) || (i == k - 1 && j == 0)) {
                continue;
            }
            int cy = centers[i], cx = centers[j];
            for (int dr = -2; dr <= 2; dr++) {
                for (int dc = -2; dc <= 2; dc++) {
                    bool dark = dr == -2 || dr == 2 || dc == -2 || dc == 2 || (dr == 0 && dc == 0);
                    MAT(cy + dr, cx + dc) = dark;
                }
            }
        }
    }

    // 时序图案 + 固定黑模块
    for (int i = 8; i < dim - 8; i++) {
        bool dark = (i % 2 == 0);
        MAT(6, i) = dark;
        MAT(i, 6) = dark;
    }
    MAT(4 * version + 9, 8) = true;

    // 版本信息（版本 >= 7）
    if (version >= 7) {
        uint32_t vCode = QCVersionGolayCode(version);
        for (int bit = 0; bit < 18; bit++) {
            bool dark = ((vCode >> bit) & 1) != 0;
            int i = bit / 3;
            int j = bit % 3;
            MAT(i, dim - 11 + j) = dark;
            MAT(dim - 11 + j, i) = dark;
        }
    }

    // 格式信息
    uint16_t fCode = (uint16_t)(QCEncodeFormatBCH((uint16_t)((ecLevel << 3) | mask)) ^ 0x5412);
    const int f1Coords[15][2] = {
        {8, 0}, {8, 1}, {8, 2}, {8, 3}, {8, 4}, {8, 5}, {8, 7}, {8, 8},
        {7, 8}, {5, 8}, {4, 8}, {3, 8}, {2, 8}, {1, 8}, {0, 8},
    };
    const int f2Coords[15][2] = {
        {dim - 1, 8}, {dim - 2, 8}, {dim - 3, 8}, {dim - 4, 8}, {dim - 5, 8}, {dim - 6, 8}, {dim - 7, 8},
        {8, dim - 8}, {8, dim - 7}, {8, dim - 6}, {8, dim - 5}, {8, dim - 4}, {8, dim - 3}, {8, dim - 2}, {8, dim - 1},
    };
    for (int b = 0; b < 15; b++) {
        bool dark = ((fCode >> (14 - b)) & 1) != 0;
        MAT(f1Coords[b][0], f1Coords[b][1]) = dark;
        MAT(f2Coords[b][0], f2Coords[b][1]) = dark;
    }

    // 数据位之字形放置 + 掩码
    bool *fnMask = (bool *)calloc((size_t)(dim * dim), sizeof(bool));
    int maskDim = 0;
    QCBuildFunctionPatternMask(version, fnMask, &maskDim);
    const uint8_t *il = interleaved.bytes;
    int ilLen = (int)interleaved.length;
    int byteIdx = 0;
    int bitIdx = 7;
    bool readingUp = true;
    for (int col = dim - 1; col > 0; col -= 2) {
        if (col == 6) { col--; }
        for (int i = 0; i < dim; i++) {
            int r = readingUp ? dim - 1 - i : i;
            for (int cOff = 0; cOff < 2; cOff++) {
                int c = col - cOff;
                if (fnMask[r * dim + c]) { continue; }
                bool bit = false;
                if (byteIdx < ilLen) {
                    bit = ((il[byteIdx] >> bitIdx) & 1) != 0;
                    bitIdx--;
                    if (bitIdx < 0) {
                        bitIdx = 7;
                        byteIdx++;
                    }
                }
                if (QCApplyDataMask(mask, r, c)) {
                    bit = !bit;
                }
                MAT(r, c) = bit;
            }
        }
        readingUp = !readingUp;
    }
    #undef MAT
    free(fnMask);
    return mat;
}