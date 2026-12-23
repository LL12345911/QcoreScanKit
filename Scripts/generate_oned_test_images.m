//
//  generate_oned_test_images.m
//  QcoreScanKit
//
//  生成 TestImages/OneD/ 下的一维码测试图片与 manifest.json。
//  覆盖 EAN-13、UPC-A、Code 128、Code 39、旋转、轻度模糊、低对比度、多码与空白负样本。
//
//  编译与运行示例（仅需 Foundation / CoreGraphics / ImageIO，不依赖 QR 核心）：
//    clang -fobjc-arc -fmodules -isysroot "$(xcrun --show-sdk-path)" \
//      -I QcoreScanKit/Classes/Core/OneD -I QcoreScanKit/Classes/Core/Public \
//      -framework Foundation -framework CoreGraphics -framework ImageIO \
//      -o /tmp/generate_oned_test_images Scripts/generate_oned_test_images.m
//    /tmp/generate_oned_test_images TestImages/OneD
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>
#import "QC1DEAN.h"
#import "QC1DCode128.h"
#import "QC1DCode39.h"

#pragma mark - 条码编码

/// 将条空宽度数组（首段为黑条）转为模块位串。
/// @param runs 条空宽度。
/// @param count 段数。
/// @param bits 输出位串缓冲。
/// @param capacity 输出容量。
/// @return 返回模块数量；容量不足返回 0。
static int QC1DGenBitsFromRuns(const int *runs, int count, char *bits, int capacity) {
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

/// 生成 EAN-13 条空宽度序列（首位 0 即物理 UPC-A）。
/// @param digits 13 位 EAN-13 数字字符串。
/// @param runs 输出条空宽度。
/// @param runCount 输出段数。
/// @return 成功返回 true。
static bool QC1DGenEAN13Runs(const char *digits, int *runs, int *runCount) {
    if (!digits || strlen(digits) != 13) {
        return false;
    }
    int count = 0;
    runs[count++] = 1;
    runs[count++] = 1;
    runs[count++] = 1;
    int first = digits[0] - '0';
    const char *parity = QC1DEANParityPatterns[first];
    for (int i = 1; i <= 6; i++) {
        int digit = digits[i] - '0';
        const int *widths = (parity[i - 1] == 'G') ? QC1DEANGWidths[digit] : QC1DEANLWidths[digit];
        for (int j = 0; j < 4; j++) {
            runs[count++] = widths[j];
        }
    }
    for (int j = 0; j < 5; j++) {
        runs[count++] = 1;
    }
    for (int i = 7; i <= 12; i++) {
        int digit = digits[i] - '0';
        for (int j = 0; j < 4; j++) {
            runs[count++] = QC1DEANLWidths[digit][j];
        }
    }
    runs[count++] = 1;
    runs[count++] = 1;
    runs[count++] = 1;
    *runCount = count;
    return count == 59;
}

/// 生成 Code 128B 条空宽度序列（含 start/checksum/stop）。
/// @param text 可打印 ASCII 文本。
/// @param runs 输出条空宽度。
/// @param runCount 输出段数。
/// @return 成功返回 true。
static bool QC1DGenCode128Runs(const char *text, int *runs, int *runCount) {
    if (!text) {
        return false;
    }
    int symbols[256];
    int symbolCount = 0;
    symbols[symbolCount++] = 104; // Start B
    int checksum = 104 % 103;
    int dataIndex = 0;
    for (const char *p = text; *p != '\0'; p++) {
        unsigned char ch = (unsigned char)*p;
        if (ch < 32 || ch > 126 || symbolCount >= 254) {
            return false;
        }
        int value = (int)ch - 32;
        symbols[symbolCount++] = value;
        dataIndex++;
        checksum = (checksum + value * dataIndex) % 103;
    }
    symbols[symbolCount++] = checksum;
    symbols[symbolCount++] = 106; // Stop
    int count = 0;
    for (int i = 0; i < symbolCount; i++) {
        const char *pattern = QC1DCode128Patterns[symbols[i]];
        for (int j = 0; pattern[j] != '\0'; j++) {
            runs[count++] = pattern[j] - '0';
        }
    }
    *runCount = count;
    return true;
}

/// 生成 Code 39 条空宽度序列（宽窄比 2，含起止符 *）。
/// @param text 标准 43 字符文本。
/// @param runs 输出条空宽度。
/// @param runCount 输出段数。
/// @return 成功返回 true。
static bool QC1DGenCode39Runs(const char *text, int *runs, int *runCount) {
    if (!text) {
        return false;
    }
    size_t length = strlen(text);
    int count = 0;
    for (size_t i = 0; i < length + 2; i++) {
        char ch = (i == 0 || i == length + 1) ? '*' : text[i - 1];
        int encoding = -1;
        if (ch == '*') {
            encoding = QC1D_CODE39_ASTERISK;
        } else {
            for (int k = 0; k < 43; k++) {
                if (QC1DCode39Alphabet[k] == ch) {
                    encoding = QC1DCode39Encodings[k];
                    break;
                }
            }
        }
        if (encoding < 0) {
            return false;
        }
        for (int bit = 0; bit < 9; bit++) {
            bool wide = ((encoding >> (8 - bit)) & 1) != 0;
            runs[count++] = wide ? 2 : 1;
        }
        if (i < length + 1) {
            runs[count++] = 1;
        }
    }
    *runCount = count;
    return true;
}

#pragma mark - 灰度绘制与 PNG 写出

/// 8 位灰度画布结构。
typedef struct {
    int width;
    int height;
    uint8_t *pixels;
} QC1DGenCanvas;

/// 创建白色灰度画布。
/// @param width 宽度。
/// @param height 高度。
/// @return 返回画布；失败返回像素为 NULL 的结构。
static QC1DGenCanvas QC1DGenCanvasCreate(int width, int height) {
    QC1DGenCanvas canvas;
    canvas.width = width;
    canvas.height = height;
    canvas.pixels = (uint8_t *)malloc((size_t)width * (size_t)height);
    if (canvas.pixels) {
        memset(canvas.pixels, 255, (size_t)width * (size_t)height);
    }
    return canvas;
}

/// 将模块位串绘制到灰度画布，支持旋转与任意中心位置。
/// @param canvas 画布。
/// @param bits 模块位串，'1' 为黑条。
/// @param moduleCount 模块数量。
/// @param scale 每个模块像素宽度。
/// @param barcodeHeight 条码高度（像素）。
/// @param angleDegrees 旋转角（度）。
/// @param centerX 码中心 x。
/// @param centerY 码中心 y。
static void QC1DGenDrawBarcode(QC1DGenCanvas *canvas, const char *bits, int moduleCount,
                               int scale, double barcodeHeight, double angleDegrees,
                               double centerX, double centerY) {
    if (!canvas || !canvas->pixels || !bits || moduleCount <= 0 || scale <= 0) {
        return;
    }
    double rad = angleDegrees * M_PI / 180.0;
    double cs = cos(rad);
    double sn = sin(rad);
    double halfWidth = (double)moduleCount * (double)scale * 0.5;
    double halfHeight = barcodeHeight * 0.5;
    for (int y = 0; y < canvas->height; y++) {
        for (int x = 0; x < canvas->width; x++) {
            double dx = (double)x - centerX;
            double dy = (double)y - centerY;
            double lx = dx * cs + dy * sn;
            double ly = -dx * sn + dy * cs;
            if (fabs(ly) > halfHeight) {
                continue;
            }
            int module = (int)floor((lx + halfWidth) / (double)scale);
            if (module >= 0 && module < moduleCount && bits[module] == '1') {
                canvas->pixels[(size_t)y * (size_t)canvas->width + (size_t)x] = 0;
            }
        }
    }
}

/// 对画布做盒式模糊。
/// @param canvas 画布。
/// @param radius 模糊半径。
static void QC1DGenBoxBlur(QC1DGenCanvas *canvas, int radius) {
    if (!canvas || !canvas->pixels || radius <= 0) {
        return;
    }
    size_t size = (size_t)canvas->width * (size_t)canvas->height;
    uint8_t *copy = (uint8_t *)malloc(size);
    if (!copy) {
        return;
    }
    memcpy(copy, canvas->pixels, size);
    for (int y = 0; y < canvas->height; y++) {
        for (int x = 0; x < canvas->width; x++) {
            int sum = 0;
            int count = 0;
            for (int oy = -radius; oy <= radius; oy++) {
                int yy = y + oy;
                if (yy < 0 || yy >= canvas->height) {
                    continue;
                }
                for (int ox = -radius; ox <= radius; ox++) {
                    int xx = x + ox;
                    if (xx < 0 || xx >= canvas->width) {
                        continue;
                    }
                    sum += copy[(size_t)yy * (size_t)canvas->width + (size_t)xx];
                    count++;
                }
            }
            canvas->pixels[(size_t)y * (size_t)canvas->width + (size_t)x] =
                (uint8_t)(count > 0 ? sum / count : 255);
        }
    }
    free(copy);
}

/// 将画布白/黑映射到指定低对比度灰度。
/// @param canvas 画布。
/// @param darkValue 黑条灰度。
/// @param lightValue 背景灰度。
static void QC1DGenApplyContrast(QC1DGenCanvas *canvas, uint8_t darkValue, uint8_t lightValue) {
    if (!canvas || !canvas->pixels) {
        return;
    }
    size_t size = (size_t)canvas->width * (size_t)canvas->height;
    for (size_t i = 0; i < size; i++) {
        uint8_t v = canvas->pixels[i];
        if (v < 128) {
            canvas->pixels[i] = darkValue;
        } else if (v > 200) {
            canvas->pixels[i] = lightValue;
        }
    }
}

/// 将灰度画布写出为 PNG。
/// @param canvas 画布。
/// @param path 输出路径。
/// @return 成功返回 true。
static bool QC1DGenWritePNG(QC1DGenCanvas *canvas, NSString *path) {
    if (!canvas || !canvas->pixels || path.length == 0) {
        return false;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL,
                                                              canvas->pixels,
                                                              (size_t)canvas->width * (size_t)canvas->height,
                                                              NULL);
    CGImageRef image = CGImageCreate((size_t)canvas->width,
                                     (size_t)canvas->height,
                                     8,
                                     8,
                                     (size_t)canvas->width,
                                     colorSpace,
                                     kCGBitmapByteOrderDefault,
                                     provider,
                                     NULL,
                                     false,
                                     kCGRenderingIntentDefault);
    bool ok = false;
    if (image) {
        NSURL *url = [NSURL fileURLWithPath:path];
        CGImageDestinationRef destination = CGImageDestinationCreateWithURL((__bridge CFURLRef)url,
                                                                            CFSTR("public.png"),
                                                                            1,
                                                                            NULL);
        if (destination) {
            CGImageDestinationAddImage(destination, image, NULL);
            ok = CGImageDestinationFinalize(destination);
            CFRelease(destination);
        }
        CGImageRelease(image);
    }
    if (provider) {
        CGDataProviderRelease(provider);
    }
    if (colorSpace) {
        CGColorSpaceRelease(colorSpace);
    }
    return ok;
}

#pragma mark - 生成用例

/// 生成单码图片并写出。
/// @param directory 输出目录。
/// @param fileName 文件名。
/// @param digits 13 位 EAN-13 数字。
/// @param scale 模块宽度。
/// @param canvasWidth 画布宽。
/// @param canvasHeight 画布高。
/// @param barcodeHeight 条码高。
/// @param angle 旋转角。
/// @param blurRadius 模糊半径，0 不模糊。
/// @param dark 黑条灰度。
/// @param light 背景灰度。
/// @return 成功返回 true。
static bool QC1DGenEANImage(NSString *directory, NSString *fileName, const char *digits,
                            int scale, int canvasWidth, int canvasHeight, double barcodeHeight,
                            double angle, int blurRadius, uint8_t dark, uint8_t light) {
    int runs[128];
    int runCount = 0;
    if (!QC1DGenEAN13Runs(digits, runs, &runCount)) {
        return false;
    }
    char bits[512];
    int modules = QC1DGenBitsFromRuns(runs, runCount, bits, (int)sizeof(bits));
    if (modules <= 0) {
        return false;
    }
    QC1DGenCanvas canvas = QC1DGenCanvasCreate(canvasWidth, canvasHeight);
    if (!canvas.pixels) {
        return false;
    }
    QC1DGenDrawBarcode(&canvas, bits, modules, scale, barcodeHeight, angle,
                       canvasWidth * 0.5, canvasHeight * 0.5);
    if (blurRadius > 0) {
        QC1DGenBoxBlur(&canvas, blurRadius);
    }
    if (dark != 0 || light != 255) {
        QC1DGenApplyContrast(&canvas, dark, light);
    }
    bool ok = QC1DGenWritePNG(&canvas, [directory stringByAppendingPathComponent:fileName]);
    free(canvas.pixels);
    return ok;
}

/// 生成 Code 128 / Code 39 单码图片并写出。
/// @param directory 输出目录。
/// @param fileName 文件名。
/// @param text 数据文本。
/// @param isCode128 true 为 Code 128B，false 为 Code 39。
/// @param scale 模块宽度。
/// @param canvasWidth 画布宽。
/// @param canvasHeight 画布高。
/// @param barcodeHeight 条码高。
/// @param angle 旋转角。
/// @param blurRadius 模糊半径。
/// @param dark 黑条灰度。
/// @param light 背景灰度。
/// @return 成功返回 true。
static bool QC1DGenTextImage(NSString *directory, NSString *fileName, const char *text,
                             bool isCode128, int scale, int canvasWidth, int canvasHeight,
                             double barcodeHeight, double angle, int blurRadius,
                             uint8_t dark, uint8_t light) {
    int runs[1024];
    int runCount = 0;
    bool encoded = isCode128 ? QC1DGenCode128Runs(text, runs, &runCount)
                             : QC1DGenCode39Runs(text, runs, &runCount);
    if (!encoded) {
        return false;
    }
    char bits[2048];
    int modules = QC1DGenBitsFromRuns(runs, runCount, bits, (int)sizeof(bits));
    if (modules <= 0) {
        return false;
    }
    QC1DGenCanvas canvas = QC1DGenCanvasCreate(canvasWidth, canvasHeight);
    if (!canvas.pixels) {
        return false;
    }
    QC1DGenDrawBarcode(&canvas, bits, modules, scale, barcodeHeight, angle,
                       canvasWidth * 0.5, canvasHeight * 0.5);
    if (blurRadius > 0) {
        QC1DGenBoxBlur(&canvas, blurRadius);
    }
    if (dark != 0 || light != 255) {
        QC1DGenApplyContrast(&canvas, dark, light);
    }
    bool ok = QC1DGenWritePNG(&canvas, [directory stringByAppendingPathComponent:fileName]);
    free(canvas.pixels);
    return ok;
}

/// 生成多码图片：左侧 EAN-13，右侧 Code 128。
/// @param directory 输出目录。
/// @param fileName 文件名。
/// @return 成功返回 true。
static bool QC1DGenMultiImage(NSString *directory, NSString *fileName) {
    int runs[1024];
    int runCount = 0;
    char eanBits[512];
    char code128Bits[2048];
    if (!QC1DGenEAN13Runs("4006381333931", runs, &runCount)) {
        return false;
    }
    int eanModules = QC1DGenBitsFromRuns(runs, runCount, eanBits, (int)sizeof(eanBits));
    if (!QC1DGenCode128Runs("Hello", runs, &runCount)) {
        return false;
    }
    int code128Modules = QC1DGenBitsFromRuns(runs, runCount, code128Bits, (int)sizeof(code128Bits));
    if (eanModules <= 0 || code128Modules <= 0) {
        return false;
    }
    QC1DGenCanvas canvas = QC1DGenCanvasCreate(1400, 300);
    if (!canvas.pixels) {
        return false;
    }
    QC1DGenDrawBarcode(&canvas, eanBits, eanModules, 3, 120, 0, 300, 150);
    QC1DGenDrawBarcode(&canvas, code128Bits, code128Modules, 3, 120, 0, 1050, 150);
    bool ok = QC1DGenWritePNG(&canvas, [directory stringByAppendingPathComponent:fileName]);
    free(canvas.pixels);
    return ok;
}

/// 生成空白负样本。
/// @param directory 输出目录。
/// @param fileName 文件名。
/// @return 成功返回 true。
static bool QC1DGenBlankImage(NSString *directory, NSString *fileName) {
    QC1DGenCanvas canvas = QC1DGenCanvasCreate(600, 300);
    if (!canvas.pixels) {
        return false;
    }
    bool ok = QC1DGenWritePNG(&canvas, [directory stringByAppendingPathComponent:fileName]);
    free(canvas.pixels);
    return ok;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *outputDir = (argc > 1)
            ? [NSString stringWithUTF8String:argv[1]]
            : @"/Users/mars/Desktop/CarolApp/General-Library/QcoreScanKit/TestImages/OneD";
        NSError *dirError = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:outputDir
                                       withIntermediateDirectories:YES
                                                        attributes:nil
                                                             error:&dirError]) {
            fprintf(stderr, "创建输出目录失败: %s\n", dirError.localizedDescription.UTF8String ?: "unknown");
            return 1;
        }

        NSMutableArray<NSDictionary *> *manifest = [NSMutableArray array];
        void (^addEntry)(NSString *, NSString *, NSArray<NSString *> *, NSString *, NSString *, BOOL, BOOL, NSString *) =
            ^(NSString *file, NSString *category, NSArray<NSString *> *expected,
              NSString *symbology, NSString *scenario, BOOL multi, BOOL expectNoDecode, NSString *notes) {
                NSMutableDictionary *entry = [NSMutableDictionary dictionary];
                entry[@"file"] = file;
                entry[@"category"] = category;
                entry[@"scenario"] = scenario;
                entry[@"expected"] = expected;
                entry[@"symbology"] = symbology;
                entry[@"multi"] = @(multi);
                entry[@"expect_no_decode"] = @(expectNoDecode);
                entry[@"notes"] = notes;
                [manifest addObject:entry];
            };

        bool ok = true;
        ok &= QC1DGenEANImage(outputDir, @"01_ean13_clean.png", "4006381333931",
                              5, 720, 260, 140, 0, 0, 0, 255);
        addEntry(@"01_ean13_clean.png", @"基础一维码", @[@"4006381333931"], @"EAN-13",
                 @"ean13_clean", NO, NO, @"EAN-13 正放清晰图，5px 模块，4 模块以上静区。");

        ok &= QC1DGenEANImage(outputDir, @"02_upca_clean.png", "0036000291452",
                              5, 720, 260, 140, 0, 0, 0, 255);
        addEntry(@"02_upca_clean.png", @"基础一维码", @[@"036000291452"], @"UPC-A",
                 @"upca_clean", NO, NO, @"UPC-A 物理条码（EAN-13 首位 0），按 UPC-A 返回 12 位。");

        ok &= QC1DGenTextImage(outputDir, @"03_code128_clean.png", "Code128-2026",
                               true, 4, 900, 260, 130, 0, 0, 0, 255);
        addEntry(@"03_code128_clean.png", @"基础一维码", @[@"Code128-2026"], @"Code 128",
                 @"code128_clean", NO, NO, @"Code 128B 正放清晰图，含起止符与校验位。");

        ok &= QC1DGenTextImage(outputDir, @"04_code39_clean.png", "CODE39-2026",
                               false, 3, 760, 260, 140, 0, 0, 0, 255);
        addEntry(@"04_code39_clean.png", @"基础一维码", @[@"CODE39-2026"], @"Code 39",
                 @"code39_clean", NO, NO, @"Code 39 正放清晰图，宽窄比 2，含数字与连字符。");

        ok &= QC1DGenEANImage(outputDir, @"05_ean13_rotated_30deg.png", "4006381333931",
                              5, 680, 680, 140, 30, 0, 0, 255);
        addEntry(@"05_ean13_rotated_30deg.png", @"旋转与模糊", @[@"4006381333931"], @"EAN-13",
                 @"ean13_rotated_30deg", NO, NO, @"EAN-13 旋转 30 度，用于验证多角度扫描线。");

        ok &= QC1DGenTextImage(outputDir, @"06_code128_blur.png", "Code128-2026",
                               true, 4, 900, 260, 130, 0, 1, 0, 255);
        addEntry(@"06_code128_blur.png", @"旋转与模糊", @[@"Code128-2026"], @"Code 128",
                 @"code128_blur", NO, NO, @"Code 128B 经 3x3 盒式模糊，验证轻度失焦鲁棒性。");

        ok &= QC1DGenMultiImage(outputDir, @"07_multi_ean13_code128.png");
        addEntry(@"07_multi_ean13_code128.png", @"多码", @[@"4006381333931", @"Hello"], @"EAN-13 + Code 128",
                 @"multi_ean13_code128", YES, NO, @"同一画面左侧 EAN-13、右侧 Code 128，multi=YES 应返回 2 个结果。");

        ok &= QC1DGenTextImage(outputDir, @"08_code39_rotated_180deg.png", "CODE39-2026",
                               false, 3, 760, 300, 140, 180, 0, 0, 255);
        addEntry(@"08_code39_rotated_180deg.png", @"旋转与模糊", @[@"CODE39-2026"], @"Code 39",
                 @"code39_rotated_180deg", NO, NO, @"Code 39 旋转 180 度，验证反向扫描。");

        ok &= QC1DGenTextImage(outputDir, @"09_code128_rotated_45deg.png", "Code128-2026",
                               true, 3, 760, 760, 120, 45, 0, 0, 255);
        addEntry(@"09_code128_rotated_45deg.png", @"旋转与模糊", @[@"Code128-2026"], @"Code 128",
                 @"code128_rotated_45deg", NO, NO, @"Code 128B 旋转 45 度，验证斜向扫描。");

        ok &= QC1DGenTextImage(outputDir, @"10_code128_low_contrast.png", "LOW-CONTRAST-1D",
                               true, 4, 860, 260, 130, 0, 0, 70, 180);
        addEntry(@"10_code128_low_contrast.png", @"低对比度", @[@"LOW-CONTRAST-1D"], @"Code 128",
                 @"code128_low_contrast", NO, NO, @"低对比度 Code 128B（黑 70 / 白 180），验证自适应阈值。");

        ok &= QC1DGenBlankImage(outputDir, @"11_negative_blank.png");
        addEntry(@"11_negative_blank.png", @"负样本", @[], @"无",
                 @"negative_blank", NO, YES, @"纯白空白图，应返回未找到。");

        if (!ok) {
            fprintf(stderr, "部分测试图生成失败\n");
            return 1;
        }
        NSData *jsonData = [NSJSONSerialization dataWithJSONObject:manifest
                                                           options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                             error:NULL];
        NSString *manifestPath = [outputDir stringByAppendingPathComponent:@"manifest.json"];
        if (!jsonData || ![jsonData writeToFile:manifestPath atomically:YES]) {
            fprintf(stderr, "manifest 写出失败\n");
            return 1;
        }
        printf("已生成 %lu 张一维码测试图: %s\n",
               (unsigned long)manifest.count,
               outputDir.UTF8String ?: "unknown");
        return 0;
    }
}