//
//  QC2D.h
//  QcoreScanKit
//
//  PDF417 / Data Matrix / Aztec 堆叠码与矩阵码检测解码公开 API。
//  TwoD 模块基于系统 Vision 框架实现，与 QR 核心及 OneD 模块解耦，
//  可单独作为 QcoreScanKit/TwoD 子模块导入其他项目，不参与默认 QR 扫描链路。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <stdint.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 类型

/// 图像像素坐标系中的二维码点。
typedef struct {
    double x; ///< 水平坐标，单位像素。
    double y; ///< 垂直坐标，单位像素。
} QC2DPoint;

/// 二维码四个角点，顺序为左上、右上、右下、左下。
typedef struct {
    QC2DPoint topLeft;
    QC2DPoint topRight;
    QC2DPoint bottomRight;
    QC2DPoint bottomLeft;
} QC2DQuad;

/// 支持的二维码码制。
typedef NS_ENUM(NSInteger, QC2DBarcodeType) {
    QC2DBarcodeTypeUnknown = 0,    ///< 未知码制。
    QC2DBarcodeTypePDF417 = 1,     ///< PDF417，堆叠式二维条码，常用于证件、票务与物流单据。
    QC2DBarcodeTypeDataMatrix = 2, ///< Data Matrix（ECC 200），矩阵式二维码，常用于工业零件与电子器件。
    QC2DBarcodeTypeAztec = 3,      ///< Aztec，矩阵式二维码，常用于登机牌与车票。
};

/// 二维码码制掩码，用于选项筛选。
typedef NS_OPTIONS(NSUInteger, QC2DBarcodeTypeMask) {
    QC2DBarcodeTypeMaskPDF417 = 1 << 0,     ///< 允许 PDF417。
    QC2DBarcodeTypeMaskDataMatrix = 1 << 1, ///< 允许 Data Matrix。
    QC2DBarcodeTypeMaskAztec = 1 << 2,      ///< 允许 Aztec。
    QC2DBarcodeTypeMaskAll = QC2DBarcodeTypeMaskPDF417 |
                             QC2DBarcodeTypeMaskDataMatrix |
                             QC2DBarcodeTypeMaskAztec,
};

/// 二维码检测与解码选项。
typedef struct {
    BOOL multi;              ///< 是否尝试返回多个结果；默认 NO。
    NSUInteger enabledTypes; ///< 允许的码制掩码，0 等价于 QC2DBarcodeTypeMaskAll。
    int maxResults;          ///< 最大结果数；<= 0 时 multi 为 NO 取 1，multi 为 YES 取 8。
    double timeBudgetMs;     ///< 本次识别时间预算（毫秒）；<= 0 表示不限制，超时返回 QC2DErrorTimeout。
} QC2DOptions;

/// 推荐默认选项：识别全部支持码制、单结果、不限制时间。
/// @return 返回默认选项结构体。
FOUNDATION_EXPORT QC2DOptions QC2DOptionsDefault(void);

/// 二维码模块错误域。
FOUNDATION_EXPORT NSErrorDomain const QC2DErrorDomain;

/// 二维码模块错误码。
typedef NS_ENUM(NSInteger, QC2DErrorCode) {
    QC2DErrorNotFound = 1,        ///< 未识别到可解码的二维码。
    QC2DErrorNilImage = 2,        ///< 输入图像或灰度数据为空。
    QC2DErrorInvalidArgument = 3, ///< 图像尺寸、行跨度或缓冲区参数非法。
    QC2DErrorImageRead = 4,       ///< 图像像素读取或灰度图构造失败。
    QC2DErrorUnavailable = 5,     ///< 系统 Vision 解码后端不可用或执行失败。
    QC2DErrorTimeout = 6,         ///< 超过 timeBudgetMs 时间预算。
    QC2DErrorEncodeInvalidText = 7, ///< 待编码文本不符合所选码制规则。
    QC2DErrorEncodeTooLong = 8,     ///< 待编码文本超过所选码制最大容量。
    QC2DErrorImageWrite = 9,        ///< PNG 编码或文件写出失败。
};

