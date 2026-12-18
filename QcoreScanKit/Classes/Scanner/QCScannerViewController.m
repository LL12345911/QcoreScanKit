//
//  QCScannerViewController.m
//  QcoreScanKit
//
//  标准二维码扫描页面实现。使用 Frame 手动布局，不依赖 Auto Layout；图标优先读取资源包并支持 SF Symbols 回退。
//

#import "QCScannerViewController.h"
#import "QCScannerOverlayView.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <PhotosUI/PhotosUI.h>

static NSString *const kQCScannerSessionQueueName = @"com.qcorescankit.scanner.session";
static NSString *const kQCScannerVideoQueueName = @"com.qcorescankit.scanner.video";

static UIImage * _Nullable QCScannerSymbol(NSString *name, CGFloat pointSize) {
    UIImageSymbolConfiguration *configuration =
        [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:UIImageSymbolWeightMedium];
    return [UIImage systemImageNamed:name withConfiguration:configuration];
}

@interface NSBundle (QCScanKitResource)
+ (NSBundle *)qc_scannerResourceBundle;
@end

@implementation NSBundle (QCScanKitResource)

+ (NSBundle *)qc_scannerResourceBundle {
#ifdef SWIFT_PACKAGE
    NSBundle *bundle = SWIFTPM_MODULE_BUNDLE;
#else
    NSBundle *bundle = [NSBundle bundleForClass:[QCScannerViewController class]];
#endif
    NSURL *url = [bundle URLForResource:@"QcoreScanKit" withExtension:@"bundle"];
    if (!url) {
        // 动态 framework 场景下资源包也可能由宿主拷贝到主 bundle。
        url = [[NSBundle mainBundle] URLForResource:@"QcoreScanKit" withExtension:@"bundle"];
    }
    if (url) {
        bundle = [NSBundle bundleWithURL:url];
    }
    return bundle;
}

@end

@interface UIImage (QCScanKitBundle)
+ (UIImage * _Nullable)qc_imageNamedFromScanBundle:(NSString *)name;
@end

@implementation UIImage (QCScanKitBundle)

+ (UIImage * _Nullable)qc_imageNamedFromScanBundle:(NSString *)name {
    if (name.length == 0) {
        return nil;
    }
    NSBundle *imageBundle = [NSBundle qc_scannerResourceBundle];
    NSString *imagePath = [imageBundle pathForResource:[name stringByAppendingString:@"@2x"] ofType:@"png"];
    if (!imagePath) {
        imagePath = [imageBundle pathForResource:[name stringByAppendingString:@"@3x"] ofType:@"png"];
    }
    if (!imagePath) {
        imagePath = [imageBundle pathForResource:name ofType:@"png"];
    }
    UIImage *image = imagePath ? [UIImage imageWithContentsOfFile:imagePath] : nil;
    if (!image) {
        // 兼容业务方自己设置图片的方式（宿主同名图片覆盖）。
        image = [UIImage imageNamed:name];
    }
    return image;
}

@end

/// 将资源图按比例缩放到按钮图标尺寸，避免 120px 原始图片撑破按钮。
static UIImage * _Nullable QCScannerFittedImage(UIImage *image, CGSize maxSize) {
    if (!image || image.size.width <= 0.0 || image.size.height <= 0.0) {
        return nil;
    }
    CGFloat scale = MIN(maxSize.width / image.size.width, maxSize.height / image.size.height);
    if (scale >= 1.0) {
        return image;
    }
    CGSize drawSize = CGSizeMake(round(image.size.width * scale), round(image.size.height * scale));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:drawSize format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
        (void)context;
        [image drawInRect:CGRectMake(0.0, 0.0, drawSize.width, drawSize.height)];
    }];
}

