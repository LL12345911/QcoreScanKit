//
//  QCWatermarkViewController.m
//  QcoreScanKit
//
//  独立隐藏水印页面实现：相册选图 / 相机拍照提取 / 输入文本生成默认 600×600 水印图 /
//  从相册选择图片嵌入水印 / 保存到相册。
//

#import "QCWatermarkViewController.h"
#import "QCBlindWatermark.h"
#import <PhotosUI/PhotosUI.h>
#import <AVFoundation/AVFoundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

/// 水印载荷类型：文本/元数据、水印图片、二进制文件。
typedef NS_ENUM(NSInteger, QCWatermarkPayloadKind) {
    QCWatermarkPayloadKindText = 0,
    QCWatermarkPayloadKindImage = 1,
    QCWatermarkPayloadKindBinary = 2
};

/// 相册选择器用途：提取、相册选图生成载体、选择水印图片。
typedef NS_ENUM(NSInteger, QCWatermarkPickerPurpose) {
    QCWatermarkPickerPurposeExtract = 0,
    QCWatermarkPickerPurposeCarrierGeneration = 1,
    QCWatermarkPickerPurposeWatermarkImage = 2
};

/// 提取方式：固定帧、自由水印图片、自由水印二进制。
typedef NS_ENUM(NSInteger, QCWatermarkExtractKind) {
    QCWatermarkExtractKindFramed = 0,
    QCWatermarkExtractKindFreeImage = 1,
    QCWatermarkExtractKindFreeBinary = 2
};

/// 计算指定尺寸载体可用于自由水印的最大比特数（严格小于 4×4 分块数）。
/// @param width 载体宽度（像素）。
/// @param height 载体高度（像素）。
/// @return 可嵌入比特数；尺寸过小返回 0。
static NSUInteger QCWatermarkFreeCapacityBits(NSUInteger width, NSUInteger height) {
    NSUInteger evenW = width + (width & 1u);
    NSUInteger evenH = height + (height & 1u);
    unsigned long long blocks = (unsigned long long)(evenW / 8u) * (unsigned long long)(evenH / 8u);
    return blocks > 1ULL ? (NSUInteger)(blocks - 1ULL) : 0;
}

/// 将二进制文件按高位在前展开为 0/1 比特数组（与 Python raw_bits_from_bytes 一致）。
/// @param data 原始二进制数据。
/// @return 每字节取值 0 或 1 的比特数据。
static NSData *QCWatermarkBitsFromBinaryData(NSData *data) {
    NSUInteger byteCount = data.length;
    NSMutableData *bits = [NSMutableData dataWithLength:byteCount * 8u];
    if (!bits || byteCount == 0) {
        return bits ?: [NSData data];
    }
    const uint8_t *src = data.bytes;
    uint8_t *dst = bits.mutableBytes;
    for (NSUInteger i = 0; i < byteCount; i++) {
        uint8_t value = src[i];
        for (NSUInteger bit = 0; bit < 8u; bit++) {
            dst[i * 8u + bit] = (uint8_t)((value >> (7u - bit)) & 1u);
        }
    }
    return bits;
}

/// 解析自由水印图片提取参数：从文本中提取两个数字作为宽、高（支持 "16x16"、"16 × 16"、"16,16"）。
/// @param text 用户输入。
/// @param outWidth 输出宽。
/// @param outHeight 输出高。
/// @return 合法返回 YES。
static BOOL QCWatermarkParseSizeString(NSString *text, NSInteger *outWidth, NSInteger *outHeight) {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) {
        return NO;
    }
    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    NSArray<NSString *> *tokens = [trimmed componentsSeparatedByCharactersInSet:nonDigits];
    NSMutableArray<NSString *> *numbers = [NSMutableArray array];
    for (NSString *token in tokens) {
        if (token.length > 0) {
            [numbers addObject:token];
        }
    }
    if (numbers.count < 2) {
        return NO;
    }
    long long width = [numbers[0] longLongValue];
    long long height = [numbers[1] longLongValue];
    if (width <= 0 || height <= 0 || width > 16384 || height > 16384) {
        return NO;
    }
    if (outWidth) {
        *outWidth = (NSInteger)width;
    }
    if (outHeight) {
        *outHeight = (NSInteger)height;
    }
    return YES;
}

/// 解析自由水印二进制提取参数 bitCount（允许空格与千分位逗号）。
/// @param text 用户输入。
/// @param outBits 输出 bitCount。
/// @return 合法返回 YES。
static BOOL QCWatermarkParseBitCountString(NSString *text, NSUInteger *outBits) {
    NSMutableString *cleaned = [NSMutableString string];
    NSCharacterSet *whitespaceAndComma = [NSCharacterSet characterSetWithCharactersInString:@" \t\r\n,"];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar ch = [text characterAtIndex:i];
        if ([whitespaceAndComma characterIsMember:ch]) {
            continue;
        }
        if (![[NSCharacterSet decimalDigitCharacterSet] characterIsMember:ch]) {
            return NO;
        }
        [cleaned appendFormat:@"%C", ch];
    }
    if (cleaned.length == 0) {
        return NO;
    }
    long long value = [cleaned longLongValue];
    if (value <= 0 || value > 2000000000LL) {
        return NO;
    }
    if (outBits) {
        *outBits = (NSUInteger)value;
    }
    return YES;
}

@interface QCWatermarkViewController () <PHPickerViewControllerDelegate,
                                          UIImagePickerControllerDelegate,
                                          UINavigationControllerDelegate,
                                          UIDocumentPickerDelegate>

@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIView *contentView;
/// 固定在页面顶部的导航栏背景（承载标题与返回按钮，不随滚动视图移动）。
@property (nonatomic, strong) UIView *headerBarView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, strong) UIView *previewContainer;
@property (nonatomic, strong) UIImageView *previewImageView;
@property (nonatomic, strong) UILabel *placeholderLabel;
@property (nonatomic, strong) UITextField *payloadTextField;
@property (nonatomic, strong) UILabel *payloadCountLabel;
/// 水印载荷类型切换：文本 / 水印图片 / 二进制文件。
@property (nonatomic, strong) UISegmentedControl *payloadKindSegmentedControl;
/// 选择水印图片（相册）或二进制文件（Files）。
@property (nonatomic, strong) UIButton *pickAssetButton;
/// 已选水印图片 / 二进制文件的信息与容量提示。
@property (nonatomic, strong) UILabel *assetInfoLabel;
@property (nonatomic, strong, nullable) UIImage *pickedWatermarkImage;
@property (nonatomic, strong, nullable) NSData *pickedBinaryData;
@property (nonatomic, copy, nullable) NSString *pickedBinaryName;
@property (nonatomic, strong) UISegmentedControl *algorithmSegmentedControl;
@property (nonatomic, strong) UIButton *extractButton;
@property (nonatomic, strong) UIButton *cameraButton;
@property (nonatomic, strong) UIButton *generateButton;
@property (nonatomic, strong) UIButton *albumGenerateButton;
@property (nonatomic, strong) UIButton *saveButton;
/// 提取方式切换：固定帧 / 自由水印图片 / 自由水印二进制。
@property (nonatomic, strong) UISegmentedControl *extractKindSegmentedControl;
/// 自由水印提取参数：水印宽x高或 bitCount。
@property (nonatomic, strong) UITextField *freeExtractParamField;
/// 自由水印提取结果（图片 / 二进制二选一）。
@property (nonatomic, strong, nullable) UIImage *extractedFreeWatermarkImage;
@property (nonatomic, strong, nullable) NSData *extractedFreeBinaryData;
/// 导出提取出的自由水印图片或二进制数据。
@property (nonatomic, strong) UIButton *exportResultButton;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UITextView *resultTextView;
@property (nonatomic, strong, nullable) NSData *generatedPNGData;
@property (nonatomic, strong, nullable) UIImage *generatedImage;
@property (nonatomic, assign) BOOL extracting;
/// 当前相册选择器用途（提取 / 相册选图生成载体 / 选择水印图片）。
@property (nonatomic, assign) QCWatermarkPickerPurpose pickerPurpose;
/// 最近一次相册选图生成使用的图片扩展容量上限（字节）；0 表示容量不足一帧扩展水印。
@property (nonatomic, assign) NSUInteger albumCapacityLimit;
/// 是否已选择相册载体图并计算过容量上限（用于区分“未选择”与“所选图片扩展容量为 0”）。
@property (nonatomic, assign) BOOL albumCapacityAvailable;
/// 多层叠加开关行：同时嵌入标准 DCT 层与抗攻击盲水印层。
@property (nonatomic, strong) UISwitch *multiLayerSwitch;
@property (nonatomic, strong) UILabel *multiLayerLabel;
/// 下采样鲁棒开关行：抗攻击盲水印在 0.5× 下采样后仍可提取（仅盲水印生效）。
@property (nonatomic, strong) UISwitch *downscaleRobustSwitch;
@property (nonatomic, strong) UILabel *downscaleRobustLabel;
/// 画质/鲁棒性高级开关：自适应强度、纹理区可见性、帧纠错、饱和余量、高光余量。
@property (nonatomic, strong) UISwitch *adaptiveStrengthSwitch;
@property (nonatomic, strong) UISwitch *textureVisibilitySwitch;
@property (nonatomic, strong) UISwitch *frameEccSwitch;
@property (nonatomic, strong) UISwitch *saturationHeadroomSwitch;
@property (nonatomic, strong) UISwitch *highlightHeadroomSwitch;
@property (nonatomic, strong) UILabel *adaptiveStrengthLabel;
@property (nonatomic, strong) UILabel *textureVisibilityLabel;
@property (nonatomic, strong) UILabel *frameEccLabel;
@property (nonatomic, strong) UILabel *saturationHeadroomLabel;
@property (nonatomic, strong) UILabel *highlightHeadroomLabel;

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
    _hintText = @"支持文本 / 水印图片 / 二进制文件嵌入与提取：相册选图或拍照可提取固定帧水印与自由水印（图片/二进制需填写宽高或 bitCount，生成后自动带入）";
    _defaultPayload = @"QcoreScanKit-2026";
    _defaultAlgorithm = QCWatermarkAlgorithmBlindDWT;
    _showsBackButton = YES;
    _automaticallyRecoversScaleAndRotation = YES;
    _geometryRecoveryTimeout = 10.0;
    _downscaleRobustEnabled = NO;
    _multiLayerEnabled = NO;
}

/// 页面加载完成后搭建控件。
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    [self.view addSubview:self.scrollView];
    self.scrollView.frame = self.view.bounds;
    self.scrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.scrollView addSubview:self.contentView];

    // 顶部导航栏固定在页面视图上，滚动内容时标题与返回按钮保持可见。
    [self.view addSubview:self.headerBarView];
    [self.headerBarView addSubview:self.titleLabel];
    [self.headerBarView addSubview:self.backButton];
    [self.contentView addSubview:self.hintLabel];
    [self.contentView addSubview:self.previewContainer];
    [self.previewContainer addSubview:self.previewImageView];
    [self.previewContainer addSubview:self.placeholderLabel];
    [self.contentView addSubview:self.payloadKindSegmentedControl];
    self.payloadKindSegmentedControl.selectedSegmentIndex = QCWatermarkPayloadKindText;
    [self.contentView addSubview:self.payloadTextField];
    [self.contentView addSubview:self.payloadCountLabel];
    [self.contentView addSubview:self.pickAssetButton];
    [self.contentView addSubview:self.assetInfoLabel];
    [self.contentView addSubview:self.algorithmSegmentedControl];
    self.algorithmSegmentedControl.selectedSegmentIndex = (self.defaultAlgorithm == QCWatermarkAlgorithmBlindDWT) ? 1 : 0;
    [self.contentView addSubview:self.multiLayerLabel];
    [self.contentView addSubview:self.multiLayerSwitch];
    self.multiLayerSwitch.on = self.multiLayerEnabled;
    [self.contentView addSubview:self.downscaleRobustLabel];
    [self.contentView addSubview:self.downscaleRobustSwitch];
    self.downscaleRobustSwitch.on = self.downscaleRobustEnabled;
    [self.contentView addSubview:self.adaptiveStrengthLabel];
    [self.contentView addSubview:self.adaptiveStrengthSwitch];
    [self.contentView addSubview:self.textureVisibilityLabel];
    [self.contentView addSubview:self.textureVisibilitySwitch];
    [self.contentView addSubview:self.frameEccLabel];
    [self.contentView addSubview:self.frameEccSwitch];
    [self.contentView addSubview:self.saturationHeadroomLabel];
    [self.contentView addSubview:self.saturationHeadroomSwitch];
    [self.contentView addSubview:self.highlightHeadroomLabel];
    [self.contentView addSubview:self.highlightHeadroomSwitch];
    [self qc_syncOptionControls];
    [self qc_updatePayloadCount];
    [self qc_syncFreeExtractControls];
    [self.contentView addSubview:self.extractKindSegmentedControl];
    self.extractKindSegmentedControl.selectedSegmentIndex = QCWatermarkExtractKindFramed;
    [self.contentView addSubview:self.freeExtractParamField];
    [self.contentView addSubview:self.extractButton];
    [self.contentView addSubview:self.cameraButton];
    [self.contentView addSubview:self.generateButton];
    [self.contentView addSubview:self.albumGenerateButton];
    [self.contentView addSubview:self.saveButton];
    [self qc_setSaveButtonEnabled:NO];
    [self.contentView addSubview:self.exportResultButton];
    [self qc_syncExportButton];
    [self.contentView addSubview:self.resultTextView];

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self
               selector:@selector(qc_keyboardWillChangeFrame:)
                   name:UIKeyboardWillChangeFrameNotification
                 object:nil];
    [center addObserver:self
               selector:@selector(qc_keyboardWillHide:)
                   name:UIKeyboardWillHideNotification
                 object:nil];
}

