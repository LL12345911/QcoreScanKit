//
//  QC1D.h
//  QcoreScanKit
//
//  一维码（EAN-13 / UPC-A / Code 128 / Code 39 / ITF / Codabar）检测与解码公开 API。
//  OneD 模块与 QR 核心解耦，可单独作为 QcoreScanKit/OneD 子模块导入其他项目。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <stdint.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 类型

/// 图像像素坐标系中的一维码点。
typedef struct {
    double x; ///< 水平坐标，单位像素。
    double y; ///< 垂直坐标，单位像素。
} QC1DPoint;

/// 一维码四个角点，顺序为左上、右上、右下、左下。
typedef struct {
    QC1DPoint topLeft;
    QC1DPoint topRight;
    QC1DPoint bottomRight;
    QC1DPoint bottomLeft;
} QC1DQuad;

/// 支持的一维码码制。
typedef NS_ENUM(NSInteger, QC1DBarcodeType) {
    QC1DBarcodeTypeUnknown = 0, ///< 未知码制。
    QC1DBarcodeTypeEAN13 = 1,   ///< EAN-13，13 位数字。
    QC1DBarcodeTypeUPCA = 2,    ///< UPC-A，12 位数字。
    QC1DBarcodeTypeCode128 = 3, ///< Code 128，支持 A/B/C 字符集与校验位。
    QC1DBarcodeTypeCode39 = 4,  ///< Code 39，支持标准 43 字符与起止符。
    QC1DBarcodeTypeITF = 5,     ///< ITF / ITF-14（Interleaved 2 of 5），偶数位数字，14 位按 ITF-14 校验。
    QC1DBarcodeTypeCodabar = 6, ///< Codabar，支持 A/B/C/D 起止符，输出不含起止符的数据文本。
};

/// 一维码码制掩码，用于选项筛选。
typedef NS_OPTIONS(NSUInteger, QC1DBarcodeTypeMask) {
    QC1DBarcodeTypeMaskEAN13 = 1 << 0,   ///< 允许 EAN-13。
    QC1DBarcodeTypeMaskUPCA = 1 << 1,    ///< 允许 UPC-A。
    QC1DBarcodeTypeMaskCode128 = 1 << 2, ///< 允许 Code 128。
    QC1DBarcodeTypeMaskCode39 = 1 << 3,  ///< 允许 Code 39。
    QC1DBarcodeTypeMaskITF = 1 << 4,     ///< 允许 ITF / ITF-14。
    QC1DBarcodeTypeMaskCodabar = 1 << 5, ///< 允许 Codabar。
    QC1DBarcodeTypeMaskAll = QC1DBarcodeTypeMaskEAN13 |
                             QC1DBarcodeTypeMaskUPCA |
                             QC1DBarcodeTypeMaskCode128 |
                             QC1DBarcodeTypeMaskCode39 |
                             QC1DBarcodeTypeMaskITF |
                             QC1DBarcodeTypeMaskCodabar,
};

/// 一维码检测与解码选项。
typedef struct {
    BOOL multi;                ///< 是否尝试返回多个结果；默认 NO。
    NSUInteger enabledTypes;   ///< 允许的码制掩码，0 等价于 QC1DBarcodeTypeMaskAll。
    int maxResults;            ///< 最大结果数；<= 0 时 multi 为 NO 取 1，multi 为 YES 取 8。
    double timeBudgetMs;       ///< 本次识别时间预算（毫秒）；<= 0 表示不限制。
} QC1DOptions;

/// 推荐默认选项：识别全部支持码制、单结果、不限制时间。
/// @return 返回默认选项结构体。
FOUNDATION_EXPORT QC1DOptions QC1DOptionsDefault(void);

/// 图书/期刊编号类型。
typedef NS_ENUM(NSInteger, QC1DBookCodeKind) {
    QC1DBookCodeKindUnknown = 0, ///< 非图书/期刊编号或校验失败。
    QC1DBookCodeKindISBN10 = 1,  ///< 10 位 ISBN（末位可为 X）。
    QC1DBookCodeKindISBN13 = 2,  ///< 13 位 ISBN（978/979 前缀且校验通过）。
    QC1DBookCodeKindISSN = 3,    ///< 8 位 ISSN（末位可为 X）。
};

/// 一维码模块错误域。
FOUNDATION_EXPORT NSErrorDomain const QC1DErrorDomain;

