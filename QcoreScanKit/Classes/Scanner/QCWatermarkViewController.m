//
//  QCWatermarkViewController.m
//  QcoreScanKit
//
//  独立隐藏水印页面实现：相册选图 / 相机拍照提取 / 输入文本生成 600×600 水印图 / 保存到相册。
//

#import "QCWatermarkViewController.h"
#import <PhotosUI/PhotosUI.h>
#import <AVFoundation/AVFoundation.h>

@interface QCWatermarkViewController () <PHPickerViewControllerDelegate,
                                          UIImagePickerControllerDelegate,
                                          UINavigationControllerDelegate>

@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, strong) UIView *previewContainer;
@property (nonatomic, strong) UIImageView *previewImageView;
@property (nonatomic, strong) UILabel *placeholderLabel;
@property (nonatomic, strong) UITextField *payloadTextField;
@property (nonatomic, strong) UILabel *payloadCountLabel;
@property (nonatomic, strong) UISegmentedControl *algorithmSegmentedControl;
@property (nonatomic, strong) UIButton *extractButton;
@property (nonatomic, strong) UIButton *cameraButton;
@property (nonatomic, strong) UIButton *generateButton;
@property (nonatomic, strong) UIButton *saveButton;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UITextView *resultTextView;
@property (nonatomic, strong, nullable) NSData *generatedPNGData;
@property (nonatomic, strong, nullable) UIImage *generatedImage;
@property (nonatomic, assign) BOOL extracting;

@end

@implementation QCWatermarkViewController

#pragma mark - Life Cycle

/// 初始化水印页面默认文案。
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

/// 初始化默认文案与状态。
- (void)qc_commonInit {
    _titleText = @"水印码";
    _hintText = @"相册选图或拍照提取隐藏水印（自动兼容两种算法），或输入文本生成 600×600 水印图";
    _defaultPayload = @"QcoreScanKit-2026";
    _defaultAlgorithm = QCWatermarkAlgorithmBlindDWT;
    _showsBackButton = YES;
}

/// 页面加载完成后搭建控件。
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    [self.view addSubview:self.titleLabel];
    [self.view addSubview:self.backButton];
    [self.view addSubview:self.hintLabel];
    [self.view addSubview:self.previewContainer];
    [self.previewContainer addSubview:self.previewImageView];
    [self.previewContainer addSubview:self.placeholderLabel];
    [self.view addSubview:self.payloadTextField];
    [self.view addSubview:self.payloadCountLabel];
    [self.view addSubview:self.algorithmSegmentedControl];
    self.algorithmSegmentedControl.selectedSegmentIndex = (self.defaultAlgorithm == QCWatermarkAlgorithmBlindDWT) ? 1 : 0;
    [self qc_updatePayloadCount];
    [self.view addSubview:self.extractButton];
    [self.view addSubview:self.cameraButton];
    [self.view addSubview:self.generateButton];
    [self.view addSubview:self.saveButton];
    [self qc_setSaveButtonEnabled:NO];
    [self.view addSubview:self.resultTextView];
}

/// 更新页面控件布局。
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGFloat width = CGRectGetWidth(self.view.bounds);
    CGFloat height = CGRectGetHeight(self.view.bounds);
    CGFloat left = 16.0 + insets.left;
    CGFloat contentWidth = MAX(0.0, width - left - insets.right - 16.0);

    self.titleLabel.frame = CGRectMake(64.0 + insets.left,
                                       insets.top + 10.0,
                                       MAX(0.0, width - 128.0 - insets.left - insets.right),
                                       40.0);
    self.backButton.frame = CGRectMake(16.0 + insets.left, insets.top + 10.0, 40.0, 40.0);

    CGFloat y = insets.top + 58.0;
    self.hintLabel.frame = CGRectMake(left, y, contentWidth, 44.0);
    y += 52.0;

    CGFloat previewSide = MIN(contentWidth, MIN(280.0, MAX(150.0, height * 0.26)));
    CGFloat previewX = (width - previewSide) * 0.5;
    self.previewContainer.frame = CGRectMake(previewX, y, previewSide, previewSide);
    self.previewImageView.frame = self.previewContainer.bounds;
    self.placeholderLabel.frame = CGRectInset(self.previewContainer.bounds, 20.0, 20.0);
    y += previewSide + 14.0;

    self.payloadTextField.frame = CGRectMake(left, y, contentWidth, 44.0);
    self.payloadCountLabel.frame = CGRectMake(left + 4.0, CGRectGetMaxY(self.payloadTextField.frame) + 2.0,
                                              MAX(0.0, contentWidth - 8.0), 16.0);
    y += 64.0;

    self.algorithmSegmentedControl.frame = CGRectMake(left, y, contentWidth, 36.0);
    y += 46.0;

    CGFloat gap = 12.0;
    CGFloat buttonWidth = MAX(0.0, (contentWidth - gap) * 0.5);
    self.extractButton.frame = CGRectMake(left, y, buttonWidth, 48.0);
    self.cameraButton.frame = CGRectMake(left + buttonWidth + gap, y, buttonWidth, 48.0);
    y += 58.0;

    self.generateButton.frame = CGRectMake(left, y, contentWidth, 48.0);
    y += 58.0;

    self.saveButton.frame = CGRectMake(left, y, contentWidth, 44.0);
    y += 54.0;

    CGFloat resultHeight = MAX(72.0, height - insets.bottom - 16.0 - y);
    self.resultTextView.frame = CGRectMake(left, y, contentWidth, resultHeight);
}

