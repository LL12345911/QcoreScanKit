//
//  QC2DScannerViewController.h
//  QcoreScanKit
//
//  独立的二维码相机扫描页面：直接读取 AVCapture 视频帧 Y 平面并调用 TwoD 模块解码
//  PDF417 / Data Matrix / Aztec，与 QR 核心及 OneD 扫描页链路解耦，不影响现有识别能力与性能。
//  宿主工程需在 Info.plist 中配置 NSCameraUsageDescription 相机权限说明。
//

#import <UIKit/UIKit.h>
#import "QCScannerOverlayView.h"
#import "QC2D.h"

NS_ASSUME_NONNULL_BEGIN

@class QC2DScannerViewController;

/// 二维码扫描完成回调；取消扫描时 result 为 nil。回调均在主线程执行。
typedef void (^QC2DScannerCompletion)(QC2DResult * _Nullable result);

/// 统一结果回调；results 为本次识别到的全部结果，source 区分实时相机与相册选图；回调均在主线程执行。
/// 设置后，相机与相册结果均通过本 block 投递，不再触发 completion / delegate。
typedef void (^QC2DScannerResultsHandler)(NSArray<QC2DResult *> *results, QCScanResultSource source);

/// 二维码扫描页代理回调，均在主线程执行。
@protocol QC2DScannerViewControllerDelegate <NSObject>

@optional

/// 兼容保留的单结果回调：实现统一多结果方法后不会再接收成功结果；新接入请使用统一多结果方法。
/// 识别到二维码。连续扫描模式下每次识别成功都会回调。
/// @param scanner 扫描页实例。
/// @param result 识别结果。
- (void)twoDScannerViewController:(QC2DScannerViewController *)scanner
              didRecognizeResult:(QC2DResult *)result;

/// 统一多结果回调；相机实时扫码与相册选图共用，source 区分来源。连续扫描模式下相机结果逐次回调。
/// 与旧版单结果方法同时实现时本方法优先，旧方法不再接收成功结果；取消仍通过旧版取消方法回调。
/// @param results 本次识别到的全部结果（相机通常为 1 条，相册为全部结果）。
/// @param source 结果来源。
- (void)twoDScannerViewController:(QC2DScannerViewController *)scanner
            didRecognizeResults:(NSArray<QC2DResult *> *)results
                         source:(QCScanResultSource)source;

/// 用户点击返回按钮或调用 closeScanner 取消扫描。
/// @param scanner 扫描页实例。
- (void)twoDScannerViewControllerDidCancel:(QC2DScannerViewController *)scanner;

@end

/// 二维码相机扫描页面：支持模态 present / 导航 push、连续扫描、码制筛选、手电筒与相册选图。
@interface QC2DScannerViewController : UIViewController

/// 识别与取消回调代理，弱引用。
@property (nonatomic, weak, nullable) id<QC2DScannerViewControllerDelegate> delegate;

/// 兼容保留的单结果 Block 回调；取消时传入 nil。新接入请使用 resultsHandler；与 delegate 可同时使用。
@property (nonatomic, copy, nullable) QC2DScannerCompletion completion;

/// 统一结果回调；优先级：本 block > delegate 统一多结果方法 > 旧 completion / 旧 delegate 单结果。
/// 相机实时扫码返回单元素数组（source = Camera），相册多码返回全部结果（source = Album）。
/// 非连续模式下回调后页面自动关闭，连续模式下返回相机继续扫描。
@property (nonatomic, copy, nullable) QC2DScannerResultsHandler resultsHandler;

/// 二维码解码选项；默认识别全部支持码制、单结果、不限制总耗时。
/// 实时帧扫描时 `timeBudgetMs` 会被 `frameTimeBudget` 覆盖。
@property (nonatomic, assign) QC2DOptions scanOptions;

/// 是否连续扫描；默认 NO。为 NO 时识别到首个结果后回调并关闭页面。
@property (nonatomic, assign) BOOL continuousScan;

/// 连续扫描模式下两次识别的间隔（秒），默认 1.5；小于等于 0 时按 1.5 处理。
@property (nonatomic, assign) NSTimeInterval continuousScanInterval;

/// 单帧扫描时间预算（秒），默认 0.12；小于等于 0 时不限制。
@property (nonatomic, assign) NSTimeInterval frameTimeBudget;

/// 是否显示手电筒按钮；默认 YES，设备无手电筒时自动隐藏。
@property (nonatomic, assign) BOOL showsTorchButton;

/// 是否显示相册按钮；默认 YES。
@property (nonatomic, assign) BOOL showsAlbumButton;

/// 是否显示顶部返回按钮；默认 YES。
@property (nonatomic, assign) BOOL showsBackButton;

/// 顶部标题，默认“扫描二维码”；设为空字符串时隐藏。
@property (nonatomic, copy) NSString *titleText;

/// 取景框下方提示文案，默认“将 PDF417 / Data Matrix / Aztec 码完整放入框内，即可自动扫描”。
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