static UIButton *QCScannerMakeCircleButton(NSString *symbolName,
                                           NSString * _Nullable assetName,
                                           NSString *accessibilityLabel,
                                           CGFloat diameter) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.tintColor = [UIColor whiteColor];
    button.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
    button.layer.cornerRadius = diameter * 0.5;
    button.layer.masksToBounds = YES;
    UIImage *image = assetName.length > 0 ? [UIImage qc_imageNamedFromScanBundle:assetName] : nil;
    if (!image && symbolName.length > 0) {
        image = QCScannerSymbol(symbolName, diameter * 0.42);
    }
    image = QCScannerFittedImage(image, CGSizeMake(diameter * 0.5, diameter * 0.5));
    if (image) {
        [button setImage:image forState:UIControlStateNormal];
    }
    button.accessibilityLabel = accessibilityLabel;
    return button;
}

/// 将相机输出的 CVPixelBuffer 转为灰度图：优先直接拷贝 NV12 Y 平面，BGRA 回退为亮度投影。
static QCGrayImage * _Nullable QCScannerGrayImageFromPixelBuffer(CVPixelBufferRef pixelBuffer) {
    if (!pixelBuffer) {
        return nil;
    }
    int width = (int)CVPixelBufferGetWidth(pixelBuffer);
    int height = (int)CVPixelBufferGetHeight(pixelBuffer);
    if (width <= 0 || height <= 0) {
        return nil;
    }
    if (!CVPixelBufferIsPlanar(pixelBuffer) &&
        CVPixelBufferGetPixelFormatType(pixelBuffer) != kCVPixelFormatType_32BGRA) {
        return nil;
    }
    if (CVPixelBufferLockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        return nil;
    }
    QCGrayImage *gray = [[QCGrayImage alloc] initWithWidth:width height:height];
    uint8_t *dst = gray.mutablePix;
    if (!dst) {
        CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
        return nil;
    }
    OSType format = CVPixelBufferGetPixelFormatType(pixelBuffer);
    BOOL success = NO;
    if (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
        format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) {
        const uint8_t *src = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0);
        size_t stride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0);
        if (src) {
            BOOL isVideoRange = (format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
            if (isVideoRange) {
                for (int y = 0; y < height; y++) {
                    const uint8_t *srcRow = src + (size_t)y * stride;
                    uint8_t *dstRow = dst + (size_t)y * (size_t)width;
                    for (int x = 0; x < width; x++) {
                        int value = ((int)srcRow[x] - 16) * 255 / 219;
                        if (value < 0) { value = 0; }
                        if (value > 255) { value = 255; }
                        dstRow[x] = (uint8_t)value;
                    }
                }
            } else {
                for (int y = 0; y < height; y++) {
                    memcpy(dst + (size_t)y * (size_t)width,
                           src + (size_t)y * stride,
                           (size_t)width);
                }
            }
            success = YES;
        }
    } else if (format == kCVPixelFormatType_32BGRA) {
        const uint8_t *src = (const uint8_t *)CVPixelBufferGetBaseAddress(pixelBuffer);
        size_t stride = CVPixelBufferGetBytesPerRow(pixelBuffer);
        if (src) {
            for (int y = 0; y < height; y++) {
                const uint8_t *srcRow = src + (size_t)y * stride;
                uint8_t *dstRow = dst + (size_t)y * (size_t)width;
                for (int x = 0; x < width; x++) {
                    const uint8_t *pixel = srcRow + (size_t)x * 4;
                    uint32_t b = pixel[0];
                    uint32_t g = pixel[1];
                    uint32_t r = pixel[2];
                    uint32_t luma = (19595u * r + 38470u * g + 7471u * b + 32768u) >> 16;
                    dstRow[x] = (uint8_t)luma;
                }
            }
            success = YES;
        }
    }
    CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
    return success ? gray : nil;
}

/// 将 UIImage 按 imageOrientation 归一化为正方向 CGImage（返回对象由调用方 CGImageRelease）。
static CGImageRef _Nullable QCScannerCreateNormalizedCGImage(UIImage *image) {
    if (!image.CGImage) {
        return NULL;
    }
    if (image.imageOrientation == UIImageOrientationUp) {
        return CGImageRetain(image.CGImage);
    }
    CGSize size = image.size;
    if (size.width <= 0.0 || size.height <= 0.0) {
        return NULL;
    }
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = image.scale;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    UIImage *normalized = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
        (void)context;
        [image drawInRect:CGRectMake(0.0, 0.0, size.width, size.height)];
    }];
    if (!normalized.CGImage) {
        return NULL;
    }
    return CGImageRetain(normalized.CGImage);
}

