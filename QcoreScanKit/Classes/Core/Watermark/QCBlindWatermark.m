//
//  QCBlindWatermark.m
//  QcoreScanKit
//
//  抗攻击盲水印（Haar DWT + 4×4 DCT + SVD 奇异值量化）实现，接口自包含，不依赖外部库。
//  算法结构对应 blind_watermark（MIT License，https://github.com/guofei9987/blind_watermark）：
//  1. 将 RGBA 图片转为 YUV 三通道平面，奇数宽高在右侧/下侧补 0 到偶数；
//  2. 每通道做 Haar DWT，仅在近似子带 cA 上按 4×4 分块；
//  3. 每块做 4×4 DCT，按 passwordImage 生成 16 元素置换打乱系数；
//  4. 对 4×4 块做 SVD，按 d1 / d2 量化修改第一、第二奇异值，再逆 SVD / 逆置换 / IDCT；
//  5. cA 的变化量按 1/2 叠加回对应四个像素（只改近似子带，细节子带不变）；
//  6. 提取端对所有块、三通道的奇异值余数投票，按 watermark 密码逆置乱后阈值判决并校验 CRC。
//  水印帧格式与 QCWatermark 保持一致（magic 0x51 0x57、version 1/2、CRC16-CCITT），
//  因此 256-bit 兼容帧和 512-bit 扩容帧都能被统一提取并受 58 字节容量约束。
//

#import "QCBlindWatermark.h"
#import "QCBlindWatermarkInternal.h"
#import "QCCarrierRender.h"
#import "QCBlindNumericCore.h"
#import "QCWatermarkReedSolomon.h"
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

// 锁定浮点收缩策略：禁止编译器把 a+b*c 合并为 FMA（会改变末位舍入，破坏与 Python 端逐字节一致）。
// 与黄金样本 SHA-256 门禁配套；任何情况下不得改为 fast/on。
#pragma clang fp contract(off)

NSErrorDomain const QCBlindWatermarkErrorDomain = @"com.qcore.blindwatermark.error";

enum {
    QCBlindBlockSize = 4,
    QCBlindLegacyFrameBits = 256,
    QCBlindLegacyFrameBytes = 32,
    QCBlindLegacyPayloadBytes = 26,
    QCBlindFrameBits = 512,
    QCBlindFrameBytes = 64,
    QCBlindPayloadBytes = 58,
    // v3 帧级纠错：64 字节 = 48 字节数据（4 字节头 + 最多 44 字节载荷）+ 16 字节 RS 校验（纠 ≤8 字节错）。
    QCBlindEccFrameBytes = 64,
    QCBlindEccDataBytes = 48,
    QCBlindEccParityBytes = 16,
    QCBlindEccMaxPayloadBytes = 44,
    QCBlindHeaderBytes = 4,
    QCBlindChannelCount = 3,
    QCBlindJacobiMaxSweeps = 20,
    // 与盲水印攻击模拟、裁剪恢复模块保持一致：允许单边最大 16384、总像素不超过 2 亿（覆盖 4800 万像素照片）。
    QCBlindImageMaxSide = 16384,
    QCBlindImageMaxPixels = 200000000,
};

static const uint8_t QCBlindMagic0 = 0x51;
static const uint8_t QCBlindMagic1 = 0x57;
static const uint8_t QCBlindVersionLegacy = 1;
static const uint8_t QCBlindVersion = 2;
static const uint8_t QCBlindVersionEcc = 3;

/// 饱和块余量压缩常量（saturationHeadroom）：通道值 < Low 或 > High 的 8×8 瓦片向 128 收缩到 Scale 倍。
/// 与 Python blind.BLIND_SATURATION_HEADROOM_* 对齐。
static const double QCBlindSaturationHeadroomLow = 16.0;
static const double QCBlindSaturationHeadroomHigh = 239.0;
static const double QCBlindSaturationHeadroomScale = 0.95;

/// 高光余量软拐点常量（highlightHeadroom）：通道值 > Threshold 时按 Threshold + (v - Threshold) * Scale 压缩。
/// 与 Python blind.BLIND_HIGHLIGHT_HEADROOM_* 对齐。
static const double QCBlindHighlightHeadroomThreshold = 200.0;
static const double QCBlindHighlightHeadroomScale = 0.10;

/// 高光余量软拐点：就地压缩 8×8 瓦片三个通道中超过阈值的高光值，为提亮类攻击留出不被 255 截断的余量。
/// 与 Python _apply_highlight_headroom 对齐。
/// @param channels 3 通道 8×8 瓦片值（float，YUV 空间），就地修改。
static void QCBlindApplyHighlightHeadroom(float channels[QCBlindChannelCount][8][8]) {
    for (int c = 0; c < QCBlindChannelCount; c++) {
        for (int ty = 0; ty < 8; ty++) {
            for (int tx = 0; tx < 8; tx++) {
                double v = (double)channels[c][ty][tx];
                if (v > QCBlindHighlightHeadroomThreshold) {
                    channels[c][ty][tx] = (float)(QCBlindHighlightHeadroomThreshold +
                                                  (v - QCBlindHighlightHeadroomThreshold) * QCBlindHighlightHeadroomScale);
                }
            }
        }
    }
}

/// 饱和块余量压缩：就地修改 8×8 瓦片的三个通道。
/// 对任一通道 min < Low 或 max > High 的瓦片，将该通道全部值按 128 + (v - 128) * Scale 收缩（float 舍入），
/// 为嵌入留出不被 0/255 截断的余量。与 Python _apply_saturation_headroom 对齐。
/// @param channels 3 通道 8×8 瓦片值（float，YUV 空间），就地修改。
static void QCBlindApplySaturationHeadroom(float channels[QCBlindChannelCount][8][8]) {
    for (int c = 0; c < QCBlindChannelCount; c++) {
        double mn = (double)channels[c][0][0];
        double mx = mn;
        for (int ty = 0; ty < 8; ty++) {
            for (int tx = 0; tx < 8; tx++) {
                double v = (double)channels[c][ty][tx];
                if (v < mn) {
                    mn = v;
                }
                if (v > mx) {
                    mx = v;
                }
            }
        }
        if (mn < QCBlindSaturationHeadroomLow || mx > QCBlindSaturationHeadroomHigh) {
            for (int ty = 0; ty < 8; ty++) {
                for (int tx = 0; tx < 8; tx++) {
                    channels[c][ty][tx] = (float)(128.0 + ((double)channels[c][ty][tx] - 128.0) * QCBlindSaturationHeadroomScale);
                }
            }
        }
    }
}

/// 4×4 DCT-II 正交基矩阵，初始化后只读。
static double gQCBlindDCTBasis[4][4];

@interface QCBlindWatermarkResult ()
@property (nonatomic, readwrite, copy) NSData *payloadData;
@property (nonatomic, readwrite, copy, nullable) NSString *text;
@property (nonatomic, readwrite) BOOL valid;
@property (nonatomic, readwrite) double confidence;
@property (nonatomic, readwrite) NSUInteger blockCount;
@property (nonatomic, readwrite) NSUInteger frameBits;
/// 内部初始化提取结果。
/// @param payloadData 校验通过的 payload 数据。
/// @param frameBits 命中的帧比特数。
/// @param blockCount 参与投票的三通道分块总数。
/// @param confidence 提取置信度。
/// @return 返回初始化后的结果对象。
- (instancetype)initWithPayloadData:(NSData *)payloadData
                          frameBits:(NSUInteger)frameBits
                         blockCount:(NSUInteger)blockCount
                         confidence:(double)confidence;
@end

@interface QCBlindWatermarkRawResult ()
@property (nonatomic, readwrite, copy) NSArray<NSNumber *> *averages;
@property (nonatomic, readwrite, copy, nullable) NSArray<NSNumber *> *weightedAverages;
@property (nonatomic, readwrite, copy) NSData *bits;
@property (nonatomic, readwrite, copy) NSData *byteData;
@property (nonatomic, readwrite, copy, nullable) NSString *text;
@property (nonatomic, readwrite) NSUInteger bitCount;
@property (nonatomic, readwrite) double confidence;
@property (nonatomic, readwrite) NSUInteger blockCount;
/// 内部初始化自由水印提取结果。
/// @param averages 解密后的比特投票平均值数组。
/// @param bits 判决后的比特数组。
/// @param byteData 按字节打包的数据。
/// @param text UTF-8 解码文本，可为 nil。
/// @param confidence 置信度。
/// @param blockCount 三通道投票分块总数。
/// @return 返回初始化后的结果对象。
- (instancetype)initWithAverages:(NSArray<NSNumber *> *)averages
                            bits:(NSData *)bits
                        byteData:(NSData *)byteData
                            text:(nullable NSString *)text
                      confidence:(double)confidence
                      blockCount:(NSUInteger)blockCount;
@end

#pragma mark - 错误与选项

/// 构造盲水印模块错误。
/// @param code 错误码。
/// @param message 面向用户的中文错误描述。
/// @return 返回 NSError 对象。
static NSError *QCBlindMakeError(QCBlindWatermarkErrorCode code, NSString *message) {
    return [NSError errorWithDomain:QCBlindWatermarkErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"盲水印处理失败"}];
}

/// 校验并解析选项；未传时回退默认值。
/// @param opts 调用方选项，可为 NULL。
/// @param out 接收解析后的选项，不能为 NULL。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 参数合法返回 YES，否则返回 NO。
static BOOL QCBlindResolveOptions(const QCBlindWatermarkOptions *opts,
                                  QCBlindWatermarkOptions *out,
                                  NSError **error) {
    QCBlindWatermarkOptions resolved = opts ? *opts : QCBlindWatermarkOptionsDefault();
    if (!isfinite(resolved.d1) || resolved.d1 < 8.0 || resolved.d1 > 128.0) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"盲水印选项非法：d1 需在 8..128。");
        }
        return NO;
    }
    if (!isfinite(resolved.d2) || resolved.d2 < 0.0 || resolved.d2 > 64.0) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"盲水印选项非法：d2 需在 0..64。");
        }
        return NO;
    }
    *out = resolved;
    return YES;
}

#pragma mark - 水印帧编解码

/// 计算 CRC16-CCITT（多项式 0x1021，初值 0xFFFF）。
/// @param bytes 输入字节数组。
/// @param length 输入字节数。
/// @return 返回 16 位校验值。
static uint16_t QCBlindCRC16(const uint8_t *bytes, size_t length) {
    uint16_t crc = 0xFFFF;
    for (size_t i = 0; i < length; i++) {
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

/// 将字节数组按 MSB-first 展开为比特数组。
/// @param frame 帧字节数组。
/// @param frameBytes 帧字节数。
/// @param outBits 接收比特值 0/1，长度至少为 frameBytes * 8。
static void QCBlindFrameToBits(const uint8_t *frame, int frameBytes, uint8_t *outBits) {
    for (int i = 0; i < frameBytes * 8; i++) {
        outBits[i] = (uint8_t)((frame[i / 8] >> (7 - (i % 8))) & 1);
    }
}

/// 将水印数据封装为 256-bit 兼容帧或 512-bit 扩容帧。
/// @param payload 水印数据，长度 1..58 字节。
/// @param outFrame 接收 32 或 64 字节帧。
/// @param outFrameBits 接收帧比特数（256 或 512）。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 封装成功返回 YES，否则返回 NO。
static BOOL QCBlindBuildFrame(NSData *payload,
                              uint8_t outFrame[QCBlindFrameBytes],
                              int *outFrameBits,
                              BOOL frameEcc,
                              NSError **error) {
    if (!payload || payload.length == 0) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidPayload,
                                      @"盲水印生成失败：载荷不能为空。");
        }
        return NO;
    }
    if (frameEcc) {
        if (payload.length > (NSUInteger)QCBlindEccMaxPayloadBytes) {
            if (error) {
                *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidPayload,
                                          [NSString stringWithFormat:@"盲水印生成失败：开启帧纠错时载荷不能超过 %d 字节（UTF-8 编码后）。",
                                           QCBlindEccMaxPayloadBytes]);
            }
            return NO;
        }
        memset(outFrame, 0, (size_t)QCBlindEccFrameBytes);
        outFrame[0] = QCBlindMagic0;
        outFrame[1] = QCBlindMagic1;
        outFrame[2] = QCBlindVersionEcc;
        outFrame[3] = (uint8_t)payload.length;
        memcpy(outFrame + QCBlindHeaderBytes, payload.bytes, payload.length);
        QCReedSolomonEncodeBlock(outFrame,
                                 (size_t)QCBlindEccDataBytes,
                                 outFrame + QCBlindEccDataBytes,
                                 (size_t)QCBlindEccParityBytes);
        *outFrameBits = QCBlindFrameBits;
        return YES;
    }
    if (payload.length > (NSUInteger)QCBlindPayloadBytes) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidPayload,
                                      @"盲水印生成失败：载荷不能超过 58 字节（UTF-8 编码后）。");
        }
        return NO;
    }
    BOOL legacy = payload.length <= (NSUInteger)QCBlindLegacyPayloadBytes;
    int frameBytes = legacy ? QCBlindLegacyFrameBytes : QCBlindFrameBytes;
    int frameBits = legacy ? QCBlindLegacyFrameBits : QCBlindFrameBits;
    int crcIndex = frameBytes - 2;
    memset(outFrame, 0, (size_t)frameBytes);
    outFrame[0] = QCBlindMagic0;
    outFrame[1] = QCBlindMagic1;
    outFrame[2] = legacy ? QCBlindVersionLegacy : QCBlindVersion;
    outFrame[3] = (uint8_t)payload.length;
    memcpy(outFrame + QCBlindHeaderBytes, payload.bytes, payload.length);
    uint16_t crc = QCBlindCRC16(outFrame, (size_t)crcIndex);
    outFrame[crcIndex] = (uint8_t)((crc >> 8) & 0xFF);
    outFrame[crcIndex + 1] = (uint8_t)(crc & 0xFF);
    *outFrameBits = frameBits;
    return YES;
}

/// 解析 v3 帧：先对 48 字节数据做 RS 纠错（至多 8 字节错），再校验帧头、版本与长度。
/// @param frame 至少 64 字节的候选帧。
/// @return 校验通过返回 payload 数据；否则返回 nil。
static NSData *QCBlindParseEccFrame(const uint8_t *frame) {
    if (!frame) {
        return nil;
    }
    uint8_t data[QCBlindEccDataBytes];
    memcpy(data, frame, sizeof(data));
    if (!QCReedSolomonDecodeBlock(data,
                                  (size_t)QCBlindEccDataBytes,
                                  frame + QCBlindEccDataBytes,
                                  (size_t)QCBlindEccParityBytes)) {
        return nil;
    }
    if (data[0] != QCBlindMagic0 || data[1] != QCBlindMagic1 || data[2] != QCBlindVersionEcc) {
        return nil;
    }
    NSUInteger length = data[3];
    if (length == 0 || length > (NSUInteger)QCBlindEccMaxPayloadBytes) {
        return nil;
    }
    return [NSData dataWithBytes:data + QCBlindHeaderBytes length:length];
}

/// 校验帧头、版本、长度与 CRC 并提取 payload（v1 256-bit / v2 512-bit）；512-bit 帧严格校验失败后再尝试 v3 RS 纠错帧。
/// @param frame 帧字节数组。
/// @param frameBytes 帧字节数（32 或 64）。
/// @return 校验通过返回 payload 数据；否则返回 nil。
static NSData *QCBlindParseFrame(const uint8_t *frame, int frameBytes) {
    NSData *strict = nil;
    if (frame && (frameBytes == QCBlindLegacyFrameBytes || frameBytes == QCBlindFrameBytes)) {
        uint8_t legacyVersion = (frameBytes == QCBlindLegacyFrameBytes) ? QCBlindVersionLegacy : QCBlindVersion;
        NSUInteger maxPayload = (frameBytes == QCBlindLegacyFrameBytes)
            ? (NSUInteger)QCBlindLegacyPayloadBytes
            : (NSUInteger)QCBlindPayloadBytes;
        NSUInteger length = frame[3];
        int crcIndex = frameBytes - 2;
        uint16_t expected = (uint16_t)(((uint16_t)frame[crcIndex] << 8) | frame[crcIndex + 1]);
        if (frame[0] == QCBlindMagic0 && frame[1] == QCBlindMagic1 && frame[2] == legacyVersion &&
            length > 0 && length <= maxPayload && QCBlindCRC16(frame, (size_t)crcIndex) == expected) {
            strict = [NSData dataWithBytes:frame + QCBlindHeaderBytes length:length];
        }
    }
    if (strict) {
        return strict;
    }
    if (frameBytes == QCBlindEccFrameBytes) {
        return QCBlindParseEccFrame(frame);
    }
    return nil;
}


#pragma mark - 数学工具

/// 将浮点值四舍五入并限制在 0..255。
/// @param value 输入浮点值。
/// @return 返回 0..255 的字节值。
static uint8_t QCBlindClampPixel(double value) {
    if (!isfinite(value)) {
        return 0;
    }
    double rounded = value + (value >= 0.0 ? 0.5 : -0.5);
    if (rounded <= 0.0) {
        return 0;
    }
    if (rounded >= 255.0) {
        return 255;
    }
    return (uint8_t)rounded;
}

/// 初始化 4×4 DCT-II 正交基矩阵（基计算复用共享数值内核 QCBlindNumericCore.h）。
static void QCBlindInitDCT(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        QCBlindCoreInitDCTBasis(gQCBlindDCTBasis);
    });
}

/// 对 4×4 矩阵做正交 DCT-II：coef = C * block * C^T（共享内核 QCBlindCoreDCTForward）。
static void QCBlindDCTForward(const double block[4][4], double coef[4][4]) {
    QCBlindCoreDCTForward(gQCBlindDCTBasis, block, coef);
}

/// 对 4×4 频域系数做逆 DCT：block = C^T * coef * C（共享内核 QCBlindCoreDCTInverse）。
static void QCBlindDCTInverse(const double coef[4][4], double block[4][4]) {
    QCBlindCoreDCTInverse(gQCBlindDCTBasis, coef, block);
}

/// 计算 4 维向量的点积（共享内核 QCBlindCoreDot4）。
static double QCBlindDot4(const double a[4], const double b[4]) {
    return QCBlindCoreDot4(a, b);
}

/// 计算 4 维向量范数（共享内核 QCBlindCoreNorm4）。
static double QCBlindNorm4(const double v[4]) {
    return QCBlindCoreNorm4(v);
}

/// 从标准基中选出与已有基向量正交的一个单位向量（共享内核 QCBlindCoreFindOrthonormalColumn）。
static BOOL QCBlindFindOrthonormalColumn(const double existing[4][4], int existingCount, double out[4]) {
    return QCBlindCoreFindOrthonormalColumn(existing, existingCount, out) ? YES : NO;
}

/// 对 4×4 矩阵做单边 Jacobi SVD（共享内核 QCBlindCoreSVD，奇异值降序）。
static void QCBlindSVD(const double input[4][4],
                       double outU[4][4],
                       double outSigma[4],
                       double outV[4][4]) {
    QCBlindCoreSVD(input, outU, outSigma, outV);
}

/// 仅计算 4×4 矩阵奇异值（共享内核 QCBlindCoreSingularValues4x4，与完整 SVD 逐位一致）。
static void QCBlindSingularValues4x4(const double input[4][4],
                                     double outSigma[4]) {
    QCBlindCoreSingularValues4x4(input, outSigma);
}

/// 确定性 64 位整数哈希（splitmix64 变体），用于生成跨进程稳定的置换。
/// @param x 输入整数值。
/// @return 返回混合后的 64 位值。
static uint64_t QCBlindMix64(uint64_t x) {
    x += 0x9E3779B97F4A7C15ULL;
    x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ULL;
    x = (x ^ (x >> 27)) * 0x94D049BB133111EBULL;
    return x ^ (x >> 31);
}

/// 推进确定性伪随机状态并返回下一个 64 位值。
/// @param state 状态指针，不能为 NULL。
/// @return 返回下一个伪随机值。
static uint64_t QCBlindNextRandom(uint64_t *state) {
    *state = QCBlindMix64(*state + 0x9E3779B97F4A7C15ULL);
    return *state;
}

