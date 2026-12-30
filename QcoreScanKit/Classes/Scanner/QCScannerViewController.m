//
//  QCScannerViewController.m
//  QcoreScanKit
//
//  标准二维码扫描页面实现。使用 Frame 手动布局，不依赖 Auto Layout；图标优先读取资源包并支持 SF Symbols 回退。
//

#import "QCScannerViewController.h"
#import <objc/runtime.h>
#import "QCScannerOverlayView.h"
#import "QCScannerResource.h"
#import "QCScannerFrameUtils.h"

static char QCScannerIdleTimerOwnerKey;
static NSInteger sQCScannerIdleTimerOwnerCount = 0;
static BOOL sQCScannerIdleTimerRestoreDisabled = NO;

void QCScannerIdleTimerBegin(id owner) {
    if (!owner) {
        return;
    }
    if (![NSThread isMainThread]) {
        __weak id weakOwner = owner;
        dispatch_async(dispatch_get_main_queue(), ^{
            QCScannerIdleTimerBegin(weakOwner);
        });
        return;
    }
    if (objc_getAssociatedObject(owner, &QCScannerIdleTimerOwnerKey)) {
        return;
    }
    objc_setAssociatedObject(owner, &QCScannerIdleTimerOwnerKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (sQCScannerIdleTimerOwnerCount == 0) {
        sQCScannerIdleTimerRestoreDisabled = [UIApplication sharedApplication].idleTimerDisabled;
    }
    sQCScannerIdleTimerOwnerCount += 1;
    [UIApplication sharedApplication].idleTimerDisabled = YES;
}

void QCScannerIdleTimerEnd(id owner) {
    if (!owner) {
        return;
    }
    if (![NSThread isMainThread]) {
        __weak id weakOwner = owner;
        dispatch_async(dispatch_get_main_queue(), ^{
            QCScannerIdleTimerEnd(weakOwner);
        });
        return;
    }
    if (!objc_getAssociatedObject(owner, &QCScannerIdleTimerOwnerKey)) {
        return;
    }
    objc_setAssociatedObject(owner, &QCScannerIdleTimerOwnerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (sQCScannerIdleTimerOwnerCount > 0) {
        sQCScannerIdleTimerOwnerCount -= 1;
    }
    if (sQCScannerIdleTimerOwnerCount == 0) {
        [UIApplication sharedApplication].idleTimerDisabled = sQCScannerIdleTimerRestoreDisabled;
    }
}
#import "QCScannerROICache.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <PhotosUI/PhotosUI.h>
#import <math.h>
#import <os/signpost.h>

static NSString *const kQCScannerSessionQueueName = @"com.qcorescankit.scanner.session";
static NSString *const kQCScannerVideoQueueName = @"com.qcorescankit.scanner.video";

static const CGFloat kQCScannerTopBarTopInset = 8.0;
static const CGFloat kQCScannerTopBarHorizontalInset = 16.0;
static const CGFloat kQCScannerTopBarHeight = 44.0;
static const CGFloat kQCScannerTitleHeight = 26.0;

/// 获取扫描页性能埋点日志对象（Points of Interest），用于 Instruments/os_signpost 观测帧处理与 ROI 解码耗时。
/// @return 进程内单例 os_log_t。
static os_log_t QCScannerSignpostLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.qcorescankit.scanner", OS_LOG_CATEGORY_POINTS_OF_INTEREST);
    });
    return log;
}

/// QCScannerMakeCircleButton：扫描页面界面与交互处理。
/// @param accessibilityLabel 无障碍朗读文案。
/// @param diameter 控件直径（pt）。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static UIButton *QCScannerMakeCircleButton(NSString *accessibilityLabel, CGFloat diameter) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.tintColor = [UIColor whiteColor];
    button.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
    button.layer.cornerRadius = diameter * 0.5;
    button.layer.masksToBounds = YES;
    button.accessibilityLabel = accessibilityLabel;
    return button;
}

@interface QCScannerViewController () <AVCaptureVideoDataOutputSampleBufferDelegate, PHPickerViewControllerDelegate>

@property (nonatomic, strong) UIView *previewContainer;
@property (nonatomic, strong) AVCaptureVideoPreviewLayer *previewLayer;
@property (nonatomic, strong) QCScannerOverlayView *scanOverlayView;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, strong) UIButton *torchButton;
@property (nonatomic, strong) UIButton *albumButton;
@property (nonatomic, strong) UIView *messageView;
@property (nonatomic, strong) UILabel *messageTitleLabel;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic, strong) UIButton *settingsButton;
@property (nonatomic, strong) UILabel *toastLabel;
@property (nonatomic, strong) UIView *loadingView;
@property (nonatomic, strong) UIView *loadingPanel;
@property (nonatomic, strong) UIActivityIndicatorView *loadingIndicator;
@property (nonatomic, strong) UILabel *loadingLabel;

@property (atomic, strong, nullable) AVCaptureSession *captureSession;
@property (nonatomic, strong, nullable) AVCaptureDeviceInput *videoInput;
@property (nonatomic, strong, nullable) AVCaptureVideoDataOutput *videoOutput;
@property (nonatomic, strong) dispatch_queue_t sessionQueue;
@property (nonatomic, strong) dispatch_queue_t videoOutputQueue;
@property (atomic, assign) BOOL scanning;
@property (nonatomic, assign) BOOL sessionConfigured;
@property (nonatomic, assign) BOOL configuringSession;
@property (nonatomic, assign) BOOL sessionUnavailable;
@property (nonatomic, assign) BOOL cameraAuthorized;
@property (nonatomic, assign) BOOL viewVisible;
@property (nonatomic, assign) BOOL pendingStart;
@property (nonatomic, assign) BOOL torchOn;
@property (nonatomic, assign) CGSize lastLayoutSize;
@property (nonatomic, strong, nullable) id rotationCoordinator;
@property (atomic, assign) NSUInteger consecutiveMissCount;
/// 跨帧 ROI 跟踪与多帧最佳补丁缓存（仅视频输出队列读写），将相关状态与算法从控制器中剥离。
@property (nonatomic, strong) QCScannerROICache *roiCache;
/// 自动变焦重试状态（仅视频输出队列读写）：当前倍率（1 表示未启用）、开始时间与冷却结束时间。
@property (nonatomic, assign) CGFloat autoZoomRetryFactor;
@property (nonatomic, assign) CFAbsoluteTime autoZoomRetryStart;
@property (nonatomic, assign) CFAbsoluteTime autoZoomCooldownUntil;
@property (nonatomic, assign) NSUInteger autoZoomNoCandidateFrames;
@property (nonatomic, strong, nullable) QCGrayImage *grayBuffer;
@property (nonatomic, strong, nullable) QCGrayImage *colorChannelBuffer;
/// 手动多码选择：当前候选与候选框，仅在主线程读写。
@property (nonatomic, strong) NSMutableArray<QCQRResult *> *multiCodeCandidates;
@property (nonatomic, strong) NSMutableDictionary<NSString *, UIView *> *multiCodeBoxes;
@property (nonatomic, assign) CGSize multiCodeCandidateBufferSize;
@property (nonatomic, copy) NSArray<NSString *> *multiCodeCandidateTexts;
/// 手动多码选择：是否正在等待用户点选（主线程写、视频队列读）与连续无码帧计数（视频队列读写）。
@property (atomic, assign) BOOL waitingForManualSelection;
@property (atomic, assign) NSUInteger manualMissCount;
/// 手动多码选择：多码场景下跨帧累计的已解码候选（仅视频输出队列读写），避免单帧只解出一个码时提前自动返回。
@property (nonatomic, strong) NSMutableArray<QCQRResult *> *manualCandidateBuffer;
/// Deep 帧预算放大倍数：Deep 帧用满预算仍未识别时逐次放大（上限 1 秒），识别成功后复位；
/// 用于性能较弱的设备，避免固定 300ms 在同一位置反复超时导致远距离小码、褶皱等场景长期无法识别。
@property (nonatomic, assign) double deepFrameBudgetBoost;
@property (atomic, assign) NSUInteger framesToSkip;
@property (atomic, assign, readwrite) CFTimeInterval lastFrameProcessingDuration;

#pragma mark - Orientation

/// 根据当前界面方向同步视频输出连接与预览层方向。
- (void)updateVideoOrientation;

- (void)qc_notifyResults:(nullable NSArray<QCQRResult *> *)results source:(QCScanResultSource)source event:(QCScanCallbackEvent)event;

/// 过滤空文本并去重相册多码识别结果。
- (NSArray<QCQRResult *> *)qc_validAlbumResults:(nullable NSArray<QCQRResult *> *)results
                                           limit:(NSInteger)limit;

/// 投递相册多码识别结果。
- (void)deliverAlbumResults:(NSArray<QCQRResult *> *)results;

@end

@implementation QCScannerViewController {
    BOOL _permissionRequestInFlight;
    NSUInteger _toastToken;
    BOOL _navigationBarWasHidden;
    BOOL _didChangeNavigationBarVisibility;
}

#pragma mark - Life Cycle

/// 使用 XIB 名称与 bundle 初始化视图控制器。
/// @param nibNameOrNil Storyboard/XIB 名称；nil 表示使用编程方式加载视图。
/// @param nibBundleOrNil 加载 XIB 所用的 bundle；nil 表示使用主 bundle。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithNibName:(NSString *)nibNameOrNil bundle:(NSBundle *)nibBundleOrNil {
    self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil];
    if (self) {
        [self commonInit];
    }
    return self;
}

/// 通过 NSCoder 解码初始化视图控制器。
/// @param coder NSCoder 解码器对象。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) {
        [self commonInit];
    }
    return self;
}

/// 释放对象资源并清理通知监听。
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

/// 初始化页面基础配置与界面元素。
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];
    [self setupUI];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleAppWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleAppDidBecomeActive:)
                                                 name:UIApplicationDidBecomeActiveNotification
                                               object:nil];
}

/// 处理视图即将显示或消失时的回调。
/// @param animated 是否使用动画。
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    QCScannerIdleTimerBegin(self);
    [self hideNavigationBarIfNeededForAnimated:animated];
    self.viewVisible = YES;
    self.pendingStart = YES;
    [self beginCameraFlow];
}

/// 处理视图已经显示或完成转场后的回调。
/// @param animated 是否使用动画。
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // 导航栏隐藏或转场完成后安全区可能延迟更新，此处再触发一次布局，避免部分机型按钮停留在旧位置
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    [self updateVideoOrientation];
    if (self.messageView.hidden) {
        [self.scanOverlayView startScanLineAnimation];
    }
}

/// 处理视图即将显示或消失时的回调。
/// @param animated 是否使用动画。
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    QCScannerIdleTimerEnd(self);
    [self restoreNavigationBarIfNeededForAnimated:animated];
    self.viewVisible = NO;
    self.pendingStart = NO;
    [self hideAlbumDecodingState];
    [self.scanOverlayView stopScanLineAnimation];
    [self stopScanning];
    [self setTorchOn:NO completion:nil];
}

/// 视图完成布局后同步更新子控件 Frame。
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutContentWithBoundsUpdate:YES];
    // 候选框按相机图像等比映射到预览容器，布局变化（旋转/分屏）后需要按最新尺寸重排。
    [self layoutMultiCodeCandidateBoxes];
}

/// 安全区发生变化时触发布局刷新。
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self.view setNeedsLayout];
}

/// 返回当前页面偏好的系统界面样式。
/// @return 返回计算结果。
- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

#pragma mark - Navigation Appearance

/// 隐藏 hideNavigationBarIfNeededForAnimated: 对应的界面内容。
/// @param animated 是否使用动画。
- (void)hideNavigationBarIfNeededForAnimated:(BOOL)animated {
    UINavigationController *navigationController = self.navigationController;
    if (!navigationController) {
        _didChangeNavigationBarVisibility = NO;
        return;
    }
    _navigationBarWasHidden = navigationController.isNavigationBarHidden;
    if (_navigationBarWasHidden) {
        _didChangeNavigationBarVisibility = NO;
        return;
    }
    _didChangeNavigationBarVisibility = YES;
    [navigationController setNavigationBarHidden:YES animated:animated];
}

/// 执行 restoreNavigationBarIfNeededForAnimated: 对应的业务逻辑。
/// @param animated 是否使用动画。
- (void)restoreNavigationBarIfNeededForAnimated:(BOOL)animated {
    if (!_didChangeNavigationBarVisibility) {
        return;
    }
    _didChangeNavigationBarVisibility = NO;
    UINavigationController *navigationController = self.navigationController;
    if (navigationController && navigationController.isNavigationBarHidden != _navigationBarWasHidden) {
        [navigationController setNavigationBarHidden:_navigationBarWasHidden animated:animated];
    }
}

#pragma mark - Setup

/// 初始化页面基础配置与界面元素。
- (void)commonInit {
    _continuousScan = NO;
    _continuousScanInterval = 1.5;
    _showsTorchButton = YES;
    _showsAlbumButton = YES;
    _showsBackButton = YES;
    _torchButtonTitle = @"手电筒";
    _albumButtonTitle = @"相册";
    _buttonBackgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
    _buttonTintColor = [UIColor whiteColor];
    _titleText = @"扫描二维码";
    _hintText = @"将二维码放入框内，即可自动扫描";
    _scanAreaMaxSide = 280.0;
    _scanAreaHorizontalInset = 40.0;
    _accentColor = [UIColor colorWithRed:0.24 green:0.82 blue:1.0 alpha:1.0];
    _qrOptions = QCQROptionsDefault();
    _qrOptions.multi = NO;
    _qrOptions.pureBarcode = NO;
    _qrOptions.maxResults = 1;
    _qrOptions.returnUnreadableDetections = NO;
    _qrOptions.effort = QCDetectorEffortBalanced;
    _qrOptions.timeBudgetMs = 0.0;
    _liveScanMode = QCScannerLiveScanModeAuto;
    _liveFrameTimeBudget = 0.15;
    _liveDeepFrameTimeBudget = 0.30;
    _albumMultiCodeEnabled = NO;
    _albumMaxResults = 8;
    _albumDecodeTimeBudget = 15.0;
    _multiCodeStrategy = QCScannerMultiCodeStrategyManual;
    _showsMultiCodeCandidateBoxes = YES;
    _multiCodeCandidates = [NSMutableArray array];
    _multiCodeBoxes = [NSMutableDictionary dictionary];
    _multiCodeCandidateTexts = @[];
    _manualCandidateBuffer = [NSMutableArray array];
    _liveROIReuseEnabled = YES;
    _autoZoomRetryEnabled = YES;
    _captureSessionPreset = AVCaptureSessionPresetHigh;
    _preferredFramesPerSecond = 30;
    _adaptiveFrameSkippingEnabled = YES;
    _thermalThrottlingEnabled = YES;
    _framesToSkip = 0;
    _lastFrameProcessingDuration = 0.0;
    _consecutiveMissCount = 0;
    _deepFrameBudgetBoost = 1.0;
    _roiCache = [[QCScannerROICache alloc] init];
    _autoZoomRetryFactor = 1.0;
    _autoZoomRetryStart = 0.0;
    _autoZoomCooldownUntil = 0.0;
    _autoZoomNoCandidateFrames = 0;
    // 串行队列必须显式携带 QoS：不带 QoS 的队列会被重定向到基础优先级 0 的根队列，
    // 当 User-initiated 的主线程或用户操作链路等待相机配置、识别结果时会被判定为优先级反转并降速。
    // 扫描页仅在用户主动扫码时运行，统一使用 User-initiated 与前台的交互优先级保持一致。
    dispatch_queue_attr_t sessionAttr =
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
    _sessionQueue = dispatch_queue_create(kQCScannerSessionQueueName.UTF8String, sessionAttr);
    dispatch_queue_attr_t videoAttr =
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
    _videoOutputQueue = dispatch_queue_create(kQCScannerVideoQueueName.UTF8String, videoAttr);
    self.modalPresentationStyle = UIModalPresentationFullScreen;
    self.modalPresentationCapturesStatusBarAppearance = YES;
    self.hidesBottomBarWhenPushed = YES;
}

