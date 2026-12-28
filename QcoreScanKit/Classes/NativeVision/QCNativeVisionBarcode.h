//
//  QCNativeVisionBarcode.h
//  QcoreScanKit
//
//  基于 Vision `VNDetectBarcodesRequest` 的条码识别封装，不依赖第三方 SDK。
//  注意：Vision 原生不支持 MaxiCode；MaxiCode 请继续使用 QcoreScanKit/MaxiCode。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Vision/Vision.h>

NS_ASSUME_NONNULL_BEGIN

/// Vision 检测到的单个条码结果。
@interface QCNativeVisionBarcodeResult : NSObject

/// 条码字符串载荷；部分码制或二进制载荷可能为空。
@property (nonatomic, copy, readonly) NSString *payload;

/// 条码原始字节载荷；iOS 17 以下会使用 payload 的 UTF-8 数据作为回退，可能为空。
@property (nonatomic, copy, readonly, nullable) NSData *payloadRawData;

/// Vision 码制标识（VNBarcodeSymbology 原始值，例如 @"QR"、"EAN13"）。
@property (nonatomic, copy, readonly) NSString *symbology;

/// 面向展示的码制名称（例如 @"QR Code"、"EAN-13"）。
@property (nonatomic, copy, readonly) NSString *symbologyDisplayName;

/// 识别置信度，范围 [0, 1]。
@property (nonatomic, assign, readonly) float confidence;

/// 条码边界框，坐标为像素坐标、左上角为原点、y 轴向下。
@property (nonatomic, assign, readonly) CGRect boundingBox;

/// 条码四个角点（topLeft / topRight / bottomRight / bottomLeft），像素坐标、左上原点。
@property (nonatomic, copy, readonly) NSArray<NSValue *> *cornerPoints;

/// 是否为 GS1 应用数据载体（iOS 17+ 有效，否则为 NO）。
@property (nonatomic, assign, readonly) BOOL isGS1DataCarrier;

/// 是否为反色条码（iOS 17+ 有效，否则为 NO）。
@property (nonatomic, assign, readonly) BOOL isColorInverted;

@end

/// 原生条码识别器。
@interface QCNativeVisionBarcodeScanner : NSObject

/// 在 CGImage 中识别全部 Vision 支持的条码。
/// @param image 待识别图片，需为正向像素方向。
/// @param symbologies 指定要识别的码制；传 nil 或空数组时识别 Vision 支持的全部码制。
/// @param error 失败时返回错误。
/// @return 识别结果数组，按 Vision 返回顺序；无结果返回空数组，失败返回 nil。
- (nullable NSArray<QCNativeVisionBarcodeResult *> *)detectInCGImage:(CGImageRef)image
                                                           symbologies:(nullable NSArray<VNBarcodeSymbology> *)symbologies
                                                                 error:(NSError **)error;

/// 将 Vision 码制标识转换为展示名称。
+ (NSString *)displayNameForSymbology:(VNBarcodeSymbology)symbology;

@end

NS_ASSUME_NONNULL_END