//
//  QCScannerFrameUtils.h
//  QcoreScanKit
//
//  扫描页帧处理与几何工具：像素缓冲转灰度/彩色通道、多码结果选择、ROI 归一化与 IoU、
//  最佳补丁清晰度评估、坐标映射、留白裁剪、相机选择与对焦曝光配置、帧率配置。
//  纯函数集合，不持有界面或会话状态。
//

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import "QCQR.h"
#import <math.h>

/// 扫描页进入/离开时维护屏幕常亮状态（按活跃扫描页引用计数，支持多级页面转场）。
/// 必须在主线程调用；重复调用同一 owner 时以首次 begin 与最终 end 成对生效。
/// @param owner 扫描页控制器实例。
FOUNDATION_EXPORT void QCScannerIdleTimerBegin(id owner);
/// 结束指定扫描页的屏幕常亮持有；当没有活跃扫描页时恢复系统自动锁屏。
/// @param owner 扫描页控制器实例。
FOUNDATION_EXPORT void QCScannerIdleTimerEnd(id owner);

/// 将相机输出的 CVPixelBuffer 转为灰度图：优先直接拷贝 NV12 Y 平面，BGRA 回退为亮度投影。
/// 会复用调用方传入的灰度缓冲以消除每帧 malloc/free；尺寸变化时自动重建。
/// @param pixelBuffer 相机输出的像素缓冲区。
/// @param reusable 上一帧复用的灰度图；可为 nil。
/// @return 成功返回可复用灰度图（可能为新对象）；失败返回 nil。
static inline QCGrayImage *QCScannerGrayImageFromPixelBuffer(CVPixelBufferRef pixelBuffer,
                                                                 QCGrayImage *reusable) {
    if (!pixelBuffer) {
        return nil;
    }
    int width = (int)CVPixelBufferGetWidth(pixelBuffer);
    int height = (int)CVPixelBufferGetHeight(pixelBuffer);
    if (width <= 0 || height <= 0) {
        return nil;
    }
    OSType format = CVPixelBufferGetPixelFormatType(pixelBuffer);
    if (!CVPixelBufferIsPlanar(pixelBuffer) && format != kCVPixelFormatType_32BGRA) {
        return nil;
    }
    if (CVPixelBufferLockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        return nil;
    }
    QCGrayImage *gray = reusable;
    if (gray == nil || gray.width != width || gray.height != height) {
        gray = [[QCGrayImage alloc] initWithWidth:width height:height];
    }
    uint8_t *dst = gray.mutablePix;
    if (!dst) {
        CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
        return nil;
    }
    // video range Y 转全范围灰度使用 256 项查表，替代逐像素乘除。
    static uint8_t videoRangeLUT[256];
    static dispatch_once_t lutOnce;
    dispatch_once(&lutOnce, ^{
        for (int i = 0; i < 256; i++) {
            int value = (i - 16) * 255 / 219;
            if (value < 0) { value = 0; }
            if (value > 255) { value = 255; }
            videoRangeLUT[i] = (uint8_t)value;
        }
    });
    BOOL success = NO;
    if (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
        format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) {
        const uint8_t *src = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0);
        size_t stride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0);
        if (src) {
            BOOL isVideoRange = (format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
            if (isVideoRange) {
                for (int y = 0; y < height; y++) {
                    const uint8_t *srcRow = src + (size_t)y * stride;
                    uint8_t *dstRow = dst + (size_t)y * (size_t)width;
                    for (int x = 0; x < width; x++) {
                        dstRow[x] = videoRangeLUT[srcRow[x]];
                    }
                }
            } else {
                for (int y = 0; y < height; y++) {
                    memcpy(dst + (size_t)y * (size_t)width,
                           src + (size_t)y * stride,
                           (size_t)width);
                }
            }
            success = YES;
        }
    } else if (format == kCVPixelFormatType_32BGRA) {
        const uint8_t *src = (const uint8_t *)CVPixelBufferGetBaseAddress(pixelBuffer);
        size_t stride = CVPixelBufferGetBytesPerRow(pixelBuffer);
        if (src) {
            for (int y = 0; y < height; y++) {
                const uint8_t *srcRow = src + (size_t)y * stride;
                uint8_t *dstRow = dst + (size_t)y * (size_t)width;
                for (int x = 0; x < width; x++) {
                    const uint8_t *pixel = srcRow + (size_t)x * 4;
                    uint32_t b = pixel[0];
                    uint32_t g = pixel[1];
                    uint32_t r = pixel[2];
                    uint32_t luma = (19595u * r + 38470u * g + 7471u * b + 32768u) >> 16;
                    dstRow[x] = (uint8_t)luma;
                }
            }
            success = YES;
        }
    }
    CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
    return success ? gray : nil;
}