@interface QCScannerViewController () <AVCaptureVideoDataOutputSampleBufferDelegate, PHPickerViewControllerDelegate>

@property (nonatomic, strong) UIView *previewContainer;
@property (nonatomic, strong) AVCaptureVideoPreviewLayer *previewLayer;
@property (nonatomic, strong) QCScannerOverlayView *scanOverlayView;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, strong) UIButton *torchButton;
@property (nonatomic, strong) UILabel *torchLabel;
@property (nonatomic, strong) UIButton *albumButton;
@property (nonatomic, strong) UILabel *albumLabel;
@property (nonatomic, strong) UIView *messageView;
@property (nonatomic, strong) UILabel *messageTitleLabel;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic, strong) UIButton *settingsButton;
@property (nonatomic, strong) UILabel *toastLabel;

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

@end

@implementation QCScannerViewController {
    BOOL _permissionRequestInFlight;
    NSUInteger _toastToken;
}

#pragma mark - Life Cycle

- (instancetype)initWithNibName:(NSString *)nibNameOrNil bundle:(NSBundle *)nibBundleOrNil {
    self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil];
    if (self) {
        [self commonInit];
    }
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) {
        [self commonInit];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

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

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.viewVisible = YES;
    self.pendingStart = YES;
    [self beginCameraFlow];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self updateVideoOrientation];
    if (self.messageView.hidden) {
        [self.scanOverlayView startScanLineAnimation];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    self.viewVisible = NO;
    self.pendingStart = NO;
    [self.scanOverlayView stopScanLineAnimation];
    [self stopScanning];
    [self setTorchOn:NO completion:nil];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutContentWithBoundsUpdate:YES];
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self.view setNeedsLayout];
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

#pragma mark - Setup

- (void)commonInit {
    _continuousScan = NO;
    _continuousScanInterval = 1.5;
    _showsTorchButton = YES;
    _showsAlbumButton = YES;
    _titleText = @"扫描二维码";
    _hintText = @"将二维码放入框内，即可自动扫描";
    _scanAreaMaxSide = 280.0;
    _scanAreaHorizontalInset = 40.0;
    _accentColor = [UIColor colorWithRed:0.24 green:0.82 blue:1.0 alpha:1.0];
    _qrOptions.multi = NO;
    _qrOptions.pureBarcode = NO;
    _qrOptions.maxResults = 1;
    _qrOptions.returnUnreadableDetections = NO;
    _sessionQueue = dispatch_queue_create(kQCScannerSessionQueueName.UTF8String, DISPATCH_QUEUE_SERIAL);
    _videoOutputQueue = dispatch_queue_create(kQCScannerVideoQueueName.UTF8String, DISPATCH_QUEUE_SERIAL);
    self.modalPresentationStyle = UIModalPresentationFullScreen;
    self.modalPresentationCapturesStatusBarAppearance = YES;
    self.hidesBottomBarWhenPushed = YES;
}

- (void)setupUI {
    [self.view addSubview:self.previewContainer];
    [self.previewContainer.layer addSublayer:self.previewLayer];
    [self.view addSubview:self.scanOverlayView];
    [self.view addSubview:self.closeButton];
    [self.view addSubview:self.titleLabel];
    [self.view addSubview:self.hintLabel];
    [self.view addSubview:self.torchButton];
    [self.view addSubview:self.torchLabel];
    [self.view addSubview:self.albumButton];
    [self.view addSubview:self.albumLabel];
    [self.view addSubview:self.messageView];
    [self.view addSubview:self.toastLabel];
    self.scanOverlayView.accentColor = self.accentColor;
    self.settingsButton.backgroundColor = self.accentColor;
    [self refreshTorchAvailability];
    [self refreshAlbumAvailability];
}

