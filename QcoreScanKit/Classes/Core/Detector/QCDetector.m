//
//  QCDetector.m
//  QCore
//
//  QR 检测/解码顶层入口：线程时间预算、纯噪声预筛与 Otsu 反色回退、公开 CGImage 接口。
//  各子模块拆分为独立 header-only 头文件（QCFinder.h、QCGroup.h、QCAlignment.h、
//  QCSampler*.h、QCDetectorSupport.h、QCDetectorPatterns.h、QCDetectorCascade.h、
//  QCDetectorResult.h），由本文件唯一包含一次，避免重复符号。
//

#import "QCDetectorResult.h"
#import "QCFinder.h"
#import "QCGroup.h"
#import "QCAlignment.h"
#import "QCSamplerPlanar.h"
#import "QCSamplerTiled.h"
#import "QCSamplerCurved.h"
#import "QCSamplerDeform.h"
#import "QCDetectorSupport.h"
#import "QCDetectorPatterns.h"
#import "QCDetectorCascade.h"

#pragma mark - 顶层入口

/// 快速判断输入是否近似均匀随机噪声：相邻像素几乎无平滑区域、平均差分高且直方图平坦。
/// 该预筛只过滤纯噪声类无码画面，避免 Deep 档在随机噪声上执行大量无效定位图案候选。
/// @param gray 输入灰度图。
/// @return YES 表示高度疑似纯噪声，可安全跳过检测。
static BOOL QCDetectorLooksLikePureNoise(QCGrayImage *gray) {
    if (gray == nil || gray.width < 16 || gray.height < 16) {
        return NO;
    }
    int w = gray.width;
    int h = gray.height;
    const int win = 64;
    long bins[16] = {0};
    long total = 0;
    long pairs = 0;
    long smooth = 0;
    double diffSum = 0.0;
    const uint8_t *pix = gray.pix;
    int stride = w;
    // 按 64x64 全分辨率窗口覆盖整图：纯噪声窗口平滑比例均很低；
    // 任一窗口出现明显平滑区域（二维码局部结构、模块块或文字）即不做预筛，避免误杀局部码。
    for (int wy = 0; wy < h; wy += win) {
        int yEnd = (wy + win < h) ? (wy + win) : h;
        for (int wx = 0; wx < w; wx += win) {
            int xEnd = (wx + win < w) ? (wx + win) : w;
            long localPairs = 0;
            long localSmooth = 0;
            for (int y = wy; y < yEnd; y++) {
                const uint8_t *row = pix + (size_t)y * (size_t)stride;
                const uint8_t *nextRow = (y + 1 < yEnd) ? (row + (size_t)stride) : NULL;
                for (int x = wx; x < xEnd; x++) {
                    uint8_t v = row[x];
                    bins[v >> 4]++;
                    total++;
                    if (x + 1 < xEnd) {
                        int d = ABS((int)v - (int)row[x + 1]);
                        diffSum += d;
                        pairs++;
                        localPairs++;
                        if (d <= 8) { smooth++; localSmooth++; }
                    }
                    if (nextRow != NULL) {
                        int d = ABS((int)v - (int)nextRow[x]);
                        diffSum += d;
                        pairs++;
                        localPairs++;
                        if (d <= 8) { smooth++; localSmooth++; }
                    }
                }
            }
            if (localPairs >= 64 && (double)localSmooth / (double)localPairs >= 0.20) {
                return NO;
            }
        }
    }
    if (pairs < 500 || total < 500) {
        return NO;
    }
    long maxBin = 0;
    for (int i = 0; i < 16; i++) {
        if (bins[i] > maxBin) { maxBin = bins[i]; }
    }
    double smoothFrac = (double)smooth / (double)pairs;
    double meanDiff = diffSum / (double)pairs;
    double maxBinFrac = (double)maxBin / (double)total;
    return smoothFrac < 0.12 && meanDiff > 40.0 && maxBinFrac < 0.12;
}

