//
//  QCImageProcTests.m
//  QCoreTests
//
//  imageproc 模块单元测试，移植自 Go 版 internal/imageproc/imageproc_test.go。
//

#import <XCTest/XCTest.h>
#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>
#import "QCImage.h"
#import "QCImageProc.h"

static CGImageRef QCTestCreateGrayCGImage(const uint8_t *pix, int w, int h) {
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate((void *)pix, (size_t)w, (size_t)h, 8, (size_t)w, cs,
                                             (CGBitmapInfo)kCGImageAlphaNone);
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    return img;
}

static NSData *QCTestEncodeCGImage(CGImageRef img, CFStringRef uti, double quality) {
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, uti, 1, NULL);
    if (dest == NULL) { return nil; }
    NSDictionary *props = @{ (__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @(quality) };
    CGImageDestinationAddImage(dest, img, (__bridge CFDictionaryRef)props);
    CGImageDestinationFinalize(dest);
    CFRelease(dest);
    return data;
}

static NSData *QCTestBuildJPEGWithExifOrientation(const uint8_t *pix, int w, int h, uint16_t orient, BOOL littleEndian) {
    CGImageRef img = QCTestCreateGrayCGImage(pix, w, h);
    NSData *raw = QCTestEncodeCGImage(img, CFSTR("public.jpeg"), 1.0);
    CGImageRelease(img);
    if (raw.length < 2 || ((const uint8_t *)raw.bytes)[0] != 0xFF || ((const uint8_t *)raw.bytes)[1] != 0xD8) {
        return nil;
    }
    uint8_t tiff[26];
    memset(tiff, 0, sizeof(tiff));
    memcpy(tiff, littleEndian ? "II" : "MM", 2);
    uint8_t *t = tiff;
    if (littleEndian) {
        t[2] = 0x2A; t[3] = 0x00;
        t[4] = 8; t[5] = 0; t[6] = 0; t[7] = 0;
        t[8] = 1; t[9] = 0;
        t[10] = 0x12; t[11] = 0x01;
        t[12] = 3; t[13] = 0;
        t[14] = 1; t[15] = 0; t[16] = 0; t[17] = 0;
        t[18] = (uint8_t)(orient & 0xFF); t[19] = (uint8_t)(orient >> 8);
        // t[20..21] value high bytes zero (already)
        // t[22..25] next IFD offset = 0
    } else {
        t[2] = 0x00; t[3] = 0x2A;
        t[4] = 0; t[5] = 0; t[6] = 0; t[7] = 8;
        t[8] = 0; t[9] = 1;
        t[10] = 0x01; t[11] = 0x12;
        t[12] = 0; t[13] = 3;
        t[14] = 0; t[15] = 0; t[16] = 0; t[17] = 1;
        t[18] = (uint8_t)(orient >> 8); t[19] = (uint8_t)(orient & 0xFF);
    }
    NSMutableData *payload = [NSMutableData dataWithBytes:"Exif\0\0" length:6];
    [payload appendBytes:tiff length:26];
    uint16_t segLen = (uint16_t)(payload.length + 2);
    uint8_t app1[4];
    app1[0] = 0xFF; app1[1] = 0xE1;
    app1[2] = (uint8_t)(segLen >> 8); app1[3] = (uint8_t)(segLen & 0xFF);

    NSMutableData *out = [NSMutableData data];
    [out appendBytes:(const uint8_t *)raw.bytes length:2];
    [out appendBytes:app1 length:4];
    [out appendData:payload];
    [out appendBytes:((const uint8_t *)raw.bytes) + 2 length:raw.length - 2];
    return out;
}

/// 将正立图像坐标 (dx, dy) 映射到 EXIF orient 下存储图像坐标 (sx, sy)。
static void QCTestMapOrientedCoord(int dx, int dy, int w, int h, int orient, int *outX, int *outY) {
    int sx = dx, sy = dy;
    switch (orient) {
        case 2: sx = w - 1 - dx; sy = dy; break;
        case 3: sx = w - 1 - dx; sy = h - 1 - dy; break;
        case 4: sx = dx; sy = h - 1 - dy; break;
        case 5: sx = dy; sy = dx; break;
        case 6: sx = dy; sy = h - 1 - dx; break;
        case 7: sx = w - 1 - dy; sy = h - 1 - dx; break;
        case 8: sx = w - 1 - dy; sy = dx; break;
        default: break;
    }
    *outX = sx;
    *outY = sy;
}

