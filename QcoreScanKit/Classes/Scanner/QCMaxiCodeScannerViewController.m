//
//  QCMaxiCodeScannerViewController.m
//  QcoreScanKit
//
//  独立 MaxiCode 相机扫描页实现：AVCapture Y 平面采样 → QCMaxiCodeDecodeGray → 结果回调。
//

#import "QCMaxiCodeScannerViewController.h"
#import <AVFoundation/AVFoundation.h>
#import <PhotosUI/PhotosUI.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import "QCScannerOverlayView.h"
#import "QCScannerResource.h"

/// MaxiCode 独立相机扫描页；连续扫描结果暂停期间忽略相机帧。
@interface QCMaxiCodeScannerViewController () <AVCaptureVideoDataOutputSampleBufferDelegate,
                                         PHPickerViewControllerDelegate>

@property (nonatomic, strong) AVCaptureSession *captureSession;
@property (nonatomic, strong) AVCaptureVideoPreviewLayer *previewLayer;
@property (nonatomic, strong) AVCaptureDevice *videoDevice;
@property (nonatomic, strong) AVCaptureVideoDataOutput *videoOutput;
@property (nonatomic, strong) dispatch_queue_t sessionQueue;
@property (nonatomic, strong) dispatch_queue_t videoQueue;
@property (nonatomic, assign) BOOL configured;
@property (atomic, assign) BOOL scanning;
@property (atomic, assign) BOOL processingFrame;
@property (atomic, assign) BOOL finishing;
@property (atomic, assign) BOOL torchOn;
@property (atomic, assign) BOOL pausedForContinuous;
@property (nonatomic, assign) BOOL permissionAlertShown;
@property (nonatomic, nullable, copy) dispatch_block_t resumeTask;
@property (nonatomic, strong) UIView *previewContainer;
@property (nonatomic, strong) QCScannerOverlayView *overlayView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UIButton *torchButton;
@property (nonatomic, strong) UIButton *albumButton;
@property (atomic, assign, readwrite) CFTimeInterval lastFrameProcessingDuration;
/// iOS 17+ 设备旋转协调器，用于同步预览与视频数据帧方向。
@property (nonatomic, strong, nullable) id rotationCoordinator;
/// 预览容器尺寸与扫描框（主线程布局时写入，视频帧线程只读，用于映射 Y 平面 ROI）。
@property (atomic, assign) CGSize previewContainerSize;
@property (atomic, assign) CGRect previewScanRect;
/// 复用 ROI 裁剪缓冲区，避免每帧重复分配。
@property (nonatomic, strong, nullable) NSMutableData *roiBufferData;
/// 多帧缓存：保存清晰度最高的一帧 Y 平面，连续失败后重试。
@property (nonatomic, strong, nullable) NSMutableData *bestFrameData;
@property (nonatomic, assign) int bestFrameWidth;
@property (nonatomic, assign) int bestFrameHeight;
@property (nonatomic, assign) double bestFrameSharpness;
/// 连续未识别帧数，用于触发最佳帧重试、变焦与弱提示。
@property (nonatomic, assign) NSUInteger consecutiveMissFrames;
@property (atomic, assign) BOOL zoomRetryApplied;
@property (nonatomic, assign) BOOL weakHintShown;
@property (nonatomic, assign) BOOL blurHintShown;
/// 识别成功触觉反馈。
@property (nonatomic, strong) UIImpactFeedbackGenerator *feedbackGenerator;

/// 按 UIImage 当前方向生成可用于解码的 CGImage；调用方负责 CGImageRelease。
- (CGImageRef)qc_createCGImageWithOrientation:(UIImage *)image CF_RETURNS_RETAINED;

- (void)qc_notifyResults:(nullable NSArray<QCMaxiCodeResult *> *)results source:(QCScanResultSource)source event:(QCScanCallbackEvent)event;
- (void)qc_deliverAlbumResults:(NSArray<QCMaxiCodeResult *> *)results;

@end

@implementation QCMaxiCodeScannerViewController

#pragma mark - Life Cycle

/// 初始化二维码扫描页面默认配置。
/// @param nibNameOrNil nib 名称。
/// @param nibBundleOrNil bundle。
/// @return 返回初始化后的实例。
- (instancetype)initWithNibName:(NSString *)nibNameOrNil bundle:(NSBundle *)nibBundleOrNil {
    self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil];
    if (self) {
        [self qc_commonInit];
    }
    return self;
}

/// 通过 NSCoder 解码初始化页面。
/// @param coder coder。
/// @return 返回初始化后的实例。
- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) {
        [self qc_commonInit];
    }
    return self;
}

