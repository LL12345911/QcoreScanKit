//
//  QCImage.m
//  QcoreScanKit
//
//  灰度图像容器、像素访问与缩放等基础操作实现。
//

#import "QCImage.h"
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

/// RGBA 字节偏移，图像在 CGContext 中按 RGBA8 展开。
typedef struct {
    const uint8_t *rgba;
    int width;
    int height;
    QCChannelMode mode;
} QCExtractContext;

/// 单通道投影：与 Go 版 channelValue 完全一致。
/// @param r 半径或行索引。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @param mode 模式值。
/// @return 返回计算结果。
static inline uint8_t QCChannelValue(uint8_t r, uint8_t g, uint8_t b, QCChannelMode mode) {
    switch (mode) {
        case QCChannelLuma: {
            uint32_t v = 19595u * (uint32_t)r + 38470u * (uint32_t)g + 7471u * (uint32_t)b + (1u << 15);
            return (uint8_t)(v >> 16);
        }
        case QCChannelRed: return r;
        case QCChannelGreen: return g;
        case QCChannelBlue: return b;
        case QCChannelSaturation: {
            uint8_t mx = r;
            if (g > mx) { mx = g; }
            if (b > mx) { mx = b; }
            if (mx == 0) { return 0; }
            uint8_t mn = r;
            if (g < mn) { mn = g; }
            if (b < mn) { mn = b; }
            return (uint8_t)(((int)(mx - mn) * 255) / (int)mx);
        }
    }
    return 0;
}

/// 反预乘：a != 255 时按 NRGBA 语义还原为直通色，与 Go 版一致。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @return 返回计算结果。
static inline uint8_t QCUnpremultiply(uint8_t v, uint8_t a) {
    if (a == 255) { return v; }
    if (a == 0) { return 0; }
    int scaled = (int)v * 255 / (int)a;
    return (uint8_t)(scaled > 255 ? 255 : scaled);
}

/// EXIF 方向坐标映射：正向目标坐标 (dx, dy) -> 源坐标 (sx, sy)，与 Go mapOrientedCoord 一致。
/// @param dx 方向向量 X 分量。
/// @param dy 方向向量 Y 分量。
/// @param w 宽度。
/// @param h 高度。
/// @param orient 参数 orient，用于控制当前方法的处理逻辑。
/// @param sx 参数 sx，用于控制当前方法的处理逻辑。
/// @param sy 参数 sy，用于控制当前方法的处理逻辑。
static void QCMapOrientedCoord(int dx, int dy, int w, int h, int orient, int *sx, int *sy) {
    switch (orient) {
        case 2: *sx = w - 1 - dx; *sy = dy; break;
        case 3: *sx = w - 1 - dx; *sy = h - 1 - dy; break;
        case 4: *sx = dx; *sy = h - 1 - dy; break;
        case 5: *sx = dy; *sy = dx; break;
        case 6: *sx = dy; *sy = h - 1 - dx; break;
        case 7: *sx = w - 1 - dy; *sy = h - 1 - dx; break;
        case 8: *sx = w - 1 - dy; *sy = dx; break;
        default: *sx = dx; *sy = dy; break;
    }
}

@implementation QCGrayImage {
    uint8_t *_buffer;
    int _width;
    int _height;
}

/// 释放对象资源并清理通知监听。
- (void)dealloc {
    free(_buffer);
}

/// 使用指定参数初始化对象实例。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithWidth:(int)width height:(int)height {
    self = [super init];
    if (self) {
        if (width <= 0 || height <= 0) {
            _width = 0;
            _height = 0;
            _buffer = NULL;
        } else {
            _width = width;
            _height = height;
            _buffer = (uint8_t *)calloc((size_t)width * (size_t)height, 1);
            if (!_buffer) {
                _width = 0;
                _height = 0;
            }
        }
    }
    return self;
}

/// 执行 width 对应的业务逻辑。
/// @return 返回计算结果。
- (int)width { return _width; }
/// 执行 height 对应的业务逻辑。
/// @return 返回计算结果。
- (int)height { return _height; }
/// 执行 pix 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (const uint8_t *)pix { return _buffer; }
/// 执行 mutablePix 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (uint8_t *)mutablePix { return _buffer; }

