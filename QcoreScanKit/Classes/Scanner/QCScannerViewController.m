//
//  QCScannerViewController.m
//  QcoreScanKit
//
//  标准二维码扫描页面实现。使用 Frame 手动布局，不依赖 Auto Layout；图标优先读取资源包并支持 SF Symbols 回退。
//

#import "QCScannerViewController.h"
#import "QCScannerOverlayView.h"
#import "QCScannerResource.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <PhotosUI/PhotosUI.h>
#import <math.h>
#import <os/signpost.h>

static NSString *const kQCScannerSessionQueueName = @"com.qcorescankit.scanner.session";
static NSString *const kQCScannerVideoQueueName = @"com.qcorescankit.scanner.video";

/// 获取扫描页性能埋点日志对象（Points of Interest），用于 Instruments/os_signpost 观测帧处理与 ROI 解码耗时。
/// @return 进程内单例 os_log_t。
static os_log_t QCScannerSignpostLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.qcorescankit.scanner", OS_LOG_CATEGORY_POINTS_OF_INTEREST);
    });
    return log;
}

static const CGFloat kQCScannerTopBarTopInset = 8.0;
static const CGFloat kQCScannerTopBarHorizontalInset = 16.0;
static const CGFloat kQCScannerTopBarHeight = 44.0;
static const CGFloat kQCScannerTitleHeight = 26.0;

/// QCScannerMakeCircleButton：扫描页面界面与交互处理。
/// @param accessibilityLabel 无障碍朗读文案。
/// @param diameter 控件直径（pt）。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static UIButton *QCScannerMakeCircleButton(NSString *accessibilityLabel, CGFloat diameter) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.tintColor = [UIColor whiteColor];
    button.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
    button.layer.cornerRadius = diameter * 0.5;
    button.layer.masksToBounds = YES;
    button.accessibilityLabel = accessibilityLabel;
    return button;
}

/// 将相机输出的 CVPixelBuffer 转为灰度图：优先直接拷贝 NV12 Y 平面，BGRA 回退为亮度投影。
/// 会复用调用方传入的灰度缓冲以消除每帧 malloc/free；尺寸变化时自动重建。
/// @param pixelBuffer 相机输出的像素缓冲区。
/// @param reusable 上一帧复用的灰度图；可为 nil。
/// @return 成功返回可复用灰度图（可能为新对象）；失败返回 nil。
static QCGrayImage * _Nullable QCScannerGrayImageFromPixelBuffer(CVPixelBufferRef pixelBuffer,
                                                                 QCGrayImage * _Nullable reusable) {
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
static BOOL QCScannerPixelBufferHasChromaContrast(CVPixelBufferRef pixelBuffer) {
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
static QCGrayImage * _Nullable QCScannerColorChannelFromPixelBuffer(CVPixelBufferRef pixelBuffer,
                                                                   QCChannelMode mode,
                                                                   QCGrayImage * _Nullable reusable) {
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
static CGImageRef _Nullable QCScannerCreateNormalizedCGImage(UIImage *image) {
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
    UIImage *normalized = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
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
static CGImageRef _Nullable QCScannerCreateDownscaledCGImage(UIImage *image, CGFloat maxSide) {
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
    UIImage *scaled = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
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
static QCQRResult * _Nullable QCScannerResultByOffset(QCQRResult * _Nullable result, int offsetX, int offsetY) {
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
static NSArray<NSValue *> *QCScannerNormalizedROIsFromResults(NSArray<QCQRResult *> *results, QCGrayImage *gray) {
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
static CGRect QCScannerClampNormalizedRect(CGRect rect) {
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
static CGRect QCScannerExpandNormalizedRect(CGRect rect, CGFloat margin) {
    return QCScannerClampNormalizedRect(CGRectInset(rect, -margin, -margin));
}

/// 计算两个归一化矩形的交并比（IoU），用于候选与已有跟踪条目关联。
/// @param a 矩形 A。
/// @param b 矩形 B。
/// @return IoU，范围 0..1。
static double QCScannerRectIoU(CGRect a, CGRect b) {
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
static double QCScannerPatchSharpness(QCGrayImage *image) {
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
static QCQRResult * _Nullable QCScannerResultMappedFromPatch(QCQRResult * _Nullable result,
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

/// 将设备采集帧率限制到目标上限；仅在设备支持范围内生效。
/// @param device 相机设备。
/// @param fps 目标帧率上限；<= 0 时不处理。
static void QCScannerApplyPreferredFrameRate(AVCaptureDevice *device, NSInteger fps) {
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

/// 跨帧 ROI 跟踪条目：保存归一化区域、帧间速度、置信度与连续命中/丢失次数。
@interface QCScannerROITrack : NSObject
/// 归一化坐标下的预测区域（x/y/w/h 均在 0..1）。
@property (nonatomic, assign) CGRect rect;
/// 归一化坐标下每帧中心位移速度（EMA 平滑）。
@property (nonatomic, assign) CGPoint velocity;
/// 跟踪置信度，范围 0..1；命中递增、丢失衰减。
@property (nonatomic, assign) double confidence;
/// 连续命中次数。
@property (nonatomic, assign) NSUInteger hitCount;
/// 连续丢失次数；达到上限后淘汰该跟踪条目。
@property (nonatomic, assign) NSUInteger missCount;
@end

@implementation QCScannerROITrack
@end

/// 多帧最佳 ROI 补丁：保存最近若干帧中清晰度最高的兴趣区域灰度块，限制尺寸与数量以控制内存。
@interface QCScannerBestROIPatch : NSObject
/// 补丁在原始帧中的归一化坐标（含运动外扩边距）。
@property (nonatomic, assign) CGRect normalizedRect;
/// 清晰度评分（梯度能量，越大越清晰）。
@property (nonatomic, assign) double sharpness;
/// 最近一次命中的帧序号。
@property (nonatomic, assign) NSUInteger lastFrameSerial;
/// 裁剪后的灰度补丁（长边不超过 384 像素）。
@property (nonatomic, strong, nullable) QCGrayImage *image;
@end

@implementation QCScannerBestROIPatch
@end

@interface QCScannerViewController () <AVCaptureVideoDataOutputSampleBufferDelegate, PHPickerViewControllerDelegate>

@property (nonatomic, strong) UIView *previewContainer;
@property (nonatomic, strong) AVCaptureVideoPreviewLayer *previewLayer;
@property (nonatomic, strong) QCScannerOverlayView *scanOverlayView;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, strong) UIButton *torchButton;
@property (nonatomic, strong) UILabel *torchLabel;
@property (nonatomic, strong) UIButton *albumButton;
@property (nonatomic, strong) UILabel *albumLabel;
@property (nonatomic, strong) UIView *messageView;
@property (nonatomic, strong) UILabel *messageTitleLabel;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic, strong) UIButton *settingsButton;
@property (nonatomic, strong) UILabel *toastLabel;
@property (nonatomic, strong) UIView *loadingView;
@property (nonatomic, strong) UIView *loadingPanel;
@property (nonatomic, strong) UIActivityIndicatorView *loadingIndicator;
@property (nonatomic, strong) UILabel *loadingLabel;

@property (atomic, strong, nullable) AVCaptureSession *captureSession;
@property (nonatomic, strong, nullable) AVCaptureDeviceInput *videoInput;
@property (nonatomic, strong, nullable) AVCaptureVideoDataOutput *videoOutput;
@property (nonatomic, strong) dispatch_queue_t sessionQueue;
@property (nonatomic, strong) dispatch_queue_t videoOutputQueue;
@property (atomic, assign) BOOL scanning;
@property (nonatomic, assign) BOOL sessionConfigured;
@property (nonatomic, assign) BOOL configuringSession;
@property (nonatomic, assign) BOOL sessionUnavailable;
@property (nonatomic, assign) BOOL cameraAuthorized;
@property (nonatomic, assign) BOOL viewVisible;
@property (nonatomic, assign) BOOL pendingStart;
@property (nonatomic, assign) BOOL torchOn;
@property (nonatomic, assign) CGSize lastLayoutSize;
@property (nonatomic, strong, nullable) id rotationCoordinator;
@property (atomic, assign) NSUInteger consecutiveMissCount;
@property (nonatomic, strong) NSMutableArray<QCScannerROITrack *> *cachedROITracks;
@property (nonatomic, assign) NSUInteger roiMissFrameCount;
/// 多帧最佳 ROI 补丁缓存（最多 3 个，仅视频输出队列读写），用于在后续帧模糊/抖动时复用更清晰的历史补丁。
@property (nonatomic, strong) NSMutableArray<QCScannerBestROIPatch *> *bestROIPatches;
/// 视频帧递增序号，用于淘汰过期的历史补丁。
@property (nonatomic, assign) NSUInteger frameSerial;
/// 自动变焦重试状态（仅视频输出队列读写）：当前倍率（1 表示未启用）、开始时间与冷却结束时间。
@property (nonatomic, assign) CGFloat autoZoomRetryFactor;
@property (nonatomic, assign) CFAbsoluteTime autoZoomRetryStart;
@property (nonatomic, assign) CFAbsoluteTime autoZoomCooldownUntil;
@property (nonatomic, assign) NSUInteger autoZoomNoCandidateFrames;
@property (nonatomic, strong, nullable) QCGrayImage *grayBuffer;
@property (nonatomic, strong, nullable) QCGrayImage *colorChannelBuffer;
/// 手动多码选择：当前候选与候选框，仅在主线程读写。
@property (nonatomic, strong) NSMutableArray<QCQRResult *> *multiCodeCandidates;
@property (nonatomic, strong) NSMutableDictionary<NSString *, UIView *> *multiCodeBoxes;
@property (nonatomic, assign) CGSize multiCodeCandidateBufferSize;
@property (nonatomic, copy) NSArray<NSString *> *multiCodeCandidateTexts;
/// 手动多码选择：是否正在等待用户点选（主线程写、视频队列读）与连续无多码帧计数（视频队列读写）。
@property (atomic, assign) BOOL waitingForManualSelection;
@property (atomic, assign) NSUInteger manualMissCount;
/// Deep 帧预算放大倍数：Deep 帧用满预算仍未识别时逐次放大（上限 1 秒），识别成功后复位；
/// 用于性能较弱的设备，避免固定 300ms 在同一位置反复超时导致远距离小码、褶皱等场景长期无法识别。
@property (nonatomic, assign) double deepFrameBudgetBoost;
@property (atomic, assign) NSUInteger framesToSkip;
@property (atomic, assign, readwrite) CFTimeInterval lastFrameProcessingDuration;

@end

@implementation QCScannerViewController {
    BOOL _permissionRequestInFlight;
    NSUInteger _toastToken;
    BOOL _navigationBarWasHidden;
    BOOL _didChangeNavigationBarVisibility;
}

#pragma mark - Life Cycle

/// 使用 XIB 名称与 bundle 初始化视图控制器。
/// @param nibNameOrNil Storyboard/XIB 名称；nil 表示使用编程方式加载视图。
/// @param nibBundleOrNil 加载 XIB 所用的 bundle；nil 表示使用主 bundle。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithNibName:(NSString *)nibNameOrNil bundle:(NSBundle *)nibBundleOrNil {
    self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil];
    if (self) {
        [self commonInit];
    }
    return self;
}

/// 通过 NSCoder 解码初始化视图控制器。
/// @param coder NSCoder 解码器对象。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) {
        [self commonInit];
    }
    return self;
}

/// 释放对象资源并清理通知监听。
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

/// 初始化页面基础配置与界面元素。
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];
    [self setupUI];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleAppWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleAppDidBecomeActive:)
                                                 name:UIApplicationDidBecomeActiveNotification
                                               object:nil];
}

/// 处理视图即将显示或消失时的回调。
/// @param animated 是否使用动画。
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self hideNavigationBarIfNeededForAnimated:animated];
    self.viewVisible = YES;
    self.pendingStart = YES;
    [self beginCameraFlow];
}

/// 处理视图已经显示或完成转场后的回调。
/// @param animated 是否使用动画。
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // 导航栏隐藏或转场完成后安全区可能延迟更新，此处再触发一次布局，避免部分机型按钮停留在旧位置
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    [self updateVideoOrientation];
    if (self.messageView.hidden) {
        [self.scanOverlayView startScanLineAnimation];
    }
}

/// 处理视图即将显示或消失时的回调。
/// @param animated 是否使用动画。
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self restoreNavigationBarIfNeededForAnimated:animated];
    self.viewVisible = NO;
    self.pendingStart = NO;
    [self hideAlbumDecodingState];
    [self.scanOverlayView stopScanLineAnimation];
    [self stopScanning];
    [self setTorchOn:NO completion:nil];
}

/// 视图完成布局后同步更新子控件 Frame。
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutContentWithBoundsUpdate:YES];
    // 候选框按相机图像等比映射到预览容器，布局变化（旋转/分屏）后需要按最新尺寸重排。
    [self layoutMultiCodeCandidateBoxes];
}

/// 安全区发生变化时触发布局刷新。
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self.view setNeedsLayout];
}

/// 返回当前页面偏好的系统界面样式。
/// @return 返回计算结果。
- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

#pragma mark - Navigation Appearance

/// 隐藏 hideNavigationBarIfNeededForAnimated: 对应的界面内容。
/// @param animated 是否使用动画。
- (void)hideNavigationBarIfNeededForAnimated:(BOOL)animated {
    UINavigationController *navigationController = self.navigationController;
    if (!navigationController) {
        _didChangeNavigationBarVisibility = NO;
        return;
    }
    _navigationBarWasHidden = navigationController.isNavigationBarHidden;
    if (_navigationBarWasHidden) {
        _didChangeNavigationBarVisibility = NO;
        return;
    }
    _didChangeNavigationBarVisibility = YES;
    [navigationController setNavigationBarHidden:YES animated:animated];
}

/// 执行 restoreNavigationBarIfNeededForAnimated: 对应的业务逻辑。
/// @param animated 是否使用动画。
- (void)restoreNavigationBarIfNeededForAnimated:(BOOL)animated {
    if (!_didChangeNavigationBarVisibility) {
        return;
    }
    _didChangeNavigationBarVisibility = NO;
    UINavigationController *navigationController = self.navigationController;
    if (navigationController && navigationController.isNavigationBarHidden != _navigationBarWasHidden) {
        [navigationController setNavigationBarHidden:_navigationBarWasHidden animated:animated];
    }
}

#pragma mark - Setup

/// 初始化页面基础配置与界面元素。
- (void)commonInit {
    _continuousScan = NO;
    _continuousScanInterval = 1.5;
    _showsTorchButton = YES;
    _showsAlbumButton = YES;
    _showsBackButton = YES;
    _torchButtonTitle = @"手电筒";
    _albumButtonTitle = @"相册";
    _buttonBackgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
    _buttonTintColor = [UIColor whiteColor];
    _titleText = @"扫描二维码";
    _hintText = @"将二维码放入框内，即可自动扫描";
    _scanAreaMaxSide = 280.0;
    _scanAreaHorizontalInset = 40.0;
    _accentColor = [UIColor colorWithRed:0.24 green:0.82 blue:1.0 alpha:1.0];
    _qrOptions = QCQROptionsDefault();
    _qrOptions.multi = NO;
    _qrOptions.pureBarcode = NO;
    _qrOptions.maxResults = 1;
    _qrOptions.returnUnreadableDetections = NO;
    _qrOptions.effort = QCDetectorEffortBalanced;
    _qrOptions.timeBudgetMs = 0.0;
    _liveScanMode = QCScannerLiveScanModeAuto;
    _liveFrameTimeBudget = 0.15;
    _liveDeepFrameTimeBudget = 0.30;
    _albumDecodeTimeBudget = 8.0;
    _multiCodeStrategy = QCScannerMultiCodeStrategyNearestCenter;
    _showsMultiCodeCandidateBoxes = YES;
    _multiCodeCandidates = [NSMutableArray array];
    _multiCodeBoxes = [NSMutableDictionary dictionary];
    _multiCodeCandidateTexts = @[];
    _liveROIReuseEnabled = YES;
    _autoZoomRetryEnabled = YES;
    _captureSessionPreset = AVCaptureSessionPresetHigh;
    _preferredFramesPerSecond = 30;
    _adaptiveFrameSkippingEnabled = YES;
    _thermalThrottlingEnabled = YES;
    _framesToSkip = 0;
    _lastFrameProcessingDuration = 0.0;
    _consecutiveMissCount = 0;
    _deepFrameBudgetBoost = 1.0;
    _cachedROITracks = [NSMutableArray array];
    _roiMissFrameCount = 0;
    _bestROIPatches = [NSMutableArray array];
    _frameSerial = 0;
    _autoZoomRetryFactor = 1.0;
    _autoZoomRetryStart = 0.0;
    _autoZoomCooldownUntil = 0.0;
    _autoZoomNoCandidateFrames = 0;
    // 串行队列必须显式携带 QoS：不带 QoS 的队列会被重定向到基础优先级 0 的根队列，
    // 当 User-initiated 的主线程或用户操作链路等待相机配置、识别结果时会被判定为优先级反转并降速。
    // 扫描页仅在用户主动扫码时运行，统一使用 User-initiated 与前台的交互优先级保持一致。
    dispatch_queue_attr_t sessionAttr =
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
    _sessionQueue = dispatch_queue_create(kQCScannerSessionQueueName.UTF8String, sessionAttr);
    dispatch_queue_attr_t videoAttr =
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
    _videoOutputQueue = dispatch_queue_create(kQCScannerVideoQueueName.UTF8String, videoAttr);
    self.modalPresentationStyle = UIModalPresentationFullScreen;
    self.modalPresentationCapturesStatusBarAppearance = YES;
    self.hidesBottomBarWhenPushed = YES;
}

