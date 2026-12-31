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
#import "QCWatermark.h"
#import "QCBlindWatermark.h"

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
    QCBlindWatermarkRecoveryErrorTimeout = 7,         ///< 恢复操作超过指定超时时间。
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

/// 对经过裁剪（可叠加缩放）的模板图片执行恢复并直接提取水印。
/// 内部按双线性、双三次、Lanczos3 重采样核及 ±0.25 像素亚像素相位生成最多 15 个候选恢复图，
/// 每个候选屏蔽跨裁剪边界的残缺 8×8 分块并提取底层软投票，在第 1、9、15 个候选后逐批融合投票，
/// 统一执行核心重复帧 Reed-Solomon 解码；核心重复帧未命中时回退标准裁剪恢复 + 通用提取以兼容旧帧格式。
/// 该接口用于改善“裁剪后再缩放”使 4×4 DWT 分块相位偏移、单次恢复投票可靠性不足的问题。
/// 建议裁剪后保留区域不少于原图约 50%；实测 70% 区域裁剪叠加 0.9..0.75 倍缩放可恢复，0.7 倍及以下可能因信息量不足失败。
/// @param templateImage 裁剪 / 缩放后的模板图片，不能为 NULL。
/// @param cropRect 模板在原图中的位置，原点左上角，像素坐标 (x1, y1, x2, y2)。
/// @param originalSize 原始图片尺寸（像素），宽高必须大于 0。
/// @param error 参数非法、内存失败或未检测到有效水印时写入错误对象；成功时可传 NULL。
/// @return 提取成功返回 QCWatermarkResult；失败返回 nil。
FOUNDATION_EXPORT QCWatermarkResult *_Nullable QCBlindWatermarkExtractCropTemplate(
    CGImageRef _Nullable templateImage,
    CGRect cropRect,
    CGSize originalSize,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extractCropTemplate(_:cropRect:originalSize:error:));

/// 透视恢复使用的四角坐标（按原图左上、右上、左下、右下顺序），坐标系原点为图片左上角。
typedef struct {
    /// 原图左上角在待恢复图片中的位置。
    CGPoint topLeft;
    /// 原图右上角在待恢复图片中的位置。
    CGPoint topRight;
    /// 原图左下角在待恢复图片中的位置。
    CGPoint bottomLeft;
    /// 原图右下角在待恢复图片中的位置。
    CGPoint bottomRight;
} QCBlindWatermarkQuad;

/// 按已知透视四角恢复图片（逆单应性变换），把透视变形后的画面拉回原始矩形尺寸。
/// 输出画布尺寸一般为原始未变形尺寸；四个角点需能构成凸四边形，输出画布外的像素填充纯黑，
/// 恢复后可直接传给 QCWatermarkExtract；若需配合透视角点自动检测，可先在业务侧定位边框后传入角点。
/// @param image 经过透视变形的输入图片，不能为 NULL。
/// @param corners 原图四角在输入图片中的像素坐标（左上、右上、左下、右下），按图片左上角为原点。
/// @param outputSize 恢复后的输出尺寸（通常为原图宽高）；宽高需大于 0 且在 1..16384 内。
/// @param error 参数非法、图像过大或内存失败时写入错误对象。
/// @return 返回恢复后的 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkRecoverPerspective(
    CGImageRef _Nullable image,
    QCBlindWatermarkQuad corners,
    CGSize outputSize,
    NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(recoverPerspective(image:corners:outputSize:error:));

/// 按已知旋转角恢复图片（逆旋转 + 双线性重采样），用于旋转攻击后的水印几何回正。
/// 输出画布尺寸可与原图一致；旋转中心取输出画布中心，参数 angleDegrees 为需要把当前画面逆时针旋转的角度
/// （例如攻击时顺时针旋转 45°，传入 45；攻击时使用 OpenCV 正角度逆时针旋转 45°，则传入 -45）。
/// 回正后可直接传给 QCWatermarkExtract；由于旋转攻击本身经过一次重采样，回正后的水印强度会低于无损旋转。
/// @param image 经过旋转的输入图片，不能为 NULL。
/// @param angleDegrees 逆时针校正角度（度），范围 -360..360，超出范围按 360 取模。
/// @param outputSize 恢复后的输出尺寸（通常为原图宽高）；宽高需大于 0 且在 1..16384 内。
/// @param error 参数非法、图像过大或内存失败时写入错误对象。
/// @return 返回恢复后的 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkRecoverRotation(
    CGImageRef _Nullable image,
    double angleDegrees,
    CGSize outputSize,
    NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(recoverRotation(image:angleDegrees:outputSize:error:));