/// 按密码与分块序号生成 16 个元素的 Fisher-Yates 置换。
/// @param passwordImage 图像块置乱密码。
/// @param blockIndex 分块序号。
/// @param outPerm 接收 16 个原始下标，满足 shuffled[k] = original[outPerm[k]]。
static void QCBlindBuildBlockPermutation(uint32_t passwordImage, int blockIndex, int outPerm[16]) {
    for (int i = 0; i < 16; i++) {
        outPerm[i] = i;
    }
    uint64_t state = ((uint64_t)passwordImage << 32) ^
                     ((uint64_t)(uint32_t)blockIndex * 0x9E3779B97F4A7C15ULL) ^
                     0x51B10C4D3E2A7F19ULL;
    state = QCBlindMix64(state);
    for (int i = 15; i > 0; i--) {
        uint32_t j = (uint32_t)(QCBlindNextRandom(&state) % (uint64_t)(i + 1));
        int tmp = outPerm[i];
        outPerm[i] = outPerm[j];
        outPerm[j] = tmp;
    }
}

/// 按密码与帧比特数生成水印比特置换。
/// @param passwordWatermark 水印比特置乱密码。
/// @param frameBits 帧比特数（256 或 512）。
/// @param outPerm 接收 frameBits 个下标，满足 shuffledBits[i] = originalBits[outPerm[i]]。
static void QCBlindBuildWatermarkPermutation(uint32_t passwordWatermark, int frameBits, int *outPerm) {
    for (int i = 0; i < frameBits; i++) {
        outPerm[i] = i;
    }
    uint64_t state = ((uint64_t)passwordWatermark << 32) ^
                     (uint64_t)(uint32_t)frameBits ^
                     0x2C7A5E13D9B4F081ULL;
    state = QCBlindMix64(state);
    for (int i = frameBits - 1; i > 0; i--) {
        uint32_t j = (uint32_t)(QCBlindNextRandom(&state) % (uint64_t)(i + 1));
        int tmp = outPerm[i];
        outPerm[i] = outPerm[j];
        outPerm[j] = tmp;
    }
}

/// 计算两个正整数的最大公约数。
/// @param a 第一个正整数。
/// @param b 第二个正整数。
/// @return 返回最大公约数。
static uint32_t QCBlindGCD(uint32_t a, uint32_t b) {
    while (b != 0u) {
        uint32_t t = a % b;
        a = b;
        b = t;
    }
    return a;
}

/// 由图像密码与任意比特数推导块序号到比特下标的仿射映射系数。
/// 乘数与比特数互质，保证所有比特下标都能被覆盖；帧比特数（256/512）为 2 的幂时与旧实现完全一致。
/// @param opts 已校验的盲水印选项（使用 passwordImage）。
/// @param bitCount 水印比特数，必须大于 0。
/// @param outMultiplier 接收与 bitCount 互质的乘数。
/// @param outOffset 接收偏移量。
static void QCBlindPrepareBitMappingForCount(const QCBlindWatermarkOptions *opts,
                                             int bitCount,
                                             uint32_t *outMultiplier,
                                             uint32_t *outOffset) {
    uint32_t count = (uint32_t)bitCount;
    uint32_t offset = ((uint32_t)opts->passwordImage * 131u) % count;
    uint32_t start = ((uint32_t)opts->passwordImage * 2u + 1u) % count;
    if (start == 0u) {
        start = 1u;
    }
    uint32_t multiplier = 1u;
    for (uint32_t step = 0u; step < count; step++) {
        uint32_t candidate = (start + step) % count;
        if (candidate == 0u) {
            continue;
        }
        if (QCBlindGCD(candidate, count) == 1u) {
            multiplier = candidate;
            break;
        }
    }
    *outMultiplier = multiplier;
    *outOffset = offset;
}

/// 计算指定分块序号对应的比特下标（适用于任意 bitCount）。
/// @param blockIndex 分块序号。
/// @param multiplier 与 bitCount 互质的映射乘数。
/// @param offset 映射偏移。
/// @param bitCount 水印比特数。
/// @return 返回 0..bitCount-1 的比特下标。
static int QCBlindBitIndexForBlockCount(int blockIndex,
                                        uint32_t multiplier,
                                        uint32_t offset,
                                        int bitCount) {
    uint64_t value = (uint64_t)(uint32_t)blockIndex * (uint64_t)multiplier + (uint64_t)offset;
    return (int)(value % (uint64_t)(uint32_t)bitCount);
}

/// 由图像密码与帧比特数推导块序号到比特下标的仿射映射系数。
/// @param opts 已校验的盲水印选项（使用 passwordImage）。
/// @param frameBits 帧比特数（256 或 512）。
/// @param outMultiplier 接收奇数乘数。
/// @param outOffset 接收偏移量。
static void QCBlindPrepareBitMapping(const QCBlindWatermarkOptions *opts,
                                     int frameBits,
                                     uint32_t *outMultiplier,
                                     uint32_t *outOffset) {
    QCBlindPrepareBitMappingForCount(opts, frameBits, outMultiplier, outOffset);
}

/// 计算指定分块序号对应的比特下标（适用于 2 的幂帧比特数）。
/// @param blockIndex 分块序号。
/// @param multiplier 映射乘数。
/// @param offset 映射偏移。
/// @param frameBits 帧比特数。
/// @return 返回 0..frameBits-1 的比特下标。
static int QCBlindBitIndexForBlock(int blockIndex,
                                   uint32_t multiplier,
                                   uint32_t offset,
                                   int frameBits) {
    return QCBlindBitIndexForBlockCount(blockIndex, multiplier, offset, frameBits);
}

/// 按置换重排 4×4 矩阵：shuffled[k] = original[perm[k]]。
/// @param input 输入 4×4 矩阵。
/// @param perm 16 元素置换数组。
/// @param output 接收打乱后的 4×4 矩阵。
static void QCBlindPermuteBlock(const double input[4][4], const int perm[16], double output[4][4]) {
    double flat[16];
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            flat[r * 4 + c] = input[r][c];
        }
    }
    for (int k = 0; k < 16; k++) {
        output[k / 4][k % 4] = flat[perm[k]];
    }
}

/// 按置换反向恢复 4×4 矩阵：original[perm[k]] = shuffled[k]。
/// @param input 输入打乱后的 4×4 矩阵。
/// @param perm 16 元素置换数组。
/// @param output 接收恢复后的 4×4 矩阵。
static void QCBlindInversePermuteBlock(const double input[4][4], const int perm[16], double output[4][4]) {
    double flat[16];
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            flat[r * 4 + c] = input[r][c];
        }
    }
    for (int k = 0; k < 16; k++) {
        int dst = perm[k];
        output[dst / 4][dst % 4] = flat[k];
    }
}

/// 按量化步长将奇异值调制到 bit 对应的余数：bit 0 靠近 0.25*d，bit 1 靠近 0.75*d。
/// @param sigma 原始奇异值。
/// @param d 量化步长，需大于 0。
/// @param bit 水印比特（0 或 1）。
/// @return 返回调制后的奇异值。
static double QCBlindQuantizeSigma(double sigma, double d, int bit) {
    double base = floor(sigma / d);
    return (base + 0.25 + 0.5 * (double)(bit & 1)) * d;
}

/// 盲水印条带嵌入分片并行开关（声明见 QCBlindWatermarkInternal.h，默认开启，可置 NO 串行回退）。
BOOL QCBlindEmbedParallelEnabledInternal = YES;

/// 可见性优化量化判决安全余量（声明见 QCBlindWatermarkInternal.h，与 Python 端对齐）。
const double QCBlindVisibilityDecisionMarginInternal = 0.08;
/// P5 纹理块可见性优化判决余量（textureVisibility 开启时 detail>=4 的块使用）。
/// 纹理区 PSNR 提升但噪声容限低于居中量化，强攻击下可能退化；默认关闭。
/// 与 Python blind.BLIND_VISIBILITY_TEXTURE_DECISION_MARGIN 对齐。
const double QCBlindVisibilityTextureDecisionMarginInternal = 0.15;
/// 软投票回退阈值序列（声明见 QCBlindWatermarkInternal.h，与 Python 端逐项对齐）。
const double QCBlindDecodeFallbackThresholdsInternal[] = {0.45, 0.55, 0.4, 0.6, 0.35, 0.65};
const NSUInteger QCBlindDecodeFallbackThresholdCountInternal =
    sizeof(QCBlindDecodeFallbackThresholdsInternal) / sizeof(QCBlindDecodeFallbackThresholdsInternal[0]);

/// 可见性优化量化：已位于正确安全区间时保持奇异值不变，否则对齐到当前量化周期内 0.5±margin 的安全边界。
/// 判定分支和常量与 Python 端 `_quantize_sigma_visibility` 一致；仅对齐周期内边界，不跨量化周期 wrap。
/// @param sigma 原始奇异值。
/// @param d 量化步长，需大于 0。
/// @param bit 目标比特（0 或 1）。
/// @return 返回对齐后的奇异值；margin=0.08 与 Python 端 BLIND_VISIBILITY_DECISION_MARGIN 对齐。
static double QCBlindQuantizeSigmaVisibility(double sigma, double d, int bit, double margin) {
    double base = floor(sigma / d);
    double rem = sigma / d - base;
    if (bit & 1) {
        if (rem >= 0.5 + margin) {
            return sigma;
        }
        return (base + 0.5 + margin) * d;
    }
    if (rem <= 0.5 - margin) {
        return sigma;
    }
    return (base + 0.5 - margin) * d;
}

/// 计算 4×4 近似子带相邻系数平均绝对差，用于判断是否属于低细节平滑块；公式和阈值与 Python 端一致（浮点归约顺序可能不同）。
/// @param block 输入 4×4 cA 系数。
/// @return 返回 x/y 相邻差均值的平均值。
static double QCBlindBlockDetailForVisibility(const double block[4][4]) {
    double sumX = 0.0;
    double sumY = 0.0;
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 3; c++) {
            sumX += fabs(block[r][c + 1] - block[r][c]);
        }
    }
    for (int c = 0; c < 4; c++) {
        for (int r = 0; r < 3; r++) {
            sumY += fabs(block[r + 1][c] - block[r][c]);
        }
    }
    double dx = sumX / 12.0;
    double dy = sumY / 12.0;
    return (dx + dy) * 0.5;
}

/// 从奇异值提取归一化余数：bit 0 接近 0.25，bit 1 接近 0.75。
/// @param sigma 提取到的奇异值。
/// @param d 量化步长，需大于 0。
/// @return 返回 [0,1) 范围内的余数。
static double QCBlindDemodulateSigma(double sigma, double d) {
    double q = sigma / d;
    double rem = q - floor(q);
    if (rem < 0.0) {
        rem += 1.0;
    }
    if (rem >= 1.0) {
        rem -= 1.0;
    }
    return rem;
}

#pragma mark - 图像与像素工具

/// 校验盲水印输入/输出图像尺寸是否在支持范围内。
/// @param width 图像宽度（像素）。
/// @param height 图像高度（像素）。
/// @return 宽高均大于 0、单边不超过 16384 且总像素不超过 200,000,000 时返回 YES。
static BOOL QCBlindImageSizeSupported(size_t width, size_t height) {
    return width > 0 && height > 0 &&
           width <= (size_t)QCBlindImageMaxSide &&
           height <= (size_t)QCBlindImageMaxSide &&
           width * height <= (size_t)QCBlindImageMaxPixels;
}

/// 条带读取时一次处理的像素行数（与单个 4×4 DWT 分块覆盖的 8×8 像素瓦片一致）。
static const size_t QCBlindBandHeight = 8;

/// CGImage 像素条带读取器：一次只保留 8 行 RGBA8 像素，避免大图一次性分配整张 RGBA 缓冲。
typedef struct {
    CGImageRef image;
    size_t width;
    size_t height;
    size_t bytesPerRow;
    uint8_t *pixels;
    CGContextRef context;
    CGColorSpaceRef colorSpace;
} QCBlindBandReader;

/// 初始化逐条带 RGBA8 像素读取器；透明区域在读取时按白底合成。
/// @param reader 接收初始化结果的读取器，不能为 NULL。
/// @param image 输入图像，不能为 NULL。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 成功返回 YES；尺寸非法或内存分配失败返回 NO。
static BOOL QCBlindBandReaderInit(QCBlindBandReader *reader,
                                  CGImageRef image,
                                  NSError **error) {
    memset(reader, 0, sizeof(*reader));
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCBlindImageSizeSupported(width, height)) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"盲水印图像尺寸非法：宽高需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NO;
    }
    reader->image = image;
    reader->width = width;
    reader->height = height;
    reader->bytesPerRow = width * 4;
    reader->pixels = (uint8_t *)calloc(QCBlindBandHeight, reader->bytesPerRow);
    if (!reader->pixels) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"盲水印处理失败：内存分配失败。");
        }
        return NO;
    }
    reader->colorSpace = CGColorSpaceCreateDeviceRGB();
    if (!reader->colorSpace) {
        free(reader->pixels);
        reader->pixels = NULL;
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"盲水印处理失败：无法创建 RGB 颜色空间。");
        }
        return NO;
    }
    reader->context = CGBitmapContextCreate(reader->pixels,
                                            width,
                                            QCBlindBandHeight,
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
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"盲水印处理失败：无法创建位图上下文。");
        }
        return NO;
    }
    CGContextSetInterpolationQuality(reader->context, kCGInterpolationNone);
    return YES;
}

/// 释放条带读取器持有的位图上下文与行缓冲。
/// @param reader 已初始化的读取器，可为 NULL。
static void QCBlindBandReaderRelease(QCBlindBandReader *reader) {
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

/// 读取从 y0 行开始的至多 8 行 RGBA8 像素；超出原图下边界的行保持白底。
/// @param reader 已初始化的读取器，不能为 NULL。
/// @param y0 起始行号（从 0 开始，按图片存储顺序从上到下）。
/// @param outRows 接收本次实际覆盖的原图行数，可为 NULL。
/// @return 返回读取器内部行缓冲首地址；该行范围不在图片内时返回 NULL。
static const uint8_t *QCBlindBandReaderLoadBand(QCBlindBandReader *reader,
                                                size_t y0,
                                                size_t *outRows) {
    if (!reader || y0 >= reader->height) {
        return NULL;
    }
    CGContextRef context = reader->context;
    CGContextSetRGBFillColor(context, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(context, CGRectMake(0.0, 0.0,
                                          (CGFloat)reader->width,
                                          (CGFloat)QCBlindBandHeight));
    // 位图内存第 0 行对应图片顶部第 y0 行：把整张图片向上平移，使 y0 行落到条带缓冲的首行。
    CGFloat drawY = (CGFloat)y0 + (CGFloat)QCBlindBandHeight - (CGFloat)reader->height;
    CGContextDrawImage(context,
                       CGRectMake(0.0, drawY, (CGFloat)reader->width, (CGFloat)reader->height),
                       reader->image);
    if (outRows) {
        *outRows = MIN(QCBlindBandHeight, reader->height - y0);
    }
    return reader->pixels;
}

/// CGDataProvider 释放回调：释放由调用方移交所有权的 RGBA8 像素缓冲区。
/// @param info 未使用的上下文指针。
/// @param data 像素缓冲区首地址。
/// @param size 缓冲区字节数（未使用）。
static void QCBlindReleaseOwnedPixels(void *info, const void *data, size_t size) {
    (void)info;
    (void)size;
    free((void *)data);
}

/// 由 RGBA8 像素缓冲区创建 CGImageRef，并接管 pixels 的所有权（无论成功失败都由内部释放）。
/// @param pixels malloc 分配的 RGBA8 像素缓冲区，不能为 NULL。
/// @param width 图像宽度（像素）。
/// @param height 图像高度（像素）。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 返回新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
static CGImageRef QCBlindCreateImageFromOwnedPixels(uint8_t *pixels,
                                                    size_t width,
                                                    size_t height,
                                                    NSError **error) {
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL,
                                                              pixels,
                                                              width * height * 4,
                                                              QCBlindReleaseOwnedPixels);
    if (!provider) {
        free(pixels);
        CGColorSpaceRelease(colorSpace);
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"盲水印处理失败：无法创建输出图像。");
        }
        return NULL;
    }
    CGImageRef image = CGImageCreate(width,
                                     height,
                                     8,
                                     32,
                                     width * 4,
                                     colorSpace,
                                     ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                      kCGBitmapByteOrder32Big),
                                     provider,
                                     NULL,
                                     false,
                                     kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(colorSpace);
    if (!image && error) {
        *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                  @"盲水印处理失败：无法创建输出图像。");
    }
    return image;
}

/// 计算补偶后图像可容纳的 4×4 DWT 分块数量（三通道共用同一网格）。
/// @param width 图像宽度（像素）。
/// @param height 图像高度（像素）。
/// @return 返回单通道 4×4 近似子带分块数。
static long long QCBlindBlockCountForSize(size_t width, size_t height) {
    size_t paddedWidth = width + (width & 1);
    size_t paddedHeight = height + (height & 1);
    size_t caWidth = paddedWidth / 2;
    size_t caHeight = paddedHeight / 2;
    return (long long)(caWidth / QCBlindBlockSize) * (long long)(caHeight / QCBlindBlockSize);
}

/// 校验图像是否有足够分块容纳指定帧。
/// @param width 图像宽度（像素）。
/// @param height 图像高度（像素）。
/// @param frameBits 帧比特数（256 或 512）。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 分块数足够返回 YES，否则返回 NO。
static BOOL QCBlindValidateImageSize(size_t width,
                                     size_t height,
                                     int frameBits,
                                     NSError **error) {
    long long blocks = QCBlindBlockCountForSize(width, height);
    if (blocks < (long long)frameBits) {
        if (error) {
            NSString *minimum = (frameBits == QCBlindLegacyFrameBits) ? @"128×128" : @"约 184×184";
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageTooSmall,
                                      [NSString stringWithFormat:
                                       @"盲水印处理失败：图片至少需要 %@ 像素（256-bit 帧需 256 个分块，512-bit 帧需 512 个分块）。",
                                       minimum]);
        }
        return NO;
    }
    return YES;
}

/// 计算单个像素在指定 YUV 通道上的值（BT.601 full-range，与 OpenCV BGR2YUV 近似一致）。
/// @param r 红色分量 0..255。
/// @param g 绿色分量 0..255。
/// @param b 蓝色分量 0..255。
/// @param channel 通道索引：0=Y，1=U，2=V。
/// @return 返回对应通道浮点值。
static double QCBlindChannelFromRGB(uint8_t r, uint8_t g, uint8_t b, int channel) {
    double dr = (double)r;
    double dg = (double)g;
    double db = (double)b;
    if (channel == 0) {
        return 0.299 * dr + 0.587 * dg + 0.114 * db;
    }
    if (channel == 1) {
        return -0.168736 * dr - 0.331264 * dg + 0.5 * db + 128.0;
    }
    return 0.5 * dr - 0.418688 * dg - 0.081312 * db + 128.0;
}

/// 从条带 RGBA 像素中读取一个 8×8 窗口并转换为指定 YUV 通道（越界/补偶像素视为 0）。
/// @param bandPixels 条带首行 RGBA8 像素指针，行宽为 width。
/// @param width 原图宽度。
/// @param height 原图高度。
/// @param x0 窗口左上角 x 坐标。
/// @param y0 窗口左上角 y 坐标。
/// @param channel 通道索引：0=Y，1=U，2=V。
/// @param outValues 接收 8×8 通道值（越界像素写 0）。
static void QCBlindTileChannelFromBand(const uint8_t *bandPixels,
                                       size_t width,
                                       size_t height,
                                       size_t x0,
                                       size_t y0,
                                       int channel,
                                       double outValues[8][8]) {
    memset(outValues, 0, sizeof(double) * 64);
    for (size_t ty = 0; ty < 8; ty++) {
        size_t py = y0 + ty;
        if (py >= height) {
            break;
        }
        const uint8_t *row = bandPixels + ty * width * 4;
        for (size_t tx = 0; tx < 8; tx++) {
            size_t px = x0 + tx;
            if (px >= width) {
                break;
            }
            outValues[ty][tx] = QCBlindChannelFromRGB(row[px * 4],
                                                      row[px * 4 + 1],
                                                      row[px * 4 + 2],
                                                      channel);
        }
    }
}