/// 配置并初始化 setupUI 所需的界面内容。
- (void)setupUI {
    [self.view addSubview:self.previewContainer];
    [self.previewContainer.layer addSublayer:self.previewLayer];
    [self.view addSubview:self.scanOverlayView];
    [self.view addSubview:self.closeButton];
    [self.view addSubview:self.titleLabel];
    [self.view addSubview:self.hintLabel];
    [self.view addSubview:self.torchButton];
    [self.view addSubview:self.torchLabel];
    [self.view addSubview:self.albumButton];
    [self.view addSubview:self.albumLabel];
    [self.view addSubview:self.messageView];
    [self.view addSubview:self.toastLabel];
    [self.view addSubview:self.loadingView];
    self.scanOverlayView.accentColor = self.accentColor;
    self.settingsButton.backgroundColor = self.accentColor;
    [self applyButtonAppearance];
    [self updateBackButtonAppearance];
    [self updateTorchButtonAppearance];
    [self updateAlbumButtonAppearance];
    [self refreshTorchAvailability];
    [self refreshAlbumAvailability];
}

#pragma mark - Layout

/// 执行 layoutContentWithBoundsUpdate:，根据边界、内容与安全区更新控件布局。
/// @param boundsUpdate 参数 boundsUpdate，用于控制当前方法的处理逻辑。
- (void)layoutContentWithBoundsUpdate:(BOOL)boundsUpdate {
    CGRect bounds = self.view.bounds;
    if (CGRectIsEmpty(bounds)) {
        return;
    }
    CGFloat width = bounds.size.width;
    CGFloat height = bounds.size.height;
    UIEdgeInsets safeInsets = self.view.safeAreaInsets;
    CGFloat safeTop = safeInsets.top;
    CGFloat safeBottom = safeInsets.bottom;
    CGFloat safeLeft = safeInsets.left;
    CGFloat safeRight = width - safeInsets.right;
    CGFloat safeWidth = MAX(0.0, safeRight - safeLeft);
    CGFloat safeHeight = MAX(0.0, height - safeTop - safeBottom);

    self.previewContainer.frame = bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.previewLayer.frame = self.previewContainer.bounds;
    [CATransaction commit];
    self.scanOverlayView.frame = bounds;

    // 顶部栏统一使用 44pt 高度，与系统导航栏的左右边距和垂直节奏保持一致
    CGFloat topBarTop = safeTop + kQCScannerTopBarTopInset;
    CGFloat topBarBottom = topBarTop + kQCScannerTopBarHeight;
    CGFloat topBarCenterY = topBarTop + kQCScannerTopBarHeight * 0.5;

    // 取景框：始终位于左右安全区内
    CGFloat horizontalInset = MAX(0.0, self.scanAreaHorizontalInset);
    CGFloat availableWidth = MAX(0.0, safeWidth - horizontalInset * 2.0);
    CGFloat side = MIN(self.scanAreaMaxSide, MIN(availableWidth, safeHeight * 0.52));
    if (side < 80.0) {
        side = MAX(60.0, MIN(safeWidth, safeHeight) - 32.0);
    }
    side = floor(side);
    CGFloat scanTop = floor(safeTop + (safeHeight - side) * 0.40);
    scanTop = MAX(scanTop, topBarBottom + 12.0);
    CGFloat bottomLimit = height - safeBottom - 112.0 - side;
    if (bottomLimit > safeTop + 56.0 && scanTop > bottomLimit) {
        scanTop = floor(bottomLimit);
    }
    CGRect scanRect = CGRectMake(floor(safeLeft + (safeWidth - side) * 0.5), scanTop, side, side);
    self.scanOverlayView.scanRect = scanRect;

    // 顶部返回按钮与标题：按钮宽度随标题自适应，并避开左右安全区；
    // 标题始终以整个视图宽度中心为水平中心，左右以对称宽度避让返回按钮与安全区
    CGFloat closeSize = kQCScannerTopBarHeight;
    CGFloat closeWidth = closeSize;
    if (self.backButtonTitle.length > 0) {
        UIFont *font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
        CGSize textSize = [self.backButtonTitle sizeWithAttributes:@{NSFontAttributeName: font}];
        CGFloat reservedTitleWidth = (self.titleText.length > 0) ? 84.0 : 8.0;
        CGFloat maxWidth = MAX(closeSize,
                               safeWidth - kQCScannerTopBarHorizontalInset * 2.0 - 8.0 - reservedTitleWidth - 16.0);
        // 图片 22pt + 间隔 4pt + 左右内边距 20pt
        CGFloat contentWidth = ceil(textSize.width) + 22.0 + 4.0 + 20.0;
        closeWidth = MIN(MAX(closeSize, contentWidth), maxWidth);
    }
    if (self.showsBackButton) {
        self.closeButton.hidden = NO;
        self.closeButton.frame = CGRectMake(safeLeft + kQCScannerTopBarHorizontalInset,
                                            round(topBarCenterY - closeSize * 0.5),
                                            closeWidth,
                                            closeSize);
        self.closeButton.layer.cornerRadius = closeSize * 0.5;
    } else {
        self.closeButton.hidden = YES;
        self.closeButton.frame = CGRectZero;
    }
    CGFloat titleCenterX = width * 0.5;
    CGFloat titleLeftLimit = safeLeft + kQCScannerTopBarHorizontalInset;
    if (self.showsBackButton) {
        titleLeftLimit = MAX(titleLeftLimit, CGRectGetMaxX(self.closeButton.frame) + 8.0);
    }
    CGFloat titleRightLimit = safeRight - kQCScannerTopBarHorizontalInset;
    CGFloat titleHalfWidth = MIN(MAX(0.0, titleCenterX - titleLeftLimit),
                                 MAX(0.0, titleRightLimit - titleCenterX));
    CGFloat titleWidth = titleHalfWidth * 2.0;
    self.titleLabel.frame = CGRectMake(titleCenterX - titleHalfWidth,
                                       round(topBarCenterY - kQCScannerTitleHeight * 0.5),
                                       titleWidth,
                                       kQCScannerTitleHeight);
    self.titleLabel.hidden = (self.titleText.length == 0) || (titleWidth < 1.0);

    // 底部功能按钮区域保持在安全区内
    BOOL showTorch = !self.torchButton.hidden;
    BOOL showAlbum = !self.albumButton.hidden;
    CGFloat controlTop = height - safeBottom - 104.0;
    if (controlTop < safeTop + 56.0) {
        controlTop = safeTop + 56.0;
    }

    // 提示文案：位于取景框下方，不遮挡底部按钮
    BOOL hintHidden = (!self.messageView.hidden) || (self.hintText.length == 0);
    self.hintLabel.hidden = hintHidden;
    if (!hintHidden) {
        CGFloat hintWidth = MAX(0.0, safeWidth - 40.0);
        CGSize hintSize = [self.hintLabel sizeThatFits:CGSizeMake(hintWidth, CGFLOAT_MAX)];
        CGFloat hintHeight = ceil(hintSize.height);
        CGFloat hintTop = CGRectGetMaxY(scanRect) + 18.0;
        CGFloat hintMaxTop = controlTop - 12.0 - hintHeight;
        if (hintMaxTop >= safeTop + 56.0 && hintTop > hintMaxTop) {
            hintTop = hintMaxTop;
        }
        self.hintLabel.frame = CGRectMake(safeLeft + 20.0, round(hintTop), hintWidth, hintHeight);
    }

    CGFloat labelWidth = MIN(84.0, MAX(40.0, safeWidth * 0.5 - 8.0));
    CGFloat centerX = safeLeft + safeWidth * 0.5;
    CGFloat spacing = MIN(62.0, MAX(0.0, safeWidth * 0.5 - labelWidth * 0.5 - 8.0));
    if (showTorch && showAlbum) {
        [self layoutControlButton:self.torchButton label:self.torchLabel centerX:centerX - spacing top:controlTop labelWidth:labelWidth];
        [self layoutControlButton:self.albumButton label:self.albumLabel centerX:centerX + spacing top:controlTop labelWidth:labelWidth];
    } else if (showTorch) {
        [self layoutControlButton:self.torchButton label:self.torchLabel centerX:centerX top:controlTop labelWidth:labelWidth];
    } else if (showAlbum) {
        [self layoutControlButton:self.albumButton label:self.albumLabel centerX:centerX top:controlTop labelWidth:labelWidth];
    }

    self.scanOverlayView.hidden = !self.messageView.hidden;
    [self layoutMessageViewWithBounds:bounds scanRect:scanRect safeInsets:safeInsets];
    [self layoutToastWithBounds:bounds safeInsets:safeInsets];
    self.loadingView.frame = bounds;
    if (!self.loadingView.hidden) {
        CGFloat panelWidth = MIN(148.0, MAX(120.0, safeWidth - 64.0));
        CGFloat panelHeight = 112.0;
        self.loadingPanel.frame = CGRectMake(round(safeLeft + (safeWidth - panelWidth) * 0.5),
                                             round(safeTop + (safeHeight - panelHeight) * 0.5),
                                             panelWidth,
                                             panelHeight);
        CGFloat indicatorSize = 36.0;
        self.loadingIndicator.frame = CGRectMake(round((panelWidth - indicatorSize) * 0.5),
                                                 20.0,
                                                 indicatorSize,
                                                 indicatorSize);
        self.loadingLabel.frame = CGRectMake(10.0, 66.0, panelWidth - 20.0, 20.0);
    }

    if (boundsUpdate && !CGSizeEqualToSize(self.lastLayoutSize, bounds.size)) {
        self.lastLayoutSize = bounds.size;
        if (self.sessionConfigured) {
            [self updateVideoOrientation];
        }
    }
}

/// 执行 layoutControlButton:label:centerX:top:labelWidth:，根据边界、内容与安全区更新控件布局。
/// @param button 目标按钮控件。
/// @param label 目标文本标签。
/// @param centerX 目标水平中心坐标。
/// @param top 顶部坐标或上边距。
/// @param labelWidth 标题标签可用宽度。
- (void)layoutControlButton:(UIButton *)button
                      label:(UILabel *)label
                    centerX:(CGFloat)centerX
                        top:(CGFloat)top
                 labelWidth:(CGFloat)labelWidth {
    CGFloat buttonSize = 52.0;
    button.frame = CGRectMake(round(centerX - buttonSize * 0.5), round(top), buttonSize, buttonSize);
    label.frame = CGRectMake(round(centerX - labelWidth * 0.5), round(top + buttonSize + 6.0), labelWidth, 18.0);
}

/// 执行 layoutMessageViewWithBounds:scanRect:safeInsets:，根据边界、内容与安全区更新控件布局。
/// @param bounds 视图边界区域。
/// @param scanRect 取景框区域。
/// @param safeInsets 当前视图的安全区边距。
- (void)layoutMessageViewWithBounds:(CGRect)bounds scanRect:(CGRect)scanRect safeInsets:(UIEdgeInsets)safeInsets {
    if (self.messageView.hidden) {
        return;
    }
    CGFloat safeWidth = MAX(0.0, bounds.size.width - safeInsets.left - safeInsets.right);
    CGFloat width = MIN(336.0, MAX(0.0, safeWidth - 48.0));
    if (width < 200.0) {
        width = MAX(0.0, safeWidth - 24.0);
    }
    if (width < 120.0) {
        width = MAX(0.0, safeWidth - 16.0);
    }
    CGFloat padding = 24.0;
    CGFloat textWidth = MAX(0.0, width - padding * 2.0);
    CGSize titleSize = [self.messageTitleLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
    CGSize messageSize = [self.messageLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
    CGFloat titleHeight = ceil(titleSize.height);
    CGFloat messageHeight = ceil(messageSize.height);
    BOOL showSettings = !self.settingsButton.hidden;
    CGFloat height = padding + titleHeight + 10.0 + messageHeight + (showSettings ? 20.0 + 42.0 : 0.0) + padding;
    CGFloat centerY = (scanRect.size.height > 0.0) ? CGRectGetMidY(scanRect) : (safeInsets.top + (bounds.size.height - safeInsets.top - safeInsets.bottom) * 0.45);
    CGFloat maxY = bounds.size.height - safeInsets.bottom - 112.0;
    CGFloat originY = centerY - height * 0.5;
    if (originY + height > maxY) {
        originY = maxY - height;
    }
    CGFloat minY = safeInsets.top + 60.0;
    if (originY < minY) {
        originY = minY;
    }
    CGFloat originX = safeInsets.left + (safeWidth - width) * 0.5;
    self.messageView.frame = CGRectMake(round(originX), round(originY), width, height);
    CGFloat cursorY = padding;
    self.messageTitleLabel.frame = CGRectMake(padding, cursorY, textWidth, titleHeight);
    cursorY += titleHeight + 10.0;
    self.messageLabel.frame = CGRectMake(padding, cursorY, textWidth, messageHeight);
    cursorY += messageHeight + 20.0;
    if (showSettings) {
        CGFloat settingsWidth = MIN(132.0, textWidth);
        self.settingsButton.frame = CGRectMake(round((width - settingsWidth) * 0.5), round(cursorY), settingsWidth, 42.0);
    } else {
        self.settingsButton.frame = CGRectZero;
    }
}

/// 执行 layoutToastWithBounds:safeInsets:，根据边界、内容与安全区更新控件布局。
/// @param bounds 视图边界区域。
/// @param safeInsets 当前视图的安全区边距。
- (void)layoutToastWithBounds:(CGRect)bounds safeInsets:(UIEdgeInsets)safeInsets {
    if (self.toastLabel.hidden || self.toastLabel.text.length == 0) {
        return;
    }
    CGFloat safeWidth = MAX(0.0, bounds.size.width - safeInsets.left - safeInsets.right);
    CGFloat maxWidth = MIN(MAX(0.0, safeWidth - 32.0), 280.0);
    CGFloat textMaxWidth = MAX(0.0, maxWidth - 28.0);
    CGSize textSize = [self.toastLabel sizeThatFits:CGSizeMake(textMaxWidth, CGFLOAT_MAX)];
    CGFloat textWidth = MIN(textMaxWidth, ceil(textSize.width));
    CGFloat textHeight = ceil(textSize.height);
    CGFloat width = textWidth + 28.0;
    CGFloat height = textHeight + 16.0;
    CGFloat x = round(safeInsets.left + (safeWidth - width) * 0.5);
    CGFloat y = round(bounds.size.height - safeInsets.bottom - 168.0 - height);
    CGFloat minY = safeInsets.top + 56.0;
    if (y < minY) {
        y = minY;
    }
    self.toastLabel.frame = CGRectMake(x, y, width, height);
}

#pragma mark - Camera Permission

/// 开始 beginCameraFlow 相关流程。
- (void)beginCameraFlow {
    if (!self.isViewLoaded) {
        [self loadViewIfNeeded];
    }
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status == AVAuthorizationStatusAuthorized) {
        self.cameraAuthorized = YES;
        [self hideMessageIfNeeded];
        [self ensureSessionConfiguredAndStart:YES];
    } else if (status == AVAuthorizationStatusNotDetermined) {
        if (_permissionRequestInFlight) {
            return;
        }
        _permissionRequestInFlight = YES;
        __weak typeof(self) weakSelf = self;
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                strongSelf->_permissionRequestInFlight = NO;
                if (granted) {
                    strongSelf.cameraAuthorized = YES;
                    [strongSelf hideMessageIfNeeded];
                    [strongSelf ensureSessionConfiguredAndStart:YES];
                } else {
                    strongSelf.cameraAuthorized = NO;
                    [strongSelf showPermissionDeniedMessage];
                    [strongSelf refreshTorchAvailability];
                }
            });
        }];
    } else {
        self.cameraAuthorized = NO;
        [self showPermissionDeniedMessage];
        [self refreshTorchAvailability];
    }
}