/// 执行 imageWithBytes:width:height: 对应的业务逻辑。
/// @param bytes 字节数组。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @return 返回初始化后的对象实例；失败时返回 nil。
+ (instancetype)imageWithBytes:(const uint8_t *)bytes width:(int)width height:(int)height {
    QCGrayImage *img = [[QCGrayImage alloc] initWithWidth:width height:height];
    if (bytes && img->_buffer && img->_width == width && img->_height == height) {
        memcpy(img->_buffer, bytes, (size_t)width * (size_t)height);
    }
    return img;
}

/// 将 CGImage 渲染为 RGBA8（sRGB，预乘 alpha）缓冲区；返回 malloc 内存，调用方负责 free。
/// @param image 输入图像。
/// @param w 宽度。
/// @param h 高度。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static uint8_t *QCCopyRGBAFromCGImage(CGImageRef image, int w, int h) {
    size_t bytesPerRow = (size_t)w * 4;
    uint8_t *buf = (uint8_t *)calloc((size_t)h * bytesPerRow, 1);
    if (!buf) { return NULL; }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!cs) { cs = CGColorSpaceCreateDeviceRGB(); }
    CGContextRef ctx = CGBitmapContextCreate(buf, (size_t)w, (size_t)h, 8, bytesPerRow, cs,
                                             ((CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(cs);
    if (!ctx) { free(buf); return NULL; }
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image);
    CGContextRelease(ctx);
    return buf;
}

/// 从 RGBA 缓冲按 mode 与方向提取灰度图。
/// @param rgba 参数 rgba，用于控制当前方法的处理逻辑。
/// @param w 宽度。
/// @param h 高度。
/// @param mode 模式值。
/// @param orient 参数 orient，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static QCGrayImage *QCExtractFromRGBA(const uint8_t *rgba, int w, int h, QCChannelMode mode, int orient) {
    int dstW = w, dstH = h;
    BOOL swapDims = (orient >= 5 && orient <= 8);
    if (swapDims) { dstW = h; dstH = w; }
    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:dstW height:dstH];
    uint8_t *dstPix = out.mutablePix;
    if (!dstPix || !rgba) { return out; }

    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    size_t total = (size_t)dstW * (size_t)dstH;
    BOOL par = total >= 131072;
    void (^work)(int, int) = ^(int y0, int y1) {
        for (int y = y0; y < y1; y++) {
            int dstOff = y * dstW;
            for (int x = 0; x < dstW; x++) {
                int sx = x, sy = y;
                if (orient >= 2 && orient <= 8) {
                    QCMapOrientedCoord(x, y, w, h, orient, &sx, &sy);
                }
                const uint8_t *p = rgba + ((size_t)sy * (size_t)w + (size_t)sx) * 4;
                uint8_t a = p[3];
                uint8_t r = QCUnpremultiply(p[0], a);
                uint8_t g = QCUnpremultiply(p[1], a);
                uint8_t b = QCUnpremultiply(p[2], a);
                dstPix[dstOff + x] = QCChannelValue(r, g, b, mode);
            }
        }
    };
    if (par && dstH > 1) {
        dispatch_apply((size_t)dstH, queue, ^(size_t y) { work((int)y, (int)y + 1); });
    } else {
        work(0, dstH);
    }
    return out;
}

/// 执行 imageFromCGImage:mode: 对应的业务逻辑。
/// @param image 输入图像。
/// @param mode 模式值。
/// @return 返回初始化后的对象实例；失败时返回 nil。
+ (instancetype)imageFromCGImage:(CGImageRef)image mode:(QCChannelMode)mode {
    if (!image) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    int w = (int)CGImageGetWidth(image);
    int h = (int)CGImageGetHeight(image);
    if (w <= 0 || h <= 0) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    uint8_t *rgba = QCCopyRGBAFromCGImage(image, w, h);
    if (!rgba) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    QCGrayImage *out = QCExtractFromRGBA(rgba, w, h, mode, 1);
    free(rgba);
    return out;
}