/// 移除键盘监听，避免页面销毁后仍收到通知。
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

/// 更新页面控件布局；内容超出屏幕高度时通过外层滚动视图上下滚动查看。
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGFloat width = CGRectGetWidth(self.view.bounds);
    CGFloat height = CGRectGetHeight(self.view.bounds);
    CGFloat left = 16.0 + insets.left;
    CGFloat contentWidth = MAX(0.0, width - left - insets.right - 16.0);

    CGFloat headerHeight = insets.top + 50.0;
    self.headerBarView.frame = CGRectMake(0.0, 0.0, width, headerHeight);
    self.titleLabel.frame = CGRectMake(64.0 + insets.left,
                                       insets.top + 10.0,
                                       MAX(0.0, width - 128.0 - insets.left - insets.right),
                                       40.0);
    self.backButton.frame = CGRectMake(16.0 + insets.left, insets.top + 10.0, 40.0, 40.0);

    CGFloat y = insets.top + 58.0;
    self.hintLabel.frame = CGRectMake(left, y, contentWidth, 58.0);
    y += 66.0;

    CGFloat previewSide = MIN(contentWidth, MIN(280.0, MAX(150.0, height * 0.26)));
    CGFloat previewX = (width - previewSide) * 0.5;
    self.previewContainer.frame = CGRectMake(previewX, y, previewSide, previewSide);
    self.previewImageView.frame = self.previewContainer.bounds;
    self.placeholderLabel.frame = CGRectInset(self.previewContainer.bounds, 20.0, 20.0);
    y += previewSide + 14.0;

    BOOL freePayloadMode = (self.payloadKindSegmentedControl.selectedSegmentIndex != QCWatermarkPayloadKindText);
    self.payloadKindSegmentedControl.frame = CGRectMake(left, y, contentWidth, 36.0);
    y += 44.0;

    if (!freePayloadMode) {
        self.payloadTextField.frame = CGRectMake(left, y, contentWidth, 44.0);
        self.payloadCountLabel.frame = CGRectMake(left + 4.0, CGRectGetMaxY(self.payloadTextField.frame) + 2.0,
                                                  MAX(0.0, contentWidth - 8.0), 16.0);
        y += 64.0;

        self.algorithmSegmentedControl.frame = CGRectMake(left, y, contentWidth, 36.0);
        y += 46.0;

        // 高级选项：多层叠加与下采样鲁棒开关各占一行，开关右对齐。
        self.multiLayerLabel.frame = CGRectMake(left + 4.0, y, MAX(0.0, contentWidth - 60.0), 30.0);
        self.multiLayerSwitch.frame = CGRectMake(left + contentWidth - 51.0, y, 51.0, 31.0);
        y += 36.0;
        self.downscaleRobustLabel.frame = CGRectMake(left + 4.0, y, MAX(0.0, contentWidth - 60.0), 30.0);
        self.downscaleRobustSwitch.frame = CGRectMake(left + contentWidth - 51.0, y, 51.0, 31.0);
        y += 36.0;
        NSArray<UILabel *> *qualityLabels = @[self.adaptiveStrengthLabel, self.textureVisibilityLabel,
                                              self.frameEccLabel, self.saturationHeadroomLabel,
                                              self.highlightHeadroomLabel];
        NSArray<UISwitch *> *qualitySwitches = @[self.adaptiveStrengthSwitch, self.textureVisibilitySwitch,
                                                 self.frameEccSwitch, self.saturationHeadroomSwitch,
                                                 self.highlightHeadroomSwitch];
        for (NSUInteger i = 0; i < qualityLabels.count; i++) {
            qualityLabels[i].frame = CGRectMake(left + 4.0, y, MAX(0.0, contentWidth - 60.0), 30.0);
            qualitySwitches[i].frame = CGRectMake(left + contentWidth - 51.0, y, 51.0, 31.0);
            y += 34.0;
        }
        y += 6.0;
    } else {
        self.pickAssetButton.frame = CGRectMake(left, y, contentWidth, 44.0);
        y += 50.0;
        self.assetInfoLabel.frame = CGRectMake(left + 4.0, y, MAX(0.0, contentWidth - 8.0), 52.0);
        y += 60.0;
    }

    self.extractKindSegmentedControl.frame = CGRectMake(left, y, contentWidth, 36.0);
    y += 44.0;
    if (self.extractKindSegmentedControl.selectedSegmentIndex != QCWatermarkExtractKindFramed) {
        self.freeExtractParamField.frame = CGRectMake(left, y, contentWidth, 44.0);
        y += 52.0;
    }

    CGFloat gap = 12.0;
    CGFloat buttonWidth = MAX(0.0, (contentWidth - gap) * 0.5);
    self.extractButton.frame = CGRectMake(left, y, buttonWidth, 48.0);
    self.cameraButton.frame = CGRectMake(left + buttonWidth + gap, y, buttonWidth, 48.0);
    y += 58.0;

    self.generateButton.frame = CGRectMake(left, y, buttonWidth, 48.0);
    self.albumGenerateButton.frame = CGRectMake(left + buttonWidth + gap, y, buttonWidth, 48.0);
    y += 58.0;

    self.saveButton.frame = CGRectMake(left, y, contentWidth, 44.0);
    y += 54.0;

    if (!self.exportResultButton.hidden) {
        self.exportResultButton.frame = CGRectMake(left, y, contentWidth, 44.0);
        y += 54.0;
    }

    CGFloat resultHeight = MAX(200.0, height - insets.bottom - 16.0 - y);
    self.resultTextView.frame = CGRectMake(left, y, contentWidth, resultHeight);
    CGFloat contentHeight = MAX(height, y + resultHeight + insets.bottom + 16.0);
    self.contentView.frame = CGRectMake(0.0, 0.0, width, contentHeight);
    self.scrollView.contentSize = CGSizeMake(width, contentHeight);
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
    self.albumGenerateButton.enabled = !extracting;
    self.payloadKindSegmentedControl.enabled = !extracting;
    self.pickAssetButton.enabled = !extracting;
    self.pickAssetButton.alpha = extracting ? 0.55 : 1.0;
    self.extractKindSegmentedControl.enabled = !extracting;
    self.freeExtractParamField.enabled = !extracting;
    CGFloat alpha = extracting ? 0.55 : 1.0;
    self.extractButton.alpha = alpha;
    self.cameraButton.alpha = alpha;
    self.generateButton.alpha = alpha;
    self.albumGenerateButton.alpha = alpha;
    if (extracting) {
        [self qc_setSaveButtonEnabled:NO];
    } else {
        [self qc_setSaveButtonEnabled:self.generatedImage != nil];
    }
    [self qc_syncOptionControls];
    [self qc_syncExportButton];
}

/// 同步高级选项开关的可用状态与标签颜色：
/// - 提取/嵌入进行中禁用两个开关，避免并发修改参数；
/// - 多层叠加仅支持固定帧文本（两层共用最多 58 字节）；
/// - 下采样鲁棒仅在抗攻击盲水印且未开启多层叠加时生效，其余情况禁用并置灰。
- (void)qc_syncOptionControls {
    if (!self.isViewLoaded) {
        return;
    }
    BOOL extracting = self.extracting;
    BOOL usesBlind = (self.algorithmSegmentedControl.selectedSegmentIndex == 1);
    BOOL multiLayer = self.multiLayerSwitch.isOn;
    self.multiLayerSwitch.enabled = !extracting;
    self.multiLayerLabel.textColor = extracting ? [UIColor tertiaryLabelColor] : [UIColor labelColor];
    self.multiLayerLabel.text = multiLayer
        ? @"多层叠加：已开启（标准 DCT + 盲水印层）"
        : @"多层叠加（标准 DCT + 盲水印层）";
    BOOL downscaleAvailable = !extracting && usesBlind && !multiLayer;
    self.downscaleRobustSwitch.enabled = downscaleAvailable;
    self.downscaleRobustLabel.textColor = downscaleAvailable ? [UIColor labelColor] : [UIColor tertiaryLabelColor];
    if (multiLayer) {
        self.downscaleRobustLabel.text = @"下采样鲁棒（多层叠加时不生效）";
    } else if (!usesBlind) {
        self.downscaleRobustLabel.text = @"下采样鲁棒（仅抗攻击盲水印生效）";
    } else {
        self.downscaleRobustLabel.text = @"下采样鲁棒（0.5× 下采样仍可提取）";
    }
    BOOL qualityAvailable = !extracting && !multiLayer;
    BOOL blindQualityAvailable = qualityAvailable && usesBlind;
    self.adaptiveStrengthSwitch.enabled = qualityAvailable;
    self.adaptiveStrengthLabel.textColor = qualityAvailable ? [UIColor labelColor] : [UIColor tertiaryLabelColor];
    self.adaptiveStrengthLabel.text = multiLayer
        ? @"自适应强度（多层叠加时不生效）"
        : @"自适应强度（按块细节调整嵌入强度）";
    for (UISwitch *sw in @[self.textureVisibilitySwitch, self.frameEccSwitch,
                           self.saturationHeadroomSwitch, self.highlightHeadroomSwitch]) {
        sw.enabled = blindQualityAvailable;
    }
    UIColor *blindColor = blindQualityAvailable ? [UIColor labelColor] : [UIColor tertiaryLabelColor];
    self.textureVisibilityLabel.textColor = blindColor;
    self.frameEccLabel.textColor = blindColor;
    self.saturationHeadroomLabel.textColor = blindColor;
    self.highlightHeadroomLabel.textColor = blindColor;
    NSString *blindSuffix = multiLayer ? @"（多层叠加时不生效）" : (usesBlind ? @"" : @"（仅盲水印生效）");
    self.textureVisibilityLabel.text = [@"纹理区可见性优化" stringByAppendingString:blindSuffix];
    self.frameEccLabel.text = [@"帧纠错（固定帧≤44 字节）" stringByAppendingString:blindSuffix];
    self.saturationHeadroomLabel.text = [@"饱和余量保护" stringByAppendingString:blindSuffix];
    self.highlightHeadroomLabel.text = [@"高光余量保护" stringByAppendingString:blindSuffix];
    [self qc_applyPayloadKindVisibility];
}

/// 按水印载荷类型显隐文本输入 / 自由水印选择区与文本专属选项，避免无关控件干扰。
- (void)qc_applyPayloadKindVisibility {
    if (!self.isViewLoaded) {
        return;
    }
    QCWatermarkPayloadKind kind = (QCWatermarkPayloadKind)self.payloadKindSegmentedControl.selectedSegmentIndex;
    BOOL textMode = (kind == QCWatermarkPayloadKindText);
    self.payloadTextField.hidden = !textMode;
    self.payloadCountLabel.hidden = !textMode;
    self.pickAssetButton.hidden = textMode;
    self.assetInfoLabel.hidden = textMode;
    NSArray<UIView *> *textOnlyViews = @[
        self.algorithmSegmentedControl,
        self.multiLayerLabel, self.multiLayerSwitch,
        self.downscaleRobustLabel, self.downscaleRobustSwitch,
        self.adaptiveStrengthLabel, self.adaptiveStrengthSwitch,
        self.textureVisibilityLabel, self.textureVisibilitySwitch,
        self.frameEccLabel, self.frameEccSwitch,
        self.saturationHeadroomLabel, self.saturationHeadroomSwitch,
        self.highlightHeadroomLabel, self.highlightHeadroomSwitch
    ];
    for (UIView *view in textOnlyViews) {
        view.hidden = !textMode;
    }
    if (kind == QCWatermarkPayloadKindImage) {
        [self.pickAssetButton setTitle:@"选择水印图片（相册）" forState:UIControlStateNormal];
        self.assetInfoLabel.textColor = [UIColor secondaryLabelColor];
    } else if (kind == QCWatermarkPayloadKindBinary) {
        [self.pickAssetButton setTitle:@"选择二进制文件（Files）" forState:UIControlStateNormal];
        self.assetInfoLabel.textColor = [UIColor secondaryLabelColor];
    }
    [self.view setNeedsLayout];
}