/// 从条带中的 8×8 窗口计算指定通道的 4×4 Haar 近似子带 cA。
/// @param bandPixels 条带首行 RGBA8 像素指针。
/// @param width 原图宽度。
/// @param height 原图高度。
/// @param x0 窗口左上角 x 坐标。
/// @param y0 窗口左上角 y 坐标。
/// @param channel 通道索引：0=Y，1=U，2=V。
/// @param outCA 接收 4×4 近似子带系数（与旧整图 float 平面路径保持相同舍入）。
static void QCBlindCAFromBandTile(const uint8_t *bandPixels,
                                  size_t width,
                                  size_t height,
                                  size_t x0,
                                  size_t y0,
                                  int channel,
                                  double outCA[4][4]) {
    double values[8][8];
    QCBlindTileChannelFromBand(bandPixels, width, height, x0, y0, channel, values);
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            double sum = values[r * 2][c * 2] + values[r * 2][c * 2 + 1] +
                         values[r * 2 + 1][c * 2] + values[r * 2 + 1][c * 2 + 1];
            outCA[r][c] = (double)(float)(0.5 * sum);
        }
    }
}

/// 根据 8×8 亮度瓦片 2×2 内部差异估算纹理并计算自适应强度缩放系数。
/// 水印只修改每个 2×2 的公共低频，因此 2×2 内部差异在嵌入前后几乎不变，嵌入端与提取端可独立算出同一系数。
/// @param tile 8×8 亮度瓦片。
/// @param opts 已校验的选项；adaptiveStrength 为 NO 时返回 1。
/// @return 返回 d1/d2 的缩放系数（平滑区保持 1.0，纹理丰富区最高约 1.21）。
static double QCBlindAdaptiveStrengthScaleFromTile(const double tile[8][8],
                                                   const QCBlindWatermarkOptions *opts) {
    if (!opts || !opts->adaptiveStrength || opts->d1 <= 0.0) {
        return 1.0;
    }
    double baseStrength = opts->d1 / 1.5;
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
    // 平滑区保持基础强度不降低，避免把原本刚好能通过 JPEG/HEIC 重编码的平坦区域削弱到纠错能力之外；
    // 纹理丰富区最高提升到基础强度的 34/28，利用纹理掩蔽增强抗重编码能力。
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

/// 从条带像素中读取亮度瓦片并计算自适应强度缩放系数。
/// @param bandPixels 条带首行 RGBA8 像素指针。
/// @param width 原图宽度。
/// @param height 原图高度。
/// @param x0 窗口左上角 x 坐标。
/// @param y0 窗口左上角 y 坐标。
/// @param opts 已校验的提取选项。
/// @return 返回 d1/d2 的缩放系数；未启用自适应时直接返回 1。
static double QCBlindAdaptiveStrengthScaleFromBand(const uint8_t *bandPixels,
                                                   size_t width,
                                                   size_t height,
                                                   size_t x0,
                                                   size_t y0,
                                                   const QCBlindWatermarkOptions *opts) {
    if (!opts || !opts->adaptiveStrength) {
        return 1.0;
    }
    double tile[8][8];
    QCBlindTileChannelFromBand(bandPixels, width, height, x0, y0, 0, tile);
    return QCBlindAdaptiveStrengthScaleFromTile(tile, opts);
}

#pragma mark - 嵌入

/// 计算单个 4×4 分块嵌入水印后叠加到四个像素上的变化量。
/// @param original 原始 4×4 近似子带系数。
/// @param blockIndex 分块序号。
/// @param bit 要嵌入的比特（0 或 1）。
/// @param opts 已校验的嵌入选项。
/// @param outDelta 接收 4×4 个 cA 系数变化量（叠加到对应 2×2 像素时还需乘 0.5）。
static void QCBlindEmbedBlock64(const double original[4][4],
                                int blockIndex,
                                int bit,
                                const QCBlindWatermarkOptions *opts,
                                double strengthScale,
                                double outDelta[4][4]) {
    double coef[4][4];
    QCBlindDCTForward(original, coef);

    int perm[16];
    if (!opts->fastMode) {
        QCBlindBuildBlockPermutation(opts->passwordImage, blockIndex, perm);
    }
    double shuffled[4][4];
    if (opts->fastMode) {
        memcpy(shuffled, coef, sizeof(shuffled));
    } else {
        QCBlindPermuteBlock(coef, perm, shuffled);
    }

    double u[4][4];
    double sigma[4];
    double v[4][4];
    QCBlindSVD(shuffled, u, sigma, v);

    double d1 = opts->d1 * strengthScale;
    double d2 = opts->d2 * strengthScale;
    BOOL useVisibility = NO;
    double visibilityMargin = QCBlindVisibilityDecisionMarginInternal;
    if (opts->visibilityOptimized) {
        BOOL smooth = (QCBlindBlockDetailForVisibility(original) < 4.0);
        if (smooth) {
            useVisibility = YES;
        } else if (opts->textureVisibility) {
            // P5：纹理块也做安全边界量化，用更保守余量保留重编码容限。
            useVisibility = YES;
            visibilityMargin = QCBlindVisibilityTextureDecisionMarginInternal;
        }
    }
    double newSigma0 = useVisibility
        ? QCBlindQuantizeSigmaVisibility(sigma[0], d1, bit, visibilityMargin)
        : QCBlindQuantizeSigma(sigma[0], d1, bit);
    double newSigma1 = sigma[1];
    BOOL useSecond = (!opts->fastMode && d2 > 0.0);
    if (useSecond) {
        newSigma1 = useVisibility
            ? QCBlindQuantizeSigmaVisibility(sigma[1], d2, bit, visibilityMargin)
            : QCBlindQuantizeSigma(sigma[1], d2, bit);
    }
    double modified[4][4];
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            double value = shuffled[r][c] +
                           (newSigma0 - sigma[0]) * u[r][0] * v[c][0];
            if (useSecond) {
                value += (newSigma1 - sigma[1]) * u[r][1] * v[c][1];
            }
            modified[r][c] = value;
        }
    }

    double restoredCoef[4][4];
    if (opts->fastMode) {
        memcpy(restoredCoef, modified, sizeof(restoredCoef));
    } else {
        QCBlindInversePermuteBlock(modified, perm, restoredCoef);
    }
    double newBlock[4][4];
    QCBlindDCTInverse(restoredCoef, newBlock);

    // Haar 近似子带系数为四像素和的一半，因此每个像素的变化量 = deltaCA / 2。
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            outDelta[r][c] = (newBlock[r][c] - original[r][c]) * 0.5;
        }
    }
}

/// 处理单个 8 行条带内的全部 8×8 瓦片并写出 RGBA 输出。
/// 纯函数式：只读当前 reader 的条带缓冲，只写 outputPixels 中本条带对应的行（与其他条带不相交），
/// 比特映射是 blockIndex 的纯函数，条带间无依赖，可安全分片并行。
/// @param reader 本 worker 私有的条带读取器（CGContext 非线程安全，不得跨 worker 共享）。
/// @param bi 条带序号。
/// @param outputPixels 输出 RGBA8 缓冲。
/// @param width 原图宽度。
/// @param height 原图高度。
/// @param blockCols 近似子带分块列数。
/// @param blockRows 近似子带分块行数。
/// @param columnTiles 每行 8×8 瓦片数。
/// @param wmBits 置乱后的水印比特数组。
/// @param bitCount 水印比特数。
/// @param affineMapping YES 使用仿射映射；NO 使用顺序循环映射。
/// @param bitMultiplier 仿射映射乘子。
/// @param bitOffset 仿射映射偏移。
/// @param opts 已校验的嵌入选项。
/// @return 成功返回 YES；条带读取失败返回 NO。
static BOOL QCBlindEmbedProcessBand(QCBlindBandReader *reader,
                                    size_t bi,
                                    uint8_t *outputPixels,
                                    size_t width,
                                    size_t height,
                                    size_t blockCols,
                                    size_t blockRows,
                                    size_t columnTiles,
                                    const uint8_t *wmBits,
                                    int bitCount,
                                    BOOL affineMapping,
                                    uint32_t bitMultiplier,
                                    uint32_t bitOffset,
                                    const QCBlindWatermarkOptions *opts) {
    size_t y0 = bi * QCBlindBandHeight;
    size_t rows = 0;
    const uint8_t *bandPixels = QCBlindBandReaderLoadBand(reader, y0, &rows);
    if (!bandPixels) {
        return NO;
    }
    for (size_t bj = 0; bj < columnTiles; bj++) {
        size_t x0 = bj * 8;
        BOOL hasBlock = (bi < blockRows && bj < blockCols);
        float channels[QCBlindChannelCount][8][8];
        memset(channels, 0, sizeof(channels));
        for (int c = 0; c < QCBlindChannelCount; c++) {
            double values[8][8];
            QCBlindTileChannelFromBand(bandPixels, width, height, x0, y0, c, values);
            for (int ty = 0; ty < 8; ty++) {
                for (int tx = 0; tx < 8; tx++) {
                    // 保持与旧实现一致的 float 平面舍入。
                    channels[c][ty][tx] = (float)values[ty][tx];
                }
            }
        }
        if (hasBlock) {
            if (opts->highlightHeadroom) {
                // 嵌入前先做高光余量软拐点压缩（抗提亮类攻击；提取端无需开启）。
                QCBlindApplyHighlightHeadroom(channels);
            }
            if (opts->saturationHeadroom) {
                // 嵌入前对饱和瓦片做余量压缩，避免变化量被 0/255 截断（提取端无需开启）。
                QCBlindApplySaturationHeadroom(channels);
            }
            size_t blockIndex = bi * blockCols + bj;
            int bitIndex = affineMapping
                ? QCBlindBitIndexForBlockCount((int)blockIndex, bitMultiplier, bitOffset, bitCount)
                : (int)(blockIndex % (size_t)bitCount);
            int bit = wmBits[bitIndex] & 1;
            int channelCount = opts->lumaOnly ? 1 : QCBlindChannelCount;
            double strengthScale = 1.0;
            if (opts->adaptiveStrength) {
                double lumaTile[8][8];
                for (int ty = 0; ty < 8; ty++) {
                    for (int tx = 0; tx < 8; tx++) {
                        lumaTile[ty][tx] = (double)channels[0][ty][tx];
                    }
                }
                strengthScale = QCBlindAdaptiveStrengthScaleFromTile(lumaTile, opts);
            }
            for (int c = 0; c < channelCount; c++) {
                double original[4][4];
                for (int r = 0; r < 4; r++) {
                    for (int col = 0; col < 4; col++) {
                        double sum = (double)channels[c][r * 2][col * 2] +
                                     (double)channels[c][r * 2][col * 2 + 1] +
                                     (double)channels[c][r * 2 + 1][col * 2] +
                                     (double)channels[c][r * 2 + 1][col * 2 + 1];
                        original[r][col] = (double)(float)(0.5 * sum);
                    }
                }
                double delta[4][4];
                QCBlindEmbedBlock64(original, (int)blockIndex, bit, opts, strengthScale, delta);
                for (int r = 0; r < 4; r++) {
                    for (int col = 0; col < 4; col++) {
                        double change = delta[r][col];
                        for (int dy = 0; dy < 2; dy++) {
                            for (int dx = 0; dx < 2; dx++) {
                                int ty = r * 2 + dy;
                                int tx = col * 2 + dx;
                                channels[c][ty][tx] = (float)((double)channels[c][ty][tx] + change);
                            }
                        }
                    }
                }
            }
        }
        for (size_t ty = 0; ty < rows; ty++) {
            size_t py = y0 + ty;
            for (size_t tx = 0; tx < 8; tx++) {
                size_t px = x0 + tx;
                if (px >= width) {
                    break;
                }
                double yy = (double)channels[0][ty][tx];
                double uu = (double)channels[1][ty][tx] - 128.0;
                double vv = (double)channels[2][ty][tx] - 128.0;
                double r = yy + 1.402 * vv;
                double g = yy - 0.344136 * uu - 0.714136 * vv;
                double b = yy + 1.772 * uu;
                uint8_t *dst = outputPixels + (py * width + px) * 4;
                dst[0] = QCBlindClampPixel(r);
                dst[1] = QCBlindClampPixel(g);
                dst[2] = QCBlindClampPixel(b);
                dst[3] = 255;
            }
        }
    }
    return YES;
}

/// 逐条带/逐 8×8 瓦片嵌入水印比特并生成新图像；内存占用为 8 行输入缓冲 + 输出 RGBA 缓冲，不分配整图 YUV 平面。
/// @param image 输入图像，不能为 NULL。
/// @param wmBits 置乱后的水印比特数组，长度 bitCount。
/// @param bitCount 水印比特数，必须大于 0。
/// @param affineMapping YES 使用基于 passwordImage 的仿射映射（framed 模式）；NO 使用顺序循环映射（自由水印模式）。
/// @param opts 已校验的嵌入选项。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 返回嵌入后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
/// 签名标注 CF_RETURNS_RETAINED：函数名不含 Create，但语义为 Create 契约（+1 所有权），
/// 显式声明可让静态分析器按正确契约跟踪，消除对 result 的泄漏误报。
static CGImageRef QCBlindEmbedBitsBanded(CGImageRef image,
                                         const uint8_t *wmBits,
                                         int bitCount,
                                         BOOL affineMapping,
                                         const QCBlindWatermarkOptions *opts,
                                         NSError **error) CF_RETURNS_RETAINED {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCBlindImageSizeSupported(width, height)) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"盲水印图像尺寸非法：宽高需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    QCBlindWatermarkOptions localOpts;
    if (opts) {
        localOpts = *opts;
    } else {
        if (!QCBlindResolveOptions(NULL, &localOpts, error)) {
            return NULL;
        }
    }
    size_t bandCount = (height + QCBlindBandHeight - 1) / QCBlindBandHeight;
    size_t columnTiles = (width + 7) / 8;
    // 分片并行：每段至少 4 个条带，段数不超过 CPU 核数；小图或关闭开关时保持单段串行。
    size_t segmentCount = 1;
    if (QCBlindEmbedParallelEnabledInternal && bandCount >= 8) {
        NSUInteger cpuCount = [NSProcessInfo processInfo].activeProcessorCount;
        if (cpuCount > 1) {
            segmentCount = MIN((size_t)cpuCount, bandCount / 4);
            if (segmentCount < 2) {
                segmentCount = 1;
            }
        }
    }
    QCBlindBandReader reader;
    BOOL hasSharedReader = (segmentCount == 1);
    if (hasSharedReader && !QCBlindBandReaderInit(&reader, image, error)) {
        return NULL;
    }
    uint8_t *outputPixels = (uint8_t *)malloc(width * height * 4);
    if (!outputPixels) {
        if (hasSharedReader) {
            QCBlindBandReaderRelease(&reader);
        }
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"盲水印生成失败：输出像素内存分配失败。");
        }
        return NULL;
    }

    size_t paddedWidth = width + (width & 1);
    size_t paddedHeight = height + (height & 1);
    size_t blockCols = (paddedWidth / 2) / QCBlindBlockSize;
    size_t blockRows = (paddedHeight / 2) / QCBlindBlockSize;
    uint32_t bitMultiplier = 1u;
    uint32_t bitOffset = 0u;
    if (affineMapping) {
        QCBlindPrepareBitMappingForCount(&localOpts, bitCount, &bitMultiplier, &bitOffset);
    }
    // 各段只写 outputPixels 中不相交的行；每段独立成功标记，避免共享写。
    uint8_t *segmentOK = (uint8_t *)calloc(segmentCount, 1);
    if (!segmentOK) {
        free(outputPixels);
        if (hasSharedReader) {
            QCBlindBandReaderRelease(&reader);
        }
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"盲水印生成失败：内存分配失败。");
        }
        return NULL;
    }
    QCBlindBandReader *sharedReaderPtr = hasSharedReader ? &reader : NULL;
    dispatch_apply(segmentCount, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t seg) {
        size_t begin = bandCount * seg / segmentCount;
        size_t end = bandCount * (seg + 1) / segmentCount;
        QCBlindBandReader *readerPtr = sharedReaderPtr;
        QCBlindBandReader localReader;
        if (!readerPtr) {
            // BandReader 内含 CGContext，非线程安全：每个并行 worker 私有实例。
            if (!QCBlindBandReaderInit(&localReader, image, NULL)) {
                return;
            }
            readerPtr = &localReader;
        }
        for (size_t bi = begin; bi < end; bi++) {
            if (!QCBlindEmbedProcessBand(readerPtr, bi, outputPixels, width, height,
                                         blockCols, blockRows, columnTiles,
                                         wmBits, bitCount, affineMapping,
                                         bitMultiplier, bitOffset, &localOpts)) {
                break;
            }
            if (bi + 1 == end) {
                segmentOK[seg] = 1;
            }
        }
        if (readerPtr == &localReader) {
            QCBlindBandReaderRelease(&localReader);
        }
    });
    BOOL allOK = YES;
    for (size_t seg = 0; seg < segmentCount; seg++) {
        if (!segmentOK[seg]) {
            allOK = NO;
            break;
        }
    }
    free(segmentOK);
    if (hasSharedReader) {
        QCBlindBandReaderRelease(&reader);
    }
    if (!allOK) {
        free(outputPixels);
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"盲水印生成失败：读取图像像素失败。");
        }
        return NULL;
    }
    return QCBlindCreateImageFromOwnedPixels(outputPixels, width, height, error);
}

#pragma mark - 提取

/// 从单个 4×4 近似子带分块提取归一化奇异值投票值（0..1）。
/// @param block 4×4 近似子带系数。
/// @param blockIndex 分块序号。
/// @param opts 已校验的提取选项。
/// @return 返回 [0, 1] 范围内的投票值。
static double QCBlindExtractBlockValueSigma(const double block[4][4],
                                            int blockIndex,
                                            const QCBlindWatermarkOptions *opts,
                                            double strengthScale,
                                            double *outSigma0,
                                            double *outSigma1,
                                            double *outD1,
                                            double *outD2) {
    double coef[4][4];
    QCBlindDCTForward(block, coef);
    int perm[16];
    if (!opts->fastMode) {
        QCBlindBuildBlockPermutation(opts->passwordImage, blockIndex, perm);
    }
    double shuffled[4][4];
    if (opts->fastMode) {
        memcpy(shuffled, coef, sizeof(shuffled));
    } else {
        QCBlindPermuteBlock(coef, perm, shuffled);
    }
    double u[4][4];
    double sigma[4];
    double v[4][4];
    QCBlindSVD(shuffled, u, sigma, v);

    double d1 = opts->d1 * strengthScale;
    double d2 = opts->d2 * strengthScale;
    double value = QCBlindDemodulateSigma(sigma[0], d1);
    if (!opts->fastMode && d2 > 0.0) {
        double second = QCBlindDemodulateSigma(sigma[1], d2);
        value = (value * 3.0 + second) / 4.0;
    }
    if (value < 0.0) {
        value = 0.0;
    } else if (value > 1.0) {
        value = 1.0;
    }
    if (outSigma0) { *outSigma0 = sigma[0]; }
    if (outSigma1) { *outSigma1 = sigma[1]; }
    if (outD1) { *outD1 = d1; }
    if (outD2) { *outD2 = d2; }
    return value;
}

static double QCBlindExtractBlockValue(const double block[4][4],
                                       int blockIndex,
                                       const QCBlindWatermarkOptions *opts,
                                       double strengthScale) {
    return QCBlindExtractBlockValueSigma(block, blockIndex, opts, strengthScale, NULL, NULL, NULL, NULL);
}

static double QCBlindBlockVoteWeight(const double block[4][4], double value);

/// 单个分片任务：从起始条带开始连续扫描 rowCount 条条带，把投票累加到自己的局部数组。
/// 分片内部按 bi/bj/channel 顺序累加；主线程按分片序号顺序归并。分片划分只取决于图像尺寸，
/// 与线程调度无关，因此结果确定可复现；与单线程实现的差别仅为浮点加法结合顺序，
/// 投票总和差异在 1e-12 量级以内，不影响阈值判决。
typedef struct {
    CGImageRef image;
    const QCBlindWatermarkOptions *opts;
    size_t width;
    size_t height;
    size_t blockCols;
    size_t startRow;
    size_t rowCount;
    uint32_t mult256, offset256, mult512, offset512;
    BOOL has512;
    double *sums256;
    uint32_t *counts256;
    double *sums512;
    uint32_t *counts512;
    // 加权投票（权重见 QCBlindBlockVoteWeight），作为等权判决失败后的补充候选。
    double *wSums256;
    double *wCounts256;
    double *wSums512;
    double *wCounts512;
    BOOL ok;
    // 分片结构体由调用方手动管理生命周期，ObjC 对象指针显式标记为 strong，
    // 并在 QCBlindVoteShardDispose 中统一释放。
    __strong NSError *error;
} QCBlindVoteShard;