@interface QCImageProcTests : XCTestCase
@end

@implementation QCImageProcTests

- (void)testExtractChannelAndGrayOps {
    // 3x2 NRGBA 图像构造（用 CGImage RGBA 位图，非预乘 alpha=255）。
    const int w = 3, h = 2;
    uint8_t rgba[3 * 2 * 4] = {
        255, 0, 0, 255,   0, 255, 0, 255,   0, 0, 255, 255,
        200, 200, 200, 255, 100, 50, 25, 255, 0, 0, 0, 255,
    };
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(rgba, w, h, 8, w * 4, cs,
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedLast | (CGBitmapInfo)kCGBitmapByteOrderDefault);
    CGImageRef cg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);

    QCGrayImage *red = [QCGrayImage imageFromCGImage:cg mode:QCChannelRed];
    XCTAssertEqual(red.width, 3);
    XCTAssertEqual(red.height, 2);
    XCTAssertEqual([red pixelAtX:0 y:0], 255);
    XCTAssertEqual([red pixelAtX:1 y:0], 0);
    XCTAssertEqual([red pixelAtX:0 y:1], 200);

    QCGrayImage *green = [QCGrayImage imageFromCGImage:cg mode:QCChannelGreen];
    XCTAssertEqual([green pixelAtX:1 y:0], 255);
    XCTAssertEqual([green pixelAtX:0 y:0], 0);

    QCGrayImage *blue = [QCGrayImage imageFromCGImage:cg mode:QCChannelBlue];
    XCTAssertEqual([blue pixelAtX:2 y:0], 255);
    XCTAssertEqual([blue pixelAtX:0 y:0], 0);

    QCGrayImage *sat = [QCGrayImage imageFromCGImage:cg mode:QCChannelSaturation];
    XCTAssertEqual([sat pixelAtX:0 y:0], 255);
    XCTAssertEqual([sat pixelAtX:0 y:1], 0);
    XCTAssertEqual([sat pixelAtX:2 y:1], 0);

    QCGrayImage *luma = [QCGrayImage imageFromCGImage:cg mode:QCChannelLuma];
    XCTAssertTrue([luma pixelAtX:1 y:0] > [luma pixelAtX:0 y:0]);
    XCTAssertTrue([luma pixelAtX:0 y:0] > [luma pixelAtX:2 y:0]);
    CGImageRelease(cg);

    // Gray 直接拷贝、边界钳制、双线性、反转、克隆、裁剪。
    QCGrayImage *g = [QCGrayImage imageWithBytes:(const uint8_t[]){0, 100, 200, 100} width:2 height:2];
    XCTAssertEqual([g pixelAtX:-5 y:-5], 0);
    XCTAssertEqual([g pixelAtX:5 y:5], 100);
    XCTAssertEqualWithAccuracy([g sampleBilinearX:0.5 y:0.5], 100.0, 1e-9);
    QCGrayImage *inv = [g invertedImage];
    XCTAssertEqual([inv pixelAtX:0 y:0], 255);
    XCTAssertEqual([inv pixelAtX:1 y:0], 155);
    XCTAssertEqual([g pixelAtX:0 y:0], 0);
    QCGrayImage *cropped = [g cropX0:1 y0:0 x1:5 y1:2];
    XCTAssertEqual(cropped.width, 1);
    XCTAssertEqual(cropped.height, 2);
    XCTAssertEqual([cropped pixelAtX:0 y:0], 100);
    XCTAssertEqual([cropped pixelAtX:0 y:1], 100);
    QCGrayImage *cl = [g clone];
    XCTAssertEqual([cl pixelAtX:1 y:1], 100);
}