/// 初始化页面默认配置与队列。
- (void)qc_commonInit {
    _continuousScan = NO;
    _continuousScanInterval = 1.5;
        _showsTorchButton = YES;
    _showsAlbumButton = YES;
    _showsBackButton = YES;
    _titleText = @"扫描 MaxiCode";
    _hintText = @"将 MaxiCode 完整放入框内，支持 0° / 180° 自动识别";
    _buttonBackgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
    _buttonTintColor = [UIColor whiteColor];
    _scanAreaMaxSide = 300.0;
    _scanAreaHorizontalInset = 24.0;
    _scanAreaHeight = 240.0;
    _accentColor = [UIColor colorWithRed:0.20 green:0.78 blue:0.55 alpha:1.0];
    _captureSessionPreset = AVCaptureSessionPreset1280x720;
    _preferredFramesPerSecond = 30;
    _sessionQueue = dispatch_queue_create("com.qcore.maxicode.scanner.session", DISPATCH_QUEUE_SERIAL);
    _videoQueue = dispatch_queue_create("com.qcore.maxicode.scanner.video", DISPATCH_QUEUE_SERIAL);
    _captureSession = [[AVCaptureSession alloc] init];
    _bestFrameSharpness = -1.0;
    _feedbackGenerator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
}

/// 页面加载完成后搭建相机预览、遮罩与操作按钮。
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];
    self.view.clipsToBounds = YES;

    [self.view addSubview:self.previewContainer];
    [self.previewContainer.layer addSublayer:self.previewLayer];
    [self.view addSubview:self.overlayView];
    [self.view addSubview:self.titleLabel];
    [self.view addSubview:self.hintLabel];
    [self.view addSubview:self.backButton];
    [self.view addSubview:self.torchButton];
    [self updateTorchButtonIcon];
    [self.view addSubview:self.albumButton];
}

/// 页面即将显示时自动开始扫描。
/// @param animated 是否动画。
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self startScanning];
}

/// 页面显示完成后再次同步视频帧方向，避免连接在会话配置前已创建导致方向未更新。
/// @param animated 是否动画。
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self updateVideoOrientation];
}

/// 页面即将消失时停止相机与扫描动画。
/// @param animated 是否动画。
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopScanning];
}

/// 更新预览层、遮罩与控件布局。
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGFloat width = CGRectGetWidth(self.view.bounds);
    CGFloat height = CGRectGetHeight(self.view.bounds);
    self.previewContainer.frame = self.view.bounds;
    self.previewLayer.frame = self.previewContainer.bounds;
    self.overlayView.frame = self.view.bounds;

    CGFloat horizontalInset = self.scanAreaHorizontalInset + MAX(insets.left, insets.right);
    CGFloat scanWidth = MIN(self.scanAreaMaxSide, MAX(160.0, width - horizontalInset * 2.0));
    CGFloat scanHeight = MIN(self.scanAreaHeight, MAX(80.0, height * 0.28));
    CGFloat scanCenterY = height * 0.42;
    CGRect scanRect = CGRectMake((width - scanWidth) * 0.5,
                                 scanCenterY - scanHeight * 0.5,
                                 scanWidth,
                                 scanHeight);
    self.overlayView.scanRect = scanRect;
    [self.overlayView setNeedsLayout];
    self.previewContainerSize = self.previewContainer.bounds.size;
    self.previewScanRect = scanRect;

    self.titleLabel.frame = CGRectMake(72.0 + insets.left,
                                       insets.top + 10.0,
                                       MAX(0.0, width - 144.0 - insets.left - insets.right),
                                       40.0);
    self.backButton.frame = CGRectMake(16.0 + insets.left, insets.top + 10.0, 40.0, 40.0);
    self.hintLabel.frame = CGRectMake(24.0 + insets.left,
                                      CGRectGetMaxY(scanRect) + 18.0,
                                      MAX(0.0, width - 48.0 - insets.left - insets.right),
                                      48.0);
    CGFloat buttonY = height - insets.bottom - 24.0 - 56.0;
    self.albumButton.frame = CGRectMake(24.0 + insets.left, buttonY, 56.0, 56.0);
    self.torchButton.frame = CGRectMake(width - 24.0 - insets.right - 56.0, buttonY, 56.0, 56.0);
    [self updateVideoOrientation];
}

#pragma mark - Public

/// 开始相机权限检查并启动扫描。
- (void)startScanning {
    if (self.scanning || self.finishing) {
        return;
    }
    self.consecutiveMissFrames = 0;
    self.bestFrameSharpness = -1.0;
    self.bestFrameWidth = 0;
    self.bestFrameHeight = 0;
    self.weakHintShown = NO;
    self.blurHintShown = NO;
    [self.feedbackGenerator prepare];
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status == AVAuthorizationStatusAuthorized) {
        [self qc_beginSession];
        return;
    }
    if (status == AVAuthorizationStatusNotDetermined) {
        __weak typeof(self) weakSelf = self;
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo
                                 completionHandler:^(BOOL granted) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                if (granted) {
                    [strongSelf qc_beginSession];
                } else {
                    [strongSelf qc_showPermissionDenied];
                }
            });
        }];
        return;
    }
    [self qc_showPermissionDenied];
}

/// 停止扫描并停止相机会话。
- (void)stopScanning {
    self.scanning = NO;
    self.pausedForContinuous = NO;
    if (self.resumeTask) {
        dispatch_block_cancel(self.resumeTask);
        self.resumeTask = nil;
    }
    [self.overlayView stopScanLineAnimation];
    [self qc_resetZoomIfNeeded];
    self.consecutiveMissFrames = 0;
    self.bestFrameSharpness = -1.0;
    self.bestFrameWidth = 0;
    self.bestFrameHeight = 0;
    self.blurHintShown = NO;
    dispatch_async(self.sessionQueue, ^{
        if (self.captureSession.isRunning) {
            [self.captureSession stopRunning];
        }
    });
}