/// QCDetectAndDecodeGray：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @return 返回结果数组；失败或为空时返回 nil。
static NSArray<QCDetectorResult *> *QCDetectAndDecodeGrayUnbudgeted(QCGrayImage *gray, QCDetectorOptions opts) {
    if (QCDetectorLooksLikePureNoise(gray)) {
        return @[];
    }
    if (opts.pureBarcode) {
        int minwh = gray.width < gray.height ? gray.width : gray.height;
        int pad = minwh / 8;
        if (pad < 12) { pad = 12; }
        QCGrayImage *padded = QCPadWhiteBorder(gray, pad);
        NSArray<QCDetectorResult *> *res = QCRunCascade(padded, opts, (double)pad);
        if (res.count > 0 || QCDetectorTimedOut()) { return res; }
    }

    NSArray<QCDetectorResult *> *results = QCRunCascade(gray, opts, 0);
    if (QCHasDecoded(results)) { return results; }
    if (QCDetectorTimedOut()) { return results; }

    // 均匀画面不可能包含定位图案
    BOOL varied = NO;
    const uint8_t *pix = gray.pix;
    int total = gray.width * gray.height;
    if (total > 0) {
        uint8_t p0 = pix[0];
        for (int i = 1; i < total; i++) {
            if (pix[i] != p0) { varied = YES; break; }
        }
    }
    if (!varied) { return results; }

    QCBitMatrix *bm = QCGlobalOtsuBinarizer(gray);
    for (int inv = 0; inv < 2; inv++) {
        if (QCDetectorTimedOut()) { break; }
        BOOL inverted = inv == 1;
        if (inverted) { [bm invertBits]; }
        int patsCount = 0;
        // 与 Go 版一致：Otsu 反色回退扫描启用 openOuter，避免外圈与背景合并导致漏检。
        QCConcentricPattern *pats = QCFindPatternsEx(bm, NO, NO, YES, &patsCount);
        if (patsCount < 3) {
            free(pats);
            continue;
        }
        QCGrayImage *g = inverted ? [gray invertedImage] : gray;
        QCCascadeState st;
        st.opts = opts;
        st.results = [NSMutableArray array];
        st.unreadable = [NSMutableArray array];
        st.maxPatFound = 0;
        st.minMSFound = 1e9;
        st.maxMSFound = 0;
        st.decodedMinMS = 1e9;
        atomic_init(&st.foldBudget, 2);
        NSArray *dec = nil, *un = nil;
        int r = 0, totalP = 0, remCount = 0;
        double minMS = 0, maxMS = 0;
        QCPoint *remOrig = NULL;
        QCProcessPatternsOnBitMatrixDetailed(g, bm, nil, pats, patsCount, 1.0, 1.0, 0, opts, nil,
                                             NO, NO, NULL, YES, &st.foldBudget,
                                             &dec, &un, &r, &totalP, &minMS, &maxMS, &remOrig, &remCount);
        free(remOrig);
        free(pats);
        if (QCHasDecoded(dec)) {
            return QCTrimResults(dec, opts);
        }
    }
    return results;
}

/// QCDetectAndDecodeGray：二维码检测与解码顶层入口；按 opts.timeBudgetMs 设置线程局部截止时间。
/// @param gray 预提取的灰度图像。
/// @param opts 检测与解码选项。
/// @return 返回检测结果数组；无结果返回空数组。
NSArray<QCDetectorResult *> *QCDetectAndDecodeGray(QCGrayImage *gray, QCDetectorOptions opts) {
    if (gray == nil || gray.width <= 0 || gray.height <= 0) { return @[]; }
    uint64_t previousDeadline = QCDetectorDeadlineNanos;
    if (opts.timeBudgetMs > 0.0) {
        double nanos = opts.timeBudgetMs * 1000000.0;
        if (nanos > (double)UINT64_MAX / 2.0) { nanos = (double)(UINT64_MAX / 2); }
        QCDetectorDeadlineNanos = QCDetectorNowNanos() + (uint64_t)nanos;
    } else {
        QCDetectorDeadlineNanos = 0;
    }
    NSArray<QCDetectorResult *> *results = QCDetectAndDecodeGrayUnbudgeted(gray, opts);
    QCDetectorDeadlineNanos = previousDeadline;
    return results;
}

/// QCDetectAndDecodeCGImage：二维码检测相关计算。
/// @param image 输入图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @return 返回结果数组；失败或为空时返回 nil。
NSArray<QCDetectorResult *> *QCDetectAndDecodeCGImage(CGImageRef image, QCDetectorOptions opts) {
    if (image == NULL) { return @[]; }
    QCGrayImage *gray = [QCGrayImage imageFromCGImage:image mode:QCChannelLuma];
    return QCTrimResults(QCDetectAndDecodeGray(gray, opts), opts);
}
