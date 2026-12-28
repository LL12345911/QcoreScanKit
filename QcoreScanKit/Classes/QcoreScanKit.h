//
//  QcoreScanKit.h
//  QcoreScanKit
//
//  公共伞形头：导入核心二维码 API 与标准扫描页面。
//

#import "QCore.h"
#import "QCQR.h"
#import "QCQRCodec.h"
#if __has_include("QC1D.h")
#import "QC1D.h"
#endif
#if __has_include("QC2D.h")
#import "QC2D.h"
#endif
#import "QCScannerViewController.h"
#import "QCScannerOverlayView.h"
#import "UIImage+QCQRCode.h"
#if __has_include("QC1DScannerViewController.h")
#import "QC1DScannerViewController.h"
#endif
#if __has_include("QC2DScannerViewController.h")
#import "QC2DScannerViewController.h"
#endif
#if __has_include("QCMaxiCode.h")
#import "QCMaxiCode.h"
#endif
#if __has_include("QCMaxiCodeScannerViewController.h")
#import "QCMaxiCodeScannerViewController.h"
#endif
#if __has_include("QCWatermark.h")
#import "QCWatermark.h"
#endif
#if __has_include("QCBlindWatermark.h")
#import "QCBlindWatermark.h"
#endif
#if __has_include("QCBlindWatermarkAttack.h")
#import "QCBlindWatermarkAttack.h"
#endif
#if __has_include("QCBlindWatermarkRecovery.h")
#import "QCBlindWatermarkRecovery.h"
#endif
#if __has_include("QCWatermarkViewController.h")
#import "QCWatermarkViewController.h"
#endif
#if __has_include("QCMixedScannerViewController.h")
#import "QCMixedScannerViewController.h"
#endif
#if __has_include("QCNativeVision.h")
#import "QCNativeVision.h"
#endif
