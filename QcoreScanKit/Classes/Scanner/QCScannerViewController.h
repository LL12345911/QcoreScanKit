//
//  QCScannerViewController.h
//  QcoreScanKit
//
//  开箱即用的标准二维码扫描页面。
//  宿主工程需在 Info.plist 中配置 NSCameraUsageDescription 相机权限说明；
//  相册选择使用 PHPickerViewController，无需申请相册权限。
//  扫描图标随 Pod 资源包 QcoreScanKit.bundle 分发，读取失败时回退 SF Symbols；遮罩/取景框/扫描线均由代码绘制。
//

#import <UIKit/UIKit.h>
#import "QCQR.h"
#import "QCScannerOverlayView.h"

NS_ASSUME_NONNULL_BEGIN

@class QCScannerViewController;

/// 统一结果回调；识别成功与取消共用，回调均在主线程执行。
/// event == Results 时 results 为本次全部结果并用 source 区分相机/相册；event == Cancelled 时 results 为 nil。
typedef void (^QCScannerResultsHandler)(NSArray<QCQRResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event);

/// 实时相机帧识别策略。
typedef NS_ENUM(NSInteger, QCScannerLiveScanMode) {
    /// 自适应（默认）：前 2 帧用 Fast；连续失败后升级 Balanced；持续失败时按帧周期尝试 Deep，且受单帧时间预算约束。
    QCScannerLiveScanModeAuto = 0,
    /// 实时帧固定使用 Fast，延迟最低。
    QCScannerLiveScanModeFast = 1,
    /// 严格使用 qrOptions 的配置（含 effort 与 timeBudgetMs），不自动切换档位。
    QCScannerLiveScanModeFixed = 2,
};

/// 多码场景（同屏识别到多个二维码）时的结果返回策略，可通过 qrOptions.multi = YES 启用多码检测。
typedef NS_ENUM(NSInteger, QCScannerMultiCodeStrategy) {
    /// 自动返回：优先选择离画面中心最近的二维码；距离相同时取包围盒面积更大的结果。
    QCScannerMultiCodeStrategyNearestCenter = 0,
    /// 自动返回：优先选择包围盒面积最大的二维码；面积相同时取离画面中心更近的结果。
    QCScannerMultiCodeStrategyLargest = 1,
    /// 点选返回（默认）：多码场景不自动回调，在预览上绘制可点击的候选框，跨帧累计已解出的候选，
    /// 用户点击某个候选后才回调该结果；业务方也可关闭内置候选框，通过 multiCodeCandidatesHandler
    /// 自行展示列表并调用 selectMultiCodeResult: 完成选择。仅检测到单个二维码时仍直接回调。
    QCScannerMultiCodeStrategyManual = 2,
};

/// 多码候选回调类型。candidates 为多码场景下当前已解出的候选（1 个及以上，随跨帧识别补齐），坐标为相机图像像素坐标。
typedef void (^QCScannerMultiCodeCandidatesHandler)(QCScannerViewController *scanner,
                                                    NSArray<QCQRResult *> *candidates);

/// 扫描页代理回调，均在主线程执行。
@protocol QCScannerViewControllerDelegate <NSObject>

@optional

/// 统一回调；相机实时扫码与相册选图共用，连续扫描模式下相机结果逐次回调。
/// 识别成功时 results 非空、event 为 Results；取消或关闭扫码页时 results 为 nil、event 为 Cancelled（source 固定 Camera）。
/// @param scanner 扫描页实例。
/// @param results 本次识别到的全部结果；取消时为 nil。
/// @param source 结果来源。
/// @param event 回调事件。
- (void)scannerViewController:(QCScannerViewController *)scanner
          didReceiveResults:(NSArray<QCQRResult *> * _Nullable)results
                     source:(QCScanResultSource)source
                      event:(QCScanCallbackEvent)event;

@end

/// 标准二维码扫描页面：支持模态 present 与 UINavigationController push 两种进入方式，
/// 提供相机实时预览、取景框动画、手电筒、相册选图与权限引导。
@interface QCScannerViewController : UIViewController

/// 识别与取消回调代理，弱引用。
@property (nonatomic, weak, nullable) id<QCScannerViewControllerDelegate> delegate;

/// 统一结果回调；识别成功与取消均通过本 block 投递。
/// 识别成功时 results 非空、source 区分相机/相册、event 为 Results；取消时 results 为 nil、event 为 Cancelled。
@property (nonatomic, copy, nullable) QCScannerResultsHandler resultsHandler;

/// 是否连续扫描；默认 NO。为 NO 时识别到首个结果后停止；为 YES 时每次识别成功均回调，并按间隔恢复扫描。
/// 连续扫描关闭页面时仍会触发统一回调（event == Cancelled、results 为 nil），业务方如需保留已扫描结果应自行累计处理。
@property (nonatomic, assign) BOOL continuousScan;

/// 连续扫描模式下两次识别的间隔（秒），默认 1.5；小于等于 0 时按 1.5 处理。
@property (nonatomic, assign) NSTimeInterval continuousScanInterval;

