//
//  QCQRCodec.h
//  QcoreScanKit
//
//  二维码图片编解码公开 API：内存图片数据解码、CGImage/PNG 码图生成。
//  当前支持的唯一码制为 QR Code（Model 2，ISO/IEC 18004）。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "QCQR.h"

NS_ASSUME_NONNULL_BEGIN

/// 生成二维码时使用的纠错等级，对应 ISO/IEC 18004 的 L/M/Q/H。
typedef NS_ENUM(NSInteger, QCQRErrorCorrectionLevel) {
    /// 约 7% 纠错能力。
    QCQRErrorCorrectionLevelL = 0,
    /// 约 15% 纠错能力（默认）。
    QCQRErrorCorrectionLevelM = 1,
    /// 约 25% 纠错能力。
    QCQRErrorCorrectionLevelQ = 2,
    /// 约 30% 纠错能力。
    QCQRErrorCorrectionLevelH = 3,
};

/// 二维码图片生成样式，对应参考工程 ZXingGenerator 的 6 种花式二维码外观。
/// 除经典样式外，其余样式都会自动使用 H 级纠错，并要求传入 Logo 图片（`logoImage` 不能为 NULL）。
typedef NS_ENUM(NSInteger, QCQRImageStyle) {
    /// 样式 1：标准黑白二维码，保持与 QCQRCreateImage 完全一致的输出（默认）。
    QCQRImageStyleClassic = 0,
    /// 样式 2：保留白色背景，所有黑色模块用 Logo 图片对应位置的像素填充（H 级纠错）。
    QCQRImageStyleLogoModules = 1,
    /// 样式 3：黑色模块统一为红色（#F92736），白色区域用 40% 透明度的 Logo 图片叠在白底上作为底纹（H 级纠错）。
    QCQRImageStyleRedWithLogoBackground = 2,
    /// 样式 4：黑色模块按像素逐个交替填充纯黑与 Logo 图片像素，白色保持纯白（H 级纠错）。
    QCQRImageStyleAlternatingLogoModules = 3,
    /// 样式 5：黑色模块统一为青绿色（#37B19E），中心 20% 区域直接叠加 Logo 图片（H 级纠错）。
    QCQRImageStyleTealWithCenterLogo = 4,
    /// 样式 6：黑色模块为深灰（#111111），左上/右上/左下三个定位角区域为红色（#F92736），中心 20% 区域叠加 Logo 图片（H 级纠错）。
    QCQRImageStyleCornerAccentWithCenterLogo = 5,
};

/// 二维码图片生成选项。
typedef struct {
    /// 纠错等级，默认 M。
    QCQRErrorCorrectionLevel errorCorrectionLevel;
    /// 强制指定 QR 版本 1..40；为 0 时自动选择能容纳内容的最小版本（默认 0）。
    int version;
    /// 四周白色静区宽度（模块数），默认 4；允许范围 0..64。
    int quietZone;
    /// 目标输出边长（像素），默认 300；实际输出为正方形，允许范围 1..8192。
    /// 每模块按整数像素放大，内容居中于白色画布；若边长小于模块总数则按每模块 1 像素输出。
    int pixelSize;
    /// 自动选择版本时的最小版本 1..40；0 表示 1（默认）。仅在 version == 0 时生效。
    int minVersion;
    /// 自动选择版本时的最大版本 1..40；0 表示 40（默认）。仅在 version == 0 时生效。
    int maxVersion;
    /// 掩码模式：-1 表示自动评估全部 8 种掩码并选择罚分最低者（默认）；0..7 表示强制使用指定掩码。
    int maskPattern;
    /// 是否在版本不变的前提下自动提升纠错等级（L→M→Q→H 逐级尝试），默认 NO。
    BOOL boostErrorCorrection;
} QCQRGenerateOptions;

/// 默认生成选项：纠错等级 M、版本自动、静区 4 模块、输出边长 300 像素。
/// @return 返回初始化后的选项结构体。
FOUNDATION_EXPORT QCQRGenerateOptions QCQRGenerateOptionsDefault(void);

#pragma mark - 图片解码 API