/// 执行 pixelAtX:y: 对应的业务逻辑。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @return 返回计算结果。
- (uint8_t)pixelAtX:(int)x y:(int)y {
    if (!_buffer || _width <= 0 || _height <= 0) { return 0; }
    if (x < 0) { x = 0; } else if (x >= _width) { x = _width - 1; }
    if (y < 0) { y = 0; } else if (y >= _height) { y = _height - 1; }
    return _buffer[y * _width + x];
}

/// 执行 sampleBilinearX:y: 对应的业务逻辑。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @return 返回计算结果。
- (double)sampleBilinearX:(double)x y:(double)y {
    if (!_buffer || _width <= 0 || _height <= 0) { return 0.0; }
    if (!isfinite(x) || !isfinite(y)) { return 0.0; }
    int w = _width, h = _height;
    // 先限定范围再取整，避免 +inf / 超大坐标在 fcvtzs 后溢出导致越界读取
    if (x >= 0.0 && y >= 0.0 && x < (double)w && y < (double)h) {
        int ix = (int)x;
        int iy = (int)y;
        if (ix + 1 < w && iy + 1 < h) {
            double fx = x - (double)ix;
            double fy = y - (double)iy;
            int off = iy * w + ix;
            double p00 = _buffer[off];
            double p10 = _buffer[off + 1];
            double p01 = _buffer[off + w];
            double p11 = _buffer[off + w + 1];
            double top = p00 + fx * (p10 - p00);
            double bot = p01 + fx * (p11 - p01);
            return top + fy * (bot - top);
        }
    }
    double maxX = (double)(w - 1);
    if (x < 0.0) { x = 0.0; } else if (x > maxX) { x = maxX; }
    double maxY = (double)(h - 1);
    if (y < 0.0) { y = 0.0; } else if (y > maxY) { y = maxY; }

    int x0 = (int)floor(x);
    int y0 = (int)floor(y);
    if (x0 < 0) { x0 = 0; } else if (x0 >= w) { x0 = w - 1; }
    if (y0 < 0) { y0 = 0; } else if (y0 >= h) { y0 = h - 1; }
    int x1 = x0 + 1;
    if (x1 >= w) { x1 = w - 1; }
    int y1 = y0 + 1;
    if (y1 >= h) { y1 = h - 1; }
    double fx = x - (double)x0;
    double fy = y - (double)y0;
    double p00 = _buffer[y0 * w + x0];
    double p10 = _buffer[y0 * w + x1];
    double p01 = _buffer[y1 * w + x0];
    double p11 = _buffer[y1 * w + x1];
    double top = p00 + fx * (p10 - p00);
    double bot = p01 + fx * (p11 - p01);
    return top + fy * (bot - top);
}

/// 执行 invertedImage 对应的业务逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)invertedImage {
    if (_width <= 0 || _height <= 0 || !_buffer) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:_width height:_height];
    uint8_t *dst = out.mutablePix;
    if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    int n = _width * _height;
    for (int i = 0; i < n; i++) {
        dst[i] = (uint8_t)(255 - _buffer[i]);
    }
    return out;
}

/// 执行 clone 对应的业务逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)clone {
    if (_width <= 0 || _height <= 0 || !_buffer) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    return [QCGrayImage imageWithBytes:_buffer width:_width height:_height];
}

/// 执行 cropX0:y0:x1:y1: 对应的业务逻辑。
/// @param x0 参数 x0，用于控制当前方法的处理逻辑。
/// @param y0 参数 y0，用于控制当前方法的处理逻辑。
/// @param x1 参数 x1，用于控制当前方法的处理逻辑。
/// @param y1 参数 y1，用于控制当前方法的处理逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)cropX0:(int)x0 y0:(int)y0 x1:(int)x1 y1:(int)y1 {
    if (_width <= 0 || _height <= 0 || !_buffer) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    if (x0 < 0) { x0 = 0; }
    if (y0 < 0) { y0 = 0; }
    if (x1 > _width) { x1 = _width; }
    if (y1 > _height) { y1 = _height; }
    if (x1 <= x0 || y1 <= y0) {
        return [[QCGrayImage alloc] initWithWidth:0 height:0];
    }
    int cw = x1 - x0, ch = y1 - y0;
    QCGrayImage *out = [[QCGrayImage alloc] initWithWidth:cw height:ch];
    uint8_t *dst = out.mutablePix;
    if (!dst) { return [[QCGrayImage alloc] initWithWidth:0 height:0]; }
    for (int y = 0; y < ch; y++) {
        memcpy(dst + y * cw, _buffer + (y0 + y) * _width + x0, (size_t)cw);
    }
    return out;
}

