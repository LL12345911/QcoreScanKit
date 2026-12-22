//
//  QCDetectorTests.m
//  QCoreTests
//
//  detector 模块单元测试，移植自 Go 版 internal/detector/detector_test.go。
//

#import <XCTest/XCTest.h>
#import "QCDetector.h"
#import "QCQRTestEncoder.h"

typedef QCPoint (^QCImgToModuleBlock)(double x, double y);

static QCGrayImage *QCRenderQRToGray(int w, int h, uint8_t bg, uint8_t fg, const bool *mat, int dim,
                                     QCImgToModuleBlock imgToModule) {
    QCGrayImage *g = [[QCGrayImage alloc] initWithWidth:w height:h];
    uint8_t *pix = g.mutablePix;
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            QCPoint uv = imgToModule((double)x + 0.5, (double)y + 0.5);
            int u = (int)floor(uv.x);
            int v = (int)floor(uv.y);
            if (v >= 0 && v < dim && u >= 0 && u < dim && mat[v * dim + u]) {
                pix[y * w + x] = fg;
            } else {
                pix[y * w + x] = bg;
            }
        }
    }
    return g;
}

static QCConcentricPattern *QCPatternsFromArray(NSArray<NSValue *> *arr, int *outCount) {
    int n = (int)arr.count;
    QCConcentricPattern *out = (QCConcentricPattern *)calloc((size_t)(n > 0 ? n : 1), sizeof(QCConcentricPattern));
    for (int i = 0; i < n; i++) {
        out[i] = [arr[i] qc_concentricPatternValue];
    }
    if (outCount) { *outCount = n; }
    return out;
}

static QCDetectorOptions QCDetectorTestDefaultOpts(void) {
    return QCDetectorOptionsDefault();
}

@interface QCDetectorTests : XCTestCase
@end

@implementation QCDetectorTests

- (void)testDetectAndDecodePlanarAndRotated {
    NSString *payload = @"https://qore.dev/planar-v2";
    NSData *payloadData = [payload dataUsingEncoding:NSUTF8StringEncoding];
    int version = 2;
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, QCECLevelM, 2, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, payloadData);
    });

    // 1. 平面干净 QR
    double ms = 8.0, pad = 32.0;
    int w = (int)((double)dim * ms + 2 * pad);
    int h = w;
    QCGrayImage *gray = QCRenderQRToGray(w, h, 245, 15, mat, dim, ^QCPoint(double x, double y) {
        return QCPointMake((x - pad) / ms, (y - pad) / ms);
    });
    NSArray<QCDetectorResult *> *res = QCDetectAndDecodeGray(gray, QCDetectorOptionsDefault());
    XCTAssertEqual(res.count, (NSUInteger)1, @"planar result count");
    QCDetectorResult *r = res.firstObject;
    XCTAssertTrue(r.decoded, @"planar decoded");
    XCTAssertEqualObjects(r.text, payload);
    XCTAssertEqual(r.version, 2);
    XCTAssertEqualObjects(r.ecLevel, @"M");

    // 2. 旋转 37 度
    double angle = 37.0 * M_PI / 180.0;
    double cosA = cos(angle), sinA = sin(angle);
    double cx = 220.0, cy = 220.0;
    QCGrayImage *rotGray = QCRenderQRToGray(440, 440, 240, 20, mat, dim, ^QCPoint(double x, double y) {
        double dx = x - cx, dy = y - cy;
        double ux = (dx * cosA + dy * sinA) / 7.5;
        double vy = (-dx * sinA + dy * cosA) / 7.5;
        return QCPointMake(ux + (double)dim * 0.5, vy + (double)dim * 0.5);
    });
    NSArray<QCDetectorResult *> *resRot = QCDetectAndDecodeGray(rotGray, QCDetectorOptionsDefault());
    XCTAssertEqual(resRot.count, (NSUInteger)1, @"rotated result count");
    XCTAssertTrue(resRot.firstObject.decoded, @"rotated decoded");
    XCTAssertEqualObjects(resRot.firstObject.text, payload);
    free(mat);
}

