//
//  QCNativeVisionFaceMeshTracker.h
//  QcoreScanKit
//
//  基于 ARKit `ARFaceAnchor` 的实时人脸网格（约 1220 个顶点 + 表情系数）封装。
//
//  限制说明：
//  1. Apple 原生没有“静态照片人脸网格”的等价 API；ML Kit Face Mesh 在 iOS 也无官方支持。
//  2. 本类通过 ARKit 前置 TrueDepth 相机实时追踪人脸，仅支持 iPhone X 及后续支持
//     Face Tracking 的真机设备；模拟器与不支持 ARKit 人脸追踪的设备会返回
//     QCNativeVisionErrorUnsupported。
//  3. 需要宿主 App 在 Info.plist 配置 NSCameraUsageDescription，并在合适的界面中展示相机预览
//     （例如 ARSCNView / ARView）；本类只负责会话与网格数据回调。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ARKit/ARKit.h>
#import <simd/simd.h>

NS_ASSUME_NONNULL_BEGIN

@class QCNativeVisionFaceMeshTracker;

/// 单帧人脸网格结果。
@interface QCNativeVisionFaceMeshResult : NSObject

/// 人脸网格顶点数量（ARKit 标准拓扑为 1220）。
@property (nonatomic, assign, readonly) NSUInteger vertexCount;

/// 投影到视口坐标系（左上角原点，单位 point）的顶点数组，元素为 NSValue 包装的 CGPoint。
/// 数组长度与 vertexCount 一致。
@property (nonatomic, copy, readonly) NSArray<NSValue *> *projectedPoints;

/// 表情混合系数（ARBlendShapeLocation -> NSNumber），例如 mouthSmileLeft、eyeBlinkLeft。
@property (nonatomic, copy, readonly) NSDictionary<NSString *, NSNumber *> *blendShapes;

/// 人脸锚点在 ARKit 世界坐标系中的变换矩阵。
@property (nonatomic, assign, readonly) simd_float4x4 transform;

/// 当前帧人脸锚点是否处于正常追踪状态。
@property (nonatomic, assign, readonly) BOOL isTracked;

@end

/// 人脸网格追踪器代理，回调在主线程。
@protocol QCNativeVisionFaceMeshTrackerDelegate <NSObject>

@optional

/// 每帧检测到人脸网格时回调。
- (void)faceMeshTracker:(QCNativeVisionFaceMeshTracker *)tracker
      didUpdateFaceMesh:(QCNativeVisionFaceMeshResult *)faceMesh;

/// 当前帧未检测到人脸时回调。
- (void)faceMeshTrackerDidLoseFaceTracking:(QCNativeVisionFaceMeshTracker *)tracker;

/// 会话异常中断或失败时回调。
- (void)faceMeshTracker:(QCNativeVisionFaceMeshTracker *)tracker
       didFailWithError:(NSError *)error;

@end

/// ARKit 实时人脸网格追踪器。
@interface QCNativeVisionFaceMeshTracker : NSObject

/// 当前设备是否支持 ARKit 人脸追踪（TrueDepth 真机）。
+ (BOOL)isFaceMeshSupported;

/// 代理对象，弱引用。
@property (nonatomic, weak, nullable) id<QCNativeVisionFaceMeshTrackerDelegate> delegate;

/// 投影使用的视口尺寸（单位 point），默认 375x812；宿主应在布局变化时更新。
@property (nonatomic, assign) CGSize viewportSize;

/// 会话是否正在运行。
@property (nonatomic, assign, readonly, getter=isRunning) BOOL running;

/// 启动人脸追踪会话；需要在支持的真机设备上调用。
/// @param error 不支持或启动失败时返回错误。
/// @return 是否启动成功。
- (BOOL)startWithError:(NSError **)error;

/// 停止会话并释放相机占用。
- (void)stop;

@end

NS_ASSUME_NONNULL_END