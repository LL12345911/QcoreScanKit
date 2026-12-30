//
//  QCWatermark.m
//  QcoreScanKit
//
//  隐藏式图片数字水印（8×8 DCT 中频系数差分）实现，独立于条码引擎。
//

#import "QCWatermark.h"
#import "QCWatermarkInternal.h"
#import "QCBlindWatermark.h"
#import "QCBlindWatermarkInternal.h"
#import "QCBlindWatermarkRecovery.h"
#import "QCCarrierRender.h"
#import "QCWatermarkReedSolomon.h"
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

// 锁定浮点收缩策略：禁止编译器把 a+b*c 合并为 FMA（会改变末位舍入，破坏与 Python 端逐字节一致）。
// 与黄金样本 SHA-256 门禁配套；任何情况下不得改为 fast/on。
#pragma clang fp contract(off)

NSErrorDomain const QCWatermarkErrorDomain = @"com.qcore.watermark.error";

enum {
    QCWatermarkBlockSize = 8,
    // 旧版兼容帧（version = 1）：256 bit，payload 最多 26 字节。
    QCWatermarkLegacyFrameBits = 256,
    QCWatermarkLegacyFrameBytes = 32,
    QCWatermarkLegacyPayloadBytes = 26,
    QCWatermarkLegacyCRCIndex = 30,
    // 扩容帧（version = 2）：512 bit，payload 最多 58 字节。
    QCWatermarkFrameBits = 512,
    QCWatermarkFrameBytes = 64,
    QCWatermarkPayloadBytes = 58,
    QCWatermarkCRCIndex = 62,
    QCWatermarkHeaderBytes = 4,
    // 扩展自由水印帧（version = 4/5，带 Reed-Solomon 纠错）：magic 2 + version 1 + payload 长度 2 + payload + CRC16 2。
    // version = 4 使用 32 字节校验 + 顺序比特布局（兼容历史图片）；
    // version = 5 使用自适应 64/96/128 字节校验（可纠 32/48/64 字节错误）+ 比特交织布局。
    QCWatermarkExtendedVersion = 4,
    QCWatermarkExtendedInterleavedVersion = 5,
    QCWatermarkExtendedLegacyVersion = 3,
    // 高鲁棒核心重复帧（version = 6）：固定 127 字节数据 + 128 字节 RS 校验 = 2040 bit 码字，
    // 以 bitCount = 2040 嵌入，由盲水印嵌入函数按全图分块循环重复投票（小图约 24 次、600×600 约 2 次），
    // 用于小图优先载荷抵抗几何变形与重编码。
    QCWatermarkCoreVersion = 6,
    QCWatermarkCoreDataBytes = 127,
    QCWatermarkCoreParityBytes = 128,
    QCWatermarkCoreEncodedBytes = 255,
    QCWatermarkCoreEncodedBits = 2040,
    QCWatermarkCoreHeaderBytes = 7,
    QCWatermarkCoreMaxPayloadBytes = 120,
    QCWatermarkExtendedHeaderBytes = 7,
    QCWatermarkExtendedMaxPayloadBytesLimit = 65535,
    QCWatermarkCoreMinBlocks = 2041,
    QCWatermarkExtendedParityBytes = 32,
    QCWatermarkExtendedMaxBlockDataBytes = 255 - QCWatermarkExtendedParityBytes,
    // 与盲水印攻击模拟、裁剪恢复模块保持一致：允许单边最大 16384、总像素不超过 2 亿（覆盖 4800 万像素照片）。
    QCWatermarkBlindImageMaxSide = 16384,
    QCWatermarkBlindImageMaxPixels = 200000000,
};

static const uint8_t QCWatermarkMagic0 = 0x51;
static const uint8_t QCWatermarkMagic1 = 0x57;
static const uint8_t QCWatermarkVersionLegacy = 1;
static const uint8_t QCWatermarkVersion = 2;
/// 扩展自由水印抗重编码强度（声明见 QCWatermarkInternal.h，默认值与 Python 端对齐）。
const double QCWatermarkExtendedBlindStrengthInternal = 28.0;
/// 旧版扩展水印固定强度（声明见 QCWatermarkInternal.h，兼容历史已上传图片提取）。
const double QCWatermarkExtendedLegacyBlindStrengthInternal = 56.0;
/// 标准 DCT 像素级嵌入分片并行开关（声明见 QCWatermarkInternal.h，默认开启，可置 NO 串行回退）。
BOOL QCWatermarkEmbedParallelEnabledInternal = YES;

/// 标准 DCT 提取回退搜索的总分块处理预算（声明见 QCWatermarkInternal.h）。
const long long QCWatermarkDCTBlockBudgetInternal = 350000;
/// 标准 DCT 等比缩放回退候选档位（声明见 QCWatermarkInternal.h，与 Python 端逐项对齐）。
const double QCWatermarkDCTFallbackScalesInternal[] = {
    0.5, 0.625, 0.6666666666666666, 0.75, 0.8, 0.875,
    1.25, 1.3333333333333333, 1.5, 1.6666666666666667, 2.0
};
const NSUInteger QCWatermarkDCTFallbackScaleCountInternal =
    sizeof(QCWatermarkDCTFallbackScalesInternal) / sizeof(QCWatermarkDCTFallbackScalesInternal[0]);

/// 8×8 正交 DCT 基矩阵，初始化后只读。
static double gQCWatermarkBasis[8][8];

#pragma mark - 基础工具

/// 构造水印模块错误。
/// @param code 错误码。
/// @param message 错误描述。
/// @return 返回 NSError 对象。
static NSError *QCWatermarkMakeError(QCWatermarkErrorCode code, NSString *message) {
    return [NSError errorWithDomain:QCWatermarkErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

/// 初始化 DCT 基矩阵与余弦缓存。
static void QCWatermarkInitBasis(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        const double pi = 3.14159265358979323846;
        for (int k = 0; k < 8; k++) {
            double alpha = k == 0 ? sqrt(1.0 / 8.0) : 0.5;
            for (int n = 0; n < 8; n++) {
                gQCWatermarkBasis[k][n] = alpha * cos((2.0 * n + 1.0) * k * pi / 16.0);
            }
        }
    });
}

/// 计算 CRC-16/CCITT（poly 0x1021，init 0xFFFF）。
/// @param bytes 输入字节。
/// @param length 字节数量。
/// @return 返回 16 位校验值。
static uint16_t QCWatermarkCRC16(const uint8_t *bytes, int length) {
    uint16_t crc = 0xFFFF;
    for (int i = 0; i < length; i++) {
        crc ^= (uint16_t)bytes[i] << 8;
        for (int bit = 0; bit < 8; bit++) {
            if (crc & 0x8000) {
                crc = (uint16_t)((crc << 1) ^ 0x1021);
            } else {
                crc = (uint16_t)(crc << 1);
            }
        }
    }
    return crc;
}

/// 将帧字节拆成比特数组（大端位序）。
/// @param frame 帧字节。
/// @param frameBytes 帧字节数（32 或 64）。
/// @param bits 输出比特数组，长度需不少于 frameBytes * 8。
static void QCWatermarkFrameToBits(const uint8_t *frame, int frameBytes, uint8_t *bits) {
    for (int i = 0; i < frameBytes; i++) {
        for (int b = 0; b < 8; b++) {
            bits[i * 8 + b] = (uint8_t)((frame[i] >> (7 - b)) & 1);
        }
    }
}

/// 校验强度选项。
/// @param opts 输入选项；可为 NULL。
/// @param outStrength 输出强度。
/// @param error 错误输出。
/// @return 合法返回 YES。
static BOOL QCWatermarkResolveOptions(const QCWatermarkOptions *opts,
                                      double *outStrength,
                                      NSError **error) {
    QCWatermarkOptions resolved = opts ? *opts : QCWatermarkOptionsDefault();
    if (resolved.strength < 8.0 || resolved.strength > 64.0 || !isfinite(resolved.strength)) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidArgument,
                                          @"水印生成失败：strength 需在 8..64。");
        }
        return NO;
    }
    *outStrength = resolved.strength;
    return YES;
}

/// 校验算法选项。
/// @param opts 输入选项；可为 NULL。
/// @param outAlgorithm 输出算法。
/// @param error 错误输出。
/// @return 合法返回 YES。
static BOOL QCWatermarkResolveAlgorithm(const QCWatermarkOptions *opts,
                                        QCWatermarkAlgorithm *outAlgorithm,
                                        NSError **error) {
    QCWatermarkOptions resolved = opts ? *opts : QCWatermarkOptionsDefault();
    if (resolved.algorithm != QCWatermarkAlgorithmDCTDifferential &&
        resolved.algorithm != QCWatermarkAlgorithmBlindDWT) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidArgument,
                                          @"水印生成失败：algorithm 仅支持标准 DCT（0）或抗攻击盲水印（1）。");
        }
        return NO;
    }
    *outAlgorithm = resolved.algorithm;
    return YES;
}

/// 将 QCWatermark 强度映射为盲水印奇异值量化步长选项。
/// @param strength 标准强度（8..64）。
/// @return 返回默认密码、关闭 fastMode 并开启可见性优化的盲水印选项。
static QCBlindWatermarkOptions QCWatermarkMakeBlindOptions(double strength) {
    QCBlindWatermarkOptions options = QCBlindWatermarkOptionsDefault();
    options.d1 = strength * 1.5;
    options.d2 = strength * (5.0 / 6.0);
    // 上传水印链路启用可见性优化：保持提取规则不变，仅减少平滑区不必要的量化扰动。
    options.visibilityOptimized = YES;
    return options;
}

/// 扩展自由水印（长载荷）专用选项：仅使用亮度通道 Y 嵌入/提取，避免 U/V 色度被量化后出现肉眼可见的彩色块状痕迹。
/// 仍保持原有扩展强度以保留抗重编码能力；旧版三通道扩展水印图片可从 Y 通道兼容提取。
/// @param strength 标准强度（8..64）。
/// @return 返回仅亮度通道且关闭可见性优化的盲水印选项。
static QCBlindWatermarkOptions QCWatermarkMakeExtendedBlindOptions(double strength) {
    QCBlindWatermarkOptions options = QCWatermarkMakeBlindOptions(strength);
    options.lumaOnly = YES;
    options.adaptiveStrength = NO;
    // 扩展自由水印依赖较强信号做裁剪/透视模板恢复，保持居中量化避免削弱恢复得分。
    options.visibilityOptimized = NO;
    return options;
}

/// 校验水印文本并生成水印帧。
/// payload 不超过 26 个 UTF-8 字节时沿用旧版 256-bit 帧（version = 1），
/// 27..58 字节时使用扩容 512-bit 帧（version = 2）；解码端两种帧均兼容。
/// @param payload 水印文本。
/// @param outFrame 输出帧缓冲区（至少 QCWatermarkFrameBytes 字节）。
/// @param outFrameBits 输出本帧使用的比特数（256 或 512）；可为 NULL。
/// @param error 错误输出。
/// @return 成功返回 YES。
static BOOL QCWatermarkBuildFrame(NSString *payload,
                                  uint8_t outFrame[QCWatermarkFrameBytes],
                                  int *outFrameBits,
                                  NSError **error) {
    if (![payload isKindOfClass:[NSString class]] || payload.length == 0) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload,
                                          @"水印生成失败：payload 不能为空。");
        }
        return NO;
    }
    NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    if (!data) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload,
                                          @"水印生成失败：payload 无法按 UTF-8 编码。");
        }
        return NO;
    }
    if (data.length == 0) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload,
                                          @"水印生成失败：payload 不能为空。");
        }
        return NO;
    }
    if (data.length > QCWatermarkPayloadBytes) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload,
                                          [NSString stringWithFormat:@"水印生成失败：当前文本 UTF-8 长度为 %lu 字节，超过上限 %d 字节（中文约 19 字），请缩短文本。",
                                           (unsigned long)data.length, QCWatermarkPayloadBytes]);
        }
        return NO;
    }
    BOOL legacy = data.length <= QCWatermarkLegacyPayloadBytes;
    int frameBytes = legacy ? QCWatermarkLegacyFrameBytes : QCWatermarkFrameBytes;
    int frameBits = legacy ? QCWatermarkLegacyFrameBits : QCWatermarkFrameBits;
    int crcIndex = frameBytes - 2;
    memset(outFrame, 0, QCWatermarkFrameBytes);
    outFrame[0] = QCWatermarkMagic0;
    outFrame[1] = QCWatermarkMagic1;
    outFrame[2] = legacy ? QCWatermarkVersionLegacy : QCWatermarkVersion;
    outFrame[3] = (uint8_t)data.length;
    memcpy(outFrame + QCWatermarkHeaderBytes, data.bytes, data.length);
    uint16_t crc = QCWatermarkCRC16(outFrame, crcIndex);
    outFrame[crcIndex] = (uint8_t)(crc >> 8);
    outFrame[crcIndex + 1] = (uint8_t)(crc & 0xff);
    if (outFrameBits) {
        *outFrameBits = frameBits;
    }
    return YES;
}

/// 解析水印帧并校验 magic、version、长度与 CRC。
/// @param frame 候选帧字节。
/// @param frameBytes 帧字节数（32 对应 version 1，64 对应 version 2）。
/// @return 校验通过返回文本；失败返回 nil。
static NSString *QCWatermarkParseFrame(const uint8_t *frame, int frameBytes) {
    uint8_t expectedVersion = 0;
    int maxPayload = 0;
    int crcIndex = 0;
    if (frameBytes == QCWatermarkLegacyFrameBytes) {
        expectedVersion = QCWatermarkVersionLegacy;
        maxPayload = QCWatermarkLegacyPayloadBytes;
        crcIndex = QCWatermarkLegacyCRCIndex;
    } else if (frameBytes == QCWatermarkFrameBytes) {
        expectedVersion = QCWatermarkVersion;
        maxPayload = QCWatermarkPayloadBytes;
        crcIndex = QCWatermarkCRCIndex;
    } else {
        return nil;
    }
    if (!frame || frame[0] != QCWatermarkMagic0 || frame[1] != QCWatermarkMagic1 ||
        frame[2] != expectedVersion) {
        return nil;
    }
    int length = frame[3];
    if (length <= 0 || length > maxPayload) {
        return nil;
    }
    uint16_t expected = (uint16_t)(((uint16_t)frame[crcIndex] << 8) |
                                   (uint16_t)frame[crcIndex + 1]);
    uint16_t actual = QCWatermarkCRC16(frame, crcIndex);
    if (expected != actual) {
        return nil;
    }
    NSString *text = [[NSString alloc] initWithBytes:frame + QCWatermarkHeaderBytes
                                              length:(NSUInteger)length
                                            encoding:NSUTF8StringEncoding];
    return text.length > 0 ? text : nil;
}

#pragma mark - 图像像素读写

/// 将 CGImage 读取为不透明 RGBA8 缓冲区；透明区域铺白底。
/// @param image 输入图像。
/// @param width 输出宽度。
/// @param height 输出高度。
/// @param error 错误输出。
/// @return 新分配的像素缓冲区，调用方 free；失败返回 NULL。
static uint8_t *QCWatermarkCopyRGBAPixels(CGImageRef image,
                                          size_t width,
                                          size_t height,
                                          NSError **error) {
    uint8_t *pixels = (uint8_t *)calloc(height, width * 4);
    if (!pixels) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorImageRead, @"水印处理失败：内存分配失败。");
        }
        return NULL;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels,
                                                 width,
                                                 height,
                                                 8,
                                                 width * 4,
                                                 colorSpace,
                                                 ((CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(pixels);
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorImageRead, @"水印处理失败：无法创建 RGB 位图上下文。");
        }
        return NULL;
    }
    CGContextSetRGBFillColor(context, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(context, CGRectMake(0.0, 0.0, (CGFloat)width, (CGFloat)height));
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    CGContextDrawImage(context, CGRectMake(0.0, 0.0, (CGFloat)width, (CGFloat)height), image);
    CGContextRelease(context);
    return pixels;
}

/// 条带读取时一次处理的像素行数（与标准 DCT 单个 8×8 分块的行高一致）。
static const size_t QCWatermarkBandHeight = 8;

/// 标准 DCT 提取用的 CGImage 像素条带读取器：一次只保留 8 行 RGBA8 像素，避免超大图一次性分配整图缓冲区。
typedef struct {
    CGImageRef image;
    size_t width;
    size_t height;
    size_t bytesPerRow;
    uint8_t *pixels;
    CGContextRef context;
    CGColorSpaceRef colorSpace;
} QCWatermarkBandReader;

/// 初始化逐条带 RGBA8 像素读取器；透明区域按白底合成。
/// @param reader 接收初始化结果的读取器，不能为 NULL。
/// @param image 输入图像，不能为 NULL。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 成功返回 YES；尺寸非法或内存分配失败返回 NO。
static BOOL QCWatermarkBandReaderInit(QCWatermarkBandReader *reader,
                                      CGImageRef image,
                                      NSError **error) {
    memset(reader, 0, sizeof(*reader));
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (width == 0 || height == 0 || width > SIZE_MAX / 4u || height > SIZE_MAX / (width * 4u)) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidArgument, @"水印处理失败：图像尺寸非法。");
        }
        return NO;
    }
    reader->image = image;
    reader->width = width;
    reader->height = height;
    reader->bytesPerRow = width * 4u;
    reader->pixels = (uint8_t *)calloc(QCWatermarkBandHeight, reader->bytesPerRow);
    if (!reader->pixels) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorImageRead, @"水印处理失败：内存分配失败。");
        }
        return NO;
    }
    reader->colorSpace = CGColorSpaceCreateDeviceRGB();
    if (!reader->colorSpace) {
        free(reader->pixels);
        reader->pixels = NULL;
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorImageRead, @"水印处理失败：无法创建 RGB 颜色空间。");
        }
        return NO;
    }
    reader->context = CGBitmapContextCreate(reader->pixels,
                                            width,
                                            QCWatermarkBandHeight,
                                            8,
                                            reader->bytesPerRow,
                                            reader->colorSpace,
                                            ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                             kCGBitmapByteOrder32Big));
    if (!reader->context) {
        free(reader->pixels);
        reader->pixels = NULL;
        CGColorSpaceRelease(reader->colorSpace);
        reader->colorSpace = NULL;
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorImageRead, @"水印处理失败：无法创建 RGB 位图上下文。");
        }
        return NO;
    }
    CGContextSetInterpolationQuality(reader->context, kCGInterpolationNone);
    return YES;
}

