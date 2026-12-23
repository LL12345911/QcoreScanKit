//
//  generate_twod_test_images.m
//  QcoreScanKit
//
//  生成 TestImages/TwoD/ 下的 PDF417 / Data Matrix / Aztec 测试图片与 manifest.json。
//
//  编译与运行示例：
//    xcrun clang -fobjc-arc -fmodules -isysroot "$(xcrun --show-sdk-path)" \
//      -framework Foundation -framework CoreGraphics -framework CoreImage -framework ImageIO \
//      -o /tmp/generate_twod_test_images Scripts/generate_twod_test_images.m
//    /tmp/generate_twod_test_images TestImages/TwoD
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/// 8 位灰度图像缓冲区，由本脚本分配与释放。
typedef struct {
    uint8_t *pixels; ///< 行优先灰度像素，调用方通过 QCGenFreeGray 释放。
    int width;       ///< 像素宽度。
    int height;      ///< 像素高度。
} QCGenGray;

/// 释放灰度图像缓冲区。
/// @param image 图像结构；像素指针释放后置空。
static void QCGenFreeGray(QCGenGray *image) {
    if (image && image->pixels) {
        free(image->pixels);
        image->pixels = NULL;
    }
    if (image) {
        image->width = 0;
        image->height = 0;
    }
}

/// 将灰度缓冲区写入 PNG 文件。
/// @param image 灰度图像。
/// @param path 输出路径。
/// @return 写入成功返回 YES。
static BOOL QCGenWriteGrayPNG(const QCGenGray *image, NSString *path) {
    if (!image || !image->pixels || image->width <= 0 || image->height <= 0) {
        return NO;
    }
    CFDataRef data = CFDataCreate(NULL, image->pixels, (CFIndex)image->width * (CFIndex)image->height);
    CGDataProviderRef provider = data ? CGDataProviderCreateWithCFData(data) : NULL;
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGImageRef cgImage = NULL;
    if (provider && colorSpace) {
        cgImage = CGImageCreate((size_t)image->width,
                                (size_t)image->height,
                                8,
                                8,
                                (size_t)image->width,
                                colorSpace,
                                (CGBitmapInfo)kCGImageAlphaNone,
                                provider,
                                NULL,
                                false,
                                kCGRenderingIntentDefault);
    }
    if (colorSpace) {
        CGColorSpaceRelease(colorSpace);
    }
    if (provider) {
        CGDataProviderRelease(provider);
    }
    if (data) {
        CFRelease(data);
    }
    if (!cgImage) {
        return NO;
    }
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef destination = CGImageDestinationCreateWithURL((__bridge CFURLRef)url,
                                                                        CFSTR("public.png"),
                                                                        1,
                                                                        NULL);
    BOOL ok = NO;
    if (destination) {
        CGImageDestinationAddImage(destination, cgImage, NULL);
        ok = CGImageDestinationFinalize(destination);
        CFRelease(destination);
    }
    CGImageRelease(cgImage);
    return ok;
}