/// 从内存图片数据（PNG / JPEG / GIF 等 ImageIO 支持格式）检测并解码第一个可读二维码。
/// 支持按 JPEG EXIF Orientation 自动校正方向。
/// 当前唯一支持的码制为 QR Code；不返回一维条码或其他二维码。
/// @param data 图片文件数据（如 PNG/JPEG 文件内容）。
/// @param opts 检测与解码选项；可为 NULL，此时按单码模式并限制返回 1 个结果。
/// @param error 解码失败时写入错误对象：图片无法读取时为 QCoreErrorImageRead，未找到二维码时为 QCoreErrorNotFound。
/// @return 第一个成功解码的结果；失败返回 nil。
FOUNDATION_EXPORT QCQRResult *_Nullable QCQRDecodeData(NSData *data,
                                                       const QCQROptions *_Nullable opts,
                                                       NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeData(_:options:error:));

/// 从内存图片数据检测并解码全部二维码。
/// 支持按 JPEG EXIF Orientation 自动校正方向。
/// 当前唯一支持的码制为 QR Code；不返回一维条码或其他二维码。
/// @param data 图片文件数据（如 PNG/JPEG 文件内容）。
/// @param opts 检测与解码选项；可为 NULL，此时使用默认多码选项。
/// @param error 图片无法读取时写入 QCoreErrorImageRead；未找到时返回空数组且不写入错误。
/// @return 解码结果数组；无结果时为空数组，图片读取失败时返回 nil。
FOUNDATION_EXPORT NSArray<QCQRResult *> *_Nullable QCQRDecodeAllData(NSData *data,
                                                                    const QCQROptions *_Nullable opts,
                                                                    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeAllData(_:options:error:));

#pragma mark - 可配置二维码样式 API

/// RGBA 颜色，各分量范围 0...1。
typedef struct {
    CGFloat red;
    CGFloat green;
    CGFloat blue;
    CGFloat alpha;
} QCQRColor;

/// 返回指定 RGBA 分量的颜色。
FOUNDATION_EXPORT QCQRColor QCQRColorMake(CGFloat red, CGFloat green, CGFloat blue, CGFloat alpha)
    NS_SWIFT_NAME(init(red:green:blue:alpha:));

/// 二维码数据码点形状（14 种样式，另保留 rounded/bar 兼容别名）。
typedef NS_ENUM(NSInteger, QCQRModuleShape) {
    /// 方形 / 普通（默认）。
    QCQRModuleShapeSquare = 0,
    /// 圆角方形（兼容旧样式）。
    QCQRModuleShapeRounded = 1,
    /// 大圆点。
    QCQRModuleShapeCircle = 2,
    /// 菱形。
    QCQRModuleShapeDiamond = 3,
    /// 粗星形。
    QCQRModuleShapeStar = 4,
    /// 横向胶囊条（按行合并连续深色模块，兼容旧样式）。
    QCQRModuleShapeBar = 5,
    /// 液化（相邻模块粘连的随机圆角块）。
    QCQRModuleShapeLiquid = 6,
    /// 圆液化（相邻模块粘连的圆点）。
    QCQRModuleShapeLiquidRound = 7,
    /// 条纹（横竖交替的胶囊条）。
    QCQRModuleShapeStripe = 8,
    /// 横条纹。
    QCQRModuleShapeHStripe = 9,
    /// 竖条纹。
    QCQRModuleShapeVStripe = 10,
    /// 瓷砖（小圆角方块）。
    QCQRModuleShapeTile = 11,
    /// 小圆点。
    QCQRModuleShapeDotSmall = 12,
    /// 细星形。
    QCQRModuleShapeStarThin = 13,
    /// 网格（小方块加细连接条）。
    QCQRModuleShapeGrid = 14,
    /// 小方点。
    QCQRModuleShapeDotSquare = 15,
};