/// 关闭扫描页：取消回调并关闭页面。
- (void)closeScanner {
    if (self.finishing) {
        return;
    }
    self.finishing = YES;
    [self stopScanning];
    [self qc_notifyResults:nil source:QCScanResultSourceCamera event:QCScanCallbackEventCancelled];
    [self qc_dismissOrPop];
}

#pragma mark - Session

/// 在会话队列配置相机输入、视频输出与帧率，并开始运行。
- (void)qc_beginSession {
    if (self.scanning || self.finishing) {
        return;
    }
    self.scanning = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.sessionQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (!strongSelf.configured) {
            [strongSelf qc_configureSessionLocked];
        }
        if (strongSelf.scanning && !strongSelf.captureSession.isRunning) {
            [strongSelf.captureSession startRunning];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) mainSelf = weakSelf;
            if (!mainSelf || !mainSelf.scanning) {
                return;
            }
            [mainSelf updateTorchButtonIcon];
            mainSelf.torchButton.hidden = !(mainSelf.showsTorchButton &&
                                            mainSelf.videoDevice.hasTorch &&
                                            mainSelf.videoDevice.isTorchAvailable);
            [mainSelf updateVideoOrientation];
            [mainSelf.overlayView startScanLineAnimation];
        });
    });
}

/// 配置相机会话（必须在 sessionQueue 上调用）。
- (void)qc_configureSessionLocked {
    if (self.configured) {
        return;
    }
    AVCaptureDevice *device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
    if (!device) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self.hintLabel.text = @"当前设备没有可用相机。";
        });
        return;
    }
    NSError *error = nil;
    AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&error];
    if (!input) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self.hintLabel.text = [NSString stringWithFormat:@"相机初始化失败：%@",
                                   error.localizedDescription ?: @"未知错误"];
        });
        return;
    }
    [self.captureSession beginConfiguration];
    if ([self.captureSession canSetSessionPreset:self.captureSessionPreset]) {
        self.captureSession.sessionPreset = self.captureSessionPreset;
    } else if ([self.captureSession canSetSessionPreset:AVCaptureSessionPresetHigh]) {
        self.captureSession.sessionPreset = AVCaptureSessionPresetHigh;
    }
    if ([self.captureSession canAddInput:input]) {
        [self.captureSession addInput:input];
        self.videoDevice = device;
        [self qc_configureCameraFocusLocked:device];
    }
    AVCaptureVideoDataOutput *output = [[AVCaptureVideoDataOutput alloc] init];
    output.alwaysDiscardsLateVideoFrames = YES;
    output.videoSettings = @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
    };
    [output setSampleBufferDelegate:self queue:self.videoQueue];
    if ([self.captureSession canAddOutput:output]) {
        [self.captureSession addOutput:output];
        self.videoOutput = output;
    }
    [self.captureSession commitConfiguration];

    if (self.preferredFramesPerSecond > 0) {
        [self qc_applyFrameRateLocked:device];
    }
    self.configured = YES;
}

/// 设置相机帧率上限（必须在持有 device 配置锁时调用）。
/// @param device 视频设备。
- (void)qc_applyFrameRateLocked:(AVCaptureDevice *)device {
    if (!device || self.preferredFramesPerSecond <= 0) {
        return;
    }
    NSError *lockError = nil;
    if ([device lockForConfiguration:&lockError]) {
        NSInteger target = self.preferredFramesPerSecond;
        CMTime duration = CMTimeMake(1, (int32_t)MAX(1, target));
        device.activeVideoMinFrameDuration = duration;
        device.activeVideoMaxFrameDuration = duration;
        [device unlockForConfiguration];
    }
}

/// 配置中心对焦与连续曝光，提升近距离屏幕与弱光环境的识别稳定性。
/// @param device 视频设备。
- (void)qc_configureCameraFocusLocked:(AVCaptureDevice *)device {
    if (!device) {
        return;
    }
    NSError *lockError = nil;
    if (![device lockForConfiguration:&lockError]) {
        return;
    }
    CGPoint center = CGPointMake(0.5, 0.5);
    if (device.isFocusPointOfInterestSupported && [device isFocusModeSupported:AVCaptureFocusModeContinuousAutoFocus]) {
        device.focusPointOfInterest = center;
        device.focusMode = AVCaptureFocusModeContinuousAutoFocus;
    }
    if (device.isExposurePointOfInterestSupported && [device isExposureModeSupported:AVCaptureExposureModeContinuousAutoExposure]) {
        device.exposurePointOfInterest = center;
        device.exposureMode = AVCaptureExposureModeContinuousAutoExposure;
    }
    [device unlockForConfiguration];
}