/// 将 YCbCr/RGB 像素值钳制到 0..255。
/// @param value 整数像素值。
/// @return 钳制后的字节值。
static inline uint8_t QCScannerClampByte(int value) {
    if (value < 0) { return 0; }
    if (value > 255) { return 255; }
    return (uint8_t)value;
}

/// 判断相机帧是否存在明显的色度对比（Cb/Cr 或 R/G/B 差异），用于决定 Deep 失败后是否尝试彩色通道。
/// 纯灰度画面的 Cb/Cr 近似恒定，跳过可避免无意义的额外通道检测；彩色反光/互补色码会返回 YES。
/// @param pixelBuffer 相机输出的像素缓冲区。
/// @return YES 表示存在可用于恢复二维码对比的色度信息。
static inline BOOL QCScannerPixelBufferHasChromaContrast(CVPixelBufferRef pixelBuffer) {
    if (!pixelBuffer) {
        return NO;
    }
    OSType format = CVPixelBufferGetPixelFormatType(pixelBuffer);
    BOOL is420 = (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                  format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
    BOOL isBGRA = (format == kCVPixelFormatType_32BGRA);
    if (!is420 && !isBGRA) {
        return NO;
    }
    if (CVPixelBufferLockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        return NO;
    }
    BOOL hasContrast = NO;
    if (is420) {
        int width = (int)CVPixelBufferGetWidth(pixelBuffer);
        int height = (int)CVPixelBufferGetHeight(pixelBuffer);
        int planeCount = (int)CVPixelBufferGetPlaneCount(pixelBuffer);
        int minCb = 255, maxCb = 0, minCr = 255, maxCr = 0;
        int step = 8;
        if (planeCount >= 3) {
            const uint8_t *cbBase = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1);
            const uint8_t *crBase = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 2);
            size_t cbStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1);
            size_t crStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 2);
            if (cbBase && crBase) {
                for (int y = 0; y < height; y += step * 2) {
                    const uint8_t *cbRow = cbBase + (size_t)(y >> 1) * cbStride;
                    const uint8_t *crRow = crBase + (size_t)(y >> 1) * crStride;
                    for (int x = 0; x < width; x += step * 2) {
                        int cb = cbRow[x >> 1];
                        int cr = crRow[x >> 1];
                        if (cb < minCb) minCb = cb; if (cb > maxCb) maxCb = cb;
                        if (cr < minCr) minCr = cr; if (cr > maxCr) maxCr = cr;
                    }
                }
            }
        } else if (planeCount >= 2) {
            const uint8_t *uvBase = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1);
            size_t uvStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1);
            if (uvBase) {
                for (int y = 0; y < height; y += step * 2) {
                    const uint8_t *uvRow = uvBase + (size_t)(y >> 1) * uvStride;
                    for (int x = 0; x < width; x += step * 2) {
                        int idx = (x >> 1) * 2;
                        int cb = uvRow[idx];
                        int cr = uvRow[idx + 1];
                        if (cb < minCb) minCb = cb; if (cb > maxCb) maxCb = cb;
                        if (cr < minCr) minCr = cr; if (cr > maxCr) maxCr = cr;
                    }
                }
            }
        }
        hasContrast = ((maxCb - minCb) >= 12 || (maxCr - minCr) >= 12);
    } else {
        const uint8_t *src = (const uint8_t *)CVPixelBufferGetBaseAddress(pixelBuffer);
        size_t stride = CVPixelBufferGetBytesPerRow(pixelBuffer);
        int width = (int)CVPixelBufferGetWidth(pixelBuffer);
        int height = (int)CVPixelBufferGetHeight(pixelBuffer);
        int minR = 255, maxR = 0, minG = 255, maxG = 0, minB = 255, maxB = 0;
        if (src) {
            for (int y = 0; y < height; y += 16) {
                const uint8_t *row = src + (size_t)y * stride;
                for (int x = 0; x < width; x += 16) {
                    const uint8_t *p = row + (size_t)x * 4;
                    int b = p[0], g = p[1], r = p[2];
                    if (r < minR) minR = r; if (r > maxR) maxR = r;
                    if (g < minG) minG = g; if (g > maxG) maxG = g;
                    if (b < minB) minB = b; if (b > maxB) maxB = b;
                }
            }
        }
        hasContrast = ((maxR - minR) >= 12 || (maxG - minG) >= 12 || (maxB - minB) >= 12);
    }
    CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
    return hasContrast;
}