/// 释放分片持有的局部投票缓冲区与错误对象。
/// @param shard 待释放的分片，可为 NULL。
static void QCBlindVoteShardDispose(QCBlindVoteShard *shard) {
    if (!shard) {
        return;
    }
    free(shard->sums256);
    free(shard->counts256);
    free(shard->sums512);
    free(shard->counts512);
    free(shard->wSums256);
    free(shard->wCounts256);
    free(shard->wSums512);
    free(shard->wCounts512);
    shard->sums256 = NULL;
    shard->counts256 = NULL;
    shard->sums512 = NULL;
    shard->counts512 = NULL;
    shard->wSums256 = NULL;
    shard->wCounts256 = NULL;
    shard->wSums512 = NULL;
    shard->wCounts512 = NULL;
    shard->error = nil;
}

static void QCBlindAccumulateVotesShard(QCBlindVoteShard *shard) {
    shard->ok = NO;
    QCBlindBandReader reader;
    NSError *initError = nil;
    if (!QCBlindBandReaderInit(&reader, shard->image, &initError)) {
        shard->error = initError;
        return;
    }
    @autoreleasepool {
    for (size_t bi = shard->startRow; bi < shard->startRow + shard->rowCount; bi++) {
        size_t y0 = bi * QCBlindBandHeight;
        const uint8_t *bandPixels = QCBlindBandReaderLoadBand(&reader, y0, NULL);
        if (!bandPixels) {
            QCBlindBandReaderRelease(&reader);
            shard->error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                            @"盲水印提取失败：读取图像像素失败。");
            return;
        }
        for (size_t bj = 0; bj < shard->blockCols; bj++) {
            size_t x0 = bj * 8;
            int blockIndex = (int)(bi * shard->blockCols + bj);
            int channelCount = shard->opts->lumaOnly ? 1 : QCBlindChannelCount;
            double strengthScale = QCBlindAdaptiveStrengthScaleFromBand(bandPixels, shard->width, shard->height, x0, y0, shard->opts);
            for (int channel = 0; channel < channelCount; channel++) {
                double block[4][4];
                QCBlindCAFromBandTile(bandPixels, shard->width, shard->height, x0, y0, channel, block);
                double value = QCBlindExtractBlockValue(block, blockIndex, shard->opts, strengthScale);
                double weight = QCBlindBlockVoteWeight(block, value);
                int idx256 = QCBlindBitIndexForBlock(blockIndex, shard->mult256, shard->offset256, QCBlindLegacyFrameBits);
                shard->sums256[idx256] += value;
                shard->counts256[idx256] += 1;
                shard->wSums256[idx256] += value * weight;
                shard->wCounts256[idx256] += weight;
                if (shard->has512) {
                    int idx512 = QCBlindBitIndexForBlock(blockIndex, shard->mult512, shard->offset512, QCBlindFrameBits);
                    shard->sums512[idx512] += value;
                    shard->counts512[idx512] += 1;
                    shard->wSums512[idx512] += value * weight;
                    shard->wCounts512[idx512] += weight;
                }
            }
        }
    }
    }
    QCBlindBandReaderRelease(&reader);
    shard->ok = YES;
}

/// 逐条带扫描图片三分块并累计 256-bit 与 512-bit 两套候选帧的比特投票和；不分配整图 YUV 平面。
/// 条带数足够多时按 GCD 分片并行累加，各分片独立读取像素，再按分片序号顺序归并；
/// 结果确定可复现，与单线程实现数值等价。分片阈值以下的图片保持单线程路径。
/// 设置环境变量 QC_BLIND_SINGLE_THREAD=1 可强制单线程，用于对拍验证。
/// @param image 输入图像，不能为 NULL。
/// @param opts 已校验的提取选项。
/// @param outSums256 接收长度 256 的投票总和数组。
/// @param outCounts256 接收长度 256 的投票计数数组。
/// @param outSums512 接收长度 512 的投票总和数组（可传 NULL）。
/// @param outCounts512 接收长度 512 的投票计数数组（可传 NULL）。
/// @param outBlockCount 接收单通道 4×4 分块数。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 成功返回 YES；尺寸非法、内存分配失败或读取像素失败返回 NO。
static BOOL QCBlindAccumulateVotesRange(CGImageRef image,
                                        const QCBlindWatermarkOptions *opts,
                                        size_t firstBlockRow,
                                        size_t lastBlockRow,
                                        double *outSums256,
                                        uint32_t *outCounts256,
                                        double *outSums512,
                                        uint32_t *outCounts512,
                                        double *outWSums256,
                                        double *outWCounts256,
                                        double *outWSums512,
                                        double *outWCounts512,
                                        int *outBlockCount,
                                        NSError **error);

static BOOL QCBlindAccumulateVotes(CGImageRef image,
                                   const QCBlindWatermarkOptions *opts,
                                   double *outSums256,
                                   uint32_t *outCounts256,
                                   double *outSums512,
                                   uint32_t *outCounts512,
                                   double *outWSums256,
                                   double *outWCounts256,
                                   double *outWSums512,
                                   double *outWCounts512,
                                   int *outBlockCount,
                                   NSError **error) {
    size_t blockRows = (CGImageGetHeight(image) + (CGImageGetHeight(image) & 1)) / 2 / QCBlindBlockSize;
    return QCBlindAccumulateVotesRange(image, opts, 0, blockRows,
                                       outSums256, outCounts256, outSums512, outCounts512,
                                       outWSums256, outWCounts256, outWSums512, outWCounts512,
                                       outBlockCount, error);
}

/// 对整幅图按 8 像素行对齐的横带 [firstBlockRow, lastBlockRow) 累计固定帧投票；块索引仍按整幅图计算，
/// 只读取横带覆盖的条带，供几何搜索打分使用。
/// @param image 输入图像，不能为 NULL。
/// @param opts 已校验的提取选项。
/// @param firstBlockRow 起始块行（含），按整幅图计。
/// @param lastBlockRow 结束块行（不含），超出图像块行数时自动截断。
/// @param outSums256 接收长度 256 的投票总和数组。
/// @param outCounts256 接收长度 256 的投票计数数组。
/// @param outSums512 接收长度 512 的投票总和数组（可传 NULL）。
/// @param outCounts512 接收长度 512 的投票计数数组（可传 NULL）。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 成功返回 YES；尺寸非法、内存分配失败或读取像素失败返回 NO。
BOOL QCBlindAccumulateVotesInBlockRows(CGImageRef image,
                                       const QCBlindWatermarkOptions *opts,
                                       size_t firstBlockRow,
                                       size_t lastBlockRow,
                                       double *outSums256,
                                       uint32_t *outCounts256,
                                       double *outSums512,
                                       uint32_t *outCounts512,
                                       NSError **error) {
    double wSums256[QCBlindLegacyFrameBits];
    double wCounts256[QCBlindLegacyFrameBits];
    double wSums512[QCBlindFrameBits];
    double wCounts512[QCBlindFrameBits];
    return QCBlindAccumulateVotesRange(image, opts, firstBlockRow, lastBlockRow,
                                       outSums256, outCounts256, outSums512, outCounts512,
                                       wSums256, wCounts256, wSums512, wCounts512, NULL, error);
}

static BOOL QCBlindAccumulateVotesRange(CGImageRef image,
                                        const QCBlindWatermarkOptions *opts,
                                        size_t firstBlockRow,
                                        size_t lastBlockRow,
                                        double *outSums256,
                                   uint32_t *outCounts256,
                                   double *outSums512,
                                   uint32_t *outCounts512,
                                   double *outWSums256,
                                   double *outWCounts256,
                                   double *outWSums512,
                                   double *outWCounts512,
                                   int *outBlockCount,
                                   NSError **error) {
    memset(outSums256, 0, sizeof(double) * QCBlindLegacyFrameBits);
    memset(outCounts256, 0, sizeof(uint32_t) * QCBlindLegacyFrameBits);
    memset(outWSums256, 0, sizeof(double) * QCBlindLegacyFrameBits);
    memset(outWCounts256, 0, sizeof(double) * QCBlindLegacyFrameBits);
    if (outSums512 && outCounts512) {
        memset(outSums512, 0, sizeof(double) * QCBlindFrameBits);
        memset(outCounts512, 0, sizeof(uint32_t) * QCBlindFrameBits);
    }
    if (outWSums512 && outWCounts512) {
        memset(outWSums512, 0, sizeof(double) * QCBlindFrameBits);
        memset(outWCounts512, 0, sizeof(double) * QCBlindFrameBits);
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    long long totalBlockCount = QCBlindBlockCountForSize(width, height);
    BOOL has512 = (outSums512 && outCounts512 &&
                   totalBlockCount >= (long long)QCBlindFrameBits);
    uint32_t mult256 = 1u;
    uint32_t offset256 = 0u;
    uint32_t mult512 = 1u;
    uint32_t offset512 = 0u;
    QCBlindPrepareBitMapping(opts, QCBlindLegacyFrameBits, &mult256, &offset256);
    QCBlindPrepareBitMapping(opts, QCBlindFrameBits, &mult512, &offset512);

    size_t paddedWidth = width + (width & 1);
    size_t paddedHeight = height + (height & 1);
    size_t blockCols = (paddedWidth / 2) / QCBlindBlockSize;
    size_t blockRows = (paddedHeight / 2) / QCBlindBlockSize;
    int blockCount = (int)(blockRows * blockCols);
    // 只扫描 [firstBlockRow, lastBlockRow) 范围内的条带；块索引仍按整幅图计算（几何搜索横带打分）。
    size_t rowBegin = MIN(firstBlockRow, blockRows);
    size_t rowEnd = MIN(MAX(lastBlockRow, rowBegin), blockRows);
    size_t workRows = rowEnd - rowBegin;

    // 分片策略：至少 128 条条带（高度 ≥ 1024）且至少 8192 个分块才并行；每个分片不少于 16 条条带。
    // 实测 768×1024 以下图片 CGContext 创建与归并开销超过计算本身，保持单线程更快；
    // 2000×2000 约 1.9 倍、4032×3024 约 2.2 倍。
    const size_t kMinRowsForParallel = 128;
    const size_t kMinBlocksForParallel = 8192;
    const size_t kMinRowsPerShard = 16;
    long long blockTotal = (long long)blockRows * (long long)blockCols;
    static BOOL forceSingleThread = NO;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        forceSingleThread = [[NSProcessInfo processInfo].environment[@"QC_BLIND_SINGLE_THREAD"] isEqualToString:@"1"];
    });
    if (forceSingleThread || workRows < kMinRowsForParallel ||
        blockTotal < (long long)kMinBlocksForParallel) {
        // 结构体含 strong ObjC 指针，逐字段显式初始化，避免 memset 触发 -Wnontrivial-memaccess。
        QCBlindVoteShard shard = {0};
        shard.image = image;
        shard.opts = opts;
        shard.width = width;
        shard.height = height;
        shard.blockCols = blockCols;
        shard.startRow = rowBegin;
        shard.rowCount = workRows;
        shard.mult256 = mult256; shard.offset256 = offset256;
        shard.mult512 = mult512; shard.offset512 = offset512;
        shard.has512 = has512;
        shard.sums256 = outSums256; shard.counts256 = outCounts256;
        shard.sums512 = outSums512; shard.counts512 = outCounts512;
        shard.wSums256 = outWSums256; shard.wCounts256 = outWCounts256;
        shard.wSums512 = outWSums512; shard.wCounts512 = outWCounts512;
        QCBlindAccumulateVotesShard(&shard);
        if (!shard.ok) {
            if (error) {
                *error = shard.error;
            }
            return NO;
        }
        if (outBlockCount) {
            *outBlockCount = blockCount;
        }
        return YES;
    }

    NSUInteger workerCount = MIN((NSUInteger)[NSProcessInfo processInfo].activeProcessorCount, (NSUInteger)8);
    NSUInteger shardCount = workerCount;
    if ((NSUInteger)workRows / shardCount < kMinRowsPerShard) {
        shardCount = MAX((NSUInteger)1, (NSUInteger)workRows / kMinRowsPerShard);
    }
    size_t rowsPerShard = (workRows + shardCount - 1) / shardCount;
    // 分片结构体含 strong ObjC 指针，逐个用 calloc 置零后显式初始化 error = nil，
    // 避免 memset 触发 -Wnontrivial-memaccess。
    QCBlindVoteShard *shards = (QCBlindVoteShard *)calloc(shardCount, sizeof(QCBlindVoteShard));
    if (!shards) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"盲水印处理失败：内存分配失败。");
        }
        return NO;
    }
    for (NSUInteger i = 0; i < shardCount; i++) {
        shards[i].error = nil;
    }
    for (NSUInteger i = 0; i < shardCount; i++) {
        QCBlindVoteShard *shard = &shards[i];
        shard->image = image;
        shard->opts = opts;
        shard->width = width;
        shard->height = height;
        shard->blockCols = blockCols;
        shard->startRow = rowBegin + i * rowsPerShard;
        shard->rowCount = (shard->startRow + rowsPerShard <= rowEnd) ? rowsPerShard : (rowEnd - shard->startRow);
        shard->mult256 = mult256; shard->offset256 = offset256;
        shard->mult512 = mult512; shard->offset512 = offset512;
        shard->has512 = has512;
        shard->sums256 = (double *)calloc(QCBlindLegacyFrameBits, sizeof(double));
        shard->counts256 = (uint32_t *)calloc(QCBlindLegacyFrameBits, sizeof(uint32_t));
        shard->sums512 = has512 ? (double *)calloc(QCBlindFrameBits, sizeof(double)) : NULL;
        shard->counts512 = has512 ? (uint32_t *)calloc(QCBlindFrameBits, sizeof(uint32_t)) : NULL;
        shard->wSums256 = (double *)calloc(QCBlindLegacyFrameBits, sizeof(double));
        shard->wCounts256 = (double *)calloc(QCBlindLegacyFrameBits, sizeof(double));
        shard->wSums512 = has512 ? (double *)calloc(QCBlindFrameBits, sizeof(double)) : NULL;
        shard->wCounts512 = has512 ? (double *)calloc(QCBlindFrameBits, sizeof(double)) : NULL;
        if (!shard->sums256 || !shard->counts256 || !shard->wSums256 || !shard->wCounts256 ||
            (has512 && (!shard->sums512 || !shard->counts512 || !shard->wSums512 || !shard->wCounts512))) {
            for (NSUInteger j = 0; j <= i; j++) {
                QCBlindVoteShardDispose(&shards[j]);
            }
            free(shards);
            if (error) {
                *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                          @"盲水印处理失败：内存分配失败。");
            }
            return NO;
        }
    }

    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    dispatch_group_t group = dispatch_group_create();
    for (NSUInteger i = 0; i < shardCount; i++) {
        QCBlindVoteShard *shard = &shards[i];
        dispatch_group_async(group, queue, ^{
            QCBlindAccumulateVotesShard(shard);
        });
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);

    BOOL ok = YES;
    NSError *firstError = nil;
    for (NSUInteger i = 0; i < shardCount; i++) {
        if (!shards[i].ok) {
            ok = NO;
            if (!firstError) {
                firstError = shards[i].error;
            }
        }
    }
    if (ok) {
        // 按分片序号顺序归并；分片 i 覆盖的 bi 区间严格先于分片 i+1。
        for (NSUInteger i = 0; i < shardCount; i++) {
            for (int b = 0; b < QCBlindLegacyFrameBits; b++) {
                outSums256[b] += shards[i].sums256[b];
                outCounts256[b] += shards[i].counts256[b];
                outWSums256[b] += shards[i].wSums256[b];
                outWCounts256[b] += shards[i].wCounts256[b];
            }
            if (has512) {
                for (int b = 0; b < QCBlindFrameBits; b++) {
                    outSums512[b] += shards[i].sums512[b];
                    outCounts512[b] += shards[i].counts512[b];
                    outWSums512[b] += shards[i].wSums512[b];
                    outWCounts512[b] += shards[i].wCounts512[b];
                }
            }
        }
    }
    for (NSUInteger i = 0; i < shardCount; i++) {
        QCBlindVoteShardDispose(&shards[i]);
    }
    free(shards);
    if (!ok) {
        if (error) {
            *error = firstError ?: QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                                    @"盲水印提取失败：读取图像像素失败。");
        }
        return NO;
    }
    if (outBlockCount) {
        *outBlockCount = blockCount;
    }
    return YES;
}

/// 一维 k-means 阈值判决（对应 blind_watermark 的 one_dim_kmeans）。
/// @param values 归一化投票值数组，长度 count。
/// @param count 元素个数。
/// @param outBits 接收判决比特（0/1），长度 count。
/// @return 两类均有元素且收敛返回 YES，否则返回 NO。
static BOOL QCBlindKMeansBits(const double *values, int count, uint8_t *outBits) {
    double minValue = values[0];
    double maxValue = values[0];
    for (int i = 1; i < count; i++) {
        if (values[i] < minValue) {
            minValue = values[i];
        }
        if (values[i] > maxValue) {
            maxValue = values[i];
        }
    }
    if (maxValue - minValue < 1e-9) {
        return NO;
    }
    // center0/center1 仅用于派生初始阈值；迭代中只更新 threshold（原实现的
    // center 赋值从未被回读，属死存储，已并入阈值初值）。
    double threshold = (minValue + maxValue) * 0.5;
    for (int iter = 0; iter < 300; iter++) {
        double sum0 = 0.0;
        double sum1 = 0.0;
        int count0 = 0;
        int count1 = 0;
        for (int i = 0; i < count; i++) {
            if (values[i] > threshold) {
                sum1 += values[i];
                count1++;
            } else {
                sum0 += values[i];
                count0++;
            }
        }
        if (count0 == 0 || count1 == 0) {
            return NO;
        }
        double new0 = sum0 / (double)count0;
        double new1 = sum1 / (double)count1;
        double newThreshold = (new0 + new1) * 0.5;
        if (fabs(newThreshold - threshold) < 1e-7) {
            threshold = newThreshold;
            break;
        }
        threshold = newThreshold;
    }
    for (int i = 0; i < count; i++) {
        outBits[i] = (values[i] > threshold) ? 1 : 0;
    }
    return YES;
}

/// 尝试用指定的比特阈值解码一个候选帧（256 或 512 bit）。
/// @param averages 已按 blockIndex 累计并取平均、完成逆水印置乱的投票值，长度 frameBits。
/// @param frameBits 候选帧比特数。
/// @param useKMeans YES 使用一维 k-means 阈值，NO 使用固定 0.5 阈值。
/// @param blockCount 参与投票的三通道分块总数。
/// @param outConfidence 成功时写入置信度，可为 NULL。
/// @return 解码并校验通过返回结果对象，否则返回 nil。
static QCBlindWatermarkResult *QCBlindDecodeWithThreshold(const double *averages,
                                                          int frameBits,
                                                          BOOL useKMeans,
                                                          double fixedThreshold,
                                                          NSUInteger blockCount,
                                                          double *outConfidence) {
    uint8_t bits[QCBlindFrameBits];
    memset(bits, 0, sizeof(bits));
    if (useKMeans) {
        if (!QCBlindKMeansBits(averages, frameBits, bits)) {
            return nil;
        }
    } else {
        for (int i = 0; i < frameBits; i++) {
            bits[i] = (averages[i] > fixedThreshold) ? 1 : 0;
        }
    }
    int frameBytes = frameBits / 8;
    uint8_t frame[QCBlindFrameBytes];
    memset(frame, 0, sizeof(frame));
    for (int i = 0; i < frameBits; i++) {
        if (bits[i]) {
            frame[i / 8] |= (uint8_t)(1u << (7 - (i % 8)));
        }
    }
    NSData *payload = QCBlindParseFrame(frame, frameBytes);
    if (!payload) {
        return nil;
    }
    double confidenceSum = 0.0;
    for (int i = 0; i < frameBits; i++) {
        double value = averages[i];
        double ideal = bits[i] ? 0.75 : 0.25;
        double agree = 1.0 - fabs(value - ideal) * 2.0;
        if (agree < 0.0) {
            agree = 0.0;
        } else if (agree > 1.0) {
            agree = 1.0;
        }
        confidenceSum += agree;
    }
    double confidence = confidenceSum / (double)frameBits;
    if (outConfidence) {
        *outConfidence = confidence;
    }
    return [[QCBlindWatermarkResult alloc] initWithPayloadData:payload
                                                       frameBits:(NSUInteger)frameBits
                                                      blockCount:blockCount
                                                      confidence:confidence];
}