#pragma mark - Public

/// 关闭页面：模态进入时 dismiss，导航栈进入时 pop。
- (void)closeScanner {
    UIViewController *presenting = self.presentingViewController;
    if (presenting) {
        [presenting dismissViewControllerAnimated:YES completion:nil];
        return;
    }
    if (self.navigationController && self.navigationController.viewControllers.count > 1) {
        [self.navigationController popViewControllerAnimated:YES];
    }
}

#pragma mark - UI Helpers

/// 创建统一样式的操作按钮。
/// @param title 按钮标题。
/// @param primary 是否主操作按钮。
/// @return 返回按钮实例。
- (UIButton *)qc_makeButtonWithTitle:(NSString *)title primary:(BOOL)primary {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    if (primary) {
        button.backgroundColor = [UIColor systemBlueColor];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    } else {
        button.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        [button setTitleColor:[UIColor labelColor] forState:UIControlStateNormal];
    }
    button.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
    button.layer.cornerRadius = 12.0;
    button.layer.masksToBounds = YES;
    [button setTitle:title forState:UIControlStateNormal];
    return button;
}

/// 更新保存按钮可用状态与视觉反馈。
/// @param enabled 是否可用。
- (void)qc_setSaveButtonEnabled:(BOOL)enabled {
    self.saveButton.enabled = enabled;
    self.saveButton.alpha = enabled ? 1.0 : 0.45;
}

/// 更新提取期间操作按钮状态，避免重复点击造成并发提取与结果串写。
/// @param extracting 是否正在提取。
- (void)qc_setExtracting:(BOOL)extracting {
    self.extracting = extracting;
    self.extractButton.enabled = !extracting;
    self.cameraButton.enabled = !extracting;
    self.generateButton.enabled = !extracting;
    CGFloat alpha = extracting ? 0.55 : 1.0;
    self.extractButton.alpha = alpha;
    self.cameraButton.alpha = alpha;
    self.generateButton.alpha = alpha;
}