/// 同步自由水印提取参数输入框的显隐、占位提示与可用状态。
- (void)qc_syncFreeExtractControls {
    if (!self.isViewLoaded) {
        return;
    }
    QCWatermarkExtractKind kind = (QCWatermarkExtractKind)self.extractKindSegmentedControl.selectedSegmentIndex;
    BOOL freeMode = (kind != QCWatermarkExtractKindFramed);
    self.freeExtractParamField.hidden = !freeMode;
    self.freeExtractParamField.enabled = !self.extracting;
    if (kind == QCWatermarkExtractKindFreeImage) {
        self.freeExtractParamField.placeholder = @"水印宽x高，例如 16x16";
        self.extractKindSegmentedControl.accessibilityHint = @"按水印宽高还原灰度水印图片，需与嵌入时一致";
    } else if (kind == QCWatermarkExtractKindFreeBinary) {
        self.freeExtractParamField.placeholder = @"bitCount，例如 128";
        self.extractKindSegmentedControl.accessibilityHint = @"按 bitCount 还原二进制数据，需与嵌入时一致";
    } else {
        self.freeExtractParamField.placeholder = @"";
    }
    [self.view setNeedsLayout];
}

/// 像素方向归一化后的图片宽高。
/// @param image 输入图片。
/// @return 像素尺寸；无法取得 CGImage 时返回 CGSizeZero。
- (CGSize)qc_pixelSizeForImage:(nullable UIImage *)image {
    if (!image) {
        return CGSizeZero;
    }
    CGImageRef cg = [self qc_createCGImageWithOrientation:image];
    if (!cg) {
        return CGSizeZero;
    }
    CGSize size = CGSizeMake((CGFloat)CGImageGetWidth(cg), (CGFloat)CGImageGetHeight(cg));
    CGImageRelease(cg);
    return size;
}

/// 校验自由水印载荷在指定载体上的容量（水印比特数 / 二进制比特数必须严格小于 4×4 分块数）。
/// @param width 载体宽度（像素）。
/// @param height 载体高度（像素）。
/// @param error 输出错误对象。
/// @return 容量足够返回 YES。
- (BOOL)qc_validateFreePayloadForCarrierWidth:(int)width
                                       height:(int)height
                                        error:(NSError **)error {
    QCWatermarkPayloadKind kind = (QCWatermarkPayloadKind)self.payloadKindSegmentedControl.selectedSegmentIndex;
    NSUInteger capacity = QCWatermarkFreeCapacityBits((NSUInteger)MAX(width, 0), (NSUInteger)MAX(height, 0));
    if (kind == QCWatermarkPayloadKindImage) {
        if (!self.pickedWatermarkImage) {
            if (error) {
                *error = [NSError errorWithDomain:QCWatermarkErrorDomain
                                             code:QCWatermarkErrorInvalidPayload
                                         userInfo:@{NSLocalizedDescriptionKey: @"请先选择水印图片。"}];
            }
            return NO;
        }
        CGSize wmSize = [self qc_pixelSizeForImage:self.pickedWatermarkImage];
        unsigned long long bits = (unsigned long long)wmSize.width * (unsigned long long)wmSize.height;
        if (bits == 0) {
            if (error) {
                *error = [NSError errorWithDomain:QCWatermarkErrorDomain
                                             code:QCWatermarkErrorInvalidPayload
                                         userInfo:@{NSLocalizedDescriptionKey: @"水印图片尺寸无效。"}];
            }
            return NO;
        }
        if (bits > (unsigned long long)capacity) {
            NSString *message = [NSString stringWithFormat:
                                 @"水印图片需要 %llu 比特，当前载体 %d×%d 最多可嵌入 %lu 比特（需严格小于 4×4 分块数）；请选择更小的水印图片或更大的载体。",
                                 bits, width, height, (unsigned long)capacity];
            if (error) {
                *error = [NSError errorWithDomain:QCWatermarkErrorDomain
                                             code:QCWatermarkErrorInvalidPayload
                                         userInfo:@{NSLocalizedDescriptionKey: message}];
            }
            return NO;
        }
        return YES;
    }
    if (kind == QCWatermarkPayloadKindBinary) {
        if (self.pickedBinaryData.length == 0) {
            if (error) {
                *error = [NSError errorWithDomain:QCWatermarkErrorDomain
                                             code:QCWatermarkErrorInvalidPayload
                                         userInfo:@{NSLocalizedDescriptionKey: @"请先选择二进制数据文件。"}];
            }
            return NO;
        }
        unsigned long long bits = (unsigned long long)self.pickedBinaryData.length * 8ULL;
        if (bits > (unsigned long long)capacity) {
            NSString *message = [NSString stringWithFormat:
                                 @"二进制文件需要 %llu 比特（%lu 字节），当前载体 %d×%d 最多可嵌入 %lu 比特；请换用更大载体或更小的文件。",
                                 bits, (unsigned long)self.pickedBinaryData.length, width, height,
                                 (unsigned long)capacity];
            if (error) {
                *error = [NSError errorWithDomain:QCWatermarkErrorDomain
                                             code:QCWatermarkErrorInvalidPayload
                                         userInfo:@{NSLocalizedDescriptionKey: message}];
            }
            return NO;
        }
        return YES;
    }
    return YES;
}

/// 更新自由水印导出按钮显隐与可用状态。
- (void)qc_syncExportButton {
    if (!self.isViewLoaded) {
        return;
    }
    BOOL hasResult = (self.extractedFreeWatermarkImage != nil) || (self.extractedFreeBinaryData != nil);
    BOOL visible = hasResult && !self.extracting;
    self.exportResultButton.hidden = !visible;
    self.exportResultButton.enabled = visible;
    self.exportResultButton.alpha = visible ? 1.0 : 0.45;
    if (self.extractedFreeWatermarkImage) {
        [self.exportResultButton setTitle:@"导出提取结果（水印图片）" forState:UIControlStateNormal];
    } else if (self.extractedFreeBinaryData) {
        [self.exportResultButton setTitle:@"导出提取结果（二进制文件）" forState:UIControlStateNormal];
    }
    [self.view setNeedsLayout];
}

/// 清空上一次自由水印提取结果并隐藏导出按钮。
- (void)qc_clearExtractedResult {
    self.extractedFreeWatermarkImage = nil;
    self.extractedFreeBinaryData = nil;
    [self qc_syncExportButton];
}