#pragma mark - Layout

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

    self.previewContainer.frame = bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.previewLayer.frame = self.previewContainer.bounds;
    [CATransaction commit];
    self.scanOverlayView.frame = bounds;

    // 取景框
    CGFloat availableWidth = width - self.scanAreaHorizontalInset * 2.0;
    CGFloat side = MIN(self.scanAreaMaxSide, MIN(availableWidth, height * 0.52));
    if (side < 80.0) {
        side = MAX(60.0, MIN(width, height) - 32.0);
    }
    side = floor(side);
    CGFloat scanTop = floor((height - side) * 0.40);
    scanTop = MAX(scanTop, safeTop + 64.0);
    CGFloat bottomLimit = height - safeBottom - 112.0 - side;
    if (bottomLimit > safeTop + 56.0 && scanTop > bottomLimit) {
        scanTop = floor(bottomLimit);
    }
    CGRect scanRect = CGRectMake(floor((width - side) * 0.5), scanTop, side, side);
    self.scanOverlayView.scanRect = scanRect;

    // 顶部关闭按钮与标题
    CGFloat closeSize = 44.0;
    self.closeButton.frame = CGRectMake(12.0, safeTop + 4.0, closeSize, closeSize);
    CGFloat titleWidth = MAX(0.0, width - 2.0 * (12.0 + closeSize + 8.0));
    self.titleLabel.frame = CGRectMake((width - titleWidth) * 0.5, safeTop + 12.0, titleWidth, 26.0);
    self.titleLabel.hidden = (self.titleText.length == 0);

    // 提示文案
    BOOL hintHidden = (!self.messageView.hidden) || (self.hintText.length == 0);
    self.hintLabel.hidden = hintHidden;
    if (!hintHidden) {
        CGFloat hintWidth = MAX(0.0, width - 64.0);
        CGSize hintSize = [self.hintLabel sizeThatFits:CGSizeMake(hintWidth, CGFLOAT_MAX)];
        CGFloat hintHeight = ceil(hintSize.height);
        self.hintLabel.frame = CGRectMake(32.0, CGRectGetMaxY(scanRect) + 18.0, hintWidth, hintHeight);
    }

    // 底部功能按钮
    BOOL showTorch = !self.torchButton.hidden;
    BOOL showAlbum = !self.albumButton.hidden;
    CGFloat controlTop = height - safeBottom - 104.0;
    CGFloat centerX = width * 0.5;
    if (showTorch && showAlbum) {
        [self layoutControlButton:self.torchButton label:self.torchLabel centerX:centerX - 62.0 top:controlTop];
        [self layoutControlButton:self.albumButton label:self.albumLabel centerX:centerX + 62.0 top:controlTop];
    } else if (showTorch) {
        [self layoutControlButton:self.torchButton label:self.torchLabel centerX:centerX top:controlTop];
    } else if (showAlbum) {
        [self layoutControlButton:self.albumButton label:self.albumLabel centerX:centerX top:controlTop];
    }

    self.scanOverlayView.hidden = !self.messageView.hidden;
    [self layoutMessageViewWithBounds:bounds scanRect:scanRect safeInsets:safeInsets];
    [self layoutToastWithBounds:bounds safeBottom:safeBottom];

    if (boundsUpdate && !CGSizeEqualToSize(self.lastLayoutSize, bounds.size)) {
        self.lastLayoutSize = bounds.size;
        if (self.sessionConfigured) {
            [self updateVideoOrientation];
        }
    }
}

- (void)layoutControlButton:(UIButton *)button label:(UILabel *)label centerX:(CGFloat)centerX top:(CGFloat)top {
    CGFloat buttonSize = 52.0;
    button.frame = CGRectMake(round(centerX - buttonSize * 0.5), round(top), buttonSize, buttonSize);
    label.frame = CGRectMake(round(centerX - 42.0), round(top + buttonSize + 6.0), 84.0, 18.0);
}