- (void)testDetectAndDecodeInvertedAndLowContrast {
    NSString *payload = @"INVERTED-LOW-01";
    NSData *payloadData = [payload dataUsingEncoding:NSUTF8StringEncoding];
    int version = 1;
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, QCECLevelL, 1, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, payloadData);
    });
    double ms = 9.0, pad = 36.0;
    int w = (int)((double)dim * ms + 2 * pad);

    // 1. 反色 QR（暗底亮码）
    QCGrayImage *invGray = QCRenderQRToGray(w, w, 20, 235, mat, dim, ^QCPoint(double x, double y) {
        return QCPointMake((x - pad) / ms, (y - pad) / ms);
    });
    QCDetectorOptions multiOpts = QCDetectorTestDefaultOpts();
    multiOpts.multi = YES;
    NSArray<QCDetectorResult *> *resInv = QCDetectAndDecodeGray(invGray, multiOpts);
    XCTAssertEqual(resInv.count, (NSUInteger)1, @"inverted result count");
    XCTAssertTrue(resInv.firstObject.decoded, @"inverted decoded");
    XCTAssertEqualObjects(resInv.firstObject.text, payload);

    // 1b. 单码模式（实时扫描 Auto 默认 multi=NO）：暗底亮码置于白色相机画面中央，
    // Balanced/Deep 升级后仍需识别，防止反色候选只在 multi=YES 时启用的回归。
    int canvasW = 1080, canvasH = 1920;
    QCGrayImage *frame = [[QCGrayImage alloc] initWithWidth:canvasW height:canvasH];
    uint8_t *framePix = frame.mutablePix;
    XCTAssertTrue(framePix != NULL, @"frame buffer allocated");
    memset(framePix, 245, (size_t)canvasW * (size_t)canvasH);
    int offsetX = (canvasW - w) / 2;
    int offsetY = (canvasH - w) / 2;
    for (int row = 0; row < w; row++) {
        memcpy(framePix + (size_t)(offsetY + row) * (size_t)canvasW + (size_t)offsetX,
               invGray.pix + (size_t)row * (size_t)w,
               (size_t)w);
    }
    for (int effort = QCDetectorEffortBalanced; effort <= QCDetectorEffortDeep; effort++) {
        QCDetectorOptions singleOpts = QCDetectorTestDefaultOpts();
        singleOpts.multi = NO;
        singleOpts.maxResults = 1;
        singleOpts.effort = (QCDetectorEffort)effort;
        singleOpts.timeBudgetMs = 150.0;
        NSArray<QCDetectorResult *> *resSingle = QCDetectAndDecodeGray(frame, singleOpts);
        XCTAssertEqual(resSingle.count, (NSUInteger)1, @"single inverted effort=%d count", effort);
        XCTAssertTrue(resSingle.firstObject.decoded, @"single inverted effort=%d decoded", effort);
        XCTAssertEqualObjects(resSingle.firstObject.text, payload, @"single inverted effort=%d text", effort);
    }

    // 2. 低对比度（fg=115, bg=138, range=23 < 默认 24）
    QCGrayImage *lowGray = QCRenderQRToGray(w, w, 138, 115, mat, dim, ^QCPoint(double x, double y) {
        return QCPointMake((x - pad) / ms, (y - pad) / ms);
    });
    NSArray<QCDetectorResult *> *resLow = QCDetectAndDecodeGray(lowGray, QCDetectorOptionsDefault());
    XCTAssertEqual(resLow.count, (NSUInteger)1, @"low-contrast result count");
    XCTAssertTrue(resLow.firstObject.decoded, @"low-contrast decoded");
    XCTAssertEqualObjects(resLow.firstObject.text, payload);
    free(mat);
}

- (void)testDetectAndDecodeBarrelWarped {
    NSString *payload = @"BARREL-WARP-TEST";
    NSData *payloadData = [payload dataUsingEncoding:NSUTF8StringEncoding];
    int version = 2;
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, QCECLevelM, 3, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, payloadData);
    });
    int w = 320, h = 320;
    double ms = 7.0;
    double pad = ((double)w - (double)dim * ms) * 0.5;
    QCRadialTransform *rt = [[QCRadialTransform alloc] initWithCx:w * 0.5 cy:h * 0.5
                                                             normW:w * 0.5 normH:h * 0.5 k1:-0.30 k2:0];
    QCGrayImage *gray = QCRenderQRToGray(w, h, 245, 15, mat, dim, ^QCPoint(double x, double y) {
        QCPoint uPt = [rt inverse:QCPointMake(x, y)];
        return QCPointMake((uPt.x - pad) / ms, (uPt.y - pad) / ms);
    });
    QCDetectorOptions opts = QCDetectorTestDefaultOpts();
    opts.multi = YES;
    NSArray<QCDetectorResult *> *res = QCDetectAndDecodeGray(gray, opts);
    XCTAssertEqual(res.count, (NSUInteger)1, @"barrel result count");
    XCTAssertTrue(res.firstObject.decoded, @"barrel decoded");
    XCTAssertEqualObjects(res.firstObject.text, payload);
    free(mat);
}