/// 自动搜索旋转角度并恢复图片，适用于高鲁棒核心重复帧（固定 2040 bit 全图重复投票）经旋转攻击后的水印回正。
/// 先检查 0°/90°/180°/270° 无损旋转快速通道；均未命中时在 -180°..180° 全角度范围按 5° 粗扫（离 0° 由近到远），
/// 以底层软投票置信度选择候选角度并依次按 1°、0.25° 细化，命中核心帧 Reed-Solomon 校验即提前返回。
/// 返回图片可直接传给 QCWatermarkExtract 复核；若只需判断能否恢复，可检查返回值非 NULL 且 outAngleDegrees 被赋值。
/// @param image 经过旋转的输入图片，不能为 NULL。
/// @param outputSize 恢复后的输出尺寸（通常为原图宽高）；宽高需大于 0 且在 1..16384 内。
/// @param outAngleDegrees 可选输出参数；成功时写入把输入回正所需的逆时针角度（与 QCBlindWatermarkRecoverRotation 的 angleDegrees 语义一致，归一化到 (-180°, 180°]）。
/// @param error 参数非法、图像过大、内存失败或未搜索到有效水印时写入错误对象；成功时可传 NULL。
/// @return 返回恢复后的 CGImageRef（调用方负责 CGImageRelease）；未命中返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkRecoverRotationAuto(
    CGImageRef _Nullable image,
    CGSize outputSize,
    double *_Nullable outAngleDegrees,
    NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(recoverRotationAuto(image:outputSize:angle:error:));

/// 自动检测截屏留白 / 透视边框并恢复图片，适用于核心重复帧经截屏缩小还原或轻微透视变形后的自动回正。
/// 先判定输入是否已可直接提取；否则根据四边背景色（白边或黑边）检测内容边界/四边形，
/// 对轴对齐截屏边框优先尝试多候选裁剪融合，对非轴对齐透视四边形执行逆单应性透视恢复；
/// 恢复结果可直接传给 QCWatermarkExtract 复核。
/// 依赖内容与背景存在可分辨的边界；无边框纯色/复杂背景或内容与背景同色区域可能检测失败。
/// @param image 经过截屏留白或透视变形的输入图片，不能为 NULL。
/// @param outputSize 恢复后的输出尺寸（通常为原图宽高）；宽高需大于 0 且在 1..16384 内。
/// @param outCorners 可选输出参数；成功时写入检测到的内容四角坐标（原图左上、右上、左下、右下），原点为输入图片左上角。
/// @param error 参数非法、图像过大、内存失败、未检测到有效内容边框或恢复后未检测到水印时写入错误对象。
/// @return 返回恢复后的 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkRecoverPerspectiveAuto(
    CGImageRef _Nullable image,
    CGSize outputSize,
    QCBlindWatermarkQuad *_Nullable outCorners,
    NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(recoverPerspectiveAuto(image:outputSize:corners:error:));

/// 无原图自动裁剪恢复核心重复帧水印：不需要原始参考图，返回解码后的水印结果。
/// 依次尝试：原图直接提取 → 自动检测白色/黑色留白或截图边框并恢复提取 →
/// 对无边框裁剪图按 8×8 分块相位（64 种 padding 偏移）、原图分块列数与起始分块行列候选重建 2040 bit 核心重复帧投票，
/// 利用固定头部（magic / version / 长度）快速筛选候选后执行 Reed-Solomon 解码。
/// 适用于高鲁棒核心重复帧（59..120 字节载荷、图片分块数 ≥ 2041）的截屏留白、透视边框与纯裁剪（未缩放）攻击；
/// 自动搜索原图宽高不超过裁剪图 2 倍的场景（按 1.5×、2.0× 两阶段扩大范围），耗时随搜索范围增长，建议在后台队列调用；
/// 裁剪后又被任意缩放、原图尺寸超过裁剪图 2 倍，或载荷为旧版固定帧/扩展自由帧时，
/// 仍建议保留原图并使用 EstimateCropParameters / RecoverCrop。
/// @param image 经过裁剪、截屏留白或透视变形的图片，不能为 NULL。
/// @param error 参数非法、图像过大、未检测到有效水印时写入错误对象；成功时可为 NULL。
/// @return 命中返回水印结果；未命中返回 nil（错误信息写入 error）。
FOUNDATION_EXPORT QCWatermarkResult *_Nullable QCBlindWatermarkExtractCropAuto(
    CGImageRef _Nullable image,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extractCropAuto(image:error:));

