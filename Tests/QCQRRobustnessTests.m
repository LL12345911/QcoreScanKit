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
#import "QCQRCodec.h"
#import <mach/mach.h>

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

/// 在画布中央渲染小尺寸二维码（用于远距离小码场景）。
static QCGrayImage *QCRobustMakeSmallInCanvas(int version, int ecLevel, int mask, NSString *payload,
                                              double moduleSize, int canvasW, int canvasH) {
    NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding];
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, ecLevel, mask, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, data);
    });
    QCGrayImage *g = [[QCGrayImage alloc] initWithWidth:canvasW height:canvasH];
    memset(g.mutablePix, 240, (size_t)(canvasW * canvasH));
    double qrW = (double)dim * moduleSize;
    double ox = floor(((double)canvasW - qrW) * 0.5);
    double oy = floor(((double)canvasH - qrW) * 0.5);
    for (int y = 0; y < canvasH; y++) {
        int v = (int)floor(((double)y + 0.5 - oy) / moduleSize);
        if (v < 0 || v >= dim) { continue; }
        for (int x = 0; x < canvasW; x++) {
            int u = (int)floor(((double)x + 0.5 - ox) / moduleSize);
            if (u >= 0 && u < dim && mat[v * dim + u]) {
                g.mutablePix[y * canvasW + x] = 20;
            }
        }
    }
    free(mat);
    return g;
}

/// 对灰度图叠加反光高光与亮边晕影：高光核心接近饱和，边缘将黑白对比整体洗白。
static void QCRobustApplyGlare(QCGrayImage *g, double cx, double cy, double rx, double ry, double coreFrac, double strength) {
    int w = g.width, h = g.height;
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            double dx = ((double)x - cx) / rx;
            double dy = ((double)y - cy) / ry;
            double r = sqrt(dx * dx + dy * dy);
            if (r >= 1.0) { continue; }
            uint8_t *p = g.mutablePix + y * w + x;
            if (r <= coreFrac) {
                *p = 253;
            } else {
                double f = strength * (1.0 - (r - coreFrac) / (1.0 - coreFrac));
                double v = (double)(*p) * (1.0 - f) + 252.0 * f;
                if (v > 255.0) { v = 255.0; }
                *p = (uint8_t)lrint(v);
            }
        }
    }
}

/// 渲染带正弦褶皱与折痕阴影的二维码。
static QCGrayImage *QCRobustMakeWrinkle(int version, int ecLevel, int mask, NSString *payload,
                                        double moduleSize, int pad, int canvasW, int canvasH,
                                        double amp, double creaseStrength) {
    NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding];
    int dim = 17 + 4 * version;
    bool *mat = QCEncodeTestQR(version, ecLevel, mask, ^(QCBitWriter *bw, int ver) {
        QCWriteByteSegment(bw, ver, data);
    });
    QCGrayImage *g = [[QCGrayImage alloc] initWithWidth:canvasW height:canvasH];
    memset(g.mutablePix, 242, (size_t)(canvasW * canvasH));
    double ox = ((double)canvasW - (double)dim * moduleSize) * 0.5;
    double oy = ((double)canvasH - (double)dim * moduleSize) * 0.5;
    double foldV = (double)dim * 0.56;
    double creaseY = oy + foldV * moduleSize;
    for (int y = 0; y < canvasH; y++) {
        for (int x = 0; x < canvasW; x++) {
            double u0 = ((double)x + 0.5 - ox) / moduleSize;
            double v0 = ((double)y + 0.5 - oy) / moduleSize;
            // 反向位移场：形成连续弯曲与折痕处的非平滑弯折；位移控制在 1 个模块内。
            double u = u0 + amp * sin(2.0 * M_PI * v0 / (double)dim + 0.4) + 0.35 * amp * sin(4.0 * M_PI * v0 / (double)dim);
            double v = v0 + amp * sin(2.0 * M_PI * u0 / (double)dim + 0.9);
            if (v0 > foldV) {
                v += 0.04 * (v0 - foldV);
                u += 0.03 * (v0 - foldV);
            }
            int uu = (int)floor(u);
            int vv = (int)floor(v);
            uint8_t val = 242;
            if (uu >= 0 && uu < dim && vv >= 0 && vv < dim && mat[vv * dim + uu]) {
                val = 18;
            }
            // 折痕处形成横向阴影带，模拟折叠纸张受光不均。
            double d = ((double)y - creaseY) / fmax(2.0, moduleSize * 1.6);
            double crease = exp(-0.5 * d * d) * creaseStrength;
            double outv = (double)val * (1.0 - crease);
            if (outv < 0) { outv = 0; }
            g.mutablePix[y * canvasW + x] = (uint8_t)lrint(outv);
        }
    }
    free(mat);
    return g;
}

