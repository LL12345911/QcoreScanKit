//
//  QCMaxiCode.h
//  QcoreScanKit
//
//  MaxiCode（ISO/IEC 16023）生成与识别公开 API。
//  独立可选的 MaxiCode 模块：不参与 QR / OneD / TwoD 默认扫码链路，
//  仅在宿主显式导入 QcoreScanKit/MaxiCode 或调用本模块 API 时执行。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <stdint.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 类型

/// MaxiCode 图像像素坐标系中的点。
typedef struct {
    double x; ///< 水平坐标，单位像素。
    double y; ///< 垂直坐标，单位像素。
} QCMaxiCodePoint;

/// MaxiCode 四角点，顺序为左上、右上、右下、左下。
typedef struct {
    QCMaxiCodePoint topLeft;
    QCMaxiCodePoint topRight;
    QCMaxiCodePoint bottomRight;
    QCMaxiCodePoint bottomLeft;
} QCMaxiCodeQuad;

/// MaxiCode 编码模式。
typedef NS_ENUM(NSInteger, QCMaxiCodeMode) {
    QCMaxiCodeModeUnknown = 0, ///< 未知模式。
    QCMaxiCodeMode2 = 2,       ///< 结构化承运商消息，数字邮编。
    QCMaxiCodeMode3 = 3,       ///< 结构化承运商消息，字符邮编。
    QCMaxiCodeMode4 = 4,       ///< 通用消息，标准容量。
    QCMaxiCodeMode5 = 5,       ///< 通用消息，较小容量与更强纠错。
};

/// MaxiCode 生成选项。
typedef struct {
    /// 编码模式；默认 Mode 4。Mode 2/3 需同时提供 postalCode、countryCode、serviceClass。
    QCMaxiCodeMode mode;
    /// 单个六边形模块的宽度（像素），默认 8；允许范围 1..32。
    int scale;
    /// 四周白色静区宽度（模块数），默认 2；允许范围 0..16。
    int quietZone;
    /// Mode 2/3 主消息邮编；UTF-8 C 字符串，Mode 4/5 忽略。调用期间由调用方保证有效。
    const char *_Nullable postalCode;
    /// Mode 2/3 国家代码，范围 0..999。
    int countryCode;
    /// Mode 2/3 服务类别，范围 0..999。
    int serviceClass;
} QCMaxiCodeGenerateOptions;

/// 默认生成选项：Mode 4、模块宽度 8 像素、静区 2 模块。
/// @return 返回初始化后的生成选项。
FOUNDATION_EXPORT QCMaxiCodeGenerateOptions QCMaxiCodeGenerateOptionsDefault(void);

/// MaxiCode 模块错误域。
FOUNDATION_EXPORT NSErrorDomain const QCMaxiCodeErrorDomain;

/// MaxiCode 模块错误码。
typedef NS_ENUM(NSInteger, QCMaxiCodeErrorCode) {
    QCMaxiCodeErrorNotFound = 1,        ///< 未识别到可解码的 MaxiCode。
    QCMaxiCodeErrorNilImage = 2,        ///< 输入图像或灰度数据为空。
    QCMaxiCodeErrorInvalidArgument = 3, ///< 尺寸、行跨度或选项参数非法。
    QCMaxiCodeErrorImageRead = 4,       ///< 图像像素读取或灰度图构造失败。
    QCMaxiCodeErrorDecodeFailed = 5,    ///< 定位或 Reed-Solomon 校验失败。
    QCMaxiCodeErrorEncodeInvalidText = 6, ///< 文本不符合 MaxiCode ISO-8859-1 编码规则。
    QCMaxiCodeErrorEncodeTooLong = 7,   ///< 待编码文本超过所选模式容量。
    QCMaxiCodeErrorImageWrite = 8,      ///< PNG 编码或文件写出失败。
};

#pragma mark - 结果

/// 单个 MaxiCode 识别结果。
@interface QCMaxiCodeResult : NSObject

/// 解码文本；模式 2/3 时为承运商主消息之外的载荷文本。
@property (nonatomic, readonly, copy) NSString *text;

/// 解码文本对应的 ISO-8859-1 字节；无内容时为 nil。
@property (nonatomic, readonly, copy, nullable) NSData *rawBytes;

/// 识别到的编码模式。
@property (nonatomic, readonly) QCMaxiCodeMode mode;

/// MaxiCode 四角像素坐标，顺序 TL, TR, BR, BL。
@property (nonatomic, readonly) QCMaxiCodeQuad quad;

/// 码图方向角（度），范围 (-180, 180]。
@property (nonatomic, readonly) double orientation;

/// Reed-Solomon 纠正的码字数量。
@property (nonatomic, readonly) NSUInteger corrections;