/// 执行 ensureSessionConfiguredAndStart: 对应的业务逻辑。
/// @param shouldStart 布尔开关 shouldStart，控制对应行为是否启用。
- (void)ensureSessionConfiguredAndStart:(BOOL)shouldStart {
    self.pendingStart = shouldStart;
    if (self.sessionUnavailable) {
        return;
    }
    if (self.sessionConfigured) {
        if (shouldStart) {
            [self startSessionAndScanning];
        }
        return;
    }
    if (self.configuringSession) {
        return;
    }
    self.configuringSession = YES;

    __weak typeof(self) weakSelf = self;
    dispatch_queue_t videoQueue = self.videoOutputQueue;
    NSString *requestedPreset = self.captureSessionPreset.length > 0 ? self.captureSessionPreset : AVCaptureSessionPresetHigh;
    NSInteger preferredFPS = self.preferredFramesPerSecond;
    dispatch_async(self.sessionQueue, ^{
        AVCaptureSession *session = [[AVCaptureSession alloc] init];
        session.sessionPreset = AVCaptureSessionPresetHigh;
        if ([session canSetSessionPreset:requestedPreset]) {
            session.sessionPreset = requestedPreset;
        }
        AVCaptureDevice *device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
        NSError *error = nil;
        AVCaptureDeviceInput *input = nil;
        AVCaptureVideoDataOutput *output = nil;
        BOOL success = NO;
        if (device) {
            input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&error];
        }
        if (input) {
            output = [[AVCaptureVideoDataOutput alloc] init];
            output.alwaysDiscardsLateVideoFrames = YES;
            output.videoSettings = @{
                (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey:
                    @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
            };
            [output setSampleBufferDelegate:weakSelf queue:videoQueue];
            [session beginConfiguration];
            if ([session canAddInput:input]) {
                [session addInput:input];
                QCScannerApplyPreferredFrameRate(device, preferredFPS);
                if ([session canAddOutput:output]) {
                    [session addOutput:output];
                    success = YES;
                }
            }
            [session commitConfiguration];
        }
        if (!success) {
            session = nil;
            input = nil;
            output = nil;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            strongSelf.configuringSession = NO;
            if (!success) {
                strongSelf.sessionUnavailable = YES;
                [strongSelf showMessageWithTitle:@"相机不可用"
                                         message:@"无法初始化相机，请检查设备状态，或使用下方相册按钮选择二维码图片。"
                              showsSettingsButton:NO];
                [strongSelf refreshTorchAvailability];
                return;
            }
            strongSelf.captureSession = session;
            strongSelf.videoInput = input;
            strongSelf.videoOutput = output;
            strongSelf.sessionConfigured = YES;
            strongSelf.previewLayer.session = session;
            [strongSelf refreshTorchAvailability];
            if (strongSelf.pendingStart && strongSelf.viewVisible) {
                [strongSelf startSessionAndScanning];
            }
        });
    });
}

/// 启动 startSessionAndScanning 相关流程。
- (void)startSessionAndScanning {
    if (!self.cameraAuthorized || !self.sessionConfigured || !self.viewVisible) {
        return;
    }
    self.consecutiveMissCount = 0;
    self.deepFrameBudgetBoost = 1.0;
    [self clearLiveTransientEnhancements];
    self.scanning = YES;
    dispatch_async(self.sessionQueue, ^{
        AVCaptureSession *session = self.captureSession;
        if (session && !session.isRunning) {
            [session startRunning];
        }
    });
}

#pragma mark - Scanning Control

/// 启动 startScanning 相关流程。
- (void)startScanning {
    if (!self.isViewLoaded) {
        [self loadViewIfNeeded];
    }
    [self beginCameraFlow];
}

/// 将自动变焦倍率应用到相机设备；串行 sessionQueue 上配置，异常/不支持时静默忽略。
/// @param factor 目标倍率（1.0 表示原始视野）。
- (void)applyAutoZoomRetryFactor:(CGFloat)factor {
    AVCaptureDevice *device = self.videoInput.device;
    if (!device) {
        return;
    }
    dispatch_async(self.sessionQueue, ^{
        NSError *error = nil;
        if ([device lockForConfiguration:&error]) {
            if (device.isRampingVideoZoom) {
                [device cancelVideoZoomRamp];
            }
            CGFloat lo = MAX((CGFloat)1.0, device.minAvailableVideoZoomFactor);
            CGFloat hi = device.maxAvailableVideoZoomFactor;
            CGFloat target = MAX(lo, MIN(hi, factor));
            device.videoZoomFactor = target;
            [device unlockForConfiguration];
        }
    });
}

/// 复位自动变焦状态并恢复原始视野；仅在视频输出队列调用。
- (void)resetAutoZoomRetryOnVideoQueue {
    CGFloat prev = self.autoZoomRetryFactor;
    self.autoZoomRetryFactor = 1.0;
    self.autoZoomRetryStart = 0.0;
    self.autoZoomNoCandidateFrames = 0;
    if (prev > 1.001) {
        [self applyAutoZoomRetryFactor:1.0];
    }
}

/// 清空多帧补丁缓存与自动变焦状态（停止/重新开始扫描时调用）。
- (void)clearLiveTransientEnhancements {
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.videoOutputQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf.bestROIPatches removeAllObjects];
        [strongSelf resetAutoZoomRetryOnVideoQueue];
        strongSelf.autoZoomCooldownUntil = 0.0;
        strongSelf.autoZoomNoCandidateFrames = 0;
    });
}

/// 根据本帧结果推进自动变焦重试：连续失败且存在候选时按 1.5x -> 2.0x 逐级尝试，每级约 2 秒，
/// 识别成功、严重发热、无候选持续 10 帧或 Fixed 模式时复位；只在视频输出队列调用。
/// @param decoded 本帧是否识别成功。
/// @param hasCandidates 本帧是否存在疑似二维码候选。
/// @param thermalState 当前设备热状态。
- (void)updateAutoZoomRetryWithDecoded:(BOOL)decoded
                         hasCandidates:(BOOL)hasCandidates
                          thermalState:(NSProcessInfoThermalState)thermalState {
    if (decoded) {
        [self resetAutoZoomRetryOnVideoQueue];
        return;
    }
    BOOL manual = (self.qrOptions.multi && self.multiCodeStrategy == QCScannerMultiCodeStrategyManual);
    if (!self.autoZoomRetryEnabled || self.liveScanMode == QCScannerLiveScanModeFixed || manual ||
        thermalState >= NSProcessInfoThermalStateSerious) {
        if (self.autoZoomRetryFactor > 1.001) {
            [self resetAutoZoomRetryOnVideoQueue];
        }
        return;
    }
    AVCaptureDevice *device = self.videoInput.device;
    if (!device || device.maxAvailableVideoZoomFactor <= 1.05) {
        return;
    }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (!hasCandidates) {
        self.autoZoomNoCandidateFrames++;
        if (self.autoZoomRetryFactor > 1.001 && self.autoZoomNoCandidateFrames >= 10) {
            [self resetAutoZoomRetryOnVideoQueue];
        }
        return;
    }
    self.autoZoomNoCandidateFrames = 0;
    if (self.consecutiveMissCount < 6) {
        return;
    }
    if (self.autoZoomRetryFactor <= 1.001) {
        if (now < self.autoZoomCooldownUntil) {
            return;
        }
        self.autoZoomRetryFactor = 1.5;
        self.autoZoomRetryStart = now;
        [self applyAutoZoomRetryFactor:1.5];
        return;
    }
    if (now - self.autoZoomRetryStart < 2.0) {
        return;
    }
    CGFloat maxZoom = device.maxAvailableVideoZoomFactor;
    if (self.autoZoomRetryFactor < 1.9 && maxZoom >= 1.95) {
        self.autoZoomRetryFactor = 2.0;
        self.autoZoomRetryStart = now;
        [self applyAutoZoomRetryFactor:2.0];
    } else {
        [self resetAutoZoomRetryOnVideoQueue];
        self.autoZoomCooldownUntil = now + 2.0;
    }
}

/// 停止 stopScanning 相关流程。
- (void)stopScanning {
    self.scanning = NO;
    [self clearLiveTransientEnhancements];
    if (self.waitingForManualSelection) {
        [self clearMultiCodeCandidates];
    }
    dispatch_async(self.sessionQueue, ^{
        AVCaptureSession *session = self.captureSession;
        if (session.isRunning) {
            [session stopRunning];
        }
    });
}

/// 恢复之前暂停或中断的流程。
- (void)resumeScanning {
    [self startScanning];
}

/// 关闭当前扫描页面并执行收尾处理。
- (void)closeScanner {
    [self.scanOverlayView stopScanLineAnimation];
    [self stopScanning];
    [self setTorchOn:NO completion:nil];
    if ([self.delegate respondsToSelector:@selector(scannerViewControllerDidCancel:)]) {
        [self.delegate scannerViewControllerDidCancel:self];
    }
    if (self.completion) {
        self.completion(nil);
    }
    UIViewController *presentingViewController = self.presentingViewController;
    if (presentingViewController) {
        [presentingViewController dismissViewControllerAnimated:YES completion:nil];
    } else if (self.navigationController.viewControllers.count > 1) {
        [self.navigationController popViewControllerAnimated:YES];
    }
}

/// 读取当前设备热状态是否达到需要降档的程度。
/// @return 当前热状态。
- (NSProcessInfoThermalState)currentThermalState {
    return NSProcessInfo.processInfo.thermalState;
}

/// 应用热管理到 Auto/Fast 实时选项：严重发热时限制预算并避免继续尝试 Deep，危急时固定 Fast。
/// @param options 原始实时选项。
/// @param thermalState 当前热状态。
/// @return 调整后的实时选项。
- (QCQROptions)applyThermalPolicyToLiveOptions:(QCQROptions)options thermalState:(NSProcessInfoThermalState)thermalState {
    if (!self.thermalThrottlingEnabled || self.liveScanMode == QCScannerLiveScanModeFixed) {
        return options;
    }
    if (thermalState >= NSProcessInfoThermalStateCritical) {
        options.effort = QCDetectorEffortFast;
        if (options.timeBudgetMs <= 0.0 || options.timeBudgetMs > 60.0) {
            options.timeBudgetMs = 60.0;
        }
    } else if (thermalState >= NSProcessInfoThermalStateSerious) {
        if (options.effort == QCDetectorEffortDeep) {
            options.effort = QCDetectorEffortBalanced;
        }
        if (options.timeBudgetMs <= 0.0 || options.timeBudgetMs > 100.0) {
            options.timeBudgetMs = 100.0;
        }
    }
    return options;
}

/// 记录当前帧处理耗时，并根据预算与热状态决定是否跳过后面的相机帧。
/// @param frameStart 当前帧开始处理的绝对时间。
/// @param budgetSeconds 当前帧预算（秒）。
- (void)recordFrameDurationFromStart:(CFAbsoluteTime)frameStart budgetSeconds:(NSTimeInterval)budgetSeconds {
    CFTimeInterval duration = CFAbsoluteTimeGetCurrent() - frameStart;
    self.lastFrameProcessingDuration = duration;
    os_signpost_event_emit(QCScannerSignpostLog(), os_signpost_id_generate(QCScannerSignpostLog()),
                           "FrameProcessed", "duration_ms=%.2f budget_ms=%.1f",
                           duration * 1000.0, budgetSeconds * 1000.0);
    NSUInteger skip = 0;
    if (self.adaptiveFrameSkippingEnabled) {
        double budget = budgetSeconds > 0.0 ? budgetSeconds : 0.15;
        if (duration > budget * 1.2) {
            skip = 2;
        } else if (duration > budget * 0.75) {
            skip = 1;
        }
        if (self.thermalThrottlingEnabled &&
            [self currentThermalState] >= NSProcessInfoThermalStateSerious &&
            duration > 0.025) {
            skip = MAX(skip, (NSUInteger)1);
        }
    }
    self.framesToSkip = skip;
}

/// 根据实时策略生成当前相机帧的识别选项；Auto 模式按连续未识别帧数逐步升级并在每帧附带时间预算。
/// @return 当前帧应使用的 QR 检测选项。
- (QCQROptions)liveOptionsForCurrentFrame {
    QCQROptions options = self.qrOptions;
    QCScannerLiveScanMode mode = self.liveScanMode;
    if (mode == QCScannerLiveScanModeFixed) {
        return options;
    }
    NSTimeInterval budget = self.liveFrameTimeBudget;
    if (budget <= 0.0) {
        budget = 0.15;
    }
    if (mode == QCScannerLiveScanModeFast) {
        options.effort = QCDetectorEffortFast;
    } else {
        NSUInteger misses = self.consecutiveMissCount;
        if (misses < 2) {
            options.effort = QCDetectorEffortFast;
        } else if (misses < 6) {
            options.effort = QCDetectorEffortBalanced;
        } else if (misses % 3 == 0) {
            options.effort = QCDetectorEffortDeep;
        } else {
            options.effort = QCDetectorEffortBalanced;
        }
    }
    options.timeBudgetMs = budget * 1000.0;
    return options;
}