/// 从相机 CVPixelBuffer 提取指定 R/G/B 单通道灰度图（复用缓冲避免逐帧分配）。
/// 用于亮度通道因彩色反光/互补色而对比度丢失时，在 Deep 档通过彩色通道恢复二维码对比。
/// 支持 420YpCbCr8BiPlanarFullRange/VideoRange（双平面 UV 交错或三平面）与 32BGRA。
/// @param pixelBuffer 相机输出像素缓冲区。
/// @param mode 需要提取的通道（仅支持红/绿/蓝）。
/// @param reusable 上一帧复用的通道灰度图；可为 nil。
/// @return 成功返回通道灰度图（可能为新对象）；失败返回 nil。
static inline QCGrayImage *QCScannerColorChannelFromPixelBuffer(CVPixelBufferRef pixelBuffer,
                                                                   QCChannelMode mode,
                                                                   QCGrayImage *reusable) {
    if (!pixelBuffer || (mode != QCChannelRed && mode != QCChannelGreen && mode != QCChannelBlue)) {
        return nil;
    }
    int width = (int)CVPixelBufferGetWidth(pixelBuffer);
    int height = (int)CVPixelBufferGetHeight(pixelBuffer);
    if (width <= 0 || height <= 0) {
        return nil;
    }
    OSType format = CVPixelBufferGetPixelFormatType(pixelBuffer);
    BOOL is420 = (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                  format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
    BOOL isBGRA = (format == kCVPixelFormatType_32BGRA);
    if (!is420 && !isBGRA) {
        return nil;
    }
    if (CVPixelBufferLockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        return nil;
    }
    QCGrayImage *out = reusable;
    if (out == nil || out.width != width || out.height != height) {
        out = [[QCGrayImage alloc] initWithWidth:width height:height];
    }
    uint8_t *dst = out.mutablePix;
    if (!dst) {
        CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
        return nil;
    }
    BOOL success = NO;
    if (is420) {
        int planeCount = (int)CVPixelBufferGetPlaneCount(pixelBuffer);
        const uint8_t *yBase = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0);
        size_t yStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0);
        const uint8_t *uvBase = (planeCount >= 2) ? (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) : NULL;
        size_t uvStride = (planeCount >= 2) ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1) : 0;
        BOOL planarChroma = (planeCount >= 3);
        const uint8_t *cbBase = planarChroma ? (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) : NULL;
        size_t cbStride = planarChroma ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1) : 0;
        const uint8_t *crBase = planarChroma ? (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 2) : NULL;
        size_t crStride = planarChroma ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 2) : 0;
        BOOL videoRange = (format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
        if (yBase && (uvBase || (cbBase && crBase))) {
            for (int y = 0; y < height; y++) {
                const uint8_t *yRow = yBase + (size_t)y * yStride;
                const uint8_t *uvRow = uvBase ? (uvBase + (size_t)(y >> 1) * uvStride) : NULL;
                const uint8_t *cbRow = cbBase ? (cbBase + (size_t)(y >> 1) * cbStride) : NULL;
                const uint8_t *crRow = crBase ? (crBase + (size_t)(y >> 1) * crStride) : NULL;
                uint8_t *dstRow = dst + (size_t)y * (size_t)width;
                for (int x = 0; x < width; x++) {
                    int yy = yRow[x];
                    int cb, cr;
                    if (planarChroma) {
                        // 三平面格式的 Cb/Cr 平面地址缺失时无法取色度，停止转换，避免解引用空指针。
                        if (!cbRow || !crRow) {
                            break;
                        }
                        cb = cbRow[x >> 1];
                        cr = crRow[x >> 1];
                    } else {
                        const uint8_t *uv = uvRow + (size_t)(x >> 1) * 2;
                        cb = uv[0];
                        cr = uv[1];
                    }
                    int r, g, b;
                    if (videoRange) {
                        int yv = (298 * (yy - 16) + 128) >> 8;
                        int cbD = cb - 128;
                        int crD = cr - 128;
                        r = yv + ((409 * crD + 128) >> 8);
                        g = yv - ((100 * cbD + 208 * crD + 128) >> 8);
                        b = yv + ((516 * cbD + 128) >> 8);
                    } else {
                        int cbD = cb - 128;
                        int crD = cr - 128;
                        r = yy + ((1436 * crD + 512) >> 10);
                        g = yy - ((352 * cbD + 731 * crD + 512) >> 10);
                        b = yy + ((1815 * cbD + 512) >> 10);
                    }
                    int value = (mode == QCChannelRed) ? r : ((mode == QCChannelGreen) ? g : b);
                    dstRow[x] = QCScannerClampByte(value);
                }
            }
            success = YES;
        }
    } else {
        const uint8_t *src = (const uint8_t *)CVPixelBufferGetBaseAddress(pixelBuffer);
        size_t stride = CVPixelBufferGetBytesPerRow(pixelBuffer);
        if (src) {
            for (int y = 0; y < height; y++) {
                const uint8_t *srcRow = src + (size_t)y * stride;
                uint8_t *dstRow = dst + (size_t)y * (size_t)width;
                for (int x = 0; x < width; x++) {
                    const uint8_t *pixel = srcRow + (size_t)x * 4;
                    // BGRA 内存顺序：B、G、R、A。
                    int value = (mode == QCChannelRed) ? pixel[2] : ((mode == QCChannelGreen) ? pixel[1] : pixel[0]);
                    dstRow[x] = QCScannerClampByte(value);
                }
            }
            success = YES;
        }
    }
    CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
    return success ? out : nil;
}