/// 二维码图片生成选项。
typedef struct {
    /// 每个模块放大倍数（像素），默认 4；允许范围 1..32。
    int scale;
    /// 四周白色静区宽度（模块数），默认 4；允许范围 0..64。
    int quietZone;
} QC2DGenerateOptions;

/// 默认二维码生成选项：模块放大 4 像素、静区 4 模块。
/// @return 返回初始化后的选项结构体。
FOUNDATION_EXPORT QC2DGenerateOptions QC2DGenerateOptionsDefault(void);

#pragma mark - 结果

/// 单个二维码识别结果。
@interface QC2DResult : NSObject

/// 解码文本；PDF417 / Data Matrix / Aztec 的载荷文本。
@property (nonatomic, readonly, copy) NSString *text;

/// 解码文本对应的 UTF-8 字节；无内容时为 nil。
@property (nonatomic, readonly, copy, nullable) NSData *rawBytes;

/// 识别到的码制。
@property (nonatomic, readonly) QC2DBarcodeType symbology;

/// 二维码四角像素坐标，顺序 TL, TR, BR, BL。
@property (nonatomic, readonly) QC2DQuad quad;

/// 条码方向角（度），范围 (-180, 180]，表示条码上边从左到右的延伸方向。
@property (nonatomic, readonly) double orientation;

/// 是否成功解码；当前结果对象均为 YES。
@property (nonatomic, readonly) BOOL decoded;

/// 取指定角点。
/// @param index 0=TL、1=TR、2=BR、3=BL。
/// @return 返回对应角点；越界时返回 (0, 0)。
- (QC2DPoint)pointAtIndex:(NSInteger)index;

/// 转为字典表示，便于日志与跨进程传输。
/// @return 返回结果字典；包含 text、symbology、points、orientation、decoded 字段。
- (NSDictionary<NSString *, id> *)jsonDictionary;

/// 使用指定参数初始化结果对象。
/// @param text 解码文本。
/// @param rawBytes 原始字节；可为 nil。
/// @param symbology 码制。
/// @param quad 四角坐标。
/// @param orientation 方向角。
/// @return 返回初始化后的结果对象。
- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *_Nullable)rawBytes
                   symbology:(QC2DBarcodeType)symbology
                        quad:(QC2DQuad)quad
                 orientation:(double)orientation NS_DESIGNATED_INITIALIZER;

/// 不允许使用无参数初始化。
- (instancetype)init NS_UNAVAILABLE;

@end

#pragma mark - 顶层 API

/// 检测并解码图像中的第一个二维码。
/// @param image 输入图像；为 NULL 时 error 填充 QC2DErrorNilImage。
/// @param opts 识别选项；为 NULL 时使用默认选项。
/// @param error 失败时返回错误信息；成功时可传 NULL。
/// @return 解码成功返回结果对象；未找到返回 nil 并填充 QC2DErrorNotFound。
FOUNDATION_EXPORT QC2DResult *_Nullable QC2DDecode(CGImageRef _Nullable image,
                                                   const QC2DOptions *_Nullable opts,
                                                   NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decode(_:options:error:));

/// 检测并解码图像中的多个二维码。
/// @param image 输入图像；为 NULL 时 error 填充 QC2DErrorNilImage。
/// @param opts 识别选项；为 NULL 时使用默认选项。
/// @param error 失败时返回错误信息；成功时可传 NULL。
/// @return 返回识别结果数组；未找到返回空数组并填充 QC2DErrorNotFound；图像无效返回 nil。
FOUNDATION_EXPORT NSArray<QC2DResult *> *_Nullable QC2DDecodeAll(CGImageRef _Nullable image,
                                                                 const QC2DOptions *_Nullable opts,
                                                                 NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeAll(_:options:error:));