/// 二维码定位码眼（外框 / 内点）形状（13 种样式，另保留基础形状）。
typedef NS_ENUM(NSInteger, QCQREyeShape) {
    /// 方形（默认）。
    QCQREyeShapeSquare = 0,
    /// 圆角方形。
    QCQREyeShapeRounded = 1,
    /// 圆形。
    QCQREyeShapeCircle = 2,
    /// 菱形。
    QCQREyeShapeDiamond = 3,
    /// 粗圆角。
    QCQREyeShapeRoundedBold = 4,
    /// 中圆角。
    QCQREyeShapeRoundedMedium = 5,
    /// 细圆角。
    QCQREyeShapeRoundedThin = 6,
    /// 粗圆形。
    QCQREyeShapeCircleBold = 7,
    /// 细圆形。
    QCQREyeShapeCircleThin = 8,
    /// 星形。
    QCQREyeShapeStar = 9,
    /// 气泡（右下小圆角的圆角方形）。
    QCQREyeShapeBubble = 10,
    /// 眼睛（横向透镜形）。
    QCQREyeShapeEye = 11,
    /// 单圆角（仅左上圆角）。
    QCQREyeShapeSingleRounded = 12,
    /// 四码眼（大小方框组合）。
    QCQREyeShapeFourEye = 13,
};

/// 二维码颜色填充模式。
typedef NS_ENUM(NSInteger, QCQRColorFillMode) {
    /// 纯色。
    QCQRColorFillModeSolid = 0,
    /// 线性渐变。
    QCQRColorFillModeLinearGradient = 1,
    /// 前景图 / 内置图案填充。
    QCQRColorFillModeImage = 2,
    /// 径向渐变（中心 → 边缘）。
    QCQRColorFillModeRadialGradient = 3,
};

/// 二维码颜色填充配置。
typedef struct {
    /// 填充模式。
    QCQRColorFillMode mode;
    /// 起始颜色（纯色模式仅使用该颜色；前景图模式的回退颜色）。
    QCQRColor startColor;
    /// 结束颜色（渐变模式使用；径向渐变时为边缘颜色）。
    QCQRColor endColor;
    /// 渐变角度（度）：0 为左→右，90 为上→下。
    CGFloat angle;
    /// 内置前景图下标（0...13）；-1 表示未选择内置图案（使用自定义前景图或回退色）。
    NSInteger patternIndex;
} QCQRColorFill;

/// 创建纯色填充。
FOUNDATION_EXPORT QCQRColorFill QCQRColorFillSolid(QCQRColor color);

/// 创建线性渐变填充。
FOUNDATION_EXPORT QCQRColorFill QCQRColorFillGradient(QCQRColor startColor,
                                                        QCQRColor endColor,
                                                        CGFloat angle);

/// 创建径向渐变填充（中心为 startColor，边缘为 endColor）。
FOUNDATION_EXPORT QCQRColorFill QCQRColorFillRadialGradient(QCQRColor centerColor,
                                                              QCQRColor edgeColor);

/// 创建内置前景图填充并指定回退颜色；patternIndex 取 0...13。
FOUNDATION_EXPORT QCQRColorFill QCQRColorFillImage(NSInteger patternIndex,
                                                     QCQRColor fallbackColor);

/// 中心 Logo 形状。
typedef NS_ENUM(NSInteger, QCQRLogoShape) {
    /// 保持原图方形。
    QCQRLogoShapeOriginal = 0,
    /// 圆角方形。
    QCQRLogoShapeRounded = 1,
    /// 圆形。
    QCQRLogoShapeCircle = 2,
};

/// 可配置二维码样式（对应 Python `QRCodeStyle` 与 Demo 样式编辑器）。
typedef struct {
    /// 数据码点形状。
    QCQRModuleShape moduleShape;
    /// 码眼外框形状。
    QCQREyeShape eyeFrameShape;
    /// 码眼内点形状。
    QCQREyeShape eyeBallShape;
    /// 码点填充（纯色或渐变）。
    QCQRColorFill dotFill;
    /// 是否启用独立的码眼外框 / 内点颜色（NO 时跟随码点填充）。
    BOOL customEyeColors;
    /// 码眼外框填充。
    QCQRColorFill eyeFrameFill;
    /// 码眼内点填充。
    QCQRColorFill eyeBallFill;
    /// 背景填充。
    QCQRColorFill backgroundFill;
    /// Logo 形状。
    QCQRLogoShape logoShape;
    /// Logo 占整张图片边长的比例（0.06...0.35，默认 0.22）。
    CGFloat logoScale;
    /// Logo 留白占 Logo 区域的比例（0...0.25，默认 0.06）。
    CGFloat logoPadding;
    /// Logo 圆角占 Logo 短边的比例（0...0.5，默认 0.42；0 为直角，0.5 接近圆形），仅 logoShape 为圆角时生效。
    CGFloat logoCornerRadius;
    /// Logo 底色。
    QCQRColor logoBackgroundColor;
} QCQRCodeStyle;