/// 尝试用上一帧缓存的候选 ROI 解码当前帧：裁剪候选区域并提升到至少 Balanced 档，受帧预算限制。
/// @param gray 当前帧灰度图像。
/// @param baseOptions 当前帧基础选项（含总时间预算）。
/// @param frameStart 当前帧开始处理的绝对时间（CFAbsoluteTime）。
/// @param totalBudgetMs 当前帧总时间预算（毫秒）。
/// @return 解码成功且坐标已映射回原图的结果；否则返回 nil。
- (QCQRResult *)decodeCachedROIsForGray:(QCGrayImage *)gray
                           baseOptions:(QCQROptions)baseOptions
                            frameStart:(CFAbsoluteTime)frameStart
                        totalBudgetMs:(double)totalBudgetMs {
    if (gray.width <= 0 || gray.height <= 0 || self.cachedROITracks.count == 0) {
        return nil;
    }
    double elapsedMs = (CFAbsoluteTimeGetCurrent() - frameStart) * 1000.0;
    double remainingMs = totalBudgetMs - elapsedMs;
    if (remainingMs <= 4.0) {
        return nil;
    }
    // ROI 尝试最多使用帧预算的 35%（且不超过 80ms），为当前帧全图识别保留足够时间。
    double roiBudgetMs = fmin(remainingMs * 0.35, 80.0);
    if (roiBudgetMs < 4.0) {
        return nil;
    }
    CFAbsoluteTime roiDeadline = CFAbsoluteTimeGetCurrent() + roiBudgetMs / 1000.0;
    QCQROptions roiOptions = baseOptions;
    roiOptions.multi = NO;
    roiOptions.maxResults = 1;
    roiOptions.returnUnreadableDetections = NO;
    if (roiOptions.effort == QCDetectorEffortFast) {
        roiOptions.effort = QCDetectorEffortBalanced;
    }
    // 按置信度从高到低尝试；高置信/连续命中候选优先占用有限的 ROI 时间预算。
    NSArray<QCScannerROITrack *> *tracks = [self.cachedROITracks sortedArrayUsingComparator:^NSComparisonResult(QCScannerROITrack *a, QCScannerROITrack *b) {
        if (a.confidence > b.confidence) { return NSOrderedAscending; }
        if (a.confidence < b.confidence) { return NSOrderedDescending; }
        if (a.hitCount > b.hitCount) { return NSOrderedAscending; }
        if (a.hitCount < b.hitCount) { return NSOrderedDescending; }
        return NSOrderedSame;
    }];
    int patchAttempts = 0;
    for (QCScannerROITrack *track in tracks) {
        double leftMs = (roiDeadline - CFAbsoluteTimeGetCurrent()) * 1000.0;
        if (leftMs <= 2.0) {
            break;
        }
        // 根据运动速度追加安全边距，覆盖帧间位移与倾斜变化；限制在 3%~12% 避免引入过多背景。
        double speed = hypot(track.velocity.x, track.velocity.y);
        CGFloat margin = (CGFloat)fmin(0.12, fmax(0.03, speed * 1.5));
        if (track.missCount > 0) {
            margin = (CGFloat)fmin(0.16, margin + 0.03 * (double)track.missCount);
        }
        CGRect norm = QCScannerExpandNormalizedRect(track.rect, margin);
        if (CGRectIsEmpty(norm)) {
            continue;
        }
        int x0 = (int)floor(norm.origin.x * (double)gray.width);
        int y0 = (int)floor(norm.origin.y * (double)gray.height);
        int x1 = (int)ceil((norm.origin.x + norm.size.width) * (double)gray.width);
        int y1 = (int)ceil((norm.origin.y + norm.size.height) * (double)gray.height);
        if (x0 < 0) { x0 = 0; }
        if (y0 < 0) { y0 = 0; }
        if (x1 > gray.width) { x1 = gray.width; }
        if (y1 > gray.height) { y1 = gray.height; }
        if (x1 - x0 < 12 || y1 - y0 < 12) {
            continue;
        }
        QCGrayImage *crop = [gray cropX0:x0 y0:y0 x1:x1 y1:y1];
        if (crop == nil || crop.width <= 0 || crop.height <= 0) {
            continue;
        }
        roiOptions.timeBudgetMs = leftMs;
        NSError *error = nil;
        QCQRResult *result = QCQRDecodeGray(crop, &roiOptions, &error);
        if (result != nil && result.decoded) {
            return QCScannerResultByOffset(result, x0, y0);
        }
        // 当前帧 ROI 可能因运动模糊/抖动退化：复用最近几帧清晰度最高的同区域补丁再试一次。
        if (patchAttempts < 2) {
            patchAttempts++;
            QCQRResult *cachedResult = [self decodeBestCachedPatchForNormRect:norm
                                                                   targetGray:gray
                                                                   roiOptions:roiOptions
                                                                     deadline:roiDeadline];
            if (cachedResult != nil && cachedResult.decoded) {
                return cachedResult;
            }
        }
    }
    return nil;
}

/// 使用当前帧未解码候选更新跨帧 ROI 缓存；连续 3 帧无新候选时清空缓存，避免陈旧区域影响实时性。
/// @param results 当前帧检测结果数组。
/// @param gray 当前帧灰度图像。
- (void)updateROICacheWithResults:(NSArray<QCQRResult *> *)results gray:(QCGrayImage *)gray {
    NSArray<NSValue *> *candidates = QCScannerNormalizedROIsFromResults(results, gray);
    NSMutableArray<QCScannerROITrack *> *unmatched = [self.cachedROITracks mutableCopy];
    NSMutableArray<QCScannerROITrack *> *updated = [NSMutableArray array];

    // 1. 将当前帧候选与已有跟踪按 IoU 关联：命中则 EMA 平滑位置/尺寸并更新速度与置信度。
    for (NSValue *value in candidates) {
        CGRect cand = value.CGRectValue;
        QCScannerROITrack *best = nil;
        double bestIoU = 0.0;
        for (QCScannerROITrack *track in unmatched) {
            double iou = QCScannerRectIoU(cand, track.rect);
            if (iou > bestIoU) {
                bestIoU = iou;
                best = track;
            }
        }
        if (best != nil && bestIoU >= 0.12) {
            CGRect old = best.rect;
            CGFloat oldCx = CGRectGetMidX(old), oldCy = CGRectGetMidY(old);
            CGFloat newCx = CGRectGetMidX(cand), newCy = CGRectGetMidY(cand);
            // 位置与尺寸 EMA 平滑，抑制单帧抖动；速度按中心位移做 EMA 平滑并限幅。
            CGFloat alpha = 0.45;
            CGFloat cx = oldCx + (newCx - oldCx) * alpha;
            CGFloat cy = oldCy + (newCy - oldCy) * alpha;
            CGFloat w = old.size.width + (cand.size.width - old.size.width) * alpha;
            CGFloat h = old.size.height + (cand.size.height - old.size.height) * alpha;
            best.rect = QCScannerClampNormalizedRect(CGRectMake(cx - w * 0.5, cy - h * 0.5, w, h));
            CGFloat vx = best.velocity.x * 0.55 + (newCx - oldCx) * 0.45;
            CGFloat vy = best.velocity.y * 0.55 + (newCy - oldCy) * 0.45;
            vx = MAX((CGFloat)-0.08, MIN((CGFloat)0.08, vx));
            vy = MAX((CGFloat)-0.08, MIN((CGFloat)0.08, vy));
            best.velocity = CGPointMake(vx, vy);
            best.confidence = MIN(1.0, best.confidence + 0.18 + 0.10 * bestIoU);
            best.hitCount += 1;
            best.missCount = 0;
            [updated addObject:best];
            [unmatched removeObjectIdenticalTo:best];
        } else {
            QCScannerROITrack *track = [[QCScannerROITrack alloc] init];
            track.rect = cand;
            track.velocity = CGPointZero;
            track.confidence = 0.45;
            track.hitCount = 1;
            track.missCount = 0;
            [updated addObject:track];
        }
    }

    // 2. 未命中的条目按速度做一帧运动外推并衰减置信度；连续丢失超过 2 帧后淘汰。
    for (QCScannerROITrack *track in unmatched) {
        track.missCount += 1;
        CGFloat vx = MAX((CGFloat)-0.06, MIN((CGFloat)0.06, track.velocity.x));
        CGFloat vy = MAX((CGFloat)-0.06, MIN((CGFloat)0.06, track.velocity.y));
        CGRect predicted = track.rect;
        predicted.origin.x += vx;
        predicted.origin.y += vy;
        track.rect = QCScannerClampNormalizedRect(predicted);
        track.velocity = CGPointMake(vx, vy);
        track.confidence *= 0.82;
        if (track.missCount <= 2 && track.confidence >= 0.15 && !CGRectIsEmpty(track.rect)) {
            [updated addObject:track];
        }
    }

    // 3. 保留置信度最高的最多 3 个候选区域，避免 ROI 尝试发散。
    [updated sortUsingComparator:^NSComparisonResult(QCScannerROITrack *a, QCScannerROITrack *b) {
        if (a.confidence > b.confidence) { return NSOrderedAscending; }
        if (a.confidence < b.confidence) { return NSOrderedDescending; }
        if (a.hitCount > b.hitCount) { return NSOrderedAscending; }
        if (a.hitCount < b.hitCount) { return NSOrderedDescending; }
        return NSOrderedSame;
    }];
    while (updated.count > 3) {
        [updated removeLastObject];
    }
    self.cachedROITracks = updated;
    if (candidates.count > 0) {
        self.roiMissFrameCount = 0;
    } else if (self.cachedROITracks.count > 0) {
        self.roiMissFrameCount += 1;
        if (self.roiMissFrameCount >= 3) {
            [self.cachedROITracks removeAllObjects];
            self.roiMissFrameCount = 0;
        }
    } else {
        self.roiMissFrameCount = 0;
    }
}

/// 更新多帧最佳 ROI 补丁缓存：对当前帧每个候选区域裁剪并计算清晰度，只保留更清晰的版本。
/// 缓存上限 3 个、单个补丁长边不超过 384 像素、超过 6 帧未命中即淘汰，保证内存与耗时可控。
/// @param gray 当前帧灰度图像。
- (void)updateBestROIPatchCacheForGray:(QCGrayImage *)gray {
    if (!self.liveROIReuseEnabled || !gray || gray.width <= 0 || gray.height <= 0) {
        return;
    }
    if (self.cachedROITracks.count == 0) {
        [self.bestROIPatches removeAllObjects];
        return;
    }
    // 淘汰超过 6 帧未命中的历史补丁。
    NSMutableArray<QCScannerBestROIPatch *> *alive = [NSMutableArray array];
    for (QCScannerBestROIPatch *patch in self.bestROIPatches) {
        if (self.frameSerial - patch.lastFrameSerial <= 6) {
            [alive addObject:patch];
        }
    }
    [self.bestROIPatches setArray:alive];

    for (QCScannerROITrack *track in self.cachedROITracks) {
        double speed = hypot(track.velocity.x, track.velocity.y);
        CGFloat margin = (CGFloat)fmin(0.12, fmax(0.03, speed * 1.5));
        CGRect norm = QCScannerExpandNormalizedRect(track.rect, margin);
        if (CGRectIsEmpty(norm)) {
            continue;
        }
        int x0 = (int)floor(norm.origin.x * (double)gray.width);
        int y0 = (int)floor(norm.origin.y * (double)gray.height);
        int x1 = (int)ceil((norm.origin.x + norm.size.width) * (double)gray.width);
        int y1 = (int)ceil((norm.origin.y + norm.size.height) * (double)gray.height);
        x0 = MAX(0, x0);
        y0 = MAX(0, y0);
        x1 = MIN(gray.width, x1);
        y1 = MIN(gray.height, y1);
        if (x1 - x0 < 12 || y1 - y0 < 12) {
            continue;
        }
        QCGrayImage *crop = [gray cropX0:x0 y0:y0 x1:x1 y1:y1];
        if (!crop || crop.width <= 0 || crop.height <= 0) {
            continue;
        }
        int maxSide = MAX(crop.width, crop.height);
        if (maxSide > 384) {
            double scale = 384.0 / (double)maxSide;
            QCGrayImage *small = QCDownscaleArea(crop, scale);
            if (small && small.width > 0 && small.height > 0) {
                crop = small;
            }
        }
        double sharpness = QCScannerPatchSharpness(crop);
        if (sharpness <= 0.0) {
            continue;
        }
        QCScannerBestROIPatch *best = nil;
        for (QCScannerBestROIPatch *patch in self.bestROIPatches) {
            if (QCScannerRectIoU(norm, patch.normalizedRect) >= 0.25) {
                best = patch;
                break;
            }
        }
        if (best != nil) {
            best.lastFrameSerial = self.frameSerial;
            if (sharpness > best.sharpness * 1.02) {
                // 仅在清晰度明显提升时替换，抑制噪声帧覆盖最佳帧。
                best.normalizedRect = norm;
                best.sharpness = sharpness;
                best.image = crop;
            }
        } else {
            QCScannerBestROIPatch *patch = [[QCScannerBestROIPatch alloc] init];
            patch.normalizedRect = norm;
            patch.sharpness = sharpness;
            patch.lastFrameSerial = self.frameSerial;
            patch.image = crop;
            [self.bestROIPatches addObject:patch];
        }
    }
    // 最多保留清晰度最高的 3 个补丁。
    [self.bestROIPatches sortUsingComparator:^NSComparisonResult(QCScannerBestROIPatch *a, QCScannerBestROIPatch *b) {
        if (a.sharpness > b.sharpness) { return NSOrderedAscending; }
        if (a.sharpness < b.sharpness) { return NSOrderedDescending; }
        return NSOrderedSame;
    }];
    while (self.bestROIPatches.count > 3) {
        [self.bestROIPatches removeLastObject];
    }
}

/// 尝试用最近若干帧缓存的最佳清晰度 ROI 补丁解码；仅在当前帧 ROI 解码失败后占用少量剩余预算。
/// @param norm 当前 ROI（已含运动外扩）的归一化矩形。
/// @param targetGray 当前帧灰度图，用于坐标映射。
/// @param roiOptions 已提升至 Balanced 的 ROI 选项。
/// @param deadline 当前 ROI 阶段截止时间。
/// @return 解码成功且坐标映射回当前帧的结果；否则 nil。
- (nullable QCQRResult *)decodeBestCachedPatchForNormRect:(CGRect)norm
                                               targetGray:(QCGrayImage *)targetGray
                                               roiOptions:(QCQROptions)roiOptions
                                                 deadline:(CFAbsoluteTime)deadline {
    if (self.bestROIPatches.count == 0) {
        return nil;
    }
    QCScannerBestROIPatch *best = nil;
    double bestIoU = 0.0;
    for (QCScannerBestROIPatch *patch in self.bestROIPatches) {
        if (!patch.image || patch.image.width <= 0 || patch.image.height <= 0) {
            continue;
        }
        double iou = QCScannerRectIoU(norm, patch.normalizedRect);
        if (iou > bestIoU) {
            bestIoU = iou;
            best = patch;
        }
    }
    if (best == nil || bestIoU < 0.25) {
        return nil;
    }
    double leftMs = (deadline - CFAbsoluteTimeGetCurrent()) * 1000.0;
    if (leftMs <= 6.0) {
        return nil;
    }
    QCQROptions patchOptions = roiOptions;
    patchOptions.returnUnreadableDetections = NO;
    patchOptions.timeBudgetMs = MIN(leftMs, 30.0);
    NSError *error = nil;
    QCQRResult *result = QCQRDecodeGray(best.image, &patchOptions, &error);
    if (result != nil && result.decoded) {
        // 补丁图像按 best.normalizedRect 裁剪（可能经过等比缩放），必须用该矩形映射回当前帧；
        // 使用当前 ROI 的 norm 会在两者位置不完全重合（IoU 0.25~1.0）时产生坐标偏移。
        return QCScannerResultMappedFromPatch(result, best.image.width, best.image.height, best.normalizedRect, targetGray);
    }
    return nil;
}

