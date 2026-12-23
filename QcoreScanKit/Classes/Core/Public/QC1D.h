//
//  QC1D.h
//  QcoreScanKit
//
//  一维码（EAN-13 / UPC-A / Code 128 / Code 39）检测与解码公开 API。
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
};

/// 一维码码制掩码，用于选项筛选。
typedef NS_OPTIONS(NSUInteger, QC1DBarcodeTypeMask) {
    QC1DBarcodeTypeMaskEAN13 = 1 << 0,   ///< 允许 EAN-13。
    QC1DBarcodeTypeMaskUPCA = 1 << 1,    ///< 允许 UPC-A。
    QC1DBarcodeTypeMaskCode128 = 1 << 2, ///< 允许 Code 128。
    QC1DBarcodeTypeMaskCode39 = 1 << 3,  ///< 允许 Code 39。
    QC1DBarcodeTypeMaskAll = QC1DBarcodeTypeMaskEAN13 |
                             QC1DBarcodeTypeMaskUPCA |
                             QC1DBarcodeTypeMaskCode128 |
                             QC1DBarcodeTypeMaskCode39,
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

/// 一维码模块错误域。
FOUNDATION_EXPORT NSErrorDomain const QC1DErrorDomain;

/// 一维码模块错误码。
typedef NS_ENUM(NSInteger, QC1DErrorCode) {
    QC1DErrorNotFound = 1,      ///< 未识别到可解码的一维码。
    QC1DErrorNilImage = 2,      ///< 输入图像或灰度数据为空。
    QC1DErrorInvalidArgument = 3, ///< 图像尺寸、行跨度或缓冲区参数非法。
    QC1DErrorImageRead = 4,     ///< 图像像素读取失败。
};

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
/// @return 返回初始化后的结果对象。
- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *_Nullable)rawBytes
                   symbology:(QC1DBarcodeType)symbology
                        quad:(QC1DQuad)quad
                 orientation:(double)orientation NS_DESIGNATED_INITIALIZER;

/// 不允许使用无参数初始化。
- (instancetype)init NS_UNAVAILABLE;

@end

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

NS_ASSUME_NONNULL_END