/// 释放条带读取器持有的位图上下文与行缓冲。
/// @param reader 已初始化的读取器，可为 NULL。
static void QCWatermarkBandReaderRelease(QCWatermarkBandReader *reader) {
    if (!reader) {
        return;
    }
    if (reader->context) {
        CGContextRelease(reader->context);
        reader->context = NULL;
    }
    if (reader->pixels) {
        free(reader->pixels);
        reader->pixels = NULL;
    }
    if (reader->colorSpace) {
        CGColorSpaceRelease(reader->colorSpace);
        reader->colorSpace = NULL;
    }
}

/// 读取从 y0 行开始的 8 行 RGBA8 像素；调用方需保证 y0 + 8 <= height。
/// @param reader 已初始化的读取器，不能为 NULL。
/// @param y0 起始行号（从 0 开始，按图片存储顺序从上到下）。
/// @return 返回读取器内部行缓冲首地址；y0 越界时返回 NULL。
static const uint8_t *QCWatermarkBandReaderLoadBand(QCWatermarkBandReader *reader,
                                                    size_t y0) {
    if (!reader || y0 >= reader->height) {
        return NULL;
    }
    CGContextRef context = reader->context;
    CGContextSetRGBFillColor(context, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(context, CGRectMake(0.0, 0.0, (CGFloat)reader->width, (CGFloat)QCWatermarkBandHeight));
    // 位图内存第 0 行对应图片顶部第 y0 行：把整张图片向上平移，使 y0 行落到条带缓冲的首行。
    CGFloat drawY = (CGFloat)y0 + (CGFloat)QCWatermarkBandHeight - (CGFloat)reader->height;
    CGContextDrawImage(context,
                       CGRectMake(0.0, drawY, (CGFloat)reader->width, (CGFloat)reader->height),
                       reader->image);
    return reader->pixels;
}

/// 由 RGBA8 缓冲区创建 CGImage。
/// @param pixels RGBA 像素。
/// @param width 宽度。
/// @param height 高度。
/// @param error 错误输出。
/// @return 新图像；失败返回 NULL。
static CGImageRef QCWatermarkCreateImageFromPixels(uint8_t *pixels,
                                                   size_t width,
                                                   size_t height,
                                                   NSError **error) {
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels,
                                                 width,
                                                 height,
                                                 8,
                                                 width * 4,
                                                 colorSpace,
                                                 ((CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorImageRead, @"水印处理失败：无法创建输出位图上下文。");
        }
        return NULL;
    }
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    if (!image && error) {
        *error = QCWatermarkMakeError(QCWatermarkErrorImageRead, @"水印处理失败：无法创建输出 CGImage。");
    }
    return image;
}

/// 校验图像尺寸可容纳指定数量的 8×8 分块。
/// @param width 宽度。
/// @param height 高度。
/// @param requiredBits 当前水印帧所需分块数（256 或 512）。
/// @param error 错误输出。
/// @return 可用返回 YES。
static BOOL QCWatermarkValidateSize(size_t width, size_t height, int requiredBits, NSError **error) {
    if (width == 0 || height == 0) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidArgument, @"水印处理失败：图像尺寸不能为 0。");
        }
        return NO;
    }
    size_t cols = width / QCWatermarkBlockSize;
    size_t rows = height / QCWatermarkBlockSize;
    if (cols * rows < (size_t)requiredBits) {
        if (error) {
            if (requiredBits > QCWatermarkLegacyFrameBits) {
                *error = QCWatermarkMakeError(QCWatermarkErrorImageTooSmall,
                                              @"水印处理失败：扩容水印（27..58 字节）至少需要 192×192 像素（512 个 8×8 分块）。");
            } else {
                *error = QCWatermarkMakeError(QCWatermarkErrorImageTooSmall,
                                              @"水印处理失败：图片至少需要 128×128 像素（256 个 8×8 分块）。");
            }
        }
        return NO;
    }
    return YES;
}

#pragma mark - DCT 变换

/// 8×8 二维正向 DCT。
/// @param block 输入像素块（0..255）。
/// @param coef 输出系数。
static void QCWatermarkDCT(const double block[8][8], double coef[8][8]) {
    QCWatermarkInitBasis();
    double temp[8][8];
    for (int y = 0; y < 8; y++) {
        for (int u = 0; u < 8; u++) {
            double sum = 0.0;
            for (int x = 0; x < 8; x++) {
                sum += block[y][x] * gQCWatermarkBasis[u][x];
            }
            temp[y][u] = sum;
        }
    }
    for (int v = 0; v < 8; v++) {
        for (int u = 0; u < 8; u++) {
            double sum = 0.0;
            for (int y = 0; y < 8; y++) {
                sum += temp[y][u] * gQCWatermarkBasis[v][y];
            }
            coef[v][u] = sum;
        }
    }
}

/// 8×8 二维逆向 DCT。
/// @param coef 输入系数。
/// @param out 输出像素增量。
static void QCWatermarkIDCT(const double coef[8][8], double out[8][8]) {
    QCWatermarkInitBasis();
    double temp[8][8];
    for (int y = 0; y < 8; y++) {
        for (int u = 0; u < 8; u++) {
            double sum = 0.0;
            for (int v = 0; v < 8; v++) {
                sum += coef[v][u] * gQCWatermarkBasis[v][y];
            }
            temp[y][u] = sum;
        }
    }
    for (int y = 0; y < 8; y++) {
        for (int x = 0; x < 8; x++) {
            double sum = 0.0;
            for (int u = 0; u < 8; u++) {
                sum += temp[y][u] * gQCWatermarkBasis[u][x];
            }
            out[y][x] = sum;
        }
    }
}

/// 计算像素亮度。
/// @param r 红通道。
/// @param g 绿通道。
/// @param b 蓝通道。
/// @return 返回 0..255 亮度值。
static inline double QCWatermarkLuminance(uint8_t r, uint8_t g, uint8_t b) {
    return 0.299 * (double)r + 0.587 * (double)g + 0.114 * (double)b;
}

/// 约束浮点值到 0..255。
/// @param value 输入值。
/// @return 返回截断并取整后的像素值。
static inline uint8_t QCWatermarkClampPixel(double value) {
    if (value <= 0.0) {
        return 0;
    }
    if (value >= 255.0) {
        return 255;
    }
    return (uint8_t)lrint(value);
}

#pragma mark - 结果对象

@interface QCWatermarkResult ()

@property (nonatomic, readwrite, copy) NSString *text;
@property (nonatomic, readwrite) BOOL valid;
@property (nonatomic, readwrite) double confidence;
@property (nonatomic, readwrite) NSUInteger blockCount;
@property (nonatomic, readwrite) QCWatermarkAlgorithm algorithm;
@property (nonatomic, readwrite) NSUInteger frameBits;
@property (nonatomic, readwrite) BOOL extended;

@end

@implementation QCWatermarkResult

- (instancetype)initWithText:(NSString *)text
                   confidence:(double)confidence
                   blockCount:(NSUInteger)blockCount
                   algorithm:(QCWatermarkAlgorithm)algorithm
                   frameBits:(NSUInteger)frameBits
                    extended:(BOOL)extended {
    self = [super init];
    if (self) {
        _text = [text copy] ?: @"";
        _valid = YES;
        _confidence = confidence;
        _blockCount = blockCount;
        _algorithm = algorithm;
        _frameBits = frameBits;
        _extended = extended;
    }
    return self;
}

- (NSDictionary<NSString *, id> *)jsonDictionary {
    return @{
        @"text": self.text,
        @"valid": @(self.valid),
        @"confidence": @(self.confidence),
        @"block_count": @(self.blockCount),
        @"algorithm": @(self.algorithm),
        @"frame_bits": @(self.frameBits),
        @"extended": @(self.extended),
    };
}

@end

/// 校验抗攻击盲水印图像尺寸是否在支持范围内。
/// @param width 图像宽度（像素）。
/// @param height 图像高度（像素）。
/// @return 宽高均大于 0、单边不超过 16384 且总像素不超过 200,000,000 时返回 YES。
static BOOL QCWatermarkBlindImageSizeSupported(size_t width, size_t height) {
    return width > 0 && height > 0 &&
           width <= (size_t)QCWatermarkBlindImageMaxSide &&
           height <= (size_t)QCWatermarkBlindImageMaxSide &&
           width * height <= (size_t)QCWatermarkBlindImageMaxPixels;
}

/// 计算抗攻击盲水印单通道 4×4 DWT 分块数（与 QCBlindWatermark 内部实现一致，宽高各自补齐偶数后除以 8 取整再相乘）。
/// @param width 图像宽度（像素）。
/// @param height 图像高度（像素）。
/// @return 返回单通道分块数；尺寸非法返回 0。
static NSUInteger QCWatermarkBlindBlockCount(int width, int height) {
    if (width <= 0 || height <= 0) {
        return 0;
    }
    long long paddedWidth = (long long)width + ((long long)width & 1LL);
    long long paddedHeight = (long long)height + ((long long)height & 1LL);
    long long blocks = (paddedWidth / 8LL) * (paddedHeight / 8LL);
    return blocks > 0 ? (NSUInteger)blocks : 0;
}

/// 计算扩展自由水印可嵌入比特数（严格对齐原版 wm_size < block_num，取 block_num - 1）。
/// @param width 图像宽度（像素）。
/// @param height 图像高度（像素）。
/// @return 返回可嵌入比特数；容量不足 2 个分块返回 0。
static NSUInteger QCWatermarkExtendedCapacityBits(int width, int height) {
    NSUInteger blocks = QCWatermarkBlindBlockCount(width, height);
    if (blocks < 2) {
        return 0;
    }
    return blocks - 1;
}

/// 计算扩展自由水印在给定容量与 RS 校验字节数下的分块数。
/// 每个 RS 码字最多 255 字节（数据 + 校验），载体总字节数决定分块数 ceil(capacityBytes / 255)，
/// 解码端无需预先知道载荷长度即可按容量与校验字节数推导相同布局。
/// @param capacityBytes 可嵌入完整字节数（capacityBits / 8）。
/// @param parityBytes 每块 RS 校验字节数（32/64/96/128）。
/// @return 返回分块数；容量不足以容纳校验字节时返回 0。
static NSUInteger QCWatermarkExtendedEncodedBlockCountForParity(NSUInteger capacityBytes, NSUInteger parityBytes) {
    if (capacityBytes <= parityBytes) {
        return 0;
    }
    NSUInteger blocks = (capacityBytes + 254u) / 255u;
    if (blocks == 0) {
        return 0;
    }
    NSUInteger parityTotal = blocks * parityBytes;
    if (capacityBytes <= parityTotal) {
        return 0;
    }
    return blocks;
}

/// 计算扩展自由水印在旧版 RS(255,223) 布局下的分块数（用于容量上限与历史 version = 4 帧兼容）。
/// @param capacityBytes 可嵌入完整字节数（capacityBits / 8）。
/// @return 返回分块数；容量不足一个校验块时返回 0。
static NSUInteger QCWatermarkExtendedEncodedBlockCount(NSUInteger capacityBytes) {
    return QCWatermarkExtendedEncodedBlockCountForParity(capacityBytes,
                                                         (NSUInteger)QCWatermarkExtendedParityBytes);
}

/// 计算两个非负整数的最大公约数（用于生成比特交织步长）。
/// @param a 第一个整数。
/// @param b 第二个整数。
/// @return 返回最大公约数。
static NSUInteger QCWatermarkExtendedGCD(NSUInteger a, NSUInteger b) {
    while (b != 0) {
        NSUInteger t = a % b;
        a = b;
        b = t;
    }
    return a;
}

/// RS 校验字节最大值与最小值；编码端会在 32..128 范围内选择可容纳载荷的最大偶数校验字节数，
/// 解码端按从大到小依次尝试，以利用容量边界上的全部纠错冗余。
static const NSUInteger QCWatermarkExtendedParityMax = 128u;
static const NSUInteger QCWatermarkExtendedParityMin = 32u;

/// 为扩展帧比特流生成与长度互素的确定性交织步长，保证相邻编码比特分散到整张图像的不同空间位置。
/// @param encodedBits 参与交织的比特总数（fullBytes × 8）。
/// @return 返回 1..encodedBits-1 之间的奇数步长，且与 encodedBits 互素。
static NSUInteger QCWatermarkExtendedInterleaveStride(NSUInteger encodedBits) {
    if (encodedBits <= 1) {
        return 1;
    }
    NSUInteger stride = 6151u % encodedBits;
    if ((stride & 1u) == 0) {
        stride += 1;
    }
    if (stride >= encodedBits) {
        stride = 1;
    }
    NSUInteger attempts = 0;
    while (QCWatermarkExtendedGCD(stride, encodedBits) != 1 && attempts < encodedBits) {
        stride += 2;
        if (stride >= encodedBits) {
            stride = 1;
        }
        attempts++;
    }
    return stride;
}

/// 根据实际载荷长度与容量选择当前可用的最强 RS 校验字节数。
/// 在 32..128 范围内按偶数从高到低选择第一个能容纳载荷的校验字节数；
/// 选择 32 字节校验时保持 version = 4 顺序帧以兼容旧版格式，选择 34..128 字节校验时启用 version = 5 交织帧。
/// 解码端会按同样范围从高到低尝试，因此在容量边界（例如仅比强校验少数字节）时也能获得接近最大的纠错能力。
/// @param fullBytes 可用完整字节数（capacityBits / 8）。
/// @param payloadLength 载荷 UTF-8 字节数。
/// @param outParity 输出选中的校验字节数，可为 NULL。
/// @param outBlocks 输出 RS 分块数，可为 NULL。
/// @param outDataBytes 输出总数据区字节数，可为 NULL。
/// @return 至少一种布局可容纳载荷返回 YES；否则返回 NO。
static BOOL QCWatermarkSelectExtendedParity(NSUInteger fullBytes,
                                            NSUInteger payloadLength,
                                            NSUInteger *outParity,
                                            NSUInteger *outBlocks,
                                            NSUInteger *outDataBytes) {
    NSUInteger requiredFrameBytes = (NSUInteger)QCWatermarkExtendedHeaderBytes + payloadLength;
    NSUInteger parity = QCWatermarkExtendedParityMax;
    while (parity >= QCWatermarkExtendedParityMin) {
        NSUInteger blocks = QCWatermarkExtendedEncodedBlockCountForParity(fullBytes, parity);
        if (blocks > 0) {
            NSUInteger parityTotal = blocks * parity;
            if (fullBytes > parityTotal) {
                NSUInteger dataBytes = fullBytes - parityTotal;
                if (dataBytes >= requiredFrameBytes && dataBytes > (NSUInteger)QCWatermarkExtendedHeaderBytes) {
                    if (outParity) { *outParity = parity; }
                    if (outBlocks) { *outBlocks = blocks; }
                    if (outDataBytes) { *outDataBytes = dataBytes; }
                    return YES;
                }
            }
        }
        parity -= 2u;
    }
    return NO;
}

/// 将业务元数据序列化为按 key 排序的紧凑 JSON。
/// @param dictionary 待序列化的字典。
/// @return 成功返回 UTF-8 JSON 数据；不合法返回 nil。
static NSData *QCWatermarkCompactJSONData(NSDictionary *dictionary) {
    if (![dictionary isKindOfClass:[NSDictionary class]] ||
        ![NSJSONSerialization isValidJSONObject:dictionary]) {
        return nil;
    }
    return [NSJSONSerialization dataWithJSONObject:dictionary
                                           options:NSJSONWritingSortedKeys
                                             error:nil];
}

NSData *QCWatermarkCompactJSONDataFittingCapacity(NSDictionary<NSString *, id> *metadata,
                                                  NSArray<NSString *> *dropOrder,
                                                  NSUInteger capacityBytes,
                                                  BOOL *outTruncated) {
    if (outTruncated) {
        *outTruncated = NO;
    }
    if (![metadata isKindOfClass:[NSDictionary class]] || metadata.count == 0) {
        return nil;
    }
    NSData *payload = QCWatermarkCompactJSONData(metadata);
    if (!payload) {
        return nil;
    }
    if (payload.length <= capacityBytes) {
        return payload;
    }
    NSMutableDictionary *working = [metadata mutableCopy];
    for (NSString *rawKey in dropOrder) {
        if (![rawKey isKindOfClass:[NSString class]] || rawKey.length == 0) {
            continue;
        }
        if ([rawKey isEqualToString:@"schema"] ||
            [rawKey isEqualToString:@"version"] ||
            [rawKey isEqualToString:@"truncated"]) {
            continue;
        }
        if (working[rawKey] == nil) {
            continue;
        }
        [working removeObjectForKey:rawKey];
        working[@"truncated"] = @YES;
        payload = QCWatermarkCompactJSONData(working);
        if (!payload) {
            return nil;
        }
        if (payload.length <= capacityBytes) {
            if (outTruncated) {
                *outTruncated = YES;
            }
            return payload;
        }
    }
    return nil;
}

/// 返回默认的次要字段丢弃顺序（最不重要 → 最重要）。
/// @return 返回字段名数组；调用方不应修改。
static NSArray<NSString *> *QCWatermarkDefaultFieldDropOrder(void) {
    static NSArray<NSString *> *order = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        order = @[
            @"extra", @"remark", @"appBuildNumber", @"timeZone", @"locale",
            @"userName", @"realName", @"companyName", @"device",
            @"nameFlag", @"image", @"objectKey",
        ];
    });
    return order;
}

/// 返回核心字段的次要裁剪顺序（最不重要 → 最重要，traceId 保留到最后）。
/// @return 返回字段名数组；调用方不应修改。
static NSArray<NSString *> *QCWatermarkCoreFieldDropOrder(void) {
    return @[@"appVersion", @"userId", @"companyId", @"companyCode", @"app", @"uploadTime"];
}

/// 判断元数据字典除 schema、version、truncated 结构字段外是否仍有业务字段。
/// @param metadata 待检查的元数据字典。
/// @return 存在任意业务字段返回 YES，否则返回 NO。
static BOOL QCWatermarkJSONHasBusinessField(NSDictionary<NSString *, id> *metadata) {
    for (NSString *key in metadata) {
        if (![key isKindOfClass:NSString.class]) {
            continue;
        }
        if (![key isEqualToString:@"schema"] &&
            ![key isEqualToString:@"version"] &&
            ![key isEqualToString:@"truncated"]) {
            return YES;
        }
    }
    return NO;
}