/// 一维码模块错误码。
typedef NS_ENUM(NSInteger, QC1DErrorCode) {
    QC1DErrorNotFound = 1,      ///< 未识别到可解码的一维码。
    QC1DErrorNilImage = 2,      ///< 输入图像或灰度数据为空。
    QC1DErrorInvalidArgument = 3, ///< 图像尺寸、行跨度或缓冲区参数非法。
    QC1DErrorImageRead = 4,     ///< 图像像素读取失败。
    QC1DErrorEncodeInvalidText = 5, ///< 待编码文本不符合所选码制规则。
    QC1DErrorEncodeTooLong = 6,     ///< 待编码文本超过所选码制最大长度。
    QC1DErrorImageWrite = 7,        ///< PNG 编码或文件写出失败。
};

/// 一维码图片生成选项。
typedef struct {
    /// 四周白色静区宽度（模块数），默认 10；允许范围 0..64。
    int quietZone;
    /// 单个模块像素宽度，默认 2；允许范围 1..16。
    int moduleWidth;
    /// 条码条空区域像素高度，默认 80；允许范围 1..1024。
    int height;
} QC1DGenerateOptions;

/// 默认一维码生成选项：静区 10 模块、模块宽度 2 像素、高度 80 像素。
/// @return 返回初始化后的选项结构体。
FOUNDATION_EXPORT QC1DGenerateOptions QC1DGenerateOptionsDefault(void);

#pragma mark - 结果

/// 单个一维码识别结果。
@interface QC1DResult : NSObject

/// 解码文本；EAN-13 / UPC-A 为纯数字，Code 128 / Code 39 为解码后的字符。
@property (nonatomic, readonly, copy) NSString *text;

/// 解码文本对应的 UTF-8 字节；无内容时为 nil。
@property (nonatomic, readonly, copy, nullable) NSData *rawBytes;

/// 识别到的码制。
@property (nonatomic, readonly) QC1DBarcodeType symbology;

/// 一维码四角像素坐标，顺序 TL, TR, BR, BL。
@property (nonatomic, readonly) QC1DQuad quad;

/// 条码方向角（度），范围 (-180, 180]，表示条码横向延伸方向。
@property (nonatomic, readonly) double orientation;

/// EAN-13 / UPC-A 右侧附加码文本（2 位或 5 位数字）；无附加码时为 nil。
@property (nonatomic, readonly, copy, nullable) NSString *addonText;

/// 是否成功解码；当前结果对象均为 YES。
@property (nonatomic, readonly) BOOL decoded;

/// 取指定角点。
/// @param index 0=TL、1=TR、2=BR、3=BL。
/// @return 返回对应角点；越界时返回 (0, 0)。
- (QC1DPoint)pointAtIndex:(NSInteger)index;

/// 转为字典表示，便于日志与跨进程传输。
/// @return 返回结果字典；包含 text、symbology、points、orientation、decoded 字段。
- (NSDictionary<NSString *, id> *)jsonDictionary;

/// 使用指定参数初始化结果对象。
/// @param text 解码文本。
/// @param rawBytes 原始字节；可为 nil。
/// @param symbology 码制。
/// @param quad 四角坐标。
/// @param orientation 方向角。
/// @return 返回初始化后的结果对象；addonText 为 nil。
- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *_Nullable)rawBytes
                   symbology:(QC1DBarcodeType)symbology
                        quad:(QC1DQuad)quad
                 orientation:(double)orientation;

/// 使用指定参数初始化结果对象（含 EAN 附加码）。
/// @param text 解码文本。
/// @param rawBytes 原始字节；可为 nil。
/// @param symbology 码制。
/// @param quad 四角坐标。
/// @param orientation 方向角。
/// @param addonText EAN-13 / UPC-A 附加码；无附加码传 nil。
/// @return 返回初始化后的结果对象。
- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *_Nullable)rawBytes
                   symbology:(QC1DBarcodeType)symbology
                        quad:(QC1DQuad)quad
                 orientation:(double)orientation
                   addonText:(NSString *_Nullable)addonText NS_DESIGNATED_INITIALIZER;

/// 不允许使用无参数初始化。
- (instancetype)init NS_UNAVAILABLE;

@end

#pragma mark - ISBN / ISSN 业务辅助