/// 刷新输入文本的 UTF-8 字节计数与超限提示。
/// 上限随当前选中算法变化：标准 DCT 为 58 字节；抗攻击盲水印自动启用扩展自由水印，600×600 载体内为 696 字节。
- (void)qc_updatePayloadCount {
    NSUInteger bytes = [self.payloadTextField.text lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    BOOL usesBlind = (self.algorithmSegmentedControl.selectedSegmentIndex == 1);
    NSUInteger limit = usesBlind ? QCWatermarkExtendedMaxPayloadBytes(0, 0) : (NSUInteger)QCWatermarkMaxPayloadBytes;
    BOOL overLimit = bytes > limit;
    NSString *scope = usesBlind ? @"抗攻击盲水印，中文约 232 字" : @"标准 DCT，中文约 19 字";
    self.payloadCountLabel.text = [NSString stringWithFormat:@"文本长度：%lu / %lu 字节（%@）%@",
                                   (unsigned long)bytes, (unsigned long)limit, scope,
                                   overLimit ? @"，已超出上限" : @""];
    self.payloadCountLabel.textColor = overLimit ? [UIColor systemRedColor] : [UIColor secondaryLabelColor];
}

/// 校验输入文本并给出明确失败原因。
/// @param payload 已去除首尾空白的文本。
/// @param error 输出错误对象。
/// @return 可用返回 YES；不可用返回 NO。
- (BOOL)qc_validatePayload:(NSString *)payload error:(NSError **)error {
    NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    if (payload.length == 0 || !data || data.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:QCWatermarkErrorDomain
                                         code:QCWatermarkErrorInvalidPayload
                                     userInfo:@{NSLocalizedDescriptionKey: @"请输入水印文本。"}];
        }
        return NO;
    }
    BOOL usesBlind = (self.algorithmSegmentedControl.selectedSegmentIndex == 1);
    NSUInteger limit = usesBlind ? QCWatermarkExtendedMaxPayloadBytes(0, 0) : (NSUInteger)QCWatermarkMaxPayloadBytes;
    if (data.length > limit) {
        NSString *message = usesBlind
            ? [NSString stringWithFormat:@"当前文本 UTF-8 长度为 %lu 字节，超过抗攻击盲水印 600×600 载体上限 %lu 字节（中文约 232 字），请缩短文本。",
               (unsigned long)data.length, (unsigned long)limit]
            : [NSString stringWithFormat:@"当前文本 UTF-8 长度为 %lu 字节，超过标准 DCT 上限 %lu 字节；请缩短文本或切换抗攻击盲水印（600×600 最多 %lu 字节）。",
               (unsigned long)data.length, (unsigned long)limit,
               (unsigned long)QCWatermarkExtendedMaxPayloadBytes(0, 0)];
        if (error) {
            *error = [NSError errorWithDomain:QCWatermarkErrorDomain
                                         code:QCWatermarkErrorInvalidPayload
                                     userInfo:@{NSLocalizedDescriptionKey: message}];
        }
        return NO;
    }
    return YES;
}

/// 获取算法展示名称。
/// @param algorithm 水印算法。
/// @return 返回界面展示名称。
static NSString *QCWatermarkAlgorithmDisplayName(QCWatermarkAlgorithm algorithm) {
    return algorithm == QCWatermarkAlgorithmBlindDWT ? @"抗攻击盲水印（DWT-DCT-SVD）" : @"标准 DCT 水印";
}

/// 在预览区显示图片。
/// @param image 待显示图片；为 nil 时显示占位文案。
- (void)qc_showPreviewImage:(nullable UIImage *)image {
    self.previewImageView.image = image;
    self.placeholderLabel.hidden = image != nil;
}

/// 按 UIImage 当前方向生成可用于图像处理的 CGImage；调用方负责 CGImageRelease。
/// @param image 输入图片。
/// @return 返回 CGImageRef；失败返回 NULL。
- (CGImageRef)qc_createCGImageWithOrientation:(UIImage *)image CF_RETURNS_RETAINED {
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

#pragma mark - Actions

/// 打开相册选择器选择待提取水印的图片。
- (void)qc_openAlbumPicker {
    [self.view endEditing:YES];
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

/// 弹出系统相机拍摄静态照片，用于提取高分辨率原图中的隐藏水印。
- (void)qc_presentCameraPicker {
    UIImagePickerController *picker = [[UIImagePickerController alloc] init];
    picker.sourceType = UIImagePickerControllerSourceTypeCamera;
    picker.cameraCaptureMode = UIImagePickerControllerCameraCaptureModePhoto;
    picker.allowsEditing = NO;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

/// 点击“拍照提取”：校验设备相机与权限后进入系统拍照界面。
/// 未授权时在结果区提示，首次使用会触发系统相机权限弹窗。
- (void)qc_openCameraCapture {
    [self.view endEditing:YES];
    if (![UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypeCamera]) {
        self.resultTextView.text = @"当前设备不支持相机拍照提取，请使用相册提取。";
        return;
    }
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status == AVAuthorizationStatusDenied || status == AVAuthorizationStatusRestricted) {
        self.resultTextView.text = @"相机权限未开启，请在系统设置中允许访问相机后重试。";
        return;
    }
    if (status == AVAuthorizationStatusNotDetermined) {
        self.resultTextView.text = @"正在请求相机权限...";
        __weak typeof(self) weakSelf = self;
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo
                                 completionHandler:^(BOOL granted) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                if (!granted) {
                    strongSelf.resultTextView.text = @"未获得相机权限，无法拍照提取。";
                    return;
                }
                [strongSelf qc_presentCameraPicker];
            });
        }];
        return;
    }
    [self qc_presentCameraPicker];
}