/// 默认样式：方形黑色码点、白色背景、圆角 Logo 白底。
FOUNDATION_EXPORT QCQRCodeStyle QCQRCodeStyleDefault(void);

/// 返回内置预设样式副本；未知名称回退经典黑白。
/// 支持 name：classic / rounded / ocean / sunset / forest / violet / bars / midnight。
FOUNDATION_EXPORT QCQRCodeStyle QCQRCodeStylePreset(NSString * _Nullable name)
    NS_SWIFT_NAME(preset(_:));

#pragma mark - 码图生成 API

/// 根据文本生成 QR Code 位图。
/// 自动做 Numeric / Alphanumeric / Byte 混合分段优化（支持纯数字 / 字母数字段与普通字节段混排）；
/// 非 ASCII 文本使用 UTF-8 字节段并写入 ECI 26。
/// 自动选择最小可容纳版本与 8 种掩码中的最优掩码；可选版本范围、手动掩码与纠错等级自动提升。
/// 当前唯一支持的码制为 QR Code。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象：空文本/非法参数为 QCoreErrorInvalidArgument，超出容量为 QCoreErrorEncodeTooLong。
/// @return 新创建的 CGImageRef（所有权已转移给调用方，需 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCQRCreateImage(NSString *text,
                                                       const QCQRGenerateOptions *_Nullable opts,
                                                       NSError *_Nullable *_Nullable error) CF_RETURNS_RETAINED
    NS_SWIFT_NAME(makeImage(_:options:error:));

/// 根据文本生成指定花式样式的 QR Code 位图。
/// 样式 1（QCQRImageStyleClassic）与 QCQRCreateImage 输出一致，不需要 logoImage；
/// 样式 2–6（QCQRImageStyleLogoModules 至 QCQRImageStyleCornerAccentWithCenterLogo）会强制使用 H 级纠错，
/// 并使用 logoImage 生成 Logo 填充 / 底纹 / 中心贴图等外观，此时 logoImage 必须非 NULL，否则返回参数错误。
/// Logo 图片按最近邻方式缩放到目标区域：样式 2/4 的透明区域与黑色底合成以保留黑色模块对比度，
/// 其余样式的透明区域与白色背景合成；建议传入高对比度、不透明的正方形 Logo，
/// 并配合「识别验证」确认实际生成结果可被扫码器识别。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param opts 生成选项；可为 NULL 使用默认选项（版本、静区、尺寸、掩码与自动提升规则同 QCQRCreateImage，纠错等级会按样式调整）。
/// @param style 花式样式，取值见 QCQRImageStyle。
/// @param logoImage 样式 2–6 使用的 Logo 位图；经典样式可传 NULL。函数执行期间会读取该图片，调用方需保证其有效。
/// @param error 失败时写入错误对象：文本/参数非法或样式非经典但缺少 Logo 为 QCoreErrorInvalidArgument，
///              超出容量为 QCoreErrorEncodeTooLong，位图分配/写出失败为 QCoreErrorImageWrite。
/// @return 新创建的 CGImageRef（所有权已转移给调用方，需 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCQRCreateStyleImage(NSString *text,
                                                             const QCQRGenerateOptions *_Nullable opts,
                                                             QCQRImageStyle style,
                                                             CGImageRef _Nullable logoImage,
                                                             NSError *_Nullable *_Nullable error) CF_RETURNS_RETAINED
    NS_SWIFT_NAME(makeStyleImage(_:options:style:logoImage:error:));

/// 根据文本生成可配置花式样式的 QR Code 位图。
/// 支持码点/码眼形状、纯色或线性渐变、独立码眼配色、背景、静区、Logo 形状/占比/留白/底色；
/// 纠错等级、版本、掩码与自动提升规则同 QCQRCreateImage（不会强制改为 H 级，由调用方按需设置）。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param style 样式配置，可传 QCQRCodeStyleDefault() 或 QCQRCodeStylePreset(...)。
/// @param logoImage 可选中心 Logo 位图；传 NULL 时不绘制 Logo。
/// @param error 失败时写入错误对象：参数非法为 QCoreErrorInvalidArgument，超出容量为 QCoreErrorEncodeTooLong，
///              位图分配/写出失败为 QCoreErrorImageWrite。
/// @return 新创建的 CGImageRef（所有权已转移给调用方，需 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCQRCreateConfiguredStyleImage(NSString *text,
                                                                      const QCQRGenerateOptions *_Nullable opts,
                                                                      QCQRCodeStyle style,
                                                                      CGImageRef _Nullable logoImage,
                                                                      NSError *_Nullable *_Nullable error) CF_RETURNS_RETAINED
    NS_SWIFT_NAME(makeConfiguredStyleImage(_:options:style:logoImage:error:));