@end

#pragma mark - JPEG EXIF 方向

/// 从 TIFF 头部解析 Orientation 标签（0x0112）；非法返回 1。
/// @param tiff 参数 tiff，用于控制当前方法的处理逻辑。
/// @param n 元素数量或迭代次数。
/// @return 返回计算结果。
static int QCParseTIFFOrientation(const uint8_t *tiff, size_t n) {
    if (n < 8) { return 1; }
    BOOL little;
    if (tiff[0] == 'I' && tiff[1] == 'I') {
        little = YES;
    } else if (tiff[0] == 'M' && tiff[1] == 'M') {
        little = NO;
    } else {
        return 1;
    }
    #define QC_READ16(p) (little ? ((uint16_t)((p)[0] | ((p)[1] << 8))) : ((uint16_t)(((p)[0] << 8) | (p)[1])))
    #define QC_READ32(p) (little ? ((uint32_t)(p)[0] | ((uint32_t)(p)[1] << 8) | ((uint32_t)(p)[2] << 16) | ((uint32_t)(p)[3] << 24)) \
                                : (((uint32_t)(p)[0] << 24) | ((uint32_t)(p)[1] << 16) | ((uint32_t)(p)[2] << 8) | (uint32_t)(p)[3]))
    if (QC_READ16(tiff + 2) != 0x002A) { return 1; }
    uint32_t ifdOffU = QC_READ32(tiff + 4);
    if (ifdOffU > (uint32_t)n - 2) { return 1; }
    int ifdOff = (int)ifdOffU;
    if (ifdOff < 8 || ifdOff + 2 > (int)n) { return 1; }
    int numEntries = (int)QC_READ16(tiff + ifdOff);
    int entryStart = ifdOff + 2;
    for (int i = 0; i < numEntries; i++) {
        int off = entryStart + i * 12;
        if (off + 12 > (int)n) { break; }
        uint16_t tag = QC_READ16(tiff + off);
        if (tag == 0x0112) {
            uint16_t typ = QC_READ16(tiff + off + 2);
            uint32_t count = QC_READ32(tiff + off + 4);
            if (typ == 3 && count >= 1) {
                int val = (int)QC_READ16(tiff + off + 8);
                if (val >= 1 && val <= 8) { return val; }
            }
            return 1;
        }
    }
    #undef QC_READ16
    #undef QC_READ32
    return 1;
}

/// QCParseJPEGExifOrientation：图像处理与特征提取计算。
/// @param data 输入数据。
/// @return 返回计算结果。
int QCParseJPEGExifOrientation(NSData *data) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger len = data.length;
    if (len < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) { return 1; }
    NSUInteger pos = 2;
    while (pos + 4 <= len) {
        if (bytes[pos] != 0xFF) { break; }
        while (pos < len && bytes[pos] == 0xFF) { pos++; }
        if (pos >= len) { break; }
        uint8_t marker = bytes[pos];
        pos++;
        if (marker == 0x00 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD9)) {
            if (marker == 0xD9) { break; }
            continue;
        }
        if (marker == 0xDA) { break; }
        if (pos + 2 > len) { break; }
        int segLen = ((int)bytes[pos] << 8) | (int)bytes[pos + 1];
        if (segLen < 2 || pos + (NSUInteger)segLen > len) { break; }
        if (marker == 0xE1 && segLen >= 8) {
            const uint8_t *payload = bytes + pos + 2;
            size_t payloadLen = (size_t)segLen - 2;
            if (payloadLen >= 6 && memcmp(payload, "Exif\x00\x00", 6) == 0) {
                int orient = QCParseTIFFOrientation(payload + 6, payloadLen - 6);
                if (orient >= 1 && orient <= 8) { return orient; }
            }
        }
        pos += (NSUInteger)segLen;
    }
    return 1;
}