/// 配置并初始化 setupUI 所需的界面内容。
- (void)setupUI {
    [self.view addSubview:self.previewContainer];
    [self.previewContainer.layer addSublayer:self.previewLayer];
    [self.view addSubview:self.scanOverlayView];
    [self.view addSubview:self.closeButton];
    [self.view addSubview:self.titleLabel];
    [self.view addSubview:self.hintLabel];
    [self.view addSubview:self.torchButton];
    [self.view addSubview:self.albumButton];
    [self.view addSubview:self.messageView];
    [self.view addSubview:self.toastLabel];
    [self.view addSubview:self.loadingView];
    self.scanOverlayView.accentColor = self.accentColor;
    self.settingsButton.backgroundColor = self.accentColor;
    [self applyButtonAppearance];
    [self updateBackButtonAppearance];
    [self updateTorchButtonAppearance];
    [self updateAlbumButtonAppearance];
    [self refreshTorchAvailability];
    [self refreshAlbumAvailability];
}

#pragma mark - Layout

/// 执行 layoutContentWithBoundsUpdate:，根据边界、内容与安全区更新控件布局。
/// @param boundsUpdate 参数 boundsUpdate，用于控制当前方法的处理逻辑。
- (void)layoutContentWithBoundsUpdate:(BOOL)boundsUpdate {
    CGRect bounds = self.view.bounds;
    if (CGRectIsEmpty(bounds)) {
        return;
    }
    CGFloat width = bounds.size.width;
    CGFloat height = bounds.size.height;
    UIEdgeInsets safeInsets = self.view.safeAreaInsets;
    CGFloat safeTop = safeInsets.top;
    CGFloat safeBottom = safeInsets.bottom;
    CGFloat safeLeft = safeInsets.left;
    CGFloat safeRight = width - safeInsets.right;
    CGFloat safeWidth = MAX(0.0, safeRight - safeLeft);
    CGFloat safeHeight = MAX(0.0, height - safeTop - safeBottom);

    self.previewContainer.frame = bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.previewLayer.frame = self.previewContainer.bounds;
    [CATransaction commit];
    if (self.multiCodeCandidates.count > 0) {
        [self layoutMultiCodeCandidateBoxes];
    }
    self.scanOverlayView.frame = bounds;

    // 顶部栏统一使用 44pt 高度，与系统导航栏的左右边距和垂直节奏保持一致
    CGFloat topBarTop = safeTop + kQCScannerTopBarTopInset;
    CGFloat topBarBottom = topBarTop + kQCScannerTopBarHeight;
    CGFloat topBarCenterY = topBarTop + kQCScannerTopBarHeight * 0.5;

    // 取景框：始终位于左右安全区内
    CGFloat horizontalInset = MAX(0.0, self.scanAreaHorizontalInset);
    CGFloat availableWidth = MAX(0.0, safeWidth - horizontalInset * 2.0);
    CGFloat side = MIN(self.scanAreaMaxSide, MIN(availableWidth, safeHeight * 0.52));
    if (side < 80.0) {
        side = MAX(60.0, MIN(safeWidth, safeHeight) - 32.0);
    }
    side = floor(side);
    CGFloat scanTop = floor(safeTop + (safeHeight - side) * 0.40);
    scanTop = MAX(scanTop, topBarBottom + 12.0);
    CGFloat bottomLimit = height - safeBottom - 112.0 - side;
    if (bottomLimit > safeTop + 56.0 && scanTop > bottomLimit) {
        scanTop = floor(bottomLimit);
    }
    CGRect scanRect = CGRectMake(floor(safeLeft + (safeWidth - side) * 0.5), scanTop, side, side);
    self.scanOverlayView.scanRect = scanRect;

    // 顶部返回按钮与标题：按钮宽度随标题自适应，并避开左右安全区；
    // 标题始终以整个视图宽度中心为水平中心，左右以对称宽度避让返回按钮与安全区
    CGFloat closeSize = kQCScannerTopBarHeight;
    CGFloat closeWidth = closeSize;
    if (self.backButtonTitle.length > 0) {
        UIFont *font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
        CGSize textSize = [self.backButtonTitle sizeWithAttributes:@{NSFontAttributeName: font}];
        CGFloat reservedTitleWidth = (self.titleText.length > 0) ? 84.0 : 8.0;
        CGFloat maxWidth = MAX(closeSize,
                               safeWidth - kQCScannerTopBarHorizontalInset * 2.0 - 8.0 - reservedTitleWidth - 16.0);
        // 图片 22pt + 间隔 4pt + 左右内边距 20pt
        CGFloat contentWidth = ceil(textSize.width) + 22.0 + 4.0 + 20.0;
        closeWidth = MIN(MAX(closeSize, contentWidth), maxWidth);
    }
    if (self.showsBackButton) {
        self.closeButton.hidden = NO;
        self.closeButton.frame = CGRectMake(safeLeft + kQCScannerTopBarHorizontalInset,
                                            round(topBarCenterY - closeSize * 0.5),
                                            closeWidth,
                                            closeSize);
        self.closeButton.layer.cornerRadius = closeSize * 0.5;
    } else {
        self.closeButton.hidden = YES;
        self.closeButton.frame = CGRectZero;
    }
    CGFloat titleCenterX = width * 0.5;
    CGFloat titleLeftLimit = safeLeft + kQCScannerTopBarHorizontalInset;
    if (self.showsBackButton) {
        titleLeftLimit = MAX(titleLeftLimit, CGRectGetMaxX(self.closeButton.frame) + 8.0);
    }
    CGFloat titleRightLimit = safeRight - kQCScannerTopBarHorizontalInset;
    CGFloat titleHalfWidth = MIN(MAX(0.0, titleCenterX - titleLeftLimit),
                                 MAX(0.0, titleRightLimit - titleCenterX));
    CGFloat titleWidth = titleHalfWidth * 2.0;
    self.titleLabel.frame = CGRectMake(titleCenterX - titleHalfWidth,
                                       round(topBarCenterY - kQCScannerTitleHeight * 0.5),
                                       titleWidth,
                                       kQCScannerTitleHeight);
    self.titleLabel.hidden = (self.titleText.length == 0) || (titleWidth < 1.0);

    // 底部功能按钮区域保持在安全区内，尺寸与边距与其它扫码页一致
    BOOL showTorch = !self.torchButton.hidden;
    BOOL showAlbum = !self.albumButton.hidden;
    CGFloat controlSize = 56.0;
    CGFloat controlTop = height - safeBottom - 24.0 - controlSize;
    if (controlTop < safeTop + 56.0) {
        controlTop = safeTop + 56.0;
    }

    // 提示文案：位于取景框下方，不遮挡底部按钮
    BOOL hintHidden = (!self.messageView.hidden) || (self.hintLabel.text.length == 0);
    self.hintLabel.hidden = hintHidden;
    if (!hintHidden) {
        CGFloat hintWidth = MAX(0.0, safeWidth - 40.0);
        CGSize hintSize = [self.hintLabel sizeThatFits:CGSizeMake(hintWidth, CGFLOAT_MAX)];
        CGFloat hintHeight = ceil(hintSize.height);
        CGFloat hintTop = CGRectGetMaxY(scanRect) + 18.0;
        CGFloat hintMaxTop = controlTop - 12.0 - hintHeight;
        if (hintMaxTop >= safeTop + 56.0 && hintTop > hintMaxTop) {
            hintTop = hintMaxTop;
        }
        self.hintLabel.frame = CGRectMake(safeLeft + 20.0, round(hintTop), hintWidth, hintHeight);
    }

    // 相册固定在左下角，手电筒固定在右下角，与一维码/二维码/MaxiCode/混合扫码页保持一致
    if (showAlbum) {
        self.albumButton.frame = CGRectMake(safeLeft + 24.0, controlTop, controlSize, controlSize);
    } else {
        self.albumButton.frame = CGRectZero;
    }
    if (showTorch) {
        self.torchButton.frame = CGRectMake(safeRight - 24.0 - controlSize, controlTop, controlSize, controlSize);
    } else {
        self.torchButton.frame = CGRectZero;
    }

    self.scanOverlayView.hidden = !self.messageView.hidden;
    [self layoutMessageViewWithBounds:bounds scanRect:scanRect safeInsets:safeInsets];
    [self layoutToastWithBounds:bounds safeInsets:safeInsets];
    self.loadingView.frame = bounds;
    if (!self.loadingView.hidden) {
        CGFloat panelWidth = MIN(148.0, MAX(120.0, safeWidth - 64.0));
        CGFloat panelHeight = 112.0;
        self.loadingPanel.frame = CGRectMake(round(safeLeft + (safeWidth - panelWidth) * 0.5),
                                             round(safeTop + (safeHeight - panelHeight) * 0.5),
                                             panelWidth,
                                             panelHeight);
        CGFloat indicatorSize = 36.0;
        self.loadingIndicator.frame = CGRectMake(round((panelWidth - indicatorSize) * 0.5),
                                                 20.0,
                                                 indicatorSize,
                                                 indicatorSize);
        self.loadingLabel.frame = CGRectMake(10.0, 66.0, panelWidth - 20.0, 20.0);
    }

    if (boundsUpdate && !CGSizeEqualToSize(self.lastLayoutSize, bounds.size)) {
        self.lastLayoutSize = bounds.size;
        if (self.sessionConfigured) {
            [self updateVideoOrientation];
        }
    }
}

/// 执行 layoutMessageViewWithBounds:scanRect:safeInsets:，根据边界、内容与安全区更新控件布局。
/// @param bounds 视图边界区域。
/// @param scanRect 取景框区域。
/// @param safeInsets 当前视图的安全区边距。
- (void)layoutMessageViewWithBounds:(CGRect)bounds scanRect:(CGRect)scanRect safeInsets:(UIEdgeInsets)safeInsets {
    if (self.messageView.hidden) {
        return;
    }
    CGFloat safeWidth = MAX(0.0, bounds.size.width - safeInsets.left - safeInsets.right);
    CGFloat width = MIN(336.0, MAX(0.0, safeWidth - 48.0));
    if (width < 200.0) {
        width = MAX(0.0, safeWidth - 24.0);
    }
    if (width < 120.0) {
        width = MAX(0.0, safeWidth - 16.0);
    }
    CGFloat padding = 24.0;
    CGFloat textWidth = MAX(0.0, width - padding * 2.0);
    CGSize titleSize = [self.messageTitleLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
    CGSize messageSize = [self.messageLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
    CGFloat titleHeight = ceil(titleSize.height);
    CGFloat messageHeight = ceil(messageSize.height);
    BOOL showSettings = !self.settingsButton.hidden;
    CGFloat height = padding + titleHeight + 10.0 + messageHeight + (showSettings ? 20.0 + 42.0 : 0.0) + padding;
    CGFloat centerY = (scanRect.size.height > 0.0) ? CGRectGetMidY(scanRect) : (safeInsets.top + (bounds.size.height - safeInsets.top - safeInsets.bottom) * 0.45);
    CGFloat maxY = bounds.size.height - safeInsets.bottom - 112.0;
    CGFloat originY = centerY - height * 0.5;
    if (originY + height > maxY) {
        originY = maxY - height;
    }
    CGFloat minY = safeInsets.top + 60.0;
    if (originY < minY) {
        originY = minY;
    }
    CGFloat originX = safeInsets.left + (safeWidth - width) * 0.5;
    self.messageView.frame = CGRectMake(round(originX), round(originY), width, height);
    CGFloat cursorY = padding;
    self.messageTitleLabel.frame = CGRectMake(padding, cursorY, textWidth, titleHeight);
    cursorY += titleHeight + 10.0;
    self.messageLabel.frame = CGRectMake(padding, cursorY, textWidth, messageHeight);
    cursorY += messageHeight + 20.0;
    if (showSettings) {
        CGFloat settingsWidth = MIN(132.0, textWidth);
        self.settingsButton.frame = CGRectMake(round((width - settingsWidth) * 0.5), round(cursorY), settingsWidth, 42.0);
    } else {
        self.settingsButton.frame = CGRectZero;
    }
}

/// 执行 layoutToastWithBounds:safeInsets:，根据边界、内容与安全区更新控件布局。
/// @param bounds 视图边界区域。
/// @param safeInsets 当前视图的安全区边距。
- (void)layoutToastWithBounds:(CGRect)bounds safeInsets:(UIEdgeInsets)safeInsets {
    if (self.toastLabel.hidden || self.toastLabel.text.length == 0) {
        return;
    }
    CGFloat safeWidth = MAX(0.0, bounds.size.width - safeInsets.left - safeInsets.right);
    CGFloat maxWidth = MIN(MAX(0.0, safeWidth - 32.0), 280.0);
    CGFloat textMaxWidth = MAX(0.0, maxWidth - 28.0);
    CGSize textSize = [self.toastLabel sizeThatFits:CGSizeMake(textMaxWidth, CGFLOAT_MAX)];
    CGFloat textWidth = MIN(textMaxWidth, ceil(textSize.width));
    CGFloat textHeight = ceil(textSize.height);
    CGFloat width = textWidth + 28.0;
    CGFloat height = textHeight + 16.0;
    CGFloat x = round(safeInsets.left + (safeWidth - width) * 0.5);
    CGFloat y = round(bounds.size.height - safeInsets.bottom - 168.0 - height);
    CGFloat minY = safeInsets.top + 56.0;
    if (y < minY) {
        y = minY;
    }
    self.toastLabel.frame = CGRectMake(x, y, width, height);
}

#pragma mark - Camera Permission

/// 开始 beginCameraFlow 相关流程。
- (void)beginCameraFlow {
    if (!self.isViewLoaded) {
        [self loadViewIfNeeded];
    }
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status == AVAuthorizationStatusAuthorized) {
        self.cameraAuthorized = YES;
        [self hideMessageIfNeeded];
        [self ensureSessionConfiguredAndStart:YES];
    } else if (status == AVAuthorizationStatusNotDetermined) {
        if (_permissionRequestInFlight) {
            return;
        }
        _permissionRequestInFlight = YES;
        __weak typeof(self) weakSelf = self;
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                strongSelf->_permissionRequestInFlight = NO;
                if (granted) {
                    strongSelf.cameraAuthorized = YES;
                    [strongSelf hideMessageIfNeeded];
                    [strongSelf ensureSessionConfiguredAndStart:YES];
                } else {
                    strongSelf.cameraAuthorized = NO;
                    [strongSelf showPermissionDeniedMessage];
                    [strongSelf refreshTorchAvailability];
                }
            });
        }];
    } else {
        self.cameraAuthorized = NO;
        [self showPermissionDeniedMessage];
        [self refreshTorchAvailability];
    }
}

