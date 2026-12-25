//
//  QCBlindWatermarkRecovery.h
//  QcoreScanKit
//
//  盲水印裁剪攻击恢复（对应 blind_watermark/recover.py 的 estimate_crop_parameters / recover_crop）：
//  1. 通过归一化互相关（TM_CCOEFF_NORMED）在原始图片中搜索被裁剪模板的位置与缩放倍数；
//  2. 把裁剪后的模板按估计位置缩放并贴回原尺寸黑色画布，恢复频域分块相位后重新提取水印。
//  搜索采用「粗分辨率多尺度扫描 -> 中分辨率局部细化 -> 原分辨率局部像素级细化」三级策略，
//  默认沿用原版 0.5..2.0 的缩放范围与最多 200 个搜索档位，同时兼顾移动端耗时。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// 盲水印裁剪恢复错误域。
FOUNDATION_EXPORT NSErrorDomain const QCBlindWatermarkRecoveryErrorDomain;

/// 盲水印裁剪恢复错误码。
typedef NS_ENUM(NSInteger, QCBlindWatermarkRecoveryErrorCode) {
    QCBlindWatermarkRecoveryErrorInvalidArgument = 1, ///< 缩放范围、搜索档位、裁剪矩形等参数非法。
    QCBlindWatermarkRecoveryErrorNilImage = 2,        ///< 输入图像为空。
    QCBlindWatermarkRecoveryErrorImageTooSmall = 3,   ///< 图像尺寸非法或超出上限。
    QCBlindWatermarkRecoveryErrorImageRead = 4,       ///< 像素读取或内存分配失败。
    QCBlindWatermarkRecoveryErrorImageWrite = 5,      ///< 输出图像创建失败。
    QCBlindWatermarkRecoveryErrorNotMatched = 6,      ///< 未找到有效匹配位置。
};

/// 裁剪参数估计选项（对应 recover.estimate_crop_parameters 的 scale / search_num）。
typedef struct {
    /// 最小缩放倍数，默认 0.5；表示模板相对原图可被缩小的下限。
    double minScale;
    /// 最大缩放倍数，默认 2.0；实际搜索上限还会被原图与模板的宽高比限制。
    double maxScale;
    /// 搜索档位上限，默认 200（与原版 search_num 一致）；内部粗扫最多取 60 档并做三级细化。
    NSUInteger searchCount;
} QCBlindWatermarkCropSearchOptions;

/// 默认裁剪搜索选项：minScale = 0.5、maxScale = 2.0、searchCount = 200。
/// @return 返回初始化后的选项结构体。
FOUNDATION_EXPORT QCBlindWatermarkCropSearchOptions QCBlindWatermarkCropSearchOptionsDefault(void);

/// 裁剪参数估计结果（对应 estimate_crop_parameters 的返回值）。
@interface QCBlindWatermarkCropMatch : NSObject

/// 推测模板在原图中的裁剪区域，原点左上角，像素坐标 (x1, y1, x2, y2)。
/// 可直接传给 QCBlindWatermarkRecoverCrop 进行恢复。
@property (nonatomic, readonly) CGRect cropRect;

/// 原始图片尺寸（像素）。
@property (nonatomic, readonly) CGSize originalSize;

/// 归一化互相关系数（TM_CCOEFF_NORMED），范围约 -1..1；越接近 1 越可信。
@property (nonatomic, readonly) double score;

/// 模板相对原图的缩放倍数（scale_infer）；若攻击时缩小为 0.7，则此值约为 1 / 0.7。
@property (nonatomic, readonly) double scale;

/// 转为字典表示，便于日志与跨进程传输。
/// @return 返回包含 x1、y1、x2、y2、original_width、original_height、score、scale 的字典。
- (NSDictionary<NSString *, id> *)jsonDictionary;

@end

/// 估计裁剪区域与缩放倍数（对应 recover.estimate_crop_parameters）。
/// @param originalImage 原始未裁剪的图片，不能为 NULL（通常为嵌入水印后的原图）。
/// @param templateImage 经过裁剪 / 缩放 / 截屏攻击后的模板图片，不能为 NULL。
/// @param opts 搜索选项；传 NULL 使用默认选项（0.5..2.0、searchCount = 200）。
/// @param error 参数非法、图像过小或未匹配时写入错误对象。
/// @return 成功返回匹配结果；失败返回 nil。
FOUNDATION_EXPORT QCBlindWatermarkCropMatch *_Nullable QCBlindWatermarkEstimateCropParameters(
    CGImageRef _Nullable originalImage,
    CGImageRef _Nullable templateImage,
    const QCBlindWatermarkCropSearchOptions *_Nullable opts,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(estimateCropParameters(original:template:options:error:));

/// 按已知或估计的裁剪位置恢复图片（对应 recover.recover_crop）。
/// 将模板图片缩放后贴回原尺寸的黑色画布，使水印 4×4 DWT 分块回到原始相位，随后可重新提取水印。
/// @param templateImage 裁剪 / 缩放后的模板图片，不能为 NULL。
/// @param cropRect 模板在原图中的位置，原点左上角，像素坐标 (x1, y1, x2, y2)。
/// @param originalSize 原始图片尺寸（像素），宽高必须大于 0。
/// @param error 参数非法或内存失败时写入错误对象。
/// @return 返回恢复后的 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkRecoverCrop(
    CGImageRef _Nullable templateImage,
    CGRect cropRect,
    CGSize originalSize,
    NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(recoverCrop(template:cropRect:originalSize:error:));

NS_ASSUME_NONNULL_END