@interface QCQRRobustnessTests : XCTestCase
@end

/// 读取当前进程物理内存占用（MB），用于大图性能与内存回归断言。
/// @return 物理内存占用，单位 MB；获取失败返回 0。
static double QCRobustFootprintMB(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t kr = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
    if (kr != KERN_SUCCESS) {
        return 0.0;
    }
    return (double)info.phys_footprint / (1024.0 * 1024.0);
}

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


- (void)testSpecularGlareDecode {
    NSString *payload = @"SPECULAR-GLARE-ROBUSTNESS-2026";
    int version = 3;
    int dim = 17 + 4 * version;
    double ms = 8.0, pad = 42.0;
    int w = (int)ceil((double)dim * ms + 2.0 * pad);

    // 1) 数据区局部高光 + 洗白晕边（Balanced 默认档应可恢复）
    {
        QCGrayImage *gray = QCRobustMakePlanarQR(version, QCECLevelM, 3, payload, ms, (int)pad, NULL);
        QCRobustApplyGlare(gray, (double)w * 0.60, (double)w * 0.55, (double)w * 0.26, (double)w * 0.30, 0.50, 0.80);
        QCDetectorOptions opts = QCDetectorOptionsDefault();
        opts.multi = YES;
        XCTAssertTrue(QCRobustDecodes(gray, payload, opts), @"moderate specular glare failed");
    }

    // 2) 高光覆盖定位图案边缘，需要开放外圈扫描与通道/增强兜底
    {
        QCGrayImage *gray = QCRobustMakePlanarQR(version, QCECLevelM, 3, payload, ms, (int)pad, NULL);
        double finderX = pad + 3.5 * ms;
        double finderY = pad + 3.5 * ms;
        QCRobustApplyGlare(gray, finderX + 1.2 * ms, finderY + 0.4 * ms, 3.4 * ms, 3.6 * ms, 0.28, 0.85);
        QCDetectorOptions opts = QCDetectorOptionsDefault();
        opts.multi = YES;
        opts.effort = QCDetectorEffortDeep;
        XCTAssertTrue(QCRobustDecodes(gray, payload, opts), @"finder specular glare failed");
    }
}

- (void)testWrinkleCreaseDecode {
    NSString *payload = @"WRINKLE-CREASE-ROBUSTNESS-2026";
    int version = 4;
    int dim = 17 + 4 * version;
    double ms = 7.0, pad = 40.0;
    int w = (int)ceil((double)dim * ms + 2.0 * pad + 80.0);
    QCGrayImage *gray = QCRobustMakeWrinkle(version, QCECLevelM, 2, payload, ms, (int)pad, w, w, 0.70, 0.55);
    QCDetectorOptions opts = QCDetectorOptionsDefault();
    opts.multi = YES;
    opts.effort = QCDetectorEffortDeep;
    XCTAssertTrue(QCRobustDecodes(gray, payload, opts), @"wrinkle crease failed");
}