/// 根据文本生成可配置花式样式的 QR Code 位图，并支持自定义前景图 / 背景图填充。
/// 当 dotFill 为 QCQRColorFillModeImage 且未指定内置 patternIndex 时优先使用 foregroundImage；
/// 当 backgroundFill 为 QCQRColorFillModeImage 且未指定内置 patternIndex 时优先使用 backgroundImage。
/// 图片按整张输出边长缩放铺满后裁剪到对应填充路径，与 Python 端行为一致。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param style 样式配置。
/// @param logoImage 可选中心 Logo 位图。
/// @param foregroundImage 可选自定义前景图（码点填充图片）。
/// @param backgroundImage 可选自定义背景图。
/// @param error 失败时写入错误对象。
/// @return 新创建的 CGImageRef（所有权已转移给调用方，需 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCQRCreateConfiguredStyleImageWithFillImages(
    NSString *text,
    const QCQRGenerateOptions *_Nullable opts,
    QCQRCodeStyle style,
    CGImageRef _Nullable logoImage,
    CGImageRef _Nullable foregroundImage,
    CGImageRef _Nullable backgroundImage,
    NSError *_Nullable *_Nullable error) CF_RETURNS_RETAINED
    NS_SWIFT_NAME(makeConfiguredStyleImage(_:options:style:logoImage:foregroundImage:backgroundImage:error:));

/// 根据文本与内置预设名称生成花式样式 QR Code 位图。
/// @param text 待编码文本。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param presetName 预设名称（classic/rounded/ocean/sunset/forest/violet/bars/midnight），未知名称回退经典样式。
/// @param logoImage 可选中心 Logo 位图。
/// @param error 失败时写入错误对象。
/// @return 新创建的 CGImageRef（所有权已转移给调用方，需 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCQRCreatePresetStyleImage(NSString *text,
                                                                  const QCQRGenerateOptions *_Nullable opts,
                                                                  NSString *presetName,
                                                                  CGImageRef _Nullable logoImage,
                                                                  NSError *_Nullable *_Nullable error) CF_RETURNS_RETAINED
    NS_SWIFT_NAME(makePresetStyleImage(_:options:preset:logoImage:error:));

/// 根据文本生成 QR Code 的 PNG 图片数据，便于保存或网络传输。
/// 编码模式、版本与纠错能力规则同 QCQRCreateImage。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象：空文本/非法参数为 QCoreErrorInvalidArgument，超出容量为 QCoreErrorEncodeTooLong，
///              PNG 写出失败为 QCoreErrorImageWrite。
/// @return PNG 图片数据；失败返回 nil。
FOUNDATION_EXPORT NSData *_Nullable QCQRGeneratePNGData(NSString *text,
                                                        const QCQRGenerateOptions *_Nullable opts,
                                                        NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(makePNGData(_:options:error:));

/// 根据文本直接生成 QR Code 图片并保存为 PNG 文件，图片大小由 opts.pixelSize 控制。
/// 采用原子写入；目标目录必须已存在，已存在的同名文件会被覆盖。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param filePath 输出 PNG 文件路径，不能为空。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象：文本/参数非法为 QCoreErrorInvalidArgument，超出容量为 QCoreErrorEncodeTooLong，
///              写文件失败为 QCoreErrorImageWrite。
/// @return 保存成功返回 YES；失败返回 NO。
FOUNDATION_EXPORT BOOL QCQRWritePNGDataToFile(NSString *text,
                                              NSString *filePath,
                                              const QCQRGenerateOptions *_Nullable opts,
                                              NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(writePNGData(_:to:options:error:));

NS_ASSUME_NONNULL_END