- (void)testReadImageWithOrientation {
    const int w = 24, h = 16;
    uint8_t upright[24 * 16];
    for (int i = 0; i < w * h; i++) { upright[i] = 255; }
    for (int y = 0; y < 8; y++) {
        for (int x = 0; x < 8; x++) {
            upright[y * w + x] = 0;
            upright[y * w + x + 8] = 60;
        }
    }
    NSString *dir = NSTemporaryDirectory();
    NSFileManager *fm = NSFileManager.defaultManager;

    for (int orient = 1; orient <= 8; orient++) {
        int sw = w, sh = h;
        if (orient >= 5) { sw = h; sh = w; }
        uint8_t stored[24 * 16];
        memset(stored, 255, sizeof(stored));
        for (int dy = 0; dy < h; dy++) {
            for (int dx = 0; dx < w; dx++) {
                int sx = 0, sy = 0;
                QCTestMapOrientedCoord(dx, dy, sw, sh, orient, &sx, &sy);
                stored[sy * sw + sx] = upright[dy * w + dx];
            }
        }
        for (int le = 0; le < 2; le++) {
            NSData *jpg = QCTestBuildJPEGWithExifOrientation(stored, sw, sh, (uint16_t)orient, le == 1);
            XCTAssertNotNil(jpg);
            NSString *p = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"qctest_o%d_%d.jpg", orient, le]];
            XCTAssertTrue([jpg writeToFile:p atomically:YES]);
            NSError *err = nil;
            QCGrayImage *got = QCGrayImageReadFileWithOrientation(p, &err);
            XCTAssertNotNil(got, @"orient=%d le=%d err=%@", orient, le, err);
            XCTAssertEqual(got.width, w);
            XCTAssertEqual(got.height, h);
            XCTAssertLessThanOrEqual([got pixelAtX:4 y:4], 25, @"orient=%d le=%d (4,4)=%d", orient, le, [got pixelAtX:4 y:4]);
            XCTAssertGreaterThanOrEqual([got pixelAtX:12 y:4], 35);
            XCTAssertLessThanOrEqual([got pixelAtX:12 y:4], 85);
            XCTAssertGreaterThanOrEqual([got pixelAtX:20 y:12], 230);
            [fm removeItemAtPath:p error:nil];
        }
    }

    // PNG
    CGImageRef pngImg = QCTestCreateGrayCGImage(upright, w, h);
    NSData *png = QCTestEncodeCGImage(pngImg, CFSTR("public.png"), 1.0);
    CGImageRelease(pngImg);
    NSString *pngPath = [dir stringByAppendingPathComponent:@"qctest.png"];
    XCTAssertTrue([png writeToFile:pngPath atomically:YES]);
    NSError *perr = nil;
    QCGrayImage *pngGray = QCGrayImageReadFileWithOrientation(pngPath, &perr);
    XCTAssertNotNil(pngGray, @"PNG read failed: %@", perr);
    XCTAssertEqual(pngGray.width, w);

    // GIF（8x8）
    uint8_t gifPix[64];
    memset(gifPix, 255, sizeof(gifPix));
    gifPix[2 * 8 + 2] = 0;
    CGImageRef gifImg = QCTestCreateGrayCGImage(gifPix, 8, 8);
    NSData *gif = QCTestEncodeCGImage(gifImg, CFSTR("com.compuserve.gif"), 1.0);
    CGImageRelease(gifImg);
    NSString *gifPath = [dir stringByAppendingPathComponent:@"qctest.gif"];
    XCTAssertTrue([gif writeToFile:gifPath atomically:YES]);
    NSError *gerr = nil;
    QCGrayImage *gifGray = QCGrayImageReadFileWithOrientation(gifPath, &gerr);
    XCTAssertNotNil(gifGray, @"GIF read failed: %@", gerr);
    XCTAssertEqual(gifGray.width, 8);

    [fm removeItemAtPath:pngPath error:nil];
    [fm removeItemAtPath:gifPath error:nil];
}