/// 直接解码 8 位灰度像素缓冲区中的二维码，避免调用方重复转图。
/// @param gray 灰度像素首地址，每像素 1 字节；为 NULL 时返回 QC2DErrorNilImage。
/// @param width 图像宽度（像素），必须大于 0。
/// @param height 图像高度（像素），必须大于 0。
/// @param bytesPerRow 每行字节跨度，必须不小于 width。
/// @param opts 识别选项；为 NULL 时使用默认选项。
/// @param error 失败时返回错误信息；成功时可传 NULL。
/// @return 解码成功返回结果对象；未找到返回 nil 并填充 QC2DErrorNotFound。
FOUNDATION_EXPORT QC2DResult *_Nullable QC2DDecodeGray(const uint8_t *_Nullable gray,
                                                       int width,
                                                       int height,
                                                       int bytesPerRow,
                                                       const QC2DOptions *_Nullable opts,
                                                       NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeGray(_:width:height:bytesPerRow:options:error:));

/// 直接解码 8 位灰度像素缓冲区中的多个二维码。
/// @param gray 灰度像素首地址，每像素 1 字节；为 NULL 时返回 QC2DErrorNilImage。
/// @param width 图像宽度（像素），必须大于 0。
/// @param height 图像高度（像素），必须大于 0。
/// @param bytesPerRow 每行字节跨度，必须不小于 width。
/// @param opts 识别选项；为 NULL 时使用默认选项。
/// @param error 失败时返回错误信息；成功时可传 NULL。
/// @return 返回识别结果数组；未找到返回空数组并填充 QC2DErrorNotFound；参数无效返回 nil。
FOUNDATION_EXPORT NSArray<QC2DResult *> *_Nullable QC2DDecodeGrayAll(const uint8_t *_Nullable gray,
                                                                     int width,
                                                                     int height,
                                                                     int bytesPerRow,
                                                                     const QC2DOptions *_Nullable opts,
                                                                     NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeGrayAll(_:width:height:bytesPerRow:options:error:));

#pragma mark - 码图生成 API

/// 按指定码制生成二维码位图（灰度图）。
/// PDF417 / Aztec 使用系统 CoreImage 生成器并重采样为整数倍模块图；
/// Data Matrix 使用内置 ECC 200 编码器，支持 10×10 到 52×52 的标准正方形符号。
/// 生成的图片带白色静区，可直接用对应解码 API 回读校验。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param symbology 目标码制，不支持 Unknown 等未知值。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象：文本非法为 QC2DErrorEncodeInvalidText，超出容量为 QC2DErrorEncodeTooLong，
///              参数非法为 QC2DErrorInvalidArgument，系统生成器不可用为 QC2DErrorUnavailable。
/// @return 新创建的 CGImageRef（所有权已转移给调用方，需 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QC2DCreateImage(NSString *text,
                                                       QC2DBarcodeType symbology,
                                                       const QC2DGenerateOptions *_Nullable opts,
                                                       NSError *_Nullable *_Nullable error) CF_RETURNS_RETAINED
    NS_SWIFT_NAME(makeImage(_:symbology:options:error:));

/// 按指定码制生成二维码 PNG 图片数据，便于保存或网络传输。
/// 编码规则与 QC2DCreateImage 一致。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param symbology 目标码制。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象：文本/参数/容量错误或 PNG 写出失败。
/// @return PNG 图片数据；失败返回 nil。
FOUNDATION_EXPORT NSData *_Nullable QC2DGeneratePNGData(NSString *text,
                                                        QC2DBarcodeType symbology,
                                                        const QC2DGenerateOptions *_Nullable opts,
                                                        NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(makePNGData(_:symbology:options:error:));

/// 按指定码制生成二维码图片并保存为 PNG 文件。
/// 采用原子写入；目标目录必须已存在，已存在的同名文件会被覆盖。
/// @param text 待编码文本，不能为 nil 或空字符串。
/// @param symbology 目标码制。
/// @param filePath 输出 PNG 文件路径，不能为空。
/// @param opts 生成选项；可为 NULL 使用默认选项。
/// @param error 失败时写入错误对象：文本/参数/容量错误或写文件失败。
/// @return 保存成功返回 YES；失败返回 NO。
FOUNDATION_EXPORT BOOL QC2DWritePNGDataToFile(NSString *text,
                                              QC2DBarcodeType symbology,
                                              NSString *filePath,
                                              const QC2DGenerateOptions *_Nullable opts,
                                              NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(writePNGData(_:symbology:to:options:error:));

NS_ASSUME_NONNULL_END
