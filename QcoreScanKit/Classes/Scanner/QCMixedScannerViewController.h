//
//  QCMixedScannerViewController.h
//  QcoreScanKit
//
//  混合码相机扫描页面：按帧依次调度 QR / 一维码（OneD）/ 矩阵二维码（PDF417、Data Matrix、Aztec）/
//  MaxiCode 解码，相册图片额外尝试隐藏式数字水印提取。
//  属于可选 MixedScanner 子模块，依赖 Scanner、OneD、TwoD、MaxiCode、Watermark，
//  不进入默认 subspec，也不改变现有独立扫描页的识别链路与性能。
//  宿主工程需在 Info.plist 中配置 NSCameraUsageDescription 相机权限说明。
//

#import <UIKit/UIKit.h>
#import "QCScannerOverlayView.h"

NS_ASSUME_NONNULL_BEGIN

@class QCMixedScannerViewController;

/// 混合扫码识别到的码类。
typedef NS_ENUM(NSInteger, QCMixedScanCodeKind) {
    QCMixedScanCodeKindQRCode = 0,    ///< QR Code。
    QCMixedScanCodeKindOneD = 1,      ///< 一维码（EAN-13 / UPC-A / Code 128 / Code 39 / ITF / Codabar）。
    QCMixedScanCodeKindTwoD = 2,      ///< 矩阵二维码（PDF417 / Data Matrix / Aztec）。
    QCMixedScanCodeKindMaxiCode = 3,  ///< MaxiCode。
    QCMixedScanCodeKindWatermark = 4, ///< 隐藏式数字水印（仅相册图片路径提取）。
};

/// 混合扫码统一识别结果。
@interface QCMixedScanResult : NSObject

/// 兼容保留的单结果回调：实现统一多结果方法后不会再接收成功结果；新接入请使用统一多结果方法。
/// 识别到的码类大类。
@property (nonatomic, readonly) QCMixedScanCodeKind kind;

/// 具体码制名称，例如 “QR Code”“Code 128”“PDF417”“Data Matrix”“Aztec”“MaxiCode”“水印码”。
@property (nonatomic, readonly, copy) NSString *symbologyName;

/// 解码文本。
@property (nonatomic, readonly, copy) NSString *text;

/// 一维码附加码文本（EAN-13 / UPC-A 附加码）；无附加码时为 nil。
@property (nonatomic, readonly, copy, nullable) NSString *addonText;

/// 对应子模块的原始结果对象（QCQRResult / QC1DResult / QC2DResult / QCMaxiCodeResult / QCWatermarkResult）。
@property (nonatomic, readonly, strong, nullable) id rawResult;

/// 构造统一结果。
/// @param kind 码类大类。
/// @param symbologyName 具体码制名称。
/// @param text 解码文本。
/// @param addonText 附加码文本，可为 nil。
/// @param rawResult 子模块原始结果对象，可为 nil。
/// @return 返回初始化后的结果对象。
- (instancetype)initWithKind:(QCMixedScanCodeKind)kind
                    symbologyName:(NSString *)symbologyName
                             text:(NSString *)text
                        addonText:(nullable NSString *)addonText
                        rawResult:(nullable id)rawResult NS_DESIGNATED_INITIALIZER;

/// 禁止使用默认初始化方法。
- (instancetype)init NS_UNAVAILABLE;

@end

/// 统一结果回调；识别成功与取消共用，回调均在主线程执行。
/// event == Results 时 results 为本次全部结果并用 source 区分相机/相册；event == Cancelled 时 results 为 nil。
typedef void (^QCMixedScannerResultsHandler)(NSArray<QCMixedScanResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event);

/// 混合扫码页代理回调，均在主线程执行。
@protocol QCMixedScannerViewControllerDelegate <NSObject>

@optional

/// 统一回调；相机实时扫码与相册选图共用，连续扫描模式下相机结果逐次回调。
/// 识别成功时 results 非空、event 为 Results；取消或关闭扫码页时 results 为 nil、event 为 Cancelled（source 固定 Camera）。
/// @param scanner 扫描页实例。
/// @param results 本次识别到的全部结果；取消时为 nil。
/// @param source 结果来源。
/// @param event 回调事件。
- (void)mixedScannerViewController:(QCMixedScannerViewController *)scanner
          didReceiveResults:(NSArray<QCMixedScanResult *> * _Nullable)results
                     source:(QCScanResultSource)source
                      event:(QCScanCallbackEvent)event;

@end

