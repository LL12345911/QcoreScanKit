//
//  QC1DScannerViewController.m
//  QcoreScanKit
//
//  独立一维码相机扫描页实现：AVCapture Y 平面采样 → QC1DDecodeGray → 结果回调。
//

#import "QC1DScannerViewController.h"
#import <AVFoundation/AVFoundation.h>
#import <PhotosUI/PhotosUI.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import "QCScannerOverlayView.h"
#import "QCScannerResource.h"
#import "QCScannerFrameUtils.h"

/// 单帧连续扫描结果暂停期间忽略相机帧。
@interface QC1DScannerViewController () <AVCaptureVideoDataOutputSampleBufferDelegate,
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

/// 按 UIImage 当前方向生成可用于解码的 CGImage；调用方负责 CGImageRelease。
- (CGImageRef)qc_createCGImageWithOrientation:(UIImage *)image CF_RETURNS_RETAINED;

- (void)qc_notifyResults:(nullable NSArray<QC1DResult *> *)results source:(QCScanResultSource)source event:(QCScanCallbackEvent)event;
- (void)qc_deliverAlbumResults:(NSArray<QC1DResult *> *)results;
- (void)setAlbumMaxResults:(NSInteger)albumMaxResults;
- (NSInteger)qc_albumResultLimit;

@end

@implementation QC1DScannerViewController

#pragma mark - Life Cycle

/// 初始化一维码扫描页面默认配置。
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
    _scanOptions = QC1DOptionsDefault();
    _scanOptions.multi = NO;
    _scanOptions.maxResults = 1;
    _continuousScan = NO;
    _continuousScanInterval = 1.5;
    _frameTimeBudget = 0.12;
    _albumMultiCodeEnabled = NO;
    _albumMaxResults = 8;
    _albumDecodeTimeBudget = 15.0;
    _showsTorchButton = YES;
    _showsAlbumButton = YES;
    _showsBackButton = YES;
    _titleText = @"扫描一维码";
    _hintText = @"将一维码横向放入框内，即可自动扫描";
    _buttonBackgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
    _buttonTintColor = [UIColor whiteColor];
    _scanAreaMaxSide = 300.0;
    _scanAreaHorizontalInset = 24.0;
    _scanAreaHeight = 140.0;
    _accentColor = [UIColor colorWithRed:0.20 green:0.78 blue:0.55 alpha:1.0];
    _captureSessionPreset = AVCaptureSessionPreset1920x1080;
    _preferredFramesPerSecond = 30;
    _sessionQueue = dispatch_queue_create("com.qcore.1d.scanner.session", DISPATCH_QUEUE_SERIAL);
    _videoQueue = dispatch_queue_create("com.qcore.1d.scanner.video", DISPATCH_QUEUE_SERIAL);
    _captureSession = [[AVCaptureSession alloc] init];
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
    QCScannerIdleTimerBegin(self);
    [self startScanning];
}

/// 页面即将消失时停止相机与扫描动画。
/// @param animated 是否动画。
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    QCScannerIdleTimerEnd(self);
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
    [self applyPortraitVideoOrientationToConnection:self.previewLayer.connection];
}

#pragma mark - Public

/// 开始相机权限检查并启动扫描。
- (void)startScanning {
    if (self.scanning || self.finishing) {
        return;
    }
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
            [mainSelf.overlayView startScanLineAnimation];
        });
    });
}