/// 将 UIImage 按 imageOrientation 归一化为正方向 CGImage（返回对象由调用方 CGImageRelease）。
/// @param image 输入图像。
/// @return 返回 CGImageRef 图像对象；失败时返回 NULL，调用方负责释放。
static inline CGImageRef QCScannerCreateNormalizedCGImage(UIImage *image) {
    if (!image.CGImage) {
        return NULL;
    }
    if (image.imageOrientation == UIImageOrientationUp) {
        return CGImageRetain(image.CGImage);
    }
    CGSize size = image.size;
    if (size.width <= 0.0 || size.height <= 0.0) {
        return NULL;
    }
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = image.scale;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    UIImage *normalized = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        (void)context;
        [image drawInRect:CGRectMake(0.0, 0.0, size.width, size.height)];
    }];
    if (!normalized.CGImage) {
        return NULL;
    }
    return CGImageRetain(normalized.CGImage);
}

/// 生成按最长边等比缩小后的图像，用于相册大图的快速首轮识别；最长边不超过 maxSide 时返回 NULL。
/// @param image 原始图像（自动按 imageOrientation 摆正）。
/// @param maxSide 缩小后最长边的像素上限。
/// @return 缩小后的图像，调用方负责释放；无需缩小或创建失败时返回 NULL。
static inline CGImageRef QCScannerCreateDownscaledCGImage(UIImage *image, CGFloat maxSide) {
    CGSize pixelSize = CGSizeMake(image.size.width * image.scale, image.size.height * image.scale);
    CGFloat longest = MAX(pixelSize.width, pixelSize.height);
    if (longest <= maxSide || longest <= 0.0) {
        return NULL;
    }
    CGFloat scale = maxSide / longest;
    CGSize targetSize = CGSizeMake(floor(pixelSize.width * scale), floor(pixelSize.height * scale));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:targetSize format:format];
    UIImage *scaled = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        (void)context;
        [image drawInRect:CGRectMake(0.0, 0.0, targetSize.width, targetSize.height)];
    }];
    return scaled.CGImage ? CGImageRetain(scaled.CGImage) : NULL;
}

/// 将裁剪图内的识别结果平移回原始相机帧坐标系。
/// @param result 裁剪图内解码得到的结果。
/// @param offsetX 裁剪区域在原图中的左上角 X 像素坐标。
/// @param offsetY 裁剪区域在原图中的左上角 Y 像素坐标。
/// @return 平移四角坐标后的新结果对象；失败或结果为空时返回 nil。
static inline QCQRResult *QCScannerResultByOffset(QCQRResult *result, int offsetX, int offsetY) {
    if (result == nil) {
        return nil;
    }
    QCQuad quad = result.quad;
    for (int i = 0; i < 4; i++) {
        quad.p[i].x += offsetX;
        quad.p[i].y += offsetY;
    }
    return [[QCQRResult alloc] initWithText:result.text
                                   rawBytes:result.rawBytes
                                       quad:quad
                                    version:result.version
                                    ecLevel:result.ecLevel
                                orientation:result.orientation
                                    decoded:result.decoded];
}