- (void)layoutMessageViewWithBounds:(CGRect)bounds scanRect:(CGRect)scanRect safeInsets:(UIEdgeInsets)safeInsets {
    if (self.messageView.hidden) {
        return;
    }
    CGFloat width = MIN(bounds.size.width - 48.0, 336.0);
    if (width < 200.0) {
        width = MAX(160.0, bounds.size.width - 24.0);
    }
    CGFloat padding = 24.0;
    CGFloat textWidth = MAX(40.0, width - padding * 2.0);
    CGSize titleSize = [self.messageTitleLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
    CGSize messageSize = [self.messageLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
    CGFloat titleHeight = ceil(titleSize.height);
    CGFloat messageHeight = ceil(messageSize.height);
    BOOL showSettings = !self.settingsButton.hidden;
    CGFloat height = padding + titleHeight + 10.0 + messageHeight + (showSettings ? 20.0 + 42.0 : 0.0) + padding;
    CGFloat centerY = (scanRect.size.height > 0.0) ? CGRectGetMidY(scanRect) : bounds.size.height * 0.45;
    CGFloat maxY = bounds.size.height - safeInsets.bottom - 112.0;
    CGFloat originY = centerY - height * 0.5;
    if (originY + height > maxY) {
        originY = maxY - height;
    }
    CGFloat minY = safeInsets.top + 60.0;
    if (originY < minY) {
        originY = minY;
    }
    self.messageView.frame = CGRectMake(round((bounds.size.width - width) * 0.5), round(originY), width, height);
    CGFloat cursorY = padding;
    self.messageTitleLabel.frame = CGRectMake(padding, cursorY, textWidth, titleHeight);
    cursorY += titleHeight + 10.0;
    self.messageLabel.frame = CGRectMake(padding, cursorY, textWidth, messageHeight);
    cursorY += messageHeight + 20.0;
    if (showSettings) {
        self.settingsButton.frame = CGRectMake(round((width - 132.0) * 0.5), round(cursorY), 132.0, 42.0);
    } else {
        self.settingsButton.frame = CGRectZero;
    }
}

- (void)layoutToastWithBounds:(CGRect)bounds safeBottom:(CGFloat)safeBottom {
    if (self.toastLabel.hidden || self.toastLabel.text.length == 0) {
        return;
    }
    CGFloat maxWidth = MIN(bounds.size.width - 48.0, 280.0);
    CGFloat textMaxWidth = MAX(40.0, maxWidth - 28.0);
    CGSize textSize = [self.toastLabel sizeThatFits:CGSizeMake(textMaxWidth, CGFLOAT_MAX)];
    CGFloat textWidth = MIN(textMaxWidth, ceil(textSize.width));
    CGFloat textHeight = ceil(textSize.height);
    CGFloat width = textWidth + 28.0;
    CGFloat height = textHeight + 16.0;
    CGFloat x = round((bounds.size.width - width) * 0.5);
    CGFloat y = round(bounds.size.height - safeBottom - 168.0 - height);
    self.toastLabel.frame = CGRectMake(x, y, width, height);
}

#pragma mark - Camera Permission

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
    dispatch_async(self.sessionQueue, ^{
        AVCaptureSession *session = [[AVCaptureSession alloc] init];
        session.sessionPreset = AVCaptureSessionPresetHigh;
        AVCaptureDevice *device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
        NSError *error = nil;
        AVCaptureDeviceInput *input = nil;
        AVCaptureVideoDataOutput *output = nil;
        BOOL success = NO;
        if (device) {
            input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&error];
        }
        if (input) {
            output = [[AVCaptureVideoDataOutput alloc] init];
            output.alwaysDiscardsLateVideoFrames = YES;
            output.videoSettings = @{
                (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey:
                    @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
            };
            [output setSampleBufferDelegate:weakSelf queue:weakSelf.videoOutputQueue];
            [session beginConfiguration];
            if ([session canAddInput:input]) {
                [session addInput:input];
                if ([session canAddOutput:output]) {
                    [session addOutput:output];
                    success = YES;
                }
            }
            [session commitConfiguration];
        }
        if (!success) {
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
                [strongSelf showMessageWithTitle:@"相机不可用"
                                         message:@"无法初始化相机，请检查设备状态，或使用下方相册按钮选择二维码图片。"
                              showsSettingsButton:NO];
                [strongSelf refreshTorchAvailability];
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

- (void)startSessionAndScanning {
    if (!self.cameraAuthorized || !self.sessionConfigured || !self.viewVisible) {
        return;
    }
    self.scanning = YES;
    dispatch_async(self.sessionQueue, ^{
        AVCaptureSession *session = self.captureSession;
        if (session && !session.isRunning) {
            [session startRunning];
        }
    });
}

#pragma mark - Scanning Control

- (void)startScanning {
    if (!self.isViewLoaded) {
        [self loadViewIfNeeded];
    }
    [self beginCameraFlow];
}

- (void)stopScanning {
    self.scanning = NO;
    dispatch_async(self.sessionQueue, ^{
        AVCaptureSession *session = self.captureSession;
        if (session.isRunning) {
            [session stopRunning];
        }
    });
}

- (void)resumeScanning {
    [self startScanning];
}

- (void)closeScanner {
    [self.scanOverlayView stopScanLineAnimation];
    [self stopScanning];
    [self setTorchOn:NO completion:nil];
    if ([self.delegate respondsToSelector:@selector(scannerViewControllerDidCancel:)]) {
        [self.delegate scannerViewControllerDidCancel:self];
    }
    if (self.completion) {
        self.completion(nil);
    }
    if (self.presentingViewController) {
        [self dismissViewControllerAnimated:YES completion:nil];
    } else if (self.navigationController.viewControllers.count > 1) {
        [self.navigationController popViewControllerAnimated:YES];
    }
}

#pragma mark - AVCaptureVideoDataOutputSampleBufferDelegate

- (void)captureOutput:(AVCaptureOutput *)output
didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
       fromConnection:(AVCaptureConnection *)connection {
    (void)output;
    (void)connection;
    if (!self.scanning) {
        return;
    }
    CVPixelBufferRef pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (!pixelBuffer) {
        return;
    }
    QCGrayImage *gray = QCScannerGrayImageFromPixelBuffer(pixelBuffer);
    if (!gray || gray.width <= 0 || gray.height <= 0) {
        return;
    }
    QCQROptions options = self.qrOptions;
    NSError *error = nil;
    QCQRResult *result = QCQRDecodeGray(gray, &options, &error);
    if (!result || !result.decoded) {
        return;
    }
    if (!self.scanning) {
        return;
    }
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

#pragma mark - Result

- (void)deliverResult:(QCQRResult *)result {
    if (!self.continuousScan) {
        [self stopScanning];
    }
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [feedback prepare];
    [feedback impactOccurred];

    if ([self.delegate respondsToSelector:@selector(scannerViewController:didRecognizeResult:)]) {
        [self.delegate scannerViewController:self didRecognizeResult:result];
    }
    if (self.completion) {
        self.completion(result);
    }
    if (self.continuousScan) {
        [self scheduleResumeAfterResult];
    }
}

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

#pragma mark - Torch

- (void)handleTorchButtonTap {
    [self setTorchOn:!self.torchOn completion:nil];
}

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

- (void)updateTorchButtonAppearance {
    UIImage *image = [UIImage qc_imageNamedFromScanBundle:(self.torchOn ? @"light_on" : @"light_off")];
    if (!image) {
        NSString *symbolName = self.torchOn ? @"flashlight.on.fill" : @"flashlight.off.fill";
        image = QCScannerSymbol(symbolName, 22.0);
        if (!image) {
            symbolName = self.torchOn ? @"bolt.fill" : @"bolt.slash.fill";
            image = QCScannerSymbol(symbolName, 22.0);
        }
    }
    image = QCScannerFittedImage(image, CGSizeMake(26.0, 26.0));
    if (image) {
        [self.torchButton setImage:image forState:UIControlStateNormal];
    }
    self.torchButton.accessibilityLabel = self.torchOn ? @"关闭手电筒" : @"打开手电筒";
}

- (void)refreshTorchAvailability {
    if (!self.isViewLoaded) {
        return;
    }
    AVCaptureDevice *device = self.videoInput.device;
    BOOL hasTorch = (device != nil) && device.hasTorch && [device isTorchModeSupported:AVCaptureTorchModeOn];
    BOOL show = self.showsTorchButton && self.cameraAuthorized && hasTorch;
    self.torchButton.hidden = !show;
    self.torchLabel.hidden = !show;
    [self.view setNeedsLayout];
}

- (void)refreshAlbumAvailability {
    if (!self.isViewLoaded) {
        return;
    }
    BOOL show = self.showsAlbumButton;
    self.albumButton.hidden = !show;
    self.albumLabel.hidden = !show;
    [self.view setNeedsLayout];
}

#pragma mark - Album Picker

- (void)handleAlbumButtonTap {
    [self stopScanning];
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    if (results.count == 0) {
        [picker dismissViewControllerAnimated:YES completion:^{
            [self resumeAfterAlbumWithoutResult];
        }];
        return;
    }
    [picker dismissViewControllerAnimated:YES completion:nil];
    NSItemProvider *provider = results.firstObject.itemProvider;
    if (![provider canLoadObjectOfClass:[UIImage class]]) {
        [self showToast:@"无法读取所选图片"];
        [self resumeAfterAlbumWithoutResult];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [provider loadObjectOfClass:[UIImage class] completionHandler:^(__kindof id<NSItemProviderReading> _Nullable object, NSError * _Nullable error) {
        (void)error;
        UIImage *image = [object isKindOfClass:[UIImage class]] ? (UIImage *)object : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (!image) {
                [strongSelf showToast:@"无法读取所选图片"];
                [strongSelf resumeAfterAlbumWithoutResult];
                return;
            }
            [strongSelf decodeAlbumImage:image];
        });
    }];
}

- (void)decodeAlbumImage:(UIImage *)image {
    QCQROptions options = self.qrOptions;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CGImageRef cgImage = QCScannerCreateNormalizedCGImage(image);
        QCQRResult *result = nil;
        if (cgImage) {
            NSError *error = nil;
            result = QCQRDecode(cgImage, &options, &error);
            CGImageRelease(cgImage);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (result && result.decoded) {
                [strongSelf deliverResult:result];
            } else {
                [strongSelf showToast:@"未识别到二维码"];
                [strongSelf resumeAfterAlbumWithoutResult];
            }
        });
    });
}

- (void)resumeAfterAlbumWithoutResult {
    if (self.viewVisible && self.cameraAuthorized && self.sessionConfigured) {
        [self startSessionAndScanning];
    }
}

#pragma mark - Notifications

- (void)handleAppWillResignActive:(NSNotification *)notification {
    (void)notification;
    [self.scanOverlayView stopScanLineAnimation];
    [self stopScanning];
    [self setTorchOn:NO completion:nil];
}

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

- (void)showPermissionDeniedMessage {
    [self showMessageWithTitle:@"需要相机权限"
                       message:@"请在系统设置中允许访问相机后继续扫描，也可以使用下方相册按钮选择二维码图片。"
            showsSettingsButton:YES];
    [self refreshTorchAvailability];
}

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

- (void)hideMessageIfNeeded {
    if (!self.isViewLoaded || self.messageView.hidden) {
        return;
    }
    self.messageView.hidden = YES;
    self.scanOverlayView.hidden = NO;
    self.hintLabel.hidden = (self.hintText.length == 0);
    if (self.viewVisible) {
        [self.scanOverlayView startScanLineAnimation];
    }
    [self.view setNeedsLayout];
}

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

- (void)handleSettingsButtonTap {
    NSURL *url = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
    UIApplication *application = [UIApplication sharedApplication];
    if (url && [application canOpenURL:url]) {
        [application openURL:url options:@{} completionHandler:nil];
    }
}

#pragma mark - Event Response

- (void)handleCloseButtonTap {
    [self closeScanner];
}

#pragma mark - Setters

- (void)setContinuousScanInterval:(NSTimeInterval)continuousScanInterval {
    _continuousScanInterval = continuousScanInterval;
}

- (void)setShowsTorchButton:(BOOL)showsTorchButton {
    _showsTorchButton = showsTorchButton;
    [self refreshTorchAvailability];
}

- (void)setShowsAlbumButton:(BOOL)showsAlbumButton {
    _showsAlbumButton = showsAlbumButton;
    [self refreshAlbumAvailability];
}

- (void)setTitleText:(NSString *)titleText {
    _titleText = [titleText copy];
    if (self.isViewLoaded) {
        self.titleLabel.text = _titleText;
        self.titleLabel.hidden = (_titleText.length == 0);
        [self.view setNeedsLayout];
    }
}

- (void)setHintText:(NSString *)hintText {
    _hintText = [hintText copy];
    if (self.isViewLoaded) {
        self.hintLabel.text = _hintText;
        self.hintLabel.hidden = (!self.messageView.hidden) || (_hintText.length == 0);
        [self.view setNeedsLayout];
    }
}

- (void)setScanAreaMaxSide:(CGFloat)scanAreaMaxSide {
    _scanAreaMaxSide = scanAreaMaxSide;
    if (self.isViewLoaded) {
        [self.view setNeedsLayout];
    }
}

- (void)setScanAreaHorizontalInset:(CGFloat)scanAreaHorizontalInset {
    _scanAreaHorizontalInset = scanAreaHorizontalInset;
    if (self.isViewLoaded) {
        [self.view setNeedsLayout];
    }
}

- (void)setAccentColor:(UIColor *)accentColor {
    _accentColor = [accentColor copy];
    if (self.isViewLoaded) {
        self.scanOverlayView.accentColor = _accentColor;
        self.settingsButton.backgroundColor = _accentColor;
    }
}

#pragma mark - Lazy Load

- (UIView *)previewContainer {
    if (!_previewContainer) {
        _previewContainer = [[UIView alloc] initWithFrame:CGRectZero];
        _previewContainer.backgroundColor = [UIColor blackColor];
        _previewContainer.clipsToBounds = YES;
    }
    return _previewContainer;
}

- (AVCaptureVideoPreviewLayer *)previewLayer {
    if (!_previewLayer) {
        _previewLayer = [AVCaptureVideoPreviewLayer layerWithSession:[[AVCaptureSession alloc] init]];
        _previewLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
    }
    return _previewLayer;
}

- (QCScannerOverlayView *)scanOverlayView {
    if (!_scanOverlayView) {
        _scanOverlayView = [[QCScannerOverlayView alloc] initWithFrame:CGRectZero];
        _scanOverlayView.accentColor = self.accentColor;
    }
    return _scanOverlayView;
}

- (UIButton *)closeButton {
    if (!_closeButton) {
        _closeButton = QCScannerMakeCircleButton(@"xmark", nil, @"关闭", 44.0);
        [_closeButton addTarget:self action:@selector(handleCloseButtonTap) forControlEvents:UIControlEventTouchUpInside];
    }
    return _closeButton;
}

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

- (UIButton *)torchButton {
    if (!_torchButton) {
        _torchButton = QCScannerMakeCircleButton(@"flashlight.off.fill", @"light_off", @"打开手电筒", 52.0);
        [_torchButton addTarget:self action:@selector(handleTorchButtonTap) forControlEvents:UIControlEventTouchUpInside];
    }
    return _torchButton;
}

- (UILabel *)torchLabel {
    if (!_torchLabel) {
        _torchLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _torchLabel.font = [UIFont systemFontOfSize:12.0];
        _torchLabel.textColor = [UIColor whiteColor];
        _torchLabel.textAlignment = NSTextAlignmentCenter;
        _torchLabel.text = @"手电筒";
    }
    return _torchLabel;
}

- (UIButton *)albumButton {
    if (!_albumButton) {
        _albumButton = QCScannerMakeCircleButton(@"photo.on.rectangle", @"scankit_album", @"从相册选择", 52.0);
        [_albumButton addTarget:self action:@selector(handleAlbumButtonTap) forControlEvents:UIControlEventTouchUpInside];
    }
    return _albumButton;
}

- (UILabel *)albumLabel {
    if (!_albumLabel) {
        _albumLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _albumLabel.font = [UIFont systemFontOfSize:12.0];
        _albumLabel.textColor = [UIColor whiteColor];
        _albumLabel.textAlignment = NSTextAlignmentCenter;
        _albumLabel.text = @"相册";
    }
    return _albumLabel;
}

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