/// 检测画面四周是否存在大面积纯白/纯黑留白或黑边，并返回裁掉背景后的内容区域（带少量静区外扩）。
/// 用于视频流中全屏展示方形测试图、屏幕录制黑边或白底展示低对比二维码时，避免大留白干扰局部阈值并显著缩短检测耗时。
/// @param gray 当前帧灰度图。
/// @param outRect 输出内容区域像素坐标；无显著边框时返回 NO。
/// @return YES 表示检测到需要裁剪的明显边框。
static BOOL QCScannerContentCropRect(QCGrayImage *gray, CGRect *outRect) {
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
static NSArray<QCQRResult *> *QCScannerDecodedResults(NSArray<QCQRResult *> *results) {
    NSMutableArray<QCQRResult *> *out = [NSMutableArray array];
    for (QCQRResult *r in results) {
        if (r.decoded) { [out addObject:r]; }
    }
    return out;
}

/// 从检测结果中按 multiCodeStrategy 选出唯一可解码结果；多码模式才可能返回多个候选。
/// 默认优先离画面中心最近的二维码，距离相同取包围盒面积更大的结果；保证同帧结果选择稳定、可复现。
/// @param results 检测结果数组（可能包含未解码候选）。
/// @param width 当前图像宽度（像素）。
/// @param height 当前图像高度（像素）。
/// @return 选中的可解码结果；没有可解码结果时返回 nil。
- (nullable QCQRResult *)preferredDecodedResultFromResults:(nullable NSArray<QCQRResult *> *)results
                                               imageWidth:(int)width
                                                   height:(int)height {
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
        if (self.multiCodeStrategy == QCScannerMultiCodeStrategyLargest) {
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

#pragma mark - AVCaptureVideoDataOutputSampleBufferDelegate

/// 接收相机视频帧并执行二维码识别。
/// @param output 捕获输出对象。
/// @param sampleBuffer 相机输出的视频采样缓冲区。
/// @param connection 捕获连接对象。
- (void)captureOutput:(AVCaptureOutput *)output
didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
       fromConnection:(AVCaptureConnection *)connection {
    (void)output;
    (void)connection;
    if (!self.scanning) {
        return;
    }
    NSUInteger skip = self.framesToSkip;
    if (skip > 0) {
        self.framesToSkip = skip - 1;
        return;
    }
    CFAbsoluteTime frameStart = CFAbsoluteTimeGetCurrent();
    CVPixelBufferRef pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (!pixelBuffer) {
        return;
    }
    QCGrayImage *gray = QCScannerGrayImageFromPixelBuffer(pixelBuffer, self.grayBuffer);
    if (!gray || gray.width <= 0 || gray.height <= 0) {
        return;
    }
    self.grayBuffer = gray;
    self.frameSerial += 1;
    if (self.consecutiveMissCount == 0 && self.cachedROITracks.count > 0) {
        [self.cachedROITracks removeAllObjects];
        self.roiMissFrameCount = 0;
    }
    BOOL autoMode = self.liveScanMode == QCScannerLiveScanModeAuto;
    NSProcessInfoThermalState thermalState = [self currentThermalState];
    QCQROptions options = [self applyThermalPolicyToLiveOptions:[self liveOptionsForCurrentFrame]
                                                   thermalState:thermalState];
    NSTimeInterval budgetSeconds = self.liveFrameTimeBudget > 0.0 ? self.liveFrameTimeBudget : 0.15;
    // Auto 模式的 Deep 帧需要更多时间完成小码/反光/遮挡等恢复链路；固定 150ms 会在同一位置反复超时导致长期无法识别。
    if (autoMode && options.effort == QCDetectorEffortDeep && self.liveDeepFrameTimeBudget > 0.0) {
        // 慢速设备上 Deep 帧用满预算仍失败时按倍数放宽（见 deepFrameBudgetBoost），总上限 1 秒。
        double deepBudget = MIN(1.0, self.liveDeepFrameTimeBudget * self.deepFrameBudgetBoost);
        budgetSeconds = MAX(budgetSeconds, deepBudget);
    }
    BOOL thermalCritical = self.thermalThrottlingEnabled &&
        thermalState >= NSProcessInfoThermalStateCritical &&
        self.liveScanMode != QCScannerLiveScanModeFixed;
    if (self.thermalThrottlingEnabled && self.liveScanMode != QCScannerLiveScanModeFixed) {
        if (thermalState >= NSProcessInfoThermalStateCritical) {
            budgetSeconds = MIN(budgetSeconds, 0.06);
        } else if (thermalState >= NSProcessInfoThermalStateSerious) {
            budgetSeconds = MIN(budgetSeconds, 0.10);
        }
    }
    double totalBudgetMs = budgetSeconds * 1000.0;
    QCQRResult *result = nil;
    // 手动多码选择：同一帧识别出 2 个及以上结果时交给用户点选，不走自动选择。
    BOOL manualMode = options.multi && self.multiCodeStrategy == QCScannerMultiCodeStrategyManual;
    NSArray<QCQRResult *> *manualCandidates = nil;
    // 手动选择需要在整帧上枚举全部二维码，ROI 局部解码只会得到单个结果，因此不参与。
    BOOL triedROI = !manualMode && autoMode && self.liveROIReuseEnabled && !thermalCritical &&
        self.consecutiveMissCount >= 1 && self.cachedROITracks.count > 0;
    if (triedROI) {
        os_log_t spLog = QCScannerSignpostLog();
        os_signpost_id_t spID = os_signpost_id_generate(spLog);
        os_signpost_interval_begin(spLog, spID, "ROIDecode", "tracks=%lu", (unsigned long)self.cachedROITracks.count);
        result = [self decodeCachedROIsForGray:gray
                                  baseOptions:options
                                   frameStart:frameStart
                               totalBudgetMs:totalBudgetMs];
        os_signpost_interval_end(spLog, spID, "ROIDecode", "decoded=%d", result != nil ? 1 : 0);
    }
    // 画面四周存在大面积纯白/纯黑留白（全屏展示的方形测试图、屏幕黑边等）时，对内容区域做一次快速识别：
    // 低对比码在大留白下容易被局部阈值压成全黑/全白，裁剪后只在内容区域上识别，命中后映射回原帧坐标。
    // Deep 帧在全图识别前执行，避免恢复任务在低对比码上先耗尽预算；Fast / Balanced 帧在全图识别失败后执行
    // （见下方），不占用全图识别的单帧预算，保证普通场景的首帧识别速度不受影响。
    if (!result && options.effort == QCDetectorEffortDeep) {
        result = [self decodeCroppedContentForGray:gray
                                          options:options
                                   totalBudgetMs:totalBudgetMs
                                       manualMode:manualMode
                                outManualCandidates:&manualCandidates];
    }
    // 多码自动选择模式下先做一次单码快速识别作为保底：单码路径对小码、褶皱等场景的首次解出明显更快，
    // 且不会在解出一个码后继续全图搜索其它码。结果暂存，仍执行下方多码全图识别以按策略选择；
    // 多码识别在本帧预算内未解出任何结果时再使用保底结果。手动选择模式不适用（需要展示全部候选）。
    QCQRResult *singleFallbackResult = nil;
    if (!result && options.multi && !manualMode) {
        double singleElapsedMs = (CFAbsoluteTimeGetCurrent() - frameStart) * 1000.0;
        double singleBudgetMs = MIN(totalBudgetMs - singleElapsedMs, totalBudgetMs * 0.6);
        if (singleBudgetMs >= 20.0) {
            QCQROptions singleOptions = options;
            singleOptions.multi = NO;
            singleOptions.maxResults = 1;
            singleOptions.returnUnreadableDetections = NO;
            singleOptions.timeBudgetMs = singleBudgetMs;
            NSError *singleError = nil;
            QCQRResult *singleResult = QCQRDecodeGray(gray, &singleOptions, &singleError);
            if (singleResult && singleResult.decoded) {
                singleFallbackResult = singleResult;
            }
        }
    }
    if (!result) {
        os_log_t spLog = QCScannerSignpostLog();
        os_signpost_id_t spID = os_signpost_id_generate(spLog);
        os_signpost_interval_begin(spLog, spID, "FullDecode", "mode=%s budget_ms=%.1f",
                                   autoMode ? "auto" : "fixed", totalBudgetMs);
        if (autoMode) {
            // Auto 档保留不可读候选用于后续帧 ROI 复用；预算扣除已用于 ROI 尝试的耗时。
            options.returnUnreadableDetections = YES;
            double elapsedMs = (CFAbsoluteTimeGetCurrent() - frameStart) * 1000.0;
            double remainingMs = totalBudgetMs - elapsedMs;
            if (remainingMs < 20.0) {
                remainingMs = 20.0;
            }
            options.timeBudgetMs = remainingMs;
            NSError *error = nil;
            NSArray<QCQRResult *> *allResults = QCQRDecodeAllGray(gray, &options, &error);
            if (manualMode) {
                NSArray<QCQRResult *> *decoded = QCScannerDecodedResults(allResults);
                if (decoded.count >= 2) {
                    manualCandidates = decoded;
                } else {
                    result = decoded.firstObject;
                }
            } else {
                result = [self preferredDecodedResultFromResults:allResults imageWidth:gray.width height:gray.height];
            }
            if (!result) {
                [self updateROICacheWithResults:allResults gray:gray];
                [self updateBestROIPatchCacheForGray:gray];
            }
        } else if (options.multi) {
            NSError *error = nil;
            NSArray<QCQRResult *> *allResults = QCQRDecodeAllGray(gray, &options, &error);
            if (manualMode) {
                NSArray<QCQRResult *> *decoded = QCScannerDecodedResults(allResults);
                if (decoded.count >= 2) {
                    manualCandidates = decoded;
                } else {
                    result = decoded.firstObject;
                }
            } else {
                result = [self preferredDecodedResultFromResults:allResults imageWidth:gray.width height:gray.height];
            }
        } else {
            NSError *error = nil;
            result = QCQRDecodeGray(gray, &options, &error);
        }
        os_signpost_interval_end(spLog, spID, "FullDecode", "mode=%s decoded=%d",
                                 autoMode ? "auto" : "fixed", result != nil ? 1 : 0);
    }
    // Deep 档亮度通道失败后，按 R/G/B 单通道从 CVPixelBuffer 直接恢复对比度，
    // 覆盖彩色反光/互补色导致亮度平坦的场景；Auto 档在连续失败升级到 Deep 帧时生效。
    // 亮度深搜可能已耗尽当前帧预算，因此为彩色兜底保留独立短预算（仅在帧确实存在色度对比时执行），
    // 避免彩色码每次 Deep 帧都因剩余预算为 0 被跳过而长期无法识别。
    if ((!result || !result.decoded) && options.effort == QCDetectorEffortDeep &&
        QCScannerPixelBufferHasChromaContrast(pixelBuffer)) {
        double colorBudgetMs = MIN(180.0, MAX(90.0, totalBudgetMs * 0.6));
        CFAbsoluteTime colorStart = CFAbsoluteTimeGetCurrent();
        QCChannelMode modes[3] = { QCChannelRed, QCChannelGreen, QCChannelBlue };
        QCQROptions colorOptions = options;
        NSError *colorError = nil;
        for (int i = 0; i < 3; i++) {
            double elapsedMs = (CFAbsoluteTimeGetCurrent() - colorStart) * 1000.0;
            double remainingMs = colorBudgetMs - elapsedMs;
            if (remainingMs <= 0.0) { break; }
            QCGrayImage *channel = QCScannerColorChannelFromPixelBuffer(pixelBuffer, modes[i], self.colorChannelBuffer);
            if (!channel || channel.width <= 0 || channel.height <= 0) { continue; }
            self.colorChannelBuffer = channel;
            colorOptions.timeBudgetMs = MAX(25.0, remainingMs);
            colorOptions.returnUnreadableDetections = NO;
            QCQRResult *colorResult = QCQRDecodeGray(channel, &colorOptions, &colorError);
            if (colorResult != nil && colorResult.decoded) {
                result = colorResult;
                break;
            }
        }
    }
    // 多码全图识别（含彩色兜底）未解出任何结果时，使用单码快速识别得到的保底结果。
    if (!(result && result.decoded) && singleFallbackResult) {
        result = singleFallbackResult;
    }
    // Fast / Balanced 帧：全图识别与彩色兜底都未命中时，再对留白裁剪后的内容区域做一次快速识别。
    // 仅在识别失败的帧上产生额外耗时，且使用独立的小预算，不挤占上面全图识别的预算。
    if (!result && options.effort != QCDetectorEffortDeep) {
        result = [self decodeCroppedContentForGray:gray
                                          options:options
                                   totalBudgetMs:totalBudgetMs
                                       manualMode:manualMode
                                outManualCandidates:&manualCandidates];
    }
    if (manualMode) {
        if (manualCandidates.count >= 2) {
            // 有多个可解码结果：交给主线程展示候选并等待用户点选，不计入连续失败。
            self.manualMissCount = 0;
            self.consecutiveMissCount = 0;
            [self recordFrameDurationFromStart:frameStart budgetSeconds:budgetSeconds];
            NSArray<QCQRResult *> *candidates = manualCandidates;
            CGSize bufferSize = CGSizeMake((CGFloat)gray.width, (CGFloat)gray.height);
            __weak typeof(self) weakSelfManual = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelfManual) strongSelf = weakSelfManual;
                if (strongSelf) {
                    [strongSelf showMultiCodeCandidates:candidates bufferSize:bufferSize];
                }
            });
            return;
        }
        if (self.waitingForManualSelection) {
            // 等待点选期间画面上暂时只剩单个码：不自动回调，连续 3 帧无多码后清空候选恢复扫描。
            NSUInteger misses = self.manualMissCount + 1;
            self.manualMissCount = misses;
            if (misses >= 3) {
                __weak typeof(self) weakSelfClear = self;
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelfClear) strongSelf = weakSelfClear;
                    if (strongSelf) {
                        [strongSelf clearMultiCodeCandidates];
                    }
                });
            }
            return;
        }
    }
    if (!result || !result.decoded) {
        self.consecutiveMissCount = self.consecutiveMissCount + 1;
        // 画面中存在疑似二维码候选（不可读检测、ROI 跟踪或历史最佳补丁）却始终解不出时才放宽预算；
        // 对着无码画面时不放大，避免 Deep 帧长时间占用处理线程。
        BOOL hasCandidates = (result != nil || self.cachedROITracks.count > 0 || self.bestROIPatches.count > 0);
        [self updateDeepFrameBudgetBoostForOptions:options
                                       frameStart:frameStart
                                    budgetSeconds:budgetSeconds
                                          decoded:NO
                                     hasCandidates:hasCandidates];
        [self updateAutoZoomRetryWithDecoded:NO hasCandidates:hasCandidates thermalState:thermalState];
        [self recordFrameDurationFromStart:frameStart budgetSeconds:budgetSeconds];
        return;
    }
    if (!self.scanning) {
        return;
    }
    [self updateDeepFrameBudgetBoostForOptions:options frameStart:frameStart budgetSeconds:budgetSeconds decoded:YES hasCandidates:NO];
    [self updateAutoZoomRetryWithDecoded:YES hasCandidates:NO thermalState:thermalState];
    [self recordFrameDurationFromStart:frameStart budgetSeconds:budgetSeconds];
    self.consecutiveMissCount = 0;
    [self.cachedROITracks removeAllObjects];
    self.roiMissFrameCount = 0;
    [self.bestROIPatches removeAllObjects];
    self.scanning = NO;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf deliverResult:result];
    });
}

/// 按本帧结果调整 Deep 帧预算放大倍数：Auto 模式的 Deep 帧用满预算（>= 90%）、画面中存在疑似二维码候选
/// 且未识别时放大 1.5 倍，使 liveDeepFrameTimeBudget * 倍数不超过 1 秒；识别成功、Deep 帧上无候选或非 Auto 模式时复位为 1.0。
/// Auto 模式中 Deep 帧之间穿插的 Fast / Balanced 帧不重置倍数，否则倍数永远无法累积生效。
/// @param options 本帧识别选项。
/// @param frameStart 本帧开始处理的绝对时间。
/// @param budgetSeconds 本帧实际时间预算（秒）。
/// @param decoded 本帧是否识别成功。
/// @param hasCandidates 本帧是否检测到疑似二维码候选（不可读检测或 ROI 跟踪）。
- (void)updateDeepFrameBudgetBoostForOptions:(QCQROptions)options
                                 frameStart:(CFAbsoluteTime)frameStart
                              budgetSeconds:(NSTimeInterval)budgetSeconds
                                    decoded:(BOOL)decoded
                               hasCandidates:(BOOL)hasCandidates {
    if (decoded || self.liveScanMode != QCScannerLiveScanModeAuto || self.liveDeepFrameTimeBudget <= 0.0) {
        self.deepFrameBudgetBoost = 1.0;
        return;
    }
    // 非 Deep 帧只保留已累积的倍数，不参与放大或复位。
    if (options.effort != QCDetectorEffortDeep) {
        return;
    }
    if (!hasCandidates) {
        self.deepFrameBudgetBoost = 1.0;
        return;
    }
    double usedMs = (CFAbsoluteTimeGetCurrent() - frameStart) * 1000.0;
    if (budgetSeconds > 0.0 && usedMs >= budgetSeconds * 1000.0 * 0.9) {
        double maxBoost = 1.0 / self.liveDeepFrameTimeBudget;
        self.deepFrameBudgetBoost = MIN(maxBoost, self.deepFrameBudgetBoost * 1.5);
    }
}