/// 刷新输入文本的 UTF-8 字节计数与超限提示。
/// 上限随当前选中算法变化：标准 DCT 为 58 字节；抗攻击盲水印自动启用扩展自由水印，600×600 载体内为 600 字节。
- (void)qc_updatePayloadCount {
    QCWatermarkPayloadKind kind = (QCWatermarkPayloadKind)self.payloadKindSegmentedControl.selectedSegmentIndex;
    if (kind == QCWatermarkPayloadKindImage) {
        if (!self.pickedWatermarkImage) {
            self.assetInfoLabel.text = @"尚未选择水印图片：点击上方按钮从相册选择。水印比特数 = 水印图片宽 × 高，必须严格小于载体 4×4 分块数。";
            self.assetInfoLabel.textColor = [UIColor secondaryLabelColor];
            return;
        }
        CGSize wmSize = [self qc_pixelSizeForImage:self.pickedWatermarkImage];
        unsigned long long bits = (unsigned long long)wmSize.width * (unsigned long long)wmSize.height;
        NSUInteger capacity = QCWatermarkFreeCapacityBits(600u, 600u);
        BOOL over = bits > (unsigned long long)capacity;
        self.assetInfoLabel.text = [NSString stringWithFormat:
                                    @"已选水印图片：%lu×%lu（%llu 比特）\n默认 600×600 载体最多可嵌入 %lu 比特%@",
                                    (unsigned long)wmSize.width, (unsigned long)wmSize.height, bits,
                                    (unsigned long)capacity,
                                    over ? @"，已超出容量，请先选更小水印图或相册大图" : @"（必须严格小于 4×4 分块数）"];
        self.assetInfoLabel.textColor = over ? [UIColor systemRedColor] : [UIColor secondaryLabelColor];
        return;
    }
    if (kind == QCWatermarkPayloadKindBinary) {
        if (!self.pickedBinaryData) {
            self.assetInfoLabel.text = @"尚未选择二进制文件：点击上方按钮从 Files 选择。水印比特数 = 文件字节数 × 8，必须严格小于载体 4×4 分块数。";
            self.assetInfoLabel.textColor = [UIColor secondaryLabelColor];
            return;
        }
        unsigned long long bits = (unsigned long long)self.pickedBinaryData.length * 8ULL;
        NSUInteger capacity = QCWatermarkFreeCapacityBits(600u, 600u);
        BOOL over = bits > (unsigned long long)capacity;
        self.assetInfoLabel.text = [NSString stringWithFormat:
                                    @"已选二进制文件：%@（%lu 字节 / %llu 比特）\n默认 600×600 载体最多可嵌入 %lu 比特%@",
                                    self.pickedBinaryName ?: @"二进制文件",
                                    (unsigned long)self.pickedBinaryData.length, bits,
                                    (unsigned long)capacity,
                                    over ? @"，已超出容量，请先选更小文件或相册大图" : @"（必须严格小于 4×4 分块数）"];
        self.assetInfoLabel.textColor = over ? [UIColor systemRedColor] : [UIColor secondaryLabelColor];
        return;
    }
    NSUInteger bytes = [self.payloadTextField.text lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    BOOL multiLayer = self.multiLayerSwitch.isOn;
    BOOL usesBlind = (self.algorithmSegmentedControl.selectedSegmentIndex == 1);
    NSUInteger limit = 0;
    NSString *scope = nil;
    if (multiLayer) {
        limit = (NSUInteger)QCWatermarkMaxPayloadBytes;
        scope = [NSString stringWithFormat:@"多层叠加，两层共用文本，中文约 %lu 字", (unsigned long)(limit / 3)];
    } else {
        BOOL albumCapacity = usesBlind && self.albumCapacityAvailable;
        limit = usesBlind
            ? (albumCapacity ? self.albumCapacityLimit : QCWatermarkExtendedMaxPayloadBytes(0, 0))
            : (NSUInteger)QCWatermarkMaxPayloadBytes;
        scope = usesBlind
            ? (albumCapacity ? [NSString stringWithFormat:@"相册图片容量，中文约 %lu 字", (unsigned long)(limit / 3)]
                             : [NSString stringWithFormat:@"抗攻击盲水印，中文约 %lu 字", (unsigned long)(limit / 3)])
            : [NSString stringWithFormat:@"标准 DCT，中文约 %lu 字", (unsigned long)(limit / 3)];
    }
    BOOL overLimit = bytes > limit;
    self.payloadCountLabel.text = [NSString stringWithFormat:@"文本长度：%lu / %lu 字节（%@）%@",
                                   (unsigned long)bytes, (unsigned long)limit, scope,
                                   overLimit ? @"，已超出上限" : @""];
    self.payloadCountLabel.textColor = overLimit ? [UIColor systemRedColor] : [UIColor secondaryLabelColor];
}

/// 校验输入文本并给出明确失败原因；扩展开关按实际载体尺寸计算容量。
/// @param payload 已去除首尾空白的文本。
/// @param width 载体图片宽度（像素）；默认载体传 600。
/// @param height 载体图片高度（像素）；默认载体传 600。
/// @param error 输出错误对象。
/// @return 可用返回 YES；不可用返回 NO。
- (BOOL)qc_validatePayload:(NSString *)payload
                     width:(int)width
                    height:(int)height
                     error:(NSError **)error {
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
    if (!self.multiLayerSwitch.isOn && usesBlind && self.frameEccSwitch.isOn
        && data.length > 44 && data.length <= (NSUInteger)QCWatermarkMaxPayloadBytes) {
        NSString *message = [NSString stringWithFormat:
                             @"已开启帧纠错（frameEcc）：盲水印固定帧载荷上限 44 字节，当前 %lu 字节；请缩短文本，或关闭帧纠错，或使用超过 58 字节的扩展自由水印。",
                             (unsigned long)data.length];
        if (error) {
            *error = [NSError errorWithDomain:QCWatermarkErrorDomain
                                         code:QCWatermarkErrorInvalidPayload
                                     userInfo:@{NSLocalizedDescriptionKey: message}];
        }
        return NO;
    }
    if (data.length <= (NSUInteger)QCWatermarkMaxPayloadBytes) {
        return YES;
    }
    if (self.multiLayerSwitch.isOn) {
        NSString *message = [NSString stringWithFormat:
                             @"当前文本 UTF-8 长度为 %lu 字节，多层叠加（标准 DCT 层 + 抗攻击盲水印层）两层共用同一文本，不能超过 %lu 字节；请缩短文本或关闭多层叠加。",
                             (unsigned long)data.length, (unsigned long)QCWatermarkMaxPayloadBytes];
        if (error) {
            *error = [NSError errorWithDomain:QCWatermarkErrorDomain
                                         code:QCWatermarkErrorInvalidPayload
                                     userInfo:@{NSLocalizedDescriptionKey: message}];
        }
        return NO;
    }
    NSUInteger limit = usesBlind
        ? QCWatermarkExtendedMaxPayloadBytes(width, height)
        : (NSUInteger)QCWatermarkMaxPayloadBytes;
    if (!usesBlind) {
        NSString *message = [NSString stringWithFormat:
                             @"当前文本 UTF-8 长度为 %lu 字节，超过标准 DCT 上限 %lu 字节；请缩短文本或切换抗攻击盲水印（相册载体按图片尺寸计算容量）。",
                             (unsigned long)data.length, (unsigned long)limit];
        if (error) {
            *error = [NSError errorWithDomain:QCWatermarkErrorDomain
                                         code:QCWatermarkErrorInvalidPayload
                                     userInfo:@{NSLocalizedDescriptionKey: message}];
        }
        return NO;
    }
    if (data.length > limit) {
        NSString *message = [NSString stringWithFormat:
                             @"当前文本 UTF-8 长度为 %lu 字节，超过 %d×%d 图片的抗攻击盲水印扩展容量 %lu 字节，请缩短文本或选择尺寸更大的图片。",
                             (unsigned long)data.length, width, height, (unsigned long)limit];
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

#pragma mark - Keyboard

/// 键盘弹出或切换时调整滚动区域底部内边距，并将水印文本输入框滚动到可见区域。
/// @param notification 键盘通知。
- (void)qc_keyboardWillChangeFrame:(NSNotification *)notification {
    CGRect keyboardFrame = [notification.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect localFrame = [self.view convertRect:keyboardFrame fromView:nil];
    CGFloat overlap = MAX(0.0, CGRectGetHeight(self.view.bounds) - CGRectGetMinY(localFrame));
    [self qc_applyScrollBottomInset:overlap scrollToPayload:YES];
}

/// 键盘收起时恢复滚动区域底部内边距。
/// @param notification 键盘隐藏通知。
- (void)qc_keyboardWillHide:(NSNotification *)notification {
    (void)notification;
    [self qc_applyScrollBottomInset:0.0 scrollToPayload:NO];
}

/// 更新滚动视图底部与滚动条内边距，并按需滚动到水印文本输入框。
/// @param bottom 键盘遮挡高度。
/// @param scrollToPayload 是否滚动到输入框。
- (void)qc_applyScrollBottomInset:(CGFloat)bottom scrollToPayload:(BOOL)scrollToPayload {
    if (!self.isViewLoaded) {
        return;
    }
    UIEdgeInsets inset = self.scrollView.contentInset;
    inset.bottom = bottom;
    self.scrollView.contentInset = inset;
    self.scrollView.scrollIndicatorInsets = inset;
    if (scrollToPayload) {
        [self.view layoutIfNeeded];
        CGRect fieldRect = [self.payloadTextField convertRect:self.payloadTextField.bounds toView:self.scrollView];
        [self.scrollView scrollRectToVisible:CGRectInset(fieldRect, 0.0, -24.0) animated:YES];
    }
}

#pragma mark - Actions

/// 打开相册选择器选择待提取水印的图片。
- (void)qc_openAlbumPicker {
    [self qc_presentAlbumPickerWithPurpose:QCWatermarkPickerPurposeExtract];
}

/// 打开相册选择器选择用于嵌入水印的载体图片。
- (void)qc_openAlbumPickerForGeneration {
    [self qc_presentAlbumPickerWithPurpose:QCWatermarkPickerPurposeCarrierGeneration];
}

/// 以指定用途打开系统相册选择器。
/// @param purpose 提取 / 选载体生成 / 选水印图片。
- (void)qc_presentAlbumPickerWithPurpose:(QCWatermarkPickerPurpose)purpose {
    if (self.extracting) {
        return;
    }
    [self.view endEditing:YES];
    self.pickerPurpose = purpose;
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

/// 载荷类型切换：文本 / 水印图片 / 二进制文件。
- (void)qc_payloadKindChanged {
    if (self.extracting) {
        return;
    }
    [self.view endEditing:YES];
    [self qc_syncOptionControls];
    [self qc_updatePayloadCount];
    [self.view setNeedsLayout];
}

/// 点击选择水印图片或二进制文件。
- (void)qc_openAssetPicker {
    if (self.extracting) {
        return;
    }
    QCWatermarkPayloadKind kind = (QCWatermarkPayloadKind)self.payloadKindSegmentedControl.selectedSegmentIndex;
    if (kind == QCWatermarkPayloadKindImage) {
        [self qc_presentAlbumPickerWithPurpose:QCWatermarkPickerPurposeWatermarkImage];
    } else if (kind == QCWatermarkPayloadKindBinary) {
        [self qc_openBinaryFilePicker];
    }
}

/// 打开系统 Files 文件选择器选择任意二进制数据文件（复制到沙盒临时副本，避免权限失效）。
- (void)qc_openBinaryFilePicker {
    [self.view endEditing:YES];
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeItem]
                                                                  asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

/// 自由水印提取方式切换：固定帧 / 水印图片 / 二进制。
- (void)qc_extractKindChanged {
    [self qc_syncFreeExtractControls];
    if (self.extractKindSegmentedControl.selectedSegmentIndex == QCWatermarkExtractKindFramed) {
        self.freeExtractParamField.text = @"";
    }
}

#pragma mark - UIDocumentPickerDelegate

/// 二进制文件选择完成回调：在后台读取数据，成功后在主线程更新容量提示。
/// @param controller 文件选择器。
/// @param urls 选中的文件 URL。
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    NSURL *url = urls.firstObject;
    if (!url) {
        return;
    }
    NSString *fileName = url.lastPathComponent.length > 0 ? url.lastPathComponent : @"二进制文件";
    self.resultTextView.text = [NSString stringWithFormat:@"正在读取二进制文件：%@...", fileName];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL scoped = [url startAccessingSecurityScopedResource];
        NSError *readError = nil;
        NSData *data = [NSData dataWithContentsOfURL:url options:0 error:&readError];
        if (scoped) {
            [url stopAccessingSecurityScopedResource];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (!data || data.length == 0) {
                strongSelf.resultTextView.text = [NSString stringWithFormat:@"读取二进制文件失败：%@",
                                                  readError.localizedDescription ?: @"文件为空或无法读取"];
                return;
            }
            strongSelf.pickedBinaryData = data;
            strongSelf.pickedBinaryName = fileName;
            [strongSelf qc_updatePayloadCount];
            [strongSelf.view setNeedsLayout];
            strongSelf.resultTextView.text = [NSString stringWithFormat:
                                              @"已选择二进制文件：%@（%lu 字节 / %lu 比特）\n默认 600×600 载体最多可嵌入 %lu 比特；点击“生成默认水印图”或“相册选图生成”嵌入。",
                                              fileName,
                                              (unsigned long)data.length,
                                              (unsigned long)(data.length * 8u),
                                              (unsigned long)QCWatermarkFreeCapacityBits(600u, 600u)];
        });
    });
}

/// 取消选择二进制文件。
/// @param controller 文件选择器。
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    (void)controller;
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

/// 将自由水印（水印图片或二进制文件）嵌入指定载体，后台完成后更新预览、保存状态与提取参数。
/// @param carrier 载体 CGImageRef（调用方负责释放；本方法内部会额外 retain 供后台使用）。
/// @param width 载体宽度（像素）。
/// @param height 载体高度（像素）。
/// @param wantsPNGData 是否同时编码 PNG 数据（生成默认 600×600 图时为 YES，相册大图时为 NO）。
/// @param didDownscale 相册载体是否经过缩放。
- (void)qc_beginFreeEmbedWithCarrier:(CGImageRef)carrier
                               width:(int)width
                              height:(int)height
                        wantsPNGData:(BOOL)wantsPNGData
                        didDownscale:(BOOL)didDownscale {
    QCWatermarkPayloadKind kind = (QCWatermarkPayloadKind)self.payloadKindSegmentedControl.selectedSegmentIndex;
    NSError *validationError = nil;
    if (![self qc_validateFreePayloadForCarrierWidth:width height:height error:&validationError]) {
        self.resultTextView.text = [NSString stringWithFormat:@"生成失败：%@",
                                    validationError.localizedDescription ?: @"自由水印载荷无效。"];
        [self qc_setSaveButtonEnabled:NO];
        return;
    }
    [self qc_clearExtractedResult];

    CGImageRef wmCG = NULL;
    NSData *binaryData = nil;
    NSString *binaryName = nil;
    NSUInteger bitCount = 0;
    NSUInteger wmW = 0;
    NSUInteger wmH = 0;
    NSUInteger binaryBytes = 0;
    if (kind == QCWatermarkPayloadKindImage) {
        wmCG = [self qc_createCGImageWithOrientation:self.pickedWatermarkImage];
        if (!wmCG) {
            self.resultTextView.text = @"生成失败：无法读取水印图片像素数据。";
            [self qc_setSaveButtonEnabled:NO];
            return;
        }
        wmW = CGImageGetWidth(wmCG);
        wmH = CGImageGetHeight(wmCG);
        bitCount = wmW * wmH;
    } else {
        binaryData = [self.pickedBinaryData copy];
        binaryName = [self.pickedBinaryName copy] ?: @"二进制文件";
        binaryBytes = binaryData.length;
        bitCount = binaryBytes * 8u;
    }

    self.albumCapacityLimit = 0;
    self.albumCapacityAvailable = NO;
    [self qc_setExtracting:YES];
    self.resultTextView.text = (kind == QCWatermarkPayloadKindImage)
        ? @"正在后台嵌入水印图片（自由水印），请稍候…"
        : @"正在后台嵌入二进制数据（自由水印），请稍候…";
    CGImageRef retainedCarrier = CGImageRetain(carrier);
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        QCBlindWatermarkOptions opts = QCBlindWatermarkOptionsDefault();
        NSError *embedError = nil;
        CGImageRef embedded = NULL;
        if (kind == QCWatermarkPayloadKindImage) {
            embedded = QCBlindWatermarkEmbedWatermarkImage(retainedCarrier, wmCG, &opts, &embedError);
        } else {
            NSData *bits = QCWatermarkBitsFromBinaryData(binaryData);
            embedded = QCBlindWatermarkEmbedBits(retainedCarrier, bits, &opts, &embedError);
        }
        CGImageRelease(retainedCarrier);
        if (wmCG) {
            CGImageRelease(wmCG);
        }
        NSData *pngData = nil;
        UIImage *outputImage = nil;
        if (embedded) {
            if (wantsPNGData) {
                NSError *encodeError = nil;
                pngData = QCBlindWatermarkEncodeImageData(embedded, @"public.png", 1.0, &encodeError);
                if (!pngData) {
                    embedError = encodeError;
                }
            }
            outputImage = [UIImage imageWithCGImage:embedded];
            CGImageRelease(embedded);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf qc_setExtracting:NO];
            if (!outputImage) {
                strongSelf.resultTextView.text = [NSString stringWithFormat:@"生成失败：%@",
                                                  embedError.localizedDescription ?: @"未知错误"];
                [strongSelf qc_setSaveButtonEnabled:NO];
                return;
            }
            strongSelf.generatedPNGData = pngData;
            strongSelf.generatedImage = outputImage;
            [strongSelf qc_showPreviewImage:outputImage];
            [strongSelf qc_setSaveButtonEnabled:YES];

            // 生成后自动切换提取方式与参数，避免用户手工换算水印宽高 / bitCount。
            NSString *payloadDesc = nil;
            NSString *extractModeName = nil;
            if (kind == QCWatermarkPayloadKindImage) {
                strongSelf.extractKindSegmentedControl.selectedSegmentIndex = QCWatermarkExtractKindFreeImage;
                strongSelf.freeExtractParamField.text = [NSString stringWithFormat:@"%lu x %lu",
                                                         (unsigned long)wmW, (unsigned long)wmH];
                payloadDesc = [NSString stringWithFormat:@"水印图片：%lu×%lu 像素（%lu 比特）",
                               (unsigned long)wmW, (unsigned long)wmH, (unsigned long)bitCount];
                extractModeName = @"水印图片";
            } else {
                strongSelf.extractKindSegmentedControl.selectedSegmentIndex = QCWatermarkExtractKindFreeBinary;
                strongSelf.freeExtractParamField.text = [NSString stringWithFormat:@"%lu",
                                                         (unsigned long)bitCount];
                payloadDesc = [NSString stringWithFormat:@"二进制文件：%@（%lu 字节 / %lu 比特）",
                               binaryName, (unsigned long)binaryBytes, (unsigned long)bitCount];
                extractModeName = @"二进制文件";
            }
            [strongSelf qc_syncFreeExtractControls];
            [strongSelf.view setNeedsLayout];

            NSString *resizeNote = didDownscale
                ? [NSString stringWithFormat:@"原图超过约 4800 万像素或单边超过 16384 像素，已等比缩放为 %d×%d 以保证速度与容量校验准确。\n", width, height]
                : @"";
            NSString *sizeNote = pngData
                ? [NSString stringWithFormat:@"PNG 数据大小：%.1f KB\n", (double)pngData.length / 1024.0]
                : @"";
            strongSelf.resultTextView.text = [NSString stringWithFormat:
                @"已生成自由水印（%@）\n输出尺寸：%d×%d\n载荷：%@\n%@%@模式：DWT-DCT-SVD（blind_watermark 兼容，无帧头）\n提取方式和参数已自动切换为“%@”，可点击“相册提取”或“拍照提取”验证。\n",
                extractModeName, width, height, payloadDesc, resizeNote, sizeNote, extractModeName];
        });
    });
}

