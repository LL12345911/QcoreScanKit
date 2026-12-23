//
//  QCWatermarkViewController.m
//  QcoreScanKit
//
//  独立隐藏水印页面实现：相册选图提取 / 输入文本生成 600×600 水印图 / 保存到相册。
//

#import "QCWatermarkViewController.h"
#import <PhotosUI/PhotosUI.h>

@interface QCWatermarkViewController () <PHPickerViewControllerDelegate>

@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, strong) UIView *previewContainer;
@property (nonatomic, strong) UIImageView *previewImageView;
@property (nonatomic, strong) UILabel *placeholderLabel;
@property (nonatomic, strong) UITextField *payloadTextField;
@property (nonatomic, strong) UIButton *extractButton;
@property (nonatomic, strong) UIButton *generateButton;
@property (nonatomic, strong) UIButton *saveButton;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UITextView *resultTextView;
@property (nonatomic, strong, nullable) NSData *generatedPNGData;
@property (nonatomic, strong, nullable) UIImage *generatedImage;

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
    _hintText = @"选择带隐藏水印的原图提取，或输入文本生成 600×600 水印图";
    _defaultPayload = @"QcoreScanKit-2026";
    _showsBackButton = YES;
}

/// 页面加载完成后搭建控件。
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    self.titleLabel = [[UILabel alloc] init];
    self.titleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
    self.titleLabel.textColor = [UIColor labelColor];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.text = self.titleText;
    self.titleLabel.hidden = self.titleText.length == 0;
    [self.view addSubview:self.titleLabel];

    self.backButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.backButton.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.08];
    self.backButton.tintColor = [UIColor labelColor];
    self.backButton.layer.cornerRadius = 20.0;
    self.backButton.layer.masksToBounds = YES;
    self.backButton.accessibilityLabel = @"关闭";
    [self.backButton setImage:[UIImage systemImageNamed:@"chevron.left"] forState:UIControlStateNormal];
    self.backButton.imageView.contentMode = UIViewContentModeScaleAspectFit;
    [self.backButton addTarget:self action:@selector(closeScanner) forControlEvents:UIControlEventTouchUpInside];
    self.backButton.hidden = !self.showsBackButton;
    [self.view addSubview:self.backButton];

    self.hintLabel = [[UILabel alloc] init];
    self.hintLabel.font = [UIFont systemFontOfSize:14.0];
    self.hintLabel.textColor = [UIColor secondaryLabelColor];
    self.hintLabel.textAlignment = NSTextAlignmentCenter;
    self.hintLabel.numberOfLines = 0;
    self.hintLabel.text = self.hintText;
    [self.view addSubview:self.hintLabel];

    self.previewContainer = [[UIView alloc] init];
    self.previewContainer.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.previewContainer.layer.cornerRadius = 18.0;
    self.previewContainer.layer.masksToBounds = YES;
    [self.view addSubview:self.previewContainer];

    self.previewImageView = [[UIImageView alloc] init];
    self.previewImageView.contentMode = UIViewContentModeScaleAspectFit;
    self.previewImageView.clipsToBounds = YES;
    [self.previewContainer addSubview:self.previewImageView];

    self.placeholderLabel = [[UILabel alloc] init];
    self.placeholderLabel.font = [UIFont systemFontOfSize:15.0];
    self.placeholderLabel.textColor = [UIColor secondaryLabelColor];
    self.placeholderLabel.textAlignment = NSTextAlignmentCenter;
    self.placeholderLabel.numberOfLines = 0;
    self.placeholderLabel.text = @"尚未选择或生成水印图片";
    [self.previewContainer addSubview:self.placeholderLabel];

    self.payloadTextField = [[UITextField alloc] init];
    self.payloadTextField.borderStyle = UITextBorderStyleNone;
    self.payloadTextField.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.payloadTextField.layer.cornerRadius = 12.0;
    self.payloadTextField.layer.masksToBounds = YES;
    self.payloadTextField.font = [UIFont systemFontOfSize:15.0];
    self.payloadTextField.textColor = [UIColor labelColor];
    self.payloadTextField.placeholder = @"输入水印文本（UTF-8 不超过 26 字节）";
    self.payloadTextField.text = self.defaultPayload;
    self.payloadTextField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.payloadTextField.returnKeyType = UIReturnKeyDone;
    self.payloadTextField.leftView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 12.0, 44.0)];
    self.payloadTextField.leftViewMode = UITextFieldViewModeAlways;
    self.payloadTextField.rightView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 12.0, 44.0)];
    self.payloadTextField.rightViewMode = UITextFieldViewModeAlways;
    [self.view addSubview:self.payloadTextField];

    self.extractButton = [self qc_makeButtonWithTitle:@"相册提取" primary:YES];
    [self.extractButton addTarget:self action:@selector(qc_openAlbumPicker) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.extractButton];

    self.generateButton = [self qc_makeButtonWithTitle:@"生成水印图" primary:NO];
    [self.generateButton addTarget:self action:@selector(qc_generateWatermarkImage) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.generateButton];

    self.saveButton = [self qc_makeButtonWithTitle:@"保存生成的水印图到相册" primary:NO];
    [self.saveButton addTarget:self action:@selector(qc_saveGeneratedImage) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.saveButton];
    [self qc_setSaveButtonEnabled:NO];

    self.resultTextView = [[UITextView alloc] init];
    self.resultTextView.editable = NO;
    self.resultTextView.selectable = YES;
    self.resultTextView.scrollEnabled = YES;
    self.resultTextView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.resultTextView.layer.cornerRadius = 12.0;
    self.resultTextView.layer.masksToBounds = YES;
    self.resultTextView.font = [UIFont systemFontOfSize:15.0];
    self.resultTextView.textColor = [UIColor labelColor];
    self.resultTextView.textContainerInset = UIEdgeInsetsMake(12.0, 12.0, 12.0, 12.0);
    self.resultTextView.text = @"提取结果会显示在这里（长按可复制）。";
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

    CGFloat previewSide = MIN(contentWidth, MIN(300.0, MAX(180.0, height * 0.30)));
    CGFloat previewX = (width - previewSide) * 0.5;
    self.previewContainer.frame = CGRectMake(previewX, y, previewSide, previewSide);
    self.previewImageView.frame = self.previewContainer.bounds;
    self.placeholderLabel.frame = CGRectInset(self.previewContainer.bounds, 20.0, 20.0);
    y += previewSide + 14.0;

    self.payloadTextField.frame = CGRectMake(left, y, contentWidth, 44.0);
    y += 54.0;

    CGFloat gap = 12.0;
    CGFloat buttonWidth = MAX(0.0, (contentWidth - gap) * 0.5);
    self.extractButton.frame = CGRectMake(left, y, buttonWidth, 48.0);
    self.generateButton.frame = CGRectMake(left + buttonWidth + gap, y, buttonWidth, 48.0);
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

