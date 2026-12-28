//
//  QCNativeVisionCommon.h
//  QcoreScanKit
//
//  Apple 原生视觉子模块公共错误定义。本模块只依赖系统框架（Vision / CoreImage /
//  CoreVideo / ARKit / UIKit），不引入任何第三方 SDK。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 原生视觉子模块错误域。
extern NSErrorDomain const QCNativeVisionErrorDomain;

/// 原生视觉子模块错误码。
typedef NS_ENUM(NSInteger, QCNativeVisionErrorCode) {
    /// 传入的 CGImage 为空或尺寸非法。
    QCNativeVisionErrorInvalidImage = 1,
    /// Vision 请求执行失败。
    QCNativeVisionErrorVisionFailed = 2,
    /// 当前系统或设备不支持该能力（例如非 TrueDepth 设备运行 ARKit 人脸网格）。
    QCNativeVisionErrorUnsupported = 3,
    /// 相机或 ARKit 会话不可用。
    QCNativeVisionErrorSessionUnavailable = 4
};

NS_ASSUME_NONNULL_END