- (void)testBitMatrixAndCursors {
    QCBitMatrix *bm = [[QCBitMatrix alloc] initWithWidth:20 height:15];
    [bm setVal:YES x:3 y:4];
    [bm setVal:YES x:5 y:6];
    XCTAssertTrue([bm getX:3 y:4]);
    XCTAssertTrue([bm getX:5 y:6]);
    XCTAssertFalse([bm getX:0 y:0]);
    XCTAssertFalse([bm getX:-1 y:0]);
    [bm clearRectX0:2 y0:3 x1:5 y1:5];
    XCTAssertFalse([bm getX:3 y:4]);
    uint8_t *row = [bm rowSliceY:6];
    XCTAssertTrue(row != NULL && row[5] == 1);
    QCBitMatrix *clone = [bm clone];
    [clone invertBits];
    XCTAssertTrue([clone getX:0 y:0]);
    XCTAssertFalse([clone getX:5 y:6]);
    XCTAssertTrue([bm getX:5 y:6]);

    // CursorF ReadSymmetricPattern5 on 1:1:3:1:1 finder pattern (scale 2).
    QCBitMatrix *pat = [[QCBitMatrix alloc] initWithWidth:20 height:11];
    for (int x = 2; x < 4; x++) { [pat setVal:YES x:x y:5]; }
    for (int x = 6; x < 12; x++) { [pat setVal:YES x:x y:5]; }
    for (int x = 14; x < 16; x++) { [pat setVal:YES x:x y:5]; }

    QCCursorF cf = QCCursorFMake(pat, 8.5, 5.5, 1, 0);
    int widths[5] = {0, 0, 0, 0, 0};
    XCTAssertTrue(QCCursorFReadSymmetricPattern5(&cf, 30, widths));
    int want[5] = {2, 2, 6, 2, 2};
    for (int i = 0; i < 5; i++) {
        XCTAssertEqual(widths[i], want[i], @"widths[%d]", i);
    }

    QCCursorF cf2 = QCCursorFMake(pat, 6.5, 5.5, 1, 0);
    int steps = QCCursorFStepToEdge(&cf2, 1, 20, YES);
    XCTAssertEqual(steps, 6);
    XCTAssertEqual((int)floor(cf2.x), 11);

    // CursorI perimeter trace of a 3x3 black square with white border.
    QCBitMatrix *sq = [[QCBitMatrix alloc] initWithWidth:7 height:7];
    for (int y = 2; y <= 4; y++) {
        for (int x = 2; x <= 4; x++) {
            [sq setVal:YES x:x y:y];
        }
    }
    QCCursorI ci = QCCursorIMake(sq, 2, 2, QCDirRight);
    XCTAssertTrue(QCCursorIEdgeAtLeft(ci));
    int visited = 0;
    while (YES) {
        XCTAssertTrue(QCCursorIStepAlongEdge(&ci, -1, NO), @"StepAlongEdge failed at (%d,%d)", ci.x, ci.y);
        visited++;
        if (ci.x == 2 && ci.y == 2) { break; }
        XCTAssertLessThanOrEqual(visited, 20, @"perimeter loop did not close");
        if (visited > 20) { break; }
    }
    XCTAssertEqual(visited, 8);
}

- (void)testIntegralImageExactness {
    QCGrayImage *g = [[QCGrayImage alloc] initWithWidth:17 height:13];
    uint8_t *pix = g.mutablePix;
    for (int y = 0; y < g.height; y++) {
        for (int x = 0; x < g.width; x++) {
            pix[y * g.width + x] = (uint8_t)((x * 37 + y * 53 + 11) % 256);
        }
    }
    QCIntegralImage *integ = [[QCIntegralImage alloc] initWithGrayImage:g];

    int rects[5][4] = {
        {0, 0, 17, 13},
        {2, 3, 10, 9},
        {-3, -2, 5, 4},
        {12, 8, 25, 20},
        {5, 5, 6, 6},
    };
    for (int r = 0; r < 5; r++) {
        int x0 = rects[r][0], y0 = rects[r][1], x1 = rects[r][2], y1 = rects[r][3];
        uint64_t gotSum = [integ rectSumX0:x0 y0:y0 x1:x1 y1:y1];
        double gotMean = 0, gotStd = 0;
        [integ rectMeanStdX0:x0 y0:y0 x1:x1 y1:y1 mean:&gotMean std:&gotStd];

        uint64_t wantSum = 0, wantSq = 0;
        int count = 0;
        int ys = y0 < 0 ? 0 : y0;
        int ye = y1 < g.height ? y1 : g.height;
        int xs = x0 < 0 ? 0 : x0;
        int xe = x1 < g.width ? x1 : g.width;
        for (int y = ys; y < ye; y++) {
            for (int x = xs; x < xe; x++) {
                uint64_t v = [g pixelAtX:x y:y];
                wantSum += v;
                wantSq += v * v;
                count++;
            }
        }
        XCTAssertEqual(gotSum, wantSum, @"rect %d sum", r);
        double wantMean = (double)wantSum / (double)count;
        double var = (double)wantSq / (double)count - wantMean * wantMean;
        double wantStd = sqrt(var > 0 ? var : 0);
        XCTAssertEqualWithAccuracy(gotMean, wantMean, 1e-9, @"rect %d mean", r);
        XCTAssertEqualWithAccuracy(gotStd, wantStd, 1e-9, @"rect %d std", r);
    }
}