NSData *QCWatermarkCompactPayloadDataFittingCapacity(NSDictionary<NSString *, id> *metadata,
                                                     NSUInteger capacityBytes,
                                                     BOOL *outTruncated) {
    if (outTruncated) {
        *outTruncated = NO;
    }
    if (![metadata isKindOfClass:NSDictionary.class] || metadata.count == 0 || capacityBytes == 0) {
        return nil;
    }
    NSData *full = QCWatermarkCompactJSONData(metadata);
    if (!full) {
        return nil;
    }
    if (full.length <= capacityBytes) {
        return full;
    }
    // 始终输出合法 JSON：先按默认顺序丢弃次要字段，再按核心字段重要性继续丢弃
    // appVersion、userId、companyId、companyCode、app、uploadTime，最后保留 traceId。
    NSMutableArray<NSString *> *jsonDropOrder = [NSMutableArray arrayWithArray:QCWatermarkDefaultFieldDropOrder()];
    [jsonDropOrder addObjectsFromArray:QCWatermarkCoreFieldDropOrder()];
    BOOL jsonTruncated = NO;
    NSData *fitted = QCWatermarkCompactJSONDataFittingCapacity(metadata,
                                                               jsonDropOrder,
                                                               capacityBytes,
                                                               &jsonTruncated);
    if (fitted) {
        if (outTruncated) {
            *outTruncated = jsonTruncated;
        }
        return fitted;
    }
    // 仅剩 traceId 与结构字段时仍超限：依次移除 schema、version、truncated 结构字段，
    // 生成最小合法 JSON（如 {"traceId":"..."}），不再回退 v1| 紧凑串。
    NSMutableDictionary *working = [metadata mutableCopy];
    for (NSString *key in jsonDropOrder) {
        if (working[key] != nil) {
            [working removeObjectForKey:key];
        }
    }
    if (!QCWatermarkJSONHasBusinessField(working)) {
        return nil;
    }
    working[@"truncated"] = @YES;
    for (NSString *structuralKey in @[@"schema", @"version", @"truncated"]) {
        if (working[structuralKey] == nil) {
            continue;
        }
        [working removeObjectForKey:structuralKey];
        NSData *candidate = QCWatermarkCompactJSONData(working);
        if (candidate && candidate.length <= capacityBytes) {
            if (outTruncated) {
                *outTruncated = YES;
            }
            return candidate;
        }
    }
    return nil;
}

/// 将整图无损旋转 0/90/180/270 度（turns × 90°），以整像素搬运避免插值破坏水印。
static CGImageRef QCWatermarkCreateRotatedImage(CGImageRef image, int turns);

/// 将 UTF-8 载荷封装为高鲁棒核心重复帧（version = 6）并展开为固定 2040 bit 的 0/1 数组。
/// 帧格式：magic "QW" + version 6 + payload 长度 2 字节 + payload + CRC16 2 字节，填充到 127 字节；
/// 再追加 128 字节 Reed-Solomon 校验，形成 255 字节固定码字（可纠 64 字节错误）。
/// 嵌入端以 bitCount = 2040 调用盲水印嵌入函数，码字会按全图分块循环重复投票，显著提升旋转/透视/重编码后的稳定性。
/// @param payloadData UTF-8 载荷数据，长度 1..120。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 成功返回长度 2040 的 NSData 比特数组（每字节 0/1）；失败返回 nil。
static NSData *QCWatermarkBuildCoreBits(NSData *payloadData, NSError **error) {
    NSUInteger length = payloadData.length;
    if (length == 0 || length > (NSUInteger)QCWatermarkCoreMaxPayloadBytes) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload,
                                          [NSString stringWithFormat:@"水印生成失败：核心重复帧载荷长度需在 1..%d 字节。",
                                           QCWatermarkCoreMaxPayloadBytes]);
        }
        return nil;
    }
    uint8_t data[QCWatermarkCoreDataBytes];
    memset(data, 0, sizeof(data));
    data[0] = QCWatermarkMagic0;
    data[1] = QCWatermarkMagic1;
    data[2] = (uint8_t)QCWatermarkCoreVersion;
    data[3] = (uint8_t)((length >> 8) & 0xFFu);
    data[4] = (uint8_t)(length & 0xFFu);
    memcpy(data + 5, payloadData.bytes, length);
    uint16_t crc = QCWatermarkCRC16(data, (int)(5 + length));
    data[5 + length] = (uint8_t)(crc >> 8);
    data[6 + length] = (uint8_t)(crc & 0xFFu);
    uint8_t parity[QCWatermarkCoreParityBytes];
    memset(parity, 0, sizeof(parity));
    QCReedSolomonEncodeBlock(data, QCWatermarkCoreDataBytes, parity, QCWatermarkCoreParityBytes);
    NSMutableData *bitData = [NSMutableData dataWithLength:QCWatermarkCoreEncodedBits];
    uint8_t *bits = (uint8_t *)bitData.mutableBytes;
    for (NSUInteger i = 0; i < QCWatermarkCoreDataBytes; i++) {
        for (NSUInteger b = 0; b < 8; b++) {
            bits[i * 8 + b] = (uint8_t)((data[i] >> (7 - b)) & 1u);
        }
    }
    NSUInteger parityOffset = QCWatermarkCoreDataBytes * 8;
    for (NSUInteger i = 0; i < QCWatermarkCoreParityBytes; i++) {
        for (NSUInteger b = 0; b < 8; b++) {
            bits[parityOffset + i * 8 + b] = (uint8_t)((parity[i] >> (7 - b)) & 1u);
        }
    }
    return [bitData copy];
}

/// 从固定 2040 bit 候选比特流解析核心重复帧：RS(127,128) 纠错 → 校验 magic/version/长度/CRC → UTF-8 文本。
/// @param bitData 长度至少 2040 的 0/1 比特数组。
/// @return 解析成功返回文本；失败返回 nil。
static NSString *QCWatermarkParseCoreBits(NSData *bitData) {
    if (![bitData isKindOfClass:[NSData class]] || bitData.length < (NSUInteger)QCWatermarkCoreEncodedBits) {
        return nil;
    }
    const uint8_t *bits = (const uint8_t *)bitData.bytes;
    uint8_t data[QCWatermarkCoreDataBytes];
    memset(data, 0, sizeof(data));
    for (NSUInteger i = 0; i < QCWatermarkCoreDataBytes; i++) {
        uint8_t value = 0;
        for (NSUInteger b = 0; b < 8; b++) {
            value = (uint8_t)((value << 1) | (bits[i * 8 + b] ? 1u : 0u));
        }
        data[i] = value;
    }
    uint8_t parity[QCWatermarkCoreParityBytes];
    memset(parity, 0, sizeof(parity));
    NSUInteger parityOffset = QCWatermarkCoreDataBytes * 8;
    for (NSUInteger i = 0; i < QCWatermarkCoreParityBytes; i++) {
        uint8_t value = 0;
        for (NSUInteger b = 0; b < 8; b++) {
            value = (uint8_t)((value << 1) | (bits[parityOffset + i * 8 + b] ? 1u : 0u));
        }
        parity[i] = value;
    }
    if (!QCReedSolomonDecodeBlock(data, QCWatermarkCoreDataBytes, parity, QCWatermarkCoreParityBytes)) {
        return nil;
    }
    if (data[0] != QCWatermarkMagic0 || data[1] != QCWatermarkMagic1 ||
        data[2] != (uint8_t)QCWatermarkCoreVersion) {
        return nil;
    }
    NSUInteger length = ((NSUInteger)data[3] << 8) | (NSUInteger)data[4];
    if (length == 0 || length > (NSUInteger)QCWatermarkCoreMaxPayloadBytes ||
        length + 7u > (NSUInteger)QCWatermarkCoreDataBytes) {
        return nil;
    }
    uint16_t expected = (uint16_t)(((uint16_t)data[5 + length] << 8) | (uint16_t)data[6 + length]);
    if (QCWatermarkCRC16(data, (int)(5 + length)) != expected) {
        return nil;
    }
    NSString *text = [[NSString alloc] initWithBytes:data + 5
                                              length:length
                                            encoding:NSUTF8StringEncoding];
    return text.length > 0 ? text : nil;
}

/// 依次使用原始比特、固定阈值及可靠性加权均值的阈值候选解析核心重复帧。
/// @param raw 以 bitCount = 2040 提取的盲水印原始结果。
/// @return 解析成功返回文本；全部失败返回 nil。
static NSString *QCWatermarkParseCoreCandidates(QCBlindWatermarkRawResult *raw) {
    if (!raw || ![raw.bits isKindOfClass:[NSData class]]) {
        return nil;
    }
    NSString *text = QCWatermarkParseCoreBits(raw.bits);
    if (text.length > 0) {
        return text;
    }
    const double thresholds[] = {0.5, 0.45, 0.55, 0.4, 0.6, 0.35, 0.65};
    NSUInteger thresholdCount = sizeof(thresholds) / sizeof(thresholds[0]);
    NSMutableData *candidate = [NSMutableData dataWithLength:QCWatermarkCoreEncodedBits];
    uint8_t *bits = (uint8_t *)candidate.mutableBytes;
    for (int pass = 0; pass < 2; pass++) {
        NSArray<NSNumber *> *values = (pass == 0) ? raw.averages : raw.weightedAverages;
        if (![values isKindOfClass:[NSArray class]] || values.count < (NSUInteger)QCWatermarkCoreEncodedBits) {
            continue;
        }
        for (NSUInteger t = 0; t < thresholdCount; t++) {
            double threshold = thresholds[t];
            for (NSUInteger i = 0; i < (NSUInteger)QCWatermarkCoreEncodedBits; i++) {
                bits[i] = values[i].doubleValue > threshold ? 1u : 0u;
            }
            text = QCWatermarkParseCoreBits(candidate);
            if (text.length > 0) {
                return text;
            }
        }
    }
    return nil;
}

const NSUInteger QCWatermarkCoreFrameEncodedBitsInternal = QCWatermarkCoreEncodedBits;

void QCWatermarkGetCoreHeaderBitsInternal(uint8_t outBits[32]) {
    if (!outBits) {
        return;
    }
    const uint8_t header[4] = { QCWatermarkMagic0, QCWatermarkMagic1, (uint8_t)QCWatermarkCoreVersion, 0u };
    for (int i = 0; i < 4; i++) {
        for (int b = 0; b < 8; b++) {
            outBits[i * 8 + b] = (uint8_t)((header[i] >> (7 - b)) & 1u);
        }
    }
}
const double QCWatermarkCoreBlindStrengthInternal = 28.0;

/// 用单组软投票均值按多组阈值重建核心帧比特流并解码。
/// @param values 软投票均值数组，长度需不少于 2040。
/// @param blockCount 写入结果的分块总数。
/// @return 解析成功返回水印结果；失败返回 nil。
static QCWatermarkResult *QCWatermarkDecodeCoreVoteValues(NSArray<NSNumber *> *values, NSUInteger blockCount) {
    if (![values isKindOfClass:[NSArray class]] || values.count < (NSUInteger)QCWatermarkCoreEncodedBits) {
        return nil;
    }
    const double thresholds[] = {0.5, 0.48, 0.52, 0.45, 0.55, 0.42, 0.58, 0.4, 0.6, 0.38, 0.62, 0.35, 0.65};
    NSUInteger thresholdCount = sizeof(thresholds) / sizeof(thresholds[0]);
    NSMutableData *candidate = [NSMutableData dataWithLength:QCWatermarkCoreEncodedBits];
    uint8_t *bits = (uint8_t *)candidate.mutableBytes;
    for (NSUInteger t = 0; t < thresholdCount; t++) {
        double threshold = thresholds[t];
        for (NSUInteger i = 0; i < (NSUInteger)QCWatermarkCoreEncodedBits; i++) {
            bits[i] = values[i].doubleValue > threshold ? 1u : 0u;
        }
        NSString *text = QCWatermarkParseCoreBits(candidate);
        if (text.length == 0) {
            continue;
        }
        double agreement = 0.0;
        for (NSUInteger i = 0; i < (NSUInteger)QCWatermarkCoreEncodedBits; i++) {
            double ideal = bits[i] ? 1.0 : 0.0;
            double agree = 1.0 - fabs(values[i].doubleValue - ideal);
            if (agree < 0.0) {
                agree = 0.0;
            } else if (agree > 1.0) {
                agree = 1.0;
            }
            agreement += agree;
        }
        double confidence = agreement / (double)QCWatermarkCoreEncodedBits;
        return [[QCWatermarkResult alloc] initWithText:text
                                            confidence:confidence
                                            blockCount:blockCount
                                            algorithm:QCWatermarkAlgorithmBlindDWT
                                            frameBits:(NSUInteger)QCWatermarkCoreEncodedBits
                                             extended:YES];
    }
    return nil;
}

QCWatermarkResult *QCWatermarkExtractCoreFromVoteAverages(NSArray<NSNumber *> *_Nullable averages,
                                                          NSArray<NSNumber *> *_Nullable weightedAverages,
                                                          NSUInteger blockCount,
                                                          NSError **error) {
    if (error) {
        *error = nil;
    }
    QCWatermarkResult *result = QCWatermarkDecodeCoreVoteValues(averages, blockCount);
    if (!result) {
        result = QCWatermarkDecodeCoreVoteValues(weightedAverages, blockCount);
    }
    if (!result && error) {
        *error = QCWatermarkMakeError(QCWatermarkErrorNotDetected,
                                      @"水印提取失败：融合投票未通过核心帧校验。");
    }
    return result;
}

/// 提取高鲁棒核心重复帧（固定 2040 bit，全图分块重复投票）。支持 0°/90°/180°/270° 无损旋转回退。
/// @param image 输入图像。
/// @return 命中返回结果对象；未命中返回 nil。
static QCWatermarkResult *QCWatermarkExtractCoreRobust(CGImageRef image) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    NSUInteger capacityBits = QCWatermarkExtendedCapacityBits((int)width, (int)height);
    if (capacityBits < (NSUInteger)QCWatermarkCoreEncodedBits) {
        return nil;
    }
    QCBlindWatermarkOptions strongOptions = QCWatermarkMakeExtendedBlindOptions(QCWatermarkExtendedBlindStrengthInternal);
    for (int turns = 0; turns < 4; turns++) {
        CGImageRef candidate = (turns == 0) ? CGImageRetain(image) : QCWatermarkCreateRotatedImage(image, turns);
        if (!candidate) {
            continue;
        }
        QCBlindWatermarkRawResult *raw = QCBlindWatermarkExtractRawResult(candidate, (NSUInteger)QCWatermarkCoreEncodedBits, &strongOptions, NULL);
        CGImageRelease(candidate);
        if (!raw) {
            continue;
        }
        NSString *text = QCWatermarkParseCoreCandidates(raw);
        if (text.length > 0) {
            return [[QCWatermarkResult alloc] initWithText:text
                                                confidence:raw.confidence
                                                blockCount:raw.blockCount
                                                algorithm:QCWatermarkAlgorithmBlindDWT
                                                frameBits:(NSUInteger)QCWatermarkCoreEncodedBits
                                                 extended:YES];
        }
    }
    return nil;
}

NSUInteger QCWatermarkExtendedMaxPayloadBytes(int width, int height) {
    int resolvedWidth = (width == 0) ? QCWatermarkDefaultCarrierSize : width;
    int resolvedHeight = (height == 0) ? QCWatermarkDefaultCarrierSize : height;
    if (resolvedWidth <= 0 || resolvedHeight <= 0 ||
        !QCWatermarkBlindImageSizeSupported((size_t)resolvedWidth, (size_t)resolvedHeight)) {
        return 0;
    }
    NSUInteger capacityBits = QCWatermarkExtendedCapacityBits(resolvedWidth, resolvedHeight);
    NSUInteger fullBytes = capacityBits / 8u;
    NSUInteger blocks = QCWatermarkExtendedEncodedBlockCount(fullBytes);
    if (blocks == 0) {
        return 0;
    }
    NSUInteger dataBytes = fullBytes - blocks * (NSUInteger)QCWatermarkExtendedParityBytes;
    if (dataBytes <= (NSUInteger)QCWatermarkExtendedHeaderBytes) {
        return 0;
    }
    NSUInteger maxPayloadBytes = dataBytes - (NSUInteger)QCWatermarkExtendedHeaderBytes;
    // 扩展帧 payload 长度字段为 16 位，容量上限与 QCWatermarkBuildExtendedBits 的实际可编码上限保持一致。
    return MIN(maxPayloadBytes, (NSUInteger)QCWatermarkExtendedMaxPayloadBytesLimit);
}

NSUInteger QCWatermarkRecommendedPayloadCapacity(int width, int height) {
    int resolvedWidth = (width == 0) ? QCWatermarkDefaultCarrierSize : width;
    int resolvedHeight = (height == 0) ? QCWatermarkDefaultCarrierSize : height;
    if (resolvedWidth <= 0 || resolvedHeight <= 0 ||
        !QCWatermarkBlindImageSizeSupported((size_t)resolvedWidth, (size_t)resolvedHeight)) {
        return 0;
    }
    NSUInteger blocks = QCWatermarkBlindBlockCount(resolvedWidth, resolvedHeight);
    NSUInteger capacityBits = QCWatermarkExtendedCapacityBits(resolvedWidth, resolvedHeight);
    NSUInteger extendedMax = QCWatermarkExtendedMaxPayloadBytes(resolvedWidth, resolvedHeight);
    NSUInteger fixedMax = 0;
    if (blocks >= 512u) {
        fixedMax = (NSUInteger)QCWatermarkPayloadBytes;
    } else if (blocks >= 256u) {
        fixedMax = (NSUInteger)QCWatermarkLegacyPayloadBytes;
    }
    double pixels = (double)resolvedWidth * (double)resolvedHeight;
    if (pixels < 2000000.0) {
        // 小图优先使用高鲁棒核心重复帧（120 字节）；达不到核心帧分块门槛时，
        // 按固定帧与扩展帧中可容纳的较大值给容量，容量不足时由优先级裁剪继续丢弃次要字段。
        if (capacityBits >= (NSUInteger)QCWatermarkCoreMinBlocks && extendedMax > 0) {
            return MIN((NSUInteger)QCWatermarkCoreMaxPayloadBytes, extendedMax);
        }
        return MIN((NSUInteger)QCWatermarkCoreMaxPayloadBytes, MAX(fixedMax, extendedMax));
    }
    return extendedMax;
}