/// 执行 ensureSessionConfiguredAndStart: 对应的业务逻辑。
/// @param shouldStart 布尔开关 shouldStart，控制对应行为是否启用。
- (void)ensureSessionConfiguredAndStart:(BOOL)shouldStart {
    self.pendingStart = shouldStart;
    if (self.sessionUnavailable) {
        return;
    }
    if (self.sessionConfigured) {
        if (shouldStart) {
            [self startSessionAndScanning];
        }
        return;
    }
    if (self.configuringSession) {
        return;
    }
    self.configuringSession = YES;

    __weak typeof(self) weakSelf = self;
    dispatch_queue_t videoQueue = self.videoOutputQueue;
    NSString *requestedPreset = self.captureSessionPreset.length > 0 ? self.captureSessionPreset : AVCaptureSessionPresetHigh;
    NSInteger preferredFPS = self.preferredFramesPerSecond;
    dispatch_async(self.sessionQueue, ^{
        AVCaptureSession *session = [[AVCaptureSession alloc] init];
        session.sessionPreset = AVCaptureSessionPresetHigh;
        if ([session canSetSessionPreset:requestedPreset]) {
            session.sessionPreset = requestedPreset;
        }
        // 替换 deprecated 的 defaultDeviceWithMediaType:，见 QCScannerPickBackWideCamera 注释。
        AVCaptureDevice *device = QCScannerPickBackWideCamera();
        NSError *error = nil;
        AVCaptureDeviceInput *input = nil;
        AVCaptureVideoDataOutput *output = nil;
        BOOL success = NO;
        NSString *failureMessage = nil;
        if (!device) {
            failureMessage = @"当前设备没有可用相机。";
        } else {
            input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&error];
            if (!input) {
                failureMessage = [NSString stringWithFormat:@"相机初始化失败：%@",
                                  error.localizedDescription ?: @"未知错误"];
            }
        }
        if (input) {
            output = [[AVCaptureVideoDataOutput alloc] init];
            output.alwaysDiscardsLateVideoFrames = YES;
            output.videoSettings = @{
                (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey:
                    @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
            };
            [output setSampleBufferDelegate:weakSelf queue:videoQueue];
            [session beginConfiguration];
            if ([session canAddInput:input]) {
                [session addInput:input];
                QCScannerApplyPreferredFrameRate(device, preferredFPS);
                // 补齐连续对焦 / 近距对焦限制 / 连续曝光：近距离码合焦更快，
                // 明暗切换后曝光恢复更及时；与 MaxiCode 扫描页共用同一实现。
                QCScannerConfigureContinuousFocus(device);
                if ([session canAddOutput:output]) {
                    [session addOutput:output];
                    success = YES;
                }
            }
            [session commitConfiguration];
        }
        if (!success) {
            if (failureMessage.length == 0) {
                failureMessage = @"相机初始化失败：无法配置相机会话。";
            }
            session = nil;
            input = nil;
            output = nil;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            strongSelf.configuringSession = NO;
            if (!success) {
                strongSelf.sessionUnavailable = YES;
                // 与其它扫码页保持一致：相机不可用时不弹出整页提示卡片，
                // 直接在取景框下方提示原因（当前设备没有可用相机 / 相机初始化失败）。
                strongSelf.hintLabel.text = failureMessage ?: @"当前设备没有可用相机。";
                strongSelf.messageView.hidden = YES;
                strongSelf.scanOverlayView.hidden = NO;
                strongSelf.hintLabel.hidden = NO;
                [strongSelf refreshTorchAvailability];
                [strongSelf.view setNeedsLayout];
                return;
            }
            strongSelf.captureSession = session;
            strongSelf.videoInput = input;
            strongSelf.videoOutput = output;
            strongSelf.sessionConfigured = YES;
            strongSelf.previewLayer.session = session;
            [strongSelf refreshTorchAvailability];
            if (strongSelf.pendingStart && strongSelf.viewVisible) {
                [strongSelf startSessionAndScanning];
            }
        });
    });
}

/// 启动 startSessionAndScanning 相关流程。
- (void)startSessionAndScanning {
    if (!self.cameraAuthorized || !self.sessionConfigured || !self.viewVisible) {
        return;
    }
    self.consecutiveMissCount = 0;
    self.deepFrameBudgetBoost = 1.0;
    [self clearLiveTransientEnhancements];
    self.scanning = YES;
    if (self.messageView.hidden) {
        // 相册选择取消/识别失败后会重新启动会话；相机开始工作后同步恢复扫描线动画。
        [self.scanOverlayView startScanLineAnimation];
    }
    dispatch_async(self.sessionQueue, ^{
        AVCaptureSession *session = self.captureSession;
        if (session && !session.isRunning) {
            [session startRunning];
        }
    });
}

#pragma mark - Scanning Control

/// 启动 startScanning 相关流程。
- (void)startScanning {
    if (!self.isViewLoaded) {
        [self loadViewIfNeeded];
    }
    [self beginCameraFlow];
}

/// 将自动变焦倍率应用到相机设备；串行 sessionQueue 上配置，异常/不支持时静默忽略。
/// @param factor 目标倍率（1.0 表示原始视野）。
- (void)applyAutoZoomRetryFactor:(CGFloat)factor {
    AVCaptureDevice *device = self.videoInput.device;
    if (!device) {
        return;
    }
    dispatch_async(self.sessionQueue, ^{
        NSError *error = nil;
        if ([device lockForConfiguration:&error]) {
            if (device.isRampingVideoZoom) {
                [device cancelVideoZoomRamp];
            }
            CGFloat lo = MAX((CGFloat)1.0, device.minAvailableVideoZoomFactor);
            CGFloat hi = device.maxAvailableVideoZoomFactor;
            CGFloat target = MAX(lo, MIN(hi, factor));
            device.videoZoomFactor = target;
            [device unlockForConfiguration];
        }
    });
}

/// 复位自动变焦状态并恢复原始视野；仅在视频输出队列调用。
- (void)resetAutoZoomRetryOnVideoQueue {
    CGFloat prev = self.autoZoomRetryFactor;
    self.autoZoomRetryFactor = 1.0;
    self.autoZoomRetryStart = 0.0;
    self.autoZoomNoCandidateFrames = 0;
    if (prev > 1.001) {
        [self applyAutoZoomRetryFactor:1.0];
    }
}

/// 清空多帧补丁缓存与自动变焦状态（停止/重新开始扫描时调用）。
- (void)clearLiveTransientEnhancements {
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.videoOutputQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf.roiCache clearPatches];
        [strongSelf resetAutoZoomRetryOnVideoQueue];
        strongSelf.autoZoomCooldownUntil = 0.0;
        strongSelf.autoZoomNoCandidateFrames = 0;
    });
}

/// 根据本帧结果推进自动变焦重试：连续失败且存在候选时按 1.5x -> 2.0x 逐级尝试，每级约 2 秒，
/// 识别成功、严重发热、无候选持续 10 帧或 Fixed 模式时复位；只在视频输出队列调用。
/// @param decoded 本帧是否识别成功。
/// @param hasCandidates 本帧是否存在疑似二维码候选。
/// @param thermalState 当前设备热状态。
- (void)updateAutoZoomRetryWithDecoded:(BOOL)decoded
                         hasCandidates:(BOOL)hasCandidates
                          thermalState:(NSProcessInfoThermalState)thermalState {
    if (decoded) {
        [self resetAutoZoomRetryOnVideoQueue];
        return;
    }
    BOOL manual = (self.qrOptions.multi && self.multiCodeStrategy == QCScannerMultiCodeStrategyManual);
    if (!self.autoZoomRetryEnabled || self.liveScanMode == QCScannerLiveScanModeFixed || manual ||
        thermalState >= NSProcessInfoThermalStateSerious) {
        if (self.autoZoomRetryFactor > 1.001) {
            [self resetAutoZoomRetryOnVideoQueue];
        }
        return;
    }
    AVCaptureDevice *device = self.videoInput.device;
    if (!device || device.maxAvailableVideoZoomFactor <= 1.05) {
        return;
    }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (!hasCandidates) {
        self.autoZoomNoCandidateFrames++;
        if (self.autoZoomRetryFactor > 1.001 && self.autoZoomNoCandidateFrames >= 10) {
            [self resetAutoZoomRetryOnVideoQueue];
        }
        return;
    }
    self.autoZoomNoCandidateFrames = 0;
    if (self.consecutiveMissCount < 6) {
        return;
    }
    if (self.autoZoomRetryFactor <= 1.001) {
        if (now < self.autoZoomCooldownUntil) {
            return;
        }
        self.autoZoomRetryFactor = 1.5;
        self.autoZoomRetryStart = now;
        [self applyAutoZoomRetryFactor:1.5];
        return;
    }
    if (now - self.autoZoomRetryStart < 2.0) {
        return;
    }
    CGFloat maxZoom = device.maxAvailableVideoZoomFactor;
    if (self.autoZoomRetryFactor < 1.9 && maxZoom >= 1.95) {
        self.autoZoomRetryFactor = 2.0;
        self.autoZoomRetryStart = now;
        [self applyAutoZoomRetryFactor:2.0];
    } else {
        [self resetAutoZoomRetryOnVideoQueue];
        self.autoZoomCooldownUntil = now + 2.0;
    }
}

/// 停止 stopScanning 相关流程。
- (void)stopScanning {
    self.scanning = NO;
    [self clearLiveTransientEnhancements];
    if (self.waitingForManualSelection) {
        [self clearMultiCodeCandidates];
    }
    __weak typeof(self) weakSelfStop = self;
    dispatch_async(self.videoOutputQueue, ^{
        __strong typeof(weakSelfStop) strongSelf = weakSelfStop;
        if (!strongSelf) { return; }
        [strongSelf.manualCandidateBuffer removeAllObjects];
        strongSelf.manualMissCount = 0;
    });
    dispatch_async(self.sessionQueue, ^{
        AVCaptureSession *session = self.captureSession;
        if (session.isRunning) {
            [session stopRunning];
        }
    });
}

/// 恢复之前暂停或中断的流程。
- (void)resumeScanning {
    [self startScanning];
}

/// 关闭当前扫描页面并执行收尾处理。
- (void)closeScanner {
    [self.scanOverlayView stopScanLineAnimation];
    [self stopScanning];
    [self setTorchOn:NO completion:nil];
    [self qc_notifyResults:nil source:QCScanResultSourceCamera event:QCScanCallbackEventCancelled];
    UIViewController *presentingViewController = self.presentingViewController;
    if (presentingViewController) {
        [presentingViewController dismissViewControllerAnimated:YES completion:nil];
    } else if (self.navigationController.viewControllers.count > 1) {
        [self.navigationController popViewControllerAnimated:YES];
    }
}

/// 读取当前设备热状态是否达到需要降档的程度。
/// @return 当前热状态。
- (NSProcessInfoThermalState)currentThermalState {
    return NSProcessInfo.processInfo.thermalState;
}

/// 应用热管理到 Auto/Fast 实时选项：严重发热时限制预算并避免继续尝试 Deep，危急时固定 Fast。
/// @param options 原始实时选项。
/// @param thermalState 当前热状态。
/// @return 调整后的实时选项。
- (QCQROptions)applyThermalPolicyToLiveOptions:(QCQROptions)options thermalState:(NSProcessInfoThermalState)thermalState {
    if (!self.thermalThrottlingEnabled || self.liveScanMode == QCScannerLiveScanModeFixed) {
        return options;
    }
    if (thermalState >= NSProcessInfoThermalStateCritical) {
        options.effort = QCDetectorEffortFast;
        if (options.timeBudgetMs <= 0.0 || options.timeBudgetMs > 60.0) {
            options.timeBudgetMs = 60.0;
        }
    } else if (thermalState >= NSProcessInfoThermalStateSerious) {
        if (options.effort == QCDetectorEffortDeep) {
            options.effort = QCDetectorEffortBalanced;
        }
        if (options.timeBudgetMs <= 0.0 || options.timeBudgetMs > 100.0) {
            options.timeBudgetMs = 100.0;
        }
    }
    return options;
}

/// 记录当前帧处理耗时，并根据预算与热状态决定是否跳过后面的相机帧。
/// @param frameStart 当前帧开始处理的绝对时间。
/// @param budgetSeconds 当前帧预算（秒）。
- (void)recordFrameDurationFromStart:(CFAbsoluteTime)frameStart budgetSeconds:(NSTimeInterval)budgetSeconds {
    CFTimeInterval duration = CFAbsoluteTimeGetCurrent() - frameStart;
    self.lastFrameProcessingDuration = duration;
    os_signpost_event_emit(QCScannerSignpostLog(), os_signpost_id_generate(QCScannerSignpostLog()),
                           "FrameProcessed", "duration_ms=%.2f budget_ms=%.1f",
                           duration * 1000.0, budgetSeconds * 1000.0);
    NSUInteger skip = 0;
    if (self.adaptiveFrameSkippingEnabled) {
        double budget = budgetSeconds > 0.0 ? budgetSeconds : 0.15;
        if (duration > budget * 1.2) {
            skip = 2;
        } else if (duration > budget * 0.75) {
            skip = 1;
        }
        if (self.thermalThrottlingEnabled &&
            [self currentThermalState] >= NSProcessInfoThermalStateSerious &&
            duration > 0.025) {
            skip = MAX(skip, (NSUInteger)1);
        }
    }
    self.framesToSkip = skip;
}