/// 根据输入文本生成带隐藏水印的载体图并显示预览。
- (void)qc_generateWatermarkImage {
    [self.view endEditing:YES];
    NSString *payload = [self.payloadTextField.text stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (payload.length == 0) {
        self.resultTextView.text = @"生成失败：请输入水印文本。";
        return;
    }
    NSError *error = nil;
    NSData *pngData = QCWatermarkGeneratePNGData(payload, 0, 0, NULL, &error);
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
    self.resultTextView.text = [NSString stringWithFormat:
                                @"已生成 600×600 水印图\n隐藏文本：%@\n数据大小：%.1f KB\n可点击“相册提取”选择保存后的原图验证提取。",
                                payload, (double)pngData.length / 1024.0];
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
    self.resultTextView.text = @"已保存到相册。选择该原图（不要缩放或裁剪）即可提取隐藏水印。";
}

/// 执行水印提取并更新界面。
/// @param cgImage 待提取的图片；失败时为空。
/// @param loadError 图片读取错误。
- (void)qc_extractFromCGImage:(nullable CGImageRef)cgImage loadError:(nullable NSError *)loadError {
    if (!cgImage) {
        NSString *message = [NSString stringWithFormat:@"读取图片失败：%@",
                             loadError.localizedDescription ?: @"未知错误"];
        self.resultTextView.text = message;
        if (self.completion) {
            self.completion(nil);
        }
        return;
    }
    NSError *error = nil;
    QCWatermarkResult *result = QCWatermarkExtract(cgImage, &error);
    CGImageRelease(cgImage);
    if (!result) {
        self.resultTextView.text = [NSString stringWithFormat:@"提取失败：%@",
                                    error.localizedDescription ?: @"未检测到有效水印。"];
        if (self.completion) {
            self.completion(nil);
        }
        return;
    }
    self.resultTextView.text = [NSString stringWithFormat:
                                @"提取成功\n水印文本：%@\n置信度：%.2f\n参与分块：%lu",
                                result.text, result.confidence, (unsigned long)result.blockCount];
    if (self.completion) {
        self.completion(result);
    }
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
            if (!image) {
                [strongSelf qc_extractFromCGImage:NULL loadError:error];
                return;
            }
            [strongSelf qc_showPreviewImage:image];
            CGImageRef cgImage = [strongSelf qc_createCGImageWithOrientation:image];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *decodeError = nil;
                QCWatermarkResult *extracted = nil;
                if (cgImage) {
                    extracted = QCWatermarkExtract(cgImage, &decodeError);
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) finalSelf = weakSelf;
                    if (!finalSelf) {
                        if (cgImage) {
                            CGImageRelease(cgImage);
                        }
                        return;
                    }
                    if (cgImage) {
                        CGImageRelease(cgImage);
                    }
                    if (!extracted) {
                        finalSelf.resultTextView.text = [NSString stringWithFormat:@"提取失败：%@",
                                                         decodeError.localizedDescription ?: @"未检测到有效水印。"];
                        if (finalSelf.completion) {
                            finalSelf.completion(nil);
                        }
                        return;
                    }
                    finalSelf.resultTextView.text = [NSString stringWithFormat:
                                                     @"提取成功\n水印文本：%@\n置信度：%.2f\n参与分块：%lu",
                                                     extracted.text, extracted.confidence,
                                                     (unsigned long)extracted.blockCount];
                    if (finalSelf.completion) {
                        finalSelf.completion(extracted);
                    }
                });
            });
        });
    }];
}

@end