/// 将 UTF-8 载荷封装为带自适应 Reed-Solomon 纠错与比特交织的扩展自由水印帧，并展开为长度 capacityBits 的 0/1 比特数组（尾部补 0）。
/// 帧格式：magic "QW"（2 字节）+ version（1 字节，4 或 5）+ payload 长度大端（2 字节）+ payload + CRC16（2 字节，覆盖前 5 字节头与 payload）。
/// 按载荷长度与容量选择 128/96/64/32 字节 RS 校验；使用 64/96/128 字节校验时写入 version = 5，并对整段编码比特做确定性步长交织，
/// 避免天空、白墙等局部区域错误集中破坏同一个 RS 码块。仅 32 字节校验时保持 version = 4 顺序布局以兼容旧版提取器。
/// @param payloadData UTF-8 载荷数据，长度 1..65535。
/// @param capacityBits 可嵌入比特数（分块数 - 1）。
/// @param outBits 输出长度 capacityBits、每字节 0/1 的比特数组。
/// @param outRequiredBits 输出有效帧比特数（(7 + payload.length) × 8），可为 NULL。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 封装成功返回 YES；失败返回 NO。
static BOOL QCWatermarkBuildExtendedBits(NSData *payloadData,
                                         NSUInteger capacityBits,
                                         NSData **outBits,
                                         NSUInteger *outRequiredBits,
                                         NSError **error) {
    NSUInteger length = payloadData.length;
    NSUInteger fullBytes = capacityBits / 8u;
    NSUInteger legacyBlocks = QCWatermarkExtendedEncodedBlockCount(fullBytes);
    NSUInteger legacyDataBytes = legacyBlocks > 0
        ? fullBytes - legacyBlocks * (NSUInteger)QCWatermarkExtendedParityBytes : 0;
    NSUInteger capacityPayloadBytes = legacyDataBytes > (NSUInteger)QCWatermarkExtendedHeaderBytes
        ? legacyDataBytes - (NSUInteger)QCWatermarkExtendedHeaderBytes : 0;
    NSUInteger maxPayloadBytes = MIN(capacityPayloadBytes, (NSUInteger)QCWatermarkExtendedMaxPayloadBytesLimit);
    if (length == 0 || length > maxPayloadBytes) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload,
                                          [NSString stringWithFormat:
                                           @"水印生成失败：当前文本 UTF-8 长度为 %lu 字节，超过当前载体扩展模式上限 %lu 字节，请缩短文本或增大载体尺寸。",
                                           (unsigned long)length, (unsigned long)maxPayloadBytes]);
        }
        return NO;
    }
    NSUInteger parityBytes = 0;
    NSUInteger blocks = 0;
    NSUInteger dataBytes = 0;
    if (!QCWatermarkSelectExtendedParity(fullBytes, length, &parityBytes, &blocks, &dataBytes)) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload,
                                          @"水印生成失败：当前载体容量不足以容纳扩展水印帧。");
        }
        return NO;
    }
    BOOL interleaved = parityBytes > (NSUInteger)QCWatermarkExtendedParityBytes;
    uint8_t version = interleaved ? (uint8_t)QCWatermarkExtendedInterleavedVersion
                                  : (uint8_t)QCWatermarkExtendedVersion;
    NSUInteger frameBytes = (NSUInteger)QCWatermarkExtendedHeaderBytes + length;
    NSMutableData *rawData = [NSMutableData dataWithLength:dataBytes];
    uint8_t *rawPtr = (uint8_t *)rawData.mutableBytes;
    rawPtr[0] = QCWatermarkMagic0;
    rawPtr[1] = QCWatermarkMagic1;
    rawPtr[2] = version;
    rawPtr[3] = (uint8_t)((length >> 8) & 0xFFu);
    rawPtr[4] = (uint8_t)(length & 0xFFu);
    memcpy(rawPtr + QCWatermarkExtendedHeaderBytes - 2, payloadData.bytes, length);
    uint16_t crc = QCWatermarkCRC16(rawPtr, (int)(QCWatermarkExtendedHeaderBytes - 2 + length));
    rawPtr[QCWatermarkExtendedHeaderBytes - 2 + length] = (uint8_t)(crc >> 8);
    rawPtr[QCWatermarkExtendedHeaderBytes - 1 + length] = (uint8_t)(crc & 0xFFu);

    NSUInteger maxBlockDataBytes = 255u - parityBytes;
    NSMutableData *encodedData = [NSMutableData dataWithLength:fullBytes];
    uint8_t *encodedPtr = (uint8_t *)encodedData.mutableBytes;
    NSUInteger dataOffset = 0;
    NSUInteger encodedOffset = 0;
    for (NSUInteger block = 0; block < blocks; block++) {
        NSUInteger remaining = dataBytes - dataOffset;
        NSUInteger blockDataBytes = remaining < maxBlockDataBytes ? remaining : maxBlockDataBytes;
        if (blockDataBytes > 0) {
            const uint8_t *source = rawPtr + dataOffset;
            memcpy(encodedPtr + encodedOffset, source, blockDataBytes);
            QCReedSolomonEncodeBlock(source,
                                     blockDataBytes,
                                     encodedPtr + encodedOffset + blockDataBytes,
                                     (size_t)parityBytes);
        }
        dataOffset += blockDataBytes;
        encodedOffset += blockDataBytes + parityBytes;
    }

    NSUInteger requiredBits = frameBytes * 8u;
    NSMutableData *bitData = [NSMutableData dataWithLength:capacityBits];
    uint8_t *bits = (uint8_t *)bitData.mutableBytes;
    NSUInteger encodedBits = fullBytes * 8u;
    if (interleaved) {
        NSUInteger stride = QCWatermarkExtendedInterleaveStride(encodedBits);
        for (NSUInteger i = 0; i < encodedBits && i < capacityBits; i++) {
            NSUInteger position = (NSUInteger)(((uint64_t)i * (uint64_t)stride) % (uint64_t)encodedBits);
            bits[position] = (uint8_t)((encodedPtr[i / 8u] >> (7u - (i % 8u))) & 1u);
        }
    } else {
        for (NSUInteger i = 0; i < encodedBits && i < capacityBits; i++) {
            bits[i] = (uint8_t)((encodedPtr[i / 8u] >> (7u - (i % 8u))) & 1u);
        }
    }
    if (outBits) {
        *outBits = [bitData copy];
    }
    if (outRequiredBits) {
        *outRequiredBits = requiredBits;
    }
    return YES;
}

/// 使用扩展自由水印生成 600×600（或指定尺寸）载体图。
/// @param payloadData UTF-8 载荷数据。
/// @param width 载体宽度（像素），传 0 使用默认 600。
/// @param height 载体高度（像素），传 0 使用默认 600。
/// @param blind 盲水印选项。
/// @param error 失败时写入错误对象。
/// @return 返回新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
static CGImageRef QCWatermarkCreateExtendedCarrier(NSData *payloadData,
                                                   int width,
                                                   int height,
                                                   const QCBlindWatermarkOptions *blind,
                                                   NSError **error) {
    int resolvedWidth = (width == 0) ? QCWatermarkDefaultCarrierSize : width;
    int resolvedHeight = (height == 0) ? QCWatermarkDefaultCarrierSize : height;
    if (resolvedWidth <= 0 || resolvedHeight <= 0 ||
        !QCWatermarkBlindImageSizeSupported((size_t)resolvedWidth, (size_t)resolvedHeight)) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidArgument,
                                          @"水印生成失败：尺寸需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    NSUInteger maxPayloadBytes = QCWatermarkExtendedMaxPayloadBytes(resolvedWidth, resolvedHeight);
    if (payloadData.length == 0 || payloadData.length > maxPayloadBytes) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload,
                                          [NSString stringWithFormat:
                                           @"水印生成失败：当前文本 UTF-8 长度为 %lu 字节，超过 %d×%d 载体扩展模式上限 %lu 字节，请缩短文本或增大载体尺寸。",
                                           (unsigned long)payloadData.length, resolvedWidth, resolvedHeight,
                                           (unsigned long)maxPayloadBytes]);
        }
        return NULL;
    }
    NSUInteger capacityBits = QCWatermarkExtendedCapacityBits(resolvedWidth, resolvedHeight);
    NSData *bits = nil;
    NSUInteger requiredBits = 0;
    if (!QCWatermarkBuildExtendedBits(payloadData, capacityBits, &bits, &requiredBits, error)) {
        return NULL;
    }
    (void)requiredBits;
    CGImageRef carrier = QCBlindWatermarkCreateBlankCarrierImage(resolvedWidth, resolvedHeight, error);
    if (!carrier) {
        return NULL;
    }
    CGImageRef result = QCBlindWatermarkEmbedBits(carrier, bits, blind, error);
    CGImageRelease(carrier);
    return result;
}

/// 向已有图像嵌入扩展自由水印（载荷超过 58 字节的抗攻击盲水印）。
/// @param image 输入图像。
/// @param payloadData UTF-8 载荷数据。
/// @param blind 盲水印选项。
/// @param error 失败时写入错误对象。
/// @return 返回嵌入后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
/// 签名标注 CF_RETURNS_RETAINED：函数名不含 Create，但语义为 Create 契约（+1 所有权），
/// 显式声明可让静态分析器按正确契约跟踪，消除对转调 QCBlindWatermarkEmbedBits 的泄漏误报。
static CGImageRef QCWatermarkEmbedExtendedBlind(CGImageRef image,
                                                NSData *payloadData,
                                                const QCBlindWatermarkOptions *blind,
                                                NSError **error) CF_RETURNS_RETAINED {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    NSUInteger capacityBits = QCWatermarkExtendedCapacityBits((int)width, (int)height);
    if (payloadData.length <= (NSUInteger)QCWatermarkCoreMaxPayloadBytes &&
        capacityBits >= (NSUInteger)QCWatermarkCoreMinBlocks) {
        // 59..120 字节载荷自动使用固定 2040 bit 核心重复帧：RS(127,128) + 全图分块重复投票，
        // 相比按整图容量铺开的扩展帧，在几何重采样/HEIC 重编码下具备更高纠错冗余。
        NSData *coreBits = QCWatermarkBuildCoreBits(payloadData, error);
        if (!coreBits) {
            return NULL;
        }
        return QCBlindWatermarkEmbedBits(image, coreBits, blind, error);
    }
    NSData *bits = nil;
    NSUInteger requiredBits = 0;
    if (!QCWatermarkBuildExtendedBits(payloadData, capacityBits, &bits, &requiredBits, error)) {
        return NULL;
    }
    (void)requiredBits;
    return QCBlindWatermarkEmbedBits(image, bits, blind, error);
}

#pragma mark - 公开 API

QCWatermarkOptions QCWatermarkOptionsDefault(void) {
    QCWatermarkOptions options;
    options.strength = 24.0;
    options.algorithm = QCWatermarkAlgorithmDCTDifferential;
    options.lumaOnly = NO;
    options.adaptiveStrength = NO;
    options.textureVisibility = NO;
    options.frameEcc = NO;
    options.saturationHeadroom = NO;
    options.highlightHeadroom = NO;
    options.downscaleRobust = NO;
    return options;
}

/// P5 标准 DCT 自适应强度缩放：按 8×8 亮度瓦片 2×2 内高频纹理度量提升强度。
/// 公式与盲水印 QCBlindAdaptiveStrengthScaleFromTile 一致（baseStrength 改为 DCT strength）；
/// 归约顺序为 br/bc 行优先逐项链加，Python _dct_adaptive_scales 严格复刻此顺序。
/// @param tile 8×8 亮度块（double，BT.601）。
/// @param strength 基础差分强度（8..64）。
/// @return 返回 [1.0, 1.5] 的强度缩放系数。
static double QCWatermarkDCTAdaptiveScale(const double tile[8][8], double strength) {
    double baseStrength = strength;
    if (baseStrength <= 0.0) {
        return 1.0;
    }
    double detailSum = 0.0;
    for (int br = 0; br < 4; br++) {
        for (int bc = 0; bc < 4; bc++) {
            double a = tile[br * 2][bc * 2];
            double b = tile[br * 2][bc * 2 + 1];
            double c = tile[br * 2 + 1][bc * 2];
            double d = tile[br * 2 + 1][bc * 2 + 1];
            detailSum += (fabs(a - b) + fabs(c - d) + fabs(a - c) + fabs(b - d)) * 0.25;
        }
    }
    double metric = detailSum / 16.0;
    double t = (metric - 2.0) / 22.0;
    if (t < 0.0) {
        t = 0.0;
    } else if (t > 1.0) {
        t = 1.0;
    }
    double highStrength = baseStrength < 34.0 ? 34.0 : baseStrength * (34.0 / 28.0);
    double target = baseStrength + (highStrength - baseStrength) * t;
    double scale = target / baseStrength;
    if (scale < 1.0) {
        scale = 1.0;
    } else if (scale > 1.5) {
        scale = 1.5;
    }
    return scale;
}

/// 标准 DCT 像素级嵌入内核：直接在 RGBA8 缓冲上按 8×8 分块嵌入帧比特。
/// 与从 CGImage 读回像素再嵌入的路径逐字节一致；供载体渲染后直接嵌入，避免 CGImage 往返与二次拷贝。
/// @param pixels RGBA8 像素缓冲（原地修改），长度 width*height*4。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param bits 帧比特数组，每字节 0 或 1，长度 frameBits。
/// @param frameBits 帧比特数（256 或 512）。
/// @param strength 差分嵌入强度。
/// 单个 8×8 分块的标准 DCT 差分嵌入（逐块运算顺序与历史实现完全一致，位流不变）。
/// 只读写本分块对应的 8×8 像素区域，分块间无依赖，可安全按块行分片并行。
static void QCWatermarkEmbedDCTBlock(uint8_t *pixels,
                                     size_t width,
                                     int col,
                                     int row,
                                     long long blockIndex,
                                     const uint8_t *bits,
                                     int frameBits,
                                     double strength,
                                     BOOL adaptiveStrength) {
    int bitIndex = (int)(blockIndex % frameBits);
    int bit = bits[bitIndex];

    double block[8][8];
    for (int y = 0; y < 8; y++) {
        const uint8_t *rowPtr = pixels + ((size_t)(row * 8 + y) * width + (size_t)(col * 8)) * 4;
        for (int x = 0; x < 8; x++) {
            block[y][x] = QCWatermarkLuminance(rowPtr[x * 4], rowPtr[x * 4 + 1], rowPtr[x * 4 + 2]);
        }
    }
    double coef[8][8];
    QCWatermarkDCT(block, coef);

    // P5：自适应强度仅提升幅度不改符号，提取端符号判决不受影响；关闭时与旧实现逐字节一致。
    double blockStrength = adaptiveStrength ? strength * QCWatermarkDCTAdaptiveScale(block, strength) : strength;
    double a = coef[2][3];
    double b = coef[3][2];
    double target = bit ? blockStrength : -blockStrength;
    double diff = a - b;
    if ((bit && diff >= blockStrength) || (!bit && diff <= -blockStrength)) {
        return;
    }
    double newA = (a + b + target) * 0.5;
    double newB = (a + b - target) * 0.5;
    double deltaCoef[8][8];
    memset(deltaCoef, 0, sizeof(deltaCoef));
    deltaCoef[2][3] = newA - a;
    deltaCoef[3][2] = newB - b;
    double residual[8][8];
    QCWatermarkIDCT(deltaCoef, residual);

    for (int y = 0; y < 8; y++) {
        uint8_t *rowPtr = pixels + ((size_t)(row * 8 + y) * width + (size_t)(col * 8)) * 4;
        for (int x = 0; x < 8; x++) {
            double delta = residual[y][x];
            rowPtr[x * 4] = QCWatermarkClampPixel((double)rowPtr[x * 4] + delta);
            rowPtr[x * 4 + 1] = QCWatermarkClampPixel((double)rowPtr[x * 4 + 1] + delta);
            rowPtr[x * 4 + 2] = QCWatermarkClampPixel((double)rowPtr[x * 4 + 2] + delta);
            rowPtr[x * 4 + 3] = 255;
        }
    }
}

static void QCWatermarkEmbedDCTPixels(uint8_t *pixels,
                                      size_t width,
                                      size_t height,
                                      const uint8_t *bits,
                                      int frameBits,
                                      double strength,
                                      BOOL adaptiveStrength) {
    int cols = (int)(width / QCWatermarkBlockSize);
    int rows = (int)(height / QCWatermarkBlockSize);
    QCWatermarkInitBasis();

    // 按块行分片并行：每段至少 4 个块行，段数不超过 CPU 核数；小图或关闭开关时保持单段串行。
    size_t segmentCount = 1;
    if (QCWatermarkEmbedParallelEnabledInternal && rows >= 8) {
        NSUInteger cpuCount = [NSProcessInfo processInfo].activeProcessorCount;
        if (cpuCount > 1) {
            segmentCount = MIN((size_t)cpuCount, (size_t)rows / 4);
            if (segmentCount < 2) {
                segmentCount = 1;
            }
        }
    }
    dispatch_apply(segmentCount, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t seg) {
        int rowBegin = (int)((long long)rows * (long long)seg / (long long)segmentCount);
        int rowEnd = (int)((long long)rows * (long long)(seg + 1) / (long long)segmentCount);
        for (int row = rowBegin; row < rowEnd; row++) {
            for (int col = 0; col < cols; col++) {
                long long blockIndex = (long long)row * cols + col;
                QCWatermarkEmbedDCTBlock(pixels, width, col, row, blockIndex, bits, frameBits, strength, adaptiveStrength);
            }
        }
    });
}