/// 同步预览连接与视频数据连接的旋转方向，确保 Y 平面方向与预览画面一致。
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
        if (!coordinator && self.videoDevice && self.previewLayer) {
            coordinator = [[AVCaptureDeviceRotationCoordinator alloc] initWithDevice:self.videoDevice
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
                orientation = 2;
                break;
            case UIInterfaceOrientationLandscapeLeft:
                orientation = 3;
                break;
            case UIInterfaceOrientationLandscapeRight:
                orientation = 4;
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

/// 显示相机权限被拒绝提示。
- (void)qc_showPermissionDenied {
    self.hintLabel.text = @"未获得相机权限，请在系统设置中允许访问相机。";
    if (self.permissionAlertShown || self.view.window == nil) {
        return;
    }
    self.permissionAlertShown = YES;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"需要相机权限"
                                                                   message:@"请在系统设置中允许 QcoreScanKit 访问相机后重试。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"去设置" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        NSURL *url = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
        if (url && [[UIApplication sharedApplication] canOpenURL:url]) {
            [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Frame Helpers

/// 计算 Y 平面清晰度评分：抽样计算水平与垂直梯度绝对值和，用于挑选最佳帧。
/// @param base Y 平面首地址。
/// @param width 宽度。
/// @param height 高度。
/// @param bytesPerRow 行跨度。
/// @return 平均梯度强度，越大越清晰。
static double QCMaxiFrameSharpness(const uint8_t *base, int width, int height, int bytesPerRow) {
    if (!base || width < 5 || height < 5 || bytesPerRow < width) {
        return 0.0;
    }
    int step = MAX(2, MIN(8, MIN(width, height) / 120));
    double sum = 0.0;
    int count = 0;
    for (int y = 1; y < height - 1; y += step) {
        const uint8_t *row = base + (size_t)y * (size_t)bytesPerRow;
        const uint8_t *prev = row - bytesPerRow;
        const uint8_t *next = row + bytesPerRow;
        for (int x = 1; x < width - 1; x += step) {
            int gx = abs((int)row[x + 1] - (int)row[x - 1]);
            int gy = abs((int)next[x] - (int)prev[x]);
            sum += (double)(gx + gy);
            count++;
        }
    }
    return count > 0 ? sum / (double)count : 0.0;
}

/// 将扫描框映射到 Y 平面并裁剪 ROI（带 15% 外扩），方向不一致时返回 NO。
/// @param base Y 平面首地址。
/// @param width 帧宽度。
/// @param height 帧高度。
/// @param bytesPerRow 行跨度。
/// @param outBuffer 输出 ROI 首地址。
/// @param outWidth 输出 ROI 宽度。
/// @param outHeight 输出 ROI 高度。
/// @return 成功返回 YES，失败返回 NO（调用方回退整帧解码）。
- (BOOL)qc_extractScanROIFromBase:(const uint8_t *)base
                            width:(int)width
                           height:(int)height
                     bytesPerRow:(int)bytesPerRow
                        outBuffer:(const uint8_t **)outBuffer
                         outWidth:(int *)outWidth
                        outHeight:(int *)outHeight {
    CGSize previewSize = self.previewContainerSize;
    CGRect scanRect = self.previewScanRect;
    if (!base || width <= 0 || height <= 0 || previewSize.width <= 0.0 || previewSize.height <= 0.0 ||
        CGRectIsEmpty(scanRect)) {
        return NO;
    }
    // 竖屏/横屏方向不一致时说明视频方向尚未同步，放弃 ROI 以免裁剪错位。
    if ((width > height) != (previewSize.width > previewSize.height)) {
        return NO;
    }
    CGFloat videoWidth = (CGFloat)width;
    CGFloat videoHeight = (CGFloat)height;
    CGFloat scale = MAX(previewSize.width / videoWidth, previewSize.height / videoHeight);
    CGFloat scaledWidth = videoWidth * scale;
    CGFloat scaledHeight = videoHeight * scale;
    CGFloat originX = (previewSize.width - scaledWidth) * 0.5;
    CGFloat originY = (previewSize.height - scaledHeight) * 0.5;
    CGRect expanded = CGRectInset(scanRect,
                                  -CGRectGetWidth(scanRect) * 0.15,
                                  -CGRectGetHeight(scanRect) * 0.15);
    CGFloat minX = (CGRectGetMinX(expanded) - originX) / scale;
    CGFloat minY = (CGRectGetMinY(expanded) - originY) / scale;
    CGFloat maxX = (CGRectGetMaxX(expanded) - originX) / scale;
    CGFloat maxY = (CGRectGetMaxY(expanded) - originY) / scale;
    int x0 = MAX(0, MIN(width - 1, (int)floor(minX)));
    int y0 = MAX(0, MIN(height - 1, (int)floor(minY)));
    int x1 = MAX(x0, MIN(width - 1, (int)ceil(maxX)));
    int y1 = MAX(y0, MIN(height - 1, (int)ceil(maxY)));
    int cropWidth = x1 - x0 + 1;
    int cropHeight = y1 - y0 + 1;
    if (cropWidth < 32 || cropHeight < 32 || cropWidth > width || cropHeight > height) {
        return NO;
    }
    size_t needed = (size_t)cropWidth * (size_t)cropHeight;
    if (!self.roiBufferData || self.roiBufferData.length < needed) {
        self.roiBufferData = [NSMutableData dataWithLength:needed];
    }
    uint8_t *dst = (uint8_t *)self.roiBufferData.mutableBytes;
    for (int y = 0; y < cropHeight; y++) {
        const uint8_t *srcRow = base + (size_t)(y0 + y) * (size_t)bytesPerRow + (size_t)x0;
        memcpy(dst + (size_t)y * (size_t)cropWidth, srcRow, (size_t)cropWidth);
    }
    *outBuffer = dst;
    *outWidth = cropWidth;
    *outHeight = cropHeight;
    return YES;
}

/// 按清晰度保留当前最佳帧，供连续失败后重试。
/// @param base Y 平面首地址。
/// @param width 宽度。
/// @param height 高度。
/// @param bytesPerRow 行跨度。
- (void)qc_storeBestFrameFromBase:(const uint8_t *)base
                            width:(int)width
                           height:(int)height
                     bytesPerRow:(int)bytesPerRow {
    double score = QCMaxiFrameSharpness(base, width, height, bytesPerRow);
    if (score <= self.bestFrameSharpness) {
        return;
    }
    size_t needed = (size_t)width * (size_t)height;
    if (!self.bestFrameData || self.bestFrameData.length < needed) {
        self.bestFrameData = [NSMutableData dataWithLength:needed];
    }
    uint8_t *dst = (uint8_t *)self.bestFrameData.mutableBytes;
    for (int y = 0; y < height; y++) {
        memcpy(dst + (size_t)y * (size_t)width,
               base + (size_t)y * (size_t)bytesPerRow,
               (size_t)width);
    }
    self.bestFrameWidth = width;
    self.bestFrameHeight = height;
    self.bestFrameSharpness = score;
}

/// 连续失败后自动变焦重试（最高 2x，仅在支持变焦的设备上生效）。
- (void)qc_applyZoomRetry {
    if (self.zoomRetryApplied) {
        return;
    }
    AVCaptureDevice *device = self.videoDevice;
    if (!device) {
        return;
    }
    self.zoomRetryApplied = YES;
    dispatch_async(self.sessionQueue, ^{
        NSError *lockError = nil;
        if (![device lockForConfiguration:&lockError]) {
            return;
        }
        CGFloat maxZoom = device.activeFormat.videoMaxZoomFactor;
        CGFloat target = MIN(2.0, maxZoom);
        if (target > 1.2) {
            device.videoZoomFactor = target;
        }
        [device unlockForConfiguration];
    });
}

/// 恢复默认 1x 变焦，避免离开扫描页后影响其他相机页面。
- (void)qc_resetZoomIfNeeded {
    if (!self.zoomRetryApplied) {
        return;
    }
    self.zoomRetryApplied = NO;
    AVCaptureDevice *device = self.videoDevice;
    if (!device) {
        return;
    }
    dispatch_async(self.sessionQueue, ^{
        NSError *lockError = nil;
        if (![device lockForConfiguration:&lockError]) {
            return;
        }
        if (device.videoZoomFactor != 1.0) {
            device.videoZoomFactor = 1.0;
        }
        [device unlockForConfiguration];
    });
}

#pragma mark - Video Frames

/// 相机输出帧回调：优先解码扫描框 ROI，失败后整帧解码并缓存最佳帧，连续失败触发变焦与提示。
/// @param output 视频输出。
/// @param sampleBuffer 帧样本缓冲。
/// @param connection 连接。
- (void)captureOutput:(AVCaptureOutput *)output
didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
       fromConnection:(AVCaptureConnection *)connection {
    if (!self.scanning || self.finishing || self.pausedForContinuous || self.processingFrame) {
        return;
    }
    CVPixelBufferRef pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (!pixelBuffer || CVPixelBufferGetPlaneCount(pixelBuffer) < 1) {
        return;
    }
    self.processingFrame = YES;
    CFTimeInterval begin = CFAbsoluteTimeGetCurrent();
    CVPixelBufferLockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
    uint8_t *baseAddress = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0);
    size_t width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0);
    size_t height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0);
    size_t bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0);
    QCMaxiCodeResult *decodedResult = nil;
    if (baseAddress && width > 0 && height > 0 && width <= (size_t)INT_MAX && height <= (size_t)INT_MAX) {
        const uint8_t *roiBuffer = NULL;
        int roiWidth = 0;
        int roiHeight = 0;
        if ([self qc_extractScanROIFromBase:baseAddress
                                      width:(int)width
                                     height:(int)height
                               bytesPerRow:(int)bytesPerRow
                                  outBuffer:&roiBuffer
                                   outWidth:&roiWidth
                                  outHeight:&roiHeight]) {
            decodedResult = QCMaxiCodeDecodeGray(roiBuffer, roiWidth, roiHeight, roiWidth, NULL);
        }
        if (!decodedResult) {
            decodedResult = QCMaxiCodeDecodeGray(baseAddress,
                                                 (int)width,
                                                 (int)height,
                                                 (int)bytesPerRow,
                                                 NULL);
        }
        if (!decodedResult) {
            self.consecutiveMissFrames += 1;
            [self qc_storeBestFrameFromBase:baseAddress
                                      width:(int)width
                                     height:(int)height
                               bytesPerRow:(int)bytesPerRow];
            if (self.consecutiveMissFrames >= 8 && (self.consecutiveMissFrames % 8) == 0 &&
                self.bestFrameData && self.bestFrameWidth > 0 && self.bestFrameHeight > 0) {
                const uint8_t *bestBytes = (const uint8_t *)self.bestFrameData.bytes;
                decodedResult = QCMaxiCodeDecodeGray(bestBytes,
                                                     self.bestFrameWidth,
                                                     self.bestFrameHeight,
                                                     self.bestFrameWidth,
                                                     NULL);
                if (!decodedResult) {
                    // 当前最佳帧尝试失败后释放缓存，后续帧继续刷新更高清晰度候选。
                    self.bestFrameSharpness = -1.0;
                    self.bestFrameWidth = 0;
                    self.bestFrameHeight = 0;
                }
            }
            if (!decodedResult && self.consecutiveMissFrames == 12) {
                [self qc_applyZoomRetry];
            }
            if (!decodedResult && self.consecutiveMissFrames == 18 && !self.blurHintShown &&
                self.bestFrameSharpness >= 0.0 && self.bestFrameSharpness < 10.0) {
                self.blurHintShown = YES;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self.scanning && !self.pausedForContinuous) {
                        self.hintLabel.text = @"画面较模糊，请保持稳定并等待相机对焦";
                    }
                });
            }
            if (!decodedResult && self.consecutiveMissFrames == 30 && !self.weakHintShown) {
                self.weakHintShown = YES;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self.scanning && !self.pausedForContinuous) {
                        self.hintLabel.text = @"未识别到 MaxiCode，请靠近、保持平稳或开启手电筒";
                    }
                });
            }
        }
        if (decodedResult) {
            self.consecutiveMissFrames = 0;
            self.bestFrameSharpness = -1.0;
            self.bestFrameWidth = 0;
            self.bestFrameHeight = 0;
        }
    }
    CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
    self.lastFrameProcessingDuration = CFAbsoluteTimeGetCurrent() - begin;
    self.processingFrame = NO;

    if (decodedResult) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self qc_handleRecognizedResult:decodedResult];
        });
    }
}