/// 是否显示手电筒按钮；默认 YES。设备无手电筒时自动隐藏。
@property (nonatomic, assign) BOOL showsTorchButton;

/// 是否显示相册按钮；默认 YES。
@property (nonatomic, assign) BOOL showsAlbumButton;

/// 是否显示顶部返回按钮；默认 YES。
@property (nonatomic, assign) BOOL showsBackButton;

/// 自定义返回按钮图片；nil 时使用资源包 scankit_back，失败回退 SF Symbols。图片按 22pt 适配。
@property (nonatomic, strong, nullable) UIImage *backButtonImage;

/// 返回按钮标题；nil 或空字符串时仅显示图片。设置后与图片组合显示，按钮宽度随内容自适应。
@property (nonatomic, copy, nullable) NSString *backButtonTitle;

/// 返回按钮无障碍文案；nil 时根据标题或默认“关闭”自动生成。
@property (nonatomic, copy, nullable) NSString *backButtonAccessibilityLabel;

/// 返回按钮点击回调；设置后替换默认关闭行为，需要在回调中自行调用 closeScanner。
@property (nonatomic, copy, nullable) void (^backButtonTapHandler)(QCScannerViewController *scanner);

/// 手电筒关闭状态自定义图片；nil 时使用资源包 light_off 或 SF Symbols。
@property (nonatomic, strong, nullable) UIImage *torchButtonImage;

/// 手电筒开启状态自定义图片；nil 时使用资源包 light_on 或 SF Symbols。
@property (nonatomic, strong, nullable) UIImage *torchButtonOnImage;

/// 手电筒按钮标题；为兼容旧调用保留，当前界面不再展示按钮下方标题。
@property (nonatomic, copy) NSString *torchButtonTitle;

/// 相册按钮自定义图片；nil 时使用资源包 scankit_album 或 SF Symbols。
@property (nonatomic, strong, nullable) UIImage *albumButtonImage;

/// 相册按钮标题；为兼容旧调用保留，当前界面不再展示按钮下方标题。
@property (nonatomic, copy) NSString *albumButtonTitle;

/// 顶部返回按钮与底部圆形按钮背景色，默认黑色 45% 透明。
@property (nonatomic, strong) UIColor *buttonBackgroundColor;

/// 顶部返回按钮与底部圆形按钮图标 / 文字颜色，默认白色。
@property (nonatomic, strong) UIColor *buttonTintColor;

/// QR 检测选项；默认单码优先（multi = NO、maxResults = 1）。
/// 相册静态图片的多码开关与数量由 albumMultiCodeEnabled / albumMaxResults 控制（上限兼容此处的 maxResults，最高 16）；实时相机帧的档位由 liveScanMode 控制。
@property (nonatomic, assign) QCQROptions qrOptions;

/// 实时相机帧识别策略，默认 QCScannerLiveScanModeAuto。
@property (nonatomic, assign) QCScannerLiveScanMode liveScanMode;

/// Auto / Fast 模式下单帧检测时间预算（秒），默认 0.15；小于等于 0 时按 0.15 处理。
/// Fixed 模式不使用该值，而是使用 qrOptions.timeBudgetMs。
@property (nonatomic, assign) NSTimeInterval liveFrameTimeBudget;

/// Auto 模式下连续未识别后触发的 Deep 帧时间预算（秒），默认 0.30；小于等于 0 时沿用 liveFrameTimeBudget。
/// 用于给远距离小码、彩色反光码、遮挡等需要多阶段恢复的场景留出完整检测时间，避免每帧都在固定 150ms 处被截断；
/// 仍受 thermalThrottlingEnabled 的热降级策略约束。
@property (nonatomic, assign) NSTimeInterval liveDeepFrameTimeBudget;

/// 多码结果返回策略，默认 QCScannerMultiCodeStrategyManual（多码时不自动返回，点击候选返回对应码值）；
/// 可改为 QCScannerMultiCodeStrategyNearestCenter / Largest 配置为自动返回。
/// 仅在 qrOptions.multi = YES 时生效；关闭多码检测（multi = NO、maxResults = 1）时直接返回首个可解码结果。
@property (nonatomic, assign) QCScannerMultiCodeStrategy multiCodeStrategy;

/// multiCodeStrategy 为 QCScannerMultiCodeStrategyManual 时是否显示内置的可点击候选框，默认 YES。
/// 设为 NO 后需自行通过 multiCodeCandidatesHandler 展示候选，并调用 selectMultiCodeResult: 完成选择。
@property (nonatomic, assign) BOOL showsMultiCodeCandidateBoxes;

/// 多码手动选择模式下候选变化时的回调，主线程执行；候选文本集合与上次相同时不会重复回调。
/// 需要配合 multiCodeStrategy = QCScannerMultiCodeStrategyManual 与 qrOptions.multi = YES 使用。
@property (nonatomic, copy, nullable) QCScannerMultiCodeCandidatesHandler multiCodeCandidatesHandler;