CGImageRef QCWatermarkEmbedImage(CGImageRef image,
                                 NSString *payload,
                                 const QCWatermarkOptions *opts,
                                 NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorNilImage, @"水印生成失败：输入图像为空。");
        }
        return NULL;
    }
    if (![payload isKindOfClass:[NSString class]] || payload.length == 0) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload, @"水印生成失败：payload 不能为空。");
        }
        return NULL;
    }
    NSData *payloadData = [payload dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    if (!payloadData || payloadData.length == 0) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload, @"水印生成失败：payload 无法按 UTF-8 编码。");
        }
        return NULL;
    }
    if (payloadData.length > QCWatermarkPayloadBytes) {
        double extendedStrength = 24.0;
        if (!QCWatermarkResolveOptions(opts, &extendedStrength, error)) {
            return NULL;
        }
        QCWatermarkAlgorithm extendedAlgorithm = QCWatermarkAlgorithmDCTDifferential;
        if (!QCWatermarkResolveAlgorithm(opts, &extendedAlgorithm, error)) {
            return NULL;
        }
        if (extendedAlgorithm != QCWatermarkAlgorithmBlindDWT) {
            if (error) {
                *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload,
                                              [NSString stringWithFormat:
                                               @"水印生成失败：当前文本 UTF-8 长度为 %lu 字节：标准 DCT 最多 58 字节（27..58 字节使用 512-bit 帧），请缩短文本或切换抗攻击盲水印（600×600 扩展模式最多 %lu 字节）。",
                                               (unsigned long)payloadData.length,
                                               (unsigned long)QCWatermarkExtendedMaxPayloadBytes(0, 0)]);
            }
            return NULL;
        }
        (void)extendedStrength;
        // 扩展帧固定使用抗重编码强度（仅亮度 Y + strength 28），确保 JPEG/HEIC 重编码后仍能通过 RS 纠错恢复。
        QCBlindWatermarkOptions blindOptions = QCWatermarkMakeExtendedBlindOptions(QCWatermarkExtendedBlindStrengthInternal);
        return QCWatermarkEmbedExtendedBlind(image, payloadData, &blindOptions, error);
    }
    uint8_t frame[QCWatermarkFrameBytes];
    int frameBits = QCWatermarkFrameBits;
    if (!QCWatermarkBuildFrame(payload, frame, &frameBits, error)) {
        return NULL;
    }
    double strength = 24.0;
    if (!QCWatermarkResolveOptions(opts, &strength, error)) {
        return NULL;
    }
    QCWatermarkAlgorithm algorithm = QCWatermarkAlgorithmDCTDifferential;
    if (!QCWatermarkResolveAlgorithm(opts, &algorithm, error)) {
        return NULL;
    }
    if (algorithm == QCWatermarkAlgorithmBlindDWT) {
        QCBlindWatermarkOptions blindOptions = QCWatermarkMakeBlindOptions(strength);
        blindOptions.lumaOnly = opts ? opts->lumaOnly : NO;
        blindOptions.adaptiveStrength = opts ? opts->adaptiveStrength : NO;
        blindOptions.textureVisibility = opts ? opts->textureVisibility : NO;
        blindOptions.frameEcc = opts ? opts->frameEcc : NO;
        blindOptions.saturationHeadroom = opts ? opts->saturationHeadroom : NO;
        blindOptions.highlightHeadroom = opts ? opts->highlightHeadroom : NO;
        blindOptions.downscaleRobust = opts ? opts->downscaleRobust : NO;
        return QCBlindWatermarkEmbedImage(image, payload, &blindOptions, error);
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCWatermarkValidateSize(width, height, frameBits, error)) {
        return NULL;
    }
    uint8_t *pixels = QCWatermarkCopyRGBAPixels(image, width, height, error);
    if (!pixels) {
        return NULL;
    }
    uint8_t bits[QCWatermarkFrameBits];
    memset(bits, 0, sizeof(bits));
    QCWatermarkFrameToBits(frame, frameBits / 8, bits);
    QCWatermarkEmbedDCTPixels(pixels, width, height, bits, frameBits, strength, opts ? opts->adaptiveStrength : NO);

    CGImageRef result = QCWatermarkCreateImageFromPixels(pixels, width, height, error);
    free(pixels);
    return result;
}

CGImageRef QCWatermarkCreateCarrierImage(NSString *payload,
                                         int width,
                                         int height,
                                         const QCWatermarkOptions *opts,
                                         NSError **error) {
    if (error) {
        *error = nil;
    }
    if (![payload isKindOfClass:[NSString class]] || payload.length == 0) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload, @"水印生成失败：payload 不能为空。");
        }
        return NULL;
    }
    NSData *payloadData = [payload dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    if (!payloadData || payloadData.length == 0) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload, @"水印生成失败：payload 无法按 UTF-8 编码。");
        }
        return NULL;
    }
    if (payloadData.length > QCWatermarkPayloadBytes) {
        double extendedStrength = 24.0;
        if (!QCWatermarkResolveOptions(opts, &extendedStrength, error)) {
            return NULL;
        }
        QCWatermarkAlgorithm extendedAlgorithm = QCWatermarkAlgorithmDCTDifferential;
        if (!QCWatermarkResolveAlgorithm(opts, &extendedAlgorithm, error)) {
            return NULL;
        }
        if (extendedAlgorithm != QCWatermarkAlgorithmBlindDWT) {
            if (error) {
                *error = QCWatermarkMakeError(QCWatermarkErrorInvalidPayload,
                                              [NSString stringWithFormat:
                                               @"水印生成失败：当前文本 UTF-8 长度为 %lu 字节：标准 DCT 最多 58 字节（27..58 字节使用 512-bit 帧），请缩短文本或切换抗攻击盲水印（600×600 扩展模式最多 %lu 字节）。",
                                               (unsigned long)payloadData.length,
                                               (unsigned long)QCWatermarkExtendedMaxPayloadBytes(0, 0)]);
            }
            return NULL;
        }
        (void)extendedStrength;
        // 扩展帧固定使用抗重编码强度（仅亮度 Y + strength 28），确保 JPEG/HEIC 重编码后仍能通过 RS 纠错恢复。
        QCBlindWatermarkOptions extendedBlind = QCWatermarkMakeExtendedBlindOptions(QCWatermarkExtendedBlindStrengthInternal);
        return QCWatermarkCreateExtendedCarrier(payloadData, width, height, &extendedBlind, error);
    }
    uint8_t frame[QCWatermarkFrameBytes];
    int frameBits = QCWatermarkFrameBits;
    if (!QCWatermarkBuildFrame(payload, frame, &frameBits, error)) {
        return NULL;
    }
    double strength = 24.0;
    if (!QCWatermarkResolveOptions(opts, &strength, error)) {
        return NULL;
    }
    QCWatermarkAlgorithm algorithm = QCWatermarkAlgorithmDCTDifferential;
    if (!QCWatermarkResolveAlgorithm(opts, &algorithm, error)) {
        return NULL;
    }
    if (algorithm == QCWatermarkAlgorithmBlindDWT) {
        QCBlindWatermarkOptions blindOptions = QCWatermarkMakeBlindOptions(strength);
        blindOptions.lumaOnly = opts ? opts->lumaOnly : NO;
        blindOptions.adaptiveStrength = opts ? opts->adaptiveStrength : NO;
        blindOptions.textureVisibility = opts ? opts->textureVisibility : NO;
        blindOptions.frameEcc = opts ? opts->frameEcc : NO;
        blindOptions.saturationHeadroom = opts ? opts->saturationHeadroom : NO;
        blindOptions.highlightHeadroom = opts ? opts->highlightHeadroom : NO;
        blindOptions.downscaleRobust = opts ? opts->downscaleRobust : NO;
        return QCBlindWatermarkCreateCarrierImage(payload, width, height, &blindOptions, error);
    }
    (void)strength;
    int resolvedWidth = width == 0 ? QCWatermarkDefaultCarrierSize : width;
    int resolvedHeight = height == 0 ? QCWatermarkDefaultCarrierSize : height;
    if (resolvedWidth <= 0 || resolvedHeight <= 0 || resolvedWidth > 4096 || resolvedHeight > 4096) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidArgument,
                                          @"水印载体生成失败：尺寸需在 1..4096。");
        }
        return NULL;
    }
    if (!QCWatermarkValidateSize((size_t)resolvedWidth, (size_t)resolvedHeight, frameBits, error)) {
        return NULL;
    }

    uint8_t *pixels = (uint8_t *)calloc((size_t)resolvedHeight, (size_t)resolvedWidth * 4);
    if (!pixels) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorImageRead, @"水印载体生成失败：内存分配失败。");
        }
        return NULL;
    }
    // 使用跨平台确定性渲染器，保证与 Python 端载体像素逐字节一致。
    QCCarrierRenderPixels(resolvedWidth, resolvedHeight, QCCarrierKindDCT, pixels);
    // 载体渲染后直接在同一像素缓冲上嵌入，消除 CGImage 往返与二次拷贝；
    // 渲染输出 alpha 恒为 255，与“创建 CGImage 后读回像素再嵌入”的旧路径逐字节一致。
    uint8_t bits[QCWatermarkFrameBits];
    memset(bits, 0, sizeof(bits));
    QCWatermarkFrameToBits(frame, frameBits / 8, bits);
    QCWatermarkEmbedDCTPixels(pixels, (size_t)resolvedWidth, (size_t)resolvedHeight, bits, frameBits, strength,
                              opts ? opts->adaptiveStrength : NO);
    CGImageRef embedded = QCWatermarkCreateImageFromPixels(pixels, (size_t)resolvedWidth, (size_t)resolvedHeight, error);
    free(pixels);
    return embedded;
}

NSData *QCWatermarkGeneratePNGData(NSString *payload,
                                   int width,
                                   int height,
                                   const QCWatermarkOptions *opts,
                                   NSError **error) {
    CGImageRef image = QCWatermarkCreateCarrierImage(payload, width, height, opts, error);
    if (!image) {
        return nil;
    }
    NSMutableData *pngData = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)pngData,
                                                                         CFSTR("public.png"),
                                                                         1,
                                                                         NULL);
    if (!destination) {
        CGImageRelease(image);
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorImageWrite, @"水印 PNG 写出失败：无法创建图像目标。");
        }
        return nil;
    }
    CGImageDestinationAddImage(destination, image, NULL);
    BOOL ok = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    CGImageRelease(image);
    if (!ok || pngData.length == 0) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorImageWrite, @"水印 PNG 写出失败。");
        }
        return nil;
    }
    return [pngData copy];
}

BOOL QCWatermarkWritePNGDataToFile(NSString *payload,
                                   NSString *filePath,
                                   int width,
                                   int height,
                                   const QCWatermarkOptions *opts,
                                   NSError **error) {
    if (error) {
        *error = nil;
    }
    if (![filePath isKindOfClass:[NSString class]] || filePath.length == 0) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidArgument, @"水印写出失败：文件路径不能为空。");
        }
        return NO;
    }
    NSData *pngData = QCWatermarkGeneratePNGData(payload, width, height, opts, error);
    if (!pngData) {
        return NO;
    }
    NSError *writeError = nil;
    if (![pngData writeToFile:filePath options:NSDataWritingAtomic error:&writeError]) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorImageWrite,
                                          [NSString stringWithFormat:@"水印写出失败：%@",
                                           writeError.localizedDescription ?: @"未知错误"]);
        }
        return NO;
    }
    return YES;
}

/// 将同一帧的比特投票结果还原为候选帧并校验，返回解码文本。
/// @param votesOne 各比特判定为 1 的分块数。
/// @param votesTotal 各比特参与投票的分块总数。
/// @param frameBits 帧比特数（256 对应旧版兼容帧，512 对应扩容帧）。
/// @param outConfidence 输出该候选帧各比特平均投票置信度；失败时写入 0。
/// @return 校验通过返回文本；失败返回 nil。
static NSString *QCWatermarkDecodeVotes(const NSUInteger *votesOne,
                                        const NSUInteger *votesTotal,
                                        int frameBits,
                                        double *outConfidence) {
    if (outConfidence) {
        *outConfidence = 0.0;
    }
    uint8_t rawBits[QCWatermarkFrameBits];
    double confidenceSum = 0.0;
    NSUInteger countedBits = 0;
    for (int i = 0; i < frameBits; i++) {
        NSUInteger total = votesTotal[i];
        NSUInteger one = votesOne[i];
        rawBits[i] = (total > 0 && one * 2 > total) ? 1 : 0;
        if (total > 0) {
            NSUInteger majority = one * 2 > total ? one : total - one;
            confidenceSum += (double)majority / (double)total;
            countedBits++;
        }
    }
    double confidence = countedBits > 0 ? confidenceSum / (double)countedBits : 0.0;
    int frameBytes = frameBits / 8;
    for (int invert = 0; invert < 2; invert++) {
        uint8_t frame[QCWatermarkFrameBytes];
        memset(frame, 0, sizeof(frame));
        for (int i = 0; i < frameBits; i++) {
            int bit = rawBits[i] ^ invert;
            if (bit) {
                frame[i / 8] |= (uint8_t)(1 << (7 - (i % 8)));
            }
        }
        NSString *text = QCWatermarkParseFrame(frame, frameBytes);
        if (text) {
            if (outConfidence) {
                *outConfidence = confidence;
            }
            return text;
        }
    }
    return nil;
}

/// 将单个 8×8 分块的差分投票累计到旧版 256-bit 与扩容 512-bit 两套候选帧。
/// @param diff 中频系数差分（0 个方向为负，1 个方向为正）。
/// @param blockIndex 分块序号（行优先）。
/// @param canDecodeFull 图像分块数是否足以参与 512-bit 扩容帧投票。
/// @param legacyOne 旧版 256-bit 每比特投 1 的计数数组，长度 256。
/// @param legacyTotal 旧版 256-bit 每比特总票数数组，长度 256。
/// @param fullOne 扩容 512-bit 每比特投 1 的计数数组，长度 512；canDecodeFull 为 NO 时忽略。
/// @param fullTotal 扩容 512-bit 每比特总票数数组，长度 512；canDecodeFull 为 NO 时忽略。
static inline void QCWatermarkAccumulateBlockVote(double diff,
                                                  long long blockIndex,
                                                  BOOL canDecodeFull,
                                                  NSUInteger *legacyOne,
                                                  NSUInteger *legacyTotal,
                                                  NSUInteger *fullOne,
                                                  NSUInteger *fullTotal) {
    BOOL isOne = diff > 0.0;
    int legacyIndex = (int)(blockIndex % QCWatermarkLegacyFrameBits);
    if (isOne) {
        legacyOne[legacyIndex]++;
    }
    legacyTotal[legacyIndex]++;
    if (canDecodeFull) {
        int fullIndex = (int)(blockIndex % QCWatermarkFrameBits);
        if (isOne) {
            fullOne[fullIndex]++;
        }
        fullTotal[fullIndex]++;
    }
}

/// 从 RGBA 像素中提取水印帧并校验，返回解码文本。
/// 一次 DCT 扫描同时累计旧版 256-bit 与扩容 512-bit 两套投票，优先尝试旧版帧，
/// 失败后再尝试扩容帧，从而兼容既有水印图与 27..58 字节长文本水印图。
/// @param pixels RGBA8 像素缓冲区。
/// @param width 宽度。
/// @param height 高度。
/// @param outConfidence 输出去重后平均置信度。
/// @param outBlocks 输出参与投票的 8×8 分块总数。
/// @return 有效水印文本；未检测到返回 nil。
static NSString *QCWatermarkDecodePixels(const uint8_t *pixels,
                                         size_t width,
                                         size_t height,
                                         double *outConfidence,
                                         NSUInteger *outBlocks) {
    if (!pixels || width < QCWatermarkBlockSize || height < QCWatermarkBlockSize) {
        return nil;
    }
    int cols = (int)(width / QCWatermarkBlockSize);
    int rows = (int)(height / QCWatermarkBlockSize);
    long long totalBlocks = (long long)cols * rows;
    if (cols <= 0 || rows <= 0 || totalBlocks < QCWatermarkLegacyFrameBits) {
        return nil;
    }
    NSUInteger legacyVotesOne[QCWatermarkLegacyFrameBits];
    NSUInteger legacyVotesTotal[QCWatermarkLegacyFrameBits];
    NSUInteger fullVotesOne[QCWatermarkFrameBits];
    NSUInteger fullVotesTotal[QCWatermarkFrameBits];
    memset(legacyVotesOne, 0, sizeof(legacyVotesOne));
    memset(legacyVotesTotal, 0, sizeof(legacyVotesTotal));
    memset(fullVotesOne, 0, sizeof(fullVotesOne));
    memset(fullVotesTotal, 0, sizeof(fullVotesTotal));
    BOOL canDecodeFull = totalBlocks >= QCWatermarkFrameBits;
    QCWatermarkInitBasis();
    for (long long blockIndex = 0; blockIndex < totalBlocks; blockIndex++) {
        int col = (int)(blockIndex % cols);
        int row = (int)(blockIndex / cols);
        double block[8][8];
        for (int y = 0; y < 8; y++) {
            const uint8_t *rowPtr = pixels + ((size_t)(row * 8 + y) * width + (size_t)(col * 8)) * 4;
            for (int x = 0; x < 8; x++) {
                block[y][x] = QCWatermarkLuminance(rowPtr[x * 4], rowPtr[x * 4 + 1], rowPtr[x * 4 + 2]);
            }
        }
        double coef[8][8];
        QCWatermarkDCT(block, coef);
        double diff = coef[2][3] - coef[3][2];
        QCWatermarkAccumulateBlockVote(diff, blockIndex, canDecodeFull,
                                       legacyVotesOne, legacyVotesTotal,
                                       fullVotesOne, fullVotesTotal);
    }
    if (outBlocks) {
        *outBlocks = (NSUInteger)totalBlocks;
    }
    double confidence = 0.0;
    NSString *text = QCWatermarkDecodeVotes(legacyVotesOne, legacyVotesTotal,
                                            QCWatermarkLegacyFrameBits, &confidence);
    if (!text && canDecodeFull) {
        text = QCWatermarkDecodeVotes(fullVotesOne, fullVotesTotal, QCWatermarkFrameBits, &confidence);
    }
    if (!text) {
        if (outConfidence) {
            *outConfidence = 0.0;
        }
        return nil;
    }
    if (outConfidence) {
        *outConfidence = confidence;
    }
    return text;
}