- (void)testTimeBudgetReturnsPromptlyOnNoise {
    // 纯噪声在 Deep 档下会尝试所有恢复任务；设置时间预算后应在预算附近及时返回且不误识别。
    int w = 240, h = 240;
    QCGrayImage *noise = [[QCGrayImage alloc] initWithWidth:w height:h];
    uint32_t seed = 0x12345678u;
    for (int i = 0; i < w * h; i++) {
        seed = seed * 1664525u + 1013904223u;
        noise.mutablePix[i] = (uint8_t)(seed >> 24);
    }
    QCDetectorOptions opts = QCDetectorOptionsDefault();
    opts.multi = NO;
    opts.effort = QCDetectorEffortDeep;
    opts.timeBudgetMs = 60.0;
    CFTimeInterval start = CFAbsoluteTimeGetCurrent();
    NSArray<QCDetectorResult *> *res = QCDetectAndDecodeGray(noise, opts);
    double elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0;
    XCTAssertEqual(res.count, 0u, @"noise must not decode");
    XCTAssertLessThan(elapsedMs, 1000.0, @"time budget did not stop Deep noise promptly: %.1fms", elapsedMs);

    // 正常二维码在预算内仍应正常解码。
    QCGrayImage *qr = QCRobustMakePlanarQR(2, QCECLevelM, 2, @"TIME-BUDGET-OK", 6.0, 24, NULL);
    QCDetectorOptions normal = QCDetectorOptionsDefault();
    normal.multi = NO;
    normal.effort = QCDetectorEffortDeep;
    normal.timeBudgetMs = 500.0;
    XCTAssertTrue(QCRobustDecodes(qr, @"TIME-BUDGET-OK", normal), @"normal decode failed under time budget");
}

- (void)testFarSmallCodeDecode {
    NSString *payload = @"DISTANT-SMALL-QR-2026";
    int version = 2;
    // 1080p 画布中的 2px 模块小码，同时验证单码模式与多码模式。
    QCGrayImage *gray = QCRobustMakeSmallInCanvas(version, QCECLevelM, 1, payload, 1.8, 1920, 1080);
    // 叠加低幅确定性噪声，模拟远距离拍摄的图像噪声与压缩痕迹。
    uint32_t seed = 0x9E3779B9u;
    for (int i = 0; i < gray.width * gray.height; i++) {
        seed = seed * 1664525u + 1013904223u;
        int noise = (int)((seed >> 24) % 21) - 10;
        int v = (int)gray.mutablePix[i] + noise;
        if (v < 0) { v = 0; }
        if (v > 255) { v = 255; }
        gray.mutablePix[i] = (uint8_t)v;
    }
    QCDetectorOptions single = QCDetectorOptionsDefault();
    single.multi = NO;
    single.effort = QCDetectorEffortBalanced;
    XCTAssertTrue(QCRobustDecodes(gray, payload, single), @"far small single failed");
    QCDetectorOptions multi = QCDetectorOptionsDefault();
    multi.multi = YES;
    multi.effort = QCDetectorEffortBalanced;
    XCTAssertTrue(QCRobustDecodes(gray, payload, multi), @"far small multi failed");

    // 更小且轻度失焦的远距离码，验证 Deep 档放大/ROI 兜底。
    QCGrayImage *soft = QCRobustMakeSmallInCanvas(version, QCECLevelM, 1, payload, 2.0, 1920, 1080);
    soft = QCGaussianBlur3x3(soft);
    QCDetectorOptions deep = QCDetectorOptionsDefault();
    deep.multi = NO;
    deep.effort = QCDetectorEffortDeep;
    XCTAssertTrue(QCRobustDecodes(soft, payload, deep), @"far small blurred failed");
}


- (void)testPerformance1080pFastDecode {
    NSString *payload = @"PERF-1080P-QR-2026";
    QCGrayImage *gray = QCRobustMakeSmallInCanvas(4, QCECLevelM, 1, payload, 12.0, 1920, 1080);
    double beforeMB = QCRobustFootprintMB();
    QCDetectorOptions opts = QCDetectorOptionsDefault();
    opts.multi = NO;
    opts.effort = QCDetectorEffortFast;
    opts.timeBudgetMs = 1500.0;
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    BOOL ok = QCRobustDecodes(gray, payload, opts);
    double elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0;
    double deltaMB = QCRobustFootprintMB() - beforeMB;
    XCTAssertTrue(ok, @"1080p Fast decode failed");
    XCTAssertLessThan(elapsedMs, 3000.0, @"1080p Fast 耗时过高: %.1fms", elapsedMs);
    XCTAssertLessThan(deltaMB, 256.0, @"1080p Fast 内存增量过高: %.1fMB", deltaMB);
    NSLog(@"[QCorePerf] 1920x1080 Fast decode %.1fms, footprint delta %.1fMB", elapsedMs, deltaMB);
}

