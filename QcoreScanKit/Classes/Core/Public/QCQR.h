//
//  QCQR.h
//  QCore
//
//  顶层 QR 码检测与解码公开 API。对应 Go 版 qore 包（qore.go）：
//  Decode / DecodeAll / DecodeFile / DecodeRawFile、Result / Options / ErrNotFound。
//  输入图像在 Apple 平台以 CGImageRef（或预提取的 QCGrayImage）表示。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "QCGeom.h"
#import "QCImage.h"
#import "QCDetector.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 类型

/// 图像像素坐标系中的二维点（对应 Go qore.Point）。
typedef struct {
    double x;
    double y;
} QCQRPoint;

/// QR 检测 / 解码选项（对应 Go qore.Options，并扩展识别强度 effort）。
typedef struct {
    BOOL multi;                        ///< 尝试解码多个二维码
    BOOL pureBarcode;                  ///< 纯条码模式（输入仅含 QR，无静区）
    int maxResults;                    ///< > 0 时限制返回结果数
    BOOL returnUnreadableDetections;   ///< 返回检测到但无法解码的结果
    QCDetectorEffort effort;           ///< 识别强度；默认 Balanced，实时视频可设 Fast，相册静态图可设 Deep
    double timeBudgetMs;               ///< 本次检测时间预算（毫秒）；<= 0 表示不限制，超时后返回当前已得结果
} QCQROptions;

/// 推荐默认选项：仅 multi = YES（对应 Go DefaultOptions）。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCQROptions QCQROptionsDefault(void);

/// 顶层错误域。
FOUNDATION_EXPORT NSErrorDomain const QCoreErrorDomain;

/// 顶层错误码。
typedef NS_ENUM(NSInteger, QCoreErrorCode) {
    /// 未找到可解码的二维码，localizedDescription 为 "qore: no QR code found"。
    QCoreErrorNotFound = 1,
    /// 输入图像为 nil / NULL，localizedDescription 为 "qore: nil image"。
    QCoreErrorNilImage = 2,
    /// 文件打开或图像解码失败，localizedDescription 为底层原因。
    QCoreErrorImageRead = 3,
    /// 生成参数非法（空文本、非法版本、尺寸或静区超出范围等）。
    QCoreErrorInvalidArgument = 4,
    /// 文本内容超过所选/最高 QR 版本容量。
    QCoreErrorEncodeTooLong = 5,
    /// 生成的图片数据写出失败。
    QCoreErrorImageWrite = 6,
};

#pragma mark - 结果

/// 单个检测或解码结果（对应 Go qore.Result）。
@interface QCQRResult : NSObject

/// 解码文本（未解码为空字符串）。
@property (nonatomic, readonly, copy) NSString *text;

/// 原始解码字节（Go raw_bytes，未解码或为空时 nil）。
@property (nonatomic, readonly, copy, nullable) NSData *rawBytes;

/// 四角像素坐标，顺序 TL, TR, BR, BL。
@property (nonatomic, readonly) QCQuad quad;

/// QR 版本 1..40；未解码为 0。
@property (nonatomic, readonly) int version;

/// 纠错等级名 "L"/"M"/"Q"/"H"；未解码为空字符串。
@property (nonatomic, readonly, copy) NSString *ecLevel;

/// 沿 TL -> TR 边的方向角（度），范围 (-180, 180]。
@property (nonatomic, readonly) double orientation;

/// 是否成功解码。
@property (nonatomic, readonly) BOOL decoded;

/// 取 points[index]（0=TL,1=TR,2=BR,3=BL）的 QCQRPoint 形式。
/// @param index 索引值。
/// @return 返回计算结果结构体。
- (QCQRPoint)pointAtIndex:(NSInteger)index;

/// 转为与 Go encoding/json 字段名一致的字典：
/// text / raw_bytes(base64，空则省略) / points / version(0 省略) / ec_level("" 省略) / orientation / decoded。
/// @return 返回结果字典；失败时返回 nil。
- (NSDictionary<NSString *, id> *)jsonDictionary;