/// 逐条带读取 CGImage 提取标准 DCT 水印帧并校验，返回解码文本。
/// 与 QCWatermarkDecodePixels 使用相同的分块顺序、DCT 差分判决与 256/512 双帧投票逻辑，
/// 仅额外支持原尺寸对齐提取（超大图下旋转/缩放回退会超出分块预算而自动跳过）。
/// @param image 输入图像，不能为 NULL。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param outConfidence 输出去重后平均置信度；失败时写入 0。
/// @param outBlocks 输出参与投票的 8×8 分块总数。
/// @return 有效水印文本；未检测到或读取失败返回 nil。
static NSString *QCWatermarkDecodeBanded(CGImageRef image,
                                         size_t width,
                                         size_t height,
                                         double *outConfidence,
                                         NSUInteger *outBlocks) {
    if (!image || width < QCWatermarkBlockSize || height < QCWatermarkBlockSize) {
        return nil;
    }
    int cols = (int)(width / QCWatermarkBlockSize);
    int rows = (int)(height / QCWatermarkBlockSize);
    long long totalBlocks = (long long)cols * rows;
    if (cols <= 0 || rows <= 0 || totalBlocks < QCWatermarkLegacyFrameBits) {
        return nil;
    }
    NSUInteger legacyVotesOne[QCWatermarkLegacyFrameBits];
    NSUInteger legacyVotesTotal[QCWatermarkLegacyFrameBits];
    NSUInteger fullVotesOne[QCWatermarkFrameBits];
    NSUInteger fullVotesTotal[QCWatermarkFrameBits];
    memset(legacyVotesOne, 0, sizeof(legacyVotesOne));
    memset(legacyVotesTotal, 0, sizeof(legacyVotesTotal));
    memset(fullVotesOne, 0, sizeof(fullVotesOne));
    memset(fullVotesTotal, 0, sizeof(fullVotesTotal));
    BOOL canDecodeFull = totalBlocks >= QCWatermarkFrameBits;
    QCWatermarkBandReader reader;
    if (!QCWatermarkBandReaderInit(&reader, image, NULL)) {
        if (outConfidence) {
            *outConfidence = 0.0;
        }
        return nil;
    }
    QCWatermarkInitBasis();
    for (int row = 0; row < rows; row++) {
        size_t y0 = (size_t)row * QCWatermarkBlockSize;
        const uint8_t *band = QCWatermarkBandReaderLoadBand(&reader, y0);
        if (!band) {
            QCWatermarkBandReaderRelease(&reader);
            if (outConfidence) {
                *outConfidence = 0.0;
            }
            return nil;
        }
        for (int col = 0; col < cols; col++) {
            size_t x0 = (size_t)col * QCWatermarkBlockSize;
            double block[8][8];
            for (size_t y = 0; y < 8; y++) {
                const uint8_t *rowPtr = band + (y * width + x0) * 4u;
                for (size_t x = 0; x < 8; x++) {
                    block[y][x] = QCWatermarkLuminance(rowPtr[x * 4u],
                                                       rowPtr[x * 4u + 1u],
                                                       rowPtr[x * 4u + 2u]);
                }
            }
            double coef[8][8];
            QCWatermarkDCT(block, coef);
            long long blockIndex = (long long)row * cols + col;
            QCWatermarkAccumulateBlockVote(coef[2][3] - coef[3][2], blockIndex, canDecodeFull,
                                           legacyVotesOne, legacyVotesTotal,
                                           fullVotesOne, fullVotesTotal);
        }
    }
    QCWatermarkBandReaderRelease(&reader);
    if (outBlocks) {
        *outBlocks = (NSUInteger)totalBlocks;
    }
    double confidence = 0.0;
    NSString *text = QCWatermarkDecodeVotes(legacyVotesOne, legacyVotesTotal,
                                            QCWatermarkLegacyFrameBits, &confidence);
    if (!text && canDecodeFull) {
        text = QCWatermarkDecodeVotes(fullVotesOne, fullVotesTotal, QCWatermarkFrameBits, &confidence);
    }
    if (!text) {
        if (outConfidence) {
            *outConfidence = 0.0;
        }
        return nil;
    }
    if (outConfidence) {
        *outConfidence = confidence;
    }
    return text;
}

/// 按 90° 倍数旋转 RGBA8 像素缓冲区。
/// @param src 源像素。
/// @param width 源宽度。
/// @param height 源高度。
/// @param quarterTurns 顺时针 90° 旋转次数（0..3）。
/// @param outWidth 输出宽度。
/// @param outHeight 输出高度。
/// @return 新分配的旋转缓冲区，调用方 free。
static uint8_t *QCWatermarkRotateRGBA(const uint8_t *src,
                                      size_t width,
                                      size_t height,
                                      int quarterTurns,
                                      size_t *outWidth,
                                      size_t *outHeight) {
    int turns = ((quarterTurns % 4) + 4) % 4;
    size_t destWidth = (turns % 2 == 0) ? width : height;
    size_t destHeight = (turns % 2 == 0) ? height : width;
    uint8_t *dest = (uint8_t *)calloc(destHeight, destWidth * 4);
    if (!dest) {
        return NULL;
    }
    for (size_t y = 0; y < height; y++) {
        for (size_t x = 0; x < width; x++) {
            size_t dx = x;
            size_t dy = y;
            switch (turns) {
                case 1:
                    dx = height - 1 - y;
                    dy = x;
                    break;
                case 2:
                    dx = width - 1 - x;
                    dy = height - 1 - y;
                    break;
                case 3:
                    dx = y;
                    dy = width - 1 - x;
                    break;
                default:
                    break;
            }
            const uint8_t *srcPixel = src + (y * width + x) * 4;
            uint8_t *dstPixel = dest + (dy * destWidth + dx) * 4;
            dstPixel[0] = srcPixel[0];
            dstPixel[1] = srcPixel[1];
            dstPixel[2] = srcPixel[2];
            dstPixel[3] = srcPixel[3];
        }
    }
    if (outWidth) {
        *outWidth = destWidth;
    }
    if (outHeight) {
        *outHeight = destHeight;
    }
    return dest;
}

/// 双线性缩放 RGBA8 像素缓冲区，用于恢复被等比缩放的载体图。
/// @param src 源像素。
/// @param width 源宽度。
/// @param height 源高度。
/// @param destWidth 目标宽度。
/// @param destHeight 目标高度。
/// @return 新分配的缩放缓冲区，调用方 free。
static uint8_t *QCWatermarkResampleRGBA(const uint8_t *src,
                                        size_t width,
                                        size_t height,
                                        size_t destWidth,
                                        size_t destHeight) {
    uint8_t *dest = (uint8_t *)calloc(destHeight, destWidth * 4);
    if (!dest) {
        return NULL;
    }
    double scaleX = width > 0 ? (double)width / (double)destWidth : 1.0;
    double scaleY = height > 0 ? (double)height / (double)destHeight : 1.0;
    for (size_t y = 0; y < destHeight; y++) {
        double sy = ((double)y + 0.5) * scaleY - 0.5;
        int y0 = (int)floor(sy);
        int y1 = y0 + 1;
        double fy = sy - (double)y0;
        if (y0 < 0) {
            y0 = 0;
            fy = 0.0;
        }
        if (y1 < 0) {
            y1 = 0;
        }
        if (y0 >= (int)height) {
            y0 = (int)height - 1;
        }
        if (y1 >= (int)height) {
            y1 = (int)height - 1;
        }
        for (size_t x = 0; x < destWidth; x++) {
            double sx = ((double)x + 0.5) * scaleX - 0.5;
            int x0 = (int)floor(sx);
            int x1 = x0 + 1;
            double fx = sx - (double)x0;
            if (x0 < 0) {
                x0 = 0;
                fx = 0.0;
            }
            if (x1 < 0) {
                x1 = 0;
            }
            if (x0 >= (int)width) {
                x0 = (int)width - 1;
            }
            if (x1 >= (int)width) {
                x1 = (int)width - 1;
            }
            const uint8_t *p00 = src + ((size_t)y0 * width + (size_t)x0) * 4;
            const uint8_t *p10 = src + ((size_t)y0 * width + (size_t)x1) * 4;
            const uint8_t *p01 = src + ((size_t)y1 * width + (size_t)x0) * 4;
            const uint8_t *p11 = src + ((size_t)y1 * width + (size_t)x1) * 4;
            uint8_t *dst = dest + (y * destWidth + x) * 4;
            for (int c = 0; c < 4; c++) {
                double top = (double)p00[c] * (1.0 - fx) + (double)p10[c] * fx;
                double bottom = (double)p01[c] * (1.0 - fx) + (double)p11[c] * fx;
                double value = top * (1.0 - fy) + bottom * fy;
                dst[c] = QCWatermarkClampPixel(value);
            }
        }
    }
    return dest;
}

/// 释放旋转结果 CGDataProvider 持有的像素缓冲区。
/// @param info 未使用。
/// @param data 像素缓冲区指针。
/// @param size 缓冲区大小，未使用。
static void QCWatermarkReleasePixelBuffer(void *info, const void *data, size_t size) {
    (void)info;
    (void)size;
    free((void *)data);
}

/// 创建顺时针旋转 90° 倍数后的图片副本，用于盲水印方向回退。
/// 通过整像素搬运旋转，不使用浮点 CTM 绘制，避免重采样破坏 8×8 分块相位；旋转后水印仍可无损提取。
/// @param image 输入图像，不能为 NULL。
/// @param turns 顺时针旋转次数（1..3）。
/// @return 返回新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
static CGImageRef QCWatermarkCreateRotatedImage(CGImageRef image, int turns) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    int normalized = ((turns % 4) + 4) % 4;
    if (normalized == 0) {
        return CGImageRetain(image);
    }
    size_t targetWidth = (normalized % 2 == 0) ? width : height;
    size_t targetHeight = (normalized % 2 == 0) ? height : width;
    if (width == 0 || height == 0 || targetWidth == 0 || targetHeight == 0) {
        return NULL;
    }
    size_t sourceStride = width * 4u;
    size_t targetStride = targetWidth * 4u;
    uint8_t *sourceBytes = (uint8_t *)malloc(sourceStride * height);
    uint8_t *targetBytes = (uint8_t *)calloc(targetHeight, targetStride);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef sourceContext = CGBitmapContextCreate(sourceBytes,
                                                       width,
                                                       height,
                                                       8,
                                                       sourceStride,
                                                       colorSpace,
                                                       ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                                        kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(colorSpace);
    if (!sourceBytes || !targetBytes || !sourceContext) {
        free(sourceBytes);
        free(targetBytes);
        if (sourceContext) {
            CGContextRelease(sourceContext);
        }
        return NULL;
    }
    CGContextSetBlendMode(sourceContext, kCGBlendModeCopy);
    CGContextDrawImage(sourceContext, CGRectMake(0, 0, (CGFloat)width, (CGFloat)height), image);
    CGContextRelease(sourceContext);
    for (size_t y = 0; y < height; y++) {
        const uint8_t *row = sourceBytes + y * sourceStride;
        for (size_t x = 0; x < width; x++) {
            size_t targetX = 0;
            size_t targetY = 0;
            switch (normalized) {
                case 1:
                    targetX = height - 1u - y;
                    targetY = x;
                    break;
                case 2:
                    targetX = width - 1u - x;
                    targetY = height - 1u - y;
                    break;
                default:
                    targetX = y;
                    targetY = width - 1u - x;
                    break;
            }
            memcpy(targetBytes + targetY * targetStride + targetX * 4u,
                   row + x * 4u,
                   4u);
        }
    }
    free(sourceBytes);
    colorSpace = CGColorSpaceCreateDeviceRGB();
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL,
                                                              targetBytes,
                                                              targetStride * targetHeight,
                                                              QCWatermarkReleasePixelBuffer);
    CGImageRef output = provider ? CGImageCreate(targetWidth,
                                                 targetHeight,
                                                 8,
                                                 32,
                                                 targetStride,
                                                 colorSpace,
                                                 ((CGBitmapInfo)kCGImageAlphaLast |
                                                  kCGBitmapByteOrder32Big),
                                                 provider,
                                                 NULL,
                                                 false,
                                                 kCGRenderingIntentDefault) : NULL;
    if (provider) {
        CGDataProviderRelease(provider);
    }
    CGColorSpaceRelease(colorSpace);
    return output;
}

/// 从 0/1 比特数组中读取第 byteIndex 个大端字节（8 个连续比特，MSB-first）。
/// @param bits 0/1 比特数组，每个字节取低 1 位。
/// @param byteIndex 字节下标。
/// @return 返回拼装得到的字节。
static uint8_t QCWatermarkExtendedReadByte(const uint8_t *bits, NSUInteger byteIndex) {
    uint8_t value = 0;
    for (int i = 0; i < 8; i++) {
        value = (uint8_t)((value << 1) | (bits[byteIndex * 8u + (NSUInteger)i] & 1u));
    }
    return value;
}

/// 从可能经过比特交织的 0/1 比特数组中读取第 byteIndex 个大端字节。
/// @param bits 0/1 比特数组，每个字节取低 1 位。
/// @param byteIndex 去交织后编码字节下标。
/// @param interleaveStride 交织步长；0 表示未交织（按顺序读取）。
/// @param encodedBits 参与交织的编码比特总数。
/// @return 返回拼装得到的字节。
static uint8_t QCWatermarkExtendedReadEncodedByte(const uint8_t *bits,
                                                  NSUInteger byteIndex,
                                                  NSUInteger interleaveStride,
                                                  NSUInteger encodedBits) {
    if (interleaveStride == 0 || encodedBits == 0) {
        return QCWatermarkExtendedReadByte(bits, byteIndex);
    }
    uint8_t value = 0;
    for (NSUInteger i = 0; i < 8u; i++) {
        NSUInteger encodedIndex = byteIndex * 8u + i;
        NSUInteger position = (NSUInteger)(((uint64_t)encodedIndex * (uint64_t)interleaveStride) % (uint64_t)encodedBits);
        value = (uint8_t)((value << 1) | (bits[position] & 1u));
    }
    return value;
}

/// 按指定 RS 校验字节数与版本解析扩展自由水印比特流。
/// @param bitData 0/1 比特数组（QCBlindWatermarkRawResult.bits 或阈值重试生成的候选比特）。
/// @param capacityBits 嵌入/提取使用的比特总数（分块数 - 1）。
/// @param parityBytes 每块 RS 校验字节数（32/64/96/128）。
/// @param expectedVersion 期望的帧版本（4 或 5）。
/// @param interleaved YES 表示按 version = 5 确定性步长交织读取；NO 表示顺序读取。
/// @param outRequiredBits 输出有效帧比特数（(7 + payload.length) × 8），可为 NULL。
/// @return 校验通过返回 UTF-8 文本；失败返回 nil。
static NSString *QCWatermarkParseExtendedRSBits(NSData *bitData,
                                                NSUInteger capacityBits,
                                                NSUInteger parityBytes,
                                                uint8_t expectedVersion,
                                                BOOL interleaved,
                                                NSUInteger *outRequiredBits) {
    if (![bitData isKindOfClass:[NSData class]] || bitData.length < capacityBits) {
        return nil;
    }
    NSUInteger fullBytes = capacityBits / 8u;
    NSUInteger blocks = QCWatermarkExtendedEncodedBlockCountForParity(fullBytes, parityBytes);
    if (blocks == 0) {
        return nil;
    }
    NSUInteger parityTotal = blocks * parityBytes;
    if (fullBytes <= parityTotal) {
        return nil;
    }
    NSUInteger dataBytes = fullBytes - parityTotal;
    if (dataBytes <= (NSUInteger)QCWatermarkExtendedHeaderBytes) {
        return nil;
    }
    NSUInteger maxBlockDataBytes = 255u - parityBytes;
    NSUInteger encodedBits = fullBytes * 8u;
    NSUInteger interleaveStride = interleaved ? QCWatermarkExtendedInterleaveStride(encodedBits) : 0;
    const uint8_t *bits = (const uint8_t *)bitData.bytes;
    NSMutableData *rawData = [NSMutableData dataWithLength:dataBytes];
    uint8_t *rawPtr = (uint8_t *)rawData.mutableBytes;
    uint8_t parityBlock[QCReedSolomonMaxParityBytes];
    NSUInteger dataOffset = 0;
    NSUInteger encodedOffset = 0;
    for (NSUInteger block = 0; block < blocks; block++) {
        NSUInteger remaining = dataBytes - dataOffset;
        NSUInteger blockDataBytes = remaining < maxBlockDataBytes ? remaining : maxBlockDataBytes;
        if (blockDataBytes == 0) {
            encodedOffset += parityBytes;
            continue;
        }
        for (NSUInteger i = 0; i < blockDataBytes; i++) {
            rawPtr[dataOffset + i] = QCWatermarkExtendedReadEncodedByte(bits,
                                                                        encodedOffset + i,
                                                                        interleaveStride,
                                                                        encodedBits);
        }
        for (NSUInteger i = 0; i < parityBytes; i++) {
            parityBlock[i] = QCWatermarkExtendedReadEncodedByte(bits,
                                                                encodedOffset + blockDataBytes + i,
                                                                interleaveStride,
                                                                encodedBits);
        }
        if (!QCReedSolomonDecodeBlock(rawPtr + dataOffset,
                                      (size_t)blockDataBytes,
                                      parityBlock,
                                      (size_t)parityBytes)) {
            return nil;
        }
        if (block == 0) {
            // 第一块已经包含 magic/version/payload 长度，提前校验可避免错误校验档位继续解码剩余码块。
            if (rawPtr[0] != QCWatermarkMagic0 || rawPtr[1] != QCWatermarkMagic1 ||
                rawPtr[2] != expectedVersion) {
                return nil;
            }
            NSUInteger earlyLength = ((NSUInteger)rawPtr[3] << 8) | (NSUInteger)rawPtr[4];
            if (earlyLength == 0 ||
                earlyLength > dataBytes - (NSUInteger)QCWatermarkExtendedHeaderBytes) {
                return nil;
            }
        }
        dataOffset += blockDataBytes;
        encodedOffset += blockDataBytes + parityBytes;
    }
    uint8_t magic0 = rawPtr[0];
    uint8_t magic1 = rawPtr[1];
    uint8_t version = rawPtr[2];
    if (magic0 != QCWatermarkMagic0 || magic1 != QCWatermarkMagic1 || version != expectedVersion) {
        return nil;
    }
    NSUInteger payloadLength = ((NSUInteger)rawPtr[3] << 8) | (NSUInteger)rawPtr[4];
    NSUInteger maxPayload = dataBytes - (NSUInteger)QCWatermarkExtendedHeaderBytes;
    if (payloadLength == 0 || payloadLength > maxPayload) {
        return nil;
    }
    NSUInteger frameBytes = (NSUInteger)QCWatermarkExtendedHeaderBytes + payloadLength;
    uint16_t expectedCRC = (uint16_t)(((uint16_t)rawPtr[frameBytes - 2] << 8) | rawPtr[frameBytes - 1]);
    uint16_t actualCRC = QCWatermarkCRC16(rawPtr, (int)(frameBytes - 2));
    if (expectedCRC != actualCRC) {
        return nil;
    }
    uint8_t *payloadPtr = rawPtr + (NSUInteger)QCWatermarkExtendedHeaderBytes - 2;
    NSString *text = [[NSString alloc] initWithBytes:payloadPtr
                                              length:payloadLength
                                            encoding:NSUTF8StringEncoding];
    if (text.length == 0) {
        return nil;
    }
    if (outRequiredBits) {
        *outRequiredBits = frameBytes * 8u;
    }
    return text;
}