/// 根据实时策略生成当前相机帧的识别选项；Auto 模式按连续未识别帧数逐步升级并在每帧附带时间预算。
/// @return 当前帧应使用的 QR 检测选项。
- (QCQROptions)liveOptionsForCurrentFrame {
    QCQROptions options = self.qrOptions;
    QCScannerLiveScanMode mode = self.liveScanMode;
    if (mode == QCScannerLiveScanModeFixed) {
        return options;
    }
    NSTimeInterval budget = self.liveFrameTimeBudget;
    if (budget <= 0.0) {
        budget = 0.15;
    }
    if (mode == QCScannerLiveScanModeFast) {
        options.effort = QCDetectorEffortFast;
    } else {
        NSUInteger misses = self.consecutiveMissCount;
        if (misses < 2) {
            options.effort = QCDetectorEffortFast;
        } else if (misses < 6) {
            options.effort = QCDetectorEffortBalanced;
        } else if (misses % 3 == 0) {
            options.effort = QCDetectorEffortDeep;
        } else {
            options.effort = QCDetectorEffortBalanced;
        }
    }
    options.timeBudgetMs = budget * 1000.0;
    return options;
}

#pragma mark - AVCaptureVideoDataOutputSampleBufferDelegate

/// 接收相机视频帧并执行二维码识别。
/// @param output 捕获输出对象。
/// @param sampleBuffer 相机输出的视频采样缓冲区。
/// @param connection 捕获连接对象。
- (void)captureOutput:(AVCaptureOutput *)output
didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
       fromConnection:(AVCaptureConnection *)connection {
    (void)output;
    (void)connection;
    if (!self.scanning) {
        return;
    }
    NSUInteger skip = self.framesToSkip;
    if (skip > 0) {
        self.framesToSkip = skip - 1;
        return;
    }
    CFAbsoluteTime frameStart = CFAbsoluteTimeGetCurrent();
    CVPixelBufferRef pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (!pixelBuffer) {
        return;
    }
    QCGrayImage *gray = QCScannerGrayImageFromPixelBuffer(pixelBuffer, self.grayBuffer);
    if (!gray || gray.width <= 0 || gray.height <= 0) {
        return;
    }
    self.grayBuffer = gray;
    [self.roiCache advanceFrame];
    if (self.consecutiveMissCount == 0 && [self.roiCache trackCount] > 0) {
        [self.roiCache clearTracks];
    }
    BOOL autoMode = self.liveScanMode == QCScannerLiveScanModeAuto;
    NSProcessInfoThermalState thermalState = [self currentThermalState];
    QCQROptions options = [self applyThermalPolicyToLiveOptions:[self liveOptionsForCurrentFrame]
                                                   thermalState:thermalState];
    NSTimeInterval budgetSeconds = self.liveFrameTimeBudget > 0.0 ? self.liveFrameTimeBudget : 0.15;
    // Auto 模式的 Deep 帧需要更多时间完成小码/反光/遮挡等恢复链路；固定 150ms 会在同一位置反复超时导致长期无法识别。
    if (autoMode && options.effort == QCDetectorEffortDeep && self.liveDeepFrameTimeBudget > 0.0) {
        // 慢速设备上 Deep 帧用满预算仍失败时按倍数放宽（见 deepFrameBudgetBoost），总上限 1 秒。
        double deepBudget = MIN(1.0, self.liveDeepFrameTimeBudget * self.deepFrameBudgetBoost);
        budgetSeconds = MAX(budgetSeconds, deepBudget);
    }
    BOOL thermalCritical = self.thermalThrottlingEnabled &&
        thermalState >= NSProcessInfoThermalStateCritical &&
        self.liveScanMode != QCScannerLiveScanModeFixed;
    if (self.thermalThrottlingEnabled && self.liveScanMode != QCScannerLiveScanModeFixed) {
        if (thermalState >= NSProcessInfoThermalStateCritical) {
            budgetSeconds = MIN(budgetSeconds, 0.06);
        } else if (thermalState >= NSProcessInfoThermalStateSerious) {
            budgetSeconds = MIN(budgetSeconds, 0.10);
        }
    }
    double totalBudgetMs = budgetSeconds * 1000.0;
    QCQRResult *result = nil;
    // 手动多码选择：多码场景不自动回调，跨帧累计候选并等待用户点击后返回对应码值。
    BOOL manualMode = options.multi && self.multiCodeStrategy == QCScannerMultiCodeStrategyManual;
    NSMutableArray<QCQRResult *> *manualFrameResults = [NSMutableArray array];
    // 手动选择需要在整帧上枚举全部二维码，ROI 局部解码只会得到单个结果，因此不参与。
    BOOL triedROI = !manualMode && autoMode && self.liveROIReuseEnabled && !thermalCritical &&
        self.consecutiveMissCount >= 1 && [self.roiCache trackCount] > 0;
    if (triedROI) {
        os_log_t spLog = QCScannerSignpostLog();
        os_signpost_id_t spID = os_signpost_id_generate(spLog);
        os_signpost_interval_begin(spLog, spID, "ROIDecode", "tracks=%lu", (unsigned long)[self.roiCache trackCount]);
        result = [self.roiCache decodeCachedROIsForGray:gray
                                            baseOptions:options
                                             frameStart:frameStart
                                         totalBudgetMs:totalBudgetMs];
        os_signpost_interval_end(spLog, spID, "ROIDecode", "decoded=%d", result != nil ? 1 : 0);
    }
    // 画面四周存在大面积纯白/纯黑留白（全屏展示的方形测试图、屏幕黑边等）时，对内容区域做一次快速识别：
    // 低对比码在大留白下容易被局部阈值压成全黑/全白，裁剪后只在内容区域上识别，命中后映射回原帧坐标。
    // Deep 帧在全图识别前执行，避免恢复任务在低对比码上先耗尽预算；Fast / Balanced 帧在全图识别失败后执行
    // （见下方），不占用全图识别的单帧预算，保证普通场景的首帧识别速度不受影响。
    if (!result && options.effort == QCDetectorEffortDeep) {
        NSArray<QCQRResult *> *manualCropResults = nil;
        result = [self decodeCroppedContentForGray:gray
                                          options:options
                                   totalBudgetMs:totalBudgetMs
                                       manualMode:manualMode
                                 outManualResults:&manualCropResults];
        if (manualMode && manualCropResults.count > 0) {
            [manualFrameResults addObjectsFromArray:manualCropResults];
        }
    }
    // 多码自动选择模式下先做一次单码快速识别作为保底：单码路径对小码、褶皱等场景的首次解出明显更快，
    // 且不会在解出一个码后继续全图搜索其它码。结果暂存，仍执行下方多码全图识别以按策略选择；
    // 多码识别在本帧预算内未解出任何结果时再使用保底结果。手动选择模式不适用（需要展示全部候选）。
    QCQRResult *singleFallbackResult = nil;
    if (!result && options.multi && !manualMode) {
        double singleElapsedMs = (CFAbsoluteTimeGetCurrent() - frameStart) * 1000.0;
        double singleBudgetMs = MIN(totalBudgetMs - singleElapsedMs, totalBudgetMs * 0.6);
        if (singleBudgetMs >= 20.0) {
            QCQROptions singleOptions = options;
            singleOptions.multi = NO;
            singleOptions.maxResults = 1;
            singleOptions.returnUnreadableDetections = NO;
            singleOptions.timeBudgetMs = singleBudgetMs;
            NSError *singleError = nil;
            QCQRResult *singleResult = QCQRDecodeGray(gray, &singleOptions, &singleError);
            if (singleResult && singleResult.decoded) {
                singleFallbackResult = singleResult;
            }
        }
    }
    if (!result) {
        os_log_t spLog = QCScannerSignpostLog();
        os_signpost_id_t spID = os_signpost_id_generate(spLog);
        os_signpost_interval_begin(spLog, spID, "FullDecode", "mode=%s budget_ms=%.1f",
                                   autoMode ? "auto" : "fixed", totalBudgetMs);
        if (autoMode) {
            // Auto 档保留不可读候选用于后续帧 ROI 复用；预算扣除已用于 ROI 尝试的耗时。
            options.returnUnreadableDetections = YES;
            double elapsedMs = (CFAbsoluteTimeGetCurrent() - frameStart) * 1000.0;
            double remainingMs = totalBudgetMs - elapsedMs;
            if (remainingMs < 20.0) {
                remainingMs = 20.0;
            }
            options.timeBudgetMs = remainingMs;
            NSError *error = nil;
            NSArray<QCQRResult *> *allResults = QCQRDecodeAllGray(gray, &options, &error);
            if (manualMode) {
                if (allResults.count > 0) {
                    [manualFrameResults addObjectsFromArray:allResults];
                }
            } else {
                result = QCScannerPreferredDecodedResult(allResults, gray.width, gray.height,
                                                         self.multiCodeStrategy == QCScannerMultiCodeStrategyLargest);
            }
            if (!result) {
                [self.roiCache updateTracksWithResults:allResults gray:gray];
                [self.roiCache updatePatchesWithGray:gray reuseEnabled:self.liveROIReuseEnabled];
            }
        } else if (options.multi) {
            if (manualMode) {
                options.returnUnreadableDetections = YES;
            }
            NSError *error = nil;
            NSArray<QCQRResult *> *allResults = QCQRDecodeAllGray(gray, &options, &error);
            if (manualMode) {
                if (allResults.count > 0) {
                    [manualFrameResults addObjectsFromArray:allResults];
                }
            } else {
                result = QCScannerPreferredDecodedResult(allResults, gray.width, gray.height,
                                                     self.multiCodeStrategy == QCScannerMultiCodeStrategyLargest);
            }
        } else {
            NSError *error = nil;
            result = QCQRDecodeGray(gray, &options, &error);
        }
        os_signpost_interval_end(spLog, spID, "FullDecode", "mode=%s decoded=%d",
                                 autoMode ? "auto" : "fixed", result != nil ? 1 : 0);
    }
    // Deep 档亮度通道失败后，按 R/G/B 单通道从 CVPixelBuffer 直接恢复对比度，
    // 覆盖彩色反光/互补色导致亮度平坦的场景；Auto 档在连续失败升级到 Deep 帧时生效。
    // 亮度深搜可能已耗尽当前帧预算，因此为彩色兜底保留独立短预算（仅在帧确实存在色度对比时执行），
    // 避免彩色码每次 Deep 帧都因剩余预算为 0 被跳过而长期无法识别。
    if ((!result || !result.decoded) && options.effort == QCDetectorEffortDeep &&
        QCScannerPixelBufferHasChromaContrast(pixelBuffer)) {
        double colorBudgetMs = MIN(180.0, MAX(90.0, totalBudgetMs * 0.6));
        CFAbsoluteTime colorStart = CFAbsoluteTimeGetCurrent();
        QCChannelMode modes[3] = { QCChannelRed, QCChannelGreen, QCChannelBlue };
        QCQROptions colorOptions = options;
        NSError *colorError = nil;
        for (int i = 0; i < 3; i++) {
            double elapsedMs = (CFAbsoluteTimeGetCurrent() - colorStart) * 1000.0;
            double remainingMs = colorBudgetMs - elapsedMs;
            if (remainingMs <= 0.0) { break; }
            QCGrayImage *channel = QCScannerColorChannelFromPixelBuffer(pixelBuffer, modes[i], self.colorChannelBuffer);
            if (!channel || channel.width <= 0 || channel.height <= 0) { continue; }
            self.colorChannelBuffer = channel;
            colorOptions.timeBudgetMs = MAX(25.0, remainingMs);
            colorOptions.returnUnreadableDetections = NO;
            QCQRResult *colorResult = QCQRDecodeGray(channel, &colorOptions, &colorError);
            if (colorResult != nil && colorResult.decoded) {
                if (manualMode) {
                    [manualFrameResults addObject:colorResult];
                } else {
                    result = colorResult;
                }
                break;
            }
        }
    }
    // 多码全图识别（含彩色兜底）未解出任何结果时，使用单码快速识别得到的保底结果。
    if (!(result && result.decoded) && singleFallbackResult) {
        result = singleFallbackResult;
    }
    // Fast / Balanced 帧：全图识别与彩色兜底都未命中时，再对留白裁剪后的内容区域做一次快速识别。
    // 仅在识别失败的帧上产生额外耗时，且使用独立的小预算，不挤占上面全图识别的预算。
    if (!result && options.effort != QCDetectorEffortDeep) {
        NSArray<QCQRResult *> *manualCropResults = nil;
        result = [self decodeCroppedContentForGray:gray
                                          options:options
                                   totalBudgetMs:totalBudgetMs
                                       manualMode:manualMode
                                 outManualResults:&manualCropResults];
        if (manualMode && manualCropResults.count > 0) {
            [manualFrameResults addObjectsFromArray:manualCropResults];
        }
    }
    if (manualMode) {
        [self qc_handleManualFrameResults:manualFrameResults
                                     gray:gray
                               frameStart:frameStart
                            budgetSeconds:budgetSeconds
                                  outResult:&result];
        if (!result) {
            return;
        }
    }
    if (!result || !result.decoded) {
        self.consecutiveMissCount = self.consecutiveMissCount + 1;
        // 画面中存在疑似二维码候选（不可读检测、ROI 跟踪或历史最佳补丁）却始终解不出时才放宽预算；
        // 对着无码画面时不放大，避免 Deep 帧长时间占用处理线程。
        BOOL hasCandidates = (result != nil || [self.roiCache trackCount] > 0 || [self.roiCache patchCount] > 0);
        [self updateDeepFrameBudgetBoostForOptions:options
                                       frameStart:frameStart
                                    budgetSeconds:budgetSeconds
                                          decoded:NO
                                     hasCandidates:hasCandidates];
        [self updateAutoZoomRetryWithDecoded:NO hasCandidates:hasCandidates thermalState:thermalState];
        [self recordFrameDurationFromStart:frameStart budgetSeconds:budgetSeconds];
        return;
    }
    if (!self.scanning) {
        return;
    }
    [self updateDeepFrameBudgetBoostForOptions:options frameStart:frameStart budgetSeconds:budgetSeconds decoded:YES hasCandidates:NO];
    [self updateAutoZoomRetryWithDecoded:YES hasCandidates:NO thermalState:thermalState];
    [self recordFrameDurationFromStart:frameStart budgetSeconds:budgetSeconds];
    self.consecutiveMissCount = 0;
    [self.roiCache clearAll];
    self.scanning = NO;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf deliverResult:result];
    });
}