/// 从一帧检测结果中提取未解码候选的包围盒（含外扩运动余量），转换为归一化坐标并去重。
/// @param results 当前帧检测结果数组，可能包含 decoded = NO 的候选。
/// @param gray 当前帧灰度图像，用于归一化与边界裁剪。
/// @return 归一化坐标的 CGRect（NSValue 包装）数组，最多 3 个。
static inline NSArray<NSValue *> *QCScannerNormalizedROIsFromResults(NSArray<QCQRResult *> *results, QCGrayImage *gray) {
    NSMutableArray<NSValue *> *rects = [NSMutableArray array];
    double gw = (double)gray.width;
    double gh = (double)gray.height;
    if (gw <= 0.0 || gh <= 0.0 || results.count == 0) {
        return rects;
    }
    for (QCQRResult *r in results) {
        if (r == nil || r.decoded) {
            continue;
        }
        QCBBox box = QCQuadBoundingBox(r.quad);
        if (!isfinite(box.minX) || !isfinite(box.minY) || !isfinite(box.maxX) || !isfinite(box.maxY)) {
            continue;
        }
        double bw = box.maxX - box.minX;
        double bh = box.maxY - box.minY;
        if (bw < 6.0 || bh < 6.0) {
            continue;
        }
        // 外扩 35% 以覆盖帧间轻微位移和倾斜，同时保留二维码静区。
        double pad = fmax(12.0, 0.35 * fmax(bw, bh));
        double x0 = fmax(0.0, box.minX - pad);
        double y0 = fmax(0.0, box.minY - pad);
        double x1 = fmin(gw, box.maxX + pad);
        double y1 = fmin(gh, box.maxY + pad);
        if (x1 - x0 < 12.0 || y1 - y0 < 12.0) {
            continue;
        }
        CGRect norm = CGRectMake(x0 / gw, y0 / gh, (x1 - x0) / gw, (y1 - y0) / gh);
        CGPoint center = CGPointMake(CGRectGetMidX(norm), CGRectGetMidY(norm));
        BOOL duplicate = NO;
        for (NSUInteger i = 0; i < rects.count; i++) {
            CGRect existing = rects[i].CGRectValue;
            CGPoint existingCenter = CGPointMake(CGRectGetMidX(existing), CGRectGetMidY(existing));
            if (CGRectContainsPoint(existing, center) || CGRectContainsPoint(norm, existingCenter)) {
                duplicate = YES;
                break;
            }
        }
        if (!duplicate) {
            [rects addObject:[NSValue valueWithCGRect:norm]];
        }
        if (rects.count >= 3) {
            break;
        }
    }
    return rects;
}

/// 将归一化矩形裁剪到 [0, 1] 范围内。
/// @param rect 归一化坐标矩形。
/// @return 裁剪后的矩形。
static inline CGRect QCScannerClampNormalizedRect(CGRect rect) {
    CGFloat x0 = MAX((CGFloat)0.0, CGRectGetMinX(rect));
    CGFloat y0 = MAX((CGFloat)0.0, CGRectGetMinY(rect));
    CGFloat x1 = MIN((CGFloat)1.0, CGRectGetMaxX(rect));
    CGFloat y1 = MIN((CGFloat)1.0, CGRectGetMaxY(rect));
    if (x1 <= x0 || y1 <= y0) {
        return CGRectZero;
    }
    return CGRectMake(x0, y0, x1 - x0, y1 - y0);
}

/// 按归一化边距外扩矩形，并裁剪到 [0, 1]。
/// @param rect 归一化坐标矩形。
/// @param margin 四边外扩的归一化边距。
/// @return 外扩并裁剪后的矩形。
static inline CGRect QCScannerExpandNormalizedRect(CGRect rect, CGFloat margin) {
    return QCScannerClampNormalizedRect(CGRectInset(rect, -margin, -margin));
}

/// 计算两个归一化矩形的交并比（IoU），用于候选与已有跟踪条目关联。
/// @param a 矩形 A。
/// @param b 矩形 B。
/// @return IoU，范围 0..1。
static inline double QCScannerRectIoU(CGRect a, CGRect b) {
    CGRect inter = CGRectIntersection(a, b);
    if (CGRectIsNull(inter) || CGRectIsEmpty(inter)) {
        return 0.0;
    }
    double interArea = (double)inter.size.width * (double)inter.size.height;
    double areaA = (double)a.size.width * (double)a.size.height;
    double areaB = (double)b.size.width * (double)b.size.height;
    double unionArea = areaA + areaB - interArea;
    if (unionArea <= 1e-12) {
        return 0.0;
    }
    return interArea / unionArea;
}