/// 归一化图书/期刊编号：移除空格、连字符与常见分隔符，并将小写 x 转为大写 X。
/// @param code 原始编号；可为 nil。
/// @return 返回归一化后的字符串；输入为 nil 或包含非法字符时返回 nil。
FOUNDATION_EXPORT NSString *_Nullable QC1DNormalizeBookCode(NSString *_Nullable code);

/// 校验 ISBN-10（允许带连字符/空格，末位可为 X）。
/// @param code 10 位 ISBN；可为 nil。
/// @return 归一化后为合法 ISBN-10 且校验位正确返回 YES。
FOUNDATION_EXPORT BOOL QC1DValidateISBN10(NSString *_Nullable code);

/// 将 ISBN-10 转换为 ISBN-13（978 前缀并重新计算校验位）。
/// @param isbn10 10 位 ISBN；可为 nil。
/// @return 合法时返回 13 位 ISBN-13 字符串；非法输入返回 nil。
FOUNDATION_EXPORT NSString *_Nullable QC1DConvertISBN10ToISBN13(NSString *_Nullable isbn10);

/// 校验 ISBN-13（978/979 前缀且 EAN-13 校验位正确）。
/// @param code 13 位 ISBN；可为 nil。
/// @return 合法 ISBN-13 返回 YES。
FOUNDATION_EXPORT BOOL QC1DValidateISBN13(NSString *_Nullable code);

/// 校验 ISSN（允许带连字符/空格，末位可为 X）。
/// @param issn 8 位 ISSN；可为 nil。
/// @return 校验位正确返回 YES。
FOUNDATION_EXPORT BOOL QC1DValidateISSN(NSString *_Nullable issn);

/// 识别图书/期刊编号类型并校验。
/// @param code 编号文本；可为 nil。
/// @return 返回 ISBN-10 / ISBN-13 / ISSN；非法或未知返回 QC1DBookCodeKindUnknown。
FOUNDATION_EXPORT QC1DBookCodeKind QC1DClassifyBookCode(NSString *_Nullable code);

/// 从 ISSN 的 EAN-13 条码文本（977 前缀）还原 8 位 ISSN（含重新计算的 ISSN 校验位）。
/// @param ean13 13 位 EAN-13 文本；可为 nil。
/// @return 977 前缀且 EAN-13 校验通过时返回 8 位 ISSN 字符串；否则返回 nil。
FOUNDATION_EXPORT NSString *_Nullable QC1DISSNFromEAN13(NSString *_Nullable ean13);

#pragma mark - 顶层 API

/// 检测并解码图像中的第一个一维码。
/// @param image 输入图像；为 NULL 时 error 填充 QC1DErrorNilImage。
/// @param opts 识别选项；为 NULL 时使用默认选项。
/// @param error 失败时返回错误信息；成功时可传 NULL。
/// @return 解码成功返回结果对象；未找到返回 nil 并填充 QC1DErrorNotFound。
FOUNDATION_EXPORT QC1DResult *_Nullable QC1DDecode(CGImageRef _Nullable image,
                                                   const QC1DOptions *_Nullable opts,
                                                   NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decode(_:options:error:));

/// 检测并解码图像中的多个一维码。
/// @param image 输入图像；为 NULL 时 error 填充 QC1DErrorNilImage。
/// @param opts 识别选项；为 NULL 时使用默认选项。
/// @param error 失败时返回错误信息；成功时可传 NULL。
/// @return 返回识别结果数组；未找到返回空数组；图像无效返回 nil。
FOUNDATION_EXPORT NSArray<QC1DResult *> *_Nullable QC1DDecodeAll(CGImageRef _Nullable image,
                                                                 const QC1DOptions *_Nullable opts,
                                                                 NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeAll(_:options:error:));

/// 直接解码 8 位灰度像素缓冲区中的一维码，避免调用方重复转图。
/// @param gray 灰度像素首地址，每像素 1 字节；为 NULL 时返回 QC1DErrorNilImage。
/// @param width 图像宽度（像素），必须大于 0。
/// @param height 图像高度（像素），必须大于 0。
/// @param bytesPerRow 每行字节跨度，必须不小于 width。
/// @param opts 识别选项；为 NULL 时使用默认选项。
/// @param error 失败时返回错误信息；成功时可传 NULL。
/// @return 解码成功返回结果对象；未找到返回 nil 并填充 QC1DErrorNotFound。
FOUNDATION_EXPORT QC1DResult *_Nullable QC1DDecodeGray(const uint8_t *_Nullable gray,
                                                       int width,
                                                       int height,
                                                       int bytesPerRow,
                                                       const QC1DOptions *_Nullable opts,
                                                       NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeGray(_:width:height:bytesPerRow:options:error:));