/// 根据输入文本生成带隐藏水印的载体图并显示预览。
- (void)qc_generateWatermarkImage {
    [self.view endEditing:YES];
    NSString *payload = [self.payloadTextField.text stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSError *error = nil;
    if (![self qc_validatePayload:payload error:&error]) {
        self.resultTextView.text = [NSString stringWithFormat:@"生成失败：%@",
                                    error.localizedDescription ?: @"请输入有效水印文本。"];
        [self qc_setSaveButtonEnabled:NO];
        return;
    }
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    BOOL usesBlind = (self.algorithmSegmentedControl.selectedSegmentIndex == 1);
    options.algorithm = usesBlind ? QCWatermarkAlgorithmBlindDWT : QCWatermarkAlgorithmDCTDifferential;
    NSData *pngData = QCWatermarkGeneratePNGData(payload, 0, 0, &options, &error);
    if (!pngData) {
        self.resultTextView.text = [NSString stringWithFormat:@"生成失败：%@",
                                    error.localizedDescription ?: @"未知错误"];
        [self qc_setSaveButtonEnabled:NO];
        return;
    }
    UIImage *image = [UIImage imageWithData:pngData];
    if (!image) {
        self.resultTextView.text = @"生成失败：生成的 PNG 数据无法解析。";
        [self qc_setSaveButtonEnabled:NO];
        return;
    }
    self.generatedPNGData = pngData;
    self.generatedImage = image;
    [self qc_showPreviewImage:image];
    [self qc_setSaveButtonEnabled:YES];
    NSUInteger payloadBytes = [payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    BOOL extended = usesBlind && payloadBytes > (NSUInteger)QCWatermarkMaxPayloadBytes;
    NSString *algorithmName = usesBlind
        ? (extended ? @"抗攻击盲水印·扩展自由水印" : QCWatermarkAlgorithmDisplayName(options.algorithm))
        : QCWatermarkAlgorithmDisplayName(options.algorithm);
    NSUInteger limit = usesBlind ? QCWatermarkExtendedMaxPayloadBytes(0, 0) : (NSUInteger)QCWatermarkMaxPayloadBytes;
    NSString *robustNote = usesBlind
        ? (extended ? @"扩展自由水印容量更大（600×600 最多 696 字节），适合原尺寸图片提取；请保留原图尺寸并避免大幅缩放。"
                    : @"抗攻击盲水印支持旋转、缩放、压缩、裁剪、遮挡等干扰后的提取。")
        : @"标准 DCT 水印适合无损原图提取，请避免缩放或重压缩。";
    self.resultTextView.text = [NSString stringWithFormat:
                                @"已生成 600×600 水印图\n算法：%@\n隐藏文本：%@（%lu/%lu 字节）\n数据大小：%.1f KB\n可点击“相册提取”或“拍照提取”验证提取。\n%@",
                                algorithmName, payload, (unsigned long)payloadBytes, (unsigned long)limit,
                                (double)pngData.length / 1024.0, robustNote];
}

/// 将生成的水印图保存到系统相册。
- (void)qc_saveGeneratedImage {
    if (!self.generatedImage) {
        self.resultTextView.text = @"请先生成水印图。";
        return;
    }
    UIImageWriteToSavedPhotosAlbum(self.generatedImage,
                                   self,
                                   @selector(qc_image:didFinishSavingWithError:contextInfo:),
                                   NULL);
}

/// 相册保存完成回调。
/// @param image 已保存图片。
/// @param error 保存错误；成功为 nil。
/// @param contextInfo 上下文。
- (void)qc_image:(UIImage *)image didFinishSavingWithError:(NSError *)error contextInfo:(void *)contextInfo {
    (void)image;
    (void)contextInfo;
    if (error) {
        self.resultTextView.text = [NSString stringWithFormat:@"保存失败：%@",
                                    error.localizedDescription ?: @"未知错误"];
        return;
    }
    self.resultTextView.text = @"已保存到相册。可使用“相册提取”或“拍照提取”验证提取（抗攻击盲水印支持缩放、旋转、压缩、遮挡等干扰）。";
}

/// 在后台队列提取图片水印并回调主线程更新界面。
/// @param image 待提取图片；为 nil 时显示 loadError。
/// @param loadError 图片读取错误；可为 nil。
- (void)qc_beginExtractWithImage:(nullable UIImage *)image loadError:(nullable NSError *)loadError {
    if (!image) {
        self.resultTextView.text = [NSString stringWithFormat:@"读取图片失败：%@",
                                    loadError.localizedDescription ?: @"未知错误"];
        if (self.completion) {
            self.completion(nil);
        }
        return;
    }
    if (self.extracting) {
        return;
    }
    [self qc_showPreviewImage:image];
    [self qc_setExtracting:YES];
    self.resultTextView.text = @"正在提取隐藏水印...";
    CGImageRef cgImage = [self qc_createCGImageWithOrientation:image];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *decodeError = nil;
        QCWatermarkResult *extracted = nil;
        if (cgImage) {
            extracted = QCWatermarkExtract(cgImage, &decodeError);
            CGImageRelease(cgImage);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf qc_setExtracting:NO];
            if (!extracted) {
                strongSelf.resultTextView.text = [NSString stringWithFormat:@"提取失败：%@",
                                                  decodeError.localizedDescription ?: @"未检测到有效水印。"];
                if (strongSelf.completion) {
                    strongSelf.completion(nil);
                }
                return;
            }
            NSString *hitAlgorithm = (extracted.algorithm == QCWatermarkAlgorithmBlindDWT && extracted.extended)
                ? @"抗攻击盲水印·扩展自由水印"
                : QCWatermarkAlgorithmDisplayName(extracted.algorithm);
            strongSelf.resultTextView.text = [NSString stringWithFormat:
                                              @"提取成功\n水印文本：%@\n算法：%@\n帧比特：%lu bit\n置信度：%.2f\n参与分块：%lu",
                                              extracted.text,
                                              hitAlgorithm,
                                              (unsigned long)extracted.frameBits,
                                              extracted.confidence,
                                              (unsigned long)extracted.blockCount];
            if (strongSelf.completion) {
                strongSelf.completion(extracted);
            }
        });
    });
}