/// 对已归一化的逐比特投票值做密码逆置换并多阈值判决（帧头、版本、CRC16 严格校验）。
/// @param raw 长度 frameBits 的归一化投票值（0..1），无投票位应为 0.5。
/// @param frameBits 帧比特数（256 或 512）。
/// @param opts 已校验的选项，用于生成 watermark 密码置换。
/// @param blockCount 参与投票的分块总数，仅用于置信度归一化。
/// @param outConfidence 接收置信度，可为 NULL。
/// @return 返回校验通过的结果对象；全部阈值均不通过时返回 nil。
static QCBlindWatermarkResult *QCBlindDecodeRawVotes(const double *raw,
                                                     int frameBits,
                                                     const QCBlindWatermarkOptions *opts,
                                                     NSUInteger blockCount,
                                                     double *outConfidence) {
    // 嵌入时 wmBits[i] = originalBits[perm[i]]，提取时按同一置换还原 originalBits[perm[i]] = raw[i]。
    int perm[QCBlindFrameBits];
    QCBlindBuildWatermarkPermutation(opts->passwordWatermark, frameBits, perm);
    double averages[QCBlindFrameBits];
    // 防御性清零：本数组经 perm 间接写入，Fisher-Yates 双射保证 [0,frameBits) 全覆盖，
    // 但分析器无法跨函数证明该不变量（报 values[0] 未初始化）；万一置换实现退化，
    // 未初始化栈内存会进入阈值判决与置信度计算（未定义行为），清零后退化为确定值。
    memset(averages, 0, sizeof(averages));
    for (int i = 0; i < frameBits; i++) {
        averages[perm[i]] = raw[i];
    }
    QCBlindWatermarkResult *result = QCBlindDecodeWithThreshold(averages, frameBits, YES, 0.5, blockCount, outConfidence);
    if (result) {
        return result;
    }
    result = QCBlindDecodeWithThreshold(averages, frameBits, NO, 0.5, blockCount, outConfidence);
    if (result) {
        return result;
    }
    // 几何恢复 / 重编码后软投票分布可能整体偏移，固定阈值与 k-means 都会落到错误分界；
    // 追加少量阈值候选，依靠帧头、版本与 CRC16 严格校验避免误识别。
    for (NSUInteger i = 0; i < QCBlindDecodeFallbackThresholdCountInternal; i++) {
        result = QCBlindDecodeWithThreshold(averages, frameBits, NO,
                                            QCBlindDecodeFallbackThresholdsInternal[i], blockCount, outConfidence);
        if (result) {
            return result;
        }
    }
    return nil;
}

/// 等权投票候选判决：sums/counts 为整数计数的投票总和与次数。
/// @param sums 长度 frameBits 的投票值总和。
/// @param counts 长度 frameBits 的投票次数。
/// @param frameBits 帧比特数。
/// @param opts 已校验的选项。
/// @param blockCount 参与投票的分块总数。
/// @param outConfidence 接收置信度，可为 NULL。
/// @return 返回校验通过的结果对象；失败返回 nil。
static QCBlindWatermarkResult *QCBlindDecodeCandidate(const double *sums,
                                                      const uint32_t *counts,
                                                      int frameBits,
                                                      const QCBlindWatermarkOptions *opts,
                                                      NSUInteger blockCount,
                                                      double *outConfidence) {
    double raw[QCBlindFrameBits];
    for (int i = 0; i < frameBits; i++) {
        raw[i] = counts[i] > 0 ? sums[i] / (double)counts[i] : 0.5;
    }
    return QCBlindDecodeRawVotes(raw, frameBits, opts, blockCount, outConfidence);
}

/// 加权投票候选判决：wSums/wCounts 为按块权重累计的投票值加权和与权重和。
/// @param wSums 长度 frameBits 的加权投票值总和（Σ value·weight）。
/// @param wCounts 长度 frameBits 的权重总和（Σ weight）。
/// @param frameBits 帧比特数。
/// @param opts 已校验的选项。
/// @param blockCount 参与投票的分块总数。
/// @param outConfidence 接收置信度，可为 NULL。
/// @return 返回校验通过的结果对象；失败返回 nil。
static QCBlindWatermarkResult *QCBlindDecodeWeightedCandidate(const double *wSums,
                                                              const double *wCounts,
                                                              int frameBits,
                                                              const QCBlindWatermarkOptions *opts,
                                                              NSUInteger blockCount,
                                                              double *outConfidence) {
    double raw[QCBlindFrameBits];
    for (int i = 0; i < frameBits; i++) {
        raw[i] = wCounts[i] > 0.0 ? wSums[i] / wCounts[i] : 0.5;
    }
    return QCBlindDecodeRawVotes(raw, frameBits, opts, blockCount, outConfidence);
}

#pragma mark - 亮度增益补偿候选（提取端附加回退，不改嵌入位流）

/// 亮度攻击补偿候选：整体亮度乘以 g 后奇异值近似乘以 g，用 d1*g/d2*g 重新解调可恢复量化相位。
/// 与 Python 端 blind.BLIND_DECODE_GAIN_CANDIDATES 逐项对齐。
const double QCBlindDecodeGainCandidatesInternal[] = {1.2, 0.8, 1.1, 0.9};
const NSUInteger QCBlindDecodeGainCandidateCountInternal = 4;

/// 盲水印固定帧缩放恢复候选：常见整体缩放攻击（0.5/0.75/0.9/1.25/1.5）的逆比例。
/// 与 Python 端 watermark.BLIND_SCALE_RECOVERY_FACTORS 逐项对齐。
const double QCBlindScaleRecoveryFactorsInternal[] = {2.0, 4.0 / 3.0, 10.0 / 9.0, 0.8, 2.0 / 3.0, 0.5};
const NSUInteger QCBlindScaleRecoveryFactorCountInternal = 6;

/// 逐块奇异值记录：供增益候选以不同量化步长重新解调（无需重做 DCT/SVD）。
typedef struct {
    double sigma0;
    double sigma1;
    double d1;
    double d2;
    double weight;
    int blockIndex;
    int channel;
} QCBlindSigmaRecord;

/// 串行条带扫描收集逐块奇异值记录（仅增益回退路径使用，不触碰并行分片路径）。
/// @return malloc 分配的记录数组（调用方 free）；失败返回 NULL。
static QCBlindSigmaRecord *QCBlindCollectSigmaRecords(CGImageRef image,
                                                      const QCBlindWatermarkOptions *opts,
                                                      size_t *outCount,
                                                      NSError **error) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    size_t paddedWidth = width + (width & 1);
    size_t paddedHeight = height + (height & 1);
    size_t blockCols = (paddedWidth / 2) / QCBlindBlockSize;
    size_t blockRows = (paddedHeight / 2) / QCBlindBlockSize;
    int channelCount = opts->lumaOnly ? 1 : QCBlindChannelCount;
    size_t capacity = blockRows * blockCols * (size_t)channelCount;
    QCBlindSigmaRecord *records = (QCBlindSigmaRecord *)malloc(capacity * sizeof(QCBlindSigmaRecord));
    if (!records) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead, @"盲水印提取失败：内存分配失败。");
        }
        return NULL;
    }
    QCBlindBandReader reader;
    NSError *initError = nil;
    if (!QCBlindBandReaderInit(&reader, image, &initError)) {
        free(records);
        if (error) { *error = initError; }
        return NULL;
    }
    size_t count = 0;
    for (size_t bi = 0; bi < blockRows; bi++) {
        size_t y0 = bi * QCBlindBandHeight;
        const uint8_t *bandPixels = QCBlindBandReaderLoadBand(&reader, y0, NULL);
        if (!bandPixels) {
            QCBlindBandReaderRelease(&reader);
            free(records);
            if (error) {
                *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead, @"盲水印提取失败：读取图像像素失败。");
            }
            return NULL;
        }
        for (size_t bj = 0; bj < blockCols; bj++) {
            size_t x0 = bj * 8;
            int blockIndex = (int)(bi * blockCols + bj);
            double strengthScale = QCBlindAdaptiveStrengthScaleFromBand(bandPixels, width, height, x0, y0, opts);
            for (int channel = 0; channel < channelCount; channel++) {
                double block[4][4];
                QCBlindCAFromBandTile(bandPixels, width, height, x0, y0, channel, block);
                double sigma0 = 0.0, sigma1 = 0.0, d1 = 0.0, d2 = 0.0;
                double value = QCBlindExtractBlockValueSigma(block, blockIndex, opts, strengthScale,
                                                             &sigma0, &sigma1, &d1, &d2);
                double weight = QCBlindBlockVoteWeight(block, value);
                records[count].sigma0 = sigma0;
                records[count].sigma1 = sigma1;
                records[count].d1 = d1;
                records[count].d2 = d2;
                records[count].weight = weight;
                records[count].blockIndex = blockIndex;
                records[count].channel = channel;
                count++;
            }
        }
    }
    QCBlindBandReaderRelease(&reader);
    *outCount = count;
    return records;
}

/// 标准候选链失败后的亮度增益补偿：一次收集扫描 + 逐增益纯算术重解调。
/// 解调与混合顺序与 QCBlindExtractBlockValueSigma 完全一致，仅把 d1/d2 乘以 gain。
static QCBlindWatermarkResult *QCBlindDecodeGainCandidates(CGImageRef image,
                                                           const QCBlindWatermarkOptions *opts,
                                                           int blockCount) {
    size_t count = 0;
    QCBlindSigmaRecord *records = QCBlindCollectSigmaRecords(image, opts, &count, NULL);
    if (!records || count == 0) {
        free(records);
        return nil;
    }
    NSUInteger totalBlocks = (NSUInteger)blockCount * (opts->lumaOnly ? 1u : (NSUInteger)QCBlindChannelCount);
    QCBlindWatermarkResult *result = nil;
    double sums[QCBlindFrameBits];
    uint32_t counts[QCBlindFrameBits];
    double wSums[QCBlindFrameBits];
    double wCounts[QCBlindFrameBits];
    double lSums[QCBlindFrameBits];
    uint32_t lCounts[QCBlindFrameBits];
    const int frameBitsList[2] = {QCBlindLegacyFrameBits, QCBlindFrameBits};
    for (NSUInteger g = 0; g < QCBlindDecodeGainCandidateCountInternal && !result; g++) {
        double gain = QCBlindDecodeGainCandidatesInternal[g];
        for (int f = 0; f < 2 && !result; f++) {
            int frameBits = frameBitsList[f];
            if (frameBits == QCBlindFrameBits && blockCount < QCBlindFrameBits) {
                continue;
            }
            uint32_t mult = 1u, offset = 0u;
            QCBlindPrepareBitMapping(opts, frameBits, &mult, &offset);
            memset(sums, 0, sizeof(double) * frameBits);
            memset(counts, 0, sizeof(uint32_t) * frameBits);
            memset(wSums, 0, sizeof(double) * frameBits);
            memset(wCounts, 0, sizeof(double) * frameBits);
            memset(lSums, 0, sizeof(double) * frameBits);
            memset(lCounts, 0, sizeof(uint32_t) * frameBits);
            for (size_t i = 0; i < count; i++) {
                const QCBlindSigmaRecord *r = &records[i];
                double d1 = r->d1 * gain;
                double d2 = r->d2 * gain;
                double value = QCBlindDemodulateSigma(r->sigma0, d1);
                if (!opts->fastMode && d2 > 0.0) {
                    double second = QCBlindDemodulateSigma(r->sigma1, d2);
                    value = (value * 3.0 + second) / 4.0;
                }
                if (value < 0.0) { value = 0.0; } else if (value > 1.0) { value = 1.0; }
                int idx = QCBlindBitIndexForBlock(r->blockIndex, mult, offset, frameBits);
                sums[idx] += value;
                counts[idx] += 1;
                wSums[idx] += value * r->weight;
                wCounts[idx] += r->weight;
                if (r->channel == 0) {
                    lSums[idx] += value;
                    lCounts[idx] += 1;
                }
            }
            double confidence = 0.0;
            result = QCBlindDecodeCandidate(sums, counts, frameBits, opts, totalBlocks, &confidence);
            if (!result) {
                result = QCBlindDecodeWeightedCandidate(wSums, wCounts, frameBits, opts,
                                                        (NSUInteger)blockCount, &confidence);
            }
            if (!result && !opts->lumaOnly) {
                result = QCBlindDecodeCandidate(lSums, lCounts, frameBits, opts,
                                                (NSUInteger)blockCount, &confidence);
            }
        }
    }
    free(records);
    return result;
}

#pragma mark - 结果对象

@implementation QCBlindWatermarkResult

/// 内部初始化提取结果。
/// @param payloadData 校验通过的 payload 数据。
/// @param frameBits 命中的帧比特数。
/// @param blockCount 参与投票的三通道分块总数。
/// @param confidence 提取置信度。
/// @return 返回初始化后的结果对象。
- (instancetype)initWithPayloadData:(NSData *)payloadData
                          frameBits:(NSUInteger)frameBits
                         blockCount:(NSUInteger)blockCount
                         confidence:(double)confidence {
    self = [super init];
    if (self) {
        _payloadData = [payloadData copy];
        _text = [[NSString alloc] initWithData:payloadData encoding:NSUTF8StringEncoding];
        _valid = YES;
        _frameBits = frameBits;
        _blockCount = blockCount;
        _confidence = confidence;
    }
    return self;
}

/// 转为字典表示，便于日志与跨进程传输。
/// @return 返回包含 text、payload_length、valid、confidence、block_count、frame_bits 的字典。
- (NSDictionary<NSString *, id> *)jsonDictionary {
    return @{
        @"text": self.text ?: @"",
        @"payload_length": @(self.payloadData.length),
        @"valid": @(self.valid),
        @"confidence": @(self.confidence),
        @"block_count": @(self.blockCount),
        @"frame_bits": @(self.frameBits),
    };
}

@end

#pragma mark - 载体绘制

/// 绘制一版柔和的默认盲水印载体背景（浅蓝到浅紫渐变，叠加半透明圆形与中心卡片）。
/// @param width 图片宽度（像素）。
/// @param height 图片高度（像素）。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 返回 malloc 分配的 RGBA 像素缓冲区（调用方 free）；失败返回 NULL。
static uint8_t *QCBlindCreateCarrierPixels(int width, int height, NSError **error) {
    size_t w = (size_t)width;
    size_t h = (size_t)height;
    uint8_t *pixels = (uint8_t *)calloc(h, w * 4);
    if (!pixels) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"盲水印载体生成失败：内存分配失败。");
        }
        return NULL;
    }
    // 使用跨平台确定性渲染器，保证与 Python 端载体像素逐字节一致。
    QCCarrierRenderPixels(width, height, QCCarrierKindDefault, pixels);
    return pixels;
}

/// 读取 CGImage 为 RGBA8 像素（透明区域按白底合成），行主序、自上而下。
/// @param image 输入图像，不能为 NULL。
/// @param outWidth 接收宽度。
/// @param outHeight 接收高度。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 返回 malloc 分配的 RGBA 像素（调用方 free）；失败返回 NULL。
static uint8_t *QCBlindCopyRGBAPixels(CGImageRef image,
                                      size_t *outWidth,
                                      size_t *outHeight,
                                      NSError **error) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCBlindImageSizeSupported(width, height)) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"水印图片尺寸非法：宽高需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    if (width == 0 || height == 0 || width > SIZE_MAX / 4 / height) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"水印图片读取失败：像素缓冲区大小溢出。");
        }
        return NULL;
    }
    uint8_t *pixels = (uint8_t *)calloc(height, width * 4);
    if (!pixels) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"水印图片读取失败：内存分配失败。");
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
                                                 ((CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                                  kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(pixels);
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"水印图片读取失败：无法创建 RGBA 位图上下文。");
        }
        return NULL;
    }
    CGContextSetRGBFillColor(context, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(context, CGRectMake(0, 0, (CGFloat)width, (CGFloat)height));
    CGContextDrawImage(context, CGRectMake(0, 0, (CGFloat)width, (CGFloat)height), image);
    CGContextRelease(context);
    *outWidth = width;
    *outHeight = height;
    return pixels;
}

#pragma mark - 公开 API

QCBlindWatermarkOptions QCBlindWatermarkOptionsDefault(void) {
    QCBlindWatermarkOptions options;
    options.d1 = 36.0;
    options.d2 = 20.0;
    options.passwordImage = 1;
    options.passwordWatermark = 1;
    options.fastMode = NO;
    options.lumaOnly = NO;
    options.adaptiveStrength = NO;
    options.textureVisibility = NO;
    options.frameEcc = NO;
    options.saturationHeadroom = NO;
    options.highlightHeadroom = NO;
    options.visibilityOptimized = NO;
    options.downscaleRobust = NO;
    return options;
}

CGImageRef QCBlindWatermarkEmbedImageData(CGImageRef image,
                                          NSData *payloadData,
                                          const QCBlindWatermarkOptions *opts,
                                          NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorNilImage,
                                      @"盲水印生成失败：输入图像为空。");
        }
        return NULL;
    }
    NSData *payload = [payloadData copy];
    QCBlindWatermarkOptions resolved;
    if (!QCBlindResolveOptions(opts, &resolved, error)) {
        return NULL;
    }
    uint8_t frame[QCBlindFrameBytes];
    int frameBits = 0;
    if (!QCBlindBuildFrame(payload, frame, &frameBits, resolved.frameEcc, error)) {
        return NULL;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCBlindValidateImageSize(width, height, frameBits, error)) {
        return NULL;
    }
    if (resolved.downscaleRobust) {
        size_t halfW = width / 2;
        size_t halfH = height / 2;
        if (halfW < 1 || halfH < 1 || !QCBlindValidateImageSize(halfW, halfH, frameBits, NULL)) {
            if (error) {
                *error = QCBlindMakeError(QCBlindWatermarkErrorImageTooSmall,
                                          @"盲水印生成失败：downscaleRobust 需要分辨率为最低要求的两倍（半分辨率仍需容纳完整帧）。");
            }
            return NULL;
        }
        size_t pixelWidth = 0, pixelHeight = 0;
        uint8_t *sourceRGBA = QCBlindCopyRGBAPixels(image, &pixelWidth, &pixelHeight, error);
        if (!sourceRGBA) {
            return NULL;
        }
        if (pixelWidth != width || pixelHeight != height) {
            free(sourceRGBA);
            if (error) {
                *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                          @"盲水印生成失败：无法读取原图 RGBA 像素。");
            }
            return NULL;
        }
        size_t fullLength = width * height * 4;
        size_t halfLength = halfW * halfH * 4;
        uint8_t *baseFull = (uint8_t *)malloc(fullLength);
        uint8_t *halfBase = (uint8_t *)malloc(halfLength);
        uint8_t *halfOwned = (uint8_t *)malloc(halfLength);
        uint8_t *outputFull = (uint8_t *)malloc(fullLength);
        if (!baseFull || !halfBase || !halfOwned || !outputFull) {
            free(sourceRGBA); free(baseFull); free(halfBase); free(halfOwned); free(outputFull);
            if (error) {
                *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                          @"盲水印生成失败：downscaleRobust 像素缓冲区内存分配失败。");
            }
            return NULL;
        }
        double extreme = 0.0;
        QCBlindCorePrepareDownscaleBaseRGB(sourceRGBA, baseFull, (int)width, (int)height, &extreme);
        free(sourceRGBA);
        QCBlindCoreHalfBoxRGBA(baseFull, (int)width, (int)height, halfBase);
        memcpy(halfOwned, halfBase, halfLength);
        CGImageRef halfImage = QCBlindCreateImageFromOwnedPixels(halfOwned, halfW, halfH, error);
        halfOwned = NULL;
        if (!halfImage) {
            free(baseFull); free(halfBase); free(outputFull);
            return NULL;
        }
        QCBlindWatermarkOptions halfOpts = resolved;
        halfOpts.downscaleRobust = NO;
        CGImageRef halfEmbeddedImage = QCBlindWatermarkEmbedImageData(halfImage, payload, &halfOpts, error);
        CGImageRelease(halfImage);
        if (!halfEmbeddedImage) {
            free(baseFull); free(halfBase); free(outputFull);
            return NULL;
        }
        CFDataRef halfEmbeddedData = CGDataProviderCopyData(CGImageGetDataProvider(halfEmbeddedImage));
        if (!halfEmbeddedData || CFDataGetLength(halfEmbeddedData) != (CFIndex)halfLength) {
            if (halfEmbeddedData) {
                CFRelease(halfEmbeddedData);
            }
            CGImageRelease(halfEmbeddedImage);
            free(baseFull); free(halfBase); free(outputFull);
            if (error) {
                *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                          @"盲水印生成失败：downscaleRobust 无法读取半分辨率嵌入结果。");
            }
            return NULL;
        }
        double amplitude = (extreme > 0.5) ? 1.7 : 1.0;
        QCBlindCoreComposeDownscaleRobust(baseFull, halfBase,
                                         (const uint8_t *)CFDataGetBytePtr(halfEmbeddedData),
                                         (int)width, (int)height, amplitude, outputFull);
        CFRelease(halfEmbeddedData);
        CGImageRelease(halfEmbeddedImage);
        free(baseFull);
        free(halfBase);
        return QCBlindCreateImageFromOwnedPixels(outputFull, width, height, error);
    }
    QCBlindInitDCT();
    uint8_t frameBitValues[QCBlindFrameBits];
    memset(frameBitValues, 0, sizeof(frameBitValues));
    QCBlindFrameToBits(frame, frameBits / 8, frameBitValues);
    int wmPerm[QCBlindFrameBits];
    QCBlindBuildWatermarkPermutation(resolved.passwordWatermark, frameBits, wmPerm);
    uint8_t shuffledBits[QCBlindFrameBits];
    memset(shuffledBits, 0, sizeof(shuffledBits));
    for (int i = 0; i < frameBits; i++) {
        shuffledBits[i] = frameBitValues[wmPerm[i]];
    }
    return QCBlindEmbedBitsBanded(image, shuffledBits, frameBits, YES, &resolved, error);
}