/// Mode 2/3 主消息中的邮编；其他模式为 nil。
@property (nonatomic, readonly, copy, nullable) NSString *postalCode;

/// Mode 2/3 主消息中的国家代码。
@property (nonatomic, readonly) NSInteger countryCode;

/// Mode 2/3 主消息中的服务类别。
@property (nonatomic, readonly) NSInteger serviceClass;

/// 是否成功解码；当前结果对象均为 YES。
@property (nonatomic, readonly) BOOL decoded;

/// 取指定角点。
/// @param index 0=TL、1=TR、2=BR、3=BL。
/// @return 返回对应角点；越界时返回 (0, 0)。
- (QCMaxiCodePoint)pointAtIndex:(NSInteger)index;

/// 转为字典表示，便于日志与跨进程传输。
/// @return 返回结果字典；包含 text、mode、points、orientation、corrections、decoded 字段。
- (NSDictionary<NSString *, id> *)jsonDictionary;

@end

#pragma mark - 识别 API

/// 检测并解码图像中的 MaxiCode。
/// 当前实现面向清晰、正向或倒置的单个 MaxiCode，最多尝试 0°/180° 旋转。
/// @param image 输入图像；为 NULL 时 error 填充 QCMaxiCodeErrorNilImage。
/// @param error 失败时返回错误信息；成功时可传 NULL。
/// @return 解码成功返回结果对象；未找到或校验失败返回 nil。
FOUNDATION_EXPORT QCMaxiCodeResult *_Nullable QCMaxiCodeDecode(CGImageRef _Nullable image,
                                                               NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decode(_:error:));

/// 直接解码 8 位灰度像素缓冲区中的 MaxiCode，避免调用方重复转图。
/// @param gray 灰度像素首地址，每像素 1 字节；为 NULL 时填充 QCMaxiCodeErrorNilImage。
/// @param width 图像宽度（像素），必须大于 0。
/// @param height 图像高度（像素），必须大于 0。
/// @param bytesPerRow 每行字节跨度，必须不小于 width。
/// @param error 失败时返回错误信息；成功时可传 NULL。
/// @return 解码成功返回结果对象；未找到或校验失败返回 nil。
FOUNDATION_EXPORT QCMaxiCodeResult *_Nullable QCMaxiCodeDecodeGray(const uint8_t *_Nullable gray,
                                                                   int width,
                                                                   int height,
                                                                   int bytesPerRow,
                                                                   NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeGray(_:width:height:bytesPerRow:error:));

#pragma mark - 生成 API

/// 按指定模式生成 MaxiCode 位图（灰度图）。
/// 符号由 30×33 个错位六边形模块组成，带白色静区，可直接用 QCMaxiCodeDecode 回读校验。
/// @param text 待编码文本，不能为 nil 或空字符串；字符集为 ISO-8859-1。
/// @param opts 生成选项；可为 NULL 使用默认选项（Mode 4）。
/// @param error 失败时写入错误对象：文本非法为 QCMaxiCodeErrorEncodeInvalidText，
///              超出容量为 QCMaxiCodeErrorEncodeTooLong，参数非法为 QCMaxiCodeErrorInvalidArgument。
/// @return 新创建的 CGImageRef（所有权已转移给调用方，需 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCMaxiCodeCreateImage(NSString *text,
                                                             const QCMaxiCodeGenerateOptions *_Nullable opts,
                                                             NSError *_Nullable *_Nullable error) CF_RETURNS_RETAINED
    NS_SWIFT_NAME(makeImage(_:options:error:));

/// 按指定模式生成 MaxiCode PNG 图片数据，便于保存或网络传输。
/// 编码规则与 QCMaxiCodeCreateImage 一致。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象：文本/参数/容量错误或 PNG 写出失败。
/// @return PNG 图片数据；失败返回 nil。
FOUNDATION_EXPORT NSData *_Nullable QCMaxiCodeGeneratePNGData(NSString *text,
                                                              const QCMaxiCodeGenerateOptions *_Nullable opts,
                                                              NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(makePNGData(_:options:error:));

/// 按指定模式生成 MaxiCode PNG 图片并保存为文件。
/// 采用原子写入；目标目录必须已存在，已存在的同名文件会被覆盖。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param filePath 输出 PNG 文件路径，不能为空。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象：文本/参数/容量错误或写文件失败。
/// @return 保存成功返回 YES；失败返回 NO。
FOUNDATION_EXPORT BOOL QCMaxiCodeWritePNGDataToFile(NSString *text,
                                                    NSString *filePath,
                                                    const QCMaxiCodeGenerateOptions *_Nullable opts,
                                                    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(writePNGData(_:to:options:error:));

NS_ASSUME_NONNULL_END