/// 从扩展自由水印比特流中解析并校验历史 version = 4（RS(255,223) 顺序布局）扩展帧。
/// @param bitData 0/1 比特数组。
/// @param capacityBits 嵌入/提取使用的比特总数（分块数 - 1）。
/// @param outRequiredBits 输出有效帧比特数（(7 + payload.length) × 8），可为 NULL。
/// @return 校验通过返回 UTF-8 文本；失败返回 nil。
static NSString *QCWatermarkParseExtendedV4Bits(NSData *bitData,
                                                NSUInteger capacityBits,
                                                NSUInteger *outRequiredBits) {
    return QCWatermarkParseExtendedRSBits(bitData,
                                          capacityBits,
                                          (NSUInteger)QCWatermarkExtendedParityBytes,
                                          (uint8_t)QCWatermarkExtendedVersion,
                                          NO,
                                          outRequiredBits);
}

/// 从扩展自由水印比特流中解析并校验旧版 version = 3 扩展帧（无 RS 纠错，仅用于兼容历史生成图片）。
/// @param bitData 0/1 比特数组。
/// @param capacityBits 嵌入/提取使用的比特总数（分块数 - 1）。
/// @param outRequiredBits 输出有效帧比特数（(7 + payload.length) × 8），可为 NULL。
/// @return 校验通过返回 UTF-8 文本；失败返回 nil。
static NSString *QCWatermarkParseLegacyExtendedBits(NSData *bitData,
                                                    NSUInteger capacityBits,
                                                    NSUInteger *outRequiredBits) {
    if (![bitData isKindOfClass:[NSData class]] || bitData.length < capacityBits) {
        return nil;
    }
    NSUInteger fullBytes = capacityBits / 8u;
    if (fullBytes <= (NSUInteger)QCWatermarkExtendedHeaderBytes) {
        return nil;
    }
    const uint8_t *bits = (const uint8_t *)bitData.bytes;
    uint8_t magic0 = QCWatermarkExtendedReadByte(bits, 0);
    uint8_t magic1 = QCWatermarkExtendedReadByte(bits, 1);
    uint8_t version = QCWatermarkExtendedReadByte(bits, 2);
    if (magic0 != QCWatermarkMagic0 || magic1 != QCWatermarkMagic1 || version != QCWatermarkExtendedLegacyVersion) {
        return nil;
    }
    NSUInteger payloadLength = ((NSUInteger)QCWatermarkExtendedReadByte(bits, 3) << 8) |
        (NSUInteger)QCWatermarkExtendedReadByte(bits, 4);
    NSUInteger maxPayload = fullBytes - (NSUInteger)QCWatermarkExtendedHeaderBytes;
    if (payloadLength == 0 || payloadLength > maxPayload) {
        return nil;
    }
    NSUInteger frameBytes = (NSUInteger)QCWatermarkExtendedHeaderBytes + payloadLength;
    NSMutableData *frame = [NSMutableData dataWithLength:frameBytes];
    uint8_t *framePtr = (uint8_t *)frame.mutableBytes;
    for (NSUInteger i = 0; i < frameBytes; i++) {
        framePtr[i] = QCWatermarkExtendedReadByte(bits, i);
    }
    uint8_t *payloadPtr = framePtr + (NSUInteger)QCWatermarkExtendedHeaderBytes - 2;
    uint16_t expectedCRC = (uint16_t)(((uint16_t)framePtr[frameBytes - 2] << 8) | framePtr[frameBytes - 1]);
    uint16_t actualCRC = QCWatermarkCRC16(framePtr, (int)(frameBytes - 2));
    if (expectedCRC != actualCRC) {
        return nil;
    }
    NSString *text = [[NSString alloc] initWithBytes:payloadPtr
                                              length:payloadLength
                                            encoding:NSUTF8StringEncoding];
    if (text.length == 0) {
        return nil;
    }
    if (outRequiredBits) {
        *outRequiredBits = frameBytes * 8u;
    }
    return text;
}

/// 解析扩展自由水印比特流：依次尝试 version = 5 的 128..34 任意偶数校验交织帧，
/// 再回退历史 version = 4（32 字节校验顺序帧）与 version = 3 旧帧。
/// @param bitData 0/1 比特数组（QCBlindWatermarkRawResult.bits 或候选阈值比特）。
/// @param capacityBits 嵌入/提取使用的比特总数（分块数 - 1）。
/// @param outRequiredBits 输出有效帧比特数，可为 NULL。
/// @return 解析成功返回 UTF-8 文本；失败返回 nil。
static NSString *QCWatermarkParseExtendedBits(NSData *bitData,
                                              NSUInteger capacityBits,
                                              NSUInteger *outRequiredBits) {
    NSUInteger fullBytes = capacityBits / 8u;
    for (NSUInteger parity = QCWatermarkExtendedParityMax; parity > QCWatermarkExtendedParityMin; parity -= 2u) {
        NSUInteger blocks = QCWatermarkExtendedEncodedBlockCountForParity(fullBytes, parity);
        if (blocks == 0u || fullBytes <= blocks * parity) {
            continue;
        }
        NSUInteger dataBytes = fullBytes - blocks * parity;
        if (dataBytes <= (NSUInteger)QCWatermarkExtendedHeaderBytes) {
            continue;
        }
        NSString *text = QCWatermarkParseExtendedRSBits(bitData,
                                                        capacityBits,
                                                        parity,
                                                        (uint8_t)QCWatermarkExtendedInterleavedVersion,
                                                        YES,
                                                        outRequiredBits);
        if (text.length > 0) {
            return text;
        }
    }
    NSString *text = QCWatermarkParseExtendedV4Bits(bitData, capacityBits, outRequiredBits);
    if (text.length > 0) {
        return text;
    }
    return QCWatermarkParseLegacyExtendedBits(bitData, capacityBits, outRequiredBits);
}

/// 依次对原始比特流、固定阈值 0.5 以及 0.45/0.55/0.40/0.60 的软投票重试结果解析扩展帧。
/// 失败样本中部分比特的软投票均值会稳定落在 0.5 一侧附近，固定多阈值重试无需改图片即可找回被 KMeans 误分的一组比特。
/// @param raw 盲水印原始提取结果。
/// @param capacityBits 嵌入/提取使用的比特总数。
/// @param outRequiredBits 输出有效帧比特数，可为 NULL。
/// @return 解析成功返回文本；全部候选失败返回 nil。
static NSString *QCWatermarkParseExtendedCandidates(QCBlindWatermarkRawResult *raw,
                                                    NSUInteger capacityBits,
                                                    NSUInteger *outRequiredBits) {
    NSString *text = QCWatermarkParseExtendedBits(raw.bits, capacityBits, outRequiredBits);
    if (text.length > 0) {
        return text;
    }
    if (!raw || ![raw.averages isKindOfClass:[NSArray class]] || raw.averages.count < capacityBits) {
        return nil;
    }
    const double thresholds[] = {0.5, 0.45, 0.55, 0.4, 0.6, 0.35, 0.65};
    NSUInteger thresholdCount = sizeof(thresholds) / sizeof(thresholds[0]);
    NSMutableData *candidate = [NSMutableData dataWithLength:capacityBits];
    uint8_t *bits = (uint8_t *)candidate.mutableBytes;
    for (NSUInteger t = 0; t < thresholdCount; t++) {
        double threshold = thresholds[t];
        for (NSUInteger i = 0; i < capacityBits; i++) {
            bits[i] = raw.averages[i].doubleValue > threshold ? 1u : 0u;
        }
        text = QCWatermarkParseExtendedBits(candidate, capacityBits, outRequiredBits);
        if (text.length > 0) {
            return text;
        }
    }
    NSArray<NSNumber *> *weighted = raw.weightedAverages;
    if ([weighted isKindOfClass:[NSArray class]] && weighted.count >= capacityBits) {
        for (NSUInteger t = 0; t < thresholdCount; t++) {
            double threshold = thresholds[t];
            for (NSUInteger i = 0; i < capacityBits; i++) {
                bits[i] = weighted[i].doubleValue > threshold ? 1u : 0u;
            }
            text = QCWatermarkParseExtendedBits(candidate, capacityBits, outRequiredBits);
            if (text.length > 0) {
                return text;
            }
        }
    }
    return nil;
}

/// 提取扩展自由水印（载荷超过 58 字节的抗攻击盲水印）。
/// 依次尝试原图与 0°/90°/180°/270° 旋转，按图片自身分块数推导 wm_shape = block_num - 1 后解析扩展帧；
/// 优先使用当前仅亮度 Y + strength = 28 + RS 纠错，未命中时依次回退旧版 strength = 56 的三通道扩展帧
/// 与默认 strength = 24 的 version = 3 帧，保证历史图片可提取。
/// 为控制失败回退耗时，超过约 420 万像素的图片仅尝试原方向与当前抗重编码强度，不再尝试多方向旋转与旧版强度回退。
/// @param image 输入图像。
/// @return 提取成功返回结果对象；未命中返回 nil。
static QCWatermarkResult *QCWatermarkExtractExtended(CGImageRef image) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCWatermarkBlindImageSizeSupported(width, height)) {
        return nil;
    }
    BOOL largeImage = (double)width * (double)height > 4200000.0;
    // 四方向旋转均使用整像素搬运，旋转本身不会破坏水印；大图首次失败时同样尝试 90°/180°/270° 回退。
    int maxTurns = 4;
    NSUInteger capacityBits = QCWatermarkExtendedCapacityBits((int)width, (int)height);
    if (capacityBits < (NSUInteger)QCWatermarkExtendedHeaderBytes * 8u + 8u) {
        return nil;
    }
    BOOL smallImage = (double)width * (double)height < 2000000.0;
    if (smallImage) {
        // 小图优先尝试高鲁棒核心重复帧（固定 2040 bit，一次提取即可判定），避免先在整图容量扩展帧上做多轮旋转回退。
        QCWatermarkResult *coreResult = QCWatermarkExtractCoreRobust(image);
        if (coreResult) {
            return coreResult;
        }
    }
    QCBlindWatermarkOptions strongOptions = QCWatermarkMakeExtendedBlindOptions(QCWatermarkExtendedBlindStrengthInternal);
    QCBlindWatermarkOptions legacyStrongOptions = QCWatermarkMakeExtendedBlindOptions(QCWatermarkExtendedLegacyBlindStrengthInternal);
    QCBlindWatermarkOptions legacyOptions = QCBlindWatermarkOptionsDefault();
    for (int turns = 0; turns < maxTurns; turns++) {
        CGImageRef candidate = (turns == 0) ? CGImageRetain(image) : QCWatermarkCreateRotatedImage(image, turns);
        if (!candidate) {
            continue;
        }
        QCBlindWatermarkOptions attemptOptions[3] = {
            strongOptions,
            largeImage ? strongOptions : legacyStrongOptions,
            largeImage ? strongOptions : legacyOptions,
        };
        int attemptCount = largeImage ? 1 : 3;
        for (int attempt = 0; attempt < attemptCount; attempt++) {
            QCBlindWatermarkRawResult *raw = QCBlindWatermarkExtractRawResult(candidate, capacityBits, &attemptOptions[attempt], NULL);
            if (!raw) {
                continue;
            }
            NSUInteger requiredBits = 0;
            NSString *text = QCWatermarkParseExtendedCandidates(raw, capacityBits, &requiredBits);
            if (text.length > 0) {
                CGImageRelease(candidate);
                return [[QCWatermarkResult alloc] initWithText:text
                                                    confidence:raw.confidence
                                                    blockCount:raw.blockCount
                                                    algorithm:QCWatermarkAlgorithmBlindDWT
                                                    frameBits:requiredBits
                                                     extended:YES];
            }
        }
        CGImageRelease(candidate);
    }
    // 大图小载荷（59..120 字节）同样可能使用核心重复帧，扩展帧全部失败后兜底尝试。
    return smallImage ? nil : QCWatermarkExtractCoreRobust(image);
}

/// 将抗攻击盲水印固定帧提取结果包装为统一的 QCWatermarkResult。
/// @param blindResult 已校验通过的盲水印固定帧结果，不能为 nil。
/// @return 返回统一结果对象。
static QCWatermarkResult *QCWatermarkResultFromBlindResult(QCBlindWatermarkResult *blindResult) {
    return [[QCWatermarkResult alloc] initWithText:blindResult.text
                                        confidence:blindResult.confidence
                                        blockCount:blindResult.blockCount
                                        algorithm:QCWatermarkAlgorithmBlindDWT
                                        frameBits:blindResult.frameBits
                                         extended:NO];
}

/// 尝试抗攻击盲水印固定帧提取：先兼容旧版三通道固定帧，再尝试仅亮度固定帧（新上传紧凑模式）。
/// @param image 输入图像，不能为 NULL。
/// @return 校验通过返回固定帧结果；均未命中返回 nil。
/// 当前线程提取运行的时间预算/取消状态键（threadDictionary，仅单次提取调用期间存在）。
static NSString *const QCWatermarkExtractRunStateKey = @"QCWatermarkExtractRunState";

/// 检查调用方是否请求取消或已超出时间预算；命中后记录 cancelled，后续阶段边界直接短路。
static BOOL QCWatermarkExtractCancelled(void) {
    NSMutableDictionary *state = [NSThread currentThread].threadDictionary[QCWatermarkExtractRunStateKey];
    if (!state) {
        return NO;
    }
    if ([state[@"cancelled"] boolValue]) {
        return YES;
    }
    NSNumber *deadline = state[@"deadline"];
    if (deadline && deadline.doubleValue > 0.0 && CFAbsoluteTimeGetCurrent() >= deadline.doubleValue) {
        state[@"cancelled"] = @YES;
        return YES;
    }
    BOOL (^cancelCheck)(void) = state[@"cancel"];
    if (cancelCheck && cancelCheck()) {
        state[@"cancelled"] = @YES;
        return YES;
    }
    return NO;
}

static QCBlindWatermarkResult *QCWatermarkExtractFixedBlind(CGImageRef image) {
    QCBlindWatermarkOptions legacyOptions = QCBlindWatermarkOptionsDefault();
    QCBlindWatermarkResult *result = QCBlindWatermarkExtractWithGains(image, &legacyOptions, YES, NULL);
    if (result.valid) {
        return result;
    }
    QCBlindWatermarkOptions lumaOptions = legacyOptions;
    lumaOptions.lumaOnly = YES;
    result = QCBlindWatermarkExtractWithGains(image, &lumaOptions, YES, NULL);
    return result.valid ? result : nil;
}

/// 整体缩放攻击恢复：按候选逆比例双线性重采样回近似原尺寸后走固定帧提取。
/// 仅在固定帧+旋转+扩展帧全部失败后尝试（提取端附加回退，不改嵌入位流）。
/// 与 Python 端 watermark._extract_blind_scale_search 对齐。
static QCWatermarkResult *QCWatermarkExtractBlindScaleSearch(CGImageRef image) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    uint8_t *pixels = QCWatermarkCopyRGBAPixels(image, width, height, NULL);
    if (!pixels) {
        return nil;
    }
    QCWatermarkResult *result = nil;
    for (NSUInteger i = 0; i < QCBlindScaleRecoveryFactorCountInternal && !result; i++) {
        if (QCWatermarkExtractCancelled()) {
            break;
        }
        double factor = QCBlindScaleRecoveryFactorsInternal[i];
        size_t nw = (size_t)llround((double)width * factor);
        size_t nh = (size_t)llround((double)height * factor);
        if (nw < 8) { nw = 8; }
        if (nh < 8) { nh = 8; }
        if (nw == width && nh == height) {
            continue;
        }
        if ((double)nw * (double)nh > 64000000.0 || nw > 16384 || nh > 16384) {
            continue;
        }
        uint8_t *resized = (uint8_t *)malloc(nw * nh * 4);
        if (!resized) {
            break;
        }
        QCBlindRecoveryResizeRGBA(pixels, width, height, resized, nw, nh);
        CGImageRef scaled = QCWatermarkCreateImageFromPixels(resized, nw, nh, NULL);
        free(resized);
        if (!scaled) {
            continue;
        }
        QCBlindWatermarkResult *blindResult = QCWatermarkExtractFixedBlind(scaled);
        CGImageRelease(scaled);
        if (blindResult.valid) {
            result = QCWatermarkResultFromBlindResult(blindResult);
        }
    }
    free(pixels);
    return result;
}