/// 根据输入文本生成带隐藏水印的载体图并显示预览。
/// 嵌入与 PNG 编码在后台队列执行，避免阻塞主线程；结果回主线程刷新 UI。
- (void)qc_generateWatermarkImage {
    if (self.extracting) {
        return;
    }
    [self.view endEditing:YES];
    QCWatermarkPayloadKind payloadKind = (QCWatermarkPayloadKind)self.payloadKindSegmentedControl.selectedSegmentIndex;
    if (payloadKind != QCWatermarkPayloadKindText) {
        NSError *carrierError = nil;
        CGImageRef carrier = QCBlindWatermarkCreateBlankCarrierImage(600, 600, &carrierError);
        if (!carrier) {
            self.resultTextView.text = [NSString stringWithFormat:@"生成失败：%@",
                                        carrierError.localizedDescription ?: @"无法创建 600×600 空白载体。"];
            [self qc_setSaveButtonEnabled:NO];
            return;
        }
        [self qc_beginFreeEmbedWithCarrier:carrier width:600 height:600 wantsPNGData:YES didDownscale:NO];
        CGImageRelease(carrier);
        return;
    }
    NSString *payload = [self.payloadTextField.text stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.albumCapacityLimit = 0;
    self.albumCapacityAvailable = NO;
    [self qc_updatePayloadCount];
    NSError *error = nil;
    if (![self qc_validatePayload:payload width:600 height:600 error:&error]) {
        self.resultTextView.text = [NSString stringWithFormat:@"生成失败：%@",
                                    error.localizedDescription ?: @"请输入有效水印文本。"];
        [self qc_setSaveButtonEnabled:NO];
        return;
    }
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    BOOL multiLayer = self.multiLayerSwitch.isOn;
    BOOL usesBlind = multiLayer || (self.algorithmSegmentedControl.selectedSegmentIndex == 1);
    options.algorithm = usesBlind ? QCWatermarkAlgorithmBlindDWT : QCWatermarkAlgorithmDCTDifferential;
    options.downscaleRobust = usesBlind && !multiLayer && self.downscaleRobustSwitch.isOn;
    options.adaptiveStrength = !multiLayer && self.adaptiveStrengthSwitch.isOn;
    options.textureVisibility = usesBlind && !multiLayer && self.textureVisibilitySwitch.isOn;
    options.frameEcc = usesBlind && !multiLayer && self.frameEccSwitch.isOn;
    options.saturationHeadroom = usesBlind && !multiLayer && self.saturationHeadroomSwitch.isOn;
    options.highlightHeadroom = usesBlind && !multiLayer && self.highlightHeadroomSwitch.isOn;
    NSArray<QCWatermarkLayer *> *layers = multiLayer
        ? @[[QCWatermarkLayer layerWithPayload:payload algorithm:QCWatermarkAlgorithmDCTDifferential],
            [QCWatermarkLayer layerWithPayload:payload algorithm:QCWatermarkAlgorithmBlindDWT]]
        : nil;
    [self qc_setExtracting:YES];
    self.resultTextView.text = @"正在后台生成水印图，请稍候…";
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *generateError = nil;
        NSData *pngData = nil;
        if (multiLayer) {
            NSError *carrierError = nil;
            CGImageRef carrier = QCBlindWatermarkCreateBlankCarrierImage(600, 600, &carrierError);
            CGImageRef layered = NULL;
            if (carrier) {
                NSError *layerError = nil;
                layered = QCWatermarkEmbedLayers(carrier, layers, &layerError);
                CGImageRelease(carrier);
                if (!layered) {
                    generateError = layerError;
                }
            } else {
                generateError = carrierError;
            }
            if (layered) {
                NSError *encodeError = nil;
                pngData = QCBlindWatermarkEncodeImageData(layered, @"public.png", 1.0, &encodeError);
                CGImageRelease(layered);
                if (!pngData) {
                    generateError = encodeError;
                }
            }
        } else {
            pngData = QCWatermarkGeneratePNGData(payload, 0, 0, &options, &generateError);
        }
        UIImage *image = pngData ? [UIImage imageWithData:pngData] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf qc_setExtracting:NO];
            if (!pngData) {
                strongSelf.resultTextView.text = [NSString stringWithFormat:@"生成失败：%@",
                                                  generateError.localizedDescription ?: @"未知错误"];
                [strongSelf qc_setSaveButtonEnabled:NO];
                return;
            }
            if (!image) {
                strongSelf.resultTextView.text = @"生成失败：生成的 PNG 数据无法解析。";
                [strongSelf qc_setSaveButtonEnabled:NO];
                return;
            }
            strongSelf.generatedPNGData = pngData;
            strongSelf.generatedImage = image;
            [strongSelf qc_showPreviewImage:image];
            [strongSelf qc_setSaveButtonEnabled:YES];
            NSUInteger payloadBytes = [payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
            BOOL extended = usesBlind && !multiLayer && payloadBytes > (NSUInteger)QCWatermarkMaxPayloadBytes;
            NSString *algorithmName = multiLayer
                ? @"多层叠加（标准 DCT + 抗攻击盲水印）"
                : (usesBlind
                    ? (extended ? @"抗攻击盲水印·扩展自由水印" : QCWatermarkAlgorithmDisplayName(options.algorithm))
                    : QCWatermarkAlgorithmDisplayName(options.algorithm));
            NSUInteger limit = multiLayer
                ? (NSUInteger)QCWatermarkMaxPayloadBytes
                : (usesBlind ? QCWatermarkExtendedMaxPayloadBytes(0, 0) : (NSUInteger)QCWatermarkMaxPayloadBytes);
            NSString *robustNote = nil;
            if (multiLayer) {
                robustNote = @"同一张图同时包含标准 DCT 层与抗攻击盲水印层，提取时会分别返回两层结果。";
            } else if (usesBlind) {
                robustNote = extended
                    ? @"扩展自由水印容量更大（600×600 最多 600 字节），适合原尺寸图片提取；请保留原图尺寸并避免大幅缩放。"
                    : (options.downscaleRobust
                        ? @"已开启下采样鲁棒：0.5× 下采样后仍可提取；同时支持旋转、缩放、压缩、裁剪、遮挡等干扰。"
                        : @"抗攻击盲水印支持旋转、缩放、压缩、裁剪、遮挡等干扰后的提取。");
            } else {
                robustNote = @"标准 DCT 水印适合无损原图提取，请避免缩放或重压缩。";
            }
            strongSelf.resultTextView.text = [NSString stringWithFormat:
                                              @"已生成 600×600 水印图\n算法：%@\n隐藏文本：%@（%lu/%lu 字节）\n数据大小：%.1f KB\n可点击“相册提取”或“拍照提取”验证提取。\n%@",
                                              algorithmName, payload, (unsigned long)payloadBytes, (unsigned long)limit,
                                              (double)pngData.length / 1024.0, robustNote];
        });
    });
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

/// 按 UIImage 当前方向创建用于嵌入水印的载体 CGImage；像素数超过约 4800 万或单边超过 16384 时等比缩小，避免超大照片提取扩展水印耗时过长或超出载体支持范围。
/// @param image 相册选择的原始图片。
/// @param didDownscale 输出是否发生等比缩小；可为 NULL。
/// @return 返回可用于嵌入水印的 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
- (CGImageRef)qc_createCarrierCGImageFromImage:(UIImage *)image
                                  didDownscale:(BOOL * _Nullable)didDownscale CF_RETURNS_RETAINED {
    if (didDownscale) {
        *didDownscale = NO;
    }
    CGImageRef normalized = [self qc_createCGImageWithOrientation:image];
    if (!normalized) {
        return NULL;
    }
    const unsigned long long maxPixels = 48000000ULL;
    const unsigned long long maxSide = 16384ULL;
    size_t width = CGImageGetWidth(normalized);
    size_t height = CGImageGetHeight(normalized);
    if (width == 0 || height == 0) {
        return normalized;
    }
    BOOL withinPixels = (unsigned long long)width * (unsigned long long)height <= maxPixels;
    BOOL withinSide = width <= maxSide && height <= maxSide;
    if (withinPixels && withinSide) {
        return normalized;
    }
    double scale = withinPixels ? 1.0 : sqrt((double)maxPixels / ((double)width * (double)height));
    // 同时限制单边不超过 16384，避免超宽全景图未超像素上限但单边超限，导致容量被误判为 0。
    if ((double)width * scale > 16384.0) {
        scale = 16384.0 / (double)width;
    }
    if ((double)height * scale > 16384.0) {
        scale = 16384.0 / (double)height;
    }
    size_t targetWidth = MAX((size_t)128, (size_t)floor((double)width * scale));
    size_t targetHeight = MAX((size_t)128, (size_t)floor((double)height * scale));
    while ((unsigned long long)targetWidth * (unsigned long long)targetHeight > maxPixels && targetHeight > 128) {
        targetHeight--;
    }
    UIImage *source = [UIImage imageWithCGImage:normalized scale:1.0 orientation:UIImageOrientationUp];
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
                                         initWithSize:CGSizeMake((CGFloat)targetWidth, (CGFloat)targetHeight)
                                                format:format];
    UIImage *scaled = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
        (void)context;
        [source drawInRect:CGRectMake(0.0, 0.0, (CGFloat)targetWidth, (CGFloat)targetHeight)];
    }];
    CGImageRelease(normalized);
    if (!scaled.CGImage) {
        return NULL;
    }
    if (didDownscale) {
        *didDownscale = YES;
    }
    return CGImageRetain(scaled.CGImage);
}