/// 配置相机会话（必须在 sessionQueue 上调用）。
- (void)qc_configureSessionLocked {
    if (self.configured) {
        return;
    }
    // 替换 deprecated 的 defaultDeviceWithMediaType:，见 QCScannerPickBackWideCamera 注释。
    AVCaptureDevice *device = QCScannerPickBackWideCamera();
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
        // 补齐连续对焦 / 近距对焦限制 / 连续曝光：近距离条码合焦更快，
        // 明暗切换后曝光恢复更及时；与其余扫码页共用同一实现。
        QCScannerConfigureContinuousFocus(device);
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
    // 数据输出连接与预览保持同为竖屏方向，避免帧缓冲中的条码被旋转 90°。
    [self applyPortraitVideoOrientationToConnection:[self.videoOutput connectionWithMediaType:AVMediaTypeVideo]];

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

/// 将连接方向调整为竖屏。
/// @param connection 视频连接。
- (void)applyPortraitVideoOrientationToConnection:(AVCaptureConnection *)connection {
    if (!connection) {
        return;
    }
    if (@available(iOS 17.0, *)) {
        if ([connection isVideoRotationAngleSupported:90.0]) {
            connection.videoRotationAngle = 90.0;
        }
    } else {
        if ([[connection valueForKey:@"videoOrientationSupported"] boolValue]) {
            [connection setValue:@1 forKey:@"videoOrientation"];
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

#pragma mark - Video Frames

/// 相机输出帧回调：提取 Y 平面并调用 OneD 灰度解码。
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
    QC1DResult *decodedResult = nil;
    if (baseAddress && width > 0 && height > 0 && width <= (size_t)INT_MAX && height <= (size_t)INT_MAX) {
        QC1DOptions options = self.scanOptions;
        options.multi = NO;
        options.maxResults = 1;
        options.timeBudgetMs = self.frameTimeBudget > 0.0 ? self.frameTimeBudget * 1000.0 : 0.0;
        decodedResult = QC1DDecodeGray(baseAddress,
                                       (int)width,
                                       (int)height,
                                       (int)bytesPerRow,
                                       &options,
                                       NULL);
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
- (void)qc_handleRecognizedResult:(QC1DResult *)result {
    if (self.finishing || !result) {
        return;
    }
    [self qc_notifyResults:@[result] source:QCScanResultSourceCamera event:QCScanCallbackEventResults];
    if (!self.continuousScan) {
        self.finishing = YES;
        [self stopScanning];
        [self qc_dismissOrPop];
        return;
    }
    self.pausedForContinuous = YES;
    [self.overlayView stopScanLineAnimation];
    NSString *symbology = [self qc_symbologyName:result.symbology];
    NSString *displayText = result.addonText.length > 0
        ? [NSString stringWithFormat:@"%@ 附加码：%@", result.text, result.addonText]
        : result.text;
    self.hintLabel.text = [NSString stringWithFormat:@"已识别 [%@] %@，继续扫描...",
                           symbology, displayText];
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
- (void)qc_notifyResults:(NSArray<QC1DResult *> * _Nullable)results source:(QCScanResultSource)source event:(QCScanCallbackEvent)event {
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
    SEL selector = @selector(oneDScannerViewController:didReceiveResults:source:event:);
    if ([self.delegate respondsToSelector:selector]) {
        [self.delegate oneDScannerViewController:self didReceiveResults:results source:source event:event];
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

/// 返回码制可读名称。
/// @param symbology 码制。
/// @return 返回名称。
- (NSString *)qc_symbologyName:(QC1DBarcodeType)symbology {
    switch (symbology) {
        case QC1DBarcodeTypeEAN13: return @"EAN-13";
        case QC1DBarcodeTypeUPCA: return @"UPC-A";
        case QC1DBarcodeTypeCode128: return @"Code 128";
        case QC1DBarcodeTypeCode39: return @"Code 39";
        case QC1DBarcodeTypeITF: return @"ITF";
        case QC1DBarcodeTypeCodabar: return @"Codabar";
        default: return @"未知";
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

/// 设置相册最多返回的一维码数量，限制在 1–16。
/// @param albumMaxResults 配置的返回数量。
- (void)setAlbumMaxResults:(NSInteger)albumMaxResults {
    _albumMaxResults = MAX((NSInteger)1, MIN((NSInteger)16, albumMaxResults));
}

/// 计算相册识别有效结果上限。
/// @return 多码启用时返回配置上限（兼容 scanOptions 更大值，最高 16），关闭时返回 1。
- (NSInteger)qc_albumResultLimit {
    if (!self.albumMultiCodeEnabled) {
        return 1;
    }
    NSInteger limit = MAX((NSInteger)1, MIN((NSInteger)16, self.albumMaxResults));
    if (self.scanOptions.maxResults > limit) {
        limit = MIN((NSInteger)16, (NSInteger)self.scanOptions.maxResults);
    }
    return limit;
}

/// 过滤空文本并去重相册多码识别结果，按配置上限截断。
/// @param results 原始一维码结果数组。
/// @param limit 最大返回数量。
/// @return 有效且去重后的结果数组。
- (NSArray<QC1DResult *> *)qc_validAlbumResults:(nullable NSArray<QC1DResult *> *)results
                                          limit:(NSInteger)limit {
    if (results.count == 0 || limit <= 0) {
        return @[];
    }
    NSMutableArray<QC1DResult *> *valid = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (QC1DResult *result in results) {
        if (!result.decoded || result.text.length == 0) {
            continue;
        }
        NSString *key = [NSString stringWithFormat:@"%ld|%@|%@",
                         (long)result.symbology, result.text, result.addonText ?: @""];
        if ([seen containsObject:key]) {
            continue;
        }
        [seen addObject:key];
        [valid addObject:result];
        if ((NSInteger)valid.count >= limit) {
            break;
        }
    }
    return [valid copy];
}

/// 投递相册多码识别结果到统一回调。
/// @param results 全部有效结果。
- (void)qc_deliverAlbumResults:(NSArray<QC1DResult *> *)results {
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

/// 打开相册选择器进行静态图一维码识别。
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
    [self.overlayView showLoadingWithMessage:@"正在识别图片中的一维码…"];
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
            // 在主线程快照相册配置，避免后台识别期间配置变化导致结果上限与选项不一致。
            QC1DOptions albumOptions = strongSelf.scanOptions;
            BOOL albumMultiEnabled = strongSelf.albumMultiCodeEnabled;
            NSInteger albumLimit = [strongSelf qc_albumResultLimit];
            double budgetMs = strongSelf.albumDecodeTimeBudget > 0.0
                ? strongSelf.albumDecodeTimeBudget * 1000.0 : 0.0;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                QC1DOptions options = albumOptions;
                options.multi = albumMultiEnabled;
                options.maxResults = (int)albumLimit;
                options.timeBudgetMs = budgetMs;
                CFAbsoluteTime decodeStart = CFAbsoluteTimeGetCurrent();
                NSError *decodeError = nil;
                NSArray<QC1DResult *> *rawResults = QC1DDecodeAll(cgImage, &options, &decodeError);
                NSArray<QC1DResult *> *decodedResults = [strongSelf qc_validAlbumResults:rawResults limit:albumLimit];
                BOOL timedOut = (budgetMs > 0.0 && decodedResults.count == 0 &&
                                 (CFAbsoluteTimeGetCurrent() - decodeStart) * 1000.0 >= budgetMs * 0.95);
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
                        finalSelf.hintLabel.text = timedOut
                            ? @"识别超时，请尝试更清晰的图片"
                            : [NSString stringWithFormat:@"未识别到一维码：%@",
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