/// 按本帧结果调整 Deep 帧预算放大倍数：Auto 模式的 Deep 帧用满预算（>= 90%）、画面中存在疑似二维码候选
/// 且未识别时放大 1.5 倍，使 liveDeepFrameTimeBudget * 倍数不超过 1 秒；识别成功、Deep 帧上无候选或非 Auto 模式时复位为 1.0。
/// Auto 模式中 Deep 帧之间穿插的 Fast / Balanced 帧不重置倍数，否则倍数永远无法累积生效。
/// @param options 本帧识别选项。
/// @param frameStart 本帧开始处理的绝对时间。
/// @param budgetSeconds 本帧实际时间预算（秒）。
/// @param decoded 本帧是否识别成功。
/// @param hasCandidates 本帧是否检测到疑似二维码候选（不可读检测或 ROI 跟踪）。
- (void)updateDeepFrameBudgetBoostForOptions:(QCQROptions)options
                                 frameStart:(CFAbsoluteTime)frameStart
                              budgetSeconds:(NSTimeInterval)budgetSeconds
                                    decoded:(BOOL)decoded
                               hasCandidates:(BOOL)hasCandidates {
    if (decoded || self.liveScanMode != QCScannerLiveScanModeAuto || self.liveDeepFrameTimeBudget <= 0.0) {
        self.deepFrameBudgetBoost = 1.0;
        return;
    }
    // 非 Deep 帧只保留已累积的倍数，不参与放大或复位。
    if (options.effort != QCDetectorEffortDeep) {
        return;
    }
    if (!hasCandidates) {
        self.deepFrameBudgetBoost = 1.0;
        return;
    }
    double usedMs = (CFAbsoluteTimeGetCurrent() - frameStart) * 1000.0;
    if (budgetSeconds > 0.0 && usedMs >= budgetSeconds * 1000.0 * 0.9) {
        double maxBoost = 1.0 / self.liveDeepFrameTimeBudget;
        self.deepFrameBudgetBoost = MIN(maxBoost, self.deepFrameBudgetBoost * 1.5);
    }
}

/// 处理手动多码选择模式的一帧结果：判定是否多码场景、跨帧累计已解码候选并派发候选框；仅单码场景直接返回。
/// 必须在视频输出队列调用。
/// @param frameResults 本帧检测与兜底得到的全部结果（可含未解码候选），可为空数组。
/// @param gray 当前帧灰度图。
/// @param frameStart 本帧开始处理的绝对时间，用于耗时统计。
/// @param budgetSeconds 本帧时间预算（秒），用于跳帧策略。
/// @param outResult 单码场景且非等待点选时写入自动返回结果；多码场景、等待点选或无结果时为 nil。
- (void)qc_handleManualFrameResults:(NSArray<QCQRResult *> *)frameResults
                               gray:(QCGrayImage *)gray
                         frameStart:(CFAbsoluteTime)frameStart
                      budgetSeconds:(NSTimeInterval)budgetSeconds
                          outResult:(QCQRResult * _Nullable * _Nullable)outResult {
    if (outResult) { *outResult = nil; }
    NSInteger distinctCount = QCScannerDistinctDetectionCount(frameResults, gray.width, gray.height);
    NSArray<QCQRResult *> *decoded = QCScannerDecodedResults(frameResults);
    BOOL waiting = self.waitingForManualSelection;
    // 仅当前帧确实检测到多个互不重叠的候选时判定为多码场景；等待点选期间即使画面只剩单码也继续保持等待。
    BOOL multiScene = distinctCount >= 2 || decoded.count >= 2;
    if (multiScene) {
        for (QCQRResult *r in decoded) {
            if (r.text.length == 0) { continue; }
            NSUInteger existing = NSNotFound;
            for (NSUInteger i = 0; i < self.manualCandidateBuffer.count; i++) {
                if ([self.manualCandidateBuffer[i].text isEqualToString:r.text]) {
                    existing = i;
                    break;
                }
            }
            if (existing != NSNotFound) {
                [self.manualCandidateBuffer replaceObjectAtIndex:existing withObject:r];
            } else {
                [self.manualCandidateBuffer addObject:r];
            }
        }
        if (self.manualCandidateBuffer.count > 0) {
            self.manualMissCount = 0;
            self.consecutiveMissCount = 0;
            [self recordFrameDurationFromStart:frameStart budgetSeconds:budgetSeconds];
            NSArray<QCQRResult *> *candidates = [self.manualCandidateBuffer copy];
            CGSize bufferSize = CGSizeMake((CGFloat)gray.width, (CGFloat)gray.height);
            __weak typeof(self) weakSelfManual = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelfManual) strongSelf = weakSelfManual;
                if (strongSelf) {
                    [strongSelf showMultiCodeCandidates:candidates bufferSize:bufferSize];
                }
            });
            return;
        }
        // 检测到多个候选但当前都未解码：不自动返回，按失败帧累计以触发档位升级。
        self.consecutiveMissCount = self.consecutiveMissCount + 1;
        [self recordFrameDurationFromStart:frameStart budgetSeconds:budgetSeconds];
        return;
    }
    if (waiting && self.manualCandidateBuffer.count > 0) {
        if (distinctCount == 0) {
            NSUInteger misses = self.manualMissCount + 1;
            self.manualMissCount = misses;
            if (misses >= 12) {
                [self.manualCandidateBuffer removeAllObjects];
                self.manualMissCount = 0;
                self.waitingForManualSelection = NO;
                __weak typeof(self) weakSelfClear = self;
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelfClear) strongSelf = weakSelfClear;
                    if (strongSelf) {
                        [strongSelf clearMultiCodeCandidates];
                    }
                });
            }
            [self recordFrameDurationFromStart:frameStart budgetSeconds:budgetSeconds];
            return;
        }
        for (QCQRResult *r in decoded) {
            if (r.text.length == 0) { continue; }
            NSUInteger existing = NSNotFound;
            for (NSUInteger i = 0; i < self.manualCandidateBuffer.count; i++) {
                if ([self.manualCandidateBuffer[i].text isEqualToString:r.text]) {
                    existing = i;
                    break;
                }
            }
            if (existing != NSNotFound) {
                [self.manualCandidateBuffer replaceObjectAtIndex:existing withObject:r];
            } else {
                [self.manualCandidateBuffer addObject:r];
            }
        }
        self.manualMissCount = 0;
        [self recordFrameDurationFromStart:frameStart budgetSeconds:budgetSeconds];
        NSArray<QCQRResult *> *candidates = [self.manualCandidateBuffer copy];
        CGSize bufferSize = CGSizeMake((CGFloat)gray.width, (CGFloat)gray.height);
        __weak typeof(self) weakSelfManual = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelfManual) strongSelf = weakSelfManual;
            if (strongSelf) {
                [strongSelf showMultiCodeCandidates:candidates bufferSize:bufferSize];
            }
        });
        return;
    }
    // 单码场景：清空残留累计并沿用普通单结果回调；仍等待点选时绝不自动返回单码。
    if (waiting) {
        [self recordFrameDurationFromStart:frameStart budgetSeconds:budgetSeconds];
        return;
    }
    [self.manualCandidateBuffer removeAllObjects];
    self.manualMissCount = 0;
    if (decoded.count >= 1 && distinctCount <= 1) {
        if (outResult) { *outResult = decoded.firstObject; }
    }
}

/// 裁掉画面四周大面积纯白/纯黑留白后，仅在内容区域上用 Fast 档识别一次，并把结果坐标映射回原帧。
/// 裁剪后优先走 Fast 首轮定位+Otsu 回退链路，避免 Deep 恢复任务在低对比码上先耗尽兜底预算。
/// @param gray 当前帧灰度图。
/// @param options 当前帧检测选项（多码配置沿用）。
/// @param totalBudgetMs 当前帧总预算（毫秒），裁剪尝试最多使用其中的一部分。
/// @param manualMode 是否为多码手动选择模式。
/// @param outManualResults 手动选择模式下的全部检测结果输出（含未解码候选），调用方据此交给手动多码处理。
/// @return 识别到的单个结果；无留白、未识别或手动选择模式时返回 nil。
- (nullable QCQRResult *)decodeCroppedContentForGray:(QCGrayImage *)gray
                                             options:(QCQROptions)options
                                       totalBudgetMs:(double)totalBudgetMs
                                           manualMode:(BOOL)manualMode
                                 outManualResults:(NSArray<QCQRResult *> *_Nullable *_Nullable)outManualResults {
    if (outManualResults) { *outManualResults = nil; }
    CGRect cropRect = CGRectZero;
    if (!QCScannerContentCropRect(gray, &cropRect)) {
        return nil;
    }
    int cx = (int)cropRect.origin.x;
    int cy = (int)cropRect.origin.y;
    QCGrayImage *cropped = [gray cropX0:cx y0:cy x1:cx + (int)cropRect.size.width y1:cy + (int)cropRect.size.height];
    if (!cropped || cropped.width <= 0 || cropped.height <= 0) {
        return nil;
    }
    QCQROptions cropOptions = options;
    cropOptions.effort = QCDetectorEffortFast;
    cropOptions.timeBudgetMs = MIN(90.0, totalBudgetMs * 0.4);
    cropOptions.returnUnreadableDetections = manualMode;
    NSError *cropError = nil;
    if (options.multi) {
        NSArray<QCQRResult *> *cropResults = QCQRDecodeAllGray(cropped, &cropOptions, &cropError);
        NSMutableArray<QCQRResult *> *mapped = [NSMutableArray array];
        for (QCQRResult *r in cropResults) {
            if (r.decoded) {
                [mapped addObject:QCScannerResultByOffset(r, cx, cy)];
            } else if (manualMode) {
                [mapped addObject:QCScannerResultByOffset(r, cx, cy)];
            }
        }
        if (manualMode) {
            if (outManualResults) { *outManualResults = [mapped copy]; }
            return nil;
        }
        QCQRResult *best = QCScannerPreferredDecodedResult(cropResults, cropped.width, cropped.height,
                                                           self.multiCodeStrategy == QCScannerMultiCodeStrategyLargest);
        return best ? QCScannerResultByOffset(best, cx, cy) : nil;
    }
    QCQRResult *raw = QCQRDecodeGray(cropped, &cropOptions, &cropError);
    return (raw && raw.decoded) ? QCScannerResultByOffset(raw, cx, cy) : nil;
}

#pragma mark - Result

/// 通过统一回调投递识别结果或取消事件。
/// @param results 本次结果数组。
/// @param source 结果来源。
- (void)qc_notifyResults:(NSArray<QCQRResult *> * _Nullable)results source:(QCScanResultSource)source event:(QCScanCallbackEvent)event {
    if (event == QCScanCallbackEventResults) {
        if (results.count == 0) {
            return;
        }
        results = [results copy];
    } else {
        results = nil;
    }
    if (self.resultsHandler) {
        self.resultsHandler(results, source, event);
        return;
    }
    SEL selector = @selector(scannerViewController:didReceiveResults:source:event:);
    if ([self.delegate respondsToSelector:selector]) {
        [self.delegate scannerViewController:self didReceiveResults:results source:source event:event];
    }
}

/// 在主线程派发识别结果并触发对应回调。
/// @param result 识别结果。
- (void)deliverResult:(QCQRResult *)result {
    if (!result) {
        return;
    }
    if (!self.continuousScan) {
        [self stopScanning];
    }
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [feedback prepare];
    [feedback impactOccurred];

    [self qc_notifyResults:@[result] source:QCScanResultSourceCamera event:QCScanCallbackEventResults];
    if (self.continuousScan) {
        [self scheduleResumeAfterResult];
    }
}

/// 执行 scheduleResumeAfterResult 对应的业务逻辑。
- (void)scheduleResumeAfterResult {
    NSTimeInterval delay = self.continuousScanInterval;
    if (delay <= 0.0) {
        delay = 1.5;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (!strongSelf.viewVisible || !strongSelf.cameraAuthorized) {
            return;
        }
        if (strongSelf.presentedViewController) {
            return;
        }
        [strongSelf startSessionAndScanning];
    });
}

#pragma mark - Manual Multi-Code Selection

/// 主线程：用多码场景下跨帧累计的候选刷新候选框；候选文本集合变化时回调 multiCodeCandidatesHandler。
/// @param candidates 多码场景下当前已解出的候选（1 个及以上，随跨帧识别补齐）。
/// @param bufferSize 相机图像像素尺寸，用于把结果坐标映射到预览。
- (void)showMultiCodeCandidates:(NSArray<QCQRResult *> *)candidates bufferSize:(CGSize)bufferSize {
    if (self.presentedViewController || !self.scanning) {
        return;
    }
    if (candidates.count == 0) {
        return;
    }
    self.waitingForManualSelection = YES;
    self.multiCodeCandidateBufferSize = bufferSize;
    [self.multiCodeCandidates removeAllObjects];
    [self.multiCodeCandidates addObjectsFromArray:candidates];

    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    for (QCQRResult *r in candidates) {
        if (![texts containsObject:r.text]) { [texts addObject:r.text]; }
    }
    [texts sortUsingSelector:@selector(compare:)];
    BOOL changed = ![texts isEqualToArray:self.multiCodeCandidateTexts];
    self.multiCodeCandidateTexts = texts;

    if (self.showsMultiCodeCandidateBoxes) {
        if (changed) {
            for (UIView *box in self.multiCodeBoxes.allValues) {
                [box removeFromSuperview];
            }
            [self.multiCodeBoxes removeAllObjects];
        }
        [self rebuildMultiCodeCandidateBoxes];
        self.hintLabel.text = candidates.count > 1
            ? @"检测到多个二维码，请点击选择"
            : @"检测到多个二维码，正在识别更多结果，请点击候选框选择";
    }
    if (changed && self.multiCodeCandidatesHandler) {
        self.multiCodeCandidatesHandler(self, [candidates copy]);
    }
}

/// 主线程：按候选文本复用或新建候选框视图，并更新其外框与文案。
- (void)rebuildMultiCodeCandidateBoxes {
    NSInteger index = 0;
    for (QCQRResult *r in self.multiCodeCandidates) {
        index++;
        UIView *box = self.multiCodeBoxes[r.text];
        if (!box) {
            box = [[UIView alloc] init];
            box.backgroundColor = [self.accentColor colorWithAlphaComponent:0.16];
            box.layer.borderColor = self.accentColor.CGColor;
            box.layer.borderWidth = 2.0;
            box.layer.cornerRadius = 8.0;
            box.accessibilityLabel = [NSString stringWithFormat:@"二维码候选 %ld", (long)index];
            box.isAccessibilityElement = YES;
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                                     action:@selector(handleMultiCodeBoxTap:)];
            [box addGestureRecognizer:tap];

            UILabel *badge = [[UILabel alloc] init];
            badge.font = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
            badge.textColor = [UIColor blackColor];
            badge.backgroundColor = self.accentColor;
            badge.layer.cornerRadius = 9.0;
            badge.clipsToBounds = YES;
            badge.textAlignment = NSTextAlignmentCenter;
            badge.tag = 9001;
            [box addSubview:badge];

            UILabel *caption = [[UILabel alloc] init];
            caption.font = [UIFont systemFontOfSize:12];
            caption.textColor = [UIColor whiteColor];
            caption.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.6];
            caption.layer.cornerRadius = 4.0;
            caption.clipsToBounds = YES;
            caption.lineBreakMode = NSLineBreakByTruncatingTail;
            caption.tag = 9002;
            [box addSubview:caption];

            UILabel *title = [[UILabel alloc] init];
            title.font = [UIFont systemFontOfSize:11];
            title.textColor = self.accentColor;
            title.text = @"点击选择";
            title.tag = 9003;
            [box addSubview:title];

            self.multiCodeBoxes[r.text] = box;
            [self.previewContainer addSubview:box];
        }
        box.tag = index;
        ((UILabel *)[box viewWithTag:9001]).text = [NSString stringWithFormat:@"%ld", (long)index];
        ((UILabel *)[box viewWithTag:9002]).text = r.text;
    }
    [self layoutMultiCodeCandidateBoxes];
}