/// 处理识别结果：非连续扫描回调后关闭；连续扫描暂停并按间隔恢复。
/// @param result 识别结果。
- (void)qc_handleRecognizedResult:(QCMaxiCodeResult *)result {
    if (self.finishing || !result) {
        return;
    }
    self.weakHintShown = NO;
    self.blurHintShown = NO;
    [self.feedbackGenerator impactOccurred];
    [self.feedbackGenerator prepare];
    [self qc_notifyResults:@[result] source:QCScanResultSourceCamera event:QCScanCallbackEventResults];
    if (!self.continuousScan) {
        self.finishing = YES;
        [self stopScanning];
        [self qc_dismissOrPop];
        return;
    }
    self.pausedForContinuous = YES;
    [self.overlayView stopScanLineAnimation];
    self.hintLabel.text = [NSString stringWithFormat:@"已识别 MaxiCode %@，继续扫描...",
                           result.text ?: @""];
    NSTimeInterval interval = self.continuousScanInterval > 0.0 ? self.continuousScanInterval : 1.5;
    if (self.resumeTask) {
        dispatch_block_cancel(self.resumeTask);
    }
    __weak typeof(self) weakSelf = self;
    dispatch_block_t task = dispatch_block_create(DISPATCH_BLOCK_INHERIT_QOS_CLASS, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        strongSelf.resumeTask = nil;
        if (strongSelf.finishing || !strongSelf.scanning) {
            return;
        }
        strongSelf.pausedForContinuous = NO;
        strongSelf.hintLabel.text = strongSelf.hintText;
        [strongSelf.overlayView startScanLineAnimation];
    });
    self.resumeTask = task;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(interval * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), task);
}