/// QCMakeError：图像处理与特征提取计算。
/// @param message 提示文本。
/// @return 返回错误对象；无错误时返回 nil。
static NSError *QCMakeError(NSString *message) {
    return [NSError errorWithDomain:@"QCore" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

/// 从内存图片数据提取灰度图（内部通用实现，先声明供文件入口调用）。
/// @param data 图片文件数据。
/// @param mode 通道提取模式。
/// @param applyOrientation 是否按 JPEG EXIF Orientation 校正方向。
/// @param error 失败时写入错误对象。
/// @return 灰度图；失败返回 nil。
static QCGrayImage * _Nullable QCGrayImageReadDataWithOrientationInternal(NSData *data, QCChannelMode mode, BOOL applyOrientation, NSError **error);

NS_ASSUME_NONNULL_BEGIN
/// QCReadImageFile：图像处理与特征提取计算。
/// @param path 文件路径。
/// @param mode 模式值。
/// @param applyOrientation 参数 applyOrientation，用于控制当前方法的处理逻辑。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static QCGrayImage * _Nullable QCReadImageFile(NSString *path, QCChannelMode mode, BOOL applyOrientation, NSError **error) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) {
        if (error) { *error = QCMakeError([NSString stringWithFormat:@"无法读取文件: %@", path]); }
        return nil;
    }
    return QCGrayImageReadDataWithOrientationInternal(data, mode, applyOrientation, error);
}

/// 一次解码图片数据得到 RGBA 像素、尺寸与 EXIF 方向，供单通道与四通道入口复用。
/// @param data 图片文件数据。
/// @param applyOrientation 是否按 JPEG EXIF Orientation 校正方向。
/// @param error 失败时写入错误对象。
/// @param outRGBA 输出新分配的 RGBA 像素缓冲（调用方 free）。
/// @param outWidth 输出图像宽度。
/// @param outHeight 输出图像高度。
/// @param outOrientation 输出 EXIF 方向（1..8）。
/// @return YES 表示解码成功；NO 表示失败。
static BOOL QCReadDataRGBA(NSData *data, BOOL applyOrientation, NSError **error,
                           uint8_t **outRGBA, int *outWidth, int *outHeight, int *outOrientation) {
    if (data.length == 0) {
        if (error) { *error = QCMakeError(@"图片数据为空"); }
        return NO;
    }
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) {
        if (error) { *error = QCMakeError(@"无法识别图片数据"); }
        return NO;
    }
    CGImageRef cgImage = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    CFRelease(source);
    if (!cgImage) {
        if (error) { *error = QCMakeError(@"图片解码失败"); }
        return NO;
    }
    int w = (int)CGImageGetWidth(cgImage);
    int h = (int)CGImageGetHeight(cgImage);
    uint8_t *rgba = QCCopyRGBAFromCGImage(cgImage, w, h);
    CGImageRelease(cgImage);
    if (!rgba) {
        if (error) { *error = QCMakeError(@"图片渲染失败"); }
        return NO;
    }
    int orient = 1;
    if (applyOrientation && data.length >= 2) {
        const uint8_t *b = (const uint8_t *)data.bytes;
        if (b[0] == 0xFF && b[1] == 0xD8) {
            orient = QCParseJPEGExifOrientation(data);
        }
    }
    *outRGBA = rgba;
    *outWidth = w;
    *outHeight = h;
    *outOrientation = orient;
    return YES;
}