- (void)testBinarizersAndLowContrast {
    const int size = 60;
    const int mod = 6;
    QCGrayImage *g = [[QCGrayImage alloc] initWithWidth:size height:size];
    QCBitMatrix *expected = [[QCBitMatrix alloc] initWithWidth:size height:size];
    for (int y = 0; y < size; y++) {
        for (int x = 0; x < size; x++) {
            BOOL isBlack = ((x / mod) + (y / mod)) % 2 == 0;
            [expected setVal:isBlack x:x y:y];
            double base = 70.0 + 110.0 * (double)x / (double)(size - 1);
            g.mutablePix[y * size + x] = (uint8_t)(isBlack ? (base - 45) : (base + 45));
        }
    }
    QCIntegralImage *integ = [[QCIntegralImage alloc] initWithGrayImage:g];
    QCBitMatrix *hyb = QCHybridBinarizer(g, 24);
    QCBitMatrix *adapt = QCAdaptiveMeanBinarizer(g, integ, 17, 0.05);
    QCBitMatrix *sauv = QCSauvolaBinarizer(g, integ, 17, 0.2);
    // 外部传入仅求和积分图时，Sauvola 必须自动重建完整积分图，不能因方差恒为 0 退化。
    QCIntegralImage *sumOnly = [[QCIntegralImage alloc] initSumOnlyWithGrayImage:g];
    QCBitMatrix *sauvSumOnly = QCSauvolaBinarizer(g, sumOnly, 17, 0.2);

    const uint8_t *eb = expected.bits;
    int n = size * size;
    struct { const char *name; QCBitMatrix *bm; double minMatch; } checks[4] = {
        {"HybridBinarizer(24)", hyb, 0.90},
        {"AdaptiveMeanBinarizer", adapt, 0.92},
        {"SauvolaBinarizer", sauv, 0.90},
        {"SauvolaBinarizer(sumOnly)", sauvSumOnly, 0.90},
    };
    for (int c = 0; c < 4; c++) {
        const uint8_t *bb = checks[c].bm.bits;
        int matches = 0;
        for (int i = 0; i < n; i++) {
            if ((bb[i] != 0) == (eb[i] != 0)) { matches++; }
        }
        double ratio = (double)matches / (double)n;
        XCTAssertGreaterThanOrEqual(ratio, checks[c].minMatch, @"%s accuracy", checks[c].name);
    }

    // Global Otsu on bimodal image.
    QCGrayImage *bimodal = [[QCGrayImage alloc] initWithWidth:32 height:32];
    for (int y = 0; y < 32; y++) {
        for (int x = 0; x < 32; x++) {
            bimodal.mutablePix[y * 32 + x] = x < 16 ? 40 : 210;
        }
    }
    QCBitMatrix *otsu = QCGlobalOtsuBinarizer(bimodal);
    XCTAssertTrue([otsu getX:4 y:4]);
    XCTAssertFalse([otsu getX:24 y:4]);

    // Low contrast image: dark=120, light=132.
    QCGrayImage *lowC = [[QCGrayImage alloc] initWithWidth:32 height:32];
    for (int y = 0; y < 32; y++) {
        for (int x = 0; x < 32; x++) {
            lowC.mutablePix[y * 32 + x] = ((x / 4 + y / 4) % 2 == 0) ? 120 : 132;
        }
    }
    QCBitMatrix *hybStrict = QCHybridBinarizer(lowC, 24);
    QCBitMatrix *hybLow = QCHybridBinarizer(lowC, 6);
    int lowMatches = 0, strictBlacks = 0;
    for (int y = 0; y < 32; y++) {
        for (int x = 0; x < 32; x++) {
            BOOL wantBlack = ((x / 4 + y / 4) % 2 == 0);
            if ([hybLow getX:x y:y] == wantBlack) { lowMatches++; }
            if ([hybStrict getX:x y:y]) { strictBlacks++; }
        }
    }
    XCTAssertGreaterThanOrEqual(lowMatches, 32 * 32 - 32);
    XCTAssertEqual(strictBlacks, 0);

    // Large solid black square.
    QCGrayImage *bigSq = [[QCGrayImage alloc] initWithWidth:40 height:40];
    for (int i = 0; i < 40 * 40; i++) { bigSq.mutablePix[i] = 240; }
    for (int y = 10; y < 30; y++) {
        for (int x = 10; x < 30; x++) {
            bigSq.mutablePix[y * 40 + x] = 20;
        }
    }
    QCBitMatrix *hybSq = QCHybridBinarizer(bigSq, 24);
    XCTAssertTrue([hybSq getX:20 y:20]);
    XCTAssertFalse([hybSq getX:2 y:2]);

    double ltLeft = QCLocalThresholdAt(g, integ, 4, 24, 15);
    double ltRight = QCLocalThresholdAt(g, integ, 54, 24, 15);
    XCTAssertTrue(ltRight > ltLeft);
}