/// 混合码扫描页面：支持模态 present / 导航 push、连续扫描、手电筒与相册选图。
/// 实时帧优先识别 QR（保持首帧延迟），未命中时在后续帧轮转调度 TwoD / OneD / MaxiCode，
/// 避免每一帧同时跑全部解码器导致预览卡顿；相册静态图则顺序尝试全部码类与水印提取。
@interface QCMixedScannerViewController : UIViewController

/// 识别与取消回调代理，弱引用。
@property (nonatomic, weak, nullable) id<QCMixedScannerViewControllerDelegate> delegate;

/// 统一结果回调；识别成功与取消均通过本 block 投递。
/// 识别成功时 results 非空、source 区分相机/相册、event 为 Results；取消时 results 为 nil、event 为 Cancelled。
@property (nonatomic, copy, nullable) QCMixedScannerResultsHandler resultsHandler;

/// 是否连续扫描；默认 NO。为 NO 时识别到首个结果后回调并关闭页面。
@property (nonatomic, assign) BOOL continuousScan;

/// 连续扫描模式下两次识别的间隔（秒），默认 1.5；小于等于 0 时按 1.5 处理。
@property (nonatomic, assign) NSTimeInterval continuousScanInterval;

/// 实时帧单个解码阶段的时间预算（秒），默认 0.15；小于等于 0 时不限制。
/// 依次作用于 QR、TwoD、OneD；MaxiCode 无内建预算，按帧轮转低频尝试以控制耗时。
@property (nonatomic, assign) NSTimeInterval frameTimeBudget;

/// 相册静态图混合识别的总时间上限（秒），默认 15.0；小于等于 0 表示不限制。
@property (nonatomic, assign) NSTimeInterval albumDecodeTimeBudget;

/// 相册选图识别是否启用多码模式，默认 NO。
/// 设为 NO 时按 QR → TwoD → OneD → MaxiCode → 水印的优先级只返回首个有效结果，减少多码搜索与结果整理耗时；实时相机帧不受影响。
@property (nonatomic, assign) BOOL albumMultiCodeEnabled;

/// 相册选图识别最多返回的结果总数，默认 8，范围 1–16；仅 albumMultiCodeEnabled = YES 时生效。
/// 各码类均受该上限约束，达到上限后提前结束剩余码类识别。
@property (nonatomic, assign) NSInteger albumMaxResults;

/// 是否显示手电筒按钮；默认 YES，设备无手电筒时自动隐藏。
@property (nonatomic, assign) BOOL showsTorchButton;

/// 是否显示相册按钮；默认 YES。
@property (nonatomic, assign) BOOL showsAlbumButton;

/// 是否显示顶部返回按钮；默认 YES。
@property (nonatomic, assign) BOOL showsBackButton;

/// 顶部标题，默认“混合扫码”；设为空字符串时隐藏。
@property (nonatomic, copy) NSString *titleText;

/// 取景框下方提示文案。
@property (nonatomic, copy) NSString *hintText;

/// 顶部返回按钮与底部圆形按钮背景色，默认黑色 45% 透明。
@property (nonatomic, strong) UIColor *buttonBackgroundColor;

/// 顶部返回按钮与底部圆形按钮图标 / 文字颜色，默认白色。
@property (nonatomic, strong) UIColor *buttonTintColor;

/// 取景框最大宽度，默认 340pt。
@property (nonatomic, assign) CGFloat scanAreaMaxSide;

/// 取景框距离屏幕左右边缘的最小间距，默认 24pt。
@property (nonatomic, assign) CGFloat scanAreaHorizontalInset;

/// 取景框高度，默认 300pt。
@property (nonatomic, assign) CGFloat scanAreaHeight;

/// 取景框四角与扫描线强调色。
@property (nonatomic, strong) UIColor *accentColor;

/// 相机采集会话预设，默认 AVCaptureSessionPreset1920x1080；设备不支持时回退 High。
@property (nonatomic, copy) NSString *captureSessionPreset;

/// 相机目标采集帧率上限，默认 30；小于等于 0 表示使用设备默认帧率。
@property (nonatomic, assign) NSInteger preferredFramesPerSecond;

/// 最近一帧相机图像的处理耗时（秒，只读，用于性能监控）。
@property (atomic, assign, readonly) CFTimeInterval lastFrameProcessingDuration;

/// 开始相机权限检查并启动扫描；仅在页面可见时真正运行相机会话。
- (void)startScanning;

/// 停止扫描并停止相机会话。
- (void)stopScanning;

/// 关闭扫描页：触发取消回调，模态进入时 dismiss，导航栈进入时 pop。
- (void)closeScanner;

@end

NS_ASSUME_NONNULL_END