#pragma mark - PHPickerViewControllerDelegate

/// 相册选图完成回调。
/// @param picker 选择器。
/// @param results 选中结果。
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    if (results.count == 0) {
        return;
    }
    PHPickerResult *result = results.firstObject;
    if (![result.itemProvider canLoadObjectOfClass:[UIImage class]]) {
        self.resultTextView.text = @"所选文件不是可用图片。";
        return;
    }
    self.resultTextView.text = @"正在提取隐藏水印...";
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
            [strongSelf qc_beginExtractWithImage:image loadError:error];
        });
    }];
}

#pragma mark - UIImagePickerControllerDelegate

/// 相机拍照完成回调：取原始分辨率照片进入隐藏水印提取。
/// @param picker 相机选择器。
/// @param info 媒体信息字典。
- (void)imagePickerController:(UIImagePickerController *)picker
didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey, id> *)info {
    UIImage *image = info[UIImagePickerControllerOriginalImage];
    __weak typeof(self) weakSelf = self;
    [picker dismissViewControllerAnimated:YES completion:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf qc_beginExtractWithImage:image loadError:nil];
    }];
}

/// 相机拍照取消回调。
/// @param picker 相机选择器。
- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    [picker dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - Lazy Load

/// 页面标题标签，按需创建并应用标题文案。
/// @return 标题标签。
- (UILabel *)titleLabel {
    if (!_titleLabel) {
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.text = self.titleText;
        _titleLabel.hidden = self.titleText.length == 0;
    }
    return _titleLabel;
}

/// 返回按钮，按需创建并绑定关闭事件。
/// @return 返回按钮。
- (UIButton *)backButton {
    if (!_backButton) {
        _backButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _backButton.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.08];
        _backButton.tintColor = [UIColor labelColor];
        _backButton.layer.cornerRadius = 20.0;
        _backButton.layer.masksToBounds = YES;
        _backButton.accessibilityLabel = @"关闭";
        [_backButton setImage:[UIImage systemImageNamed:@"chevron.left"] forState:UIControlStateNormal];
        _backButton.imageView.contentMode = UIViewContentModeScaleAspectFit;
        [_backButton addTarget:self action:@selector(closeScanner) forControlEvents:UIControlEventTouchUpInside];
        _backButton.hidden = !self.showsBackButton;
    }
    return _backButton;
}

