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