- (void)testDetectAndDecodeCylindricalWarped {
    NSString *payload = @"CYLINDER-WARP-350";
    NSData *payloadData = [payload dataUsingEncoding:NSUTF8StringEncoding];
    int version = 2;
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, QCECLevelM, 4, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, payloadData);
    });
    int w = 360, h = 360;
    double ms = 7.5;
    double pad = ((double)w - (double)dim * ms) * 0.5;
    QCCylindricalTransform *ct = [[QCCylindricalTransform alloc] initWithCx:w * 0.5 cy:h * 0.5
                                                                     radius:350.0 tiltX:0 tiltY:0];
    QCGrayImage *gray = QCRenderQRToGray(w, h, 245, 15, mat, dim, ^QCPoint(double x, double y) {
        QCPoint flat;
        if (![ct inverse:QCPointMake(x, y) result:&flat]) {
            return QCPointMake(-1, -1);
        }
        return QCPointMake((flat.x - pad) / ms, (flat.y - pad) / ms);
    });
    QCDetectorOptions opts = QCDetectorTestDefaultOpts();
    opts.multi = YES;
    NSArray<QCDetectorResult *> *res = QCDetectAndDecodeGray(gray, opts);
    XCTAssertEqual(res.count, (NSUInteger)1, @"cylinder result count");
    XCTAssertTrue(res.firstObject.decoded, @"cylinder decoded");
    XCTAssertEqualObjects(res.firstObject.text, payload);
    free(mat);
}

- (void)testDetectAndDecodeMultiQR {
    NSString *p1 = @"MULTI-QR-ALPHA";
    NSString *p2 = @"MULTI-QR-BETA";
    NSString *p3 = @"MULTI-QR-GAMMA";
    int d1 = 21, d2 = 25, d3 = 21;
    NSData *pd1 = [p1 dataUsingEncoding:NSUTF8StringEncoding];
    NSData *pd2 = [p2 dataUsingEncoding:NSUTF8StringEncoding];
    NSData *pd3 = [p3 dataUsingEncoding:NSUTF8StringEncoding];
    bool *m1 = QCEncodeTestQR(1, QCECLevelL, 0, ^(QCBitWriter *bw, int ver) { QCWriteByteSegment(bw, ver, pd1); });
    bool *m2 = QCEncodeTestQR(2, QCECLevelM, 1, ^(QCBitWriter *bw, int ver) { QCWriteByteSegment(bw, ver, pd2); });
    bool *m3 = QCEncodeTestQR(1, QCECLevelL, 5, ^(QCBitWriter *bw, int ver) { QCWriteByteSegment(bw, ver, pd3); });

    int w = 600, h = 480;
    QCGrayImage *g = [[QCGrayImage alloc] initWithWidth:w height:h];
    for (int i = 0; i < w * h; i++) { g.mutablePix[i] = 245; }

    void (^stamp)(const bool *, int, double, double, double) = ^(const bool *mat, int dim, double ox, double oy, double ms) {
        for (int r = 0; r < dim; r++) {
            for (int c = 0; c < dim; c++) {
                if (!mat[r * dim + c]) { continue; }
                int x0 = (int)round(ox + (double)c * ms);
                int x1 = (int)round(ox + (double)(c + 1) * ms);
                int y0 = (int)round(oy + (double)r * ms);
                int y1 = (int)round(oy + (double)(r + 1) * ms);
                for (int y = y0 < 0 ? 0 : y0; y < (y1 < h ? y1 : h); y++) {
                    for (int x = x0 < 0 ? 0 : x0; x < (x1 < w ? x1 : w); x++) {
                        g.mutablePix[y * w + x] = 15;
                    }
                }
            }
        }
    };
    stamp(m1, d1, 30, 30, 7.0);
    stamp(m2, d2, 300, 40, 8.0);
    stamp(m3, d3, 160, 270, 6.0);
    free(m1); free(m2); free(m3);

    QCDetectorOptions opts = QCDetectorTestDefaultOpts();
    opts.multi = YES;
    NSArray<QCDetectorResult *> *res = QCDetectAndDecodeGray(g, opts);
    NSMutableSet<NSString *> *got = [NSMutableSet set];
    for (QCDetectorResult *r in res) {
        if (r.decoded) { [got addObject:r.text]; }
    }
    XCTAssertTrue([got containsObject:p1], @"multi-QR missed ALPHA");
    XCTAssertTrue([got containsObject:p2], @"multi-QR missed BETA");
    XCTAssertTrue([got containsObject:p3], @"multi-QR missed GAMMA");
}