/// 带超时的无原图自动裁剪恢复核心重复帧水印。
/// 与 QCBlindWatermarkExtractCropAuto 执行同一套恢复流程（直接提取 → 自动透视/边框 → 64 相位无原图裁剪搜索），
/// 但允许调用方限制搜索耗时；会在直接提取/边框检测等阶段边界以及分块相位、候选循环中检查超时并尽快停止，
/// 不会强行中断正在执行的一次性图像提取或边框检测。
/// @param image 经过裁剪、截屏留白或透视变形的图片，不能为 NULL。
/// @param timeoutSeconds 最大耗时秒数；小于等于 0 表示不限制，行为与 QCBlindWatermarkExtractCropAuto 一致。
/// @param error 参数非法、图像过大、未检测到有效水印或超时写入错误对象；成功时可为 NULL。
/// @return 命中返回水印结果；未命中或超时返回 nil（错误信息写入 error，超时错误码为 QCBlindWatermarkRecoveryErrorTimeout）。
FOUNDATION_EXPORT QCWatermarkResult *_Nullable QCBlindWatermarkExtractCropAutoWithTimeout(
    CGImageRef _Nullable image,
    NSTimeInterval timeoutSeconds,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extractCropAuto(image:timeoutSeconds:error:));

/// 可容忍 90° 倍数整图旋转的无原图自动裁剪恢复（核心重复帧水印）。
/// 恢复阶段与 QCBlindWatermarkExtractCropAuto 一致（直接提取 → 自动透视/边框 → 64 相位无原图裁剪搜索），
/// 额外同时枚举 0°/90°/180°/270° 四种无损整图旋转方向，适用于先裁剪、后把整张图片旋转 90°/180°/270°
/// （宽高互换但不重采样）的攻击；四种方向与各自 64 相位交错并行搜索，任一命中即取消其余任务。
/// 相比普通自动裁剪恢复耗时会增加，且仅支持 90° 倍数的无损整图旋转；任意小角度旋转或裁剪后再缩放仍建议使用
/// QCBlindWatermarkRecoverRotationAuto / QCBlindWatermarkExtractCropTemplate 或保留原图恢复。
/// @param image 经过裁剪并可能叠加 90° 倍数无损旋转的图片，不能为 NULL。
/// @param error 参数非法、图像过大或未检测到有效水印时写入错误对象；成功时可为 NULL。
/// @return 命中返回水印结果；未命中返回 nil（错误信息写入 error）。
FOUNDATION_EXPORT QCWatermarkResult *_Nullable QCBlindWatermarkExtractCropAutoRotationAware(
    CGImageRef _Nullable image,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extractCropAutoRotationAware(image:error:));

/// 带超时的可容忍 90° 倍数整图旋转的无原图自动裁剪恢复（核心重复帧水印）。
/// 与 QCBlindWatermarkExtractCropAutoRotationAware 执行同一套搜索流程，但允许调用方限制总耗时；
/// 会在阶段边界、分块相位、旋转方向与候选循环中检查超时并尽快停止。
/// @param image 经过裁剪并可能叠加 90° 倍数无损旋转的图片，不能为 NULL。
/// @param timeoutSeconds 最大耗时秒数；小于等于 0 表示不限制。
/// @param error 参数非法、图像过大、未检测到有效水印或超时写入错误对象；成功时可为 NULL。
/// @return 命中返回水印结果；未命中或超时返回 nil（错误信息写入 error，超时错误码为 QCBlindWatermarkRecoveryErrorTimeout）。
FOUNDATION_EXPORT QCWatermarkResult *_Nullable QCBlindWatermarkExtractCropAutoRotationAwareWithTimeout(
    CGImageRef _Nullable image,
    NSTimeInterval timeoutSeconds,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extractCropAutoRotationAware(image:timeoutSeconds:error:));