CGImageRef QCBlindWatermarkEmbedImage(CGImageRef image,
                                      NSString *payload,
                                      const QCBlindWatermarkOptions *opts,
                                      NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!payload || payload.length == 0) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidPayload,
                                      @"盲水印生成失败：载荷不能为空。");
        }
        return NULL;
    }
    NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding];
    if (!data || data.length == 0) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidPayload,
                                      @"盲水印生成失败：载荷无法按 UTF-8 编码。");
        }
        return NULL;
    }
    return QCBlindWatermarkEmbedImageData(image, data, opts, error);
}

/// 生成中性灰调用背景载体像素，供自由水印/扩展水印嵌入使用。
/// 相比浅色默认载体，中性灰度可显著减少大容量嵌入时的像素截断，降低提取误码。
/// @param width 图像宽度（像素）。
/// @param height 图像高度（像素）。
/// @param error 失败时写入错误对象，可为 NULL。
/// @return 返回 malloc 分配的 RGBA8 像素缓冲区（调用方 free）；失败返回 NULL。
static uint8_t *QCBlindCreateNeutralCarrierPixels(int width, int height, NSError **error) {
    size_t w = (size_t)width;
    size_t h = (size_t)height;
    uint8_t *pixels = (uint8_t *)calloc(h, w * 4);
    if (!pixels) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"盲水印载体生成失败：内存分配失败。");
        }
        return NULL;
    }
    // 使用跨平台确定性渲染器，保证与 Python 端载体像素逐字节一致。
    QCCarrierRenderPixels(width, height, QCCarrierKindNeutral, pixels);
    return pixels;
}

CGImageRef QCBlindWatermarkCreateBlankCarrierImage(int width, int height, NSError **error) {
    if (error) {
        *error = nil;
    }
    int resolvedWidth = (width == 0) ? QCBlindWatermarkDefaultCarrierSize : width;
    int resolvedHeight = (height == 0) ? QCBlindWatermarkDefaultCarrierSize : height;
    if (resolvedWidth <= 0 || resolvedHeight <= 0 ||
        !QCBlindImageSizeSupported((size_t)resolvedWidth, (size_t)resolvedHeight)) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"盲水印载体生成失败：尺寸需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    uint8_t *pixels = QCBlindCreateNeutralCarrierPixels(resolvedWidth, resolvedHeight, error);
    if (!pixels) {
        return NULL;
    }
    return QCBlindCreateImageFromOwnedPixels(pixels, (size_t)resolvedWidth, (size_t)resolvedHeight, error);
}

CGImageRef QCBlindWatermarkCreateCarrierImage(NSString *payload,
                                              int width,
                                              int height,
                                              const QCBlindWatermarkOptions *opts,
                                              NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!payload || payload.length == 0) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidPayload,
                                      @"盲水印载体生成失败：载荷不能为空。");
        }
        return NULL;
    }
    NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding];
    QCBlindWatermarkOptions resolved;
    if (!QCBlindResolveOptions(opts, &resolved, error)) {
        return NULL;
    }
    uint8_t frame[QCBlindFrameBytes];
    int frameBits = 0;
    if (!data || !QCBlindBuildFrame(data, frame, &frameBits, resolved.frameEcc, error)) {
        if (error && !*error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidPayload,
                                      @"盲水印载体生成失败：载荷无法按 UTF-8 编码。");
        }
        return NULL;
    }
    (void)frame;
    int resolvedWidth = (width == 0) ? QCBlindWatermarkDefaultCarrierSize : width;
    int resolvedHeight = (height == 0) ? QCBlindWatermarkDefaultCarrierSize : height;
    if (resolvedWidth <= 0 || resolvedHeight <= 0 ||
        !QCBlindImageSizeSupported((size_t)resolvedWidth, (size_t)resolvedHeight)) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"盲水印载体生成失败：尺寸需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    if (!QCBlindValidateImageSize((size_t)resolvedWidth, (size_t)resolvedHeight, frameBits, error)) {
        return NULL;
    }
    QCBlindInitDCT();
    uint8_t *pixels = QCBlindCreateCarrierPixels(resolvedWidth, resolvedHeight, error);
    if (!pixels) {
        return NULL;
    }
    CGImageRef carrier = QCBlindCreateImageFromOwnedPixels(pixels, (size_t)resolvedWidth, (size_t)resolvedHeight, error);
    if (!carrier) {
        return NULL;
    }
    CGImageRef result = QCBlindWatermarkEmbedImageData(carrier, data, &resolved, error);
    CGImageRelease(carrier);
    return result;
}

NSData *QCBlindWatermarkGeneratePNGData(NSString *payload,
                                        int width,
                                        int height,
                                        const QCBlindWatermarkOptions *opts,
                                        NSError **error) {
    if (error) {
        *error = nil;
    }
    CGImageRef image = QCBlindWatermarkCreateCarrierImage(payload, width, height, opts, error);
    if (!image) {
        return nil;
    }
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,
                                                                         CFSTR("public.png"),
                                                                         1,
                                                                         NULL);
    if (!destination) {
        CGImageRelease(image);
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageWrite,
                                      @"盲水印 PNG 编码失败：无法创建输出目标。");
        }
        return nil;
    }
    CGImageDestinationAddImage(destination, image, NULL);
    BOOL success = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    CGImageRelease(image);
    if (!success) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageWrite,
                                      @"盲水印 PNG 编码失败。");
        }
        return nil;
    }
    return [data copy];
}

BOOL QCBlindWatermarkWritePNGDataToFile(NSString *payload,
                                        NSString *filePath,
                                        int width,
                                        int height,
                                        const QCBlindWatermarkOptions *opts,
                                        NSError **error) {
    if (error) {
        *error = nil;
    }
    if (filePath.length == 0) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"盲水印保存失败：输出路径为空。");
        }
        return NO;
    }
    NSError *dataError = nil;
    NSData *png = QCBlindWatermarkGeneratePNGData(payload, width, height, opts, &dataError);
    if (!png) {
        if (error) {
            *error = dataError;
        }
        return NO;
    }
    NSError *writeError = nil;
    BOOL ok = [png writeToFile:filePath options:NSDataWritingAtomic error:&writeError];
    if (!ok) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageWrite,
                                      writeError.localizedDescription ?: @"盲水印文件写入失败。");
        }
    }
    return ok;
}

/// P14/P2：在旧候选链全部失败后，对单帧按通道票分布分离度排序尝试单通道与 top 融合（Y/U/V 自适应）。
/// 与 Python 端 blind._decode_channel_adaptive 对齐：必须通过原有帧头与 CRC/RS 校验。
static QCBlindWatermarkResult *QCBlindDecodeChannelAdaptiveFrame(double sums[QCBlindChannelCount][QCBlindFrameBits],
                                                                 const uint32_t counts[QCBlindChannelCount][QCBlindFrameBits],
                                                                 int frameBits,
                                                                 const QCBlindWatermarkOptions *opts,
                                                                 NSUInteger blockCount) {
    double separation[QCBlindChannelCount] = {0.0, 0.0, 0.0};
    int order[QCBlindChannelCount] = {0, 1, 2};
    for (int c = 0; c < QCBlindChannelCount; c++) {
        double acc = 0.0;
        for (int b = 0; b < frameBits; b++) {
            double avg = counts[c][b] > 0 ? sums[c][b] / (double)counts[c][b] : 0.5;
            if (avg < 0.0) { avg = 0.0; } else if (avg > 1.0) { avg = 1.0; }
            acc += fabs(avg - 0.5);
        }
        separation[c] = acc / (double)frameBits;
    }
    for (int i = 0; i < QCBlindChannelCount; i++) {
        for (int j = i + 1; j < QCBlindChannelCount; j++) {
            if (separation[order[j]] > separation[order[i]]) {
                int tmp = order[i];
                order[i] = order[j];
                order[j] = tmp;
            }
        }
    }
    double confidence = 0.0;
    for (int k = 0; k < QCBlindChannelCount; k++) {
        int c = order[k];
        QCBlindWatermarkResult *result = QCBlindDecodeCandidate(sums[c], counts[c], frameBits, opts, blockCount, &confidence);
        if (result) {
            return result;
        }
    }
    for (int top = 2; top <= QCBlindChannelCount; top++) {
        double fusedSums[QCBlindFrameBits];
        double fusedCounts[QCBlindFrameBits];
        memset(fusedSums, 0, sizeof(double) * (size_t)frameBits);
        memset(fusedCounts, 0, sizeof(double) * (size_t)frameBits);
        for (int k = 0; k < top; k++) {
            int c = order[k];
            double weight = separation[c] > 1e-6 ? separation[c] : 1e-6;
            for (int b = 0; b < frameBits; b++) {
                fusedSums[b] += sums[c][b] * weight;
                fusedCounts[b] += (double)counts[c][b] * weight;
            }
        }
        QCBlindWatermarkResult *result = QCBlindDecodeWeightedCandidate(fusedSums, fusedCounts, frameBits, opts, blockCount, &confidence);
        if (result) {
            return result;
        }
    }
    return nil;
}

/// 逐通道自适应候选扫描：串行条带读取，分别累计 Y/U/V 的 256/512 帧投票，仅回退路径调用。
static QCBlindWatermarkResult *QCBlindDecodeChannelAdaptiveCandidates(CGImageRef image,
                                                                      const QCBlindWatermarkOptions *opts,
                                                                      int blockCount) {
    if (!opts || opts->lumaOnly || blockCount <= 0) {
        return nil;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    size_t paddedWidth = width + (width & 1);
    size_t paddedHeight = height + (height & 1);
    size_t blockCols = (paddedWidth / 2) / QCBlindBlockSize;
    size_t blockRows = (paddedHeight / 2) / QCBlindBlockSize;
    double sums256[QCBlindChannelCount][QCBlindFrameBits];
    uint32_t counts256[QCBlindChannelCount][QCBlindFrameBits];
    double sums512[QCBlindChannelCount][QCBlindFrameBits];
    uint32_t counts512[QCBlindChannelCount][QCBlindFrameBits];
    memset(sums256, 0, sizeof(sums256));
    memset(counts256, 0, sizeof(counts256));
    memset(sums512, 0, sizeof(sums512));
    memset(counts512, 0, sizeof(counts512));
    BOOL has512 = blockCount >= QCBlindFrameBits;
    uint32_t mult256 = 1u, offset256 = 0u, mult512 = 1u, offset512 = 0u;
    QCBlindPrepareBitMapping(opts, QCBlindLegacyFrameBits, &mult256, &offset256);
    QCBlindPrepareBitMapping(opts, QCBlindFrameBits, &mult512, &offset512);
    QCBlindBandReader reader;
    NSError *initError = nil;
    if (!QCBlindBandReaderInit(&reader, image, &initError)) {
        return nil;
    }
    for (size_t bi = 0; bi < blockRows; bi++) {
        size_t y0 = bi * QCBlindBandHeight;
        const uint8_t *bandPixels = QCBlindBandReaderLoadBand(&reader, y0, NULL);
        if (!bandPixels) {
            QCBlindBandReaderRelease(&reader);
            return nil;
        }
        for (size_t bj = 0; bj < blockCols; bj++) {
            size_t x0 = bj * 8;
            int blockIndex = (int)(bi * blockCols + bj);
            double strengthScale = QCBlindAdaptiveStrengthScaleFromBand(bandPixels, width, height, x0, y0, opts);
            for (int channel = 0; channel < QCBlindChannelCount; channel++) {
                double block[4][4];
                QCBlindCAFromBandTile(bandPixels, width, height, x0, y0, channel, block);
                double value = QCBlindExtractBlockValue(block, blockIndex, opts, strengthScale);
                int idx256 = QCBlindBitIndexForBlock(blockIndex, mult256, offset256, QCBlindLegacyFrameBits);
                sums256[channel][idx256] += value;
                counts256[channel][idx256] += 1;
                if (has512) {
                    int idx512 = QCBlindBitIndexForBlock(blockIndex, mult512, offset512, QCBlindFrameBits);
                    sums512[channel][idx512] += value;
                    counts512[channel][idx512] += 1;
                }
            }
        }
    }
    QCBlindBandReaderRelease(&reader);
    QCBlindWatermarkResult *result = QCBlindDecodeChannelAdaptiveFrame(sums256, counts256,
                                                                       QCBlindLegacyFrameBits, opts,
                                                                       (NSUInteger)blockCount);
    if (!result && has512) {
        result = QCBlindDecodeChannelAdaptiveFrame(sums512, counts512,
                                                   QCBlindFrameBits, opts,
                                                   (NSUInteger)blockCount);
    }
    return result;
}

static QCBlindWatermarkResult *QCBlindWatermarkExtractWithGainsInternal(CGImageRef image,
                                                                        const QCBlindWatermarkOptions *opts,
                                                                        BOOL tryGains,
                                                                        BOOL allowDownscale,
                                                                        BOOL channelAdaptive,
                                                                        NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorNilImage,
                                      @"盲水印提取失败：输入图像为空。");
        }
        return nil;
    }
    QCBlindWatermarkOptions resolved;
    if (!QCBlindResolveOptions(opts, &resolved, error)) {
        return nil;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCBlindValidateImageSize(width, height, QCBlindLegacyFrameBits, error)) {
        return nil;
    }
    QCBlindInitDCT();
    double sums256[QCBlindLegacyFrameBits];
    uint32_t counts256[QCBlindLegacyFrameBits];
    double sums512[QCBlindFrameBits];
    uint32_t counts512[QCBlindFrameBits];
    double wSums256[QCBlindLegacyFrameBits];
    double wCounts256[QCBlindLegacyFrameBits];
    double wSums512[QCBlindFrameBits];
    double wCounts512[QCBlindFrameBits];
    int blockCount = 0;
    BOOL ok = QCBlindAccumulateVotes(image, &resolved,
                                     sums256, counts256,
                                     sums512, counts512,
                                     wSums256, wCounts256,
                                     wSums512, wCounts512,
                                     &blockCount, error);
    if (!ok) {
        if (error && !*error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"盲水印提取失败：分块变换内存分配失败。");
        }
        return nil;
    }
    NSUInteger totalBlocks = (NSUInteger)blockCount * (resolved.lumaOnly ? 1u : (NSUInteger)QCBlindChannelCount);
    double confidence = 0.0;
    QCBlindWatermarkResult *result = QCBlindDecodeCandidate(sums256, counts256,
                                                            QCBlindLegacyFrameBits,
                                                            &resolved, totalBlocks,
                                                            &confidence);
    if (!result) {
        // 加权投票作为等权失败的补充候选：JPEG 等有损压缩下置信度更高，不替换等权结果。
        result = QCBlindDecodeWeightedCandidate(wSums256, wCounts256,
                                                QCBlindLegacyFrameBits,
                                                &resolved, (NSUInteger)blockCount,
                                                &confidence);
    }
    if (!result && blockCount >= QCBlindFrameBits) {
        result = QCBlindDecodeCandidate(sums512, counts512,
                                        QCBlindFrameBits,
                                        &resolved, totalBlocks,
                                        &confidence);
        if (!result) {
            result = QCBlindDecodeWeightedCandidate(wSums512, wCounts512,
                                                    QCBlindFrameBits,
                                                    &resolved, (NSUInteger)blockCount,
                                                    &confidence);
        }
    }
    if (!result && tryGains) {
        // 亮度增益补偿：标准候选链全部失败后追加，成功路径与旧行为完全一致。
        result = QCBlindDecodeGainCandidates(image, &resolved, blockCount);
    }
    if (!result && allowDownscale) {
        // 0.5× 下采样候选（downscaleRobust 未攻击图回退）：对原图做 2×2 盒式半尺寸后按原流程提取，只尝试一次。
        size_t halfW = width / 2;
        size_t halfH = height / 2;
        if (halfW >= 1 && halfH >= 1 &&
            QCBlindValidateImageSize(halfW, halfH, QCBlindLegacyFrameBits, NULL)) {
            size_t srcW = 0, srcH = 0;
            uint8_t *rgba = QCBlindCopyRGBAPixels(image, &srcW, &srcH, NULL);
            if (rgba && srcW == width && srcH == height) {
                size_t halfLength = halfW * halfH * 4;
                uint8_t *halfRGBA = (uint8_t *)malloc(halfLength);
                uint8_t *halfOwned = (uint8_t *)malloc(halfLength);
                if (halfRGBA && halfOwned) {
                    QCBlindCoreHalfBoxRGBA(rgba, (int)width, (int)height, halfRGBA);
                    memcpy(halfOwned, halfRGBA, halfLength);
                    CGImageRef halfImage = QCBlindCreateImageFromOwnedPixels(halfOwned, halfW, halfH, NULL);
                    if (halfImage) {
                        NSError *halfError = nil;
                        result = QCBlindWatermarkExtractWithGainsInternal(halfImage, &resolved,
                                                                          tryGains, NO, channelAdaptive, &halfError);
                        CGImageRelease(halfImage);
                    }
                } else {
                    free(halfOwned);
                }
                free(halfRGBA);
            }
            free(rgba);
        }
    }
    if (!result && channelAdaptive) {
        // P14/P2：旧候选链（含增益/下采样）全部失败后追加逐通道自适应候选（默认关闭）。
        result = QCBlindDecodeChannelAdaptiveCandidates(image, &resolved, blockCount);
    }
    if (!result) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorNotDetected,
                                      @"盲水印提取失败：未检测到有效水印，或图片经过强裁剪/强几何变形、密码不匹配。");
        }
        return nil;
    }
    return result;
}