- (void)testDetectAndDecodeMultiMixedPolarity {
    NSString *normalPayload = @"MIXED-NORMAL-TEST";
    NSString *invertedPayload = @"MIXED-INVERTED-TEST";
    NSData *normalData = [normalPayload dataUsingEncoding:NSUTF8StringEncoding];
    NSData *invertedData = [invertedPayload dataUsingEncoding:NSUTF8StringEncoding];
    int version = 2;
    int dim = 17 + 4 * version;
    bool *normalMat = QCEncodeTestQR(version, QCECLevelM, 1, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, normalData);
    });
    bool *invertedMat = QCEncodeTestQR(version, QCECLevelM, 2, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, invertedData);
    });
    XCTAssertTrue(normalMat != NULL && invertedMat != NULL, @"encode mixed polarity matrices");

    // 左侧正向码（亮底暗码），右侧反色码（暗底亮码），验证多码无上限模式
    // 在正向码提前结束后仍能通过反色候选检测找回第二张码。
    int ms = 5;
    int quiet = 4;
    int block = (dim + 2 * quiet) * ms;
    double pad = (double)(quiet * ms);
    QCGrayImage *normalBlock = QCRenderQRToGray(block, block, 245, 15, normalMat, dim, ^QCPoint(double x, double y) {
        return QCPointMake((x - pad) / (double)ms, (y - pad) / (double)ms);
    });
    QCGrayImage *invertedBlock = QCRenderQRToGray(block, block, 20, 235, invertedMat, dim, ^QCPoint(double x, double y) {
        return QCPointMake((x - pad) / (double)ms, (y - pad) / (double)ms);
    });

    int w = 760, h = 360;
    QCGrayImage *canvas = [[QCGrayImage alloc] initWithWidth:w height:h];
    XCTAssertTrue(canvas.mutablePix != NULL, @"mixed polarity canvas allocated");
    memset(canvas.mutablePix, 245, (size_t)w * (size_t)h);
    int y0 = (h - block) / 2;
    int nx0 = 100;
    int ix0 = w - 100 - block;
    for (int row = 0; row < block; row++) {
        memcpy(canvas.mutablePix + (size_t)(y0 + row) * (size_t)w + (size_t)nx0,
               normalBlock.pix + (size_t)row * (size_t)block, (size_t)block);
        memcpy(canvas.mutablePix + (size_t)(y0 + row) * (size_t)w + (size_t)ix0,
               invertedBlock.pix + (size_t)row * (size_t)block, (size_t)block);
    }

    for (int effort = QCDetectorEffortBalanced; effort <= QCDetectorEffortDeep; effort++) {
        QCDetectorOptions opts = QCDetectorTestDefaultOpts();
        opts.multi = YES;
        opts.effort = (QCDetectorEffort)effort;
        NSArray<QCDetectorResult *> *res = QCDetectAndDecodeGray(canvas, opts);
        NSMutableSet<NSString *> *got = [NSMutableSet set];
        for (QCDetectorResult *r in res) {
            if (r.decoded) { [got addObject:r.text]; }
        }
        XCTAssertTrue([got containsObject:normalPayload], @"mixed polarity effort=%d missed normal code", effort);
        XCTAssertTrue([got containsObject:invertedPayload], @"mixed polarity effort=%d missed inverted code", effort);
    }
    free(normalMat);
    free(invertedMat);
}