/// 主线程：把每个候选的四角坐标按等比填充映射到预览容器，并同步候选框与内部标签的 Frame。
- (void)layoutMultiCodeCandidateBoxes {
    if (self.multiCodeCandidates.count == 0) {
        return;
    }
    for (QCQRResult *r in self.multiCodeCandidates) {
        UIView *box = self.multiCodeBoxes[r.text];
        if (!box) { continue; }
        CGRect rect = [self previewRectForQuad:r.quad bufferSize:self.multiCodeCandidateBufferSize];
        if (CGRectIsEmpty(rect)) { continue; }
        box.frame = CGRectInset(rect, -8.0, -8.0);

        UILabel *badge = (UILabel *)[box viewWithTag:9001];
        CGSize badgeSize = CGSizeMake(18.0, 18.0);
        badge.frame = CGRectMake(-6.0, -6.0, badgeSize.width, badgeSize.height);
        UILabel *title = (UILabel *)[box viewWithTag:9003];
        [title sizeToFit];
        title.frame = CGRectMake(CGRectGetMaxX(box.bounds) - CGRectGetWidth(title.frame) + 4.0,
                                 CGRectGetMinY(box.bounds) - 16.0,
                                 CGRectGetWidth(title.frame), CGRectGetHeight(title.frame));

        UILabel *caption = (UILabel *)[box viewWithTag:9002];
        CGFloat captionWidth = MIN(CGRectGetWidth(box.bounds) + 16.0, CGRectGetWidth(self.previewContainer.bounds) - 32.0);
        CGFloat captionX = CGRectGetMidX(box.bounds) - captionWidth * 0.5;
        captionX = MAX(16.0, MIN(captionX, CGRectGetWidth(self.previewContainer.bounds) - captionWidth - 16.0));
        CGFloat captionY = CGRectGetMaxY(box.bounds) + 6.0;
        if (captionY + 20.0 > CGRectGetHeight(self.previewContainer.bounds)) {
            captionY = CGRectGetMinY(box.bounds) - 26.0;
        }
        caption.frame = CGRectMake(captionX - CGRectGetMinX(box.frame), captionY - CGRectGetMinY(box.frame),
                                   captionWidth, 20.0);
        caption.textAlignment = NSTextAlignmentCenter;
    }
}

/// 把相机图像像素坐标下的四角四边形换算为预览容器坐标中的外接矩形。
/// 预览层使用等比填充（AVLayerVideoGravityResizeAspectFill），缓冲区已随预览方向旋转，二者方向一致。
/// @param quad 结果四角像素坐标。
/// @param bufferSize 相机图像像素尺寸。
/// @return 预览容器坐标下的外接矩形；尺寸无效时返回 CGRectZero。
- (CGRect)previewRectForQuad:(QCQuad)quad bufferSize:(CGSize)bufferSize {
    CGRect bounds = self.previewContainer.bounds;
    if (bufferSize.width <= 0 || bufferSize.height <= 0 || CGRectIsEmpty(bounds)) {
        return CGRectZero;
    }
    CGFloat scale = MAX(CGRectGetWidth(bounds) / bufferSize.width, CGRectGetHeight(bounds) / bufferSize.height);
    CGFloat offsetX = (CGRectGetWidth(bounds) - bufferSize.width * scale) * 0.5;
    CGFloat offsetY = (CGRectGetHeight(bounds) - bufferSize.height * scale) * 0.5;
    double minX = DBL_MAX, minY = DBL_MAX, maxX = -DBL_MAX, maxY = -DBL_MAX;
    for (int i = 0; i < 4; i++) {
        double x = quad.p[i].x, y = quad.p[i].y;
        if (x < minX) { minX = x; }
        if (x > maxX) { maxX = x; }
        if (y < minY) { minY = y; }
        if (y > maxY) { maxY = y; }
    }
    return CGRectMake((CGFloat)minX * scale + offsetX, (CGFloat)minY * scale + offsetY,
                      (CGFloat)(maxX - minX) * scale, (CGFloat)(maxY - minY) * scale);
}

/// 候选框点击：按候选序号确认对应结果。
/// @param gesture 候选框上的点击手势。
- (void)handleMultiCodeBoxTap:(UITapGestureRecognizer *)gesture {
    NSInteger index = gesture.view.tag;
    if (index >= 1 && index <= (NSInteger)self.multiCodeCandidates.count) {
        [self selectMultiCodeResult:self.multiCodeCandidates[index - 1]];
    }
}

/// 主线程：确认使用某个候选结果并按普通识别成功流程回调。
/// @param result 当前候选中的某个识别结果。
- (void)selectMultiCodeResult:(QCQRResult *)result {
    if (!result || !self.waitingForManualSelection) {
        return;
    }
    QCQRResult *matched = nil;
    for (QCQRResult *c in self.multiCodeCandidates) {
        if (c == result) {
            matched = c;
            break;
        }
        // 业务方可能持有跨帧的旧结果对象：文本与四角坐标一致即视为同一候选。
        if ([c.text isEqualToString:result.text]) {
            BOOL same = YES;
            for (int i = 0; i < 4 && same; i++) {
                double dx = c.quad.p[i].x - result.quad.p[i].x;
                double dy = c.quad.p[i].y - result.quad.p[i].y;
                if (dx * dx + dy * dy > 25.0) { same = NO; }
            }
            if (same) {
                matched = c;
                break;
            }
        }
    }
    if (!matched) {
        return;
    }
    [self clearMultiCodeCandidates];
    if (!self.scanning) {
        return;
    }
    [self deliverResult:matched];
}

/// 主线程：取消手动选择，清空候选框并恢复实时扫描。
- (void)cancelMultiCodeSelection {
    [self clearMultiCodeCandidates];
}

/// 主线程：返回某个当前候选在扫描页 view 坐标系中的外接矩形。
/// @param result 当前候选中的某个识别结果。
/// @return 候选外接矩形；不是当前候选或尚无候选时返回 CGRectZero。
- (CGRect)rectForMultiCodeCandidate:(QCQRResult *)result {
    if (!result) {
        return CGRectZero;
    }
    for (QCQRResult *c in self.multiCodeCandidates) {
        if (c == result) {
            CGRect rect = [self previewRectForQuad:c.quad bufferSize:self.multiCodeCandidateBufferSize];
            return [self.view convertRect:rect fromView:self.previewContainer];
        }
    }
    return CGRectZero;
}

/// 主线程：清空候选、候选框与等待标记，并恢复提示文案。
- (void)clearMultiCodeCandidates {
    self.waitingForManualSelection = NO;
    self.manualMissCount = 0;
    [self.multiCodeCandidates removeAllObjects];
    for (UIView *box in self.multiCodeBoxes.allValues) {
        [box removeFromSuperview];
    }
    [self.multiCodeBoxes removeAllObjects];
    self.multiCodeCandidateTexts = @[];
    self.hintLabel.text = self.hintText;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.videoOutputQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) { return; }
        [strongSelf.manualCandidateBuffer removeAllObjects];
        strongSelf.manualMissCount = 0;
    });
}

#pragma mark - Torch

/// 处理 handleTorchButtonTap 对应的交互、通知或业务事件。
- (void)handleTorchButtonTap {
    [self setTorchOn:!self.torchOn completion:nil];
}

/// 设置 TorchOn:completion: 对应的属性值并刷新界面。
/// @param on 目标开关状态。
/// @param completion 处理完成后的回调块。
- (void)setTorchOn:(BOOL)on completion:(void (^ _Nullable)(BOOL success))completion {
    AVCaptureDevice *device = self.videoInput.device;
    AVCaptureTorchMode targetMode = on ? AVCaptureTorchModeOn : AVCaptureTorchModeOff;
    if (!device || !device.hasTorch || ![device isTorchModeSupported:targetMode]) {
        if (completion) {
            completion(NO);
        }
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.sessionQueue, ^{
        NSError *error = nil;
        BOOL success = NO;
        if ([device lockForConfiguration:&error]) {
            if ([device isTorchModeSupported:targetMode]) {
                device.torchMode = targetMode;
                success = YES;
            }
            [device unlockForConfiguration];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (success) {
                strongSelf.torchOn = on;
                [strongSelf updateTorchButtonAppearance];
            }
            if (completion) {
                completion(success);
            }
        });
    });
}

#pragma mark - Button Appearance

/// 应用 applyButtonAppearance 对应的配置或样式。
- (void)applyButtonAppearance {
    if (!self.isViewLoaded) {
        return;
    }
    NSArray<UIButton *> *buttons = @[self.closeButton, self.torchButton, self.albumButton];
    for (UIButton *button in buttons) {
        button.backgroundColor = self.buttonBackgroundColor;
        button.tintColor = self.buttonTintColor;
        [button setTitleColor:self.buttonTintColor forState:UIControlStateNormal];
    }
}

/// 解析并返回对应的图片资源。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UIImage *)resolvedBackButtonImage {
    UIImage *image = self.backButtonImage;
    if (!image) {
        image = [UIImage qc_scannerImageNamed:@"scankit_back"];
    }
    if (!image) {
        image = [UIImage qc_scannerSymbolNamed:@"chevron.left" pointSize:18.0];
    }
    if (!image) {
        image = [UIImage qc_scannerSymbolNamed:@"arrow.left" pointSize:18.0];
    }
    if (!image) {
        image = [UIImage qc_scannerSymbolNamed:@"xmark" pointSize:18.0];
    }
    return [UIImage qc_scannerFittedImage:image maxSize:CGSizeMake(22.0, 22.0)];
}

/// 执行 updateBackButtonAppearance，刷新相关状态或外观。
- (void)updateBackButtonAppearance {
    if (!self.isViewLoaded) {
        return;
    }
    UIButton *button = self.closeButton;
    button.hidden = !self.showsBackButton;
    button.backgroundColor = self.buttonBackgroundColor;
    button.tintColor = self.buttonTintColor;
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
    [button setImage:nil forState:UIControlStateNormal];
    [button setTitle:nil forState:UIControlStateNormal];
    UIImage *image = [self resolvedBackButtonImage];
    if (image) {
        [button setImage:image forState:UIControlStateNormal];
    }
    if (self.backButtonTitle.length > 0) {
        button.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
        [button setTitle:self.backButtonTitle forState:UIControlStateNormal];
        [button setTitleColor:self.buttonTintColor forState:UIControlStateNormal];
    }
    NSString *accessibilityLabel = self.backButtonAccessibilityLabel;
    if (accessibilityLabel.length == 0) {
        if (self.backButtonTitle.length > 0) {
            accessibilityLabel = self.backButtonTitle;
        } else {
            accessibilityLabel = @"关闭";
        }
    }
    button.accessibilityLabel = accessibilityLabel;
    [self.view setNeedsLayout];
}

/// 执行 updateTorchButtonAppearance，刷新相关状态或外观。
- (void)updateTorchButtonAppearance {
    UIImage *image = self.torchOn ? self.torchButtonOnImage : self.torchButtonImage;
    if (!image) {
        NSString *symbolName = self.torchOn ? @"flashlight.on.fill" : @"flashlight.off.fill";
        image = [UIImage qc_scannerSymbolNamed:symbolName pointSize:22.0];
        if (!image) {
            image = [UIImage qc_scannerSymbolNamed:@"bolt.fill" pointSize:22.0];
        }
    }
    if (image) {
        [self.torchButton setImage:image forState:UIControlStateNormal];
    }
    self.torchButton.backgroundColor = self.buttonBackgroundColor;
    self.torchButton.tintColor = self.buttonTintColor;
    self.torchButton.accessibilityLabel = self.torchOn ? @"关闭手电筒" : @"打开手电筒";
}

/// 执行 updateAlbumButtonAppearance，刷新相关状态或外观。
- (void)updateAlbumButtonAppearance {
    UIImage *image = self.albumButtonImage;
    if (!image) {
        image = [UIImage qc_scannerImageNamed:@"scankit_album"];
    }
    if (!image) {
        image = [UIImage qc_scannerSymbolNamed:@"photo.on.rectangle" pointSize:22.0];
    }
    image = [UIImage qc_scannerFittedImage:image maxSize:CGSizeMake(24.0, 24.0)];
    if (image) {
        [self.albumButton setImage:image forState:UIControlStateNormal];
    }
    self.albumButton.backgroundColor = self.buttonBackgroundColor;
    self.albumButton.tintColor = self.buttonTintColor;
}

/// 执行 refreshTorchAvailability，刷新控件可用性与界面状态。
- (void)refreshTorchAvailability {
    if (!self.isViewLoaded) {
        return;
    }
    AVCaptureDevice *device = self.videoInput.device;
    BOOL hasTorch = (device != nil) && device.hasTorch && [device isTorchModeSupported:AVCaptureTorchModeOn];
    BOOL show = self.showsTorchButton && self.cameraAuthorized && hasTorch;
    self.torchButton.hidden = !show;
    [self.view setNeedsLayout];
}

/// 执行 refreshAlbumAvailability，刷新控件可用性与界面状态。
- (void)refreshAlbumAvailability {
    if (!self.isViewLoaded) {
        return;
    }
    BOOL show = self.showsAlbumButton;
    self.albumButton.hidden = !show;
    [self.view setNeedsLayout];
}

#pragma mark - Album Picker