/// 使用指定参数初始化对象实例。
/// @param text 输入文本。
/// @param rawBytes 原始字节数据。
/// @param quad 二维码四角坐标。
/// @param version 二维码版本号（1..40）。
/// @param ecLevel 纠错等级。
/// @param orientation 方向角（度）。
/// @param decoded 是否已成功解码。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *_Nullable)rawBytes
                        quad:(QCQuad)quad
                     version:(int)version
                     ecLevel:(NSString *)ecLevel
                 orientation:(double)orientation
                     decoded:(BOOL)decoded NS_DESIGNATED_INITIALIZER;
/// 初始化对象实例。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)init NS_UNAVAILABLE;

@end

#pragma mark - 顶层 API（qore.go）

/// 检测并解码图像中第一个可读二维码（对应 Go Decode）。
/// opts 为 NULL 时 multi = NO 且 maxResults = 1。
/// @param image 输入图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param error 未找到时为 QCoreErrorNotFound；image 为 NULL 时为 QCoreErrorNilImage。
/// @return 解码结果，失败返回 nil。
FOUNDATION_EXPORT QCQRResult *_Nullable QCQRDecode(CGImageRef _Nullable image,
                                                   const QCQROptions *_Nullable opts,
                                                   NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decode(_:options:error:));

/// 检测并解码全部二维码（对应 Go DecodeAll）。
/// opts 为 NULL 时仅 multi = YES。
/// @param image 输入图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param error 仅 image 为 NULL 时填充 QCoreErrorNilImage。
/// @return 返回结果数组；未找到二维码时返回空数组，输入无效或读取失败时返回 nil。
FOUNDATION_EXPORT NSArray<QCQRResult *> *_Nullable QCQRDecodeAll(CGImageRef _Nullable image,
                                                                 const QCQROptions *_Nullable opts,
                                                                 NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeAll(_:options:error:));

/// 从文件读取图像（按 JPEG EXIF 方向校正）并解码全部二维码（对应 Go DecodeFile）。
/// @param path 文件路径。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回结果数组；未找到二维码时返回空数组，输入无效或读取失败时返回 nil。
FOUNDATION_EXPORT NSArray<QCQRResult *> *_Nullable QCQRDecodeFile(NSString *path,
                                                                  const QCQROptions *_Nullable opts,
                                                                  NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeFile(_:options:error:));

/// 从文件读取图像但不做 EXIF 方向校正，并解码全部二维码（对应 Go DecodeRawFile）。
/// @param path 文件路径。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回结果数组；未找到二维码时返回空数组，输入无效或读取失败时返回 nil。
FOUNDATION_EXPORT NSArray<QCQRResult *> *_Nullable QCQRDecodeRawFile(NSString *path,
                                                                     const QCQROptions *_Nullable opts,
                                                                     NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeRawFile(_:options:error:));

#pragma mark - 灰度图入口（供测试与内部复用）

/// 对预提取的灰度图执行 Decode 语义。gray 为 nil 时报 QCoreErrorNilImage。
/// @param gray 预提取的灰度图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCQRResult *_Nullable QCQRDecodeGray(QCGrayImage *_Nullable gray,
                                                       const QCQROptions *_Nullable opts,
                                                       NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeGray(_:options:error:));

/// 对预提取的灰度图执行 DecodeAll 语义。gray 为 nil 时报 QCoreErrorNilImage。
/// @param gray 预提取的灰度图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回结果数组；未找到二维码时返回空数组，输入无效或读取失败时返回 nil。
FOUNDATION_EXPORT NSArray<QCQRResult *> *_Nullable QCQRDecodeAllGray(QCGrayImage *_Nullable gray,
                                                                     const QCQROptions *_Nullable opts,
                                                                     NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(decodeAllGray(_:options:error:));

NS_ASSUME_NONNULL_END