- (void)testDetectAndDecodeSynthesizeMissingFinder {
    NSString *payload = @"SYNTH-FINDER";
    NSData *payloadData = [payload dataUsingEncoding:NSUTF8StringEncoding];
    int version = 2;
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, QCECLevelH, 2, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, payloadData);
    });
    double ms = 8.0, pad = 32.0;
    int w = (int)((double)dim * ms + 2 * pad);
    QCGrayImage *gray = QCRenderQRToGray(w, w, 245, 15, mat, dim, ^QCPoint(double x, double y) {
        return QCPointMake((x - pad) / ms, (y - pad) / ms);
    });
    // 抹白右上定位图案（7x7 模块）模拟反光遮挡。
    int x0 = (int)(pad + (double)(dim - 7) * ms);
    int x1 = (int)(pad + (double)dim * ms);
    int y0 = (int)pad;
    int y1 = (int)(pad + 7.0 * ms);
    for (int y = y0; y <= y1; y++) {
        for (int x = x0; x <= x1; x++) {
            gray.mutablePix[y * w + x] = 245;
        }
    }
    QCDetectorOptions opts = QCDetectorTestDefaultOpts();
    opts.multi = YES;
    NSArray<QCDetectorResult *> *res = QCDetectAndDecodeGray(gray, opts);
    XCTAssertEqual(res.count, (NSUInteger)1, @"synthesize result count");
    XCTAssertTrue(res.firstObject.decoded, @"synthesize decoded");
    XCTAssertEqualObjects(res.firstObject.text, payload);
    free(mat);
}

