//
//  QCoreScanner.h
//  QcoreScanKit
//
//  Swift Package 聚合公开头：与 CocoaPods 伞形头 Classes/QcoreScanKit.h 保持一致，
//  按模块可用性条件导入 Core、OneD、TwoD、扫描页及可选模块（MaxiCode / Watermark / MixedScanner）。
//  CocoaPods 集成仍使用 QcoreScanKit.h，本文件仅用于 SwiftPM 模块导出。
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