- (void)testFilters {
    // CLAHE 扩展窄范围直方图对比度。
    QCGrayImage *narrow = [[QCGrayImage alloc] initWithWidth:64 height:64];
    for (int y = 0; y < 64; y++) {
        for (int x = 0; x < 64; x++) {
            narrow.mutablePix[y * 64 + x] = (uint8_t)(110 + ((x + y) % 16));
        }
    }
    QCGrayImage *eq = QCCLAHE(narrow, 4, 3.0);
    uint8_t minV = 255, maxV = 0;
    for (int i = 0; i < 64 * 64; i++) {
        uint8_t p = eq.pix[i];
        if (p < minV) { minV = p; }
        if (p > maxV) { maxV = p; }
    }
    XCTAssertGreaterThan((int)maxV - (int)minV, 50);

    // 阶跃边缘滤波。
    QCGrayImage *step = [[QCGrayImage alloc] initWithWidth:9 height:9];
    for (int y = 0; y < 9; y++) {
        for (int x = 0; x < 9; x++) {
            step.mutablePix[y * 9 + x] = x >= 4 ? 200 : 50;
        }
    }
    QCGrayImage *blurred = QCGaussianBlur3x3(step);
    XCTAssertGreaterThan([blurred pixelAtX:3 y:4], 50);
    XCTAssertLessThan([blurred pixelAtX:4 y:4], 200);
    QCGrayImage *unsharp = QCUnsharpMask(blurred, 1.5);
    XCTAssertGreaterThan([unsharp pixelAtX:4 y:4], [blurred pixelAtX:4 y:4]);
    XCTAssertLessThan([unsharp pixelAtX:3 y:4], [blurred pixelAtX:3 y:4]);
    QCGrayImage *lap = QCLaplacianSharpen(blurred, 0.5);
    XCTAssertGreaterThan([lap pixelAtX:4 y:4], [blurred pixelAtX:4 y:4]);
    XCTAssertLessThan([lap pixelAtX:3 y:4], [blurred pixelAtX:3 y:4]);

    // 中值滤波去除单点脉冲噪声。
    QCGrayImage *noisy = [[QCGrayImage alloc] initWithWidth:7 height:7];
    for (int i = 0; i < 49; i++) { noisy.mutablePix[i] = 40; }
    noisy.mutablePix[3 * 7 + 3] = 255;
    QCGrayImage *med = QCMedianFilter3x3(noisy);
    XCTAssertEqual([med pixelAtX:3 y:3], 40);

    // 双三次放大。
    QCGrayImage *small = [[QCGrayImage alloc] initWithWidth:4 height:4];
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) {
            small.mutablePix[y * 4 + x] = (uint8_t)(x * 60);
        }
    }
    QCGrayImage *up = QCUpscaleBicubic(small, 2.0);
    XCTAssertEqual(up.width, 8);
    XCTAssertEqual(up.height, 8);
    XCTAssertLessThanOrEqual([up pixelAtX:0 y:0], 10);
    XCTAssertGreaterThanOrEqual([up pixelAtX:7 y:0], 170);

    // 面积平均缩小。
    QCGrayImage *hi = [[QCGrayImage alloc] initWithWidth:4 height:4];
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) {
            hi.mutablePix[y * 4 + x] = (x < 2 && y < 2) ? 100 : 200;
        }
    }
    QCGrayImage *down = QCDownscaleArea(hi, 0.5);
    XCTAssertEqual(down.width, 2);
    XCTAssertEqual(down.height, 2);
    XCTAssertEqual([down pixelAtX:0 y:0], 100);
    XCTAssertEqual([down pixelAtX:1 y:0], 200);
    XCTAssertEqual([down pixelAtX:0 y:1], 200);
    XCTAssertEqual([down pixelAtX:1 y:1], 200);
}

@end