- (void)testDetectAndDecodeTier2TiledAndTier3Coons {
    // 1. Tier 2（SampleTiled）：Version 7（dim=45）平滑 2D 枕形畸变（~5px）
    NSString *payload2 = @"TIER2-TILED-ALIGNMENT-TEST-V7";
    NSData *payload2Data = [payload2 dataUsingEncoding:NSUTF8StringEncoding];
    int version2 = 7;
    int dim2 = 17 + 4 * version2;
    bool *mat2 = QCEncodeTestQR(version2, QCECLevelM, 2, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, payload2Data);
    });
    int w2 = 400, h2 = 400;
    double ms2 = 7.0;
    double pad2 = ((double)w2 - (double)dim2 * ms2) * 0.5;
    double span2 = (double)dim2 * ms2;
    QCGrayImage *gray2 = QCRenderQRToGray(w2, h2, 245, 15, mat2, dim2, ^QCPoint(double x, double y) {
        double nx = (x - pad2) / span2;
        double ny = (y - pad2) / span2;
        double dx = 6.0 * sin(M_PI * nx) * sin(M_PI * ny);
        double dy = 6.0 * sin(M_PI * nx) * sin(M_PI * ny);
        return QCPointMake((x - dx - pad2) / ms2, (y - dy - pad2) / ms2);
    });
    QCBitMatrix *bm2 = QCHybridBinarizer(gray2, 24);
    QCIntegralImage *integ2 = [[QCIntegralImage alloc] initWithGrayImage:gray2];
    NSArray<NSValue *> *pats2Arr = QCFindFinderPatterns(bm2, NO);
    int pats2Count = 0;
    QCConcentricPattern *pats2 = QCPatternsFromArray(pats2Arr, &pats2Count);
    NSArray<NSValue *> *sets2Arr = QCGenerateFinderPatternSets(pats2, pats2Count, 4, NO);
    XCTAssertGreaterThan(sets2Arr.count, (NSUInteger)0, @"expected finder sets for Tier 2 v7 QR");
    QCFinderPatternSet set2 = (sets2Arr.count > 0) ? [sets2Arr[0] qc_finderPatternSetValue] : (QCFinderPatternSet){0};
    QCPlanarContext ctx2;
    memset(&ctx2, 0, sizeof(ctx2));
    QCQuad quad2;
    QCDecodeResult *planar2 = QCSamplePlanar(gray2, bm2, integ2, set2, &ctx2, &quad2);
    XCTAssertNil(planar2, @"SamplePlanar should fail on 6px interior-bowed v7 QR");
    QCDecodeResult *resTiled = QCSampleTiled(gray2, bm2, integ2, set2, ctx2.dim, ctx2.baseH, &quad2);
    XCTAssertNotNil(resTiled, @"SampleTiled failed (dim=%d)", ctx2.dim);
    XCTAssertEqualObjects(resTiled.text, payload2);
    free(mat2);
    free(pats2);

    // 2. Tier 3（SampleCurvedCoons）：Version 2（dim=25）抛物弯曲边缘
    NSString *payload3 = @"TIER3-COONS-CURVE";
    NSData *payload3Data = [payload3 dataUsingEncoding:NSUTF8StringEncoding];
    int version3 = 2;
    int dim3 = 17 + 4 * version3;
    bool *mat3 = QCEncodeTestQR(version3, QCECLevelM, 1, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, payload3Data);
    });
    int w3 = 300, h3 = 300;
    double ms3 = 8.0;
    double pad3 = ((double)w3 - (double)dim3 * ms3) * 0.5;
    double qrSpan = (double)dim3 * ms3;
    double bow = 12.0;
    QCGrayImage *gray3 = QCRenderQRToGray(w3, h3, 245, 15, mat3, dim3, ^QCPoint(double x, double y) {
        double nx = (x - pad3) / qrSpan;
        double ny = (y - pad3) / qrSpan;
        double dx = bow * sin(M_PI * ny);
        double dy = bow * sin(M_PI * nx);
        return QCPointMake((x - dx - pad3) / ms3, (y - dy - pad3) / ms3);
    });
    QCBitMatrix *bm3 = QCHybridBinarizer(gray3, 24);
    QCIntegralImage *integ3 = [[QCIntegralImage alloc] initWithGrayImage:gray3];
    NSArray<NSValue *> *pats3Arr = QCFindFinderPatterns(bm3, NO);
    int pats3Count = 0;
    QCConcentricPattern *pats3 = QCPatternsFromArray(pats3Arr, &pats3Count);
    NSArray<NSValue *> *sets3Arr = QCGenerateFinderPatternSets(pats3, pats3Count, 4, NO);
    XCTAssertGreaterThan(sets3Arr.count, (NSUInteger)0, @"expected finder sets for Tier 3 curved QR");
    QCFinderPatternSet set3 = (sets3Arr.count > 0) ? [sets3Arr[0] qc_finderPatternSetValue] : (QCFinderPatternSet){0};
    QCPlanarContext ctx3;
    memset(&ctx3, 0, sizeof(ctx3));
    QCQuad quad3;
    QCDecodeResult *planar3 = QCSamplePlanar(gray3, bm3, integ3, set3, &ctx3, &quad3);
    XCTAssertNil(planar3, @"SamplePlanar should fail on bowed v2 QR");
    QCDecodeResult *resCoons = QCSampleCurvedCoons(gray3, bm3, integ3, set3, ctx3.dim, ctx3.baseH, &quad3);
    XCTAssertNotNil(resCoons, @"SampleCurvedCoons failed");
    XCTAssertEqualObjects(resCoons.text, payload3);
    QCQuad quadTPS = QCQuadZero();
    QCDecodeResult *resTPS = QCSampleCurvedLocalTPS(gray3, bm3, integ3, set3, ctx3.dim, ctx3.baseH,
                                                    ctx3.brAlign, ctx3.brAlignFound, &quadTPS);
    XCTAssertNotNil(resTPS, @"SampleCurvedLocalTPS failed");
    XCTAssertEqualObjects(resTPS.text, payload3);
    free(mat3);
    free(pats3);

    // 3. 全级联 DetectAndDecode：正弦波畸变
    NSString *payloadW = @"TIER4-WAVE-DEFORM";
    NSData *payloadWData = [payloadW dataUsingEncoding:NSUTF8StringEncoding];
    int versionW = 2;
    int dimW = 17 + 4 * versionW;
    bool *matW = QCEncodeTestQR(versionW, QCECLevelM, 3, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, payloadWData);
    });
    int wW = 320, hW = 320;
    double msW = 8.0;
    double padW = ((double)wW - (double)dimW * msW) * 0.5;
    QCWaveTransform *wt = [[QCWaveTransform alloc] initWithAmpX:4.5 freqX:2.0 * M_PI / 200.0 phaseX:0.2
                                                            ampY:4.5 freqY:2.0 * M_PI / 200.0 phaseY:0.6];
    QCGrayImage *grayW = QCRenderQRToGray(wW, hW, 245, 15, matW, dimW, ^QCPoint(double x, double y) {
        QCPoint uPt = [wt inverse:QCPointMake(x, y)];
        return QCPointMake((uPt.x - padW) / msW, (uPt.y - padW) / msW);
    });
    QCDetectorOptions opts = QCDetectorTestDefaultOpts();
    opts.multi = YES;
    NSArray<QCDetectorResult *> *resW = QCDetectAndDecodeGray(grayW, opts);
    XCTAssertEqual(resW.count, (NSUInteger)1, @"wave result count");
    XCTAssertTrue(resW.firstObject.decoded, @"wave decoded");
    XCTAssertEqualObjects(resW.firstObject.text, payloadW);
    free(matW);
}

