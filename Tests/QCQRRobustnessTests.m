//
//  QCQRRobustnessTests.m
//  QCoreTests
//
//  斜拍、遮挡、重污损场景的鲁棒性回归测试。使用合成样本保证结果可复现，
//  覆盖透视梯形、数据区遮挡、照度不均、低对比度噪声、模糊及滑痕污渍。
//

#import <XCTest/XCTest.h>
#import "QCDetector.h"
#import "QCQRTestEncoder.h"

static QCGrayImage *QCRobustRenderProjective(int w, int h, uint8_t bg, uint8_t fg,
                                             const bool *mat, int dim, QCQuad imageQuad) {
    QCGrayImage *g = [[QCGrayImage alloc] initWithWidth:w height:h];
    uint8_t *pix = g.mutablePix;
    for (int i = 0; i < w * h; i++) { pix[i] = bg; }
    QCQuad src = QCQuadMake(QCPointMake(0, 0), QCPointMake((double)dim, 0),
                            QCPointMake((double)dim, (double)dim), QCPointMake(0, (double)dim));
    QCTransform inv;
    if (!QCTransformGeneral(imageQuad, src, &inv)) { return g; }
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            QCPoint uv = QCTransformProject(inv, (double)x + 0.5, (double)y + 0.5);
            int u = (int)floor(uv.x);
            int v = (int)floor(uv.y);
            if (v >= 0 && v < dim && u >= 0 && u < dim && mat[v * dim + u]) {
                pix[y * w + x] = fg;
            }
        }
    }
    return g;
}

static void QCRobustFillRect(QCGrayImage *g, int x0, int y0, int x1, int y1, uint8_t value) {
    if (x0 < 0) { x0 = 0; }
    if (y0 < 0) { y0 = 0; }
    if (x1 > g.width) { x1 = g.width; }
    if (y1 > g.height) { y1 = g.height; }
    for (int y = y0; y < y1; y++) {
        memset(g.mutablePix + (size_t)(y * g.width + x0), value, (size_t)(x1 - x0));
    }
}

static QCGrayImage *QCRobustMakePlanarQR(int version, int ecLevel, int mask, NSString *payload,
                                         double moduleSize, int pad, int *outDim) {
    NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding];
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, ecLevel, mask, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, data);
    });
    int w = (int)ceil((double)dim * moduleSize + 2.0 * (double)pad);
    QCGrayImage *g = [[QCGrayImage alloc] initWithWidth:w height:w];
    for (int y = 0; y < w; y++) {
        for (int x = 0; x < w; x++) {
            int u = (int)floor(((double)x + 0.5 - (double)pad) / moduleSize);
            int v = (int)floor(((double)y + 0.5 - (double)pad) / moduleSize);
            uint8_t val = 245;
            if (u >= 0 && u < dim && v >= 0 && v < dim && mat[v * dim + u]) { val = 15; }
            g.mutablePix[y * w + x] = val;
        }
    }
    free(mat);
    if (outDim) { *outDim = dim; }
    return g;
}

static BOOL QCRobustDecodes(QCGrayImage *gray, NSString *payload, QCDetectorOptions opts) {
    NSArray<QCDetectorResult *> *res = QCDetectAndDecodeGray(gray, opts);
    for (QCDetectorResult *r in res) {
        if (r.decoded && [r.text isEqualToString:payload]) { return YES; }
    }
    return NO;
}

@interface QCQRRobustnessTests : XCTestCase
@end

@implementation QCQRRobustnessTests

- (void)testStrongPerspectiveDecode {
    NSString *payload = @"PERSPECTIVE-OBLIQUE-2026";
    NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding];
    int version = 3;
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, QCECLevelM, 2, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, data);
    });

    // 三组由轻到重的透视梯形，全部保持四个定位图案完整可见。
    QCQuad quads[4] = {
        QCQuadMake(QCPointMake(60, 50), QCPointMake(500, 45), QCPointMake(520, 470), QCPointMake(40, 430)),
        QCQuadMake(QCPointMake(120, 35), QCPointMake(470, 75), QCPointMake(540, 450), QCPointMake(30, 405)),
        QCQuadMake(QCPointMake(155, 55), QCPointMake(450, 65), QCPointMake(560, 445), QCPointMake(20, 385)),
        QCQuadMake(QCPointMake(185, 75), QCPointMake(430, 55), QCPointMake(575, 455), QCPointMake(15, 365)),
    };
    for (int i = 0; i < 4; i++) {
        QCGrayImage *gray = QCRobustRenderProjective(600, 520, 245, 15, mat, dim, quads[i]);
        QCDetectorOptions opts = QCDetectorOptionsDefault();
        opts.multi = YES;
        XCTAssertTrue(QCRobustDecodes(gray, payload, opts), @"perspective case %d failed", i);
    }
    // 小画幅 + 强透视 + 旋转，贴近手机远距离斜拍场景。
    QCQuad smallQuads[3] = {
        QCQuadMake(QCPointMake(85, 20), QCPointMake(250, 42), QCPointMake(305, 240), QCPointMake(12, 210)),
        QCQuadMake(QCPointMake(138, 38), QCPointMake(305, 36), QCPointMake(326, 265), QCPointMake(8, 222)),
        QCQuadMake(QCPointMake(95, 28), QCPointMake(285, 92), QCPointMake(252, 262), QCPointMake(26, 205)),
    };
    for (int i = 0; i < 3; i++) {
        QCGrayImage *gray = QCRobustRenderProjective(340, 280, 245, 15, mat, dim, smallQuads[i]);
        QCDetectorOptions opts = QCDetectorOptionsDefault();
        opts.multi = YES;
        XCTAssertTrue(QCRobustDecodes(gray, payload, opts), @"small perspective case %d failed", i);
    }
    free(mat);
}