- (void)testPerformance12MPFastDecodeAndMemory {
    NSString *payload = @"PERF-12MP-QR-2026";
    QCGrayImage *gray = QCRobustMakeSmallInCanvas(4, QCECLevelM, 1, payload, 16.0, 4000, 3000);
    double beforeMB = QCRobustFootprintMB();
    QCDetectorOptions opts = QCDetectorOptionsDefault();
    opts.multi = NO;
    opts.effort = QCDetectorEffortFast;
    opts.timeBudgetMs = 2000.0;
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    BOOL ok = QCRobustDecodes(gray, payload, opts);
    double elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0;
    double deltaMB = QCRobustFootprintMB() - beforeMB;
    XCTAssertTrue(ok, @"12MP Fast decode failed");
    XCTAssertLessThan(elapsedMs, 5000.0, @"12MP Fast 耗时过高: %.1fms", elapsedMs);
    XCTAssertLessThan(deltaMB, 512.0, @"12MP Fast 内存增量过高: %.1fMB", deltaMB);
    NSLog(@"[QCorePerf] 4000x3000 Fast decode %.1fms, footprint delta %.1fMB", elapsedMs, deltaMB);
}


- (void)testNoisePrefilterKeepsLocalQRDecodable {
    QCQRGenerateOptions gen = QCQRGenerateOptionsDefault();
    gen.pixelSize = 240;
    gen.quietZone = 4;
    NSError *error = nil;
    CGImageRef qrImage = QCQRCreateImage(@"NOISE-BG-LOCAL-QR-2026", &gen, &error);
    XCTAssertTrue(qrImage != NULL, @"generate QR failed");
    QCGrayImage *qr = [QCGrayImage imageFromCGImage:qrImage mode:QCChannelLuma];
    CGImageRelease(qrImage);
    int W = 1400, H = 1200;
    QCGrayImage *canvas = [[QCGrayImage alloc] initWithWidth:W height:H];
    uint32_t seed = 0x12345678u;
    for (int i = 0; i < W * H; i++) {
        seed = seed * 1664525u + 1013904223u;
        canvas.mutablePix[i] = (uint8_t)(seed >> 24);
    }
    int ox = 700 - qr.width / 2;
    int oy = 600 - qr.height / 2;
    for (int y = 0; y < qr.height; y++) {
        memcpy(canvas.mutablePix + (oy + y) * W + ox, qr.pix + y * qr.width, (size_t)qr.width);
    }
    QCDetectorOptions opts = QCDetectorOptionsDefault();
    opts.multi = NO;
    opts.effort = QCDetectorEffortDeep;
    opts.timeBudgetMs = 1500.0;
    NSArray<QCDetectorResult *> *results = QCDetectAndDecodeGray(canvas, opts);
    XCTAssertEqual(results.count, 1u, @"noise prefilter must not skip local QR on noise background");
    if (results.count > 0) {
        XCTAssertEqualObjects(results.firstObject.text, @"NOISE-BG-LOCAL-QR-2026");
    }

    // 纯随机噪声仍应快速返回空结果。
    QCGrayImage *noise = [[QCGrayImage alloc] initWithWidth:400 height:400];
    seed = 0x12345678u;
    for (int i = 0; i < 400 * 400; i++) {
        seed = seed * 1664525u + 1013904223u;
        noise.mutablePix[i] = (uint8_t)(seed >> 24);
    }
    opts.timeBudgetMs = 1500.0;
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    NSArray<QCDetectorResult *> *noiseResults = QCDetectAndDecodeGray(noise, opts);
    double elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0;
    XCTAssertEqual(noiseResults.count, 0u);
    XCTAssertLessThan(elapsedMs, 200.0, @"纯噪声预筛耗时异常: %.1fms", elapsedMs);
}

@end