/// 计算灰度补丁的清晰度评分（中心差分梯度能量，按采样点均值归一化）。
/// 只做稀疏采样（约 96x96 网格），单帧开销仅数千次整数运算，用于多帧间挑选更清晰的 ROI 补丁。
/// @param image 灰度补丁图像。
/// @return 清晰度评分；无效图像返回 0。
static inline double QCScannerPatchSharpness(QCGrayImage *image) {
    if (!image || image.width < 8 || image.height < 8 || !image.pix) {
        return 0.0;
    }
    int w = image.width;
    int h = image.height;
    const uint8_t *pix = image.pix;
    int step = MAX(1, MIN(w, h) / 96);
    double sum = 0.0;
    long count = 0;
    for (int y = step; y < h - step; y += step) {
        const uint8_t *row = pix + (size_t)y * (size_t)w;
        const uint8_t *rowUp = pix + (size_t)(y - step) * (size_t)w;
        const uint8_t *rowDown = pix + (size_t)(y + step) * (size_t)w;
        for (int x = step; x < w - step; x += step) {
            int gx = (int)row[x + step] - (int)row[x - step];
            int gy = (int)rowDown[x] - (int)rowUp[x];
            sum += (double)(gx * gx + gy * gy);
            count++;
        }
    }
    return count > 0 ? sum / (double)count : 0.0;
}

/// 将历史最佳 ROI 补丁上的识别结果按归一化矩形映射回当前灰度帧坐标。
/// @param result 补丁图内解码得到的结果。
/// @param patchWidth 补丁图宽度（像素）。
/// @param patchHeight 补丁图高度（像素）。
/// @param targetNormRect 补丁对应的当前帧归一化矩形。
/// @param targetGray 当前帧灰度图，用于换算像素坐标。
/// @return 映射到当前帧坐标系的新结果对象；失败返回 nil。
static inline QCQRResult *QCScannerResultMappedFromPatch(QCQRResult *result,
                                                              int patchWidth, int patchHeight,
                                                              CGRect targetNormRect, QCGrayImage *targetGray) {
    if (!result || patchWidth <= 0 || patchHeight <= 0 || !targetGray || targetGray.width <= 0 || targetGray.height <= 0) {
        return nil;
    }
    QCQuad quad = result.quad;
    double gw = (double)targetGray.width;
    double gh = (double)targetGray.height;
    for (int i = 0; i < 4; i++) {
        double nx = (double)targetNormRect.origin.x + ((double)quad.p[i].x / (double)patchWidth) * (double)targetNormRect.size.width;
        double ny = (double)targetNormRect.origin.y + ((double)quad.p[i].y / (double)patchHeight) * (double)targetNormRect.size.height;
        quad.p[i] = QCPointMake(nx * gw, ny * gh);
    }
    return [[QCQRResult alloc] initWithText:result.text
                                   rawBytes:result.rawBytes
                                       quad:quad
                                    version:result.version
                                    ecLevel:result.ecLevel
                                orientation:result.orientation
                                    decoded:result.decoded];
}

/// 选择用于扫码的后置广角相机。
/// purpose: 统一各扫码页的相机获取入口；`defaultDeviceWithMediaType:` 自 iOS 17 起废弃，
///          按设备类型 + 位置的查询自 iOS 10 起可用且语义明确（排除超广角与长焦，成像畸变更小）。
/// @return 后置广角相机；无后置相机的设备（如部分 iPad、模拟器异常）返回 nil，
///         调用方走既有「当前设备没有可用相机」失败路径，不改变行为。
static inline AVCaptureDevice *QCScannerPickBackWideCamera(void) {
    return [AVCaptureDevice defaultDeviceWithDeviceType:AVCaptureDeviceTypeBuiltInWideAngleCamera
                                              mediaType:AVMediaTypeVideo
                                                position:AVCaptureDevicePositionBack];
}

/// 为扫码会话配置中心连续自动对焦、近距对焦限制与连续自动曝光。
/// rationale: 系统默认对焦搜索全行程（含无穷远），近距离扫码需要多轮拉风箱才合焦，
///            期间画面持续失焦导致识别率与首解速度显著下降；限制近距范围可缩短合焦路径。
///            连续曝光避免明暗切换（开手电筒、屏幕反光）后长时间停留在错误曝光档。
/// constraint: 必须在设备已加入会话后调用；内部自行 lockForConfiguration，失败时保持设备默认配置。
///             不支持的设备能力逐一探测，缺席时静默跳过，不影响会话建立。
/// @param device 视频设备；nil 时直接返回。
static inline void QCScannerConfigureContinuousFocus(AVCaptureDevice *device) {
    if (!device) {
        return;
    }
    NSError *error = nil;
    if (![device lockForConfiguration:&error]) {
        return;
    }
    CGPoint center = CGPointMake(0.5, 0.5);
    if (device.isFocusPointOfInterestSupported &&
        [device isFocusModeSupported:AVCaptureFocusModeContinuousAutoFocus]) {
        device.focusPointOfInterest = center;
        device.focusMode = AVCaptureFocusModeContinuousAutoFocus;
    }
    if (device.isAutoFocusRangeRestrictionSupported) {
        device.autoFocusRangeRestriction = AVCaptureAutoFocusRangeRestrictionNear;
    }
    if (device.isExposurePointOfInterestSupported &&
        [device isExposureModeSupported:AVCaptureExposureModeContinuousAutoExposure]) {
        device.exposurePointOfInterest = center;
        device.exposureMode = AVCaptureExposureModeContinuousAutoExposure;
    }
    [device unlockForConfiguration];
}