/// 直接解码 8 位灰度像素缓冲区中的多个一维码。
/// @param gray 灰度像素首地址，每像素 1 字节；为 NULL 时返回 QC1DErrorNilImage。
/// @param width 图像宽度（像素），必须大于 0。
/// @param height 图像高度（像素），必须大于 0。
/// @param bytesPerRow 每行字节跨度，必须不小于 width。
/// @param opts 识别选项；为 NULL 时使用默认选项。
/// @param error 失败时返回错误信息；成功时可传 NULL。
/// @return 返回识别结果数组；未找到返回空数组；参数无效返回 nil。
FOUNDATION_EXPORT NSArray<QC1DResult *> *_Nullable QC1DDecodeGrayAll(const uint8_t *_Nullable gray,
                                                                     int width,
                                                                     int height,
                                                                     int bytesPerRow,
                                                                     const QC1DOptions *_Nullable opts,
                                                                     NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeGrayAll(_:width:height:bytesPerRow:options:error:));

#pragma mark - 码图生成 API

/// 按指定码制生成一维码位图（灰度图）。
/// 支持 EAN-13 / UPC-A / Code 128 / Code 39 / ITF / Codabar；生成的图片带白色静区，
/// 可直接用对应解码 API 回读校验。
/// - EAN-13：接受 12 位数字（自动补校验位）或 13 位数字（校验位必须正确）。
/// - UPC-A：接受 11 位数字（自动补校验位）或 12 位数字（校验位必须正确）。
/// - Code 128：支持 ASCII 0x20..0x7E 可打印字符，长度 1..160。
/// - Code 39：支持标准 43 字符（小写自动转大写），长度 1..100。
/// - ITF：支持偶数位数字 4..120；13 位数字自动补 ITF-14 校验位；14 位数字必须校验通过。
/// - Codabar：支持数据字符 0-9-$:/.+，长度 1..120；可自带 A-D 起止符，未指定时自动补 A...A。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param symbology 目标码制，不支持 Unknown 等未知值。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象：文本非法/参数非法为 QC1DErrorEncodeInvalidText 或 QC1DErrorInvalidArgument，
///              超出最大长度为 QC1DErrorEncodeTooLong。
/// @return 新创建的 CGImageRef（所有权已转移给调用方，需 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QC1DCreateImage(NSString *text,
                                                       QC1DBarcodeType symbology,
                                                       const QC1DGenerateOptions *_Nullable opts,
                                                       NSError *_Nullable *_Nullable error) CF_RETURNS_RETAINED
    NS_SWIFT_NAME(makeImage(_:symbology:options:error:));

/// 按指定码制生成一维码 PNG 图片数据，便于保存或网络传输。
/// 编码规则与 QC1DCreateImage 一致。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param symbology 目标码制。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象：文本/参数非法为 QC1DErrorEncodeInvalidText 或 QC1DErrorInvalidArgument，
///              超出最大长度为 QC1DErrorEncodeTooLong，PNG 写出失败为 QC1DErrorImageWrite。
/// @return PNG 图片数据；失败返回 nil。
FOUNDATION_EXPORT NSData *_Nullable QC1DGeneratePNGData(NSString *text,
                                                        QC1DBarcodeType symbology,
                                                        const QC1DGenerateOptions *_Nullable opts,
                                                        NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(makePNGData(_:symbology:options:error:));

/// 按指定码制生成一维码图片并保存为 PNG 文件。
/// 采用原子写入；目标目录必须已存在，已存在的同名文件会被覆盖。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param symbology 目标码制。
/// @param filePath 输出 PNG 文件路径，不能为空。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象：文本/参数非法、超长或写文件失败。
/// @return 保存成功返回 YES；失败返回 NO。
FOUNDATION_EXPORT BOOL QC1DWritePNGDataToFile(NSString *text,
                                              QC1DBarcodeType symbology,
                                              NSString *filePath,
                                              const QC1DGenerateOptions *_Nullable opts,
                                              NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(writePNGData(_:symbology:to:options:error:));

NS_ASSUME_NONNULL_END