static QCGrayImage * _Nullable QCGrayImageReadDataWithOrientationInternal(NSData *data, QCChannelMode mode, BOOL applyOrientation, NSError **error) {
    uint8_t *rgba = NULL;
    int w = 0, h = 0, orient = 1;
    if (!QCReadDataRGBA(data, applyOrientation, error, &rgba, &w, &h, &orient)) {
        return nil;
    }
    QCGrayImage *out = QCExtractFromRGBA(rgba, w, h, mode, orient);
    free(rgba);
    return out;
}
NS_ASSUME_NONNULL_END

@implementation QCGrayChannelSource {
    CGImageRef _cgImage;
    int _width;
    int _height;
    int _orientation;
    NSMutableDictionary<NSNumber *, QCGrayImage *> *_cache;
}

/// 使用已解码图片初始化通道源（接管 cgImage 所有权）。
/// @param cgImage 已解码的 CGImageRef。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param orientation EXIF 方向（1..8）。
/// @return 返回初始化后的对象实例。
- (instancetype)initWithCGImage:(CGImageRef)cgImage
                          width:(int)width
                         height:(int)height
                    orientation:(int)orientation {
    self = [super init];
    if (self) {
        _cgImage = cgImage;
        _width = width;
        _height = height;
        _orientation = orientation;
        _cache = [NSMutableDictionary dictionaryWithCapacity:4];
    }
    return self;
}

/// 释放持有的 CGImageRef。
- (void)dealloc {
    if (_cgImage != NULL) {
        CGImageRelease(_cgImage);
        _cgImage = NULL;
    }
}

/// 按通道模式生成或复用对应的灰度图。
/// @param mode 通道提取模式。
/// @param error 提取失败时写入错误对象。
/// @return 灰度图；失败返回 nil。
- (QCGrayImage *)grayImageForChannel:(QCChannelMode)mode error:(NSError **)error {
    NSNumber *key = @(mode);
    QCGrayImage *cached = _cache[key];
    if (cached != nil) {
        return cached;
    }
    if (_cgImage == NULL || _width <= 0 || _height <= 0) {
        if (error) { *error = QCMakeError(@"图片解码失败"); }
        return nil;
    }
    uint8_t *rgba = QCCopyRGBAFromCGImage(_cgImage, _width, _height);
    if (!rgba) {
        if (error) { *error = QCMakeError(@"图片渲染失败"); }
        return nil;
    }
    QCGrayImage *out = QCExtractFromRGBA(rgba, _width, _height, mode, _orientation);
    free(rgba);
    if (out == nil) {
        if (error) { *error = QCMakeError(@"图片渲染失败"); }
        return nil;
    }
    _cache[key] = out;
    return out;
}

@end

/// 从内存图片数据创建只解码一次的通道源。
/// @param data 图片文件数据。
/// @param applyOrientation 是否按 JPEG EXIF Orientation 校正方向。
/// @param error 读取或解码失败时写入错误对象。
/// @return 通道源；失败返回 nil。
static QCGrayChannelSource * _Nullable QCGrayChannelSourceReadDataInternal(NSData *data, BOOL applyOrientation, NSError **error) {
    if (data.length == 0) {
        if (error) { *error = QCMakeError(@"图片数据为空"); }
        return nil;
    }
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) {
        if (error) { *error = QCMakeError(@"无法识别图片数据"); }
        return nil;
    }
    CGImageRef cgImage = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    CFRelease(source);
    if (!cgImage) {
        if (error) { *error = QCMakeError(@"图片解码失败"); }
        return nil;
    }
    int orientation = 1;
    if (applyOrientation && data.length >= 2) {
        const uint8_t *b = (const uint8_t *)data.bytes;
        if (b[0] == 0xFF && b[1] == 0xD8) {
            orientation = QCParseJPEGExifOrientation(data);
        }
    }
    return [[QCGrayChannelSource alloc] initWithCGImage:cgImage
                                                  width:(int)CGImageGetWidth(cgImage)
                                                 height:(int)CGImageGetHeight(cgImage)
                                            orientation:orientation];
}

QCGrayChannelSource *QCGrayChannelSourceReadData(NSData *data, BOOL applyOrientation, NSError **error) {
    return QCGrayChannelSourceReadDataInternal(data, applyOrientation, error);
}