/// 裁掉画面四周大面积纯白/纯黑留白后，仅在内容区域上用 Fast 档识别一次，并把结果坐标映射回原帧。
/// 裁剪后优先走 Fast 首轮定位+Otsu 回退链路，避免 Deep 恢复任务在低对比码上先耗尽兜底预算。
/// @param gray 当前帧灰度图。
/// @param options 当前帧检测选项（多码配置沿用）。
/// @param totalBudgetMs 当前帧总预算（毫秒），裁剪尝试最多使用其中的一部分。
/// @param manualMode 是否为多码手动选择模式。
/// @param outManualCandidates 手动选择模式下的候选输出；识别出 2 个及以上结果时写入，调用方据此交给用户点选。
/// @return 识别到的单个结果；无留白、未识别或交给手动选择时返回 nil。
- (nullable QCQRResult *)decodeCroppedContentForGray:(QCGrayImage *)gray
                                             options:(QCQROptions)options
                                       totalBudgetMs:(double)totalBudgetMs
                                           manualMode:(BOOL)manualMode
                                    outManualCandidates:(NSArray<QCQRResult *> *_Nullable *_Nullable)outManualCandidates {
    if (outManualCandidates) { *outManualCandidates = nil; }
    CGRect cropRect = CGRectZero;
    if (!QCScannerContentCropRect(gray, &cropRect)) {
        return nil;
    }
    int cx = (int)cropRect.origin.x;
    int cy = (int)cropRect.origin.y;
    QCGrayImage *cropped = [gray cropX0:cx y0:cy x1:cx + (int)cropRect.size.width y1:cy + (int)cropRect.size.height];
    if (!cropped || cropped.width <= 0 || cropped.height <= 0) {
        return nil;
    }
    QCQROptions cropOptions = options;
    cropOptions.effort = QCDetectorEffortFast;
    cropOptions.timeBudgetMs = MIN(90.0, totalBudgetMs * 0.4);
    cropOptions.returnUnreadableDetections = NO;
    NSError *cropError = nil;
    if (options.multi) {
        NSArray<QCQRResult *> *cropResults = QCQRDecodeAllGray(cropped, &cropOptions, &cropError);
        NSMutableArray<QCQRResult *> *mapped = [NSMutableArray array];
        for (QCQRResult *r in cropResults) {
            if (r.decoded) { [mapped addObject:QCScannerResultByOffset(r, cx, cy)]; }
        }
        if (manualMode) {
            if (mapped.count >= 2) {
                if (outManualCandidates) { *outManualCandidates = mapped; }
                return nil;
            }
            return mapped.firstObject;
        }
        QCQRResult *best = [self preferredDecodedResultFromResults:cropResults
                                                        imageWidth:cropped.width
                                                            height:cropped.height];
        return best ? QCScannerResultByOffset(best, cx, cy) : nil;
    }
    QCQRResult *raw = QCQRDecodeGray(cropped, &cropOptions, &cropError);
    return (raw && raw.decoded) ? QCScannerResultByOffset(raw, cx, cy) : nil;
}

#pragma mark - Result

/// 在主线程派发识别结果并触发对应回调。
/// @param result 识别结果。
- (void)deliverResult:(QCQRResult *)result {
    if (!self.continuousScan) {
        [self stopScanning];
    }
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [feedback prepare];
    [feedback impactOccurred];

    if ([self.delegate respondsToSelector:@selector(scannerViewController:didRecognizeResult:)]) {
        [self.delegate scannerViewController:self didRecognizeResult:result];
    }
    if (self.completion) {
        self.completion(result);
    }
    if (self.continuousScan) {
        [self scheduleResumeAfterResult];
    }
}

/// 执行 scheduleResumeAfterResult 对应的业务逻辑。
- (void)scheduleResumeAfterResult {
    NSTimeInterval delay = self.continuousScanInterval;
    if (delay <= 0.0) {
        delay = 1.5;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (!strongSelf.viewVisible || !strongSelf.cameraAuthorized) {
            return;
        }
        if (strongSelf.presentedViewController) {
            return;
        }
        [strongSelf startSessionAndScanning];
    });
}

#pragma mark - Manual Multi-Code Selection

/// 主线程：用最新一帧的多码候选刷新候选框；候选文本集合变化时回调 multiCodeCandidatesHandler。
/// @param candidates 当前帧全部可解码结果（至少 2 个）。
/// @param bufferSize 相机图像像素尺寸，用于把结果坐标映射到预览。
- (void)showMultiCodeCandidates:(NSArray<QCQRResult *> *)candidates bufferSize:(CGSize)bufferSize {
    if (self.presentedViewController) {
        return;
    }
    self.waitingForManualSelection = YES;
    self.multiCodeCandidateBufferSize = bufferSize;
    [self.multiCodeCandidates removeAllObjects];
    [self.multiCodeCandidates addObjectsFromArray:candidates];

    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    for (QCQRResult *r in candidates) {
        if (![texts containsObject:r.text]) { [texts addObject:r.text]; }
    }
    [texts sortUsingSelector:@selector(compare:)];
    BOOL changed = ![texts isEqualToArray:self.multiCodeCandidateTexts];
    self.multiCodeCandidateTexts = texts;

    if (self.showsMultiCodeCandidateBoxes) {
        if (changed) {
            for (UIView *box in self.multiCodeBoxes.allValues) {
                [box removeFromSuperview];
            }
            [self.multiCodeBoxes removeAllObjects];
        }
        [self rebuildMultiCodeCandidateBoxes];
        self.hintLabel.text = @"检测到多个二维码，请点击选择";
    }
    if (changed && self.multiCodeCandidatesHandler) {
        self.multiCodeCandidatesHandler(self, [candidates copy]);
    }
}

/// 主线程：按候选文本复用或新建候选框视图，并更新其外框与文案。
- (void)rebuildMultiCodeCandidateBoxes {
    NSInteger index = 0;
    for (QCQRResult *r in self.multiCodeCandidates) {
        index++;
        UIView *box = self.multiCodeBoxes[r.text];
        if (!box) {
            box = [[UIView alloc] init];
            box.backgroundColor = [self.accentColor colorWithAlphaComponent:0.16];
            box.layer.borderColor = self.accentColor.CGColor;
            box.layer.borderWidth = 2.0;
            box.layer.cornerRadius = 8.0;
            box.accessibilityLabel = [NSString stringWithFormat:@"二维码候选 %ld", (long)index];
            box.isAccessibilityElement = YES;
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                                     action:@selector(handleMultiCodeBoxTap:)];
            [box addGestureRecognizer:tap];

            UILabel *badge = [[UILabel alloc] init];
            badge.font = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
            badge.textColor = [UIColor blackColor];
            badge.backgroundColor = self.accentColor;
            badge.layer.cornerRadius = 9.0;
            badge.clipsToBounds = YES;
            badge.textAlignment = NSTextAlignmentCenter;
            badge.tag = 9001;
            [box addSubview:badge];

            UILabel *caption = [[UILabel alloc] init];
            caption.font = [UIFont systemFontOfSize:12];
            caption.textColor = [UIColor whiteColor];
            caption.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.6];
            caption.layer.cornerRadius = 4.0;
            caption.clipsToBounds = YES;
            caption.lineBreakMode = NSLineBreakByTruncatingTail;
            caption.tag = 9002;
            [box addSubview:caption];

            UILabel *title = [[UILabel alloc] init];
            title.font = [UIFont systemFontOfSize:11];
            title.textColor = self.accentColor;
            title.text = @"点击选择";
            title.tag = 9003;
            [box addSubview:title];

            self.multiCodeBoxes[r.text] = box;
            [self.previewContainer addSubview:box];
        }
        box.tag = index;
        ((UILabel *)[box viewWithTag:9001]).text = [NSString stringWithFormat:@"%ld", (long)index];
        ((UILabel *)[box viewWithTag:9002]).text = r.text;
    }
    [self layoutMultiCodeCandidateBoxes];
}

/// 主线程：把每个候选的四角坐标按等比填充映射到预览容器，并同步候选框与内部标签的 Frame。
- (void)layoutMultiCodeCandidateBoxes {
    if (self.multiCodeCandidates.count == 0) {
        return;
    }
    for (QCQRResult *r in self.multiCodeCandidates) {
        UIView *box = self.multiCodeBoxes[r.text];
        if (!box) { continue; }
        CGRect rect = [self previewRectForQuad:r.quad bufferSize:self.multiCodeCandidateBufferSize];
        if (CGRectIsEmpty(rect)) { continue; }
        box.frame = CGRectInset(rect, -8.0, -8.0);

        UILabel *badge = (UILabel *)[box viewWithTag:9001];
        CGSize badgeSize = CGSizeMake(18.0, 18.0);
        badge.frame = CGRectMake(-6.0, -6.0, badgeSize.width, badgeSize.height);
        UILabel *title = (UILabel *)[box viewWithTag:9003];
        [title sizeToFit];
        title.frame = CGRectMake(CGRectGetMaxX(box.bounds) - CGRectGetWidth(title.frame) + 4.0,
                                 CGRectGetMinY(box.bounds) - 16.0,
                                 CGRectGetWidth(title.frame), CGRectGetHeight(title.frame));

        UILabel *caption = (UILabel *)[box viewWithTag:9002];
        CGFloat captionWidth = MIN(CGRectGetWidth(box.bounds) + 16.0, CGRectGetWidth(self.previewContainer.bounds) - 32.0);
        CGFloat captionX = CGRectGetMidX(box.bounds) - captionWidth * 0.5;
        captionX = MAX(16.0, MIN(captionX, CGRectGetWidth(self.previewContainer.bounds) - captionWidth - 16.0));
        CGFloat captionY = CGRectGetMaxY(box.bounds) + 6.0;
        if (captionY + 20.0 > CGRectGetHeight(self.previewContainer.bounds)) {
            captionY = CGRectGetMinY(box.bounds) - 26.0;
        }
        caption.frame = CGRectMake(captionX - CGRectGetMinX(box.frame), captionY - CGRectGetMinY(box.frame),
                                   captionWidth, 20.0);
        caption.textAlignment = NSTextAlignmentCenter;
    }
}

/// 把相机图像像素坐标下的四角四边形换算为预览容器坐标中的外接矩形。
/// 预览层使用等比填充（AVLayerVideoGravityResizeAspectFill），缓冲区已随预览方向旋转，二者方向一致。
/// @param quad 结果四角像素坐标。
/// @param bufferSize 相机图像像素尺寸。
/// @return 预览容器坐标下的外接矩形；尺寸无效时返回 CGRectZero。
- (CGRect)previewRectForQuad:(QCQuad)quad bufferSize:(CGSize)bufferSize {
    CGRect bounds = self.previewContainer.bounds;
    if (bufferSize.width <= 0 || bufferSize.height <= 0 || CGRectIsEmpty(bounds)) {
        return CGRectZero;
    }
    CGFloat scale = MAX(CGRectGetWidth(bounds) / bufferSize.width, CGRectGetHeight(bounds) / bufferSize.height);
    CGFloat offsetX = (CGRectGetWidth(bounds) - bufferSize.width * scale) * 0.5;
    CGFloat offsetY = (CGRectGetHeight(bounds) - bufferSize.height * scale) * 0.5;
    double minX = DBL_MAX, minY = DBL_MAX, maxX = -DBL_MAX, maxY = -DBL_MAX;
    for (int i = 0; i < 4; i++) {
        double x = quad.p[i].x, y = quad.p[i].y;
        if (x < minX) { minX = x; }
        if (x > maxX) { maxX = x; }
        if (y < minY) { minY = y; }
        if (y > maxY) { maxY = y; }
    }
    return CGRectMake((CGFloat)minX * scale + offsetX, (CGFloat)minY * scale + offsetY,
                      (CGFloat)(maxX - minX) * scale, (CGFloat)(maxY - minY) * scale);
}

/// 候选框点击：按候选序号确认对应结果。
/// @param gesture 候选框上的点击手势。
- (void)handleMultiCodeBoxTap:(UITapGestureRecognizer *)gesture {
    NSInteger index = gesture.view.tag;
    if (index >= 1 && index <= (NSInteger)self.multiCodeCandidates.count) {
        [self selectMultiCodeResult:self.multiCodeCandidates[index - 1]];
    }
}

/// 主线程：确认使用某个候选结果并按普通识别成功流程回调。
/// @param result 当前候选中的某个识别结果。
- (void)selectMultiCodeResult:(QCQRResult *)result {
    if (!result || !self.waitingForManualSelection) {
        return;
    }
    QCQRResult *matched = nil;
    for (QCQRResult *c in self.multiCodeCandidates) {
        if (c == result) {
            matched = c;
            break;
        }
        // 业务方可能持有跨帧的旧结果对象：文本与四角坐标一致即视为同一候选。
        if ([c.text isEqualToString:result.text]) {
            BOOL same = YES;
            for (int i = 0; i < 4 && same; i++) {
                double dx = c.quad.p[i].x - result.quad.p[i].x;
                double dy = c.quad.p[i].y - result.quad.p[i].y;
                if (dx * dx + dy * dy > 25.0) { same = NO; }
            }
            if (same) {
                matched = c;
                break;
            }
        }
    }
    if (!matched) {
        return;
    }
    [self clearMultiCodeCandidates];
    if (!self.scanning) {
        return;
    }
    [self deliverResult:matched];
}

/// 主线程：取消手动选择，清空候选框并恢复实时扫描。
- (void)cancelMultiCodeSelection {
    [self clearMultiCodeCandidates];
}

/// 主线程：返回某个当前候选在扫描页 view 坐标系中的外接矩形。
/// @param result 当前候选中的某个识别结果。
/// @return 候选外接矩形；不是当前候选或尚无候选时返回 CGRectZero。
- (CGRect)rectForMultiCodeCandidate:(QCQRResult *)result {
    if (!result) {
        return CGRectZero;
    }
    for (QCQRResult *c in self.multiCodeCandidates) {
        if (c == result) {
            CGRect rect = [self previewRectForQuad:c.quad bufferSize:self.multiCodeCandidateBufferSize];
            return [self.view convertRect:rect fromView:self.previewContainer];
        }
    }
    return CGRectZero;
}

/// 主线程：清空候选、候选框与等待标记，并恢复提示文案。
- (void)clearMultiCodeCandidates {
    self.waitingForManualSelection = NO;
    self.manualMissCount = 0;
    [self.multiCodeCandidates removeAllObjects];
    for (UIView *box in self.multiCodeBoxes.allValues) {
        [box removeFromSuperview];
    }
    [self.multiCodeBoxes removeAllObjects];
    self.multiCodeCandidateTexts = @[];
    self.hintLabel.text = self.hintText;
}

#pragma mark - Torch

/// 处理 handleTorchButtonTap 对应的交互、通知或业务事件。
- (void)handleTorchButtonTap {
    [self setTorchOn:!self.torchOn completion:nil];
}

/// 设置 TorchOn:completion: 对应的属性值并刷新界面。
/// @param on 目标开关状态。
/// @param completion 处理完成后的回调块。
- (void)setTorchOn:(BOOL)on completion:(void (^ _Nullable)(BOOL success))completion {
    AVCaptureDevice *device = self.videoInput.device;
    AVCaptureTorchMode targetMode = on ? AVCaptureTorchModeOn : AVCaptureTorchModeOff;
    if (!device || !device.hasTorch || ![device isTorchModeSupported:targetMode]) {
        if (completion) {
            completion(NO);
        }
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.sessionQueue, ^{
        NSError *error = nil;
        BOOL success = NO;
        if ([device lockForConfiguration:&error]) {
            if ([device isTorchModeSupported:targetMode]) {
                device.torchMode = targetMode;
                success = YES;
            }
            [device unlockForConfiguration];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (success) {
                strongSelf.torchOn = on;
                [strongSelf updateTorchButtonAppearance];
            }
            if (completion) {
                completion(success);
            }
        });
    });
}

/// 应用 applyButtonAppearance 对应的配置或样式。
- (void)applyButtonAppearance {
    if (!self.isViewLoaded) {
        return;
    }
    NSArray<UIButton *> *buttons = @[self.closeButton, self.torchButton, self.albumButton];
    for (UIButton *button in buttons) {
        button.backgroundColor = self.buttonBackgroundColor;
        button.tintColor = self.buttonTintColor;
        [button setTitleColor:self.buttonTintColor forState:UIControlStateNormal];
    }
}

/// 解析并返回对应的图片资源。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UIImage *)resolvedBackButtonImage {
    UIImage *image = self.backButtonImage;
    if (!image) {
        image = [UIImage qc_scannerImageNamed:@"scankit_back"];
    }
    if (!image) {
        image = [UIImage qc_scannerSymbolNamed:@"chevron.left" pointSize:18.0];
    }
    if (!image) {
        image = [UIImage qc_scannerSymbolNamed:@"arrow.left" pointSize:18.0];
    }
    if (!image) {
        image = [UIImage qc_scannerSymbolNamed:@"xmark" pointSize:18.0];
    }
    return [UIImage qc_scannerFittedImage:image maxSize:CGSizeMake(22.0, 22.0)];
}