/// 页面提示标签，按需创建并应用提示文案。
/// @return 提示标签。
- (UILabel *)hintLabel {
    if (!_hintLabel) {
        _hintLabel = [[UILabel alloc] init];
        _hintLabel.font = [UIFont systemFontOfSize:14.0];
        _hintLabel.textColor = [UIColor secondaryLabelColor];
        _hintLabel.textAlignment = NSTextAlignmentCenter;
        _hintLabel.numberOfLines = 0;
        _hintLabel.text = self.hintText;
    }
    return _hintLabel;
}

/// 图片预览容器，按需创建。
/// @return 预览容器视图。
- (UIView *)previewContainer {
    if (!_previewContainer) {
        _previewContainer = [[UIView alloc] init];
        _previewContainer.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _previewContainer.layer.cornerRadius = 18.0;
        _previewContainer.layer.masksToBounds = YES;
    }
    return _previewContainer;
}

/// 图片预览视图，按需创建。
/// @return 图片预览视图。
- (UIImageView *)previewImageView {
    if (!_previewImageView) {
        _previewImageView = [[UIImageView alloc] init];
        _previewImageView.contentMode = UIViewContentModeScaleAspectFit;
        _previewImageView.clipsToBounds = YES;
    }
    return _previewImageView;
}

/// 无图片时的占位提示，按需创建。
/// @return 占位标签。
- (UILabel *)placeholderLabel {
    if (!_placeholderLabel) {
        _placeholderLabel = [[UILabel alloc] init];
        _placeholderLabel.font = [UIFont systemFontOfSize:15.0];
        _placeholderLabel.textColor = [UIColor secondaryLabelColor];
        _placeholderLabel.textAlignment = NSTextAlignmentCenter;
        _placeholderLabel.numberOfLines = 0;
        _placeholderLabel.text = @"尚未选择或生成水印图片";
    }
    return _placeholderLabel;
}

/// 水印文本输入框，按需创建并填入默认文本。
/// @return 文本输入框。
- (UITextField *)payloadTextField {
    if (!_payloadTextField) {
        _payloadTextField = [[UITextField alloc] init];
        _payloadTextField.borderStyle = UITextBorderStyleNone;
        _payloadTextField.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _payloadTextField.layer.cornerRadius = 12.0;
        _payloadTextField.layer.masksToBounds = YES;
        _payloadTextField.font = [UIFont systemFontOfSize:15.0];
        _payloadTextField.textColor = [UIColor labelColor];
        NSUInteger extendedMax = QCWatermarkExtendedMaxPayloadBytes(0, 0);
        _payloadTextField.placeholder = [NSString stringWithFormat:@"输入水印文本（抗攻击盲水印最多 %lu 字节，标准 DCT 最多 %d 字节）",
                                         (unsigned long)extendedMax, (int)QCWatermarkMaxPayloadBytes];
        _payloadTextField.text = self.defaultPayload;
        _payloadTextField.clearButtonMode = UITextFieldViewModeWhileEditing;
        _payloadTextField.returnKeyType = UIReturnKeyDone;
        _payloadTextField.leftView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 12.0, 44.0)];
        _payloadTextField.leftViewMode = UITextFieldViewModeAlways;
        _payloadTextField.rightView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 12.0, 44.0)];
        _payloadTextField.rightViewMode = UITextFieldViewModeAlways;
    }
    return _payloadTextField;
}

/// 输入文本字节计数标签，按需创建并绑定文本变化刷新。
/// @return 字节计数标签。
- (UILabel *)payloadCountLabel {
    if (!_payloadCountLabel) {
        _payloadCountLabel = [[UILabel alloc] init];
        _payloadCountLabel.font = [UIFont systemFontOfSize:12.0];
        _payloadCountLabel.textColor = [UIColor secondaryLabelColor];
        _payloadCountLabel.textAlignment = NSTextAlignmentLeft;
        _payloadCountLabel.adjustsFontSizeToFitWidth = YES;
        _payloadCountLabel.minimumScaleFactor = 0.8;
        [self.payloadTextField addTarget:self
                                  action:@selector(qc_payloadTextChanged)
                        forControlEvents:UIControlEventEditingChanged];
    }
    return _payloadCountLabel;
}