/// 处理 handleAlbumButtonTap 对应的交互、通知或业务事件。
- (void)handleAlbumButtonTap {
    if (!self.loadingView.hidden) {
        return;
    }
    [self stopScanning];
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

/// 处理相册选择器完成选择后的结果。
/// @param picker 相册选择器。
/// @param results 相册选择结果数组。
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    if (results.count == 0) {
        [picker dismissViewControllerAnimated:YES completion:^{
            [self resumeAfterAlbumWithoutResult];
        }];
        return;
    }
    NSItemProvider *provider = results.firstObject.itemProvider;
    __weak typeof(self) weakSelf = self;
    [picker dismissViewControllerAnimated:YES completion:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (![provider canLoadObjectOfClass:[UIImage class]]) {
            [strongSelf showToast:@"无法读取所选图片"];
            [strongSelf resumeAfterAlbumWithoutResult];
            return;
        }
        [strongSelf showAlbumDecodingState];
        [provider loadObjectOfClass:[UIImage class] completionHandler:^(__kindof id<NSItemProviderReading> _Nullable object, NSError * _Nullable error) {
            (void)error;
            UIImage *image = [object isKindOfClass:[UIImage class]] ? (UIImage *)object : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                if (!image) {
                    [strongSelf hideAlbumDecodingState];
                    [strongSelf showToast:@"无法读取所选图片"];
                    [strongSelf resumeAfterAlbumWithoutResult];
                    return;
                }
                [strongSelf decodeAlbumImage:image];
            });
        }];
    }];
}

/// 对输入图像执行二维码解码流程。
/// @param image 输入图像。
- (void)decodeAlbumImage:(UIImage *)image {
    [self showAlbumDecodingState];
    QCQROptions options = self.qrOptions;
    // 相册静态图按配置启用多码或单码模式：多码时一次性返回去重后的全部可解码二维码（受 albumMaxResults 限制），
    // 单码时直接按单结果快速返回，减少多码搜索与结果整理耗时。
    NSInteger albumLimit = [self qc_albumResultLimit];
    options.multi = self.albumMultiCodeEnabled;
    options.maxResults = (int)albumLimit;
    options.returnUnreadableDetections = NO;
    options.effort = QCDetectorEffortDeep;
    // 相册图以 Deep 档完整恢复作为兜底，并用短预算 Fast 预检加快普通照片；极端污损图可能长时间停在加载态，
    // 用 albumDecodeTimeBudget 上限保证必有结束时间。业务方显式设置了更短预算时保留其值。
    double budgetMs = self.albumDecodeTimeBudget > 0 ? self.albumDecodeTimeBudget * 1000.0 : 0.0;
    if (budgetMs > 0 && (options.timeBudgetMs <= 0.0 || options.timeBudgetMs > budgetMs)) {
        options.timeBudgetMs = budgetMs;
    }
    // 相册首轮快速预检：普通照片在 Fast 多码路径下通常几十毫秒即可返回全部可解码结果，
    // 避免直接进入 Deep 深搜时被异常耗时拖到超时；Fast 未识别仍会执行下方完整 Deep 链路，不降低识别能力。
    QCQROptions fastOptions = options;
    fastOptions.effort = QCDetectorEffortFast;
    double fastBudgetMs = budgetMs > 0.0 ? MIN(500.0, budgetMs * 0.2) : 500.0;
    fastOptions.timeBudgetMs = fastBudgetMs;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        __strong typeof(weakSelf) decodeSelf = weakSelf;
        if (!decodeSelf) {
            return;
        }
        NSArray<QCQRResult *> *results = @[];
        CFAbsoluteTime decodeStart = CFAbsoluteTimeGetCurrent();
        // 大图先识别缩小后的版本：全分辨率照片上的二维码模块通常远大于识别所需，缩小后耗时降低数倍；
        // 缩小图未识别时再对原图执行完整 Deep 恢复链路，保证识别能力不减弱。
        CGImageRef scaledImage = QCScannerCreateDownscaledCGImage(image, 2048.0);
        if (scaledImage) {
            NSError *scaledError = nil;
            results = [decodeSelf qc_validAlbumResults:QCQRDecodeAll(scaledImage, &fastOptions, &scaledError)
                                                                       limit:albumLimit];
            if (results.count == 0) {
                results = [decodeSelf qc_validAlbumResults:QCQRDecodeAll(scaledImage, &options, &scaledError)
                                                                  limit:albumLimit];
            }
            CGImageRelease(scaledImage);
        }
        CGImageRef cgImage = (results.count > 0) ? NULL : QCScannerCreateNormalizedCGImage(image);
        if (cgImage) {
            NSError *error = nil;
            results = [decodeSelf qc_validAlbumResults:QCQRDecodeAll(cgImage, &fastOptions, &error)
                                                          limit:albumLimit];
            if (results.count == 0) {
                results = [decodeSelf qc_validAlbumResults:QCQRDecodeAll(cgImage, &options, &error)
                                                     limit:albumLimit];
            }
            CGImageRelease(cgImage);
        }
        // 识别耗时达到预算的 95% 且没有结果，视为超时而非“图中没有码”，用于区分提示文案。
        BOOL timedOut = (budgetMs > 0 && results.count == 0 &&
                         (CFAbsoluteTimeGetCurrent() - decodeStart) * 1000.0 >= budgetMs * 0.95);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf hideAlbumDecodingState];
            if (results.count > 0) {
                [strongSelf deliverAlbumResults:results];
            } else {
                [strongSelf showToast:timedOut ? @"识别超时，请尝试更清晰的图片" : @"未识别到二维码"];
                [strongSelf resumeAfterAlbumWithoutResult];
            }
        });
    });
}

/// 设置相册最多返回的二维码数量，限制在 1–16。
/// @param albumMaxResults 配置的返回数量。
- (void)setAlbumMaxResults:(NSInteger)albumMaxResults {
    _albumMaxResults = MAX((NSInteger)1, MIN((NSInteger)16, albumMaxResults));
}

/// 计算相册识别有效结果上限。
/// @return 多码启用时返回配置上限（兼容 qrOptions 更大值，最高 16），关闭时返回 1。
- (NSInteger)qc_albumResultLimit {
    if (!self.albumMultiCodeEnabled) {
        return 1;
    }
    NSInteger limit = MAX((NSInteger)1, MIN((NSInteger)16, self.albumMaxResults));
    if (self.qrOptions.maxResults > limit) {
        limit = MIN((NSInteger)16, (NSInteger)self.qrOptions.maxResults);
    }
    return limit;
}

/// 过滤空文本并去重相册多码识别结果，按配置上限截断。
/// @param results 原始二维码结果数组。
/// @param limit 最大返回数量。
/// @return 有效且去重后的结果数组。
- (NSArray<QCQRResult *> *)qc_validAlbumResults:(nullable NSArray<QCQRResult *> *)results
                                           limit:(NSInteger)limit {
    if (results.count == 0 || limit <= 0) {
        return @[];
    }
    NSMutableArray<QCQRResult *> *valid = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (QCQRResult *result in results) {
        if (!result.decoded || result.text.length == 0) {
            continue;
        }
        if ([seen containsObject:result.text]) {
            continue;
        }
        [seen addObject:result.text];
        [valid addObject:result];
        if ((NSInteger)valid.count >= limit) {
            break;
        }
    }
    return [valid copy];
}

/// 投递相册多码识别结果到统一回调。
/// @param results 全部有效二维码结果。
- (void)deliverAlbumResults:(NSArray<QCQRResult *> *)results {
    if (results.count == 0) {
        return;
    }
    if (!self.continuousScan) {
        [self stopScanning];
    }
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [feedback prepare];
    [feedback impactOccurred];
    [self qc_notifyResults:results source:QCScanResultSourceAlbum event:QCScanCallbackEventResults];
    if (self.continuousScan) {
        [self scheduleResumeAfterResult];
    }
}

/// 显示相册图片识别中的加载遮罩与状态文案，同时拦截重复点击。
- (void)showAlbumDecodingState {
    if (!self.isViewLoaded) {
        return;
    }
    [self.view bringSubviewToFront:self.loadingView];
    self.loadingView.hidden = NO;
    [self.loadingIndicator startAnimating];
    [self.view setNeedsLayout];
}

/// 隐藏相册图片识别加载遮罩并停止指示器动画。
- (void)hideAlbumDecodingState {
    if (!self.isViewLoaded) {
        return;
    }
    [self.loadingIndicator stopAnimating];
    self.loadingView.hidden = YES;
    [self.view setNeedsLayout];
}

/// 恢复之前暂停或中断的流程。
- (void)resumeAfterAlbumWithoutResult {
    if (self.viewVisible && self.cameraAuthorized && self.sessionConfigured) {
        [self startSessionAndScanning];
    }
}

#pragma mark - Notifications

/// 处理 handleAppWillResignActive: 对应的交互、通知或业务事件。
/// @param notification 通知对象。
- (void)handleAppWillResignActive:(NSNotification *)notification {
    (void)notification;
    [self.scanOverlayView stopScanLineAnimation];
    [self stopScanning];
    [self setTorchOn:NO completion:nil];
}

/// 处理 handleAppDidBecomeActive: 对应的交互、通知或业务事件。
/// @param notification 通知对象。
- (void)handleAppDidBecomeActive:(NSNotification *)notification {
    (void)notification;
    if (!self.viewVisible) {
        return;
    }
    if (self.messageView.hidden) {
        [self.scanOverlayView startScanLineAnimation];
    }
    [self beginCameraFlow];
}

#pragma mark - Video Orientation

/// 执行 updateVideoOrientation，刷新相关状态或外观。
- (void)updateVideoOrientation {
    NSMutableArray<AVCaptureConnection *> *connections = [NSMutableArray arrayWithCapacity:2];
    AVCaptureConnection *dataConnection = [self.videoOutput connectionWithMediaType:AVMediaTypeVideo];
    if (dataConnection) {
        [connections addObject:dataConnection];
    }
    AVCaptureConnection *previewConnection = self.previewLayer.connection;
    if (previewConnection && previewConnection != dataConnection) {
        [connections addObject:previewConnection];
    }
    if (connections.count == 0) {
        return;
    }

    if (@available(iOS 17.0, *)) {
        AVCaptureDeviceRotationCoordinator *coordinator = (AVCaptureDeviceRotationCoordinator *)self.rotationCoordinator;
        if (!coordinator && self.videoInput.device && self.previewLayer) {
            coordinator = [[AVCaptureDeviceRotationCoordinator alloc] initWithDevice:self.videoInput.device
                                                                        previewLayer:self.previewLayer];
            self.rotationCoordinator = coordinator;
        }
        CGFloat angle = coordinator ? coordinator.videoRotationAngleForHorizonLevelPreview : 90.0;
        for (AVCaptureConnection *connection in connections) {
            if ([connection isVideoRotationAngleSupported:angle]) {
                connection.videoRotationAngle = angle;
            }
        }
    } else {
        NSInteger orientation = 1; // AVCaptureVideoOrientationPortrait
        UIInterfaceOrientation interfaceOrientation = UIInterfaceOrientationPortrait;
        UIWindowScene *scene = self.view.window.windowScene;
        if (scene) {
            interfaceOrientation = scene.interfaceOrientation;
        }
        switch (interfaceOrientation) {
            case UIInterfaceOrientationPortraitUpsideDown:
                orientation = 2; // AVCaptureVideoOrientationPortraitUpsideDown
                break;
            case UIInterfaceOrientationLandscapeLeft:
                orientation = 3; // AVCaptureVideoOrientationLandscapeRight
                break;
            case UIInterfaceOrientationLandscapeRight:
                orientation = 4; // AVCaptureVideoOrientationLandscapeLeft
                break;
            case UIInterfaceOrientationPortrait:
            default:
                orientation = 1;
                break;
        }
        for (AVCaptureConnection *connection in connections) {
            NSNumber *supported = [connection valueForKey:@"videoOrientationSupported"];
            if (supported.boolValue) {
                [connection setValue:@(orientation) forKey:@"videoOrientation"];
            }
        }
    }
}

#pragma mark - Message & Toast

/// 展示 showPermissionDeniedMessage 对应的提示或界面内容。
- (void)showPermissionDeniedMessage {
    [self showMessageWithTitle:@"需要相机权限"
                       message:@"请在系统设置中允许访问相机后继续扫描，也可以使用下方相册按钮选择二维码图片。"
            showsSettingsButton:YES];
    [self refreshTorchAvailability];
}

/// 展示 showMessageWithTitle:message:showsSettingsButton: 对应的提示或界面内容。
/// @param title 标题文本。
/// @param message 提示文本。
/// @param showsSettingsButton 布尔开关 showsSettingsButton，控制对应内容是否显示。
- (void)showMessageWithTitle:(NSString *)title
                     message:(NSString *)message
         showsSettingsButton:(BOOL)showsSettingsButton {
    if (!self.isViewLoaded) {
        return;
    }
    self.messageTitleLabel.text = title;
    self.messageLabel.text = message;
    self.settingsButton.hidden = !showsSettingsButton;
    self.messageView.hidden = NO;
    self.scanOverlayView.hidden = YES;
    self.hintLabel.hidden = YES;
    [self.scanOverlayView stopScanLineAnimation];
    [self.view setNeedsLayout];
}

/// 隐藏 hideMessageIfNeeded 对应的界面内容。
- (void)hideMessageIfNeeded {
    if (!self.isViewLoaded || self.messageView.hidden) {
        return;
    }
    self.messageView.hidden = YES;
    self.scanOverlayView.hidden = NO;
    self.hintLabel.hidden = (self.hintLabel.text.length == 0);
    if (self.viewVisible) {
        [self.scanOverlayView startScanLineAnimation];
    }
    [self.view setNeedsLayout];
}

/// 展示 showToast: 对应的提示或界面内容。
/// @param text 输入文本。
- (void)showToast:(NSString *)text {
    if (!self.isViewLoaded) {
        return;
    }
    self.toastLabel.text = text;
    self.toastLabel.hidden = NO;
    _toastToken += 1;
    NSUInteger token = _toastToken;
    [self.view setNeedsLayout];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_toastToken != token) {
            return;
        }
        strongSelf.toastLabel.hidden = YES;
    });
}

/// 处理 handleSettingsButtonTap 对应的交互、通知或业务事件。
- (void)handleSettingsButtonTap {
    NSURL *url = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
    UIApplication *application = [UIApplication sharedApplication];
    if (url && [application canOpenURL:url]) {
        [application openURL:url options:@{} completionHandler:nil];
    }
}

#pragma mark - Event Response

/// 处理 handleCloseButtonTap 对应的交互、通知或业务事件。
- (void)handleCloseButtonTap {
    if (self.backButtonTapHandler) {
        self.backButtonTapHandler(self);
        return;
    }
    [self closeScanner];
}

#pragma mark - Setters

/// 设置 ContinuousScanInterval: 对应的属性值并刷新界面。
/// @param continuousScanInterval 参数 continuousScanInterval，用于控制当前方法的处理逻辑。
- (void)setContinuousScanInterval:(NSTimeInterval)continuousScanInterval {
    _continuousScanInterval = continuousScanInterval;
}

/// 设置 ShowsTorchButton: 对应的属性值并刷新界面。
/// @param showsTorchButton 是否显示手电筒按钮。
- (void)setShowsTorchButton:(BOOL)showsTorchButton {
    _showsTorchButton = showsTorchButton;
    [self refreshTorchAvailability];
}