/// 将输入文本的隐藏水印嵌入相册选择的图片，并在后台队列完成后更新预览与保存状态。
/// @param image 相册选择的载体图片；为 nil 时展示 loadError。
/// @param loadError 图片读取错误；可为 nil。
- (void)qc_beginAlbumGenerateWithImage:(nullable UIImage *)image loadError:(nullable NSError *)loadError {
    if (!image) {
        self.resultTextView.text = [NSString stringWithFormat:@"读取图片失败：%@",
                                    loadError.localizedDescription ?: @"未知错误"];
        return;
    }
    if (self.extracting) {
        return;
    }
    NSString *payload = [self.payloadTextField.text stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL didDownscale = NO;
    CGImageRef carrier = [self qc_createCarrierCGImageFromImage:image didDownscale:&didDownscale];
    if (!carrier) {
        self.resultTextView.text = @"生成失败：无法读取所选图片的像素数据。";
        return;
    }
    int width = (int)CGImageGetWidth(carrier);
    int height = (int)CGImageGetHeight(carrier);
    QCWatermarkPayloadKind payloadKind = (QCWatermarkPayloadKind)self.payloadKindSegmentedControl.selectedSegmentIndex;
    if (payloadKind != QCWatermarkPayloadKindText) {
        [self qc_showPreviewImage:image];
        [self qc_beginFreeEmbedWithCarrier:carrier width:width height:height
                               wantsPNGData:NO didDownscale:didDownscale];
        CGImageRelease(carrier);
        return;
    }
    // 先按实际图片尺寸刷新容量提示，即使文本超限也能让用户看到该图片真实可嵌入上限。
    self.albumCapacityLimit = QCWatermarkExtendedMaxPayloadBytes(width, height);
    self.albumCapacityAvailable = YES;
    [self qc_updatePayloadCount];
    NSError *error = nil;
    if (![self qc_validatePayload:payload width:width height:height error:&error]) {
        CGImageRelease(carrier);
        self.resultTextView.text = [NSString stringWithFormat:@"生成失败：%@",
                                    error.localizedDescription ?: @"请输入有效水印文本。"];
        return;
    }
    QCWatermarkOptions options = QCWatermarkOptionsDefault();
    BOOL multiLayer = self.multiLayerSwitch.isOn;
    BOOL usesBlind = multiLayer || (self.algorithmSegmentedControl.selectedSegmentIndex == 1);
    options.algorithm = usesBlind ? QCWatermarkAlgorithmBlindDWT : QCWatermarkAlgorithmDCTDifferential;
    options.downscaleRobust = usesBlind && !multiLayer && self.downscaleRobustSwitch.isOn;
    options.adaptiveStrength = !multiLayer && self.adaptiveStrengthSwitch.isOn;
    options.textureVisibility = usesBlind && !multiLayer && self.textureVisibilitySwitch.isOn;
    options.frameEcc = usesBlind && !multiLayer && self.frameEccSwitch.isOn;
    options.saturationHeadroom = usesBlind && !multiLayer && self.saturationHeadroomSwitch.isOn;
    options.highlightHeadroom = usesBlind && !multiLayer && self.highlightHeadroomSwitch.isOn;
    NSArray<QCWatermarkLayer *> *layers = multiLayer
        ? @[[QCWatermarkLayer layerWithPayload:payload algorithm:QCWatermarkAlgorithmDCTDifferential],
            [QCWatermarkLayer layerWithPayload:payload algorithm:QCWatermarkAlgorithmBlindDWT]]
        : nil;
    [self qc_showPreviewImage:image];
    [self qc_setExtracting:YES];
    self.resultTextView.text = [NSString stringWithFormat:@"正在将水印嵌入相册图片（%d×%d）...", width, height];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *embedError = nil;
        CGImageRef embedded = multiLayer
            ? QCWatermarkEmbedLayers(carrier, layers, &embedError)
            : QCWatermarkEmbedImage(carrier, payload, &options, &embedError);
        CGImageRelease(carrier);
        UIImage *outputImage = nil;
        if (embedded) {
            outputImage = [UIImage imageWithCGImage:embedded];
            CGImageRelease(embedded);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf qc_setExtracting:NO];
            if (!outputImage) {
                strongSelf.resultTextView.text = [NSString stringWithFormat:@"生成失败：%@",
                                                  embedError.localizedDescription ?: @"未知错误"];
                return;
            }
            NSUInteger payloadBytes = [payload lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
            BOOL extended = usesBlind && !multiLayer && payloadBytes > (NSUInteger)QCWatermarkMaxPayloadBytes;
            NSUInteger extendedLimit = QCWatermarkExtendedMaxPayloadBytes(width, height);
            NSUInteger limit = multiLayer
                ? (NSUInteger)QCWatermarkMaxPayloadBytes
                : (usesBlind ? extendedLimit : (NSUInteger)QCWatermarkMaxPayloadBytes);
            strongSelf.albumCapacityLimit = extendedLimit;
            strongSelf.albumCapacityAvailable = YES;
            [strongSelf qc_updatePayloadCount];
            strongSelf.generatedPNGData = nil;
            strongSelf.generatedImage = outputImage;
            [strongSelf qc_showPreviewImage:outputImage];
            [strongSelf qc_setSaveButtonEnabled:YES];
            NSString *algorithmName = multiLayer
                ? @"多层叠加（标准 DCT + 抗攻击盲水印）"
                : (usesBlind
                    ? (extended ? @"抗攻击盲水印·扩展自由水印" : QCWatermarkAlgorithmDisplayName(options.algorithm))
                    : QCWatermarkAlgorithmDisplayName(options.algorithm));
            NSString *resizeNote = didDownscale
                ? [NSString stringWithFormat:@"原图超过约 4800 万像素或单边超过 16384 像素，已等比缩放为 %d×%d 以保证提取速度与成功率。\n", width, height]
                : @"";
            NSString *robustNote = nil;
            if (multiLayer) {
                robustNote = @"同一张图同时包含标准 DCT 层与抗攻击盲水印层，提取时会分别返回两层结果。";
            } else if (usesBlind) {
                robustNote = extended
                    ? @"扩展自由水印容量随图片尺寸增大，适合原尺寸图片提取；请保留原图尺寸并避免大幅缩放。"
                    : (options.downscaleRobust
                        ? @"已开启下采样鲁棒：0.5× 下采样后仍可提取；同时支持旋转、缩放、压缩、裁剪、遮挡等干扰。"
                        : @"抗攻击盲水印支持旋转、缩放、压缩、裁剪、遮挡等干扰后的提取。");
            } else {
                robustNote = @"标准 DCT 水印适合无损原图提取，请避免缩放或重压缩。";
            }
            strongSelf.resultTextView.text = [NSString stringWithFormat:
                                              @"已将水印嵌入相册图片\n输出尺寸：%d×%d\n算法：%@\n隐藏文本：%@（%lu/%lu 字节）\n%@可点击“相册提取”或“拍照提取”验证提取。\n%@",
                                              width, height, algorithmName, payload,
                                              (unsigned long)payloadBytes, (unsigned long)limit,
                                              resizeNote, robustNote];
        });
    });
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
    [self qc_clearExtractedResult];
    QCWatermarkExtractKind extractKind = (QCWatermarkExtractKind)self.extractKindSegmentedControl.selectedSegmentIndex;
    if (extractKind != QCWatermarkExtractKindFramed) {
        NSInteger freeWidth = 0;
        NSInteger freeHeight = 0;
        NSUInteger freeBits = 0;
        if (extractKind == QCWatermarkExtractKindFreeImage) {
            if (!QCWatermarkParseSizeString(self.freeExtractParamField.text, &freeWidth, &freeHeight)) {
                self.resultTextView.text = @"提取失败：请输入正确的水印宽高（例如 16x16），且宽高均需在 1..16384 之间。";
                return;
            }
            freeBits = (NSUInteger)freeWidth * (NSUInteger)freeHeight;
        } else {
            if (!QCWatermarkParseBitCountString(self.freeExtractParamField.text, &freeBits)) {
                self.resultTextView.text = @"提取失败：请输入正确的 bitCount（大于 0 的整数，通常为二进制字节数 × 8）。";
                return;
            }
        }
        CGImageRef freeCG = [self qc_createCGImageWithOrientation:image];
        if (!freeCG) {
            self.resultTextView.text = @"提取失败：无法读取所选图片的像素数据。";
            if (self.completion) {
                self.completion(nil);
            }
            return;
        }
        [self qc_showPreviewImage:image];
        [self qc_setExtracting:YES];
        self.resultTextView.text = (extractKind == QCWatermarkExtractKindFreeImage)
            ? [NSString stringWithFormat:@"正在提取自由水印图片（%ld×%ld）...", (long)freeWidth, (long)freeHeight]
            : [NSString stringWithFormat:@"正在提取自由水印二进制数据（bitCount=%lu）...", (unsigned long)freeBits];
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            QCBlindWatermarkOptions opts = QCBlindWatermarkOptionsDefault();
            NSError *freeError = nil;
            if (extractKind == QCWatermarkExtractKindFreeImage) {
                CGImageRef wmCG = QCBlindWatermarkExtractWatermarkImage(freeCG, freeWidth, freeHeight,
                                                                         &opts, &freeError);
                CGImageRelease(freeCG);
                UIImage *wmImage = nil;
                if (wmCG) {
                    wmImage = [UIImage imageWithCGImage:wmCG];
                    CGImageRelease(wmCG);
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) strongSelf = weakSelf;
                    if (!strongSelf) {
                        return;
                    }
                    [strongSelf qc_setExtracting:NO];
                    if (!wmImage) {
                        strongSelf.resultTextView.text = [NSString stringWithFormat:@"提取失败：%@",
                            freeError.localizedDescription ?: @"未检测到有效自由水印图片。"];
                        return;
                    }
                    strongSelf.extractedFreeWatermarkImage = wmImage;
                    strongSelf.extractedFreeBinaryData = nil;
                    [strongSelf qc_showPreviewImage:wmImage];
                    [strongSelf qc_syncExportButton];
                    [strongSelf.view setNeedsLayout];
                    strongSelf.resultTextView.text = [NSString stringWithFormat:
                        @"自由水印提取成功（水印图片）\n水印尺寸：%ld×%ld\n嵌入比特数：%lu\n算法：DWT-DCT-SVD（blind_watermark 兼容）\n可点击“导出提取结果（水印图片）”保存到相册或文件；下方预览为还原出的灰度水印图。\n自由水印无帧头，必须使用与嵌入时相同的宽高及 d1/d2/密码等选项。",
                        (long)freeWidth, (long)freeHeight, (unsigned long)freeBits];
                });
            } else {
                QCBlindWatermarkRawResult *raw = QCBlindWatermarkExtractRawResult(freeCG, freeBits,
                                                                                  &opts, &freeError);
                CGImageRelease(freeCG);
                NSData *bytes = raw.byteData;
                double confidence = raw.confidence;
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) strongSelf = weakSelf;
                    if (!strongSelf) {
                        return;
                    }
                    [strongSelf qc_setExtracting:NO];
                    if (!raw || !bytes) {
                        strongSelf.resultTextView.text = [NSString stringWithFormat:@"提取失败：%@",
                            freeError.localizedDescription ?: @"未检测到有效自由水印二进制数据。"];
                        return;
                    }
                    strongSelf.extractedFreeBinaryData = bytes;
                    strongSelf.extractedFreeWatermarkImage = nil;
                    [strongSelf qc_syncExportButton];
                    [strongSelf.view setNeedsLayout];
                    NSMutableString *hexPreview = [NSMutableString string];
                    NSUInteger maxBytes = MIN(bytes.length, (NSUInteger)128);
                    const uint8_t *bytesPtr = bytes.bytes;
                    for (NSUInteger i = 0; i < maxBytes; i++) {
                        [hexPreview appendFormat:@"%02x", bytesPtr[i]];
                    }
                    if (bytes.length > maxBytes) {
                        [hexPreview appendString:@"..."];
                    }
                    strongSelf.resultTextView.text = [NSString stringWithFormat:
                        @"自由水印提取成功（二进制数据）\n字节数：%lu 字节（bitCount=%lu）\n置信度：%.2f\nHEX（前 128 字节）：%@\n可点击“导出提取结果（二进制文件）”保存到文件（.bin）；提取提供的是按 bitCount 判决出的原始字节。\n自由水印无帧头，必须使用与嵌入时相同的 bitCount 及 d1/d2/密码等选项。",
                        (unsigned long)bytes.length, (unsigned long)freeBits, confidence, hexPreview];
                });
            }
        });
        return;
    }
    [self qc_showPreviewImage:image];
    [self qc_setExtracting:YES];
    self.resultTextView.text = @"正在提取隐藏水印...";
    CGImageRef cgImage = [self qc_createCGImageWithOrientation:image];
    BOOL allowsGeometryRecovery = self.automaticallyRecoversScaleAndRotation;
    NSTimeInterval timeout = self.geometryRecoveryTimeout > 0.0 ? self.geometryRecoveryTimeout : 10.0;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *layerError = nil;
        NSError *geometryError = nil;
        NSArray<QCWatermarkResult *> *hitLayers = nil;
        BOOL restoredByGeometry = NO;
        if (cgImage) {
            // 多层叠加提取：一次返回命中的标准 DCT 层与抗攻击盲水印层（DCT 在前）；单层图只返回一层。
            hitLayers = QCWatermarkExtractLayers(cgImage, &layerError);
            if (hitLayers.count == 0 && allowsGeometryRecovery) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) strongSelf = weakSelf;
                    if (strongSelf && strongSelf.extracting) {
                        strongSelf.resultTextView.text = [NSString stringWithFormat:
                            @"直接提取未命中，正在执行几何搜索（±0.5°~±5° 旋转回正与裁剪/留白自动恢复，最长 %.0f 秒）...", timeout];
                    }
                });
                QCWatermarkResult *geometryHit = QCWatermarkExtractWithGeometrySearch(cgImage, timeout, &geometryError);
                if (geometryHit) {
                    hitLayers = @[geometryHit];
                    restoredByGeometry = YES;
                }
            }
            CGImageRelease(cgImage);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf qc_setExtracting:NO];
            if (hitLayers.count == 0) {
                NSString *directMessage = layerError.localizedDescription ?: @"未检测到有效水印。";
                if (geometryError) {
                    strongSelf.resultTextView.text = [NSString stringWithFormat:
                                                      @"提取失败：直接提取：%@\n几何搜索：%@",
                                                      directMessage,
                                                      geometryError.localizedDescription ?: @"未检测到有效水印。"];
                } else {
                    strongSelf.resultTextView.text = [NSString stringWithFormat:@"提取失败：%@", directMessage];
                }
                if (strongSelf.completion) {
                    strongSelf.completion(nil);
                }
                return;
            }
            NSMutableString *summary = [NSMutableString string];
            if (restoredByGeometry) {
                [summary appendString:@"提取成功（几何搜索恢复：旋转回正 / 裁剪留白自动恢复）"];
            } else if (hitLayers.count > 1) {
                [summary appendFormat:@"提取成功（多层叠加，共检测到 %lu 层）", (unsigned long)hitLayers.count];
            } else {
                [summary appendString:@"提取成功"];
            }
            if (hitLayers.count > 1) {
                NSUInteger index = 1;
                for (QCWatermarkResult *layer in hitLayers) {
                    [summary appendFormat:@"\n\n第 %lu 层\n水印文本：%@\n算法：%@\n帧比特：%lu bit\n置信度：%.2f\n参与分块：%lu",
                     (unsigned long)index++,
                     layer.text,
                     [strongSelf qc_displayAlgorithmNameForResult:layer],
                     (unsigned long)layer.frameBits,
                     layer.confidence,
                     (unsigned long)layer.blockCount];
                }
            } else {
                QCWatermarkResult *hit = hitLayers.firstObject;
                [summary appendFormat:@"\n水印文本：%@\n算法：%@\n帧比特：%lu bit\n置信度：%.2f\n参与分块：%lu",
                 hit.text,
                 [strongSelf qc_displayAlgorithmNameForResult:hit],
                 (unsigned long)hit.frameBits,
                 hit.confidence,
                 (unsigned long)hit.blockCount];
            }
            strongSelf.resultTextView.text = summary;
            if (strongSelf.completion) {
                strongSelf.completion(hitLayers.firstObject);
            }
        });
    });
}