/// 尝试按抗攻击盲水印（固定帧）与扩展自由水印顺序提取，供常规回退与大图路径复用。
/// 固定帧同时兼容旧版三通道与新版仅亮度紧凑模式；不超过约 420 万像素时保持原顺序：
/// 固定帧四方向旋转回退后再尝试扩展自由水印；
/// 更大的图片改为固定帧原方向 → 扩展自由水印原方向 → 固定帧四方向旋转回退（最多支持到 64,000,000 像素），
/// 避免未旋转的扩展水印大图先做三次昂贵的整图旋转，同时保留既有大图旋转固定帧的提取能力。
/// @param image 输入图像，不能为 NULL。
/// @return 命中返回结果对象；未命中返回 nil。
static QCWatermarkResult *QCWatermarkExtractBlindFallback(CGImageRef image) {
    if (QCWatermarkExtractCancelled()) {
        return nil;
    }
    double pixelCount = (double)CGImageGetWidth(image) * (double)CGImageGetHeight(image);
    QCBlindWatermarkResult *blindResult = QCWatermarkExtractFixedBlind(image);
    if (blindResult.valid) {
        return QCWatermarkResultFromBlindResult(blindResult);
    }
    if (pixelCount <= 4200000.0) {
        for (int turns = 1; turns < 4 && !blindResult.valid; turns++) {
            if (QCWatermarkExtractCancelled()) {
                return nil;
            }
            CGImageRef rotated = QCWatermarkCreateRotatedImage(image, turns);
            if (!rotated) {
                continue;
            }
            blindResult = QCWatermarkExtractFixedBlind(rotated);
            CGImageRelease(rotated);
        }
        if (blindResult.valid) {
            return QCWatermarkResultFromBlindResult(blindResult);
        }
        if (QCWatermarkExtractCancelled()) {
            return nil;
        }
        QCWatermarkResult *smallExtended = QCWatermarkExtractExtended(image);
        if (smallExtended) {
            return smallExtended;
        }
        return QCWatermarkExtractBlindScaleSearch(image);
    }
    if (QCWatermarkExtractCancelled()) {
        return nil;
    }
    QCWatermarkResult *extendedResult = QCWatermarkExtractExtended(image);
    if (extendedResult) {
        return extendedResult;
    }
    if (pixelCount <= 64000000.0) {
        for (int turns = 1; turns < 4 && !blindResult.valid; turns++) {
            if (QCWatermarkExtractCancelled()) {
                return nil;
            }
            CGImageRef rotated = QCWatermarkCreateRotatedImage(image, turns);
            if (!rotated) {
                continue;
            }
            blindResult = QCWatermarkExtractFixedBlind(rotated);
            CGImageRelease(rotated);
        }
        if (blindResult.valid) {
            return QCWatermarkResultFromBlindResult(blindResult);
        }
    }
    return QCWatermarkExtractBlindScaleSearch(image);
}

/// 提取主实现；时间预算/取消状态由 QCWatermarkExtractWithRunControl 注入当前线程。
static QCWatermarkResult *QCWatermarkExtractImpl(CGImageRef image, NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorNilImage, @"水印提取失败：输入图像为空。");
        }
        return nil;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCWatermarkValidateSize(width, height, QCWatermarkLegacyFrameBits, error)) {
        return nil;
    }
    // 超过 1600 万像素后，原标准 DCT 路径的旋转/缩放回退已因 350,000 分块预算自动跳过，
    // 此处改为逐条带读取完成原尺寸对齐提取，保持“标准 DCT 优先”的既有顺序并避免整图 RGBA 拷贝；
    // 标准 DCT 未命中后再走逐条带盲水印/扩展自由水印回退。
    double pixelCount = (double)width * (double)height;
    if (pixelCount > 16000000.0) {
        double bandConfidence = 0.0;
        NSUInteger bandBlocks = 0;
        NSString *bandText = QCWatermarkDecodeBanded(image, width, height, &bandConfidence, &bandBlocks);
        if (bandText) {
            NSUInteger bandPayloadBytes = [bandText lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
            NSUInteger bandFrameBits = (bandPayloadBytes <= (NSUInteger)QCWatermarkLegacyMaxPayloadBytes)
                ? (NSUInteger)QCWatermarkLegacyFrameBits
                : (NSUInteger)QCWatermarkFrameBits;
            return [[QCWatermarkResult alloc] initWithText:bandText
                                                confidence:bandConfidence
                                                blockCount:bandBlocks
                                                algorithm:QCWatermarkAlgorithmDCTDifferential
                                                frameBits:bandFrameBits
                                                 extended:NO];
        }
        if (QCWatermarkExtractCancelled()) {
            return nil;
        }
        QCWatermarkResult *blindOrExtended = QCWatermarkExtractBlindFallback(image);
        if (blindOrExtended) {
            return blindOrExtended;
        }
        if (QCWatermarkExtractCancelled()) {
            return nil;
        }
        if (error) {
            BOOL beyondBlindSize = width > 16384u || height > 16384u || pixelCount > 200000000.0;
            *error = QCWatermarkMakeError(QCWatermarkErrorNotDetected,
                                          beyondBlindSize
                                              ? @"水印提取失败：未检测到标准 DCT 水印，或图片尺寸超过抗攻击盲水印支持范围（单边 16384、总像素 2 亿）。"
                                              : @"水印提取失败：未检测到有效水印，或图片已被大幅裁剪、透视变形。");
        }
        return nil;
    }
    uint8_t *pixels = QCWatermarkCopyRGBAPixels(image, width, height, error);
    if (!pixels) {
        return nil;
    }

    // 1) 原尺寸对齐提取。
    double confidence = 0.0;
    NSUInteger totalBlocks = 0;
    NSString *foundText = QCWatermarkDecodePixels(pixels, width, height, &confidence, &totalBlocks);
    // 控制回退搜索的总分块处理预算，避免大尺寸非水印图片长时间占用后台线程。
    long long processedBlocks = (long long)(width / QCWatermarkBlockSize) * (long long)(height / QCWatermarkBlockSize);
    const long long blockBudget = QCWatermarkDCTBlockBudgetInternal;
    // 2) 0°/90°/180°/270° 四分旋转回退。
    if (!foundText) {
        for (int turns = 1; turns < 4 && !foundText; turns++) {
            long long candidateBlocks = (long long)(width / QCWatermarkBlockSize) *
                                        (long long)(height / QCWatermarkBlockSize);
            if (processedBlocks + candidateBlocks > blockBudget) {
                break;
            }
            if (QCWatermarkExtractCancelled()) {
                free(pixels);
                return nil;
            }
            size_t rotatedWidth = 0;
            size_t rotatedHeight = 0;
            uint8_t *rotated = QCWatermarkRotateRGBA(pixels, width, height, turns,
                                                      &rotatedWidth, &rotatedHeight);
            if (!rotated) {
                continue;
            }
            processedBlocks += candidateBlocks;
            foundText = QCWatermarkDecodePixels(rotated, rotatedWidth, rotatedHeight, &confidence, &totalBlocks);
            free(rotated);
        }
    }
    // 3) 等比缩放回退：按常用比例重采样后尝试四个方向，覆盖截图/转发造成的缩放。
    if (!foundText) {
        for (NSUInteger i = 0; i < QCWatermarkDCTFallbackScaleCountInternal && !foundText; i++) {
            size_t targetWidth = (size_t)llround((double)width * QCWatermarkDCTFallbackScalesInternal[i]);
            size_t targetHeight = (size_t)llround((double)height * QCWatermarkDCTFallbackScalesInternal[i]);
            if (targetWidth < QCWatermarkBlockSize * 16 || targetHeight < QCWatermarkBlockSize * 16 ||
                targetWidth > 8192 || targetHeight > 8192) {
                continue;
            }
            long long candidateBlocks = (long long)(targetWidth / QCWatermarkBlockSize) *
                                        (long long)(targetHeight / QCWatermarkBlockSize);
            if (processedBlocks + candidateBlocks > blockBudget) {
                break;
            }
            uint8_t *scaled = QCWatermarkResampleRGBA(pixels, width, height, targetWidth, targetHeight);
            if (!scaled) {
                continue;
            }
            for (int turns = 0; turns < 4 && !foundText; turns++) {
                if (processedBlocks + candidateBlocks > blockBudget) {
                    break;
                }
                if (QCWatermarkExtractCancelled()) {
                    free(scaled);
                    free(pixels);
                    return nil;
                }
                size_t rotatedWidth = 0;
                size_t rotatedHeight = 0;
                uint8_t *rotated = QCWatermarkRotateRGBA(scaled, targetWidth, targetHeight, turns,
                                                          &rotatedWidth, &rotatedHeight);
                if (!rotated) {
                    continue;
                }
                processedBlocks += candidateBlocks;
                foundText = QCWatermarkDecodePixels(rotated, rotatedWidth, rotatedHeight,
                                                    &confidence, &totalBlocks);
                free(rotated);
            }
            free(scaled);
        }
    }
    free(pixels);
    if (!foundText) {
        // 4) 抗攻击盲水印/扩展自由水印回退。
        if (QCWatermarkExtractCancelled()) {
            return nil;
        }
        QCWatermarkResult *blindOrExtended = QCWatermarkExtractBlindFallback(image);
        if (blindOrExtended) {
            return blindOrExtended;
        }
        if (QCWatermarkExtractCancelled()) {
            return nil;
        }
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorNotDetected,
                                          @"水印提取失败：未检测到有效水印，或图片已被大幅裁剪、透视变形。");
        }
        return nil;
    }
    NSUInteger payloadBytes = [foundText lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    NSUInteger frameBits = (payloadBytes <= (NSUInteger)QCWatermarkLegacyMaxPayloadBytes)
        ? (NSUInteger)QCWatermarkLegacyFrameBits
        : (NSUInteger)QCWatermarkFrameBits;
    return [[QCWatermarkResult alloc] initWithText:foundText
                                        confidence:confidence
                                        blockCount:totalBlocks
                                        algorithm:QCWatermarkAlgorithmDCTDifferential
                                        frameBits:frameBits
                                        extended:NO];
}

QCWatermarkResult *QCWatermarkExtract(CGImageRef image, NSError **error) {
    return QCWatermarkExtractWithRunControl(image, 0.0, nil, error);
}

QCWatermarkResult *QCWatermarkExtractWithRunControl(CGImageRef image,
                                                    CFAbsoluteTime deadline,
                                                    BOOL (^cancelCheck)(void),
                                                    NSError **error) {
    NSMutableDictionary<NSString *, id> *threadDict = [NSThread currentThread].threadDictionary;
    id previous = threadDict[QCWatermarkExtractRunStateKey];
    NSMutableDictionary *state = [NSMutableDictionary dictionary];
    if (deadline > 0.0) {
        state[@"deadline"] = @(deadline);
    }
    if (cancelCheck) {
        state[@"cancel"] = [cancelCheck copy];
    }
    threadDict[QCWatermarkExtractRunStateKey] = state;
    @try {
        return QCWatermarkExtractImpl(image, error);
    } @finally {
        if (previous) {
            threadDict[QCWatermarkExtractRunStateKey] = previous;
        } else {
            [threadDict removeObjectForKey:QCWatermarkExtractRunStateKey];
        }
    }
}

#pragma mark - 多层水印叠加与几何搜索入口

@implementation QCWatermarkLayer

+ (instancetype)layerWithPayload:(NSString *)payload algorithm:(QCWatermarkAlgorithm)algorithm {
    return [[self alloc] initWithPayload:payload algorithm:algorithm];
}

- (instancetype)initWithPayload:(NSString *)payload algorithm:(QCWatermarkAlgorithm)algorithm {
    self = [super init];
    if (self) {
        _payload = [payload copy] ?: @"";
        _algorithm = algorithm;
    }
    return self;
}

@end

/// 仅解码标准 DCT 层（不回落盲水印）：原尺寸对齐 + 0°/90°/180°/270° 四分旋转回退。
/// @param image 输入图像，不能为 NULL。
/// @return 命中返回 QCWatermarkResult；未命中返回 nil。
static QCWatermarkResult *QCWatermarkExtractDCTLayerOnly(CGImageRef image) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCWatermarkValidateSize(width, height, QCWatermarkLegacyFrameBits, NULL)) {
        return nil;
    }
    uint8_t *pixels = QCWatermarkCopyRGBAPixels(image, width, height, NULL);
    if (!pixels) {
        return nil;
    }
    double confidence = 0.0;
    NSUInteger totalBlocks = 0;
    NSString *foundText = QCWatermarkDecodePixels(pixels, width, height, &confidence, &totalBlocks);
    for (int turns = 1; turns < 4 && !foundText; turns++) {
        size_t rotatedWidth = 0;
        size_t rotatedHeight = 0;
        uint8_t *rotated = QCWatermarkRotateRGBA(pixels, width, height, turns,
                                                 &rotatedWidth, &rotatedHeight);
        if (!rotated) {
            continue;
        }
        foundText = QCWatermarkDecodePixels(rotated, rotatedWidth, rotatedHeight, &confidence, &totalBlocks);
        free(rotated);
    }
    free(pixels);
    if (!foundText) {
        return nil;
    }
    NSUInteger payloadBytes = [foundText lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    NSUInteger frameBits = (payloadBytes <= (NSUInteger)QCWatermarkLegacyMaxPayloadBytes)
        ? (NSUInteger)QCWatermarkLegacyFrameBits
        : (NSUInteger)QCWatermarkFrameBits;
    return [[QCWatermarkResult alloc] initWithText:foundText
                                        confidence:confidence
                                        blockCount:totalBlocks
                                        algorithm:QCWatermarkAlgorithmDCTDifferential
                                        frameBits:frameBits
                                        extended:NO];
}

CGImageRef QCWatermarkEmbedLayers(CGImageRef image,
                                  NSArray<QCWatermarkLayer *> *layers,
                                  NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorNilImage, @"水印生成失败：输入图像为空。");
        }
        return NULL;
    }
    if (layers.count == 0) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorInvalidArgument, @"水印生成失败：至少需要指定一层水印。");
        }
        return NULL;
    }
    NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
    for (QCWatermarkLayer *layer in layers) {
        if (layer.algorithm != QCWatermarkAlgorithmDCTDifferential &&
            layer.algorithm != QCWatermarkAlgorithmBlindDWT) {
            if (error) {
                *error = QCWatermarkMakeError(QCWatermarkErrorInvalidArgument,
                                              [NSString stringWithFormat:@"水印生成失败：不支持的水印层算法 %ld。",
                                               (long)layer.algorithm]);
            }
            return NULL;
        }
        NSNumber *key = @((NSInteger)layer.algorithm);
        if ([seen containsObject:key]) {
            if (error) {
                *error = QCWatermarkMakeError(QCWatermarkErrorInvalidArgument,
                                              @"水印生成失败：同一算法叠加多层会互相覆盖，仅支持 DCT 层与盲水印层各一层。");
            }
            return NULL;
        }
        [seen addObject:key];
    }
    CGImageRef current = CGImageRetain(image);
    for (QCWatermarkLayer *layer in layers) {
        QCWatermarkOptions opts = QCWatermarkOptionsDefault();
        opts.algorithm = layer.algorithm;
        opts.strength = 24.0;
        NSError *layerError = nil;
        CGImageRef next = QCWatermarkEmbedImage(current, layer.payload, &opts, &layerError);
        CGImageRelease(current);
        if (!next) {
            if (error) {
                *error = layerError;
            }
            return NULL;
        }
        current = next;
    }
    return current;
}

NSArray<QCWatermarkResult *> *QCWatermarkExtractLayers(CGImageRef image, NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorNilImage, @"水印提取失败：输入图像为空。");
        }
        return nil;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCWatermarkValidateSize(width, height, QCWatermarkLegacyFrameBits, error)) {
        return nil;
    }
    NSMutableArray<QCWatermarkResult *> *results = [NSMutableArray array];
    QCWatermarkResult *dctResult = QCWatermarkExtractDCTLayerOnly(image);
    if (dctResult) {
        [results addObject:dctResult];
    }
    QCBlindWatermarkOptions blindOptions = QCBlindWatermarkOptionsDefault();
    QCBlindWatermarkResult *blindResult = QCBlindWatermarkExtractWithGains(image, &blindOptions, YES, NULL);
    if (blindResult) {
        QCWatermarkResult *converted = QCWatermarkResultFromBlindResult(blindResult);
        if (converted) {
            [results addObject:converted];
        }
    }
    return [results copy];
}

QCWatermarkResult *QCWatermarkExtractWithGeometrySearch(CGImageRef image,
                                                        NSTimeInterval timeoutSeconds,
                                                        NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCWatermarkMakeError(QCWatermarkErrorNilImage, @"水印提取失败：输入图像为空。");
        }
        return nil;
    }
    QCWatermarkResult *direct = QCWatermarkExtract(image, NULL);
    if (direct) {
        return direct;
    }
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    CFAbsoluteTime deadline = timeoutSeconds > 0.0 ? start + timeoutSeconds : 0.0;
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    CGSize outputSize = CGSizeMake((CGFloat)width, (CGFloat)height);
    // 1) 小角度旋转：±0.5°..±5°，由小到大交替尝试。
    for (int k = 1; k <= 10; k++) {
        double angleMagnitude = (double)k * 0.5;
        for (int signIndex = 0; signIndex < 2; signIndex++) {
            if (deadline > 0.0 && CFAbsoluteTimeGetCurrent() >= deadline) {
                if (error) {
                    *error = [NSError errorWithDomain:QCBlindWatermarkRecoveryErrorDomain
                                                 code:QCBlindWatermarkRecoveryErrorTimeout
                                             userInfo:@{NSLocalizedDescriptionKey: @"水印提取失败：几何搜索超时。"}];
                }
                return nil;
            }
            double angle = signIndex == 0 ? angleMagnitude : -angleMagnitude;
            NSError *rotationError = nil;
            CGImageRef rotated = QCBlindWatermarkRecoverRotation(image, angle, outputSize, &rotationError);
            if (!rotated) {
                continue;
            }
            QCWatermarkResult *result = QCWatermarkExtract(rotated, NULL);
            CGImageRelease(rotated);
            if (result) {
                return result;
            }
        }
    }
    // 2) 无原图裁剪/留白/旋转感知自动恢复。
    NSTimeInterval remaining = 3.0;
    if (timeoutSeconds > 0.0) {
        remaining = deadline - CFAbsoluteTimeGetCurrent();
        if (remaining <= 0.0) {
            if (error) {
                *error = [NSError errorWithDomain:QCBlindWatermarkRecoveryErrorDomain
                                             code:QCBlindWatermarkRecoveryErrorTimeout
                                         userInfo:@{NSLocalizedDescriptionKey: @"水印提取失败：几何搜索超时。"}];
            }
            return nil;
        }
    }
    QCWatermarkResult *cropResult = QCBlindWatermarkExtractCropAutoRotationAwareWithTimeout(image, remaining, NULL);
    if (cropResult) {
        return cropResult;
    }
    if (error) {
        *error = QCWatermarkMakeError(QCWatermarkErrorNotDetected,
                                      @"水印提取失败：未检测到有效水印，或图片已被大幅裁剪、透视变形。");
    }
    return nil;
}
