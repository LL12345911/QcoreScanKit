//
//  QCDemoSmartImageDecoder.h
//  QcoreScanKitDemo
//
//  智能识别引擎：依次尝试 QR、一维码、PDF417 / Data Matrix / Aztec、MaxiCode 并返回命中结果。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "QCDemoResultCardView.h"

NS_ASSUME_NONNULL_BEGIN

/// 智能识别的候选引擎顺序。
typedef NS_ENUM(NSInteger, QCDemoSmartEngineStep) {
    /// 标准 QR Code。
    QCDemoSmartEngineStepQR = 0,
    /// 一维码：EAN-13 / UPC-A / Code 128 / Code 39 / ITF / Codabar。
    QCDemoSmartEngineStepOneD = 1,
    /// PDF417 / Data Matrix / Aztec。
    QCDemoSmartEngineStepTwoD = 2,
    /// MaxiCode。
    QCDemoSmartEngineStepMaxiCode = 3,
    /// 候选引擎数量。
    QCDemoSmartEngineStepCount = 4,
};

/// 同步执行智能识别，内部不访问页面状态，适合在后台线程调用。
/// 判定规则：先尝试 QR，命中即返回；未命中时依次运行一维码、二维矩阵码、MaxiCode，
/// 二维引擎任意一个命中就采用二维结果，全部未命中才采用一维码结果。
/// @param image 已整理方向的图片。
/// @param multiCodeEnabled 是否启用多码识别；NO 时每个引擎只返回首个有效结果。
/// @param outEngineName 输出：命中引擎名称；未命中时为空字符串，可为 NULL。
/// @param outError 输出：最后一次未命中时的错误信息，可为 NULL。
/// @return 命中的结果卡片条目；未命中时返回空数组。
FOUNDATION_EXPORT NSArray<QCDemoResultItem *> *QCDemoSmartDecodeImage(CGImageRef image,
                                                                      BOOL multiCodeEnabled,
                                                                      NSString * _Nullable * _Nullable outEngineName,
                                                                      NSError * _Nullable * _Nullable outError);

NS_ASSUME_NONNULL_END
