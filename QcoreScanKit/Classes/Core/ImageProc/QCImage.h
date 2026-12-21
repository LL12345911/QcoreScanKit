//
//  QCImage.h
//  QCore
//
//  8 位灰度图容器、通道提取与图片文件读取（含 JPEG EXIF 方向校正）。
//  由 Go 版 qcore/internal/imageproc/grayscale.go 等价迁移；
//  Go 的 image.Image 入口在 Apple 平台对应 CGImageRef。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// 提取到灰度图时使用的通道 / 投影模式。
typedef NS_ENUM(NSInteger, QCChannelMode) {
    /// 亮度投影 (19595*R + 38470*G + 7471*B + 32768) >> 16。
    QCChannelLuma = 0,
    /// 红色通道。
    QCChannelRed = 1,
    /// 绿色通道。
    QCChannelGreen = 2,
    /// 蓝色通道。
    QCChannelBlue = 3,
    /// HSV 饱和度 (max-min)*255/max，全黑像素为 0。
    QCChannelSaturation = 4,
};

/// 行优先 8 位单通道灰度图。像素缓冲由对象持有，`pix` 在对象存活期间有效。
@interface QCGrayImage : NSObject

/// 图像宽度（像素）；空图为 0。
@property (nonatomic, readonly) int width;

/// 图像高度（像素）；空图为 0。
@property (nonatomic, readonly) int height;

/// 只读像素缓冲，长度 width*height；空图时为 NULL。
@property (nonatomic, readonly, nullable) const uint8_t *pix;

/// 可写像素缓冲（供阈值化、滤波等内部模块原地写入）。
@property (nonatomic, readonly, nullable) uint8_t *mutablePix;

/// 分配 w x h 的零初始化灰度图；任一维度 <= 0 时返回空图（width = height = 0）。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithWidth:(int)width height:(int)height NS_DESIGNATED_INITIALIZER;

/// 初始化对象实例。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)init NS_UNAVAILABLE;

/// 从 CGImage 提取单通道灰度图（按 mode）。NULL 输入返回空图。
/// @param image 输入图像。
/// @param mode 模式值。
/// @return 返回初始化后的对象实例；失败时返回 nil。
+ (instancetype)imageFromCGImage:(CGImageRef _Nullable)image mode:(QCChannelMode)mode;

/// 拷贝原始灰度字节构造灰度图；bytes 为 NULL 或尺寸非法返回空图。
/// @param bytes 字节数组。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @return 返回初始化后的对象实例；失败时返回 nil。
+ (instancetype)imageWithBytes:(const uint8_t *_Nullable)bytes width:(int)width height:(int)height;

/// 读取 (x, y) 像素，坐标越界时钳制到图像边界；空图返回 0。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @return 返回计算结果。
- (uint8_t)pixelAtX:(int)x y:(int)y;

/// 双线性插值采样（子像素坐标），越界按边缘钳制；空图返回 0。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @return 返回计算结果。
- (double)sampleBilinearX:(double)x y:(double)y;

/// 返回逐像素取反（255 - p）的新图。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)invertedImage;

/// 返回独立拷贝。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)clone;

/// 裁剪 [x0, x1) x [y0, y1)，自动钳制到图像边界；空区域返回空图。
/// @param x0 参数 x0，用于控制当前方法的处理逻辑。
/// @param y0 参数 y0，用于控制当前方法的处理逻辑。
/// @param x1 参数 x1，用于控制当前方法的处理逻辑。
/// @param y1 参数 y1，用于控制当前方法的处理逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)cropX0:(int)x0 y0:(int)y0 x1:(int)x1 y1:(int)y1;

@end

#pragma mark - 懒加载通道源

/// 已解码图片的懒加载通道源：持有一次解码得到的 CGImageRef，按需生成亮度或 R/G/B 灰度图。
/// 用于 Deep 档先尝试亮度通道，仅在失败时再提取彩色通道，避免总是提取四通道的内存与 CPU 开销。
@interface QCGrayChannelSource : NSObject

/// 图像宽度（像素）。
@property (nonatomic, readonly) int width;

/// 图像高度（像素）。
@property (nonatomic, readonly) int height;

/// EXIF 方向（1..8），未校正时为 1。
@property (nonatomic, readonly) int orientation;

/// 初始化对象实例。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)init NS_UNAVAILABLE;

/// 按通道模式生成或复用对应的灰度图。
/// @param mode 通道提取模式。
/// @param error 提取失败时写入错误对象。
/// @return 灰度图；失败返回 nil。
- (QCGrayImage * _Nullable)grayImageForChannel:(QCChannelMode)mode error:(NSError * _Nullable * _Nullable)error;

@end