/// 将任意 CGImage 以最近邻整数倍放大绘制到带白色静区的灰度画布。
/// @param source 源图像。
/// @param targetMaxDimension 输出码图目标最大边长（像素）。
/// @param margin 四周白色静区（像素）。
/// @return 成功返回灰度图像；失败时 pixels 为 NULL。
static QCGenGray QCGenRenderCGImage(CGImageRef source, int targetMaxDimension, int margin) {
    QCGenGray result = {NULL, 0, 0};
    if (!source) {
        return result;
    }
    int srcW = (int)CGImageGetWidth(source);
    int srcH = (int)CGImageGetHeight(source);
    if (srcW <= 0 || srcH <= 0) {
        return result;
    }
    int maxSide = srcW > srcH ? srcW : srcH;
    int scale = targetMaxDimension / maxSide;
    if (scale < 1) {
        scale = 1;
    }
    int drawW = srcW * scale;
    int drawH = srcH * scale;
    int outW = drawW + margin * 2;
    int outH = drawH + margin * 2;
    uint8_t *pixels = (uint8_t *)malloc((size_t)outW * (size_t)outH);
    if (!pixels) {
        return result;
    }
    memset(pixels, 255, (size_t)outW * (size_t)outH);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(pixels,
                                                 (size_t)outW,
                                                 (size_t)outH,
                                                 8,
                                                 (size_t)outW,
                                                 colorSpace,
                                                 (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(pixels);
        return result;
    }
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    CGContextSetGrayFillColor(context, 1.0, 1.0);
    CGContextFillRect(context, CGRectMake(0, 0, outW, outH));
    CGContextDrawImage(context, CGRectMake(margin, margin, drawW, drawH), source);
    CGContextRelease(context);
    result.pixels = pixels;
    result.width = outW;
    result.height = outH;
    return result;
}

/// 顺时针旋转 90 度。
/// @param source 源灰度图。
/// @return 返回新分配图像；失败时 pixels 为 NULL。
static QCGenGray QCGenRotate90Clockwise(const QCGenGray *source) {
    QCGenGray result = {NULL, 0, 0};
    if (!source || !source->pixels || source->width <= 0 || source->height <= 0) {
        return result;
    }
    int newW = source->height;
    int newH = source->width;
    uint8_t *pixels = (uint8_t *)malloc((size_t)newW * (size_t)newH);
    if (!pixels) {
        return result;
    }
    for (int y = 0; y < source->height; y++) {
        for (int x = 0; x < source->width; x++) {
            int nx = source->height - 1 - y;
            int ny = x;
            pixels[(size_t)ny * (size_t)newW + (size_t)nx] =
                source->pixels[(size_t)y * (size_t)source->width + (size_t)x];
        }
    }
    result.pixels = pixels;
    result.width = newW;
    result.height = newH;
    return result;
}

/// 生成 CoreImage 条码图像并转灰度缩放图。
/// @param filterName CI 生成器名称。
/// @param message 条码载荷文本。
/// @param targetMaxDimension 输出最大边长。
/// @param margin 白色静区像素。
/// @return 成功返回灰度图像；失败时 pixels 为 NULL。
static QCGenGray QCGenGenerateCoreImage(NSString *filterName, NSString *message,
                                        int targetMaxDimension, int margin) {
    QCGenGray result = {NULL, 0, 0};
    CIFilter *filter = [CIFilter filterWithName:filterName];
    if (!filter) {
        return result;
    }
    NSData *messageData = [message dataUsingEncoding:NSUTF8StringEncoding];
    [filter setValue:messageData forKey:@"inputMessage"];
    CIImage *output = filter.outputImage;
    if (!output) {
        return result;
    }
    CIContext *ciContext = [CIContext context];
    CGRect extent = output.extent;
    if (CGRectIsInfinite(extent) || CGRectIsEmpty(extent)) {
        return result;
    }
    CGImageRef source = [ciContext createCGImage:output fromRect:extent];
    if (!source) {
        return result;
    }
    result = QCGenRenderCGImage(source, targetMaxDimension, margin);
    CGImageRelease(source);
    return result;
}

#pragma mark - 最小 Data Matrix ECC 200 编码器（仅用于生成测试图）

static int gDMExp[512];
static int gDMLog[256];
static BOOL gDMReady = NO;

/// 初始化 GF(256) 指数/对数表，本原多项式 0x12D。
static void QCGenDMInitGF(void) {
    if (gDMReady) {
        return;
    }
    memset(gDMLog, 0, sizeof(gDMLog));
    int p = 1;
    for (int i = 0; i < 255; i++) {
        gDMExp[i] = p;
        gDMLog[p] = i;
        p <<= 1;
        if (p & 0x100) {
            p ^= 0x12D;
        }
    }
    for (int i = 255; i < 512; i++) {
        gDMExp[i] = gDMExp[i - 255];
    }
    gDMReady = YES;
}

/// GF(256) 乘法。
/// @param a 乘数。
/// @param b 被乘数。
/// @return 返回乘积。
static int QCGenDMMul(int a, int b) {
    if (a == 0 || b == 0) {
        return 0;
    }
    return gDMExp[gDMLog[a] + gDMLog[b]];
}

/// 计算 Data Matrix ECC200 校验字节。
/// @param data 数据码字。
/// @param dataLen 数据码字数量。
/// @param ecc 输出校验字节缓冲。
/// @param eccLen 校验字节数量（16x16 符号为 12）。
static void QCGenDMComputeECC(const uint8_t *data, int dataLen, uint8_t *ecc, int eccLen) {
    QCGenDMInitGF();
    // 生成多项式 g(x) = ∏(x + α^k), k=1..eccLen；系数排列与 ZXing 一致。
    int g[32];
    memset(g, 0, sizeof(g));
    g[0] = 1;
    int gLen = 1;
    for (int k = 1; k <= eccLen; k++) {
        int root = gDMExp[k];
        int next[32];
        memset(next, 0, sizeof(next));
        for (int i = 0; i < gLen; i++) {
            next[i] ^= g[i];
            next[i + 1] ^= QCGenDMMul(g[i], root);
        }
        memcpy(g, next, sizeof(g));
        gLen++;
    }
    memset(ecc, 0, (size_t)eccLen);
    for (int i = 0; i < dataLen; i++) {
        int factor = data[i] ^ ecc[0];
        for (int j = 0; j + 1 < eccLen; j++) {
            ecc[j] = ecc[j + 1];
        }
        ecc[eccLen - 1] = 0;
        if (factor != 0) {
            for (int j = 0; j < eccLen; j++) {
                ecc[j] ^= (uint8_t)QCGenDMMul(g[j + 1], factor);
            }
        }
    }
}

/// 16x16 Data Matrix 的 14x14 数据区放置状态。
typedef struct {
    int8_t bits[14][14]; ///< 放置结果，-1 表示尚未放置。
    uint8_t codewords[24]; ///< 12 个数据码字 + 12 个校验码字。
    int pos;              ///< 当前码字序号。
} QCGenDMPlacement;

/// 放置单个数据位，按 ISO/IEC 16022 Annex M.1 处理越界折返。
/// @param p 放置状态。
/// @param row 行坐标（0 在顶部）。
/// @param col 列坐标（0 在左侧）。
/// @param pos 码字序号。
/// @param bit 码字内位序号 1..8，1 为最高位。
static void QCGenDMModule(QCGenDMPlacement *p, int row, int col, int pos, int bit) {
    if (row < 0) {
        row += 14;
        col += 4 - ((14 + 4) % 8);
    }
    if (col < 0) {
        col += 14;
        row += 4 - ((14 + 4) % 8);
    }
    if (row < 0 || row >= 14 || col < 0 || col >= 14 || pos < 0 || pos >= 24) {
        return;
    }
    int value = (p->codewords[pos] & (1 << (8 - bit))) != 0;
    p->bits[row][col] = (int8_t)(value ? 1 : 0);
}

/// 放置一个 utah 形状码字。
/// @param p 放置状态。
/// @param row 行坐标。
/// @param col 列坐标。
/// @param pos 码字序号。
static void QCGenDMUtah(QCGenDMPlacement *p, int row, int col, int pos) {
    QCGenDMModule(p, row - 2, col - 2, pos, 1);
    QCGenDMModule(p, row - 2, col - 1, pos, 2);
    QCGenDMModule(p, row - 1, col - 2, pos, 3);
    QCGenDMModule(p, row - 1, col - 1, pos, 4);
    QCGenDMModule(p, row - 1, col, pos, 5);
    QCGenDMModule(p, row, col - 2, pos, 6);
    QCGenDMModule(p, row, col - 1, pos, 7);
    QCGenDMModule(p, row, col, pos, 8);
}

/// 16x16 符号数据区 14x14，仅需 DefaultPlacement 的 corner1 / corner2。
static void QCGenDMCorner1(QCGenDMPlacement *p, int pos) {
    QCGenDMModule(p, 13, 0, pos, 1);
    QCGenDMModule(p, 13, 1, pos, 2);
    QCGenDMModule(p, 13, 2, pos, 3);
    QCGenDMModule(p, 0, 12, pos, 4);
    QCGenDMModule(p, 0, 13, pos, 5);
    QCGenDMModule(p, 1, 13, pos, 6);
    QCGenDMModule(p, 2, 13, pos, 7);
    QCGenDMModule(p, 3, 13, pos, 8);
}

static void QCGenDMCorner2(QCGenDMPlacement *p, int pos) {
    QCGenDMModule(p, 11, 0, pos, 1);
    QCGenDMModule(p, 12, 0, pos, 2);
    QCGenDMModule(p, 13, 0, pos, 3);
    QCGenDMModule(p, 0, 10, pos, 4);
    QCGenDMModule(p, 0, 11, pos, 5);
    QCGenDMModule(p, 0, 12, pos, 6);
    QCGenDMModule(p, 0, 13, pos, 7);
    QCGenDMModule(p, 1, 13, pos, 8);
}

/// 编码 12 字节 ASCII 文本为 16x16 Data Matrix 模块矩阵（1 为黑，0 为白）。
/// @param text 输入文本，ASCII 且长度必须为 12。
/// @param matrix 输出 16x16 模块矩阵，按 [row][col] 索引。
/// @return 成功返回 YES。
static BOOL QCGenDMEncode16(const char *text, uint8_t matrix[16][16]) {
    if (!text || strlen(text) != 12) {
        return NO;
    }
    uint8_t codewords[24];
    for (int i = 0; i < 12; i++) {
        unsigned char ch = (unsigned char)text[i];
        if (ch > 127) {
            return NO;
        }
        codewords[i] = (uint8_t)(ch + 1); // ASCII 编码：字符值 + 1
    }
    QCGenDMComputeECC(codewords, 12, &codewords[12], 12);

    QCGenDMPlacement p;
    memset(p.bits, -1, sizeof(p.bits));
    memcpy(p.codewords, codewords, sizeof(codewords));
    p.pos = 0;

    int row = 4;
    int col = 0;
    do {
        if (row == 14 && col == 0) {
            QCGenDMCorner1(&p, p.pos++);
        }
        if (row == 12 && col == 0) {
            QCGenDMCorner2(&p, p.pos++);
        }
        do {
            if (row < 14 && col >= 0 && p.bits[row][col] < 0) {
                QCGenDMUtah(&p, row, col, p.pos++);
            }
            row -= 2;
            col += 2;
        } while (row >= 0 && col < 14);
        row++;
        col += 3;
        do {
            if (row >= 0 && col < 14 && p.bits[row][col] < 0) {
                QCGenDMUtah(&p, row, col, p.pos++);
            }
            row += 2;
            col -= 2;
        } while (row < 14 && col >= 0);
        row += 3;
        col++;
    } while (row < 14 || col < 14);

    if (p.bits[13][13] < 0) {
        p.bits[13][13] = 1;
        p.bits[12][12] = 1;
    }

    memset(matrix, 0, 16 * 16);
    for (int r = 0; r < 14; r++) {
        for (int c = 0; c < 14; c++) {
            matrix[r + 1][c + 1] = p.bits[r][c] == 1 ? 1 : 0;
        }
    }
    // 左侧与下侧实线 Finder；上侧与右侧交替时钟轨，右上角为浅色。
    for (int i = 0; i < 16; i++) {
        matrix[i][0] = 1;
        matrix[15][i] = 1;
        matrix[0][i] = (i % 2 == 0) ? 1 : 0;
        matrix[i][15] = (i % 2 == 1) ? 1 : 0;
    }
    matrix[15][15] = 1;
    matrix[0][0] = 1;
    return YES;
}

/// 将 16x16 模块矩阵渲染为带 4 模块白色静区的灰度图。
/// @param matrix 模块矩阵。
/// @param moduleSize 单模块像素边长。
/// @return 成功返回灰度图像；失败时 pixels 为 NULL。
static QCGenGray QCGenRenderDataMatrix(const uint8_t matrix[16][16], int moduleSize) {
    QCGenGray result = {NULL, 0, 0};
    const int quietModules = 4;
    int totalModules = 16 + quietModules * 2;
    int size = totalModules * moduleSize;
    uint8_t *pixels = (uint8_t *)malloc((size_t)size * (size_t)size);
    if (!pixels) {
        return result;
    }
    memset(pixels, 255, (size_t)size * (size_t)size);
    for (int r = 0; r < 16; r++) {
        for (int c = 0; c < 16; c++) {
            if (!matrix[r][c]) {
                continue;
            }
            int x0 = (quietModules + c) * moduleSize;
            int y0 = (quietModules + r) * moduleSize;
            for (int y = y0; y < y0 + moduleSize; y++) {
                memset(pixels + (size_t)y * (size_t)size + (size_t)x0, 0, (size_t)moduleSize);
            }
        }
    }
    result.pixels = pixels;
    result.width = size;
    result.height = size;
    return result;
}

/// 添加一条测试图片清单记录。
/// @param entries 清单数组。
/// @param file 文件名。
/// @param category 分类。
/// @param scenario 场景标识。
/// @param symbology 展示码制名称。
/// @param expectedType 预期 QC2D 码制名称。
/// @param expected 预期文本数组。
/// @param multi 是否多码。
/// @param expectNoDecode 是否为负样本。
/// @param notes 说明。
static void QCGenAddManifestEntry(NSMutableArray<NSDictionary *> *entries,
                                  NSString *file, NSString *category, NSString *scenario,
                                  NSString *symbology, NSString *expectedType,
                                  NSArray<NSString *> *expected, BOOL multi,
                                  BOOL expectNoDecode, NSString *notes) {
    [entries addObject:@{
        @"file": file,
        @"category": category,
        @"scenario": scenario,
        @"symbology": symbology,
        @"expected_type": expectedType,
        @"expected": expected,
        @"multi": @(multi),
        @"expect_no_decode": @(expectNoDecode),
        @"notes": notes,
    }];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *directory = argc > 1
            ? [NSString stringWithUTF8String:argv[1]]
            : @"/Users/mars/Desktop/CarolApp/General-Library/QcoreScanKit/TestImages/TwoD";
        NSFileManager *fm = [NSFileManager defaultManager];
        NSError *dirError = nil;
        if (![fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&dirError]) {
            fprintf(stderr, "无法创建输出目录: %s\n", dirError.localizedDescription.UTF8String ?: "unknown");
            return 1;
        }

        NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
        int failures = 0;

        NSString *pdf417Text = @"PDF417-TEST-2026";
        NSString *dataMatrixText = @"DM-TEST-2026";
        NSString *aztecText = @"AZTEC-TEST-2026";

        QCGenGray pdf417 = QCGenGenerateCoreImage(@"CIPDF417BarcodeGenerator", pdf417Text, 720, 48);
        QCGenGray dataMatrix = {NULL, 0, 0};
        uint8_t dmMatrix[16][16];
        if (QCGenDMEncode16(dataMatrixText.UTF8String, dmMatrix)) {
            dataMatrix = QCGenRenderDataMatrix(dmMatrix, 18);
        }
        QCGenGray aztec = QCGenGenerateCoreImage(@"CIAztecCodeGenerator", aztecText, 420, 48);

        struct {
            NSString *file;
            NSString *scenario;
            NSString *symbology;
            NSString *expectedType;
            NSString *expectedText;
            NSString *category;
            NSString *notes;
            QCGenGray image;
        } specs[] = {
            {@"01_pdf417_clean.png", @"pdf417_clean", @"PDF417", @"PDF417", pdf417Text,
             @"基础二维码", @"PDF417 正放清晰图，含白色静区。", pdf417},
            {@"02_datamatrix_clean.png", @"datamatrix_clean", @"Data Matrix", @"DataMatrix", dataMatrixText,
             @"基础二维码", @"Data Matrix ECC200（16x16）正放清晰图，含 4 模块白色静区。", dataMatrix},
            {@"03_aztec_clean.png", @"aztec_clean", @"Aztec", @"Aztec", aztecText,
             @"基础二维码", @"Aztec 正放清晰图，含白色静区。", aztec},
        };

        for (size_t i = 0; i < sizeof(specs) / sizeof(specs[0]); i++) {
            NSString *path = [directory stringByAppendingPathComponent:specs[i].file];
            BOOL ok = QCGenWriteGrayPNG(&specs[i].image, path);
            printf("%s %s\n", ok ? "WROTE" : "FAIL", specs[i].file.UTF8String);
            if (!ok) {
                failures++;
            }
            QCGenAddManifestEntry(entries, specs[i].file, specs[i].category, specs[i].scenario,
                                  specs[i].symbology, specs[i].expectedType,
                                  @[specs[i].expectedText], NO, NO, specs[i].notes);
        }

        // 旋转 90 度测试图，验证方向鲁棒性。
        struct {
            NSString *file;
            NSString *scenario;
            NSString *symbology;
            NSString *expectedType;
            NSString *expectedText;
            QCGenGray source;
        } rotatedSpecs[] = {
            {@"04_pdf417_rotated_90deg.png", @"pdf417_rotated_90deg", @"PDF417", @"PDF417", pdf417Text, pdf417},
            {@"05_datamatrix_rotated_90deg.png", @"datamatrix_rotated_90deg", @"Data Matrix", @"DataMatrix", dataMatrixText, dataMatrix},
            {@"06_aztec_rotated_90deg.png", @"aztec_rotated_90deg", @"Aztec", @"Aztec", aztecText, aztec},
        };
        for (size_t i = 0; i < sizeof(rotatedSpecs) / sizeof(rotatedSpecs[0]); i++) {
            QCGenGray rotated = QCGenRotate90Clockwise(&rotatedSpecs[i].source);
            NSString *path = [directory stringByAppendingPathComponent:rotatedSpecs[i].file];
            BOOL ok = QCGenWriteGrayPNG(&rotated, path);
            printf("%s %s\n", ok ? "WROTE" : "FAIL", rotatedSpecs[i].file.UTF8String);
            if (!ok) {
                failures++;
            }
            QCGenAddManifestEntry(entries, rotatedSpecs[i].file, @"旋转", rotatedSpecs[i].scenario,
                                  rotatedSpecs[i].symbology, rotatedSpecs[i].expectedType,
                                  @[rotatedSpecs[i].expectedText], NO, NO,
                                  @"正放清晰图顺时针旋转 90 度，验证方向鲁棒性。");
            QCGenFreeGray(&rotated);
        }

        // 纯白空白负样本。
        {
            int w = 320;
            int h = 320;
            uint8_t *blank = (uint8_t *)malloc((size_t)w * (size_t)h);
            if (blank) {
                memset(blank, 255, (size_t)w * (size_t)h);
                QCGenGray blankImage = {blank, w, h};
                NSString *path = [directory stringByAppendingPathComponent:@"07_negative_blank.png"];
                BOOL ok = QCGenWriteGrayPNG(&blankImage, path);
                printf("%s 07_negative_blank.png\n", ok ? "WROTE" : "FAIL");
                if (!ok) {
                    failures++;
                }
                QCGenFreeGray(&blankImage);
            } else {
                failures++;
            }
            QCGenAddManifestEntry(entries, @"07_negative_blank.png", @"负样本", @"negative_blank",
                                  @"无", @"", @[], NO, YES, @"纯白空白图，应返回未找到。");
        }

        QCGenFreeGray(&pdf417);
        QCGenFreeGray(&dataMatrix);
        QCGenFreeGray(&aztec);

        NSError *jsonError = nil;
        NSData *jsonData = [NSJSONSerialization dataWithJSONObject:entries
                                                           options:(NSJSONWritingPrettyPrinted |
                                                                    NSJSONWritingSortedKeys)
                                                             error:&jsonError];
        if (!jsonData) {
            fprintf(stderr, "manifest 生成失败: %s\n", jsonError.localizedDescription.UTF8String ?: "unknown");
            return 1;
        }
        NSMutableData *manifest = [jsonData mutableCopy];
        [manifest appendData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
        NSString *manifestPath = [directory stringByAppendingPathComponent:@"manifest.json"];
        if (![manifest writeToFile:manifestPath atomically:YES]) {
            fprintf(stderr, "manifest 写入失败: %s\n", manifestPath.UTF8String);
            return 1;
        }
        printf("TwoD 测试图生成完成：%lu 条目，%d 失败\n",
               (unsigned long)entries.count, failures);
        return failures > 0 ? 1 : 0;
    }
}