QCGrayChannelSource *QCGrayChannelSourceReadFile(NSString *path, BOOL applyOrientation, NSError **error) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) {
        if (error) { *error = QCMakeError([NSString stringWithFormat:@"无法读取文件: %@", path]); }
        return nil;
    }
    return QCGrayChannelSourceReadData(data, applyOrientation, error);
}

/// QCGrayImageReadFileWithOrientation：图像处理与特征提取计算。
/// @param path 文件路径。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCGrayImage *QCGrayImageReadFileWithOrientation(NSString *path, NSError **error) {
    return QCReadImageFile(path, QCChannelLuma, YES, error);
}

/// QCGrayImageReadFileWithOrientationMode：读取指定通道并按 EXIF 方向校正。
/// @param path 文件路径。
/// @param mode 通道提取模式。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回灰度图；失败返回 nil。
QCGrayImage *QCGrayImageReadFileWithOrientationMode(NSString *path, QCChannelMode mode, NSError **error) {
    return QCReadImageFile(path, mode, YES, error);
}

/// QCGrayImageReadDataWithOrientation：从内存图片数据读取亮度灰度图。
/// @param data 图片文件数据。
/// @param error 读取或解码失败时写入错误对象。
/// @return 灰度图；成功返回非 nil，失败返回 nil。
QCGrayImage *QCGrayImageReadDataWithOrientation(NSData *data, NSError **error) {
    return QCGrayImageReadDataWithOrientationInternal(data, QCChannelLuma, YES, error);
}

/// QCGrayImageReadDataWithOrientationMode：内存图片数据读取指定通道并按 EXIF 方向校正。
/// @param data 图片文件数据。
/// @param mode 通道提取模式。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回灰度图；失败返回 nil。
QCGrayImage *QCGrayImageReadDataWithOrientationMode(NSData *data, QCChannelMode mode, NSError **error) {
    return QCGrayImageReadDataWithOrientationInternal(data, mode, YES, error);
}

/// 一次解码内存图片数据并提取亮度、红、绿、蓝四通道灰度图。
/// @param data 图片文件数据。
/// @param applyOrientation 是否按 JPEG EXIF Orientation 校正方向。
/// @param error 读取或解码失败时写入错误对象。
/// @return 返回 @[luma, red, green, blue]；失败返回 nil。
NSArray<QCGrayImage *> *QCGrayImageReadDataAllChannels(NSData *data, BOOL applyOrientation, NSError **error) {
    QCGrayChannelSource *source = QCGrayChannelSourceReadData(data, applyOrientation, error);
    if (source == nil) {
        return nil;
    }
    QCChannelMode modes[4] = { QCChannelLuma, QCChannelRed, QCChannelGreen, QCChannelBlue };
    NSMutableArray<QCGrayImage *> *channels = [NSMutableArray arrayWithCapacity:4];
    for (int i = 0; i < 4; i++) {
        QCGrayImage *img = [source grayImageForChannel:modes[i] error:error];
        if (img == nil || img.width <= 0 || img.height <= 0) {
            return nil;
        }
        [channels addObject:img];
    }
    return channels;
}

/// 一次读取图片文件并提取亮度、红、绿、蓝四通道灰度图。
/// @param path 文件路径。
/// @param applyOrientation 是否按 JPEG EXIF Orientation 校正方向。
/// @param error 读取或解码失败时写入错误对象。
/// @return 返回 @[luma, red, green, blue]；失败返回 nil。
NSArray<QCGrayImage *> *QCGrayImageReadFileAllChannels(NSString *path, BOOL applyOrientation, NSError **error) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) {
        if (error) { *error = QCMakeError([NSString stringWithFormat:@"无法读取文件: %@", path]); }
        return nil;
    }
    return QCGrayImageReadDataAllChannels(data, applyOrientation, error);
}

/// QCGrayImageReadFileRaw：图像处理与特征提取计算。
/// @param path 文件路径。
/// @param mode 模式值。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCGrayImage *QCGrayImageReadFileRaw(NSString *path, QCChannelMode mode, NSError **error) {
    return QCReadImageFile(path, mode, NO, error);
}