/// 将设备采集帧率限制到目标上限；仅在设备支持范围内生效。
/// @param device 相机设备。
/// @param fps 目标帧率上限；<= 0 时不处理。
static inline void QCScannerApplyPreferredFrameRate(AVCaptureDevice *device, NSInteger fps) {
    if (!device || fps <= 0) {
        return;
    }
    AVFrameRateRange *bestRange = nil;
    for (AVFrameRateRange *range in device.activeFormat.videoSupportedFrameRateRanges) {
        if (fps >= range.minFrameRate && fps <= range.maxFrameRate) {
            bestRange = range;
            break;
        }
        if (bestRange == nil || range.maxFrameRate > bestRange.maxFrameRate) {
            bestRange = range;
        }
    }
    if (bestRange == nil) {
        return;
    }
    NSInteger target = MIN(fps, (NSInteger)floor(bestRange.maxFrameRate));
    NSInteger minFPS = (NSInteger)ceil(bestRange.minFrameRate);
    if (target < minFPS) {
        target = minFPS;
    }
    if (target <= 0) {
        return;
    }
    NSError *error = nil;
    if ([device lockForConfiguration:&error]) {
        CMTime duration = CMTimeMake(1, (int32_t)target);
        device.activeVideoMinFrameDuration = duration;
        device.activeVideoMaxFrameDuration = duration;
        [device unlockForConfiguration];
    }
}

/// 检测画面四周是否存在大面积纯白/纯黑留白或黑边，并返回裁掉背景后的内容区域（带少量静区外扩）。
/// 用于视频流中全屏展示方形测试图、屏幕录制黑边或白底展示低对比二维码时，避免大留白干扰局部阈值并显著缩短检测耗时。
/// @param gray 当前帧灰度图。
/// @param outRect 输出内容区域像素坐标；无显著边框时返回 NO。
/// @return YES 表示检测到需要裁剪的明显边框。
static inline BOOL QCScannerContentCropRect(QCGrayImage *gray, CGRect *outRect) {
    if (!gray || !outRect || gray.width < 128 || gray.height < 128 || !gray.pix) {
        return NO;
    }
    int w = gray.width;
    int h = gray.height;
    const uint8_t *pix = gray.pix;
    const int needCol = (int)ceil((double)h * 0.98);
    int left = 0, right = w - 1, top = 0, bottom = h - 1;
    while (left <= right) {
        int cnt = 0;
        for (int y = 0; y < h; y++) {
            uint8_t v = pix[(size_t)y * (size_t)w + (size_t)left];
            if (v <= 15 || v >= 240) { cnt++; }
        }
        if (cnt < needCol) { break; }
        left++;
    }
    while (right >= left) {
        int cnt = 0;
        for (int y = 0; y < h; y++) {
            uint8_t v = pix[(size_t)y * (size_t)w + (size_t)right];
            if (v <= 15 || v >= 240) { cnt++; }
        }
        if (cnt < needCol) { break; }
        right--;
    }
    if (right < left) {
        return NO;
    }
    int rowSpan = right - left + 1;
    int needRowSpan = (int)ceil((double)rowSpan * 0.98);
    while (top <= bottom) {
        int cnt = 0;
        const uint8_t *row = pix + (size_t)top * (size_t)w;
        for (int x = left; x <= right; x++) {
            uint8_t v = row[x];
            if (v <= 15 || v >= 240) { cnt++; }
        }
        if (cnt < needRowSpan) { break; }
        top++;
    }
    while (bottom >= top) {
        int cnt = 0;
        const uint8_t *row = pix + (size_t)bottom * (size_t)w;
        for (int x = left; x <= right; x++) {
            uint8_t v = row[x];
            if (v <= 15 || v >= 240) { cnt++; }
        }
        if (cnt < needRowSpan) { break; }
        bottom--;
    }
    if (bottom < top) {
        return NO;
    }
    int cw = right - left + 1;
    int ch = bottom - top + 1;
    if (cw < 64 || ch < 64) {
        return NO;
    }
    double oldArea = (double)w * (double)h;
    double newArea = (double)cw * (double)ch;
    // 只有明显裁掉至少 15% 画面面积时才启用兜底，避免对普通恰好带白边的二维码做无意义裁剪。
    if (newArea > oldArea * 0.85) {
        return NO;
    }
    // 不再向饱和背景外扩：外扩会把刚裁掉的白边/黑边重新带回，低对比码仍会被边界块阈值污染。
    int x0 = left;
    int y0 = top;
    int x1 = right + 1;
    int y1 = bottom + 1;
    *outRect = CGRectMake(x0, y0, x1 - x0, y1 - y0);
    return (x1 - x0) >= 64 && (y1 - y0) >= 64;
}