- (void)testDetectAndDecodePureBarcodeAndUnreadable {
    NSString *payload = @"PURE-BARCODE";
    NSData *payloadData = [payload dataUsingEncoding:NSUTF8StringEncoding];
    int version = 1;
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, QCECLevelM, 0, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, payloadData);
    });
    double ms = 8.0;
    int w = (int)((double)dim * ms);
    QCGrayImage *gray = QCRenderQRToGray(w, w, 245, 15, mat, dim, ^QCPoint(double x, double y) {
        return QCPointMake(x / ms, y / ms);
    });
    QCDetectorOptions opts = QCDetectorTestDefaultOpts();
    opts.pureBarcode = YES;
    NSArray<QCDetectorResult *> *res = QCDetectAndDecodeGray(gray, opts);
    XCTAssertEqual(res.count, (NSUInteger)1, @"pure barcode count");
    XCTAssertTrue(res.firstObject.decoded, @"pure barcode decoded");
    XCTAssertEqualObjects(res.firstObject.text, payload);

    // 破坏全部数据模块但保留 3 个定位图案 -> ReturnUnreadableDetections
    int wc = w + 64;
    QCGrayImage *corrupt = QCRenderQRToGray(wc, wc, 245, 15, mat, dim, ^QCPoint(double x, double y) {
        return QCPointMake((x - 32.0) / ms, (y - 32.0) / ms);
    });
    for (int y = 32 + (int)(8 * ms); y <= 32 + (int)(14 * ms); y++) {
        for (int x = 32 + (int)(8 * ms); x <= 32 + (int)(14 * ms); x++) {
            corrupt.mutablePix[y * wc + x] = 245;
        }
    }
    for (int x = 32; x < 32 + w; x++) {
        for (int dy = 0; dy < (int)ms; dy++) {
            corrupt.mutablePix[(32 + (int)(8 * ms) + dy) * wc + x] = 245;
        }
    }
    QCDetectorOptions unOpts = QCDetectorTestDefaultOpts();
    unOpts.returnUnreadableDetections = YES;
    NSArray<QCDetectorResult *> *un = QCDetectAndDecodeGray(corrupt, unOpts);
    XCTAssertGreaterThan(un.count, (NSUInteger)0, @"expected unreadable detection");
    XCTAssertFalse(un.firstObject.decoded, @"unreadable should have decoded=NO");
    free(mat);
}

- (void)testMergedFinderExterior {
    NSString *payload = @"merged finder";
    NSData *payloadData = [payload dataUsingEncoding:NSUTF8StringEncoding];
    int version = 2;
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, QCECLevelM, 1, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, payloadData);
    });
    int mss[3] = {6, 15, 30};
    uint8_t colors[4][3] = { {170, 26, 255}, {255, 0, 255}, {0, 255, 0}, {235, 20, 20} };

    for (int mi = 0; mi < 3; mi++) {
        int gms = mss[mi];
        for (int ci = 0; ci < 4; ci++) {
            int size = (dim + 8) * gms;
            QCGrayImage *gray = [[QCGrayImage alloc] initWithWidth:size height:size];
            for (int y = 0; y < size; y++) {
                for (int x = 0; x < size; x++) {
                    int r = y / gms - 4;
                    int c = x / gms - 4;
                    uint8_t v = colors[ci][2];
                    if (r >= 0 && c >= 0 && r < dim && c < dim) {
                        v = colors[ci][1];
                        if (mat[r * dim + c]) { v = colors[ci][0]; }
                    }
                    gray.mutablePix[y * size + x] = v;
                }
            }
            for (int m = 0; m < 2; m++) {
                QCDetectorOptions opts = QCDetectorTestDefaultOpts();
                opts.multi = (m == 1);
                NSArray<QCDetectorResult *> *got = QCDetectAndDecodeGray(gray, opts);
                XCTAssertEqual(got.count, (NSUInteger)1, @"module=%d colors=%d multi=%d count", gms, ci, m);
                XCTAssertEqualObjects(got.firstObject.text, payload, @"module=%d colors=%d multi=%d text", gms, ci, m);
            }
        }
    }
    free(mat);
}