QCBlindWatermarkResult *QCBlindWatermarkExtractWithGains(CGImageRef image,
                                                         const QCBlindWatermarkOptions *opts,
                                                         BOOL tryGains,
                                                         NSError **error) {
    return QCBlindWatermarkExtractWithGainsInternal(image, opts, tryGains, YES, NO, error);
}

QCBlindWatermarkResult *QCBlindWatermarkExtract(CGImageRef image,
                                                const QCBlindWatermarkOptions *opts,
                                                NSError **error) {
    return QCBlindWatermarkExtractWithGains(image, opts, NO, error);
}

QCBlindWatermarkResult *QCBlindWatermarkExtractAdaptive(CGImageRef image,
                                                        const QCBlindWatermarkOptions *opts,
                                                        NSError **error) {
    // 实验开关：旧候选链能命中时结果与 QCBlindWatermarkExtract 完全一致，仅失败后追加逐通道候选。
    return QCBlindWatermarkExtractWithGainsInternal(image, opts, NO, YES, YES, error);
}

#pragma mark - 自由水印（字符串 / 图片 / 比特）

/// 将字符串按 UTF-8 大端比特流展开，并去掉最高位前导 0（与 blind_watermark read_wm(mode='str') 的有效位一致）。
/// @param text 水印文本，不能为空。
/// @param outBitCount 接收有效比特数，可为 NULL。
/// @param error 文本为空或无法编码时写入错误对象。
/// @return 返回长度 outBitCount、每字节 0/1 的比特数组；失败返回 nil。
static NSData *QCBlindRawBitsFromString(NSString *text, int *outBitCount, NSError **error) {
    if (!text || text.length == 0) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidPayload,
                                      @"自由水印生成失败：文本不能为空。");
        }
        return nil;
    }
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (data.length == 0) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidPayload,
                                      @"自由水印生成失败：文本无法按 UTF-8 编码。");
        }
        return nil;
    }
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;
    NSUInteger first = 0;
    while (first < length && bytes[first] == 0) {
        first++;
    }
    if (first == length) {
        // 全部字节为 0 时按整数 0 处理，保留 1 个有效比特 0。
        uint8_t zero = 0;
        if (outBitCount) {
            *outBitCount = 1;
        }
        return [NSData dataWithBytes:&zero length:1];
    }
    uint8_t firstByte = bytes[first];
    int leadingZeros = 0;
    for (int bit = 7; bit >= 0; bit--) {
        if ((firstByte >> bit) & 1) {
            break;
        }
        leadingZeros++;
    }
    int bitCount = (int)((length - first) * 8) - leadingZeros;
    NSMutableData *bits = [NSMutableData dataWithLength:(NSUInteger)bitCount];
    uint8_t *out = (uint8_t *)bits.mutableBytes;
    NSUInteger writeIndex = 0;
    for (NSUInteger byteIndex = first; byteIndex < length; byteIndex++) {
        uint8_t value = bytes[byteIndex];
        int startBit = (byteIndex == first) ? (7 - leadingZeros) : 7;
        for (int bit = startBit; bit >= 0; bit--) {
            out[writeIndex++] = (uint8_t)((value >> bit) & 1);
        }
    }
    if (outBitCount) {
        *outBitCount = bitCount;
    }
    return [bits copy];
}

/// 读取 CGImage 为 8 位灰度像素（透明区域按白底合成），行主序、自上而下。
/// @param image 输入图像，不能为 NULL。
/// @param outWidth 接收宽度。
/// @param outHeight 接收高度。
/// @param error 失败时写入错误对象。
/// @return 返回 malloc 分配的灰度像素（调用方 free）；失败返回 NULL。
static uint8_t *QCBlindCopyGrayscalePixels(CGImageRef image,
                                           size_t *outWidth,
                                           size_t *outHeight,
                                           NSError **error) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCBlindImageSizeSupported(width, height)) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"水印图片尺寸非法：宽高需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    uint8_t *pixels = (uint8_t *)calloc(height, width);
    if (!pixels) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"水印图片读取失败：内存分配失败。");
        }
        return NULL;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(pixels,
                                                 width,
                                                 height,
                                                 8,
                                                 width,
                                                 colorSpace,
                                                 (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(pixels);
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"水印图片读取失败：无法创建灰度位图上下文。");
        }
        return NULL;
    }
    CGContextSetGrayFillColor(context, 1.0, 1.0);
    CGContextFillRect(context, CGRectMake(0, 0, (CGFloat)width, (CGFloat)height));
    CGContextDrawImage(context, CGRectMake(0, 0, (CGFloat)width, (CGFloat)height), image);
    CGContextRelease(context);
    *outWidth = width;
    *outHeight = height;
    return pixels;
}

/// 将自由水印比特嵌入图片的公共实现。
/// @param image 输入图像，不能为 NULL。
/// @param originalBits 原始水印比特数组，每字节 0/1。
/// @param bitCount 比特数，必须大于 0 且严格小于图片 4×4 分块数（原版 wm_size < block_num）。
/// @param resolved 已校验的嵌入选项。
/// @param error 失败时写入错误对象。
/// @return 返回嵌入后的新 CGImageRef；失败返回 NULL。
/// 签名标注 CF_RETURNS_RETAINED：函数名不含 Create，但语义为 Create 契约（+1 所有权）；
/// 上游公开 API（QCBlindWatermarkEmbedBits 等）已在头文件声明同一契约，这里保持链路一致。
static CGImageRef QCBlindEmbedRawBitsInternal(CGImageRef image,
                                              const uint8_t *originalBits,
                                              int bitCount,
                                              const QCBlindWatermarkOptions *resolved,
                                              NSError **error) CF_RETURNS_RETAINED {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    long long capacity = QCBlindBlockCountForSize(width, height);
    if (bitCount <= 0 || capacity <= (long long)bitCount) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageTooSmall,
                                      [NSString stringWithFormat:
                                       @"自由水印生成失败：图片最多容纳 %lld 个比特，当前水印需要 %d 个比特。",
                                       capacity > 0 ? capacity - 1 : 0, bitCount]);
        }
        return NULL;
    }
    int *perm = (int *)malloc((size_t)bitCount * sizeof(int));
    uint8_t *shuffledBits = (uint8_t *)malloc((size_t)bitCount);
    if (!perm || !shuffledBits) {
        free(perm);
        free(shuffledBits);
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"自由水印生成失败：内存分配失败。");
        }
        return NULL;
    }
    QCBlindBuildWatermarkPermutation(resolved->passwordWatermark, bitCount, perm);
    for (int i = 0; i < bitCount; i++) {
        shuffledBits[i] = originalBits[perm[i]] & 1;
    }
    free(perm);

    CGImageRef result = QCBlindEmbedBitsBanded(image, shuffledBits, bitCount, NO, resolved, error);
    free(shuffledBits);
    return result;
}

/// 判断 4×4 低频分块是否属于纯黑或纯白的填充背景（例如截图留白、裁剪恢复时的黑色画布）。
/// 这类分块没有承载有效水印信号，若参与平均会向缺失比特系统性投票，导致裁剪/截图恢复失败；
/// 提取时直接跳过可以只依赖真实内容区域的重复比特。
/// @param block 4×4 低频分块系数。
/// @return 属于纯黑/纯白均匀填充返回 YES；否则返回 NO。
static BOOL QCBlindBlockIsUniformFill(const double block[4][4]) {
    double sum = 0.0;
    double sumSq = 0.0;
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            double v = block[r][c];
            sum += v;
            sumSq += v * v;
        }
    }
    double mean = sum / 16.0;
    double variance = sumSq / 16.0 - mean * mean;
    double meanY = mean * 0.5;
    return variance < 1.0 && (meanY < 2.0 || meanY > 253.0);
}

/// 计算单个 4×4 低频分块在加权投票中的可靠性权重。
/// 亮部/暗部接近像素截断、纹理过于平坦或软投票值靠近 0.5 决策边界的块权重更低，
/// 纹理丰富且未饱和的块权重更高；权重仅用于额外候选，不改变原版等权平均结果。
/// @param block 4×4 低频分块系数。
/// @param value 当前块解调得到的 0..1 软投票值。
/// @return 返回大于 0 的权重。
static double QCBlindBlockVoteWeight(const double block[4][4], double value) {
    double sum = 0.0;
    double sumSq = 0.0;
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            double v = block[r][c];
            sum += v;
            sumSq += v * v;
        }
    }
    double mean = sum / 16.0;
    double variance = sumSq / 16.0 - mean * mean;
    if (variance < 0.0) {
        variance = 0.0;
    }
    // 4×4 cA 系数均值约为像素均值的 2 倍（每个系数是 2×2 像素和的一半）。
    double meanY = mean * 0.5;
    double clipWeight = 1.0;
    if (meanY > 235.0) {
        clipWeight = (255.0 - meanY) / 20.0;
    } else if (meanY < 20.0) {
        clipWeight = meanY / 20.0;
    }
    if (clipWeight < 0.05) {
        clipWeight = 0.05;
    } else if (clipWeight > 1.0) {
        clipWeight = 1.0;
    }
    double texture = variance / 400.0;
    if (texture > 1.0) {
        texture = 1.0;
    }
    double textureWeight = 0.35 + 0.65 * texture;
    double confidence = fabs(value - 0.5) * 2.0;
    if (confidence > 1.0) {
        confidence = 1.0;
    }
    double confidenceWeight = 0.5 + 0.5 * confidence;
    return clipWeight * textureWeight * confidenceWeight;
}

/// 提取指定比特数的自由水印解密后平均投票值（等权与可靠性加权两套）。
/// @param image 输入图像，不能为 NULL。
/// @param bitCount 比特数，必须大于 0 且严格小于图片 4×4 分块数（原版 wm_size < block_num）。
/// @param resolved 已校验的提取选项。
/// @param outWeightedDecrypted 成功时写入 malloc 分配的加权平均值数组（调用方 free），可为 NULL。
/// @param outTotalBlocks 接收三通道参与投票的分块总数，可为 NULL。
/// @param error 失败时写入错误对象。
/// @return 返回 malloc 分配的长度 bitCount 的等权平均值数组（调用方 free）；失败返回 NULL。
static double *QCBlindExtractRawAveragesInternal(CGImageRef image,
                                                 int bitCount,
                                                 const QCBlindWatermarkOptions *resolved,
                                                 double **outWeightedDecrypted,
                                                 NSUInteger *outTotalBlocks,
                                                 NSError **error) {
    if (outWeightedDecrypted) {
        *outWeightedDecrypted = NULL;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    long long capacity = QCBlindBlockCountForSize(width, height);
    if (bitCount <= 0 || capacity <= (long long)bitCount) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageTooSmall,
                                      [NSString stringWithFormat:
                                       @"自由水印提取失败：图片最多容纳 %lld 个比特，当前需要 %d 个比特。",
                                       capacity > 0 ? capacity - 1 : 0, bitCount]);
        }
        return NULL;
    }
    double *sums = (double *)calloc((size_t)bitCount, sizeof(double));
    uint32_t *counts = (uint32_t *)calloc((size_t)bitCount, sizeof(uint32_t));
    double *weightedSums = (double *)calloc((size_t)bitCount, sizeof(double));
    double *weightedCounts = (double *)calloc((size_t)bitCount, sizeof(double));
    double *averages = (double *)malloc((size_t)bitCount * sizeof(double));
    double *weightedAverages = (double *)malloc((size_t)bitCount * sizeof(double));
    int *perm = (int *)malloc((size_t)bitCount * sizeof(int));
    double *decrypted = (double *)malloc((size_t)bitCount * sizeof(double));
    double *weightedDecrypted = (double *)malloc((size_t)bitCount * sizeof(double));
    if (!sums || !counts || !weightedSums || !weightedCounts || !averages || !weightedAverages ||
        !perm || !decrypted || !weightedDecrypted) {
        free(sums);
        free(counts);
        free(weightedSums);
        free(weightedCounts);
        free(averages);
        free(weightedAverages);
        free(perm);
        free(decrypted);
        free(weightedDecrypted);
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"自由水印提取失败：内存分配失败。");
        }
        return NULL;
    }

    QCBlindBandReader reader;
    if (!QCBlindBandReaderInit(&reader, image, error)) {
        free(sums);
        free(counts);
        free(weightedSums);
        free(weightedCounts);
        free(averages);
        free(weightedAverages);
        free(perm);
        free(decrypted);
        free(weightedDecrypted);
        return NULL;
    }
    size_t paddedWidth = width + (width & 1);
    size_t paddedHeight = height + (height & 1);
    size_t blockCols = (paddedWidth / 2) / QCBlindBlockSize;
    size_t blockRows = (paddedHeight / 2) / QCBlindBlockSize;
    int perChannelBlocks = (int)(blockRows * blockCols);
    for (size_t bi = 0; bi < blockRows; bi++) {
        size_t y0 = bi * QCBlindBandHeight;
        const uint8_t *bandPixels = QCBlindBandReaderLoadBand(&reader, y0, NULL);
        if (!bandPixels) {
            QCBlindBandReaderRelease(&reader);
            free(sums);
            free(counts);
            free(weightedSums);
            free(weightedCounts);
            free(averages);
            free(weightedAverages);
            free(perm);
            free(decrypted);
            free(weightedDecrypted);
            if (error && !*error) {
                *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                          @"自由水印提取失败：读取图像像素失败。");
            }
            return NULL;
        }
        for (size_t bj = 0; bj < blockCols; bj++) {
            size_t x0 = bj * 8;
            int blockIndex = (int)(bi * blockCols + bj);
            int bitIndex = blockIndex % bitCount;
            int channelCount = resolved->lumaOnly ? 1 : QCBlindChannelCount;
            double strengthScale = QCBlindAdaptiveStrengthScaleFromBand(bandPixels, width, height, x0, y0, resolved);
            for (int channel = 0; channel < channelCount; channel++) {
                double block[4][4];
                QCBlindCAFromBandTile(bandPixels, width, height, x0, y0, channel, block);
                if (QCBlindBlockIsUniformFill(block)) {
                    continue;
                }
                double value = QCBlindExtractBlockValue(block, blockIndex, resolved, strengthScale);
                double weight = QCBlindBlockVoteWeight(block, value);
                sums[bitIndex] += value;
                counts[bitIndex] += 1u;
                weightedSums[bitIndex] += value * weight;
                weightedCounts[bitIndex] += weight;
            }
        }
    }
    QCBlindBandReaderRelease(&reader);

    for (int i = 0; i < bitCount; i++) {
        averages[i] = counts[i] > 0u ? sums[i] / (double)counts[i] : 0.5;
        weightedAverages[i] = weightedCounts[i] > 1e-12
            ? weightedSums[i] / weightedCounts[i]
            : averages[i];
    }
    QCBlindBuildWatermarkPermutation(resolved->passwordWatermark, bitCount, perm);
    for (int i = 0; i < bitCount; i++) {
        decrypted[perm[i]] = averages[i];
        weightedDecrypted[perm[i]] = weightedAverages[i];
    }
    if (outTotalBlocks) {
        *outTotalBlocks = (NSUInteger)perChannelBlocks * (NSUInteger)QCBlindChannelCount;
    }
    free(sums);
    free(counts);
    free(weightedSums);
    free(weightedCounts);
    free(averages);
    free(weightedAverages);
    free(perm);
    if (outWeightedDecrypted) {
        *outWeightedDecrypted = weightedDecrypted;
    } else {
        free(weightedDecrypted);
    }
    return decrypted;
}

NSUInteger QCBlindWatermarkRawStringBitCount(NSString *text) {
    int bitCount = 0;
    NSData *bits = QCBlindRawBitsFromString(text, &bitCount, NULL);
    if (!bits || bitCount <= 0) {
        return 0;
    }
    return (NSUInteger)bitCount;
}

CGImageRef QCBlindWatermarkEmbedBits(CGImageRef image,
                                     NSData *bitBytes,
                                     const QCBlindWatermarkOptions *opts,
                                     NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorNilImage,
                                      @"自由水印生成失败：输入图像为空。");
        }
        return NULL;
    }
    if (!bitBytes || bitBytes.length == 0 || bitBytes.length > (NSUInteger)INT_MAX) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidPayload,
                                      @"自由水印生成失败：比特数组不能为空。");
        }
        return NULL;
    }
    QCBlindWatermarkOptions resolved;
    if (!QCBlindResolveOptions(opts, &resolved, error)) {
        return NULL;
    }
    QCBlindInitDCT();
    const uint8_t *input = (const uint8_t *)bitBytes.bytes;
    int bitCount = (int)bitBytes.length;
    uint8_t *bits = (uint8_t *)malloc((size_t)bitCount);
    if (!bits) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"自由水印生成失败：内存分配失败。");
        }
        return NULL;
    }
    for (int i = 0; i < bitCount; i++) {
        bits[i] = input[i] & 1u;
    }
    CGImageRef result = QCBlindEmbedRawBitsInternal(image, bits, bitCount, &resolved, error);
    free(bits);
    return result;
}

CGImageRef QCBlindWatermarkEmbedRawString(CGImageRef image,
                                          NSString *text,
                                          const QCBlindWatermarkOptions *opts,
                                          NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorNilImage,
                                      @"自由水印生成失败：输入图像为空。");
        }
        return NULL;
    }
    int bitCount = 0;
    NSData *bits = QCBlindRawBitsFromString(text, &bitCount, error);
    if (!bits) {
        return NULL;
    }
    QCBlindWatermarkOptions resolved;
    if (!QCBlindResolveOptions(opts, &resolved, error)) {
        return NULL;
    }
    QCBlindInitDCT();
    return QCBlindEmbedRawBitsInternal(image, (const uint8_t *)bits.bytes, bitCount, &resolved, error);
}

CGImageRef QCBlindWatermarkEmbedWatermarkImage(CGImageRef image,
                                               CGImageRef watermarkImage,
                                               const QCBlindWatermarkOptions *opts,
                                               NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image || !watermarkImage) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorNilImage,
                                      @"自由水印生成失败：载体图像或水印图片为空。");
        }
        return NULL;
    }
    QCBlindWatermarkOptions resolved;
    if (!QCBlindResolveOptions(opts, &resolved, error)) {
        return NULL;
    }
    size_t wmWidth = 0;
    size_t wmHeight = 0;
    uint8_t *gray = QCBlindCopyGrayscalePixels(watermarkImage, &wmWidth, &wmHeight, error);
    if (!gray) {
        return NULL;
    }
    if (wmWidth * wmHeight > (size_t)INT_MAX) {
        free(gray);
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"自由水印生成失败：水印图片像素数超出上限。");
        }
        return NULL;
    }
    int bitCount = (int)(wmWidth * wmHeight);
    uint8_t *bits = (uint8_t *)malloc((size_t)bitCount);
    if (!bits) {
        free(gray);
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"自由水印生成失败：内存分配失败。");
        }
        return NULL;
    }
    for (int i = 0; i < bitCount; i++) {
        bits[i] = gray[i] > 128 ? 1u : 0u;
    }
    free(gray);
    QCBlindInitDCT();
    CGImageRef result = QCBlindEmbedRawBitsInternal(image, bits, bitCount, &resolved, error);
    free(bits);
    return result;
}