/// 输入文本变化时刷新字节计数。
- (void)qc_payloadTextChanged {
    [self qc_updatePayloadCount];
}

/// 生成算法分段控件（标准 DCT / 抗攻击盲水印），按需创建。
/// @return 算法分段控件。
- (UISegmentedControl *)algorithmSegmentedControl {
    if (!_algorithmSegmentedControl) {
        _algorithmSegmentedControl = [[UISegmentedControl alloc] initWithItems:@[@"标准 DCT", @"抗攻击盲水印"]];
        _algorithmSegmentedControl.selectedSegmentIndex = 1;
        _algorithmSegmentedControl.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _algorithmSegmentedControl.layer.cornerRadius = 10.0;
        _algorithmSegmentedControl.layer.masksToBounds = YES;
        _algorithmSegmentedControl.accessibilityIdentifier = @"qcWatermarkAlgorithmControl";
        [_algorithmSegmentedControl addTarget:self
                                       action:@selector(qc_algorithmSelectionChanged)
                             forControlEvents:UIControlEventValueChanged];
    }
    return _algorithmSegmentedControl;
}

/// 算法分段切换时刷新输入文本字节上限与计数提示。
- (void)qc_algorithmSelectionChanged {
    [self qc_updatePayloadCount];
}

/// 设置默认算法并同步到已加载的分段控件。
/// @param defaultAlgorithm 默认水印算法。
- (void)setDefaultAlgorithm:(QCWatermarkAlgorithm)defaultAlgorithm {
    _defaultAlgorithm = defaultAlgorithm;
    if (self.isViewLoaded) {
        self.algorithmSegmentedControl.selectedSegmentIndex = (defaultAlgorithm == QCWatermarkAlgorithmBlindDWT) ? 1 : 0;
    }
}

/// 相册提取按钮，按需创建并绑定提取事件。
/// @return 相册提取按钮。
- (UIButton *)extractButton {
    if (!_extractButton) {
        _extractButton = [self qc_makeButtonWithTitle:@"相册提取" primary:YES];
        [_extractButton addTarget:self action:@selector(qc_openAlbumPicker) forControlEvents:UIControlEventTouchUpInside];
    }
    return _extractButton;
}

/// 拍照提取按钮，按需创建并绑定相机拍照提取事件。
/// @return 拍照提取按钮。
- (UIButton *)cameraButton {
    if (!_cameraButton) {
        _cameraButton = [self qc_makeButtonWithTitle:@"拍照提取" primary:YES];
        [_cameraButton addTarget:self action:@selector(qc_openCameraCapture) forControlEvents:UIControlEventTouchUpInside];
    }
    return _cameraButton;
}

/// 生成水印图按钮，按需创建并绑定生成事件。
/// @return 生成按钮。
- (UIButton *)generateButton {
    if (!_generateButton) {
        _generateButton = [self qc_makeButtonWithTitle:@"生成水印图" primary:NO];
        [_generateButton addTarget:self action:@selector(qc_generateWatermarkImage) forControlEvents:UIControlEventTouchUpInside];
    }
    return _generateButton;
}

/// 保存水印图按钮，按需创建并绑定保存事件。
/// @return 保存按钮。
- (UIButton *)saveButton {
    if (!_saveButton) {
        _saveButton = [self qc_makeButtonWithTitle:@"保存生成的水印图到相册" primary:NO];
        [_saveButton addTarget:self action:@selector(qc_saveGeneratedImage) forControlEvents:UIControlEventTouchUpInside];
    }
    return _saveButton;
}

/// 提取结果文本框，按需创建并填入初始占位文案。
/// @return 结果文本框。
- (UITextView *)resultTextView {
    if (!_resultTextView) {
        _resultTextView = [[UITextView alloc] init];
        _resultTextView.editable = NO;
        _resultTextView.selectable = YES;
        _resultTextView.scrollEnabled = YES;
        _resultTextView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _resultTextView.layer.cornerRadius = 12.0;
        _resultTextView.layer.masksToBounds = YES;
        _resultTextView.font = [UIFont systemFontOfSize:15.0];
        _resultTextView.textColor = [UIColor labelColor];
        _resultTextView.textContainerInset = UIEdgeInsetsMake(12.0, 12.0, 12.0, 12.0);
        _resultTextView.text = @"提取结果会显示在这里（长按可复制）。";
    }
    return _resultTextView;
}

@end