- (void)testDetectAndDecodeBlurSmallSkew {
    NSString *payload = @"https://qore.dev/stress-v2";
    NSData *payloadData = [payload dataUsingEncoding:NSUTF8StringEncoding];
    int version = 2;
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, QCECLevelM, 2, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, payloadData);
    });

    // 糊码：3x3 高斯模糊叠加三次。
    double bms = 10.0, bpad = 4.0 * bms;
    int bw = (int)((double)dim * bms + 2.0 * bpad);
    QCGrayImage *blur = QCRenderQRToGray(bw, bw, 245, 15, mat, dim, ^QCPoint(double x, double y) {
        return QCPointMake((x - bpad) / bms, (y - bpad) / bms);
    });
    blur = QCGaussianBlur3x3(blur);
    blur = QCGaussianBlur3x3(blur);
    blur = QCGaussianBlur3x3(blur);
    NSArray<QCDetectorResult *> *resBlur = QCDetectAndDecodeGray(blur, QCDetectorOptionsDefault());
    XCTAssertEqual(resBlur.count, (NSUInteger)1, @"blur count");
    XCTAssertTrue(resBlur.firstObject.decoded, @"blur decoded");
    XCTAssertEqualObjects(resBlur.firstObject.text, payload, @"blur text");

    // 小码：模块尺寸 1.5px。
    double sms = 1.5, spad = 3.5 * sms;
    int sw = (int)ceil((double)(dim + 7) * sms);
    QCGrayImage *small = QCRenderQRToGray(sw, sw, 245, 15, mat, dim, ^QCPoint(double x, double y) {
        return QCPointMake((x - spad) / sms, (y - spad) / sms);
    });
    NSArray<QCDetectorResult *> *resSmall = QCDetectAndDecodeGray(small, QCDetectorOptionsDefault());
    XCTAssertEqual(resSmall.count, (NSUInteger)1, @"small count");
    XCTAssertTrue(resSmall.firstObject.decoded, @"small decoded");
    XCTAssertEqualObjects(resSmall.firstObject.text, payload, @"small text");

    // 斜码：37 度旋转。
    double ang = 37.0 * M_PI / 180.0, ca = cos(ang), sa = sin(ang);
    double cx = 220.0, cy = 220.0, rms = 7.0;
    QCGrayImage *rot = QCRenderQRToGray(440, 440, 240, 20, mat, dim, ^QCPoint(double x, double y) {
        double dx = x - cx, dy = y - cy;
        return QCPointMake((dx * ca + dy * sa) / rms + (double)dim * 0.5,
                           (-dx * sa + dy * ca) / rms + (double)dim * 0.5);
    });
    NSArray<QCDetectorResult *> *resRot = QCDetectAndDecodeGray(rot, QCDetectorOptionsDefault());
    XCTAssertEqual(resRot.count, (NSUInteger)1, @"skew rotate count");
    XCTAssertTrue(resRot.firstObject.decoded, @"skew rotate decoded");
    XCTAssertEqualObjects(resRot.firstObject.text, payload, @"skew rotate text");

    // 斜码：透视剪切（shear = 0.3）。
    double sh = 0.3, scx = 250.0, scy = 250.0;
    QCGrayImage *shear = QCRenderQRToGray(500, 500, 240, 20, mat, dim, ^QCPoint(double x, double y) {
        double dx = x - scx, dy = y - scy;
        return QCPointMake((dx - sh * dy) / rms + (double)dim * 0.5,
                           dy / rms + (double)dim * 0.5);
    });
    NSArray<QCDetectorResult *> *resShear = QCDetectAndDecodeGray(shear, QCDetectorOptionsDefault());
    XCTAssertEqual(resShear.count, (NSUInteger)1, @"skew shear count");
    XCTAssertTrue(resShear.firstObject.decoded, @"skew shear decoded");
    XCTAssertEqualObjects(resShear.firstObject.text, payload, @"skew shear text");
    free(mat);
}

@end