- (void)testDataAreaOcclusionDecode {
    NSString *payload = @"OCCLUSION-ROBUSTNESS-2026";
    NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding];
    int version = 4;
    int ec = QCECLevelH;
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, ec, 1, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, data);
    });

    // 中心数据区覆盖 16x16 模块（约占 23.5%），避让三个定位图案与定时图案。
    double ms = 10.0, pad = 40.0;
    int occ = 16;
    int start = (dim - occ) / 2;
    for (int tone = 0; tone < 2; tone++) {
        uint8_t fill = tone == 0 ? 245 : 25;
        QCGrayImage *gray = QCRobustMakePlanarQR(version, ec, 1, payload, ms, (int)pad, NULL);
        int x0 = (int)floor(pad + (double)start * ms);
        int y0 = (int)floor(pad + (double)start * ms);
        int x1 = (int)ceil(pad + (double)(start + occ) * ms);
        int y1 = (int)ceil(pad + (double)(start + occ) * ms);
        QCRobustFillRect(gray, x0, y0, x1, y1, fill);
        QCDetectorOptions opts = QCDetectorOptionsDefault();
        opts.multi = YES;
        XCTAssertTrue(QCRobustDecodes(gray, payload, opts), @"occlusion tone=%d failed", tone);
    }
    free(mat);
}

- (void)testHeavyIlluminationAndDamageDecode {
    NSString *payload = @"HEAVY-DAMAGE-ILLUMINATION-QR-2026";
    int version = 3;
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, QCECLevelM, 3, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, [payload dataUsingEncoding:NSUTF8StringEncoding]);
    });
    double ms = 8.0, pad = 40.0;
    int w = (int)ceil((double)dim * ms + 2.0 * pad);

    // 1. 强阴影梯度 + 低对比度
    {
        QCGrayImage *gray = QCRobustMakePlanarQR(version, QCECLevelM, 3, payload, ms, (int)pad, NULL);
        for (int y = 0; y < w; y++) {
            for (int x = 0; x < w; x++) {
                double t = ((double)x / (double)w) * 0.65 + ((double)y / (double)w) * 0.25;
                double factor = 0.32 + 0.68 * (1.0 - fmin(1.0, t));
                double v = 40.0 + ((double)gray.mutablePix[y * w + x] - 40.0) * (0.35 + 0.65 * factor);
                int iv = (int)lrint(v);
                if (iv < 0) { iv = 0; }
                if (iv > 255) { iv = 255; }
                gray.mutablePix[y * w + x] = (uint8_t)iv;
            }
        }
        QCDetectorOptions opts = QCDetectorOptionsDefault();
        opts.multi = YES;
        XCTAssertTrue(QCRobustDecodes(gray, payload, opts), @"shadow gradient failed");
    }

    // 2. 低对比度 + 确定性噪声 + 斑点
    {
        QCGrayImage *gray = QCRobustMakePlanarQR(version, QCECLevelM, 3, payload, ms, (int)pad, NULL);
        uint32_t seed = 0x12345678u;
        for (int y = 0; y < w; y++) {
            for (int x = 0; x < w; x++) {
                seed = seed * 1664525u + 1013904223u;
                int noise = (int)((seed >> 24) % 25) - 12;
                double base = gray.mutablePix[y * w + x] > 128 ? 140.0 : 100.0;
                int iv = (int)lrint(base + noise);
                if (iv < 0) { iv = 0; }
                if (iv > 255) { iv = 255; }
                gray.mutablePix[y * w + x] = (uint8_t)iv;
            }
        }
        // 随机黑白 3x3 污点（约 3% 像素），模拟灰尘/污渍颗粒。
        for (int k = 0; k < w * w / 300; k++) {
            seed = seed * 1664525u + 1013904223u;
            int cx = (int)((seed >> 16) % (uint32_t)w);
            seed = seed * 1664525u + 1013904223u;
            int cy = (int)((seed >> 16) % (uint32_t)w);
            uint8_t tone = (k & 1) ? 40 : 230;
            for (int dy = -1; dy <= 1; dy++) {
                for (int dx = -1; dx <= 1; dx++) {
                    int xx = cx + dx, yy = cy + dy;
                    if (xx >= 0 && xx < w && yy >= 0 && yy < w) {
                        gray.mutablePix[yy * w + xx] = tone;
                    }
                }
            }
        }
        QCDetectorOptions opts = QCDetectorOptionsDefault();
        opts.multi = YES;
        XCTAssertTrue(QCRobustDecodes(gray, payload, opts), @"noise and speckle failed");
    }

    // 3. 小模块 + 失焦模糊
    {
        QCGrayImage *gray = QCRobustMakePlanarQR(version, QCECLevelM, 3, payload, 3.25, 18, NULL);
        gray = QCGaussianBlur3x3(gray);
        gray = QCGaussianBlur3x3(gray);
        QCDetectorOptions opts = QCDetectorOptionsDefault();
        opts.multi = YES;
        XCTAssertTrue(QCRobustDecodes(gray, payload, opts), @"small defocus blur failed");
    }

    free(mat);
}

@end