/// 通过统一回调投递识别结果或取消事件。
/// @param results 本次结果数组。
/// @param source 结果来源。
- (void)qc_notifyResults:(NSArray<QCMaxiCodeResult *> * _Nullable)results source:(QCScanResultSource)source event:(QCScanCallbackEvent)event {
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
    SEL selector = @selector(maxiCodeScannerViewController:didReceiveResults:source:event:);
    if ([self.delegate respondsToSelector:selector]) {
        [self.delegate maxiCodeScannerViewController:self didReceiveResults:results source:source event:event];
    }
}

/// 模态进入时 dismiss，导航栈进入时 pop。
- (void)qc_dismissOrPop {
    UIViewController *presenting = self.presentingViewController;
    if (presenting) {
        [presenting dismissViewControllerAnimated:YES completion:nil];
        return;
    }
    if (self.navigationController && self.navigationController.viewControllers.count > 1) {
        [self.navigationController popViewControllerAnimated:YES];
    }
}

#pragma mark - Torch

/// 切换手电筒开关。
- (void)toggleTorch {
    AVCaptureDevice *device = self.videoDevice;
    if (!device || !device.hasTorch || !device.isTorchAvailable) {
        return;
    }
    BOOL newState = !self.torchOn;
    self.torchOn = newState;
    [self updateTorchButtonIcon];
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.sessionQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        NSError *error = nil;
        if ([device lockForConfiguration:&error]) {
            if ([device isTorchModeSupported:newState ? AVCaptureTorchModeOn : AVCaptureTorchModeOff]) {
                device.torchMode = newState ? AVCaptureTorchModeOn : AVCaptureTorchModeOff;
            }
            [device unlockForConfiguration];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [strongSelf updateTorchButtonIcon];
        });
    });
}

