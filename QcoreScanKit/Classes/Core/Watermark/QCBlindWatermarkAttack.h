//
//  QCBlindWatermarkAttack.h
//  QcoreScanKit
//
//  盲水印攻击模拟工具（对应 blind_watermark/att.py 的全部攻击函数）：
//  裁剪、缩放、亮度、遮挡、椒盐、旋转、纵向/横向裁剪、截屏攻击与反裁剪还原。
//  所有函数仅依赖 CoreGraphics，不依赖 UIKit，可用于 iOS / macOS 与自动化测试。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// 盲水印攻击模拟工具错误域。
FOUNDATION_EXPORT NSErrorDomain const QCBlindWatermarkAttackErrorDomain;

/// 盲水印攻击模拟工具错误码。
typedef NS_ENUM(NSInteger, QCBlindWatermarkAttackErrorCode) {
    QCBlindWatermarkAttackErrorInvalidArgument = 1, ///< 参数（比例、尺寸、区域等）非法。
    QCBlindWatermarkAttackErrorNilImage = 2,        ///< 输入图像为空。
    QCBlindWatermarkAttackErrorImageTooSmall = 3,   ///< 输入图像过小或尺寸超出上限。
    QCBlindWatermarkAttackErrorImageRead = 4,       ///< 像素读取或内存分配失败。
    QCBlindWatermarkAttackErrorImageWrite = 5,      ///< 输出图像创建失败。
};

#pragma mark - 裁剪与缩放

/// 裁剪攻击 + 可选缩放攻击（对应 att.cut_att3 / att.cut_att2）。
/// @param image 输入图像，不能为 NULL。
/// @param normalizedRect 保留区域，使用归一化坐标：x / width、y / height、width / height 均在 0..1，
///                       例如 (0.1, 0.1, 0.4, 0.4) 表示从 (10%, 10%) 到 (50%, 50%)。
/// @param scale 裁剪后的缩放倍数；传 1.0 或小于等于 0 表示不缩放；结果尺寸按四舍五入取整。
/// @param error 参数非法、图像过小或内存失败时写入错误对象。
/// @return 返回新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkAttackCrop(CGImageRef _Nullable image,
                                                                   CGRect normalizedRect,
                                                                   double scale,
                                                                   NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(crop(_:normalizedRect:scale:error:));

/// 按像素矩形裁剪并可选缩放（对应 att.cut_att3 的 loc 像素坐标用法）。
/// @param image 输入图像，不能为 NULL。
/// @param pixelRect 保留区域，原点在左上角，使用像素坐标 (x, y, width, height)。
/// @param scale 裁剪后的缩放倍数；传 1.0 或小于等于 0 表示不缩放。
/// @param error 参数非法、图像过小或内存失败时写入错误对象。
/// @return 返回新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkAttackCropPixels(CGImageRef _Nullable image,
                                                                         CGRect pixelRect,
                                                                         double scale,
                                                                         NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(cropPixels(_:pixelRect:scale:error:));

/// 缩放攻击（对应 att.resize_att）。
/// 注意：与 Python 版 `out_shape=(h, w)` 相反，本接口显式使用 width / height。
/// @param image 输入图像，不能为 NULL。
/// @param width 输出宽度（像素），必须大于 0。
/// @param height 输出高度（像素），必须大于 0。
/// @param error 参数非法、图像过小或内存失败时写入错误对象。
/// @return 返回缩放后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkAttackResize(CGImageRef _Nullable image,
                                                                     NSInteger width,
                                                                     NSInteger height,
                                                                     NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(resize(_:width:height:error:));

#pragma mark - 像素攻击

/// 亮度调整攻击（对应 att.bright_att）。
/// ratio > 1 调亮，ratio < 1 调暗；RGB 同时乘以 ratio，超过 255 截断到 255。
/// @param image 输入图像，不能为 NULL。
/// @param ratio 亮度倍数，必须大于 0。
/// @param error 参数非法或内存失败时写入错误对象。
/// @return 返回亮度调整后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkAttackBright(CGImageRef _Nullable image,
                                                                     double ratio,
                                                                     NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(bright(_:ratio:error:));

/// 遮挡攻击（对应 att.shelter_att）：在图像中随机放置 count 个白色矩形块。
/// @param image 输入图像，不能为 NULL。
/// @param ratio 每个遮挡块的宽、高各占图像宽高的比例，范围 (0, 1)。
/// @param count 遮挡块数量，必须大于 0；原版示例使用 3 或 60。
/// @param seed 随机种子；相同 seed 产生相同的遮挡位置，便于复现测试。
/// @param error 参数非法或内存失败时写入错误对象。
/// @return 返回遮挡后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkAttackShelter(CGImageRef _Nullable image,
                                                                      double ratio,
                                                                      NSInteger count,
                                                                      uint64_t seed,
                                                                      NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(shelter(_:ratio:count:seed:error:));