/// 返回水印结果对应的展示算法名（扩展自由水印单独标注）。
/// @param result 水印结果。
/// @return 展示名称。
- (NSString *)qc_displayAlgorithmNameForResult:(QCWatermarkResult *)result {
    if (result.algorithm == QCWatermarkAlgorithmBlindDWT && result.extended) {
        return @"抗攻击盲水印·扩展自由水印";
    }
    return QCWatermarkAlgorithmDisplayName(result.algorithm);
}

/// 导出最近一次提取出的自由水印结果：图片支持保存到相册/文件，二进制数据保存为 .bin 文件。
- (void)qc_exportExtractedResult {
    if (self.extracting) {
        return;
    }
    if (!self.extractedFreeWatermarkImage && !self.extractedFreeBinaryData) {
        self.resultTextView.text = @"尚无自由水印提取结果可导出，请先完成自由水印提取。";
        return;
    }
    NSMutableArray *items = [NSMutableArray array];
    if (self.extractedFreeWatermarkImage) {
        CGImageRef cg = [self qc_createCGImageWithOrientation:self.extractedFreeWatermarkImage];
        NSError *encodeError = nil;
        NSData *pngData = cg ? QCBlindWatermarkEncodeImageData(cg, @"public.png", 1.0, &encodeError) : nil;
        if (cg) {
            CGImageRelease(cg);
        }
        if (!pngData) {
            self.resultTextView.text = [NSString stringWithFormat:@"导出失败：%@",
                                        encodeError.localizedDescription ?: @"无法编码水印图片"];
            return;
        }
        NSURL *url = [NSURL fileURLWithPath:
                      [NSTemporaryDirectory() stringByAppendingPathComponent:@"qcore_watermark_restored.png"]];
        if (![pngData writeToURL:url atomically:YES]) {
            self.resultTextView.text = @"导出失败：无法写入临时文件。";
            return;
        }
        // 同时提供 UIImage（保存到相册）与文件 URL（保存到 Files），由系统分享面板按用户选择处理。
        [items addObject:self.extractedFreeWatermarkImage];
        [items addObject:url];
    } else {
        NSURL *url = [NSURL fileURLWithPath:
                      [NSTemporaryDirectory() stringByAppendingPathComponent:@"qcore_watermark_restored.bin"]];
        if (![self.extractedFreeBinaryData writeToURL:url atomically:YES]) {
            self.resultTextView.text = @"导出失败：无法写入临时文件。";
            return;
        }
        [items addObject:url];
    }
    UIActivityViewController *activity =
        [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    UIPopoverPresentationController *popover = activity.popoverPresentationController;
    if (popover) {
        popover.sourceView = self.exportResultButton;
        popover.sourceRect = self.exportResultButton.bounds;
    }
    [self presentViewController:activity animated:YES completion:nil];
}

#pragma mark - PHPickerViewControllerDelegate

/// 相册选图完成回调。
/// @param picker 选择器。
/// @param results 选中结果。
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    QCWatermarkPickerPurpose purpose = self.pickerPurpose;
    self.pickerPurpose = QCWatermarkPickerPurposeExtract;
    [picker dismissViewControllerAnimated:YES completion:nil];
    if (results.count == 0) {
        return;
    }
    PHPickerResult *result = results.firstObject;
    if (![result.itemProvider canLoadObjectOfClass:[UIImage class]]) {
        self.resultTextView.text = @"所选文件不是可用图片。";
        return;
    }
    if (purpose == QCWatermarkPickerPurposeWatermarkImage) {
        self.resultTextView.text = @"正在读取所选水印图片...";
    } else if (purpose == QCWatermarkPickerPurposeCarrierGeneration) {
        self.resultTextView.text = @"正在读取所选载体图片...";
    } else {
        self.resultTextView.text = @"正在提取隐藏水印...";
    }
    __weak typeof(self) weakSelf = self;
    [result.itemProvider loadObjectOfClass:[UIImage class]
                         completionHandler:^(__kindof id<NSItemProviderReading> _Nullable object, NSError * _Nullable error) {
        UIImage *image = [object isKindOfClass:[UIImage class]] ? (UIImage *)object : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (purpose == QCWatermarkPickerPurposeWatermarkImage) {
                if (!image) {
                    strongSelf.resultTextView.text = [NSString stringWithFormat:@"读取水印图片失败：%@",
                        error.localizedDescription ?: @"未知错误"];
                    return;
                }
                strongSelf.pickedWatermarkImage = image;
                [strongSelf qc_showPreviewImage:image];
                [strongSelf qc_updatePayloadCount];
                [strongSelf.view setNeedsLayout];
                CGSize wmSize = [strongSelf qc_pixelSizeForImage:image];
                unsigned long long bits = (unsigned long long)wmSize.width * (unsigned long long)wmSize.height;
                strongSelf.resultTextView.text = [NSString stringWithFormat:
                    @"已选择水印图片：%lu×%lu（%llu 比特）\n默认 600×600 载体最多可嵌入 %lu 比特；点击“生成默认水印图”或“相册选图生成”嵌入。",
                    (unsigned long)wmSize.width, (unsigned long)wmSize.height, bits,
                    (unsigned long)QCWatermarkFreeCapacityBits(600u, 600u)];
            } else if (purpose == QCWatermarkPickerPurposeCarrierGeneration) {
                [strongSelf qc_beginAlbumGenerateWithImage:image loadError:error];
            } else {
                [strongSelf qc_beginExtractWithImage:image loadError:error];
            }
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

/// 固定在页面顶部的导航栏容器，覆盖安全区并承载标题与返回按钮。
/// @return 导航栏视图。
- (UIView *)headerBarView {
    if (!_headerBarView) {
        _headerBarView = [[UIView alloc] init];
        _headerBarView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    }
    return _headerBarView;
}

/// 页面外层垂直滚动视图，内容超出屏幕或键盘遮挡时可上下滚动查看。
/// @return 滚动视图。
- (UIScrollView *)scrollView {
    if (!_scrollView) {
        _scrollView = [[UIScrollView alloc] init];
        _scrollView.backgroundColor = [UIColor clearColor];
        _scrollView.alwaysBounceVertical = YES;
        _scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
        _scrollView.showsVerticalScrollIndicator = YES;
        _scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    }
    return _scrollView;
}

/// 滚动视图内容容器，承载页面全部控件。
/// @return 内容容器视图。
- (UIView *)contentView {
    if (!_contentView) {
        _contentView = [[UIView alloc] init];
        _contentView.backgroundColor = [UIColor clearColor];
    }
    return _contentView;
}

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

/// 算法分段切换时刷新输入文本字节上限、计数提示与高级选项可用状态。
- (void)qc_algorithmSelectionChanged {
    [self qc_syncOptionControls];
    [self qc_updatePayloadCount];
}

/// 多层叠加开关切换：同步属性、高级选项状态与文本上限。
- (void)qc_multiLayerSwitchChanged {
    _multiLayerEnabled = self.multiLayerSwitch.isOn;
    [self qc_syncOptionControls];
    [self qc_updatePayloadCount];
}

/// 下采样鲁棒开关切换：同步属性。
- (void)qc_downscaleRobustSwitchChanged {
    _downscaleRobustEnabled = self.downscaleRobustSwitch.isOn;
    [self qc_syncOptionControls];
}

/// 设置是否启用多层叠加并同步到已加载的开关。
/// @param multiLayerEnabled 是否启用多层叠加。
- (void)setMultiLayerEnabled:(BOOL)multiLayerEnabled {
    _multiLayerEnabled = multiLayerEnabled;
    if (self.isViewLoaded) {
        self.multiLayerSwitch.on = multiLayerEnabled;
        [self qc_syncOptionControls];
        [self qc_updatePayloadCount];
    }
}

/// 设置是否启用下采样鲁棒并同步到已加载的开关。
/// @param downscaleRobustEnabled 是否启用下采样鲁棒。
- (void)setDownscaleRobustEnabled:(BOOL)downscaleRobustEnabled {
    _downscaleRobustEnabled = downscaleRobustEnabled;
    if (self.isViewLoaded) {
        self.downscaleRobustSwitch.on = downscaleRobustEnabled;
        [self qc_syncOptionControls];
    }
}

/// 设置默认算法并同步到已加载的分段控件。
/// @param defaultAlgorithm 默认水印算法。
- (void)setDefaultAlgorithm:(QCWatermarkAlgorithm)defaultAlgorithm {
    _defaultAlgorithm = defaultAlgorithm;
    if (self.isViewLoaded) {
        self.algorithmSegmentedControl.selectedSegmentIndex = (defaultAlgorithm == QCWatermarkAlgorithmBlindDWT) ? 1 : 0;
    }
}

/// 多层叠加开关标签，按需创建。
/// @return 开关标签。
- (UILabel *)multiLayerLabel {
    if (!_multiLayerLabel) {
        _multiLayerLabel = [[UILabel alloc] init];
        _multiLayerLabel.font = [UIFont systemFontOfSize:14.0];
        _multiLayerLabel.textColor = [UIColor labelColor];
        _multiLayerLabel.textAlignment = NSTextAlignmentLeft;
        _multiLayerLabel.adjustsFontSizeToFitWidth = YES;
        _multiLayerLabel.minimumScaleFactor = 0.8;
        _multiLayerLabel.text = @"多层叠加（标准 DCT + 盲水印层）";
    }
    return _multiLayerLabel;
}

/// 多层叠加开关，按需创建并绑定切换事件。
/// @return 开关。
- (UISwitch *)multiLayerSwitch {
    if (!_multiLayerSwitch) {
        _multiLayerSwitch = [[UISwitch alloc] init];
        _multiLayerSwitch.on = self.multiLayerEnabled;
        _multiLayerSwitch.accessibilityIdentifier = @"qcWatermarkMultiLayerSwitch";
        _multiLayerSwitch.accessibilityLabel = @"多层叠加";
        [_multiLayerSwitch addTarget:self
                              action:@selector(qc_multiLayerSwitchChanged)
                    forControlEvents:UIControlEventValueChanged];
    }
    return _multiLayerSwitch;
}

/// 下采样鲁棒开关标签，按需创建。
/// @return 开关标签。
- (UILabel *)downscaleRobustLabel {
    if (!_downscaleRobustLabel) {
        _downscaleRobustLabel = [[UILabel alloc] init];
        _downscaleRobustLabel.font = [UIFont systemFontOfSize:14.0];
        _downscaleRobustLabel.textColor = [UIColor labelColor];
        _downscaleRobustLabel.textAlignment = NSTextAlignmentLeft;
        _downscaleRobustLabel.adjustsFontSizeToFitWidth = YES;
        _downscaleRobustLabel.minimumScaleFactor = 0.8;
        _downscaleRobustLabel.text = @"下采样鲁棒（0.5× 下采样仍可提取）";
    }
    return _downscaleRobustLabel;
}

/// 下采样鲁棒开关，按需创建并绑定切换事件。
/// @return 开关。
- (UISwitch *)downscaleRobustSwitch {
    if (!_downscaleRobustSwitch) {
        _downscaleRobustSwitch = [[UISwitch alloc] init];
        _downscaleRobustSwitch.on = self.downscaleRobustEnabled;
        _downscaleRobustSwitch.accessibilityIdentifier = @"qcWatermarkDownscaleRobustSwitch";
        _downscaleRobustSwitch.accessibilityLabel = @"下采样鲁棒";
        [_downscaleRobustSwitch addTarget:self
                                   action:@selector(qc_downscaleRobustSwitchChanged)
                         forControlEvents:UIControlEventValueChanged];
    }
    return _downscaleRobustSwitch;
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
        _generateButton = [self qc_makeButtonWithTitle:@"生成默认水印图" primary:NO];
        [_generateButton addTarget:self action:@selector(qc_generateWatermarkImage) forControlEvents:UIControlEventTouchUpInside];
    }
    return _generateButton;
}

/// 相册选图生成水印按钮，按需创建并绑定选图事件。
/// @return 相册选图生成按钮。
- (UIButton *)albumGenerateButton {
    if (!_albumGenerateButton) {
        _albumGenerateButton = [self qc_makeButtonWithTitle:@"相册选图生成" primary:NO];
        [_albumGenerateButton addTarget:self action:@selector(qc_openAlbumPickerForGeneration) forControlEvents:UIControlEventTouchUpInside];
    }
    return _albumGenerateButton;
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


/// 水印载荷类型分段控件：文本 / 水印图片 / 二进制文件。
/// @return 分段控件。
- (UISegmentedControl *)payloadKindSegmentedControl {
    if (!_payloadKindSegmentedControl) {
        _payloadKindSegmentedControl = [[UISegmentedControl alloc] initWithItems:@[@"文本", @"水印图片", @"二进制文件"]];
        _payloadKindSegmentedControl.selectedSegmentIndex = QCWatermarkPayloadKindText;
        _payloadKindSegmentedControl.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _payloadKindSegmentedControl.layer.cornerRadius = 10.0;
        _payloadKindSegmentedControl.layer.masksToBounds = YES;
        _payloadKindSegmentedControl.accessibilityIdentifier = @"qcWatermarkPayloadKindControl";
        _payloadKindSegmentedControl.accessibilityLabel = @"水印载荷类型";
        [_payloadKindSegmentedControl addTarget:self
                                         action:@selector(qc_payloadKindChanged)
                               forControlEvents:UIControlEventValueChanged];
    }
    return _payloadKindSegmentedControl;
}

/// 选择水印图片或二进制文件的按钮。
/// @return 按钮。
- (UIButton *)pickAssetButton {
    if (!_pickAssetButton) {
        _pickAssetButton = [self qc_makeButtonWithTitle:@"选择水印图片（相册）" primary:NO];
        _pickAssetButton.accessibilityIdentifier = @"qcWatermarkPickAssetButton";
        [_pickAssetButton addTarget:self
                             action:@selector(qc_openAssetPicker)
                   forControlEvents:UIControlEventTouchUpInside];
    }
    return _pickAssetButton;
}

/// 已选水印图片 / 二进制文件信息与容量提示标签。
/// @return 标签。
- (UILabel *)assetInfoLabel {
    if (!_assetInfoLabel) {
        _assetInfoLabel = [[UILabel alloc] init];
        _assetInfoLabel.font = [UIFont systemFontOfSize:13.0];
        _assetInfoLabel.textColor = [UIColor secondaryLabelColor];
        _assetInfoLabel.textAlignment = NSTextAlignmentLeft;
        _assetInfoLabel.numberOfLines = 0;
    }
    return _assetInfoLabel;
}

/// 提取方式分段控件：固定帧 / 自由水印图片 / 自由水印二进制。
/// @return 分段控件。
- (UISegmentedControl *)extractKindSegmentedControl {
    if (!_extractKindSegmentedControl) {
        _extractKindSegmentedControl = [[UISegmentedControl alloc] initWithItems:@[@"固定帧", @"水印图片", @"二进制"]];
        _extractKindSegmentedControl.selectedSegmentIndex = QCWatermarkExtractKindFramed;
        _extractKindSegmentedControl.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _extractKindSegmentedControl.layer.cornerRadius = 10.0;
        _extractKindSegmentedControl.layer.masksToBounds = YES;
        _extractKindSegmentedControl.accessibilityIdentifier = @"qcWatermarkExtractKindControl";
        _extractKindSegmentedControl.accessibilityLabel = @"提取方式";
        [_extractKindSegmentedControl addTarget:self
                                          action:@selector(qc_extractKindChanged)
                                forControlEvents:UIControlEventValueChanged];
    }
    return _extractKindSegmentedControl;
}

/// 自由水印提取参数输入框（水印宽x高或 bitCount）。
/// @return 输入框。
- (UITextField *)freeExtractParamField {
    if (!_freeExtractParamField) {
        _freeExtractParamField = [[UITextField alloc] init];
        _freeExtractParamField.borderStyle = UITextBorderStyleNone;
        _freeExtractParamField.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _freeExtractParamField.layer.cornerRadius = 12.0;
        _freeExtractParamField.layer.masksToBounds = YES;
        _freeExtractParamField.font = [UIFont systemFontOfSize:15.0];
        _freeExtractParamField.textColor = [UIColor labelColor];
        _freeExtractParamField.placeholder = @"水印宽x高，例如 16x16";
        _freeExtractParamField.clearButtonMode = UITextFieldViewModeWhileEditing;
        _freeExtractParamField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _freeExtractParamField.autocorrectionType = UITextAutocorrectionTypeNo;
        _freeExtractParamField.returnKeyType = UIReturnKeyDone;
        _freeExtractParamField.leftView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 12.0, 44.0)];
        _freeExtractParamField.leftViewMode = UITextFieldViewModeAlways;
        _freeExtractParamField.rightView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 12.0, 44.0)];
        _freeExtractParamField.rightViewMode = UITextFieldViewModeAlways;
        _freeExtractParamField.accessibilityIdentifier = @"qcWatermarkFreeExtractParamField";
    }
    return _freeExtractParamField;
}