#pragma mark - 缩放 + 旋转联合搜索（无原图，固定帧水印）

/// 几何攻击参数估计结果（无原图缩放/旋转联合搜索）。
typedef struct {
    int width;              ///< 还原后的原图宽度（像素）。
    int height;             ///< 还原后的原图高度（像素）。
    double rotationDegrees; ///< 逆时针旋转角度（度）；0 表示未检测到旋转或无需旋转。
    int quarterTurns;       ///< 顺时针 90° 的整数倍旋转次数（0..3）。
    double score;           ///< 横带打分（t 统计量），越大越可信。
} QCBlindWatermarkGeometry;

/// 无原图估计图片受到的缩放/旋转攻击参数（固定帧水印：载荷不超过 58 字节）。
/// 先用紧邻中心的横带对（还原宽度, 90° 次数）做快速打分（宽度容差 -1..+2 像素、步长 3，常见宽度与常见比例优先），
/// 再对高分候选按宽度升序做全图验证（放大整数倍的候选也会得高分，最小宽度才是真实原图）；
/// 旋转角优先从纯色填充角的四条边界拟合（至少三条一致才采纳），没有填充角时按未旋转处理。
/// 适用：压缩软件缩放（如 0.75×、1.5×）、带纯色填充角的小角度旋转、两者叠加、90° 整转 + 缩放。
/// 不适用：扩展帧水印（载荷超过 58 字节，任何重采样后均无法恢复）、边角被裁掉的无填充角小角度旋转。
/// @param image 经过缩放或旋转的图片，不能为 NULL。
/// @param timeoutSeconds 最大耗时秒数；小于等于 0 表示不限制（可能耗时数分钟）。
/// @param allowUpscale 是否允许把图放大还原（图片被压缩缩小时需要）。
/// @param outGeometry 接收估计结果，不能为 NULL。
/// @param error 参数非法、图像为空/过大、未检测到有效水印或超时写入错误对象；成功时可为 NULL。
/// @return 命中返回 YES 并填充 outGeometry；未命中或超时返回 NO（错误信息写入 error，超时错误码为 QCBlindWatermarkRecoveryErrorTimeout）。
FOUNDATION_EXPORT BOOL QCBlindWatermarkEstimateGeometry(
    CGImageRef _Nullable image,
    NSTimeInterval timeoutSeconds,
    BOOL allowUpscale,
    QCBlindWatermarkGeometry *outGeometry,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(estimateGeometry(image:timeoutSeconds:allowUpscale:outGeometry:error:));

/// 按估计出的几何参数还原图片（与搜索时的候选构造完全一致，便于宿主查看或保存恢复结果）。
/// @param image 原始输入图片，不能为 NULL。
/// @param geometry 由 QCBlindWatermarkEstimateGeometry 得到的几何参数。
/// @param error 参数非法、图像为空/过大或输出创建失败写入错误对象；成功时可为 NULL。
/// @return 返回还原后的图片（调用方 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkApplyGeometry(
    CGImageRef _Nullable image,
    QCBlindWatermarkGeometry geometry,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(applyGeometry(image:geometry:error:));

/// 无原图从缩放/旋转攻击后的图片直接提取固定帧水印（先估计几何参数，再按参数还原并解码）。
/// 适用范围与限制同 QCBlindWatermarkEstimateGeometry。
/// @param image 经过缩放或旋转的图片，不能为 NULL。
/// @param timeoutSeconds 最大耗时秒数；小于等于 0 表示不限制。
/// @param error 参数非法、图像为空/过大、未检测到有效水印或超时写入错误对象；成功时可为 NULL。
/// @return 命中返回水印结果；未命中或超时返回 nil（错误信息写入 error）。
FOUNDATION_EXPORT QCWatermarkResult *_Nullable QCBlindWatermarkExtractGeometryAuto(
    CGImageRef _Nullable image,
    NSTimeInterval timeoutSeconds,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extractGeometryAuto(image:timeoutSeconds:error:));

/// 参考图驱动的自动配准选项（P1，enabled 默认 NO，显式开启才执行）。
typedef struct {
    BOOL enabled;                 ///< 开关，默认 NO。
    int maxSide;                  ///< 粗配准工作图最长边，默认 192（移动端降低粗配准分辨率，再由全分辨率残差精修保证精度）。
    int tile;                     ///< 粗配准工作瓦片边长，默认 48。
    int stride;                   ///< 粗配准瓦片步长，默认 24。
    int maxTiles;                 ///< 粗配准最大瓦片数，默认 12。
    double tileMinStd;            ///< 瓦片纹理标准差阈值，默认 6.0。
    double tileNccThreshold;      ///< 瓦片 NCC 阈值，默认 0.40。
    double ransacThreshold;       ///< RANSAC 内外点重投影阈值（工作像素），默认 2.5。
    int ransacIterations;         ///< RANSAC 最大迭代次数，默认 300。
    int minInliers;               ///< 最少内点数，默认 6。
    double timeBudget;            ///< 粗配准时间预算（秒），默认 6.0；<= 0 表示不限制。
    unsigned int seed;            ///< RANSAC 随机种子，默认 0（固定可复现）。
    BOOL refine;                  ///< 是否做全分辨率残差匹配精修，默认 YES。
    int refineTile;               ///< 精修瓦片边长，默认 64。
    int refineStride;             ///< 精修瓦片步长，默认 48。
    int refineMargin;             ///< 精修局部搜索边距，默认 12。
    int refineMaxTiles;           ///< 精修最大瓦片数，默认 24。
    double refineNccThreshold;    ///< 精修 NCC 阈值，默认 0.5。
    int refineIterations;         ///< 精修迭代次数，默认 2。
} QCBlindWatermarkRegistrationOptions;

/// 默认的参考图配准选项（enabled = NO）。
FOUNDATION_EXPORT QCBlindWatermarkRegistrationOptions QCBlindWatermarkRegistrationOptionsDefault(void);

/// 参考图驱动自动配准 + 透视恢复（P1，clean-room 实现）。
/// 对参考图与输入图分别做多角度分块 NCC 匹配 + RANSAC 单应矩阵估计，并用全分辨率残差匹配精修，
/// 最终把输入图逆透视重采样回参考图尺寸。输入图与参考图需存在可匹配的纹理区域；
/// 平坦/纯色参考图可能无法匹配。opts.enabled 默认 NO，关闭时返回 NULL 且 error = nil。
/// @param image 待恢复的输入图片（透视/斜拍/旋转等形变），不能为 NULL。
/// @param reference 参考原图（通常为嵌入水印后的原图），不能为 NULL。
/// @param opts 配准选项；传 NULL 使用默认选项（enabled = NO）。
/// @param error 参数非法、图像读取失败或内存不足时写入错误对象；未命中配准返回 NULL 且 error = nil。
/// @return 恢复后的参考尺寸图像（调用方 CGImageRelease）；未开启/未命中返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkRegisterToReference(
    CGImageRef _Nullable image,
    CGImageRef _Nullable reference,
    const QCBlindWatermarkRegistrationOptions *_Nullable opts,
    NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(registerToReference(image:reference:options:error:));

/// 参考图自动配准 + 透视恢复 + 水印提取（P1，默认关闭）。
/// opts.enabled 为 NO（或传 NULL）时直接返回 nil，且 error = nil；
/// 开启后先自动配准回参考尺寸，再用 QCBlindWatermarkExtract 提取固定帧水印。
/// @param image 待恢复的输入图片，不能为 NULL。
/// @param reference 参考原图，不能为 NULL。
/// @param opts 配准选项；传 NULL 或 enabled=NO 时直接返回 nil。
/// @param error 恢复后的图像未检测到水印或参数非法时写入错误对象；成功时可传 NULL。
/// @return 命中返回水印结果；未启用/未命中返回 nil。
FOUNDATION_EXPORT QCBlindWatermarkResult *_Nullable QCBlindWatermarkRecoverWithReference(
    CGImageRef _Nullable image,
    CGImageRef _Nullable reference,
    const QCBlindWatermarkRegistrationOptions *_Nullable opts,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(recoverWithReference(image:reference:options:error:));

NS_ASSUME_NONNULL_END