/// 执行 updateBackButtonAppearance，刷新相关状态或外观。
- (void)updateBackButtonAppearance {
    if (!self.isViewLoaded) {
        return;
    }
    UIButton *button = self.closeButton;
    button.hidden = !self.showsBackButton;
    button.backgroundColor = self.buttonBackgroundColor;
    button.tintColor = self.buttonTintColor;
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
    [button setImage:nil forState:UIControlStateNormal];
    [button setTitle:nil forState:UIControlStateNormal];
    UIImage *image = [self resolvedBackButtonImage];
    if (image) {
        [button setImage:image forState:UIControlStateNormal];
    }
    if (self.backButtonTitle.length > 0) {
        button.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
        [button setTitle:self.backButtonTitle forState:UIControlStateNormal];
        [button setTitleColor:self.buttonTintColor forState:UIControlStateNormal];
    }
    NSString *accessibilityLabel = self.backButtonAccessibilityLabel;
    if (accessibilityLabel.length == 0) {
        if (self.backButtonTitle.length > 0) {
            accessibilityLabel = self.backButtonTitle;
        } else {
            accessibilityLabel = @"关闭";
        }
    }
    button.accessibilityLabel = accessibilityLabel;
    [self.view setNeedsLayout];
}

/// 执行 updateTorchButtonAppearance，刷新相关状态或外观。
- (void)updateTorchButtonAppearance {
    UIImage *image = self.torchOn ? self.torchButtonOnImage : self.torchButtonImage;
    if (!image) {
        image = [UIImage qc_scannerImageNamed:(self.torchOn ? @"light_on" : @"light_off")];
    }
    if (!image) {
        NSString *symbolName = self.torchOn ? @"flashlight.on.fill" : @"flashlight.off.fill";
        image = [UIImage qc_scannerSymbolNamed:symbolName pointSize:22.0];
        if (!image) {
            symbolName = self.torchOn ? @"bolt.fill" : @"bolt.slash.fill";
            image = [UIImage qc_scannerSymbolNamed:symbolName pointSize:22.0];
        }
    }
    image = [UIImage qc_scannerFittedImage:image maxSize:CGSizeMake(26.0, 26.0)];
    if (image) {
        [self.torchButton setImage:image forState:UIControlStateNormal];
    }
    self.torchButton.backgroundColor = self.buttonBackgroundColor;
    self.torchButton.tintColor = self.buttonTintColor;
    self.torchButton.accessibilityLabel = self.torchOn ? @"关闭手电筒" : @"打开手电筒";
}

/// 执行 updateAlbumButtonAppearance，刷新相关状态或外观。
- (void)updateAlbumButtonAppearance {
    UIImage *image = self.albumButtonImage;
    if (!image) {
        image = [UIImage qc_scannerImageNamed:@"scankit_album"];
    }
    if (!image) {
        image = [UIImage qc_scannerSymbolNamed:@"photo.on.rectangle" pointSize:22.0];
    }
    if (!image) {
        image = [UIImage qc_scannerSymbolNamed:@"photo.fill" pointSize:22.0];
    }
    image = [UIImage qc_scannerFittedImage:image maxSize:CGSizeMake(26.0, 26.0)];
    if (image) {
        [self.albumButton setImage:image forState:UIControlStateNormal];
    }
    self.albumButton.backgroundColor = self.buttonBackgroundColor;
    self.albumButton.tintColor = self.buttonTintColor;
}

/// 执行 refreshTorchAvailability，刷新控件可用性与界面状态。
- (void)refreshTorchAvailability {
    if (!self.isViewLoaded) {
        return;
    }
    AVCaptureDevice *device = self.videoInput.device;
    BOOL hasTorch = (device != nil) && device.hasTorch && [device isTorchModeSupported:AVCaptureTorchModeOn];
    BOOL show = self.showsTorchButton && self.cameraAuthorized && hasTorch;
    self.torchButton.hidden = !show;
    self.torchLabel.hidden = !show || (self.torchButtonTitle.length == 0);
    [self.view setNeedsLayout];
}

/// 执行 refreshAlbumAvailability，刷新控件可用性与界面状态。
- (void)refreshAlbumAvailability {
    if (!self.isViewLoaded) {
        return;
    }
    BOOL show = self.showsAlbumButton;
    self.albumButton.hidden = !show;
    self.albumLabel.hidden = !show || (self.albumButtonTitle.length == 0);
    [self.view setNeedsLayout];
}

#pragma mark - Album Picker

/// 处理 handleAlbumButtonTap 对应的交互、通知或业务事件。
- (void)handleAlbumButtonTap {
    if (!self.loadingView.hidden) {
        return;
    }
    [self stopScanning];
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

/// 处理相册选择器完成选择后的结果。
/// @param picker 相册选择器。
/// @param results 相册选择结果数组。
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    if (results.count == 0) {
        [picker dismissViewControllerAnimated:YES completion:^{
            [self resumeAfterAlbumWithoutResult];
        }];
        return;
    }
    NSItemProvider *provider = results.firstObject.itemProvider;
    __weak typeof(self) weakSelf = self;
    [picker dismissViewControllerAnimated:YES completion:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (![provider canLoadObjectOfClass:[UIImage class]]) {
            [strongSelf showToast:@"无法读取所选图片"];
            [strongSelf resumeAfterAlbumWithoutResult];
            return;
        }
        [strongSelf showAlbumDecodingState];
        [provider loadObjectOfClass:[UIImage class] completionHandler:^(__kindof id<NSItemProviderReading> _Nullable object, NSError * _Nullable error) {
            (void)error;
            UIImage *image = [object isKindOfClass:[UIImage class]] ? (UIImage *)object : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                if (!image) {
                    [strongSelf hideAlbumDecodingState];
                    [strongSelf showToast:@"无法读取所选图片"];
                    [strongSelf resumeAfterAlbumWithoutResult];
                    return;
                }
                [strongSelf decodeAlbumImage:image];
            });
        }];
    }];
}

/// 对输入图像执行二维码解码流程。
/// @param image 输入图像。
- (void)decodeAlbumImage:(UIImage *)image {
    [self showAlbumDecodingState];
    QCQROptions options = self.qrOptions;
    // 扫描页只回调单个结果：相册静态图强制单码路径，避免 multi=YES 在已识别后继续全图
    // 多码恢复导致普通照片耗时从数十毫秒增加到数秒。
    options.multi = NO;
    options.maxResults = 1;
    options.returnUnreadableDetections = NO;
    options.effort = QCDetectorEffortDeep;
    // 相册图以 Deep 档完整恢复作为兜底，并用短预算 Fast 预检加快普通照片；极端污损图可能长时间停在加载态，
    // 用 albumDecodeTimeBudget 上限保证必有结束时间。业务方显式设置了更短预算时保留其值。
    double budgetMs = self.albumDecodeTimeBudget > 0 ? self.albumDecodeTimeBudget * 1000.0 : 0.0;
    if (budgetMs > 0 && (options.timeBudgetMs <= 0.0 || options.timeBudgetMs > budgetMs)) {
        options.timeBudgetMs = budgetMs;
    }
    // 相册首轮快速预检：普通照片在 Fast 单码路径下通常几十毫秒即可出结果，
    // 避免直接进入 Deep 深搜时被异常耗时拖到超时；Fast 未识别仍会执行下方完整 Deep 链路，不降低识别能力。
    QCQROptions fastOptions = options;
    fastOptions.effort = QCDetectorEffortFast;
    double fastBudgetMs = budgetMs > 0.0 ? MIN(500.0, budgetMs * 0.2) : 500.0;
    fastOptions.timeBudgetMs = fastBudgetMs;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        QCQRResult *result = nil;
        CFAbsoluteTime decodeStart = CFAbsoluteTimeGetCurrent();
        // 大图先识别缩小后的版本：全分辨率照片上的二维码模块通常远大于识别所需，缩小后耗时降低数倍；
        // 缩小图未识别时再对原图执行完整 Deep 恢复链路，保证识别能力不减弱。
        CGImageRef scaledImage = QCScannerCreateDownscaledCGImage(image, 2048.0);
        if (scaledImage) {
            NSError *scaledError = nil;
            result = QCQRDecode(scaledImage, &fastOptions, &scaledError);
            if (!(result && result.decoded)) {
                result = QCQRDecode(scaledImage, &options, &scaledError);
            }
            CGImageRelease(scaledImage);
        }
        CGImageRef cgImage = (result && result.decoded) ? NULL : QCScannerCreateNormalizedCGImage(image);
        if (cgImage) {
            NSError *error = nil;
            result = QCQRDecode(cgImage, &fastOptions, &error);
            if (!(result && result.decoded)) {
                result = QCQRDecode(cgImage, &options, &error);
            }
            CGImageRelease(cgImage);
        }
        // 识别耗时达到预算的 95% 且没有结果，视为超时而非“图中没有码”，用于区分提示文案。
        BOOL timedOut = (budgetMs > 0 && !(result && result.decoded) &&
                         (CFAbsoluteTimeGetCurrent() - decodeStart) * 1000.0 >= budgetMs * 0.95);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf hideAlbumDecodingState];
            if (result && result.decoded) {
                [strongSelf deliverResult:result];
            } else {
                [strongSelf showToast:timedOut ? @"识别超时，请尝试更清晰的图片" : @"未识别到二维码"];
                [strongSelf resumeAfterAlbumWithoutResult];
            }
        });
    });
}

/// 显示相册图片识别中的加载遮罩与状态文案，同时拦截重复点击。
- (void)showAlbumDecodingState {
    if (!self.isViewLoaded) {
        return;
    }
    [self.view bringSubviewToFront:self.loadingView];
    self.loadingView.hidden = NO;
    [self.loadingIndicator startAnimating];
    [self.view setNeedsLayout];
}

/// 隐藏相册图片识别加载遮罩并停止指示器动画。
- (void)hideAlbumDecodingState {
    if (!self.isViewLoaded) {
        return;
    }
    [self.loadingIndicator stopAnimating];
    self.loadingView.hidden = YES;
    [self.view setNeedsLayout];
}

/// 恢复之前暂停或中断的流程。
- (void)resumeAfterAlbumWithoutResult {
    if (self.viewVisible && self.cameraAuthorized && self.sessionConfigured) {
        [self startSessionAndScanning];
    }
}

#pragma mark - Notifications

/// 处理 handleAppWillResignActive: 对应的交互、通知或业务事件。
/// @param notification 通知对象。
- (void)handleAppWillResignActive:(NSNotification *)notification {
    (void)notification;
    [self.scanOverlayView stopScanLineAnimation];
    [self stopScanning];
    [self setTorchOn:NO completion:nil];
}

/// 处理 handleAppDidBecomeActive: 对应的交互、通知或业务事件。
/// @param notification 通知对象。
- (void)handleAppDidBecomeActive:(NSNotification *)notification {
    (void)notification;
    if (!self.viewVisible) {
        return;
    }
    if (self.messageView.hidden) {
        [self.scanOverlayView startScanLineAnimation];
    }
    [self beginCameraFlow];
}

#pragma mark - Video Orientation

/// 执行 updateVideoOrientation，刷新相关状态或外观。
- (void)updateVideoOrientation {
    NSMutableArray<AVCaptureConnection *> *connections = [NSMutableArray arrayWithCapacity:2];
    AVCaptureConnection *dataConnection = [self.videoOutput connectionWithMediaType:AVMediaTypeVideo];
    if (dataConnection) {
        [connections addObject:dataConnection];
    }
    AVCaptureConnection *previewConnection = self.previewLayer.connection;
    if (previewConnection && previewConnection != dataConnection) {
        [connections addObject:previewConnection];
    }
    if (connections.count == 0) {
        return;
    }

    if (@available(iOS 17.0, *)) {
        AVCaptureDeviceRotationCoordinator *coordinator = (AVCaptureDeviceRotationCoordinator *)self.rotationCoordinator;
        if (!coordinator && self.videoInput.device && self.previewLayer) {
            coordinator = [[AVCaptureDeviceRotationCoordinator alloc] initWithDevice:self.videoInput.device
                                                                        previewLayer:self.previewLayer];
            self.rotationCoordinator = coordinator;
        }
        CGFloat angle = coordinator ? coordinator.videoRotationAngleForHorizonLevelPreview : 90.0;
        for (AVCaptureConnection *connection in connections) {
            if ([connection isVideoRotationAngleSupported:angle]) {
                connection.videoRotationAngle = angle;
            }
        }
    } else {
        NSInteger orientation = 1; // AVCaptureVideoOrientationPortrait
        UIInterfaceOrientation interfaceOrientation = UIInterfaceOrientationPortrait;
        UIWindowScene *scene = self.view.window.windowScene;
        if (scene) {
            interfaceOrientation = scene.interfaceOrientation;
        }
        switch (interfaceOrientation) {
            case UIInterfaceOrientationPortraitUpsideDown:
                orientation = 2; // AVCaptureVideoOrientationPortraitUpsideDown
                break;
            case UIInterfaceOrientationLandscapeLeft:
                orientation = 3; // AVCaptureVideoOrientationLandscapeRight
                break;
            case UIInterfaceOrientationLandscapeRight:
                orientation = 4; // AVCaptureVideoOrientationLandscapeLeft
                break;
            case UIInterfaceOrientationPortrait:
            default:
                orientation = 1;
                break;
        }
        for (AVCaptureConnection *connection in connections) {
            NSNumber *supported = [connection valueForKey:@"videoOrientationSupported"];
            if (supported.boolValue) {
                [connection setValue:@(orientation) forKey:@"videoOrientation"];
            }
        }
    }
}

#pragma mark - Message & Toast

/// 展示 showPermissionDeniedMessage 对应的提示或界面内容。
- (void)showPermissionDeniedMessage {
    [self showMessageWithTitle:@"需要相机权限"
                       message:@"请在系统设置中允许访问相机后继续扫描，也可以使用下方相册按钮选择二维码图片。"
            showsSettingsButton:YES];
    [self refreshTorchAvailability];
}

/// 展示 showMessageWithTitle:message:showsSettingsButton: 对应的提示或界面内容。
/// @param title 标题文本。
/// @param message 提示文本。
/// @param showsSettingsButton 布尔开关 showsSettingsButton，控制对应内容是否显示。
- (void)showMessageWithTitle:(NSString *)title
                     message:(NSString *)message
         showsSettingsButton:(BOOL)showsSettingsButton {
    if (!self.isViewLoaded) {
        return;
    }
    self.messageTitleLabel.text = title;
    self.messageLabel.text = message;
    self.settingsButton.hidden = !showsSettingsButton;
    self.messageView.hidden = NO;
    self.scanOverlayView.hidden = YES;
    self.hintLabel.hidden = YES;
    [self.scanOverlayView stopScanLineAnimation];
    [self.view setNeedsLayout];
}

/// 隐藏 hideMessageIfNeeded 对应的界面内容。
- (void)hideMessageIfNeeded {
    if (!self.isViewLoaded || self.messageView.hidden) {
        return;
    }
    self.messageView.hidden = YES;
    self.scanOverlayView.hidden = NO;
    self.hintLabel.hidden = (self.hintText.length == 0);
    if (self.viewVisible) {
        [self.scanOverlayView startScanLineAnimation];
    }
    [self.view setNeedsLayout];
}

/// 展示 showToast: 对应的提示或界面内容。
/// @param text 输入文本。
- (void)showToast:(NSString *)text {
    if (!self.isViewLoaded) {
        return;
    }
    self.toastLabel.text = text;
    self.toastLabel.hidden = NO;
    _toastToken += 1;
    NSUInteger token = _toastToken;
    [self.view setNeedsLayout];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_toastToken != token) {
            return;
        }
        strongSelf.toastLabel.hidden = YES;
    });
}

