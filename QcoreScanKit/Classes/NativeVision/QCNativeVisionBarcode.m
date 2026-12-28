//
//  QCNativeVisionBarcode.m
//  QcoreScanKit
//

#import "QCNativeVisionBarcode.h"
#import "QCNativeVisionInternal.h"

@interface QCNativeVisionBarcodeResult ()
@property (nonatomic, copy, readwrite) NSString *payload;
@property (nonatomic, copy, readwrite, nullable) NSData *payloadRawData;
@property (nonatomic, copy, readwrite) NSString *symbology;
@property (nonatomic, copy, readwrite) NSString *symbologyDisplayName;
@property (nonatomic, assign, readwrite) float confidence;
@property (nonatomic, assign, readwrite) CGRect boundingBox;
@property (nonatomic, copy, readwrite) NSArray<NSValue *> *cornerPoints;
@property (nonatomic, assign, readwrite) BOOL isGS1DataCarrier;
@property (nonatomic, assign, readwrite) BOOL isColorInverted;
@end

@implementation QCNativeVisionBarcodeResult
@end

@implementation QCNativeVisionBarcodeScanner

- (nullable NSArray<QCNativeVisionBarcodeResult *> *)detectInCGImage:(CGImageRef)image
                                                           symbologies:(nullable NSArray<VNBarcodeSymbology> *)symbologies
                                                                 error:(NSError **)error {
    if (!QCNativeVisionValidateImage(image, error)) {
        return nil;
    }

    VNDetectBarcodesRequest *request = [[VNDetectBarcodesRequest alloc] init];
    if (symbologies.count > 0) {
        request.symbologies = symbologies;
    }

    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    NSError *visionError = nil;
    if (![handler performRequests:@[request] error:&visionError]) {
        if (error != NULL) {
            *error = QCNativeVisionErrorFromVision(visionError, @"条码识别请求失败");
        }
        return nil;
    }

    CGFloat width = (CGFloat)CGImageGetWidth(image);
    CGFloat height = (CGFloat)CGImageGetHeight(image);
    NSArray<VNBarcodeObservation *> *observations = request.results ?: @[];
    NSMutableArray<QCNativeVisionBarcodeResult *> *results = [NSMutableArray arrayWithCapacity:observations.count];

    for (VNBarcodeObservation *observation in observations) {
        QCNativeVisionBarcodeResult *item = [[QCNativeVisionBarcodeResult alloc] init];
        item.payload = observation.payloadStringValue ?: @"";
        if (@available(iOS 17.0, *)) {
            item.payloadRawData = observation.payloadData;
        }
        if (item.payloadRawData == nil && item.payload.length > 0) {
            item.payloadRawData = [item.payload dataUsingEncoding:NSUTF8StringEncoding];
        }
        item.symbology = observation.symbology ?: @"";
        item.symbologyDisplayName = [QCNativeVisionBarcodeScanner displayNameForSymbology:observation.symbology];
        item.confidence = observation.confidence;
        item.boundingBox = QCNativeVisionPixelRectFromNormalized(observation.boundingBox, width, height);

        CGPoint cornerPoints[4] = {
            QCNativeVisionPixelPointFromNormalized(observation.topLeft, width, height),
            QCNativeVisionPixelPointFromNormalized(observation.topRight, width, height),
            QCNativeVisionPixelPointFromNormalized(observation.bottomRight, width, height),
            QCNativeVisionPixelPointFromNormalized(observation.bottomLeft, width, height)
        };
        item.cornerPoints = QCNativeVisionPixelPointsFromNormalized(cornerPoints, 4, width, height);

        if (@available(iOS 17.0, *)) {
            item.isGS1DataCarrier = observation.isGS1DataCarrier;
            item.isColorInverted = observation.isColorInverted;
        }
        [results addObject:item];
    }
    return [results copy];
}

+ (NSString *)displayNameForSymbology:(VNBarcodeSymbology)symbology {
    if (symbology == nil) {
        return @"Unknown";
    }
    if ([symbology isEqualToString:VNBarcodeSymbologyQR]) return @"QR Code";
    if ([symbology isEqualToString:VNBarcodeSymbologyMicroQR]) return @"Micro QR";
    if ([symbology isEqualToString:VNBarcodeSymbologyAztec]) return @"Aztec";
    if ([symbology isEqualToString:VNBarcodeSymbologyCode128]) return @"Code 128";
    if ([symbology isEqualToString:VNBarcodeSymbologyCode39]) return @"Code 39";
    if ([symbology isEqualToString:VNBarcodeSymbologyCode39Checksum]) return @"Code 39 Checksum";
    if ([symbology isEqualToString:VNBarcodeSymbologyCode39FullASCII]) return @"Code 39 Full ASCII";
    if ([symbology isEqualToString:VNBarcodeSymbologyCode39FullASCIIChecksum]) return @"Code 39 Full ASCII Checksum";
    if ([symbology isEqualToString:VNBarcodeSymbologyCode93]) return @"Code 93";
    if ([symbology isEqualToString:VNBarcodeSymbologyCode93i]) return @"Code 93i";
    if ([symbology isEqualToString:VNBarcodeSymbologyDataMatrix]) return @"Data Matrix";
    if ([symbology isEqualToString:VNBarcodeSymbologyEAN8]) return @"EAN-8";
    if ([symbology isEqualToString:VNBarcodeSymbologyEAN13]) return @"EAN-13";
    if ([symbology isEqualToString:VNBarcodeSymbologyUPCE]) return @"UPC-E";
    if ([symbology isEqualToString:VNBarcodeSymbologyI2of5]) return @"ITF";
    if ([symbology isEqualToString:VNBarcodeSymbologyI2of5Checksum]) return @"ITF Checksum";
    if ([symbology isEqualToString:VNBarcodeSymbologyITF14]) return @"ITF-14";
    if ([symbology isEqualToString:VNBarcodeSymbologyPDF417]) return @"PDF417";
    if ([symbology isEqualToString:VNBarcodeSymbologyMicroPDF417]) return @"Micro PDF417";
    if ([symbology isEqualToString:VNBarcodeSymbologyCodabar]) return @"Codabar";
    if ([symbology isEqualToString:VNBarcodeSymbologyGS1DataBar]) return @"GS1 DataBar";
    if ([symbology isEqualToString:VNBarcodeSymbologyGS1DataBarExpanded]) return @"GS1 DataBar Expanded";
    if ([symbology isEqualToString:VNBarcodeSymbologyGS1DataBarLimited]) return @"GS1 DataBar Limited";
    if (@available(iOS 17.0, *)) {
        if ([symbology isEqualToString:VNBarcodeSymbologyMSIPlessey]) return @"MSI Plessey";
    }
    return symbology;
}

@end