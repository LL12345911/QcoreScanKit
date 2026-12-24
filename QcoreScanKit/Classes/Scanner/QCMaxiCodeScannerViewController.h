//
//  QCMaxiCodeScannerViewController.h
//  QcoreScanKit
//
//  独立的 MaxiCode 相机扫描页面：直接读取 AVCapture 视频帧 Y 平面并调用 MaxiCode 模块解码，
//  作为可选模块独立扫描入口，不参与 QR / OneD / TwoD 默认扫码链路，不影响现有能力与性能。
//  宿主工程需在 Info.plist 中配置 NSCameraUsageDescription 相机权限说明。
//

#import <UIKit/UIKit.h>
#import "QCScannerOverlayView.h"
#import "QCMaxiCode.h"

NS_ASSUME_NONNULL_BEGIN

@class QCMaxiCodeScannerViewController;

/// 统一结果回调；识别成功与取消共用，回调均在主线程执行。
/// event == Results 时 results 为本次全部结果并用 source 区分相机/相册；event == Cancelled 时 results 为 nil。
typedef void (^QCMaxiCodeScannerResultsHandler)(NSArray<QCMaxiCodeResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event);

/// MaxiCode 扫描页代理回调，均在主线程执行。
@protocol QCMaxiCodeScannerViewControllerDelegate <NSObject>

@optional

/// 统一回调；相机实时扫码与相册选图共用，连续扫描模式下相机结果逐次回调。
/// 识别成功时 results 非空、event 为 Results；取消或关闭扫码页时 results 为 nil、event 为 Cancelled（source 固定 Camera）。
/// @param scanner 扫描页实例。
/// @param results 本次识别到的全部结果；取消时为 nil。
/// @param source 结果来源。
/// @param event 回调事件。
- (void)maxiCodeScannerViewController:(QCMaxiCodeScannerViewController *)scanner
          didReceiveResults:(NSArray<QCMaxiCodeResult *> * _Nullable)results
                     source:(QCScanResultSource)source
                      event:(QCScanCallbackEvent)event;

@end

/// MaxiCode 相机扫描页面：支持模态 present / 导航 push、连续扫描、手电筒与相册选图。
@interface QCMaxiCodeScannerViewController : UIViewController

/// 识别与取消回调代理，弱引用。
@property (nonatomic, weak, nullable) id<QCMaxiCodeScannerViewControllerDelegate> delegate;

/// 统一结果回调；识别成功与取消均通过本 block 投递。
/// 识别成功时 results 非空、source 区分相机/相册、event 为 Results；取消时 results 为 nil、event 为 Cancelled。
@property (nonatomic, copy, nullable) QCMaxiCodeScannerResultsHandler resultsHandler;

/// 是否连续扫描；默认 NO。为 NO 时识别到首个结果后回调并关闭页面。
@property (nonatomic, assign) BOOL continuousScan;

/// 连续扫描模式下两次识别的间隔（秒），默认 1.5；小于等于 0 时按 1.5 处理。
@property (nonatomic, assign) NSTimeInterval continuousScanInterval;

/// 是否显示手电筒按钮；默认 YES，设备无手电筒时自动隐藏。
@property (nonatomic, assign) BOOL showsTorchButton;

/// 是否显示相册按钮；默认 YES。
@property (nonatomic, assign) BOOL showsAlbumButton;

/// 是否显示顶部返回按钮；默认 YES。
@property (nonatomic, assign) BOOL showsBackButton;

/// 顶部标题，默认“扫描 MaxiCode”；设为空字符串时隐藏。
@property (nonatomic, copy) NSString *titleText;

/// 取景框下方提示文案，默认“将 MaxiCode 完整放入框内，支持 0° / 180° 自动识别”。
@property (nonatomic, copy) NSString *hintText;

/// 顶部返回按钮与底部圆形按钮背景色，默认黑色 45% 透明。
@property (nonatomic, strong) UIColor *buttonBackgroundColor;

/// 顶部返回按钮与底部圆形按钮图标颜色，默认白色。
@property (nonatomic, strong) UIColor *buttonTintColor;

/// 取景框最大宽度，默认 300pt。
@property (nonatomic, assign) CGFloat scanAreaMaxSide;

/// 取景框距离屏幕左右边缘的最小间距，默认 24pt。
@property (nonatomic, assign) CGFloat scanAreaHorizontalInset;

/// 取景框高度，默认 240pt。
@property (nonatomic, assign) CGFloat scanAreaHeight;

/// 取景框四角与扫描线强调色。
@property (nonatomic, strong) UIColor *accentColor;

/// 相机采集会话预设，默认 AVCaptureSessionPreset1280x720；设备不支持时回退 High。
@property (nonatomic, copy) NSString *captureSessionPreset;

/// 相机目标采集帧率上限，默认 30；小于等于 0 表示设备默认帧率。
@property (nonatomic, assign) NSInteger preferredFramesPerSecond;

/// 最近一帧 Y 平面扫描耗时（秒，只读，用于性能监控）。
@property (atomic, assign, readonly) CFTimeInterval lastFrameProcessingDuration;

/// 开始相机权限检查并启动扫描；仅在页面可见且有权限时真正运行相机会话。
- (void)startScanning;

/// 停止扫描并停止相机会话。
- (void)stopScanning;

/// 关闭扫描页：触发取消回调，模态进入时 dismiss，导航栈进入时 pop。
- (void)closeScanner;

@end

NS_ASSUME_NONNULL_END