/// 刷新手电筒按钮图标。
- (void)updateTorchButtonIcon {
    NSString *symbolName = self.torchOn ? @"flashlight.on.fill" : @"flashlight.off.fill";
    UIImage *image = [UIImage qc_scannerSymbolNamed:symbolName pointSize:22.0];
    if (!image) {
        image = [UIImage qc_scannerSymbolNamed:@"bolt.fill" pointSize:22.0];
    }
    [self.torchButton setImage:image forState:UIControlStateNormal];
}

#pragma mark - Album

/// 过滤无效结果并包装为数组，保持与其他扫码页一致的多结果回调接口。
/// @param result 原始 MaxiCode 结果，可为 nil。
/// @return 有效结果数组。
- (NSArray<QCMaxiCodeResult *> *)qc_validAlbumResults:(nullable QCMaxiCodeResult *)result {
    if (!result || !result.decoded || result.text.length == 0) {
        return @[];
    }
    return @[result];
}

/// 投递相册多码识别结果到统一回调。
/// @param results 全部有效结果。
- (void)qc_deliverAlbumResults:(NSArray<QCMaxiCodeResult *> *)results {
    if (results.count == 0) {
        return;
    }
    [self qc_notifyResults:results source:QCScanResultSourceAlbum event:QCScanCallbackEventResults];
    if (!self.continuousScan) {
        self.finishing = YES;
        [self stopScanning];
        [self qc_dismissOrPop];
    }
}

/// 打开相册选择器进行静态图 MaxiCode 识别。
- (void)openAlbumPicker {
    if (self.overlayView.loadingVisible) {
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

/// 相册选图完成回调。
/// @param picker 选择器。
/// @param results 选中结果。
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    if (results.count == 0) {
        [self startScanning];
        return;
    }
    PHPickerResult *result = results.firstObject;
    if (![result.itemProvider canLoadObjectOfClass:[UIImage class]]) {
        self.hintLabel.text = @"所选文件不是可用图片。";
        [self startScanning];
        return;
    }
    [self.overlayView showLoadingWithMessage:@"正在识别图片中的MaxiCode…"];
    __weak typeof(self) weakSelf = self;
    [result.itemProvider loadObjectOfClass:[UIImage class]
                         completionHandler:^(__kindof id<NSItemProviderReading> _Nullable object,
                                             NSError * _Nullable error) {
        UIImage *image = [object isKindOfClass:[UIImage class]] ? (UIImage *)object : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (!image) {
                [strongSelf.overlayView hideLoading];
                strongSelf.hintLabel.text = [NSString stringWithFormat:@"读取图片失败：%@",
                                             error.localizedDescription ?: @"未知错误"];
                [strongSelf startScanning];
                return;
            }
            CGImageRef cgImage = [strongSelf qc_createCGImageWithOrientation:image];
            if (!cgImage) {
                [strongSelf.overlayView hideLoading];
                strongSelf.hintLabel.text = @"无法解析所选图片。";
                [strongSelf startScanning];
                return;
            }
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *decodeError = nil;
                QCMaxiCodeResult *rawResult = QCMaxiCodeDecode(cgImage, &decodeError);
                NSArray<QCMaxiCodeResult *> *decodedResults = [strongSelf qc_validAlbumResults:rawResult];
                CGImageRelease(cgImage);
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) finalSelf = weakSelf;
                    if (!finalSelf) {
                        return;
                    }
                    [finalSelf.overlayView hideLoading];
                    if (decodedResults.count > 0) {
                        if (finalSelf.continuousScan) {
                            [finalSelf startScanning];
                        }
                        [finalSelf qc_deliverAlbumResults:decodedResults];
                    } else {
                        finalSelf.hintLabel.text = [NSString stringWithFormat:@"未识别到 MaxiCode：%@",
                                                    decodeError.localizedDescription ?: @"未知原因"];
                        [finalSelf startScanning];
                    }
                });
            });
        });
    }];
}

/// 按 UIImage 当前方向生成可用于解码的 CGImage。
/// @param image 输入图片。
/// @return 返回 CGImageRef，调用方释放；失败返回 NULL。
- (CGImageRef)qc_createCGImageWithOrientation:(UIImage *)image {
    if (!image) {
        return NULL;
    }
    if (image.imageOrientation == UIImageOrientationUp && image.CGImage != NULL) {
        return CGImageRetain(image.CGImage);
    }
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = image.scale;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:image.size
                                                                              format:format];
    UIImage *normalized = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
        (void)context;
        [image drawInRect:CGRectMake(0.0, 0.0, image.size.width, image.size.height)];
    }];
    return normalized.CGImage != NULL ? CGImageRetain(normalized.CGImage) : NULL;
}