/// 椒盐攻击（对应 att.salt_pepper_att）：按概率将随机像素置白。
/// 与原版实现保持一致，仅置白（不置黑）；如需黑白双色椒盐可自行设置比例后组合调用。
/// @param image 输入图像，不能为 NULL。
/// @param ratio 每个像素被置白的概率，范围 [0, 1]；0 返回原图副本。
/// @param seed 随机种子；相同 seed 产生相同的噪声位置。
/// @param error 参数非法或内存失败时写入错误对象。
/// @return 返回加噪后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkAttackSaltPepper(CGImageRef _Nullable image,
                                                                         double ratio,
                                                                         uint64_t seed,
                                                                         NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(saltPepper(_:ratio:seed:error:));

/// 旋转攻击（对应 att.rot_att）：绕图像中心旋转，输出尺寸与原图一致，超出区域填黑。
/// 正角度为逆时针方向（与 OpenCV getRotationMatrix2D 一致）；旋转后可用相反角度再次调用还原。
/// @param image 输入图像，不能为 NULL。
/// @param angleDegrees 旋转角度（度）。
/// @param error 参数非法或内存失败时写入错误对象。
/// @return 返回旋转后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkAttackRotate(CGImageRef _Nullable image,
                                                                     double angleDegrees,
                                                                     NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(rotate(_:angleDegrees:error:));

#pragma mark - 裁剪（旧版兼容）

/// 纵向裁剪攻击（对应已弃用的 att.cut_att_height）：保留顶部 ratio 高度的内容。
/// @param image 输入图像，不能为 NULL。
/// @param ratio 保留高度比例，范围 (0, 1]。
/// @param error 参数非法或内存失败时写入错误对象。
/// @return 返回裁剪后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkAttackCutHeight(CGImageRef _Nullable image,
                                                                        double ratio,
                                                                        NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(cutHeight(_:ratio:error:));

/// 横向裁剪攻击（对应已弃用的 att.cut_att_width）：保留左侧 ratio 宽度的内容。
/// @param image 输入图像，不能为 NULL。
/// @param ratio 保留宽度比例，范围 (0, 1]。
/// @param error 参数非法或内存失败时写入错误对象。
/// @return 返回裁剪后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkAttackCutWidth(CGImageRef _Nullable image,
                                                                       double ratio,
                                                                       NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(cutWidth(_:ratio:error:));

/// 截屏攻击（对应已弃用的 att.cut_att）：保留指定归一化区域，区域外填白，再缩放缩小后放大回原尺寸。
/// 不改变输出尺寸；输出可用于后续 recover 裁剪恢复。
/// @param image 输入图像，不能为 NULL。
/// @param normalizedRect 保留区域，使用归一化坐标 (x, y, width, height)，范围 0..1。
/// @param resizeRatio 缩小再还原的缩放比例，默认 0.6；传 1.0 或小于等于 0 表示不缩放。
/// @param error 参数非法或内存失败时写入错误对象。
/// @return 返回截屏攻击后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkAttackCutScreenshot(CGImageRef _Nullable image,
                                                                           CGRect normalizedRect,
                                                                           double resizeRatio,
                                                                           NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(cutScreenshot(_:normalizedRect:resizeRatio:error:));

/// 反裁剪攻击（对应 att.anti_cut_att）：用白色填充右侧/下侧，把裁剪后的图片扩展到原始尺寸。
/// @param image 输入图像，不能为 NULL。
/// @param width 目标宽度（像素），必须不小于输入宽度。
/// @param height 目标高度（像素），必须不小于输入高度。
/// @param error 尺寸非法或内存失败时写入错误对象。
/// @return 返回扩展后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkAttackPadToSize(CGImageRef _Nullable image,
                                                                       NSInteger width,
                                                                       NSInteger height,
                                                                       NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(padToSize(_:width:height:error:));

/// 反裁剪攻击（对应已弃用的 att.anti_cut_att_old）：重复已有内容填满到原始尺寸，而非填白。
/// @param image 输入图像，不能为 NULL。
/// @param width 目标宽度（像素），必须不小于输入宽度。
/// @param height 目标高度（像素），必须不小于输入高度。
/// @param error 尺寸非法或内存失败时写入错误对象。
/// @return 返回平铺扩展后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkAttackTileToSize(CGImageRef _Nullable image,
                                                                        NSInteger width,
                                                                        NSInteger height,
                                                                        NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(tileToSize(_:width:height:error:));

NS_ASSUME_NONNULL_END