/// 设置 ShowsAlbumButton: 对应的属性值并刷新界面。
/// @param showsAlbumButton 是否显示相册按钮。
- (void)setShowsAlbumButton:(BOOL)showsAlbumButton {
    _showsAlbumButton = showsAlbumButton;
    [self refreshAlbumAvailability];
}

/// 设置 ShowsBackButton: 对应的属性值并刷新界面。
/// @param showsBackButton 是否显示返回按钮。
- (void)setShowsBackButton:(BOOL)showsBackButton {
    _showsBackButton = showsBackButton;
    if (self.isViewLoaded) {
        [self updateBackButtonAppearance];
    }
}

/// 设置 BackButtonImage: 对应的属性值并刷新界面。
/// @param backButtonImage 返回按钮自定义图片。
- (void)setBackButtonImage:(UIImage *)backButtonImage {
    _backButtonImage = backButtonImage;
    if (self.isViewLoaded) {
        [self updateBackButtonAppearance];
    }
}

/// 设置 BackButtonTitle: 对应的属性值并刷新界面。
/// @param backButtonTitle 返回按钮标题文本。
- (void)setBackButtonTitle:(NSString *)backButtonTitle {
    _backButtonTitle = [backButtonTitle copy];
    if (self.isViewLoaded) {
        [self updateBackButtonAppearance];
    }
}

/// 设置 BackButtonAccessibilityLabel: 对应的属性值并刷新界面。
/// @param backButtonAccessibilityLabel 返回按钮无障碍文案。
- (void)setBackButtonAccessibilityLabel:(NSString *)backButtonAccessibilityLabel {
    _backButtonAccessibilityLabel = [backButtonAccessibilityLabel copy];
    if (self.isViewLoaded) {
        [self updateBackButtonAppearance];
    }
}

/// 设置 BackButtonTapHandler: 对应的属性值并刷新界面。
/// @param backButtonTapHandler 回调参数 backButtonTapHandler。
- (void)setBackButtonTapHandler:(void (^)(QCScannerViewController * _Nonnull))backButtonTapHandler {
    _backButtonTapHandler = [backButtonTapHandler copy];
}

/// 设置 TorchButtonImage: 对应的属性值并刷新界面。
/// @param torchButtonImage 手电筒关闭状态图片。
- (void)setTorchButtonImage:(UIImage *)torchButtonImage {
    _torchButtonImage = torchButtonImage;
    if (self.isViewLoaded) {
        [self updateTorchButtonAppearance];
    }
}

/// 设置 TorchButtonOnImage: 对应的属性值并刷新界面。
/// @param torchButtonOnImage 手电筒开启状态图片。
- (void)setTorchButtonOnImage:(UIImage *)torchButtonOnImage {
    _torchButtonOnImage = torchButtonOnImage;
    if (self.isViewLoaded) {
        [self updateTorchButtonAppearance];
    }
}

/// 设置 TorchButtonTitle: 对应的属性值（仅为兼容旧调用保留，界面不再显示下方标题）。
/// @param torchButtonTitle 手电筒按钮标题。
- (void)setTorchButtonTitle:(NSString *)torchButtonTitle {
    _torchButtonTitle = [torchButtonTitle copy];
}

/// 设置 AlbumButtonImage: 对应的属性值并刷新界面。
/// @param albumButtonImage 相册按钮自定义图片。
- (void)setAlbumButtonImage:(UIImage *)albumButtonImage {
    _albumButtonImage = albumButtonImage;
    if (self.isViewLoaded) {
        [self updateAlbumButtonAppearance];
    }
}

/// 设置 AlbumButtonTitle: 对应的属性值（仅为兼容旧调用保留，界面不再显示下方标题）。
/// @param albumButtonTitle 相册按钮标题。
- (void)setAlbumButtonTitle:(NSString *)albumButtonTitle {
    _albumButtonTitle = [albumButtonTitle copy];
}

/// 设置 ButtonBackgroundColor: 对应的属性值并刷新界面。
/// @param buttonBackgroundColor 圆形按钮背景色。
- (void)setButtonBackgroundColor:(UIColor *)buttonBackgroundColor {
    _buttonBackgroundColor = [buttonBackgroundColor copy] ?: [UIColor colorWithWhite:0.0 alpha:0.45];
    if (self.isViewLoaded) {
        [self applyButtonAppearance];
    }
}

/// 设置 ButtonTintColor: 对应的属性值并刷新界面。
/// @param buttonTintColor 圆形按钮图标与文字颜色。
- (void)setButtonTintColor:(UIColor *)buttonTintColor {
    _buttonTintColor = [buttonTintColor copy] ?: [UIColor whiteColor];
    if (self.isViewLoaded) {
        [self applyButtonAppearance];
    }
}

/// 设置 TitleText: 对应的属性值并刷新界面。
/// @param titleText 顶部标题文案。
- (void)setTitleText:(NSString *)titleText {
    _titleText = [titleText copy];
    if (self.isViewLoaded) {
        self.titleLabel.text = _titleText;
        self.titleLabel.hidden = (_titleText.length == 0);
        [self.view setNeedsLayout];
    }
}

/// 设置 HintText: 对应的属性值并刷新界面。
/// @param hintText 取景框下方提示文案。
- (void)setHintText:(NSString *)hintText {
    _hintText = [hintText copy];
    if (self.isViewLoaded) {
        self.hintLabel.text = _hintText;
        self.hintLabel.hidden = (!self.messageView.hidden) || (_hintText.length == 0);
        [self.view setNeedsLayout];
    }
}

/// 设置 ScanAreaMaxSide: 对应的属性值并刷新界面。
/// @param scanAreaMaxSide 取景框允许的最大边长。
- (void)setScanAreaMaxSide:(CGFloat)scanAreaMaxSide {
    _scanAreaMaxSide = scanAreaMaxSide;
    if (self.isViewLoaded) {
        [self.view setNeedsLayout];
    }
}

/// 设置 ScanAreaHorizontalInset: 对应的属性值并刷新界面。
/// @param scanAreaHorizontalInset 取景框左右最小边距。
- (void)setScanAreaHorizontalInset:(CGFloat)scanAreaHorizontalInset {
    _scanAreaHorizontalInset = scanAreaHorizontalInset;
    if (self.isViewLoaded) {
        [self.view setNeedsLayout];
    }
}

/// 设置 AccentColor: 对应的属性值并刷新界面。
/// @param accentColor 强调色。
- (void)setAccentColor:(UIColor *)accentColor {
    _accentColor = [accentColor copy];
    if (self.isViewLoaded) {
        self.scanOverlayView.accentColor = _accentColor;
        self.settingsButton.backgroundColor = _accentColor;
    }
}

#pragma mark - Lazy Load

/// 执行 previewContainer 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UIView *)previewContainer {
    if (!_previewContainer) {
        _previewContainer = [[UIView alloc] initWithFrame:CGRectZero];
        _previewContainer.backgroundColor = [UIColor blackColor];
        _previewContainer.clipsToBounds = YES;
    }
    return _previewContainer;
}

/// 执行 previewLayer 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (AVCaptureVideoPreviewLayer *)previewLayer {
    if (!_previewLayer) {
        _previewLayer = [AVCaptureVideoPreviewLayer layerWithSession:[[AVCaptureSession alloc] init]];
        _previewLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
    }
    return _previewLayer;
}

/// 执行 scanOverlayView 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (QCScannerOverlayView *)scanOverlayView {
    if (!_scanOverlayView) {
        _scanOverlayView = [[QCScannerOverlayView alloc] initWithFrame:CGRectZero];
        _scanOverlayView.accentColor = self.accentColor;
    }
    return _scanOverlayView;
}

/// 关闭当前扫描页面并执行收尾处理。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UIButton *)closeButton {
    if (!_closeButton) {
        _closeButton = QCScannerMakeCircleButton(@"关闭", 44.0);
        [_closeButton addTarget:self action:@selector(handleCloseButtonTap) forControlEvents:UIControlEventTouchUpInside];
    }
    return _closeButton;
}

/// 执行 titleLabel 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UILabel *)titleLabel {
    if (!_titleLabel) {
        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont boldSystemFontOfSize:17.0];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.6];
        _titleLabel.shadowOffset = CGSizeMake(0.0, 1.0);
        _titleLabel.text = self.titleText;
    }
    return _titleLabel;
}

/// 执行 hintLabel 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UILabel *)hintLabel {
    if (!_hintLabel) {
        _hintLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _hintLabel.font = [UIFont systemFontOfSize:14.0];
        _hintLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.88];
        _hintLabel.textAlignment = NSTextAlignmentCenter;
        _hintLabel.numberOfLines = 0;
        _hintLabel.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.6];
        _hintLabel.shadowOffset = CGSizeMake(0.0, 1.0);
        _hintLabel.text = self.hintText;
    }
    return _hintLabel;
}

/// 手电筒按钮，按需创建；样式与其它扫码页保持一致。
/// @return 手电筒按钮。
- (UIButton *)torchButton {
    if (!_torchButton) {
        _torchButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _torchButton.backgroundColor = self.buttonBackgroundColor;
        _torchButton.tintColor = self.buttonTintColor;
        _torchButton.layer.cornerRadius = 28.0;
        _torchButton.layer.masksToBounds = YES;
        _torchButton.accessibilityLabel = @"手电筒";
        [_torchButton addTarget:self action:@selector(handleTorchButtonTap) forControlEvents:UIControlEventTouchUpInside];
    }
    return _torchButton;
}

/// 相册按钮，按需创建；样式与其它扫码页保持一致。
/// @return 相册按钮。
- (UIButton *)albumButton {
    if (!_albumButton) {
        _albumButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _albumButton.backgroundColor = self.buttonBackgroundColor;
        _albumButton.tintColor = self.buttonTintColor;
        _albumButton.layer.cornerRadius = 28.0;
        _albumButton.layer.masksToBounds = YES;
        _albumButton.accessibilityLabel = @"相册";
        [_albumButton addTarget:self action:@selector(handleAlbumButtonTap) forControlEvents:UIControlEventTouchUpInside];
    }
    return _albumButton;
}

/// 执行 messageView 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UIView *)messageView {
    if (!_messageView) {
        _messageView = [[UIView alloc] initWithFrame:CGRectZero];
        _messageView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.78];
        _messageView.layer.cornerRadius = 16.0;
        _messageView.layer.masksToBounds = YES;
        _messageView.hidden = YES;
        [_messageView addSubview:self.messageTitleLabel];
        [_messageView addSubview:self.messageLabel];
        [_messageView addSubview:self.settingsButton];
    }
    return _messageView;
}

/// 执行 messageTitleLabel 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UILabel *)messageTitleLabel {
    if (!_messageTitleLabel) {
        _messageTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _messageTitleLabel.font = [UIFont boldSystemFontOfSize:18.0];
        _messageTitleLabel.textColor = [UIColor whiteColor];
        _messageTitleLabel.textAlignment = NSTextAlignmentCenter;
        _messageTitleLabel.numberOfLines = 0;
    }
    return _messageTitleLabel;
}

/// 执行 messageLabel 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UILabel *)messageLabel {
    if (!_messageLabel) {
        _messageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _messageLabel.font = [UIFont systemFontOfSize:14.0];
        _messageLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.86];
        _messageLabel.textAlignment = NSTextAlignmentCenter;
        _messageLabel.numberOfLines = 0;
    }
    return _messageLabel;
}

/// 执行 settingsButton 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UIButton *)settingsButton {
    if (!_settingsButton) {
        _settingsButton = [UIButton buttonWithType:UIButtonTypeCustom];
        [_settingsButton setTitle:@"前往设置" forState:UIControlStateNormal];
        [_settingsButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _settingsButton.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
        _settingsButton.backgroundColor = self.accentColor;
        _settingsButton.layer.cornerRadius = 8.0;
        _settingsButton.layer.masksToBounds = YES;
        [_settingsButton addTarget:self action:@selector(handleSettingsButtonTap) forControlEvents:UIControlEventTouchUpInside];
    }
    return _settingsButton;
}

/// 相册识别加载遮罩（覆盖全屏并拦截触摸，避免解码过程中重复操作）。
/// @return 加载遮罩视图。
- (UIView *)loadingView {
    if (!_loadingView) {
        _loadingView = [[UIView alloc] initWithFrame:CGRectZero];
        _loadingView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.32];
        _loadingView.hidden = YES;
        _loadingView.userInteractionEnabled = YES;
        _loadingView.accessibilityLabel = @"正在识别二维码";
        _loadingView.accessibilityViewIsModal = YES;
        [_loadingView addSubview:self.loadingPanel];
        [_loadingPanel addSubview:self.loadingIndicator];
        [_loadingPanel addSubview:self.loadingLabel];
    }
    return _loadingView;
}

/// 加载状态中央卡片，承载指示器与状态文案。
/// @return 加载卡片视图。
- (UIView *)loadingPanel {
    if (!_loadingPanel) {
        _loadingPanel = [[UIView alloc] initWithFrame:CGRectZero];
        _loadingPanel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.86];
        _loadingPanel.layer.cornerRadius = 14.0;
        _loadingPanel.layer.masksToBounds = YES;
        _loadingPanel.userInteractionEnabled = NO;
    }
    return _loadingPanel;
}

/// 加载状态旋转指示器。
/// @return 指示器视图。
- (UIActivityIndicatorView *)loadingIndicator {
    if (!_loadingIndicator) {
        _loadingIndicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
        _loadingIndicator.color = [UIColor whiteColor];
        _loadingIndicator.hidesWhenStopped = YES;
    }
    return _loadingIndicator;
}

/// 加载状态提示文案。
/// @return 状态文本标签。
- (UILabel *)loadingLabel {
    if (!_loadingLabel) {
        _loadingLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _loadingLabel.font = [UIFont systemFontOfSize:13.0];
        _loadingLabel.textColor = [UIColor whiteColor];
        _loadingLabel.textAlignment = NSTextAlignmentCenter;
        _loadingLabel.text = @"正在识别二维码…";
    }
    return _loadingLabel;
}

/// 执行 toastLabel 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UILabel *)toastLabel {
    if (!_toastLabel) {
        _toastLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _toastLabel.font = [UIFont systemFontOfSize:14.0];
        _toastLabel.textColor = [UIColor whiteColor];
        _toastLabel.textAlignment = NSTextAlignmentCenter;
        _toastLabel.numberOfLines = 0;
        _toastLabel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.78];
        _toastLabel.layer.cornerRadius = 10.0;
        _toastLabel.layer.masksToBounds = YES;
        _toastLabel.hidden = YES;
    }
    return _toastLabel;
}

@end