/// 过滤出已成功解码的结果，保持原顺序；自动档会带 returnUnreadableDetections，需要剔除不可读候选。
/// @param results 检测返回的全部结果，可为 nil。
/// @return 仅包含 decoded == YES 的结果数组；无结果时返回空数组。
static inline NSArray<QCQRResult *> *QCScannerDecodedResults(NSArray<QCQRResult *> *results) {
    NSMutableArray<QCQRResult *> *out = [NSMutableArray array];
    for (QCQRResult *r in results) {
        if (r.decoded) { [out addObject:r]; }
    }
    return out;
}

/// 按多码策略从检测结果中选择唯一可解码结果；多码模式才可能返回多个候选。
/// 默认优先离画面中心最近的二维码，距离相同取包围盒面积更大的结果；preferLargest 为 YES 时优先面积最大。
static inline QCQRResult *QCScannerPreferredDecodedResult(NSArray<QCQRResult *> *results,
                                                       int width, int height,
                                                       BOOL preferLargest) {
    if (results.count == 0) {
        return nil;
    }
    double cx = (double)width * 0.5;
    double cy = (double)height * 0.5;
    QCQRResult *best = nil;
    double bestDist2 = 0.0;
    double bestArea = 0.0;
    for (QCQRResult *r in results) {
        if (!r.decoded) {
            continue;
        }
        QCBBox box = QCQuadBoundingBox(r.quad);
        double bw = MAX(0.0, box.maxX - box.minX);
        double bh = MAX(0.0, box.maxY - box.minY);
        double area = bw * bh;
        double dx = (box.minX + box.maxX) * 0.5 - cx;
        double dy = (box.minY + box.maxY) * 0.5 - cy;
        double dist2 = dx * dx + dy * dy;
        if (!best) {
            best = r;
            bestDist2 = dist2;
            bestArea = area;
            continue;
        }
        BOOL better = NO;
        if (preferLargest) {
            if (area > bestArea + 1e-6) {
                better = YES;
            } else if (fabs(area - bestArea) <= 1e-6 && dist2 < bestDist2 - 1e-6) {
                better = YES;
            }
        } else {
            if (dist2 < bestDist2 - 1e-6) {
                better = YES;
            } else if (fabs(dist2 - bestDist2) <= 1e-6 && area > bestArea + 1e-6) {
                better = YES;
            }
        }
        if (better) {
            best = r;
            bestDist2 = dist2;
            bestArea = area;
        }
    }
    return best;
}

/// 统计检测结果中互不重叠的二维码候选数量（含未解码的检测结果），用于判断当前画面是否为多码场景。
/// 同一位置同时出现已解码与不可读检测结果（IoU > 0.45）时合并计为同一个码。
/// @param results 检测返回的全部结果，可为 nil。
/// @param width 帧/图像宽度（像素）。
/// @param height 帧/图像高度（像素）。
/// @return 互不重叠的候选数量；results 为空或尺寸无效时返回 0。
static inline NSInteger QCScannerDistinctDetectionCount(NSArray<QCQRResult *> *results, int width, int height) {
    if (results.count == 0 || width <= 0 || height <= 0) {
        return 0;
    }
    NSMutableArray<NSValue *> *boxes = [NSMutableArray array];
    NSInteger count = 0;
    for (QCQRResult *r in results) {
        QCBBox b = QCQuadBoundingBox(r.quad);
        double bw = b.maxX - b.minX;
        double bh = b.maxY - b.minY;
        if (!isfinite(bw) || !isfinite(bh) || bw <= 0.0 || bh <= 0.0) {
            count++;
            continue;
        }
        CGRect rect = CGRectMake((CGFloat)(b.minX / (double)width),
                                 (CGFloat)(b.minY / (double)height),
                                 (CGFloat)(bw / (double)width),
                                 (CGFloat)(bh / (double)height));
        BOOL duplicate = NO;
        for (NSValue *value in boxes) {
            if (QCScannerRectIoU(rect, value.CGRectValue) > 0.45) {
                duplicate = YES;
                break;
            }
        }
        if (!duplicate) {
            [boxes addObject:[NSValue valueWithCGRect:rect]];
            count++;
        }
    }
    return count;
}