#pragma mark - Lazy Load

/// 相机预览容器，按需创建，布局阶段同步为页面边界。
/// @return 预览容器视图。
- (UIView *)previewContainer {
    if (!_previewContainer) {
        _previewContainer = [[UIView alloc] initWithFrame:CGRectZero];
        _previewContainer.backgroundColor = [UIColor blackColor];
        _previewContainer.userInteractionEnabled = NO;
    }
    return _previewContainer;
}

/// 相机预览图层，按需绑定当前采集会话。
/// @return 视频预览图层。
- (AVCaptureVideoPreviewLayer *)previewLayer {
    if (!_previewLayer) {
        _previewLayer = [AVCaptureVideoPreviewLayer layerWithSession:self.captureSession];
        _previewLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
    }
    return _previewLayer;
}

/// 扫描遮罩与取景框视图，按需创建并应用主题色。
/// @return 扫描遮罩视图。
- (QCScannerOverlayView *)overlayView {
    if (!_overlayView) {
        _overlayView = [[QCScannerOverlayView alloc] initWithFrame:CGRectZero];
        _overlayView.maskColor = [[UIColor blackColor] colorWithAlphaComponent:0.55];
        _overlayView.accentColor = self.accentColor;
    }
    return _overlayView;
}

/// 页面标题标签，按需创建并应用标题文案。
/// @return 标题标签。
- (UILabel *)titleLabel {
    if (!_titleLabel) {
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
        _titleLabel.textColor = self.buttonTintColor;
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.text = self.titleText;
        _titleLabel.hidden = (self.titleText.length == 0);
    }
    return _titleLabel;
}

/// 页面提示标签，按需创建并应用提示文案。
/// @return 提示标签。
- (UILabel *)hintLabel {
    if (!_hintLabel) {
        _hintLabel = [[UILabel alloc] init];
        _hintLabel.font = [UIFont systemFontOfSize:15.0];
        _hintLabel.textColor = [UIColor whiteColor];
        _hintLabel.textAlignment = NSTextAlignmentCenter;
        _hintLabel.numberOfLines = 0;
        _hintLabel.text = self.hintText;
    }
    return _hintLabel;
}

/// 返回按钮，按需创建并绑定关闭事件。
/// @return 返回按钮。
- (UIButton *)backButton {
    if (!_backButton) {
        _backButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _backButton.backgroundColor = self.buttonBackgroundColor;
        _backButton.tintColor = self.buttonTintColor;
        _backButton.layer.cornerRadius = 20.0;
        _backButton.layer.masksToBounds = YES;
        _backButton.accessibilityLabel = @"关闭";
        UIImage *backImage = [UIImage qc_scannerImageNamed:@"scankit_back"];
        if (!backImage) {
            backImage = [UIImage qc_scannerSymbolNamed:@"chevron.left" pointSize:18.0];
        }
        [_backButton setImage:backImage forState:UIControlStateNormal];
        _backButton.imageView.contentMode = UIViewContentModeScaleAspectFit;
        [_backButton addTarget:self action:@selector(closeScanner) forControlEvents:UIControlEventTouchUpInside];
        _backButton.hidden = !self.showsBackButton;
    }
    return _backButton;
}

/// 手电筒按钮，按需创建并绑定开关事件。
/// @return 手电筒按钮。
- (UIButton *)torchButton {
    if (!_torchButton) {
        _torchButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _torchButton.backgroundColor = self.buttonBackgroundColor;
        _torchButton.tintColor = self.buttonTintColor;
        _torchButton.layer.cornerRadius = 28.0;
        _torchButton.layer.masksToBounds = YES;
        _torchButton.accessibilityLabel = @"手电筒";
        [_torchButton addTarget:self action:@selector(toggleTorch) forControlEvents:UIControlEventTouchUpInside];
        _torchButton.hidden = !self.showsTorchButton;
    }
    return _torchButton;
}

/// 相册按钮，按需创建并绑定选图事件。
/// @return 相册按钮。
- (UIButton *)albumButton {
    if (!_albumButton) {
        _albumButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _albumButton.backgroundColor = self.buttonBackgroundColor;
        _albumButton.tintColor = self.buttonTintColor;
        _albumButton.layer.cornerRadius = 28.0;
        _albumButton.layer.masksToBounds = YES;
        _albumButton.accessibilityLabel = @"相册";
        UIImage *albumImage = [UIImage qc_scannerImageNamed:@"scankit_album"];
        if (!albumImage) {
            albumImage = [UIImage qc_scannerSymbolNamed:@"photo.on.rectangle" pointSize:22.0];
        }
        albumImage = [UIImage qc_scannerFittedImage:albumImage maxSize:CGSizeMake(24.0, 24.0)];
        [_albumButton setImage:albumImage forState:UIControlStateNormal];
        [_albumButton addTarget:self action:@selector(openAlbumPicker) forControlEvents:UIControlEventTouchUpInside];
        _albumButton.hidden = !self.showsAlbumButton;
    }
    return _albumButton;
}

@end