QCBlindWatermarkRawResult *QCBlindWatermarkExtractRawResult(CGImageRef image,
                                                            NSUInteger bitCount,
                                                            const QCBlindWatermarkOptions *opts,
                                                            NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorNilImage,
                                      @"自由水印提取失败：输入图像为空。");
        }
        return nil;
    }
    if (bitCount == 0 || bitCount > (NSUInteger)INT_MAX) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"自由水印提取失败：bitCount 必须大于 0。");
        }
        return nil;
    }
    QCBlindWatermarkOptions resolved;
    if (!QCBlindResolveOptions(opts, &resolved, error)) {
        return nil;
    }
    QCBlindInitDCT();
    NSUInteger totalBlocks = 0;
    double *weightedDecrypted = NULL;
    double *averages = QCBlindExtractRawAveragesInternal(image,
                                                         (int)bitCount,
                                                         &resolved,
                                                         &weightedDecrypted,
                                                         &totalBlocks,
                                                         error);
    if (!averages) {
        return nil;
    }
    uint8_t *bits = (uint8_t *)calloc(bitCount, 1);
    if (!bits) {
        free(averages);
        free(weightedDecrypted);
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"自由水印提取失败：内存分配失败。");
        }
        return nil;
    }
    if (!QCBlindKMeansBits(averages, (int)bitCount, bits)) {
        for (NSUInteger i = 0; i < bitCount; i++) {
            bits[i] = (averages[i] > 0.5) ? 1u : 0u;
        }
    }
    double agreement = 0.0;
    NSMutableArray<NSNumber *> *averageObjects = [[NSMutableArray alloc] initWithCapacity:bitCount];
    NSMutableArray<NSNumber *> *weightedObjects = weightedDecrypted
        ? [[NSMutableArray alloc] initWithCapacity:bitCount] : nil;
    for (NSUInteger i = 0; i < bitCount; i++) {
        [averageObjects addObject:@(averages[i])];
        if (weightedDecrypted) {
            [weightedObjects addObject:@(weightedDecrypted[i])];
        }
        double ideal = bits[i] ? 1.0 : 0.0;
        double agree = 1.0 - fabs(averages[i] - ideal);
        if (agree < 0.0) {
            agree = 0.0;
        } else if (agree > 1.0) {
            agree = 1.0;
        }
        agreement += agree;
    }
    free(averages);
    free(weightedDecrypted);
    NSData *bitData = [NSData dataWithBytes:bits length:bitCount];
    NSUInteger byteCount = (bitCount + 7u) / 8u;
    NSUInteger padding = byteCount * 8u - bitCount;
    uint8_t *packed = (uint8_t *)calloc(byteCount ? byteCount : 1u, 1u);
    if (!packed) {
        free(bits);
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"自由水印提取失败：内存分配失败。");
        }
        return nil;
    }
    for (NSUInteger i = 0; i < bitCount; i++) {
        if (bits[i]) {
            NSUInteger position = padding + i;
            packed[position / 8u] |= (uint8_t)(1u << (7u - (position % 8u)));
        }
    }
    free(bits);
    NSData *byteData = [NSData dataWithBytes:packed length:byteCount];
    free(packed);
    NSString *text = [[NSString alloc] initWithData:byteData encoding:NSUTF8StringEncoding];
    QCBlindWatermarkRawResult *result = [[QCBlindWatermarkRawResult alloc] initWithAverages:[averageObjects copy]
                                                                                         bits:bitData
                                                                                     byteData:byteData
                                                                                         text:text
                                                                                   confidence:agreement / (double)bitCount
                                                                                   blockCount:totalBlocks];
    result.weightedAverages = [weightedObjects copy];
    return result;
}

NSString *QCBlindWatermarkExtractRawString(CGImageRef image,
                                           NSUInteger bitCount,
                                           const QCBlindWatermarkOptions *opts,
                                           NSError **error) {
    if (error) {
        *error = nil;
    }
    QCBlindWatermarkRawResult *result = QCBlindWatermarkExtractRawResult(image, bitCount, opts, error);
    if (!result) {
        return nil;
    }
    if (result.text == nil) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidPayload,
                                      @"自由水印提取失败：提取到的比特流不是合法 UTF-8 文本。");
        }
        return nil;
    }
    return result.text;
}

NSData *QCBlindWatermarkExtractRawBits(CGImageRef image,
                                       NSUInteger bitCount,
                                       const QCBlindWatermarkOptions *opts,
                                       NSError **error) {
    if (error) {
        *error = nil;
    }
    QCBlindWatermarkRawResult *result = QCBlindWatermarkExtractRawResult(image, bitCount, opts, error);
    return result.bits;
}

CGImageRef QCBlindWatermarkExtractWatermarkImage(CGImageRef image,
                                                 NSInteger width,
                                                 NSInteger height,
                                                 const QCBlindWatermarkOptions *opts,
                                                 NSError **error) {
    if (error) {
        *error = nil;
    }
    if (width <= 0 || height <= 0 || (uint64_t)width * (uint64_t)height > (uint64_t)INT_MAX) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"自由水印提取失败：水印图片宽高必须大于 0。");
        }
        return NULL;
    }
    NSUInteger bitCount = (NSUInteger)width * (NSUInteger)height;
    QCBlindWatermarkRawResult *result = QCBlindWatermarkExtractRawResult(image, bitCount, opts, error);
    if (!result) {
        return NULL;
    }
    size_t pixelCount = (size_t)bitCount;
    uint8_t *gray = (uint8_t *)malloc(pixelCount);
    if (!gray) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"自由水印提取失败：内存分配失败。");
        }
        return NULL;
    }
    for (NSUInteger i = 0; i < bitCount; i++) {
        double average = [result.averages[i] doubleValue];
        gray[i] = QCBlindClampPixel(average * 255.0);
    }
    NSData *data = [NSData dataWithBytes:gray length:pixelCount];
    free(gray);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGImageRef output = CGImageCreate((size_t)width,
                                      (size_t)height,
                                      8,
                                      8,
                                      (size_t)width,
                                      colorSpace,
                                      (CGBitmapInfo)kCGImageAlphaNone,
                                      provider,
                                      NULL,
                                      false,
                                      kCGRenderingIntentDefault);
    CGColorSpaceRelease(colorSpace);
    CGDataProviderRelease(provider);
    if (!output && error) {
        *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                  @"自由水印提取失败：无法创建水印图片。");
    }
    return output;
}

#pragma mark - RawResult 实现

@implementation QCBlindWatermarkRawResult

/// 内部初始化自由水印提取结果。
/// @param averages 解密后的比特投票平均值数组。
/// @param bits 判决后的比特数组。
/// @param byteData 按字节打包的数据。
/// @param text UTF-8 解码文本，可为 nil。
/// @param confidence 置信度。
/// @param blockCount 三通道投票分块总数。
/// @return 返回初始化后的结果对象。
- (instancetype)initWithAverages:(NSArray<NSNumber *> *)averages
                            bits:(NSData *)bits
                        byteData:(NSData *)byteData
                            text:(nullable NSString *)text
                      confidence:(double)confidence
                      blockCount:(NSUInteger)blockCount {
    self = [super init];
    if (self) {
        _averages = [averages copy];
        _bits = [bits copy];
        _byteData = [byteData copy];
        _text = [text copy];
        _bitCount = bits.length;
        _confidence = confidence;
        _blockCount = blockCount;
    }
    return self;
}

/// 转为字典表示，便于日志与跨进程传输。
/// @return 返回包含 text、bit_count、confidence、block_count、bits 的字典。
- (NSDictionary<NSString *, id> *)jsonDictionary {
    NSMutableString *bitString = [NSMutableString stringWithCapacity:self.bits.length];
    const uint8_t *bytes = (const uint8_t *)self.bits.bytes;
    for (NSUInteger i = 0; i < self.bits.length; i++) {
        [bitString appendString:(bytes[i] & 1u) ? @"1" : @"0"];
    }
    return @{
        @"text": self.text ?: @"",
        @"bit_count": @(self.bitCount),
        @"confidence": @(self.confidence),
        @"block_count": @(self.blockCount),
        @"bits": bitString,
    };
}

@end

#pragma mark - 文件与图片编码

CGImageRef QCBlindWatermarkCreateImageWithData(NSData *data, NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!data || data.length == 0) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"图片读取失败：图片数据为空。");
        }
        return NULL;
    }
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"图片读取失败：无法解析图片数据。");
        }
        return NULL;
    }
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    if (!image) {
        CFRelease(source);
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      @"图片读取失败：无法解码图片。");
        }
        return NULL;
    }
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    NSNumber *orientation = properties[(__bridge NSString *)kCGImagePropertyOrientation];
    if (orientation && orientation.intValue != 1) {
        size_t width = CGImageGetWidth(image);
        size_t height = CGImageGetHeight(image);
        size_t maxPixel = MAX(width, height);
        NSDictionary *options = @{
            (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(maxPixel),
        };
        CGImageRef oriented = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
        if (oriented) {
            CGImageRelease(image);
            image = oriented;
        }
    }
    CFRelease(source);
    return image;
}

CGImageRef QCBlindWatermarkCreateImageWithContentsOfFile(NSString *filePath, NSError **error) {
    if (error) {
        *error = nil;
    }
    if (filePath.length == 0) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"图片读取失败：文件路径为空。");
        }
        return NULL;
    }
    NSData *data = [NSData dataWithContentsOfFile:filePath];
    if (!data) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                      [NSString stringWithFormat:@"图片读取失败：无法打开 %@。", filePath]);
        }
        return NULL;
    }
    return QCBlindWatermarkCreateImageWithData(data, error);
}

NSData *QCBlindWatermarkEncodeImageData(CGImageRef image,
                                        NSString *typeIdentifier,
                                        double quality,
                                        NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorNilImage,
                                      @"图片编码失败：输入图像为空。");
        }
        return nil;
    }
    BOOL isPNG = [typeIdentifier isEqualToString:@"public.png"];
    BOOL isJPEG = [typeIdentifier isEqualToString:@"public.jpeg"];
    if (!isPNG && !isJPEG) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"图片编码失败：仅支持 public.png 与 public.jpeg。");
        }
        return nil;
    }
    NSMutableData *data = [NSMutableData data];
    CFStringRef type = isPNG ? CFSTR("public.png") : CFSTR("public.jpeg");
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,
                                                                         type,
                                                                         1,
                                                                         NULL);
    if (!destination) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageWrite,
                                      @"图片编码失败：无法创建输出目标。");
        }
        return nil;
    }
    NSDictionary *properties = nil;
    if (isJPEG) {
        double clamped = quality;
        if (!isfinite(clamped)) {
            clamped = 0.9;
        }
        clamped = fmax(0.0, fmin(1.0, clamped));
        properties = @{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @(clamped)};
    }
    CGImageDestinationAddImage(destination, image, (__bridge CFDictionaryRef)properties);
    BOOL success = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    if (!success) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorImageWrite,
                                      @"图片编码失败。");
        }
        return nil;
    }
    return [data copy];
}

BOOL QCBlindWatermarkWriteImageToFile(CGImageRef image,
                                      NSString *filePath,
                                      double quality,
                                      NSError **error) {
    if (error) {
        *error = nil;
    }
    if (filePath.length == 0) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"图片保存失败：输出路径为空。");
        }
        return NO;
    }
    NSString *ext = filePath.pathExtension.lowercaseString;
    NSString *type = ([ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"])
        ? @"public.jpeg"
        : @"public.png";
    NSData *data = QCBlindWatermarkEncodeImageData(image, type, quality, error);
    if (!data) {
        return NO;
    }
    NSError *writeError = nil;
    BOOL ok = [data writeToFile:filePath options:NSDataWritingAtomic error:&writeError];
    if (!ok && error) {
        *error = QCBlindMakeError(QCBlindWatermarkErrorImageWrite,
                                  writeError.localizedDescription ?: @"图片文件写入失败。");
    }
    return ok;
}



void QCBlindWatermarkBuildPermutationInternal(uint32_t passwordWatermark, int *outPerm, int bitCount) {
    if (!outPerm || bitCount <= 0) {
        return;
    }
    QCBlindBuildWatermarkPermutation(passwordWatermark, bitCount, outPerm);
}

double *QCBlindWatermarkExtractGridValuesInternal(CGImageRef image,
                                                  const QCBlindWatermarkOptions *opts,
                                                  int blockIndexStride,
                                                  int blockIndexBase,
                                                  int *outBlockCols,
                                                  int *outBlockRows,
                                                  NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image || blockIndexStride <= 0) {
        return NULL;
    }
    QCBlindWatermarkOptions resolved;
    if (!QCBlindResolveOptions(opts, &resolved, error)) {
        return NULL;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCBlindImageSizeSupported(width, height)) {
        if (error) {
            *error = QCBlindMakeError(QCBlindWatermarkErrorInvalidArgument,
                                      @"水印图片尺寸非法：宽高需在 1..16384 且总像素不超过 200,000,000。");
        }
        return NULL;
    }
    size_t paddedWidth = width + (width & 1);
    size_t paddedHeight = height + (height & 1);
    size_t blockCols = (paddedWidth / 2) / QCBlindBlockSize;
    size_t blockRows = (paddedHeight / 2) / QCBlindBlockSize;
    if (blockCols == 0 || blockRows == 0 ||
        blockCols > (size_t)INT_MAX || blockRows > (size_t)INT_MAX ||
        blockRows > (size_t)INT_MAX / blockCols) {
        return NULL;
    }
    double *values = (double *)malloc(sizeof(double) * blockCols * blockRows);
    if (!values) {
        return NULL;
    }
    for (size_t i = 0; i < blockCols * blockRows; i++) {
        values[i] = NAN;
    }
    QCBlindBandReader reader;
    if (!QCBlindBandReaderInit(&reader, image, error)) {
        free(values);
        return NULL;
    }
    int channelCount = resolved.lumaOnly ? 1 : QCBlindChannelCount;
    for (size_t bi = 0; bi < blockRows; bi++) {
        size_t y0 = bi * QCBlindBandHeight;
        const uint8_t *bandPixels = QCBlindBandReaderLoadBand(&reader, y0, NULL);
        if (!bandPixels) {
            QCBlindBandReaderRelease(&reader);
            free(values);
            if (error) {
                *error = QCBlindMakeError(QCBlindWatermarkErrorImageRead,
                                          @"水印图片读取失败：读取图像像素失败。");
            }
            return NULL;
        }
        for (size_t bj = 0; bj < blockCols; bj++) {
            size_t x0 = bj * 8;
            int blockIndex = blockIndexBase + (int)bi * blockIndexStride + (int)bj;
            double strengthScale = QCBlindAdaptiveStrengthScaleFromBand(bandPixels, width, height, x0, y0, &resolved);
            double sum = 0.0;
            int used = 0;
            for (int channel = 0; channel < channelCount; channel++) {
                double block[4][4];
                QCBlindCAFromBandTile(bandPixels, width, height, x0, y0, channel, block);
                if (QCBlindBlockIsUniformFill(block)) {
                    continue;
                }
                double value = QCBlindExtractBlockValue(block, blockIndex, &resolved, strengthScale);
                if (value >= 0.0 && value <= 1.0) {
                    sum += value;
                    used++;
                }
            }
            if (used > 0) {
                values[bi * blockCols + bj] = sum / (double)used;
            }
        }
    }
    QCBlindBandReaderRelease(&reader);
    if (outBlockCols) {
        *outBlockCols = (int)blockCols;
    }
    if (outBlockRows) {
        *outBlockRows = (int)blockRows;
    }
    return values;
}

struct QCBlindWatermarkGridContext {
    int blockCols;
    int blockRows;
    QCBlindWatermarkOptions options;
    double *coefs;      // blockRows * blockCols * 16，按行展开的 4×4 DCT 系数
    double *scales;     // 每块强度缩放系数
    uint8_t *valid;     // 每块是否有效
};

QCBlindWatermarkGridContextRef QCBlindWatermarkGridContextCreate(CGImageRef image,
                                                                 const QCBlindWatermarkOptions *opts,
                                                                 NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        return NULL;
    }
    QCBlindWatermarkOptions resolved;
    if (!QCBlindResolveOptions(opts, &resolved, error)) {
        return NULL;
    }
    if (!resolved.lumaOnly) {
        return NULL;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!QCBlindImageSizeSupported(width, height)) {
        return NULL;
    }
    size_t paddedWidth = width + (width & 1);
    size_t paddedHeight = height + (height & 1);
    size_t blockCols = (paddedWidth / 2) / QCBlindBlockSize;
    size_t blockRows = (paddedHeight / 2) / QCBlindBlockSize;
    if (blockCols == 0 || blockRows == 0 ||
        blockCols > (size_t)INT_MAX || blockRows > (size_t)INT_MAX ||
        blockRows > (size_t)INT_MAX / blockCols) {
        return NULL;
    }
    QCBlindWatermarkGridContextRef ctx = (QCBlindWatermarkGridContextRef)calloc(1, sizeof(struct QCBlindWatermarkGridContext));
    if (!ctx) {
        return NULL;
    }
    ctx->blockCols = (int)blockCols;
    ctx->blockRows = (int)blockRows;
    ctx->options = resolved;
    size_t count = blockCols * blockRows;
    ctx->coefs = (double *)calloc(count * 16, sizeof(double));
    ctx->scales = (double *)malloc(count * sizeof(double));
    ctx->valid = (uint8_t *)calloc(count, 1);
    if (!ctx->coefs || !ctx->scales || !ctx->valid) {
        QCBlindWatermarkGridContextFree(ctx);
        return NULL;
    }
    QCBlindBandReader reader;
    if (!QCBlindBandReaderInit(&reader, image, error)) {
        QCBlindWatermarkGridContextFree(ctx);
        return NULL;
    }
    for (size_t bi = 0; bi < blockRows; bi++) {
        size_t y0 = bi * QCBlindBandHeight;
        const uint8_t *bandPixels = QCBlindBandReaderLoadBand(&reader, y0, NULL);
        if (!bandPixels) {
            QCBlindBandReaderRelease(&reader);
            QCBlindWatermarkGridContextFree(ctx);
            return NULL;
        }
        for (size_t bj = 0; bj < blockCols; bj++) {
            size_t x0 = bj * 8;
            double block[4][4];
            QCBlindCAFromBandTile(bandPixels, width, height, x0, y0, 0, block);
            if (QCBlindBlockIsUniformFill(block)) {
                continue;
            }
            size_t index = bi * blockCols + bj;
            double coef[4][4];
            QCBlindDCTForward(block, coef);
            for (int r = 0; r < 4; r++) {
                for (int c = 0; c < 4; c++) {
                    ctx->coefs[index * 16 + (size_t)(r * 4 + c)] = coef[r][c];
                }
            }
            ctx->scales[index] = QCBlindAdaptiveStrengthScaleFromBand(bandPixels, width, height, x0, y0, &resolved);
            ctx->valid[index] = 1;
        }
    }
    QCBlindBandReaderRelease(&reader);
    return ctx;
}

int QCBlindWatermarkGridContextBlockCols(QCBlindWatermarkGridContextRef context) {
    return context ? context->blockCols : 0;
}

int QCBlindWatermarkGridContextBlockRows(QCBlindWatermarkGridContextRef context) {
    return context ? context->blockRows : 0;
}

BOOL QCBlindWatermarkGridContextBlockIsValid(QCBlindWatermarkGridContextRef context,
                                              int bi,
                                              int bj) {
    if (!context || bi < 0 || bj < 0 || bi >= context->blockRows || bj >= context->blockCols) {
        return NO;
    }
    return context->valid[(size_t)bi * (size_t)context->blockCols + (size_t)bj] != 0;
}

double QCBlindWatermarkGridContextEvaluateBlock(QCBlindWatermarkGridContextRef context,
                                                int bi,
                                                int bj,
                                                int virtualBlockIndex) {
    if (!context || bi < 0 || bj < 0 || bi >= context->blockRows || bj >= context->blockCols) {
        return NAN;
    }
    size_t index = (size_t)bi * (size_t)context->blockCols + (size_t)bj;
    if (!context->valid[index]) {
        return NAN;
    }
    const double *flat = context->coefs + index * 16;
    int perm[16];
    if (!context->options.fastMode) {
        QCBlindBuildBlockPermutation(context->options.passwordImage, virtualBlockIndex, perm);
    }
    double shuffled[4][4];
    if (context->options.fastMode) {
        for (int k = 0; k < 16; k++) {
            shuffled[k / 4][k % 4] = flat[k];
        }
    } else {
        for (int k = 0; k < 16; k++) {
            shuffled[k / 4][k % 4] = flat[perm[k]];
        }
    }
    double sigma[4];
    QCBlindSingularValues4x4(shuffled, sigma);
    double strengthScale = context->scales[index];
    double d1 = context->options.d1 * strengthScale;
    double d2 = context->options.d2 * strengthScale;
    double value = QCBlindDemodulateSigma(sigma[0], d1);
    if (!context->options.fastMode && d2 > 0.0) {
        double second = QCBlindDemodulateSigma(sigma[1], d2);
        value = (value * 3.0 + second) / 4.0;
    }
    if (value < 0.0) {
        value = 0.0;
    } else if (value > 1.0) {
        value = 1.0;
    }
    return value;
}

void QCBlindWatermarkGridContextFree(QCBlindWatermarkGridContextRef context) {
    if (!context) {
        return;
    }
    free(context->coefs);
    free(context->scales);
    free(context->valid);
    free(context);
}