/// 导出自由水印提取结果（图片 / 二进制文件）按钮。
/// @return 按钮。
- (UIButton *)exportResultButton {
    if (!_exportResultButton) {
        _exportResultButton = [self qc_makeButtonWithTitle:@"导出提取结果" primary:NO];
        _exportResultButton.hidden = YES;
        _exportResultButton.accessibilityIdentifier = @"qcWatermarkExportResultButton";
        [_exportResultButton addTarget:self
                                action:@selector(qc_exportExtractedResult)
                      forControlEvents:UIControlEventTouchUpInside];
    }
    return _exportResultButton;
}

#pragma mark - 高级选项控件

- (UISwitch *)adaptiveStrengthSwitch {
    if (!_adaptiveStrengthSwitch) {
        _adaptiveStrengthSwitch = [[UISwitch alloc] init];
        _adaptiveStrengthSwitch.accessibilityIdentifier = @"qcWatermarkAdaptiveStrengthSwitch";
        _adaptiveStrengthSwitch.accessibilityLabel = @"自适应强度";
    }
    return _adaptiveStrengthSwitch;
}

- (UISwitch *)textureVisibilitySwitch {
    if (!_textureVisibilitySwitch) {
        _textureVisibilitySwitch = [[UISwitch alloc] init];
        _textureVisibilitySwitch.accessibilityIdentifier = @"qcWatermarkTextureVisibilitySwitch";
        _textureVisibilitySwitch.accessibilityLabel = @"纹理区可见性优化";
    }
    return _textureVisibilitySwitch;
}

- (UISwitch *)frameEccSwitch {
    if (!_frameEccSwitch) {
        _frameEccSwitch = [[UISwitch alloc] init];
        _frameEccSwitch.accessibilityIdentifier = @"qcWatermarkFrameEccSwitch";
        _frameEccSwitch.accessibilityLabel = @"帧纠错";
    }
    return _frameEccSwitch;
}

- (UISwitch *)saturationHeadroomSwitch {
    if (!_saturationHeadroomSwitch) {
        _saturationHeadroomSwitch = [[UISwitch alloc] init];
        _saturationHeadroomSwitch.accessibilityIdentifier = @"qcWatermarkSaturationHeadroomSwitch";
        _saturationHeadroomSwitch.accessibilityLabel = @"饱和余量保护";
    }
    return _saturationHeadroomSwitch;
}

- (UISwitch *)highlightHeadroomSwitch {
    if (!_highlightHeadroomSwitch) {
        _highlightHeadroomSwitch = [[UISwitch alloc] init];
        _highlightHeadroomSwitch.accessibilityIdentifier = @"qcWatermarkHighlightHeadroomSwitch";
        _highlightHeadroomSwitch.accessibilityLabel = @"高光余量保护";
    }
    return _highlightHeadroomSwitch;
}

/// 创建高级开关标签。
/// @param text 标签文字。
/// @return 标签。
- (UILabel *)qc_makeAdvancedOptionLabel:(NSString *)text {
    UILabel *label = [[UILabel alloc] init];
    label.font = [UIFont systemFontOfSize:14.0];
    label.textColor = [UIColor labelColor];
    label.textAlignment = NSTextAlignmentLeft;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.8;
    label.text = text;
    return label;
}

- (UILabel *)adaptiveStrengthLabel {
    if (!_adaptiveStrengthLabel) {
        _adaptiveStrengthLabel = [self qc_makeAdvancedOptionLabel:@"自适应强度（按块细节调整嵌入强度）"];
    }
    return _adaptiveStrengthLabel;
}

- (UILabel *)textureVisibilityLabel {
    if (!_textureVisibilityLabel) {
        _textureVisibilityLabel = [self qc_makeAdvancedOptionLabel:@"纹理区可见性优化"];
    }
    return _textureVisibilityLabel;
}

- (UILabel *)frameEccLabel {
    if (!_frameEccLabel) {
        _frameEccLabel = [self qc_makeAdvancedOptionLabel:@"帧纠错（固定帧≤44 字节）"];
    }
    return _frameEccLabel;
}

- (UILabel *)saturationHeadroomLabel {
    if (!_saturationHeadroomLabel) {
        _saturationHeadroomLabel = [self qc_makeAdvancedOptionLabel:@"饱和余量保护"];
    }
    return _saturationHeadroomLabel;
}

- (UILabel *)highlightHeadroomLabel {
    if (!_highlightHeadroomLabel) {
        _highlightHeadroomLabel = [self qc_makeAdvancedOptionLabel:@"高光余量保护"];
    }
    return _highlightHeadroomLabel;
}

@end