/// 读取文件并创建懒加载通道源（只解码一次图片，不预先提取全部通道）。
/// @param path 文件路径。
/// @param applyOrientation 是否按 JPEG EXIF Orientation 校正方向。
/// @param error 读取或解码失败时写入错误对象。
/// @return 通道源；失败返回 nil。
FOUNDATION_EXPORT QCGrayChannelSource * _Nullable QCGrayChannelSourceReadFile(NSString *path, BOOL applyOrientation, NSError * _Nullable * _Nullable error);

/// 从内存图片数据创建懒加载通道源（只解码一次图片，不预先提取全部通道）。
/// @param data 图片文件数据。
/// @param applyOrientation 是否按 JPEG EXIF Orientation 校正方向。
/// @param error 读取或解码失败时写入错误对象。
/// @return 通道源；失败返回 nil。
FOUNDATION_EXPORT QCGrayChannelSource * _Nullable QCGrayChannelSourceReadData(NSData *data, BOOL applyOrientation, NSError * _Nullable * _Nullable error);

#pragma mark - 文件读取

/// 读取图片文件（PNG / JPEG / GIF 等 ImageIO 支持格式），按 JPEG EXIF Orientation（1..8）
/// 校正方向后提取亮度灰度图。等价于 Go 的 ReadImageWithOrientation + FromImage。
/// @param path 文件路径。
/// @param error 读取或解码失败时填充错误信息。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage * _Nullable QCGrayImageReadFileWithOrientation(NSString *path, NSError * _Nullable * _Nullable error);

/// 读取图片文件并按 EXIF Orientation 校正方向，提取指定通道灰度图。
/// 用于顶层解码在 Deep 档彩色反光场景下按 R/G/B 单通道兜底。
/// @param path 文件路径。
/// @param mode 通道提取模式。
/// @param error 读取或解码失败时填充错误信息。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage * _Nullable QCGrayImageReadFileWithOrientationMode(NSString *path, QCChannelMode mode, NSError * _Nullable * _Nullable error);

/// 读取图片文件但不做 EXIF 方向校正。等价于 Go 的 DecodeRawFile 解码阶段。
/// @param path 文件路径。
/// @param mode 模式值。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage * _Nullable QCGrayImageReadFileRaw(NSString *path, QCChannelMode mode, NSError * _Nullable * _Nullable error);

/// 从内存图片数据（PNG / JPEG / GIF 等 ImageIO 支持格式）读取图像，按 JPEG EXIF Orientation（1..8）
/// 校正方向后提取亮度灰度图。
/// @param data 内存中的图片文件数据；为 nil 或空数据时返回 nil。
/// @param error 读取或解码失败时填充错误信息。
/// @return 灰度图；成功返回非 nil 对象，失败返回 nil。
FOUNDATION_EXPORT QCGrayImage * _Nullable QCGrayImageReadDataWithOrientation(NSData *data, NSError * _Nullable * _Nullable error);

/// 从内存图片数据读取指定通道灰度图，并按 JPEG EXIF Orientation 校正方向。
/// @param data 内存中的图片文件数据。
/// @param mode 通道提取模式。
/// @param error 读取或解码失败时写入错误对象。
/// @return 灰度图；成功返回非 nil 对象，失败返回 nil。
FOUNDATION_EXPORT QCGrayImage * _Nullable QCGrayImageReadDataWithOrientationMode(NSData *data, QCChannelMode mode, NSError * _Nullable * _Nullable error);

/// 一次解码内存图片数据并提取亮度、红、绿、蓝四个通道灰度图，均按 JPEG EXIF Orientation 校正。
/// 用于 Deep 档彩色通道兜底时避免同一份图片数据被重复解码。
/// @param data 内存中的图片文件数据。
/// @param applyOrientation 是否按 JPEG EXIF Orientation 校正方向。
/// @param error 读取或解码失败时写入错误对象。
/// @return 返回 @[luma, red, green, blue] 四通道数组；失败返回 nil。
FOUNDATION_EXPORT NSArray<QCGrayImage *> * _Nullable QCGrayImageReadDataAllChannels(NSData *data, BOOL applyOrientation, NSError * _Nullable * _Nullable error);

/// 一次读取图片文件并提取亮度、红、绿、蓝四个通道灰度图。
/// 用于 Deep 档彩色通道兜底时避免同一文件被重复读取与解码。
/// @param path 文件路径。
/// @param applyOrientation 是否按 JPEG EXIF Orientation 校正方向。
/// @param error 读取或解码失败时写入错误对象。
/// @return 返回 @[luma, red, green, blue] 四通道数组；失败返回 nil。
FOUNDATION_EXPORT NSArray<QCGrayImage *> * _Nullable QCGrayImageReadFileAllChannels(NSString *path, BOOL applyOrientation, NSError * _Nullable * _Nullable error);

/// 解析 JPEG 数据中的 EXIF Orientation（0x0112）；未找到或非法返回 1。
/// @param data 输入数据。
/// @return 返回计算结果。
FOUNDATION_EXPORT int QCParseJPEGExifOrientation(NSData *data);

NS_ASSUME_NONNULL_END