/// 在手动选择模式下确认使用某个候选结果，主线程调用；结果必须是当前候选之一，否则忽略。
/// 确认后按普通识别成功流程触发统一回调；非连续扫描模式下随后停止扫描。
/// @param result 当前候选中的某个识别结果。
- (void)selectMultiCodeResult:(QCQRResult *)result;

/// 取消手动选择，清空候选框并恢复实时扫描，主线程调用。
- (void)cancelMultiCodeSelection;

/// 返回某个当前候选在扫描页 view 坐标系中的外接矩形，主线程调用。
/// @param result 当前候选中的某个识别结果。
/// @return 候选外接矩形；不是当前候选或尚无候选时返回 CGRectZero。
- (CGRect)rectForMultiCodeCandidate:(QCQRResult *)result;

/// Auto 模式下是否启用跨帧候选 ROI 复用与跟踪，默认 YES。
/// 上一帧检测到但未解码的候选区域会按 IoU 关联并做 EMA 位置/尺寸平滑、帧间速度预测与置信度衰减，
/// 后续帧按置信度优先裁剪并增强识别；连续无候选或丢失超过阈值后自动淘汰。
@property (nonatomic, assign) BOOL liveROIReuseEnabled;

/// Auto 模式下连续无法识别且画面存在候选时，是否允许自动短暂变焦重试（1.5x -> 2.0x，约 2 秒后复位），默认 YES。
/// 仅作用于相机采集设备；设备发热严重/危急、手动多码选择、Fixed 模式或 unrecognized 画面无候选时不会启用。
@property (nonatomic, assign) BOOL autoZoomRetryEnabled;

/// 相机采集会话预设，默认 AVCaptureSessionPresetHigh；需在首次打开扫描页前设置。
/// 可设为 AVCaptureSessionPreset1280x720 等降低像素处理量；设备不支持时自动回退 High。
@property (nonatomic, copy) NSString *captureSessionPreset;

/// 相机目标采集帧率上限，默认 30；小于等于 0 表示使用设备默认帧率。
@property (nonatomic, assign) NSInteger preferredFramesPerSecond;

/// 是否允许上一帧处理耗时偏高时跳过后续相机帧，默认 YES。
@property (nonatomic, assign) BOOL adaptiveFrameSkippingEnabled;

/// 是否在设备发热时自动降档/降预算，默认 YES；仅影响 Auto / Fast 实时策略，Fixed 模式保持原配置。
@property (nonatomic, assign) BOOL thermalThrottlingEnabled;

/// 相册选图识别是否启用多码模式，默认 NO。
/// 开启后返回多个有效结果；默认 NO 仅返回首个有效二维码，可减少多码搜索与结果整理耗时；实时相机帧不受影响。
@property (nonatomic, assign) BOOL albumMultiCodeEnabled;

/// 相册选图识别最多返回的二维码数量，默认 8，范围 1–16；仅 albumMultiCodeEnabled = YES 时生效。
/// 最终上限同时兼容 qrOptions.maxResults 的更大值（最高 16），避免已有配置失效。
@property (nonatomic, assign) NSInteger albumMaxResults;

/// 相册选图识别的单次时间上限（秒），默认 15.0；小于等于 0 表示不限制。
/// 相册路径使用多码模式与 Deep 兜底：最长边超过 2048 像素的图片先识别缩小后的版本，未识别再用原图执行完整恢复链路，
/// 两次尝试各自受该上限约束。极端污损图超过上限后停止识别并提示“识别超时”，保证任何图片都有确定的结束时间。
/// qrOptions.timeBudgetMs 若大于该上限会被压缩到该值。
@property (nonatomic, assign) NSTimeInterval albumDecodeTimeBudget;

/// 最近一帧相机图像的完整处理耗时（秒，含 ROI 跟踪/全图识别）；只读，用于性能监控。
@property (atomic, assign, readonly) CFTimeInterval lastFrameProcessingDuration;

/// 顶部标题，默认“扫描二维码”；设为空字符串时隐藏标题。
@property (nonatomic, copy) NSString *titleText;

/// 取景框下方提示文案，默认“将二维码放入框内，即可自动扫描”。
@property (nonatomic, copy) NSString *hintText;

/// 取景框最大边长，默认 280pt。
@property (nonatomic, assign) CGFloat scanAreaMaxSide;

/// 取景框距离屏幕左右边缘的最小间距，默认 40pt。
@property (nonatomic, assign) CGFloat scanAreaHorizontalInset;

/// 取景框四角与扫描线强调色。
@property (nonatomic, strong) UIColor *accentColor;

/// 开始相机权限检查并启动扫描；仅在视图可见时真正运行相机会话。
- (void)startScanning;

/// 停止扫描并停止相机会话。
- (void)stopScanning;

/// 恢复扫描（等价于 startScanning）。
- (void)resumeScanning;

/// 关闭扫描页：触发取消回调，模态进入时 dismiss，导航栈进入时 pop。
- (void)closeScanner;

@end

NS_ASSUME_NONNULL_END