/// 处理 handleSettingsButtonTap 对应的交互、通知或业务事件。
- (void)handleSettingsButtonTap {
    NSURL *url = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
    UIApplication *application = [UIApplication sharedApplication];
    if (url && [application canOpenURL:url]) {
        [application openURL:url options:@{} completionHandler:nil];
    }
}

#pragma mark - Event Response

/// 处理 handleCloseButtonTap 对应的交互、通知或业务事件。
- (void)handleCloseButtonTap {
    if (self.backButtonTapHandler) {
        self.backButtonTapHandler(self);
        return;
    }
    [self closeScanner];
}

#pragma mark - Setters

/// 设置 ContinuousScanInterval: 对应的属性值并刷新界面。
/// @param continuousScanInterval 参数 continuousScanInterval，用于控制当前方法的处理逻辑。
- (void)setContinuousScanInterval:(NSTimeInterval)continuousScanInterval {
    _continuousScanInterval = continuousScanInterval;
}

/// 设置 ShowsTorchButton: 对应的属性值并刷新界面。
/// @param showsTorchButton 是否显示手电筒按钮。
- (void)setShowsTorchButton:(BOOL)showsTorchButton {
    _showsTorchButton = showsTorchButton;
    [self refreshTorchAvailability];
}

/// 设置 ShowsAlbumButton: 对应的属性值并刷新界面。
/// @param showsAlbumButton 是否显示相册按钮。
- (void)setShowsAlbumButton:(BOOL)showsAlbumButton {
    _showsAlbumButton = showsAlbumButton;
    [self refreshAlbumAvailability];
}

/// 设置 ShowsBackButton: 对应的属性值并刷新界面。
/// @param showsBackButton 是否显示返回按钮。
- (void)setShowsBackButton:(BOOL)showsBackButton {
    _showsBackButton = showsBackButton;
    if (self.isViewLoaded) {
        [self updateBackButtonAppearance];
    }
}

/// 设置 BackButtonImage: 对应的属性值并刷新界面。
/// @param backButtonImage 返回按钮自定义图片。
- (void)setBackButtonImage:(UIImage *)backButtonImage {
    _backButtonImage = backButtonImage;
    if (self.isViewLoaded) {
        [self updateBackButtonAppearance];
    }
}

/// 设置 BackButtonTitle: 对应的属性值并刷新界面。
/// @param backButtonTitle 返回按钮标题文本。
- (void)setBackButtonTitle:(NSString *)backButtonTitle {
    _backButtonTitle = [backButtonTitle copy];
    if (self.isViewLoaded) {
        [self updateBackButtonAppearance];
    }
}

/// 设置 BackButtonAccessibilityLabel: 对应的属性值并刷新界面。
/// @param backButtonAccessibilityLabel 返回按钮无障碍文案。
- (void)setBackButtonAccessibilityLabel:(NSString *)backButtonAccessibilityLabel {
    _backButtonAccessibilityLabel = [backButtonAccessibilityLabel copy];
    if (self.isViewLoaded) {
        [self updateBackButtonAppearance];
    }
}

/// 设置 BackButtonTapHandler: 对应的属性值并刷新界面。
/// @param backButtonTapHandler 回调参数 backButtonTapHandler。
- (void)setBackButtonTapHandler:(void (^)(QCScannerViewController * _Nonnull))backButtonTapHandler {
    _backButtonTapHandler = [backButtonTapHandler copy];
}

/// 设置 TorchButtonImage: 对应的属性值并刷新界面。
/// @param torchButtonImage 手电筒关闭状态图片。
- (void)setTorchButtonImage:(UIImage *)torchButtonImage {
    _torchButtonImage = torchButtonImage;
    if (self.isViewLoaded) {
        [self updateTorchButtonAppearance];
    }
}

/// 设置 TorchButtonOnImage: 对应的属性值并刷新界面。
/// @param torchButtonOnImage 手电筒开启状态图片。
- (void)setTorchButtonOnImage:(UIImage *)torchButtonOnImage {
    _torchButtonOnImage = torchButtonOnImage;
    if (self.isViewLoaded) {
        [self updateTorchButtonAppearance];
    }
}

/// 设置 TorchButtonTitle: 对应的属性值并刷新界面。
/// @param torchButtonTitle 手电筒按钮下方标题。
- (void)setTorchButtonTitle:(NSString *)torchButtonTitle {
    _torchButtonTitle = [torchButtonTitle copy];
    if (self.isViewLoaded) {
        self.torchLabel.text = _torchButtonTitle ?: @"";
        [self refreshTorchAvailability];
    }
}

/// 设置 AlbumButtonImage: 对应的属性值并刷新界面。
/// @param albumButtonImage 相册按钮自定义图片。
- (void)setAlbumButtonImage:(UIImage *)albumButtonImage {
    _albumButtonImage = albumButtonImage;
    if (self.isViewLoaded) {
        [self updateAlbumButtonAppearance];
    }
}

/// 设置 AlbumButtonTitle: 对应的属性值并刷新界面。
/// @param albumButtonTitle 相册按钮下方标题。
- (void)setAlbumButtonTitle:(NSString *)albumButtonTitle {
    _albumButtonTitle = [albumButtonTitle copy];
    if (self.isViewLoaded) {
        self.albumLabel.text = _albumButtonTitle ?: @"";
        [self refreshAlbumAvailability];
    }
}

/// 设置 ButtonBackgroundColor: 对应的属性值并刷新界面。
/// @param buttonBackgroundColor 圆形按钮背景色。
- (void)setButtonBackgroundColor:(UIColor *)buttonBackgroundColor {
    _buttonBackgroundColor = [buttonBackgroundColor copy] ?: [UIColor colorWithWhite:0.0 alpha:0.45];
    if (self.isViewLoaded) {
        [self applyButtonAppearance];
    }
}

/// 设置 ButtonTintColor: 对应的属性值并刷新界面。
/// @param buttonTintColor 圆形按钮图标与文字颜色。
- (void)setButtonTintColor:(UIColor *)buttonTintColor {
    _buttonTintColor = [buttonTintColor copy] ?: [UIColor whiteColor];
    if (self.isViewLoaded) {
        [self applyButtonAppearance];
    }
}

/// 设置 TitleText: 对应的属性值并刷新界面。
/// @param titleText 顶部标题文案。
- (void)setTitleText:(NSString *)titleText {
    _titleText = [titleText copy];
    if (self.isViewLoaded) {
        self.titleLabel.text = _titleText;
        self.titleLabel.hidden = (_titleText.length == 0);
        [self.view setNeedsLayout];
    }
}

/// 设置 HintText: 对应的属性值并刷新界面。
/// @param hintText 取景框下方提示文案。
- (void)setHintText:(NSString *)hintText {
    _hintText = [hintText copy];
    if (self.isViewLoaded) {
        self.hintLabel.text = _hintText;
        self.hintLabel.hidden = (!self.messageView.hidden) || (_hintText.length == 0);
        [self.view setNeedsLayout];
    }
}

/// 设置 ScanAreaMaxSide: 对应的属性值并刷新界面。
/// @param scanAreaMaxSide 取景框允许的最大边长。
- (void)setScanAreaMaxSide:(CGFloat)scanAreaMaxSide {
    _scanAreaMaxSide = scanAreaMaxSide;
    if (self.isViewLoaded) {
        [self.view setNeedsLayout];
    }
}

/// 设置 ScanAreaHorizontalInset: 对应的属性值并刷新界面。
/// @param scanAreaHorizontalInset 取景框左右最小边距。
- (void)setScanAreaHorizontalInset:(CGFloat)scanAreaHorizontalInset {
    _scanAreaHorizontalInset = scanAreaHorizontalInset;
    if (self.isViewLoaded) {
        [self.view setNeedsLayout];
    }
}

/// 设置 AccentColor: 对应的属性值并刷新界面。
/// @param accentColor 强调色。
- (void)setAccentColor:(UIColor *)accentColor {
    _accentColor = [accentColor copy];
    if (self.isViewLoaded) {
        self.scanOverlayView.accentColor = _accentColor;
        self.settingsButton.backgroundColor = _accentColor;
    }
}

#pragma mark - Lazy Load

/// 执行 previewContainer 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UIView *)previewContainer {
    if (!_previewContainer) {
        _previewContainer = [[UIView alloc] initWithFrame:CGRectZero];
        _previewContainer.backgroundColor = [UIColor blackColor];
        _previewContainer.clipsToBounds = YES;
    }
    return _previewContainer;
}

/// 执行 previewLayer 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (AVCaptureVideoPreviewLayer *)previewLayer {
    if (!_previewLayer) {
        _previewLayer = [AVCaptureVideoPreviewLayer layerWithSession:[[AVCaptureSession alloc] init]];
        _previewLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
    }
    return _previewLayer;
}

/// 执行 scanOverlayView 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (QCScannerOverlayView *)scanOverlayView {
    if (!_scanOverlayView) {
        _scanOverlayView = [[QCScannerOverlayView alloc] initWithFrame:CGRectZero];
        _scanOverlayView.accentColor = self.accentColor;
    }
    return _scanOverlayView;
}

/// 关闭当前扫描页面并执行收尾处理。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UIButton *)closeButton {
    if (!_closeButton) {
        _closeButton = QCScannerMakeCircleButton(@"关闭", 44.0);
        [_closeButton addTarget:self action:@selector(handleCloseButtonTap) forControlEvents:UIControlEventTouchUpInside];
    }
    return _closeButton;
}

/// 执行 titleLabel 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UILabel *)titleLabel {
    if (!_titleLabel) {
        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont boldSystemFontOfSize:17.0];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.6];
        _titleLabel.shadowOffset = CGSizeMake(0.0, 1.0);
        _titleLabel.text = self.titleText;
    }
    return _titleLabel;
}

/// 执行 hintLabel 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UILabel *)hintLabel {
    if (!_hintLabel) {
        _hintLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _hintLabel.font = [UIFont systemFontOfSize:14.0];
        _hintLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.88];
        _hintLabel.textAlignment = NSTextAlignmentCenter;
        _hintLabel.numberOfLines = 0;
        _hintLabel.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.6];
        _hintLabel.shadowOffset = CGSizeMake(0.0, 1.0);
        _hintLabel.text = self.hintText;
    }
    return _hintLabel;
}

/// 执行 torchButton 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UIButton *)torchButton {
    if (!_torchButton) {
        _torchButton = QCScannerMakeCircleButton(@"打开手电筒", 52.0);
        [_torchButton addTarget:self action:@selector(handleTorchButtonTap) forControlEvents:UIControlEventTouchUpInside];
    }
    return _torchButton;
}

/// 执行 torchLabel 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UILabel *)torchLabel {
    if (!_torchLabel) {
        _torchLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _torchLabel.font = [UIFont systemFontOfSize:12.0];
        _torchLabel.textColor = [UIColor whiteColor];
        _torchLabel.textAlignment = NSTextAlignmentCenter;
        _torchLabel.text = self.torchButtonTitle ?: @"";
    }
    return _torchLabel;
}

/// 执行 albumButton 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UIButton *)albumButton {
    if (!_albumButton) {
        _albumButton = QCScannerMakeCircleButton(@"从相册选择", 52.0);
        [_albumButton addTarget:self action:@selector(handleAlbumButtonTap) forControlEvents:UIControlEventTouchUpInside];
    }
    return _albumButton;
}

/// 执行 albumLabel 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UILabel *)albumLabel {
    if (!_albumLabel) {
        _albumLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _albumLabel.font = [UIFont systemFontOfSize:12.0];
        _albumLabel.textColor = [UIColor whiteColor];
        _albumLabel.textAlignment = NSTextAlignmentCenter;
        _albumLabel.text = self.albumButtonTitle ?: @"";
    }
    return _albumLabel;
}

/// 执行 messageView 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UIView *)messageView {
    if (!_messageView) {
        _messageView = [[UIView alloc] initWithFrame:CGRectZero];
        _messageView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.78];
        _messageView.layer.cornerRadius = 16.0;
        _messageView.layer.masksToBounds = YES;
        _messageView.hidden = YES;
        [_messageView addSubview:self.messageTitleLabel];
        [_messageView addSubview:self.messageLabel];
        [_messageView addSubview:self.settingsButton];
    }
    return _messageView;
}

/// 执行 messageTitleLabel 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UILabel *)messageTitleLabel {
    if (!_messageTitleLabel) {
        _messageTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _messageTitleLabel.font = [UIFont boldSystemFontOfSize:18.0];
        _messageTitleLabel.textColor = [UIColor whiteColor];
        _messageTitleLabel.textAlignment = NSTextAlignmentCenter;
        _messageTitleLabel.numberOfLines = 0;
    }
    return _messageTitleLabel;
}

/// 执行 messageLabel 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UILabel *)messageLabel {
    if (!_messageLabel) {
        _messageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _messageLabel.font = [UIFont systemFontOfSize:14.0];
        _messageLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.86];
        _messageLabel.textAlignment = NSTextAlignmentCenter;
        _messageLabel.numberOfLines = 0;
    }
    return _messageLabel;
}

/// 执行 settingsButton 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UIButton *)settingsButton {
    if (!_settingsButton) {
        _settingsButton = [UIButton buttonWithType:UIButtonTypeCustom];
        [_settingsButton setTitle:@"前往设置" forState:UIControlStateNormal];
        [_settingsButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _settingsButton.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
        _settingsButton.backgroundColor = self.accentColor;
        _settingsButton.layer.cornerRadius = 8.0;
        _settingsButton.layer.masksToBounds = YES;
        [_settingsButton addTarget:self action:@selector(handleSettingsButtonTap) forControlEvents:UIControlEventTouchUpInside];
    }
    return _settingsButton;
}

/// 相册识别加载遮罩（覆盖全屏并拦截触摸，避免解码过程中重复操作）。
/// @return 加载遮罩视图。
- (UIView *)loadingView {
    if (!_loadingView) {
        _loadingView = [[UIView alloc] initWithFrame:CGRectZero];
        _loadingView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.32];
        _loadingView.hidden = YES;
        _loadingView.userInteractionEnabled = YES;
        _loadingView.accessibilityLabel = @"正在识别二维码";
        _loadingView.accessibilityViewIsModal = YES;
        [_loadingView addSubview:self.loadingPanel];
        [_loadingPanel addSubview:self.loadingIndicator];
        [_loadingPanel addSubview:self.loadingLabel];
    }
    return _loadingView;
}

/// 加载状态中央卡片，承载指示器与状态文案。
/// @return 加载卡片视图。
- (UIView *)loadingPanel {
    if (!_loadingPanel) {
        _loadingPanel = [[UIView alloc] initWithFrame:CGRectZero];
        _loadingPanel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.86];
        _loadingPanel.layer.cornerRadius = 14.0;
        _loadingPanel.layer.masksToBounds = YES;
        _loadingPanel.userInteractionEnabled = NO;
    }
    return _loadingPanel;
}

/// 加载状态旋转指示器。
/// @return 指示器视图。
- (UIActivityIndicatorView *)loadingIndicator {
    if (!_loadingIndicator) {
        _loadingIndicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
        _loadingIndicator.color = [UIColor whiteColor];
        _loadingIndicator.hidesWhenStopped = YES;
    }
    return _loadingIndicator;
}

/// 加载状态提示文案。
/// @return 状态文本标签。
- (UILabel *)loadingLabel {
    if (!_loadingLabel) {
        _loadingLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _loadingLabel.font = [UIFont systemFontOfSize:13.0];
        _loadingLabel.textColor = [UIColor whiteColor];
        _loadingLabel.textAlignment = NSTextAlignmentCenter;
        _loadingLabel.text = @"正在识别二维码…";
    }
    return _loadingLabel;
}

/// 执行 toastLabel 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UILabel *)toastLabel {
    if (!_toastLabel) {
        _toastLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _toastLabel.font = [UIFont systemFontOfSize:14.0];
        _toastLabel.textColor = [UIColor whiteColor];
        _toastLabel.textAlignment = NSTextAlignmentCenter;
        _toastLabel.numberOfLines = 0;
        _toastLabel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.78];
        _toastLabel.layer.cornerRadius = 10.0;
        _toastLabel.layer.masksToBounds = YES;
        _toastLabel.hidden = YES;
    }
    return _toastLabel;
}

@end
