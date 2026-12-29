//
//  GenerateCodeViewController.m
//  QcoreScanKitDemo
//
//  纯 Frame 手动布局，复用 QcoreScanKit 的 QR / OneD / TwoD 图片生成 API，
//  生成结果可预览并通过 Photos 框架写入系统相册。
//

#import "GenerateCodeViewController.h"
#import "QCDemoLayout.h"
#import "QCDemoGenerateSupport.h"
#import "QCQRCodeStyleEditorViewController.h"
#import <Photos/Photos.h>
#import <PhotosUI/PhotosUI.h>
#import <QcoreScanKit/QcoreScanKit.h>

@interface GenerateCodeViewController () <UITextViewDelegate, PHPickerViewControllerDelegate>

/// 页面滚动容器，避免键盘弹出或小屏时底部按钮被遮挡。
@property (nonatomic, strong) UIScrollView *contentScrollView;
/// 分组标题：自定义内容。
@property (nonatomic, strong) UILabel *inputSectionLabel;
/// 输入内容卡片。
@property (nonatomic, strong) UIView *inputCardView;
/// 自定义内容输入框。
@property (nonatomic, strong) UITextView *inputTextView;
/// 恢复当前码类默认示例并重新生成预览的快捷按钮。
@property (nonatomic, strong) UIButton *exampleButton;
/// 输入框占位文案，随码类切换展示对应示例。
@property (nonatomic, strong) UILabel *inputPlaceholderLabel;
/// 分组标题：码类。
@property (nonatomic, strong) UILabel *typeSectionLabel;
/// 码类横向滚动容器。
@property (nonatomic, strong) UIScrollView *typeScrollView;
/// 码类选择按钮列表。
@property (nonatomic, strong) NSArray<UIButton *> *typeButtons;
/// 当前码类输入规则提示。
@property (nonatomic, strong) UILabel *typeHintLabel;
/// 分组标题：预览。
@property (nonatomic, strong) UILabel *previewSectionLabel;
/// 预览卡片容器，固定白底以符合条码识读对比度习惯。
@property (nonatomic, strong) UIView *previewCardView;
/// 生成结果预览图。
@property (nonatomic, strong) UIImageView *previewImageView;
/// 无预览时的占位提示。
@property (nonatomic, strong) UILabel *previewPlaceholderLabel;
/// QR 生成选项卡片：仅选中 QR Code 时显示，包含纠错等级与图片尺寸。
@property (nonatomic, strong) UIView *qrOptionsCardView;
/// 纠错等级标签。
@property (nonatomic, strong) UILabel *ecLevelLabel;
/// 纠错等级分段控件：L / M / Q / H。
@property (nonatomic, strong) UISegmentedControl *ecLevelControl;
/// 图片尺寸标签。
@property (nonatomic, strong) UILabel *pixelSizeLabel;
/// 图片尺寸分段控件：300 / 600 / 1000 / 1500 / 2000 像素。
@property (nonatomic, strong) UISegmentedControl *pixelSizeControl;
/// 掩码标签。
@property (nonatomic, strong) UILabel *maskLabel;
/// 掩码分段控件：自动 / 0–7。
@property (nonatomic, strong) UISegmentedControl *maskControl;
/// 自动提升纠错标签。
@property (nonatomic, strong) UILabel *boostLabel;
/// 自动提升纠错开关。
@property (nonatomic, strong) UISwitch *boostSwitch;
/// 样式模板标签。
@property (nonatomic, strong) UILabel *qrStyleLabel;
/// 样式模板横向滚动容器：8 套新预设 + 5 套旧版花式样式。
@property (nonatomic, strong) UIScrollView *qrPresetScrollView;
/// 样式模板按钮列表。
@property (nonatomic, strong) NSArray<UIButton *> *qrPresetButtons;
/// 当前样式摘要说明。
@property (nonatomic, strong) UILabel *qrStyleHintLabel;
/// 打开完整二维码样式编辑器的按钮。
@property (nonatomic, strong) UIButton *qrEditStyleButton;
/// 当前可配置二维码样式。
@property (nonatomic, assign) QCQRCodeStyle qrCodeStyle;
/// 当前旧版花式样式（QCQRImageStyleClassic 表示使用新的可配置样式）。
@property (nonatomic, assign) QCQRImageStyle selectedLegacyStyle;
/// 当前选中的新预设 key；自定义时为 nil。
@property (nonatomic, copy, nullable) NSString *activeQRPresetKey;
/// 二维码四周静区宽度（模块数）。
@property (nonatomic, assign) NSInteger qrQuietZone;
/// 二维码强制版本；0 表示自动。
@property (nonatomic, assign) NSInteger qrVersion;
/// 当前样式使用的 Logo 缩略图。
@property (nonatomic, strong) UIImageView *qrLogoImageView;
/// 选择相册 Logo 图片按钮。
@property (nonatomic, strong) UIButton *qrLogoButton;
/// 当前 Logo 来源说明。
@property (nonatomic, strong) UILabel *qrLogoNameLabel;
/// 用户从相册选择的 Logo；为空时使用 Demo 内置默认 Logo。
@property (nonatomic, strong, nullable) UIImage *selectedLogoImage;
/// 样式编辑器选择的自定义前景图（码点填充图片）。
@property (nonatomic, strong, nullable) UIImage *selectedForegroundFillImage;
/// 样式编辑器选择的自定义背景图。
@property (nonatomic, strong, nullable) UIImage *selectedBackgroundFillImage;
/// 非旧版花式样式时用户选择的纠错等级索引，切换到旧版花式样式时暂存以便恢复。
@property (nonatomic, assign) NSInteger classicECLevelIndex;
/// 生成/保存状态提示。
@property (nonatomic, strong) UILabel *statusLabel;
/// 生成码图按钮。
@property (nonatomic, strong) UIButton *generateButton;
/// 保存到相册按钮。
@property (nonatomic, strong) UIButton *saveButton;
/// 识别验证按钮：使用生成的图片调用解码接口，验证码值是否可被识别。
@property (nonatomic, strong) UIButton *verifyButton;
/// 分享按钮：通过系统分享面板分享生成的图片。
@property (nonatomic, strong) UIButton *shareButton;
/// 识别验证结果文本。
@property (nonatomic, strong) UILabel *verifyLabel;
/// 识别验证序号：生成新图或切换码类后递增，用于丢弃过期的后台验证结果。
@property (nonatomic, assign) NSInteger verifyToken;
/// 当前选中的码类索引。
@property (nonatomic, assign) NSInteger selectedSymbologyIndex;
/// 各码类展示名称。
@property (nonatomic, copy) NSArray<NSString *> *symbologyTitles;
/// 各码类输入示例。
@property (nonatomic, copy) NSArray<NSString *> *symbologyExamples;
/// 各码类输入规则提示。
@property (nonatomic, copy) NSArray<NSString *> *symbologyHints;
/// 当前最近一次自动填充的示例文本；用于判断切换码类时能否安全替换为对应示例。
@property (nonatomic, copy) NSString *autoFillText;
/// 当前生成成功的图片；为空表示尚未生成或内容已变更。
@property (nonatomic, strong, nullable) UIImage *generatedImage;
/// 是否正在请求相册写入，避免重复触发保存请求。
@property (nonatomic, assign) BOOL savingToAlbum;

@end

@implementation GenerateCodeViewController

#pragma mark - Life Cycle

/// 初始化页面数据和界面视图。
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"生成码图";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.symbologyTitles = @[
        @"QR Code", @"EAN-13", @"UPC-A", @"Code 128", @"Code 39",
        @"ITF", @"Codabar", @"PDF417", @"Data Matrix", @"Aztec",
        @"MaxiCode", @"水印码"
    ];
    self.symbologyExamples = @[
        @"https://example.com/qcore-scankit-demo",
        @"690123456789",
        @"03600029145",
        @"Hello-128!",
        @"CODE39-123",
        @"123456",
        @"12345-67",
        @"HELLO PDF417",
        @"HELLO-DATA-MATRIX",
        @"HELLO AZTEC",
        @"HELLO-MAXICODE-2026",
        @"bridge-inspect-2026"
    ];
    self.symbologyHints = @[
        @"任意文本 / URL，自动混合分段与版本，可设置纠错等级、掩码与尺寸",
        @"12 位数字自动补校验位，或 13 位校验通过",
        @"11 位数字自动补校验位，或 12 位校验通过",
        @"ASCII 字符 1–160 位（0x20–0x7E）",
        @"数字、大写字母及 - . $ / + % 空格，1–100 位，自动转大写",
        @"偶数位数字 4–120 位；13 位自动补 ITF-14 校验位",
        @"0–9、- $ : / . +，1–120 位；可自带成对 A–D 起止符",
        @"任意文本 / URL，系统 CoreImage 生成",
        @"任意文本，最多 204 数据码字（52×52），中文自动 ECI 26",
        @"任意文本 / URL，系统 CoreImage 生成",
        @"ISO-8859-1 文本（ASCII 为主），Mode 4 生成，276×263 像素",
        @"隐藏式数字水印文本（默认抗攻击盲水印，600×600 最多 696 字节；≤58 字节固定帧，>58 字节自动切换扩展自由水印）"
    ];
    self.selectedSymbologyIndex = QCDemoGenerateSymbologyQRCode;
    self.classicECLevelIndex = 1;
    self.qrCodeStyle = QCQRCodeStylePreset(@"classic");
    self.selectedLegacyStyle = QCQRImageStyleClassic;
    self.activeQRPresetKey = @"classic";
    self.qrQuietZone = 4;
    self.qrVersion = 0;
    self.autoFillText = self.symbologyExamples.firstObject ?: @"";
    [self setupUI];
    [self applySymbologySelection];
    [self applyQRStyleAppearance];
    self.inputTextView.text = self.autoFillText;
    [self updateInputPlaceholder];
    [self updateExampleButtonState];
    self.typeHintLabel.text = self.symbologyHints.firstObject ?: @"";
    // 首次进入直接生成默认示例预览，避免用户看到空预览还需额外点击一次。
    [self generatePreviewWithScroll:NO];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(keyboardWillChangeFrame:)
                                                 name:UIKeyboardWillChangeFrameNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(keyboardWillHide:)
                                                 name:UIKeyboardWillHideNotification
                                               object:nil];
}

/// 深浅色模式切换时刷新以 CGColor 缓存的边框与按钮配色。
/// @param previousTraitCollection 变化前的特征集合。
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
        [self applySymbologySelection];
        [self applyQRStyleAppearance];
        self.previewCardView.layer.borderColor = [[UIColor systemGray4Color] colorWithAlphaComponent:0.35].CGColor;
        self.qrLogoImageView.layer.borderColor = [[UIColor separatorColor] colorWithAlphaComponent:0.55].CGColor;
    }
}

/// 移除键盘通知监听，避免页面释放后仍收到回调。
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

/// 视图完成布局后同步滚动容器与所有子控件的 Frame。
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGFloat width = CGRectGetWidth(self.view.bounds);
    CGFloat left = 0.0;
    CGFloat contentWidth = 0.0;
    QCDemoContentMetrics(width, insets, 20.0, &left, &contentWidth);
    self.contentScrollView.frame = self.view.bounds;

    CGFloat y = 16.0;
    self.inputSectionLabel.frame = CGRectMake(left + 4.0, y, contentWidth - 92.0, 20.0);
    self.exampleButton.frame = CGRectMake(left + contentWidth - 80.0, y - 4.0, 76.0, 28.0);
    y = CGRectGetMaxY(self.inputSectionLabel.frame) + 10.0;
    self.inputCardView.frame = CGRectMake(left, y, contentWidth, 108.0);
    self.inputTextView.frame = CGRectMake(8.0, 8.0, contentWidth - 16.0, 92.0);
    self.inputPlaceholderLabel.frame = CGRectMake(20.0, 18.0, contentWidth - 40.0, 20.0);
    y = CGRectGetMaxY(self.inputCardView.frame) + 20.0;

    self.typeSectionLabel.frame = CGRectMake(left + 4.0, y, contentWidth - 8.0, 20.0);
    y = CGRectGetMaxY(self.typeSectionLabel.frame) + 8.0;
    self.typeScrollView.frame = CGRectMake(left, y, contentWidth, 42.0);
    [self layoutTypeButtonsWithWidth:contentWidth];
    y = CGRectGetMaxY(self.typeScrollView.frame) + 6.0;

    self.typeHintLabel.frame = CGRectMake(left + 4.0, y, contentWidth - 8.0, 34.0);
    y = CGRectGetMaxY(self.typeHintLabel.frame) + 12.0;

    // QR 选项卡片仅在选中 QR Code 时显示；其他码类不占用纵向空间。
    // 窄屏（如 iPhone SE / 分屏窗口）自动把标签与控件改为上下排布，避免分段控件和标签被压缩截断。
    if (!self.qrOptionsCardView.hidden) {
        const CGFloat side = 14.0;
        const CGFloat labelHeight = 18.0;
        const CGFloat controlHeight = 32.0;
        const CGFloat fullWidth = MAX(contentWidth - side * 2.0, 80.0);
        const CGFloat labelWidth = 86.0;
        const CGFloat controlLeft = side + labelWidth + 10.0;
        const CGFloat horizontalControlWidth = MAX(fullWidth - labelWidth - 10.0, 60.0);
        const BOOL stacked = (contentWidth < 380.0) || (horizontalControlWidth < 214.0);
        NSArray<UILabel *> *labels = @[self.ecLevelLabel, self.pixelSizeLabel, self.maskLabel, self.boostLabel];
        NSArray<UIView *> *controls = @[self.ecLevelControl, self.pixelSizeControl, self.maskControl, self.boostSwitch];
        CGFloat cursor = 12.0;
        for (NSUInteger i = 0; i < labels.count && i < controls.count; i++) {
            UILabel *label = labels[i];
            UIView *control = controls[i];
            const BOOL isSwitch = (control == self.boostSwitch);
            if (stacked) {
                label.frame = CGRectMake(side, cursor, fullWidth, labelHeight);
                CGFloat controlTop = cursor + labelHeight + 4.0;
                if (isSwitch) {
                    control.frame = CGRectMake(side, controlTop, MIN(51.0, fullWidth), 31.0);
                } else {
                    control.frame = CGRectMake(side, controlTop, fullWidth, controlHeight);
                }
                cursor = controlTop + controlHeight + 10.0;
            } else {
                label.frame = CGRectMake(side, cursor + (controlHeight - labelHeight) * 0.5, labelWidth, labelHeight);
                if (isSwitch) {
                    control.frame = CGRectMake(controlLeft, cursor, MIN(51.0, horizontalControlWidth), 31.0);
                } else {
                    control.frame = CGRectMake(controlLeft, cursor, horizontalControlWidth, controlHeight);
                }
                cursor += controlHeight + 10.0;
            }
        }

        CGFloat styleTop = cursor + 2.0;
        self.qrStyleLabel.frame = CGRectMake(side, styleTop, fullWidth, 20.0);
        CGFloat presetTop = CGRectGetMaxY(self.qrStyleLabel.frame) + 4.0;
        self.qrPresetScrollView.frame = CGRectMake(side, presetTop, fullWidth, 38.0);
        [self layoutQRPresetButtonsWithWidth:fullWidth];

        const CGFloat hintHeight = 46.0;
        CGFloat hintTop = CGRectGetMaxY(self.qrPresetScrollView.frame) + 8.0;
        CGFloat editWidth = MAX(76.0, MIN(92.0, fullWidth * 0.24));
        CGFloat summaryWidth = MAX(fullWidth - editWidth - 8.0, 100.0);
        self.qrStyleHintLabel.frame = CGRectMake(side, hintTop, summaryWidth, hintHeight);
        self.qrEditStyleButton.frame = CGRectMake(CGRectGetMaxX(self.qrStyleHintLabel.frame) + 8.0,
                                                  hintTop + 3.0, editWidth, 36.0);

        CGFloat logoTop = hintTop + hintHeight + 10.0;
        self.qrLogoImageView.frame = CGRectMake(side, logoTop, 36.0, 36.0);
        CGFloat logoButtonWidth = MIN(104.0, MAX(78.0, fullWidth * 0.32));
        CGFloat logoButtonLeft = side + 44.0;
        self.qrLogoButton.frame = CGRectMake(logoButtonLeft, logoTop, logoButtonWidth, 36.0);
        CGFloat logoNameLeft = CGRectGetMaxX(self.qrLogoButton.frame) + 8.0;
        self.qrLogoNameLabel.frame = CGRectMake(logoNameLeft, logoTop,
                                                MAX(fullWidth - (logoNameLeft - side), 40.0), 36.0);

        CGFloat cardHeight = logoTop + 36.0 + 14.0;
        self.qrOptionsCardView.frame = CGRectMake(left, y, contentWidth, cardHeight);
        y = CGRectGetMaxY(self.qrOptionsCardView.frame) + 16.0;
    } else {
        self.qrOptionsCardView.frame = CGRectZero;
        y += 4.0;
    }

    self.previewSectionLabel.frame = CGRectMake(left + 4.0, y, contentWidth - 8.0, 20.0);
    y = CGRectGetMaxY(self.previewSectionLabel.frame) + 10.0;
    CGFloat previewCardHeight = 324.0;
    self.previewCardView.frame = CGRectMake(left, y, contentWidth, previewCardHeight);
    self.previewImageView.frame = CGRectMake(14.0, 14.0, contentWidth - 28.0, previewCardHeight - 28.0);
    self.previewPlaceholderLabel.frame = CGRectMake(14.0, (previewCardHeight - 22.0) * 0.5, contentWidth - 28.0, 22.0);
    y = CGRectGetMaxY(self.previewCardView.frame) + 10.0;

    self.statusLabel.frame = CGRectMake(left + 4.0, y, contentWidth - 8.0, 44.0);
    y = CGRectGetMaxY(self.statusLabel.frame) + 10.0;

    CGFloat gap = 12.0;
    CGFloat buttonWidth = (contentWidth - gap) * 0.5;
    self.generateButton.frame = CGRectMake(left, y, buttonWidth, 50.0);
    self.saveButton.frame = CGRectMake(left + buttonWidth + gap, y, buttonWidth, 50.0);
    y = CGRectGetMaxY(self.generateButton.frame) + 10.0;
    self.verifyButton.frame = CGRectMake(left, y, buttonWidth, 44.0);
    self.shareButton.frame = CGRectMake(left + buttonWidth + gap, y, buttonWidth, 44.0);
    y = CGRectGetMaxY(self.verifyButton.frame) + 10.0;
    self.verifyLabel.frame = CGRectMake(left + 4.0, y, contentWidth - 8.0, 52.0);
    y = CGRectGetMaxY(self.verifyLabel.frame) + 24.0;

    self.contentScrollView.contentSize = CGSizeMake(width, MAX(y, CGRectGetHeight(self.view.bounds) - insets.bottom));
}

#pragma mark - UI

/// 创建页面视图树并配置基础样式。
- (void)setupUI {
    [self.view addSubview:self.contentScrollView];
    [self.contentScrollView addSubview:self.inputSectionLabel];
    [self.contentScrollView addSubview:self.inputCardView];
    [self.inputCardView addSubview:self.inputTextView];
    [self.inputCardView addSubview:self.inputPlaceholderLabel];
    [self.contentScrollView addSubview:self.exampleButton];
    [self.contentScrollView addSubview:self.typeSectionLabel];
    [self.contentScrollView addSubview:self.typeScrollView];
    (void)self.typeButtons;
    [self.contentScrollView addSubview:self.typeHintLabel];
    [self.contentScrollView addSubview:self.qrOptionsCardView];
    [self.qrOptionsCardView addSubview:self.ecLevelLabel];
    [self.qrOptionsCardView addSubview:self.ecLevelControl];
    [self.qrOptionsCardView addSubview:self.pixelSizeLabel];
    [self.qrOptionsCardView addSubview:self.pixelSizeControl];
    [self.qrOptionsCardView addSubview:self.maskLabel];
    [self.qrOptionsCardView addSubview:self.maskControl];
    [self.qrOptionsCardView addSubview:self.boostLabel];
    [self.qrOptionsCardView addSubview:self.boostSwitch];
    [self.qrOptionsCardView addSubview:self.qrStyleLabel];
    [self.qrOptionsCardView addSubview:self.qrPresetScrollView];
    (void)self.qrPresetButtons;
    [self.qrOptionsCardView addSubview:self.qrStyleHintLabel];
    [self.qrOptionsCardView addSubview:self.qrEditStyleButton];
    [self.qrOptionsCardView addSubview:self.qrLogoImageView];
    [self.qrOptionsCardView addSubview:self.qrLogoButton];
    [self.qrOptionsCardView addSubview:self.qrLogoNameLabel];
    [self.contentScrollView addSubview:self.previewSectionLabel];
    [self.contentScrollView addSubview:self.previewCardView];
    [self.previewCardView addSubview:self.previewImageView];
    [self.previewCardView addSubview:self.previewPlaceholderLabel];
    [self.contentScrollView addSubview:self.statusLabel];
    [self.contentScrollView addSubview:self.generateButton];
    [self.contentScrollView addSubview:self.saveButton];
    [self.contentScrollView addSubview:self.verifyButton];
    [self.contentScrollView addSubview:self.shareButton];
    [self.contentScrollView addSubview:self.verifyLabel];
    [self refreshSaveButtonState];
}

#pragma mark - Lazy Loading

- (UIScrollView *)contentScrollView {
    if (!_contentScrollView) {
        _contentScrollView = [[UIScrollView alloc] init];
        _contentScrollView.backgroundColor = [UIColor clearColor];
        _contentScrollView.alwaysBounceVertical = YES;
        _contentScrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    }
    return _contentScrollView;
}

- (UILabel *)inputSectionLabel {
    if (!_inputSectionLabel) {
        _inputSectionLabel = [self makeSectionLabel:@"自定义内容"];
    }
    return _inputSectionLabel;
}

- (UIView *)inputCardView {
    if (!_inputCardView) {
        _inputCardView = [[UIView alloc] init];
        _inputCardView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _inputCardView.layer.cornerRadius = 16.0;
        _inputCardView.layer.masksToBounds = YES;
    }
    return _inputCardView;
}

- (UITextView *)inputTextView {
    if (!_inputTextView) {
        _inputTextView = [[UITextView alloc] init];
        _inputTextView.backgroundColor = [UIColor clearColor];
        _inputTextView.textColor = [UIColor labelColor];
        _inputTextView.font = QCDemoScaledFont(UIFontTextStyleBody, 15.0, UIFontWeightRegular, 17.0);
        _inputTextView.adjustsFontForContentSizeCategory = YES;
        _inputTextView.textContainerInset = UIEdgeInsetsMake(10.0, 12.0, 10.0, 12.0);
        _inputTextView.textContainer.lineFragmentPadding = 0.0;
        _inputTextView.autocorrectionType = UITextAutocorrectionTypeNo;
        _inputTextView.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _inputTextView.spellCheckingType = UITextSpellCheckingTypeNo;
        _inputTextView.delegate = self;
        _inputTextView.accessibilityLabel = @"自定义内容";
        UIToolbar *toolbar = [[UIToolbar alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 44.0)];
        UIBarButtonItem *flexible = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace
                                                                                  target:nil
                                                                                  action:nil];
        UIBarButtonItem *doneItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonItemStyleDone
                                                                                  target:self
                                                                                  action:@selector(dismissKeyboard)];
        toolbar.items = @[flexible, doneItem];
        [toolbar sizeToFit];
        _inputTextView.inputAccessoryView = toolbar;
    }
    return _inputTextView;
}

- (UILabel *)inputPlaceholderLabel {
    if (!_inputPlaceholderLabel) {
        _inputPlaceholderLabel = [[UILabel alloc] init];
        _inputPlaceholderLabel.font = self.inputTextView.font;
        _inputPlaceholderLabel.textColor = [UIColor tertiaryLabelColor];
        _inputPlaceholderLabel.userInteractionEnabled = NO;
    }
    return _inputPlaceholderLabel;
}

- (UIButton *)exampleButton {
    if (!_exampleButton) {
        _exampleButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _exampleButton.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        [_exampleButton setTitle:@"恢复示例" forState:UIControlStateNormal];
        _exampleButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
        _exampleButton.accessibilityLabel = @"恢复当前码类的默认示例";
        [_exampleButton addTarget:self action:@selector(exampleButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _exampleButton;
}

- (UILabel *)typeSectionLabel {
    if (!_typeSectionLabel) {
        _typeSectionLabel = [self makeSectionLabel:@"码类"];
    }
    return _typeSectionLabel;
}

- (UIScrollView *)typeScrollView {
    if (!_typeScrollView) {
        _typeScrollView = [[UIScrollView alloc] init];
        _typeScrollView.backgroundColor = [UIColor clearColor];
        _typeScrollView.showsHorizontalScrollIndicator = NO;
        _typeScrollView.alwaysBounceHorizontal = YES;
    }
    return _typeScrollView;
}

- (NSArray<UIButton *> *)typeButtons {
    if (!_typeButtons) {
        NSMutableArray<UIButton *> *buttons = [NSMutableArray arrayWithCapacity:self.symbologyTitles.count];
        for (NSUInteger index = 0; index < self.symbologyTitles.count; index++) {
            UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
            [button setTitle:self.symbologyTitles[index] forState:UIControlStateNormal];
            button.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
            button.layer.cornerRadius = 18.0;
            button.layer.masksToBounds = YES;
            button.tag = (NSInteger)index;
            button.accessibilityLabel = [NSString stringWithFormat:@"码类 %@", self.symbologyTitles[index]];
            [button addTarget:self action:@selector(symbologyButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
            [self.typeScrollView addSubview:button];
            [buttons addObject:button];
        }
        _typeButtons = [buttons copy];
    }
    return _typeButtons;
}

- (UILabel *)typeHintLabel {
    if (!_typeHintLabel) {
        _typeHintLabel = [[UILabel alloc] init];
        _typeHintLabel.font = [UIFont systemFontOfSize:12.0];
        _typeHintLabel.textColor = [UIColor secondaryLabelColor];
        _typeHintLabel.numberOfLines = 2;
    }
    return _typeHintLabel;
}

- (UIView *)qrOptionsCardView {
    if (!_qrOptionsCardView) {
        _qrOptionsCardView = [[UIView alloc] init];
        _qrOptionsCardView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _qrOptionsCardView.layer.cornerRadius = 16.0;
        _qrOptionsCardView.layer.masksToBounds = YES;
    }
    return _qrOptionsCardView;
}

- (UILabel *)ecLevelLabel {
    if (!_ecLevelLabel) {
        _ecLevelLabel = [[UILabel alloc] init];
        _ecLevelLabel.font = [UIFont systemFontOfSize:13.0];
        _ecLevelLabel.textColor = [UIColor secondaryLabelColor];
        _ecLevelLabel.text = @"纠错等级";
        _ecLevelLabel.numberOfLines = 1;
        _ecLevelLabel.adjustsFontSizeToFitWidth = YES;
        _ecLevelLabel.minimumScaleFactor = 0.75;
    }
    return _ecLevelLabel;
}

- (UISegmentedControl *)ecLevelControl {
    if (!_ecLevelControl) {
        _ecLevelControl = [[UISegmentedControl alloc] initWithItems:@[@"L", @"M", @"Q", @"H"]];
        _ecLevelControl.selectedSegmentIndex = 1;
        UIFont *ecFont = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
        [_ecLevelControl setTitleTextAttributes:@{ NSFontAttributeName: ecFont } forState:UIControlStateNormal];
        [_ecLevelControl setTitleTextAttributes:@{ NSFontAttributeName: ecFont } forState:UIControlStateSelected];
        _ecLevelControl.accessibilityLabel = @"QR 纠错等级";
        [_ecLevelControl addTarget:self action:@selector(qrOptionChanged:) forControlEvents:UIControlEventValueChanged];
    }
    return _ecLevelControl;
}

- (UILabel *)pixelSizeLabel {
    if (!_pixelSizeLabel) {
        _pixelSizeLabel = [[UILabel alloc] init];
        _pixelSizeLabel.font = [UIFont systemFontOfSize:13.0];
        _pixelSizeLabel.textColor = [UIColor secondaryLabelColor];
        _pixelSizeLabel.text = @"尺寸(px)";
        _pixelSizeLabel.numberOfLines = 1;
        _pixelSizeLabel.adjustsFontSizeToFitWidth = YES;
        _pixelSizeLabel.minimumScaleFactor = 0.75;
    }
    return _pixelSizeLabel;
}

- (UISegmentedControl *)pixelSizeControl {
    if (!_pixelSizeControl) {
        _pixelSizeControl = [[UISegmentedControl alloc] initWithItems:@[@"300", @"600", @"1000", @"1500", @"2000"]];
        _pixelSizeControl.selectedSegmentIndex = 1;
        UIFont *sizeFont = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
        [_pixelSizeControl setTitleTextAttributes:@{ NSFontAttributeName: sizeFont } forState:UIControlStateNormal];
        [_pixelSizeControl setTitleTextAttributes:@{ NSFontAttributeName: sizeFont } forState:UIControlStateSelected];
        _pixelSizeControl.accessibilityLabel = @"QR 图片尺寸";
        [_pixelSizeControl addTarget:self action:@selector(qrOptionChanged:) forControlEvents:UIControlEventValueChanged];
    }
    return _pixelSizeControl;
}

- (UILabel *)previewSectionLabel {
    if (!_previewSectionLabel) {
        _previewSectionLabel = [self makeSectionLabel:@"预览"];
    }
    return _previewSectionLabel;
}

- (UIView *)previewCardView {
    if (!_previewCardView) {
        _previewCardView = [[UIView alloc] init];
        _previewCardView.backgroundColor = [UIColor whiteColor];
        _previewCardView.layer.cornerRadius = 16.0;
        _previewCardView.layer.borderWidth = 1.0;
        _previewCardView.layer.borderColor = [[UIColor systemGray4Color] colorWithAlphaComponent:0.35].CGColor;
        _previewCardView.layer.masksToBounds = YES;
    }
    return _previewCardView;
}

- (UIImageView *)previewImageView {
    if (!_previewImageView) {
        _previewImageView = [[UIImageView alloc] init];
        _previewImageView.contentMode = UIViewContentModeScaleAspectFit;
        _previewImageView.backgroundColor = [UIColor clearColor];
        _previewImageView.layer.magnificationFilter = kCAFilterNearest;
        _previewImageView.hidden = YES;
        _previewImageView.accessibilityLabel = @"生成码图预览";
    }
    return _previewImageView;
}

- (UILabel *)previewPlaceholderLabel {
    if (!_previewPlaceholderLabel) {
        _previewPlaceholderLabel = [[UILabel alloc] init];
        _previewPlaceholderLabel.text = @"点击「生成码图」查看预览";
        _previewPlaceholderLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
        _previewPlaceholderLabel.textColor = [UIColor systemGray2Color];
        _previewPlaceholderLabel.textAlignment = NSTextAlignmentCenter;
    }
    return _previewPlaceholderLabel;
}

- (UILabel *)statusLabel {
    if (!_statusLabel) {
        _statusLabel = [[UILabel alloc] init];
        _statusLabel.font = QCDemoScaledFont(UIFontTextStyleFootnote, 12.5, UIFontWeightRegular, 14.0);
        _statusLabel.textColor = [UIColor secondaryLabelColor];
        _statusLabel.numberOfLines = 2;
        _statusLabel.textAlignment = NSTextAlignmentCenter;
    }
    return _statusLabel;
}

- (UIButton *)generateButton {
    if (!_generateButton) {
        _generateButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _generateButton.titleLabel.font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
        _generateButton.titleLabel.adjustsFontForContentSizeCategory = YES;
        [_generateButton setTitle:@"生成码图" forState:UIControlStateNormal];
        [_generateButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _generateButton.backgroundColor = [UIColor systemBlueColor];
        _generateButton.layer.cornerRadius = 14.0;
        _generateButton.layer.masksToBounds = YES;
        [_generateButton addTarget:self action:@selector(generateButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _generateButton;
}

- (UIButton *)saveButton {
    if (!_saveButton) {
        _saveButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _saveButton.titleLabel.font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
        _saveButton.titleLabel.adjustsFontForContentSizeCategory = YES;
        [_saveButton setTitle:@"保存到相册" forState:UIControlStateNormal];
        [_saveButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _saveButton.backgroundColor = [UIColor systemGrayColor];
        _saveButton.layer.cornerRadius = 14.0;
        _saveButton.layer.masksToBounds = YES;
        [_saveButton addTarget:self action:@selector(saveButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _saveButton;
}

- (UIButton *)verifyButton {
    if (!_verifyButton) {
        _verifyButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _verifyButton.titleLabel.font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
        _verifyButton.titleLabel.adjustsFontForContentSizeCategory = YES;
        [_verifyButton setTitle:@"识别验证" forState:UIControlStateNormal];
        [_verifyButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _verifyButton.backgroundColor = [UIColor systemGrayColor];
        _verifyButton.layer.cornerRadius = 14.0;
        _verifyButton.layer.masksToBounds = YES;
        _verifyButton.accessibilityLabel = @"识别验证生成的码图";
        [_verifyButton addTarget:self action:@selector(verifyButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _verifyButton;
}

- (UIButton *)shareButton {
    if (!_shareButton) {
        _shareButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _shareButton.titleLabel.font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
        _shareButton.titleLabel.adjustsFontForContentSizeCategory = YES;
        [_shareButton setTitle:@"分享" forState:UIControlStateNormal];
        [_shareButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _shareButton.backgroundColor = [UIColor systemGrayColor];
        _shareButton.layer.cornerRadius = 14.0;
        _shareButton.layer.masksToBounds = YES;
        _shareButton.accessibilityLabel = @"分享生成的码图";
        [_shareButton addTarget:self action:@selector(shareButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _shareButton;
}

- (UILabel *)verifyLabel {
    if (!_verifyLabel) {
        _verifyLabel = [[UILabel alloc] init];
        _verifyLabel.font = QCDemoScaledFont(UIFontTextStyleFootnote, 12.5, UIFontWeightRegular, 14.0);
        _verifyLabel.textColor = [UIColor secondaryLabelColor];
        _verifyLabel.numberOfLines = 3;
    }
    return _verifyLabel;
}

- (UILabel *)maskLabel {
    if (!_maskLabel) {
        _maskLabel = [[UILabel alloc] init];
        _maskLabel.font = [UIFont systemFontOfSize:13.0];
        _maskLabel.textColor = [UIColor secondaryLabelColor];
        _maskLabel.text = @"掩码模式";
        _maskLabel.numberOfLines = 1;
        _maskLabel.adjustsFontSizeToFitWidth = YES;
        _maskLabel.minimumScaleFactor = 0.75;
    }
    return _maskLabel;
}

- (UISegmentedControl *)maskControl {
    if (!_maskControl) {
        _maskControl = [[UISegmentedControl alloc] initWithItems:@[@"自动", @"0", @"1", @"2", @"3", @"4", @"5", @"6", @"7"]];
        _maskControl.selectedSegmentIndex = 0;
        _maskControl.apportionsSegmentWidthsByContent = NO;
        _maskControl.accessibilityLabel = @"QR 掩码模式";
        UIFont *maskFont = [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium];
        [_maskControl setTitleTextAttributes:@{ NSFontAttributeName: maskFont } forState:UIControlStateNormal];
        [_maskControl setTitleTextAttributes:@{ NSFontAttributeName: maskFont } forState:UIControlStateSelected];
        [_maskControl addTarget:self action:@selector(qrOptionChanged:) forControlEvents:UIControlEventValueChanged];
    }
    return _maskControl;
}

- (UILabel *)boostLabel {
    if (!_boostLabel) {
        _boostLabel = [[UILabel alloc] init];
        _boostLabel.font = [UIFont systemFontOfSize:13.0];
        _boostLabel.textColor = [UIColor secondaryLabelColor];
        _boostLabel.text = @"自动提升纠错";
        _boostLabel.numberOfLines = 1;
        _boostLabel.adjustsFontSizeToFitWidth = YES;
        _boostLabel.minimumScaleFactor = 0.75;
    }
    return _boostLabel;
}

- (UISwitch *)boostSwitch {
    if (!_boostSwitch) {
        _boostSwitch = [[UISwitch alloc] init];
        _boostSwitch.on = YES;
        _boostSwitch.accessibilityLabel = @"QR 自动提升纠错等级";
        [_boostSwitch addTarget:self action:@selector(qrOptionChanged:) forControlEvents:UIControlEventValueChanged];
    }
    return _boostSwitch;
}

- (UILabel *)qrStyleLabel {
    if (!_qrStyleLabel) {
        _qrStyleLabel = [[UILabel alloc] init];
        _qrStyleLabel.font = [UIFont systemFontOfSize:13.0];
        _qrStyleLabel.textColor = [UIColor secondaryLabelColor];
        _qrStyleLabel.text = @"样式模板";
    }
    return _qrStyleLabel;
}

/// 样式模板定义：前 8 项为新的可配置预设，后 5 项保留旧版花式样式。
- (NSArray<NSDictionary<NSString *, id> *> *)qrPresetDefinitions {
    return @[
        @{ @"title": @"经典黑白", @"key": @"classic" },
        @{ @"title": @"圆点", @"key": @"rounded" },
        @{ @"title": @"海洋", @"key": @"ocean" },
        @{ @"title": @"日落", @"key": @"sunset" },
        @{ @"title": @"森林", @"key": @"forest" },
        @{ @"title": @"紫罗兰", @"key": @"violet" },
        @{ @"title": @"条码", @"key": @"bars" },
        @{ @"title": @"午夜", @"key": @"midnight" },
        @{ @"title": @"图案", @"legacy": @(QCQRImageStyleLogoModules) },
        @{ @"title": @"红底", @"legacy": @(QCQRImageStyleRedWithLogoBackground) },
        @{ @"title": @"交替", @"legacy": @(QCQRImageStyleAlternatingLogoModules) },
        @{ @"title": @"青绿", @"legacy": @(QCQRImageStyleTealWithCenterLogo) },
        @{ @"title": @"红角", @"legacy": @(QCQRImageStyleCornerAccentWithCenterLogo) },
    ];
}

- (UIScrollView *)qrPresetScrollView {
    if (!_qrPresetScrollView) {
        _qrPresetScrollView = [[UIScrollView alloc] init];
        _qrPresetScrollView.backgroundColor = [UIColor clearColor];
        _qrPresetScrollView.showsHorizontalScrollIndicator = NO;
        _qrPresetScrollView.alwaysBounceHorizontal = YES;
    }
    return _qrPresetScrollView;
}

- (NSArray<UIButton *> *)qrPresetButtons {
    if (!_qrPresetButtons) {
        NSArray<NSDictionary<NSString *, id> *> *defs = [self qrPresetDefinitions];
        NSMutableArray<UIButton *> *buttons = [NSMutableArray arrayWithCapacity:defs.count];
        for (NSUInteger index = 0; index < defs.count; index++) {
            UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
            NSString *title = (NSString *)defs[index][@"title"];
            [button setTitle:title forState:UIControlStateNormal];
            button.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
            button.layer.cornerRadius = 16.0;
            button.layer.masksToBounds = YES;
            button.tag = (NSInteger)index;
            button.accessibilityLabel = [NSString stringWithFormat:@"二维码样式 %@", title];
            [button addTarget:self action:@selector(qrPresetButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
            [self.qrPresetScrollView addSubview:button];
            [buttons addObject:button];
        }
        _qrPresetButtons = [buttons copy];
    }
    return _qrPresetButtons;
}

- (UILabel *)qrStyleHintLabel {
    if (!_qrStyleHintLabel) {
        _qrStyleHintLabel = [[UILabel alloc] init];
        _qrStyleHintLabel.font = [UIFont systemFontOfSize:11.5];
        _qrStyleHintLabel.textColor = [UIColor secondaryLabelColor];
        _qrStyleHintLabel.numberOfLines = 3;
    }
    return _qrStyleHintLabel;
}

- (UIButton *)qrEditStyleButton {
    if (!_qrEditStyleButton) {
        _qrEditStyleButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _qrEditStyleButton.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
        [_qrEditStyleButton setTitle:@"编辑样式" forState:UIControlStateNormal];
        _qrEditStyleButton.backgroundColor = [UIColor secondarySystemFillColor];
        _qrEditStyleButton.layer.cornerRadius = 10.0;
        _qrEditStyleButton.layer.masksToBounds = YES;
        _qrEditStyleButton.accessibilityLabel = @"打开二维码样式编辑器";
        [_qrEditStyleButton addTarget:self action:@selector(openStyleEditorTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _qrEditStyleButton;
}

- (UIImageView *)qrLogoImageView {
    if (!_qrLogoImageView) {
        _qrLogoImageView = [[UIImageView alloc] init];
        _qrLogoImageView.contentMode = UIViewContentModeScaleAspectFill;
        _qrLogoImageView.layer.cornerRadius = 8.0;
        _qrLogoImageView.layer.masksToBounds = YES;
        _qrLogoImageView.layer.borderWidth = 1.0;
        _qrLogoImageView.layer.borderColor = [[UIColor separatorColor] colorWithAlphaComponent:0.55].CGColor;
        _qrLogoImageView.backgroundColor = [UIColor tertiarySystemFillColor];
        _qrLogoImageView.image = QCDemoGenerateDefaultQRLogoImage();
        _qrLogoImageView.accessibilityLabel = @"花式二维码 Logo 预览";
    }
    return _qrLogoImageView;
}

- (UIButton *)qrLogoButton {
    if (!_qrLogoButton) {
        _qrLogoButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _qrLogoButton.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        [_qrLogoButton setTitle:@"选择 Logo" forState:UIControlStateNormal];
        _qrLogoButton.backgroundColor = [UIColor secondarySystemFillColor];
        _qrLogoButton.layer.cornerRadius = 10.0;
        _qrLogoButton.layer.masksToBounds = YES;
        _qrLogoButton.accessibilityLabel = @"从相册选择花式二维码 Logo";
        [_qrLogoButton addTarget:self action:@selector(chooseLogoButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _qrLogoButton;
}

- (UILabel *)qrLogoNameLabel {
    if (!_qrLogoNameLabel) {
        _qrLogoNameLabel = [[UILabel alloc] init];
        _qrLogoNameLabel.font = [UIFont systemFontOfSize:12.0];
        _qrLogoNameLabel.textColor = [UIColor secondaryLabelColor];
        _qrLogoNameLabel.text = @"默认 Logo";
        _qrLogoNameLabel.numberOfLines = 2;
    }
    return _qrLogoNameLabel;
}

/// 字符串化码点形状名称。
- (NSString *)moduleShapeDisplayName:(QCQRModuleShape)shape {
    NSArray<NSString *> *names = @[@"方形", @"圆角", @"圆形", @"菱形", @"星形", @"横条",
                                   @"液化", @"圆液化", @"条纹", @"横条纹", @"竖条纹", @"瓷砖",
                                   @"小圆点", @"细星形", @"网格", @"小方点"];
    NSInteger index = (NSInteger)shape;
    return (index >= 0 && index < (NSInteger)names.count) ? names[(NSUInteger)index] : @"方形";
}

/// 字符串化码眼形状名称。
- (NSString *)eyeShapeDisplayName:(QCQREyeShape)shape {
    NSArray<NSString *> *names = @[@"方形", @"圆角", @"圆形", @"菱形", @"粗圆角", @"中圆角",
                                   @"细圆角", @"粗圆形", @"细圆形", @"星形", @"气泡", @"眼睛",
                                   @"单圆角", @"四码眼"];
    NSInteger index = (NSInteger)shape;
    return (index >= 0 && index < (NSInteger)names.count) ? names[(NSUInteger)index] : @"方形";
}

/// 当前新预设标题；自定义样式返回 nil。
- (nullable NSString *)activePresetTitle {
    if (self.activeQRPresetKey.length == 0) {
        return nil;
    }
    for (NSDictionary<NSString *, id> *def in [self qrPresetDefinitions]) {
        if (def[@"key"] != nil && [def[@"key"] isEqualToString:self.activeQRPresetKey]) {
            return (NSString *)def[@"title"];
        }
    }
    return nil;
}

/// 刷新样式模板按钮选中态与摘要说明、Logo 区域及纠错控件可用性。
- (void)applyQRStyleAppearance {
    NSArray<NSDictionary<NSString *, id> *> *defs = [self qrPresetDefinitions];
    for (NSUInteger index = 0; index < self.qrPresetButtons.count && index < defs.count; index++) {
        UIButton *button = self.qrPresetButtons[index];
        NSDictionary<NSString *, id> *def = defs[index];
        BOOL selected = NO;
        if (def[@"legacy"] != nil) {
            selected = (self.selectedLegacyStyle == (QCQRImageStyle)[def[@"legacy"] integerValue]);
        } else {
            selected = (self.selectedLegacyStyle == QCQRImageStyleClassic &&
                        self.activeQRPresetKey != nil &&
                        [def[@"key"] isEqualToString:self.activeQRPresetKey]);
        }
        button.selected = selected;
        button.backgroundColor = selected ? [UIColor systemBlueColor] : [UIColor secondarySystemFillColor];
        [button setTitleColor:(selected ? [UIColor whiteColor] : [UIColor labelColor]) forState:UIControlStateNormal];
        button.accessibilityTraits = selected ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected)
                                              : UIAccessibilityTraitButton;
    }

    BOOL isLegacy = (self.selectedLegacyStyle != QCQRImageStyleClassic);
    if (isLegacy) {
        NSArray<NSString *> *legacyHints = @[
            @"",
            @"黑色模块替换为 Logo 像素（自动使用 H 级纠错），建议选择深色不透明 Logo。",
            @"红色模块 + 40% 透明度 Logo 底纹（自动使用 H 级纠错）。",
            @"黑色模块按像素交替纯黑与 Logo 像素（自动使用 H 级纠错）。",
            @"青绿色模块 + 中心 20% Logo（自动使用 H 级纠错）。",
            @"深灰模块 + 三个定位角红色 + 中心 20% Logo（自动使用 H 级纠错）。",
        ];
        NSInteger index = (NSInteger)self.selectedLegacyStyle;
        if (index > 0 && index < (NSInteger)legacyHints.count) {
            self.qrStyleHintLabel.text = [NSString stringWithFormat:@"旧版 · %@", legacyHints[(NSUInteger)index]];
        }
    } else {
        QCQRCodeStyle style = self.qrCodeStyle;
        NSString *prefix = [self activePresetTitle] ?: @"自定义";
        NSString *fillText = @"纯色";
        if (style.dotFill.mode == QCQRColorFillModeLinearGradient) {
            fillText = [NSString stringWithFormat:@"渐变 %.0f°", style.dotFill.angle];
        } else if (style.dotFill.mode == QCQRColorFillModeRadialGradient) {
            fillText = @"径向渐变";
        } else if (style.dotFill.mode == QCQRColorFillModeImage) {
            fillText = (style.dotFill.patternIndex >= 0) ? @"前景图" : @"自定义前景图";
        }
        NSMutableString *summary = [NSMutableString stringWithFormat:@"%@ · 码点%@ · 码眼%@/%@ · %@ · 静区 %ld",
                                    prefix,
                                    [self moduleShapeDisplayName:style.moduleShape],
                                    [self eyeShapeDisplayName:style.eyeFrameShape],
                                    [self eyeShapeDisplayName:style.eyeBallShape],
                                    fillText,
                                    (long)self.qrQuietZone];
        if (self.qrVersion > 0) {
            [summary appendFormat:@" · 版本 %ld", (long)self.qrVersion];
        }
        if (style.logoScale > 0.0) {
            [summary appendFormat:@" · Logo %.0f%%", style.logoScale * 100.0];
            if (style.logoShape == QCQRLogoShapeRounded) {
                [summary appendFormat:@"（圆角 %.0f%%）",
                    MIN(MAX(0.0, style.logoCornerRadius), 0.5) * 100.0];
            }
        } else {
            [summary appendString:@" · 无 Logo"];
        }
        self.qrStyleHintLabel.text = summary;
    }

    BOOL logoVisible = isLegacy || self.qrCodeStyle.logoScale > 0.0;
    self.qrLogoButton.enabled = YES;
    self.qrLogoButton.alpha = 1.0;
    self.qrLogoImageView.alpha = logoVisible ? 1.0 : 0.4;
    self.qrLogoImageView.image = self.selectedLogoImage ?: QCDemoGenerateDefaultQRLogoImage();
    self.qrLogoNameLabel.text = logoVisible
        ? (self.selectedLogoImage ? @"相册 Logo" : @"默认 Logo")
        : @"样式未启用 Logo";
    self.qrLogoNameLabel.textColor = logoVisible ? [UIColor secondaryLabelColor] : [UIColor tertiaryLabelColor];
    [self.qrLogoButton setTitle:(self.selectedLogoImage ? @"更换 Logo" : @"选择 Logo") forState:UIControlStateNormal];

    // 旧版花式样式 2–6 强制 H 级纠错：禁用纠错/提升控件并展示 H，切回可配置样式时恢复用户原选择。
    if (isLegacy) {
        if (self.ecLevelControl.enabled) {
            self.classicECLevelIndex = self.ecLevelControl.selectedSegmentIndex;
        }
        self.ecLevelControl.selectedSegmentIndex = 3;
        self.ecLevelControl.enabled = NO;
        self.ecLevelControl.alpha = 0.45;
        self.boostSwitch.enabled = NO;
        self.boostSwitch.alpha = 0.45;
    } else {
        self.ecLevelControl.enabled = YES;
        self.ecLevelControl.alpha = 1.0;
        self.ecLevelControl.selectedSegmentIndex = self.classicECLevelIndex;
        self.boostSwitch.enabled = YES;
        self.boostSwitch.alpha = 1.0;
    }
}

/// 当前选中的旧版花式样式。
/// @return 花式样式枚举；未选旧版样式时返回 QCQRImageStyleClassic。
- (QCQRImageStyle)selectedQRStyle {
    QCQRImageStyle style = self.selectedLegacyStyle;
    if (style < QCQRImageStyleClassic || style > QCQRImageStyleCornerAccentWithCenterLogo) {
        return QCQRImageStyleClassic;
    }
    return style;
}

/// 创建分组标题标签。
/// @param text 标题文本。
/// @return 返回配置完成的标签。
- (UILabel *)makeSectionLabel:(NSString *)text {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = QCDemoScaledFont(UIFontTextStyleFootnote, 13.0, UIFontWeightSemibold, 16.0);
    label.textColor = [UIColor secondaryLabelColor];
    label.adjustsFontForContentSizeCategory = YES;
    return label;
}

/// 按当前选中状态刷新码类按钮样式与规则提示。
- (void)applySymbologySelection {
    NSInteger count = (NSInteger)self.typeButtons.count;
    for (NSInteger index = 0; index < count; index++) {
        UIButton *button = self.typeButtons[(NSUInteger)index];
        BOOL selected = (index == self.selectedSymbologyIndex);
        button.selected = selected;
        if (selected) {
            button.backgroundColor = [UIColor systemBlueColor];
            [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            [button setTitleColor:[UIColor whiteColor] forState:UIControlStateSelected];
            button.layer.borderWidth = 0.0;
            button.accessibilityTraits = UIAccessibilityTraitButton | UIAccessibilityTraitSelected;
        } else {
            button.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
            [button setTitleColor:[UIColor labelColor] forState:UIControlStateNormal];
            button.layer.borderWidth = 1.0;
            button.layer.borderColor = [[UIColor separatorColor] colorWithAlphaComponent:0.55].CGColor;
            button.accessibilityTraits = UIAccessibilityTraitButton;
        }
    }
    if (self.selectedSymbologyIndex >= 0 && self.selectedSymbologyIndex < (NSInteger)self.symbologyHints.count) {
        self.typeHintLabel.text = self.symbologyHints[(NSUInteger)self.selectedSymbologyIndex];
    }
    self.qrOptionsCardView.hidden = (self.selectedSymbologyIndex != QCDemoGenerateSymbologyQRCode);
    [self updateInputPlaceholder];
    [self updateExampleButtonState];
    [self.view setNeedsLayout];
}

/// 当前选中的 QR 纠错等级。
/// @return 纠错等级枚举。
- (QCQRErrorCorrectionLevel)selectedECLevel {
    NSInteger index = self.ecLevelControl.selectedSegmentIndex;
    if (index < 0 || index >= 4) {
        index = 1;
    }
    return QCDemoGenerateQRErrorCorrectionLevelAtIndex(index);
}

/// 当前选中的 QR 图片尺寸（像素）。
/// @return 图片边长像素。
- (NSInteger)selectedPixelSize {
    NSInteger index = self.pixelSizeControl.selectedSegmentIndex;
    if (index < 0 || index >= 5) {
        index = 1;
    }
    return QCDemoGenerateQRPixelSizeAtIndex(index);
}

/// 当前选中的 QR 掩码模式。
/// @return -1 表示自动，0..7 表示指定掩码。
- (NSInteger)selectedMaskPattern {
    return QCDemoGenerateQRMaskPatternAtIndex(self.maskControl.selectedSegmentIndex);
}

/// 当前是否开启自动提升纠错等级。
/// @return 开启返回 YES。
- (BOOL)selectedBoostErrorCorrection {
    return self.boostSwitch.isOn;
}

/// 切换 QR 纠错等级、尺寸、掩码或自动提升纠错后，若当前已有预览则按新选项重新生成。
/// @param sender 选项控件。
- (void)qrOptionChanged:(UIControl *)sender {
    if (sender == self.ecLevelControl && self.ecLevelControl.enabled) {
        self.classicECLevelIndex = self.ecLevelControl.selectedSegmentIndex;
    }
    if ([self trimmedPayloadText].length == 0) {
        return;
    }
    [self generatePreviewWithScroll:NO];
}

/// 构造当前 QR 编码选项（纠错、像素尺寸、静区、版本、掩码与自动提升纠错）。
- (QCQRGenerateOptions)currentQRGenerateOptions {
    QCQRGenerateOptions options = QCQRGenerateOptionsDefault();
    options.errorCorrectionLevel = [self selectedECLevel];
    options.pixelSize = (int)[self selectedPixelSize];
    options.quietZone = (int)self.qrQuietZone;
    options.version = (int)self.qrVersion;
    options.maskPattern = (int)[self selectedMaskPattern];
    options.boostErrorCorrection = [self selectedBoostErrorCorrection];
    return options;
}

/// 若当前有可编码内容则按当前样式与参数重新生成预览。
- (void)regeneratePreviewIfPossible {
    if ([self trimmedPayloadText].length > 0) {
        [self generatePreviewWithScroll:NO];
    }
}

/// 点击样式模板按钮：新预设直接切换可配置样式，旧版花式样式保留原生成路径。
- (void)qrPresetButtonTapped:(UIButton *)sender {
    NSArray<NSDictionary<NSString *, id> *> *defs = [self qrPresetDefinitions];
    if (sender.tag < 0 || (NSUInteger)sender.tag >= defs.count) {
        return;
    }
    NSDictionary<NSString *, id> *def = defs[(NSUInteger)sender.tag];
    if (def[@"legacy"] != nil) {
        self.selectedLegacyStyle = (QCQRImageStyle)[def[@"legacy"] integerValue];
        self.activeQRPresetKey = nil;
    } else {
        NSString *key = (NSString *)def[@"key"];
        self.selectedLegacyStyle = QCQRImageStyleClassic;
        self.activeQRPresetKey = key;
        self.qrCodeStyle = QCQRCodeStylePreset(key);
        self.selectedForegroundFillImage = nil;
        self.selectedBackgroundFillImage = nil;
    }
    [self applyQRStyleAppearance];
    [self scrollPresetButtonToCenter:sender animated:YES];
    [self regeneratePreviewIfPossible];
}

/// 点击样式模板后将对应按钮平滑滚动到可视区域中间，避免右侧预设被裁切看不见。
- (void)scrollPresetButtonToCenter:(UIButton *)button animated:(BOOL)animated {
    if (button == nil) {
        return;
    }
    UIScrollView *scrollView = self.qrPresetScrollView;
    CGFloat viewWidth = CGRectGetWidth(scrollView.bounds);
    if (viewWidth <= 0.0) {
        return;
    }
    CGFloat maxOffsetX = MAX(0.0, scrollView.contentSize.width - viewWidth);
    CGFloat targetX = CGRectGetMidX(button.frame) - viewWidth / 2.0;
    targetX = MIN(MAX(0.0, targetX), maxOffsetX);
    [scrollView setContentOffset:CGPointMake(targetX, 0.0) animated:animated];
}

/// 打开完整二维码样式编辑器，应用后同步样式、Logo、静区与版本并刷新预览。
- (void)openStyleEditorTapped {
    [self dismissKeyboard];
    QCQRGenerateOptions options = [self currentQRGenerateOptions];
    __weak typeof(self) weakSelf = self;
    QCQRCodeStyleEditorApplyHandler handler = ^(QCQRCodeStyle style,
                                                 QCQRImageStyle legacyStyle,
                                                 UIImage * _Nullable logoImage,
                                                 UIImage * _Nullable foregroundImage,
                                                 UIImage * _Nullable backgroundImage,
                                                 NSInteger quietZone,
                                                 NSInteger version) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        strongSelf.qrCodeStyle = style;
        strongSelf.selectedLegacyStyle = legacyStyle;
        strongSelf.activeQRPresetKey = nil;
        strongSelf.selectedLogoImage = logoImage;
        strongSelf.selectedForegroundFillImage = (legacyStyle == QCQRImageStyleClassic) ? foregroundImage : nil;
        strongSelf.selectedBackgroundFillImage = (legacyStyle == QCQRImageStyleClassic) ? backgroundImage : nil;
        strongSelf.qrQuietZone = quietZone;
        strongSelf.qrVersion = version;
        [strongSelf applyQRStyleAppearance];
        [strongSelf regeneratePreviewIfPossible];
    };
    QCQRCodeStyleEditorViewController *editor =
        [[QCQRCodeStyleEditorViewController alloc] initWithPayload:[self trimmedPayloadText]
                                                             style:self.qrCodeStyle
                                                       legacyStyle:self.selectedLegacyStyle
                                                         logoImage:self.selectedLogoImage
                                                   foregroundImage:self.selectedForegroundFillImage
                                                   backgroundImage:self.selectedBackgroundFillImage
                                                           options:options
                                                     applyHandler:handler];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:editor];
    [self presentViewController:navigation animated:YES completion:nil];
}

/// 点击“选择 Logo”：弹出系统相册选择器，选中图片后作为样式 2–6 的 Logo 并重新生成预览。
- (void)chooseLogoButtonTapped {
    [self dismissKeyboard];
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

/// 相册选择完成后加载选中的图片作为花式二维码 Logo。
/// @param picker 当前相册选择器。
/// @param results 用户选中的图片结果数组。
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *first = results.firstObject;
    if (!first) {
        return;
    }
    NSItemProvider *provider = first.itemProvider;
    if (![provider canLoadObjectOfClass:[UIImage class]]) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    [provider loadObjectOfClass:[UIImage class] completionHandler:^(__kindof id<NSItemProviderReading> _Nullable object, NSError * _Nullable error) {
        (void)error;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || ![object isKindOfClass:[UIImage class]]) {
                return;
            }
            strongSelf.selectedLogoImage = (UIImage *)object;
            strongSelf.qrLogoImageView.image = strongSelf.selectedLogoImage;
            QCQRCodeStyle style = strongSelf.qrCodeStyle;
            if (strongSelf.selectedLegacyStyle == QCQRImageStyleClassic && style.logoScale <= 0.0) {
                style.logoScale = 0.22;
                strongSelf.qrCodeStyle = style;
                strongSelf.activeQRPresetKey = nil;
            }
            [strongSelf applyQRStyleAppearance];
            [strongSelf regeneratePreviewIfPossible];
        });
    }];
}

/// 当前输入与码类默认示例不一致时允许一键恢复，保持一致时置灰避免无意义点击。
- (void)updateExampleButtonState {
    NSString *currentText = [self trimmedPayloadText];
    NSString *exampleText = self.symbologyExamples[(NSUInteger)self.selectedSymbologyIndex] ?: @"";
    BOOL canRestore = ![currentText isEqualToString:exampleText];
    self.exampleButton.enabled = canRestore;
    self.exampleButton.alpha = canRestore ? 1.0 : 0.35;
}

/// 按文本宽度逐个排布横向码类按钮并更新滚动内容尺寸。
/// @param width 滚动容器可视宽度。
- (void)layoutTypeButtonsWithWidth:(CGFloat)width {
    UIFont *font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    CGFloat x = 0.0;
    for (UIButton *button in self.typeButtons) {
        NSString *title = [button titleForState:UIControlStateNormal] ?: @"";
        CGFloat textWidth = ceil([title sizeWithAttributes:@{NSFontAttributeName: font}].width);
        CGFloat buttonWidth = textWidth + 28.0;
        button.frame = CGRectMake(x, 2.0, buttonWidth, 36.0);
        x += buttonWidth + 8.0;
    }
    self.typeScrollView.contentSize = CGSizeMake(MAX(width, MAX(0.0, x - 8.0)), 42.0);
}

/// 按文本宽度逐个排布横向样式模板按钮并更新滚动内容尺寸。
/// @param width 滚动容器可视宽度。
- (void)layoutQRPresetButtonsWithWidth:(CGFloat)width {
    UIFont *font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    CGFloat x = 0.0;
    for (UIButton *button in self.qrPresetButtons) {
        NSString *title = [button titleForState:UIControlStateNormal] ?: @"";
        CGFloat textWidth = ceil([title sizeWithAttributes:@{NSFontAttributeName: font}].width);
        CGFloat buttonWidth = MAX(54.0, textWidth + 24.0);
        button.frame = CGRectMake(x, 3.0, buttonWidth, 32.0);
        x += buttonWidth + 8.0;
    }
    self.qrPresetScrollView.contentSize = CGSizeMake(MAX(width, MAX(0.0, x - 8.0)), 38.0);
}

/// 根据输入框文本与当前码类同步占位示例。
- (void)updateInputPlaceholder {
    if (self.selectedSymbologyIndex >= 0 &&
        self.selectedSymbologyIndex < (NSInteger)self.symbologyExamples.count) {
        self.inputPlaceholderLabel.text = self.symbologyExamples[(NSUInteger)self.selectedSymbologyIndex];
    }
    self.inputPlaceholderLabel.hidden = (self.inputTextView.text.length > 0);
}

/// 根据预览与保存中状态刷新“保存到相册”按钮可用性与高亮颜色。
- (void)refreshSaveButtonState {
    BOOL canSave = (self.generatedImage != nil && !self.savingToAlbum);
    self.saveButton.enabled = canSave;
    self.saveButton.backgroundColor = canSave ? [UIColor systemGreenColor] : [UIColor systemGrayColor];
    self.saveButton.alpha = canSave ? 1.0 : 0.45;
    BOOL hasImage = (self.generatedImage != nil);
    self.verifyButton.enabled = hasImage;
    self.verifyButton.backgroundColor = hasImage ? [UIColor systemBlueColor] : [UIColor systemGrayColor];
    self.verifyButton.alpha = hasImage ? 1.0 : 0.45;
    self.shareButton.enabled = hasImage;
    self.shareButton.backgroundColor = hasImage ? [UIColor systemIndigoColor] : [UIColor systemGrayColor];
    self.shareButton.alpha = hasImage ? 1.0 : 0.45;
}

/// 清空预览并恢复保存按钮为不可用状态。
/// @param message 状态提示文案。
- (void)invalidatePreviewWithMessage:(NSString *)message {
    self.generatedImage = nil;
    self.previewImageView.image = nil;
    self.previewImageView.hidden = YES;
    self.previewPlaceholderLabel.hidden = NO;
    self.verifyToken++;
    self.verifyLabel.text = nil;
    [self refreshSaveButtonState];
    self.statusLabel.textColor = [UIColor secondaryLabelColor];
    self.statusLabel.text = message;
}

#pragma mark - Event Response

/// 点击键盘工具栏“完成”时收起键盘。
- (void)dismissKeyboard {
    [self.view endEditing:YES];
}

/// 点击码类按钮时切换到对应码类；若用户尚未修改示例文本，则同步替换为新码类示例。
/// @param sender 被点击的码类按钮。
- (void)symbologyButtonTapped:(UIButton *)sender {
    NSInteger index = sender.tag;
    if (index < 0 || index >= (NSInteger)self.symbologyTitles.count) {
        return;
    }
    [self centerSymbologyButton:sender];
    if (index == self.selectedSymbologyIndex) {
        return;
    }
    NSString *currentText = self.inputTextView.text ?: @"";
    BOOL canReplaceWithExample = (currentText.length == 0 || [currentText isEqualToString:self.autoFillText]);
    self.selectedSymbologyIndex = index;
    self.autoFillText = self.symbologyExamples[(NSUInteger)index] ?: @"";
    if (canReplaceWithExample) {
        self.inputTextView.text = self.autoFillText;
    }
    [self applySymbologySelection];
    if (canReplaceWithExample) {
        // 沿用默认示例时立即生成新码类预览，切换码类无需再手动点一次生成。
        [self generatePreviewWithScroll:NO];
    } else {
        [self invalidatePreviewWithMessage:@"码类已切换，请重新生成"];
    }
}

/// 将点选的码类按钮滚动到横向列表可视区域中央。
/// @param button 码类按钮。
- (void)centerSymbologyButton:(UIButton *)button {
    CGFloat visibleWidth = CGRectGetWidth(self.typeScrollView.bounds);
    if (visibleWidth <= 0.0) {
        return;
    }
    CGFloat maxOffset = MAX(0.0, self.typeScrollView.contentSize.width - visibleWidth);
    CGFloat targetX = button.center.x - visibleWidth * 0.5;
    targetX = MIN(MAX(0.0, targetX), maxOffset);
    [self.typeScrollView setContentOffset:CGPointMake(targetX, 0.0) animated:YES];
}

/// 输入内容变化时更新占位显示，并让旧预览失效，避免保存到与当前输入不一致的码图。
- (void)textViewDidChange:(UITextView *)textView {
    [self updateInputPlaceholder];
    [self updateExampleButtonState];
    if (self.generatedImage != nil) {
        [self invalidatePreviewWithMessage:@"内容已修改，请重新生成"];
    }
}

/// 点击“恢复示例”：填回当前码类默认示例并立即生成预览。
- (void)exampleButtonTapped {
    if (self.selectedSymbologyIndex < 0 || self.selectedSymbologyIndex >= (NSInteger)self.symbologyExamples.count) {
        return;
    }
    [self dismissKeyboard];
    self.autoFillText = self.symbologyExamples[(NSUInteger)self.selectedSymbologyIndex] ?: @"";
    self.inputTextView.text = self.autoFillText;
    [self updateInputPlaceholder];
    [self updateExampleButtonState];
    [self generatePreviewWithScroll:YES];
}

/// 点击“生成码图”：收起键盘并按当前码类和自定义值刷新预览。
- (void)generateButtonTapped {
    [self dismissKeyboard];
    [self generatePreviewWithScroll:YES];
}

/// 按当前输入生成预览；失败时保留可读错误提示与保存禁用状态。
/// @param scroll 是否滚动到预览与操作按钮区域。
- (void)generatePreviewWithScroll:(BOOL)scroll {
    NSString *payload = [self trimmedPayloadText];
    if (payload.length == 0) {
        [self invalidatePreviewWithMessage:@"请输入要生成的文本"];
        self.statusLabel.textColor = [UIColor systemRedColor];
        return;
    }
    NSError *error = nil;
    UIImage *image = [self generateImageWithPayload:payload error:&error];
    if (!image) {
        [self invalidatePreviewWithMessage:[NSString stringWithFormat:@"生成失败：%@",
                                             error.localizedDescription ?: @"未知错误"]];
        self.statusLabel.textColor = [UIColor systemRedColor];
        return;
    }
    self.generatedImage = image;
    self.previewImageView.image = image;
    self.previewImageView.hidden = NO;
    self.previewPlaceholderLabel.hidden = YES;
    self.verifyToken++;
    self.verifyLabel.text = nil;
    [self refreshSaveButtonState];

    NSString *title = self.symbologyTitles[(NSUInteger)self.selectedSymbologyIndex];
    size_t pixelWidth = image.CGImage != NULL ? CGImageGetWidth(image.CGImage) : (size_t)llround(image.size.width * image.scale);
    size_t pixelHeight = image.CGImage != NULL ? CGImageGetHeight(image.CGImage) : (size_t)llround(image.size.height * image.scale);
    self.statusLabel.textColor = [UIColor systemGreenColor];
    self.statusLabel.text = [NSString stringWithFormat:@"已生成：%@ · %zu × %zu 像素",
                             title, pixelWidth, pixelHeight];
    if (scroll) {
        CGFloat targetTop = MAX(0.0, CGRectGetMinY(self.previewCardView.frame) - 12.0);
        CGRect targetRect = CGRectMake(0.0, targetTop, 1.0,
                                       CGRectGetMaxY(self.verifyLabel.frame) - targetTop + 16.0);
        [self.contentScrollView scrollRectToVisible:targetRect animated:YES];
    }
}

/// 键盘弹出/收起时调整滚动容器底部内边距，保证预览与操作按钮可滚动到可见区域。
/// @param notification 键盘 Frame 变化通知。
- (void)keyboardWillChangeFrame:(NSNotification *)notification {
    CGRect keyboardFrame = [notification.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect keyboardFrameInView = [self.view convertRect:keyboardFrame fromView:nil];
    CGFloat overlap = MAX(0.0, CGRectGetMaxY(self.view.bounds) - CGRectGetMinY(keyboardFrameInView));
    CGFloat bottomInset = MAX(0.0, overlap - self.view.safeAreaInsets.bottom);
    UIEdgeInsets insets = self.contentScrollView.contentInset;
    insets.bottom = bottomInset;
    self.contentScrollView.contentInset = insets;
}

/// 键盘完全收起时还原滚动容器底部内边距。
/// @param notification 键盘隐藏通知。
- (void)keyboardWillHide:(NSNotification *)notification {
    (void)notification;
    UIEdgeInsets insets = self.contentScrollView.contentInset;
    insets.bottom = 0.0;
    self.contentScrollView.contentInset = insets;
}

/// 点击“保存到相册”：请求仅写入权限后把当前生成图写入系统相册。
- (void)saveButtonTapped {
    UIImage *image = self.generatedImage;
    if (!image || self.savingToAlbum) {
        return;
    }
    self.savingToAlbum = YES;
    [self refreshSaveButtonState];
    self.statusLabel.textColor = [UIColor secondaryLabelColor];
    self.statusLabel.text = @"正在保存到相册...";

    __weak typeof(self) weakSelf = self;
    [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly
                                               handler:^(PHAuthorizationStatus status) {
        if (status != PHAuthorizationStatusAuthorized && status != PHAuthorizationStatusLimited) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                strongSelf.savingToAlbum = NO;
                [strongSelf refreshSaveButtonState];
                strongSelf.statusLabel.textColor = [UIColor systemRedColor];
                strongSelf.statusLabel.text = @"未获得相册写入权限，请在系统设置中允许访问相册";
            });
            return;
        }
        [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
            [PHAssetChangeRequest creationRequestForAssetFromImage:image];
        } completionHandler:^(BOOL success, NSError * _Nullable error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                strongSelf.savingToAlbum = NO;
                [strongSelf refreshSaveButtonState];
                if (success) {
                    strongSelf.statusLabel.textColor = [UIColor systemGreenColor];
                    strongSelf.statusLabel.text = @"已保存到相册";
                    UINotificationFeedbackGenerator *feedback = [[UINotificationFeedbackGenerator alloc] init];
                    [feedback notificationOccurred:UINotificationFeedbackTypeSuccess];
                } else {
                    strongSelf.statusLabel.textColor = [UIColor systemRedColor];
                    strongSelf.statusLabel.text = [NSString stringWithFormat:@"保存失败：%@",
                                                   error.localizedDescription ?: @"未知错误"];
                }
            });
        }];
    }];
}

/// 点击「识别验证」：在后台用生成的图片调用对应码类的解码接口，并在页面上显示是否识别出与输入一致的码值。
- (void)verifyButtonTapped {
    UIImage *image = self.generatedImage;
    if (!image) {
        return;
    }
    [self dismissKeyboard];
    QCDemoGenerateSymbology symbology = (QCDemoGenerateSymbology)self.selectedSymbologyIndex;
    NSString *payload = [self trimmedPayloadText];
    NSInteger token = ++self.verifyToken;
    self.verifyLabel.textColor = [UIColor secondaryLabelColor];
    self.verifyLabel.text = @"正在进行识别验证…";
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CFTimeInterval begin = CFAbsoluteTimeGetCurrent();
        CGImageRef cgImage = image.CGImage;
        if (cgImage != NULL) {
            CGImageRetain(cgImage);
        }
        NSString *decodedText = nil;
        NSString *failureReason = nil;
        if (cgImage != NULL) {
            QCDemoVerifyGeneratedImage(cgImage, symbology, &decodedText, &failureReason);
            CGImageRelease(cgImage);
        } else {
            failureReason = @"生成的图片没有可用的位图数据";
        }
        double elapsedMs = (CFAbsoluteTimeGetCurrent() - begin) * 1000.0;
        BOOL matched = QCDemoDecodedMatchesPayload(decodedText, payload);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.verifyToken != token) {
                return;
            }
            if (matched) {
                strongSelf.verifyLabel.textColor = [UIColor systemGreenColor];
                strongSelf.verifyLabel.text = [NSString stringWithFormat:@"识别验证通过（%.1f ms）：%@", elapsedMs, decodedText];
            } else {
                strongSelf.verifyLabel.textColor = [UIColor systemRedColor];
                if (decodedText.length > 0) {
                    strongSelf.verifyLabel.text = [NSString stringWithFormat:@"识别验证未通过（%.1f ms）：解码结果为「%@」，与输入不一致",
                                                   elapsedMs, decodedText];
                } else {
                    strongSelf.verifyLabel.text = [NSString stringWithFormat:@"识别验证未通过（%.1f ms）：%@",
                                                   elapsedMs, failureReason ?: @"未识别到码值"];
                }
            }
        });
    });
}

/// 点击「分享」：弹出系统分享面板分享当前生成的码图，iPad 上以 Popover 锚定分享按钮。
- (void)shareButtonTapped {
    UIImage *image = self.generatedImage;
    if (!image) {
        return;
    }
    [self dismissKeyboard];
    UIActivityViewController *activity = [[UIActivityViewController alloc] initWithActivityItems:@[image]
                                                                          applicationActivities:nil];
    UIPopoverPresentationController *popover = activity.popoverPresentationController;
    if (popover != nil) {
        popover.sourceView = self.shareButton;
        popover.sourceRect = self.shareButton.bounds;
    }
    [self presentViewController:activity animated:YES completion:nil];
}

#pragma mark - Data

/// 返回去除首尾空白与换行后的待编码文本。
/// @return 返回整理后的文本。
- (NSString *)trimmedPayloadText {
    NSString *text = self.inputTextView.text ?: @"";
    return [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

/// 按当前选中的码类调用对应的图片生成 API。
/// @param payload 待编码文本。
/// @param error 错误输出。
/// @return 生成成功的图片；失败返回 nil。
- (nullable UIImage *)generateImageWithPayload:(NSString *)payload error:(NSError **)error {
    if (self.selectedSymbologyIndex == QCDemoGenerateSymbologyQRCode) {
        if (self.selectedLegacyStyle != QCQRImageStyleClassic) {
            return QCDemoGenerateStyledQRImageWithPayload(payload,
                                                          [self selectedECLevel],
                                                          [self selectedPixelSize],
                                                          [self selectedMaskPattern],
                                                          [self selectedBoostErrorCorrection],
                                                          [self selectedQRStyle],
                                                          self.selectedLogoImage,
                                                          error);
        }
        return QCDemoGenerateConfiguredQRImageWithPayloadAndFillImages(payload,
                                                                       [self selectedECLevel],
                                                                       [self selectedPixelSize],
                                                                       self.qrQuietZone,
                                                                       self.qrVersion,
                                                                       [self selectedMaskPattern],
                                                                       [self selectedBoostErrorCorrection],
                                                                       self.qrCodeStyle,
                                                                       self.selectedLogoImage,
                                                                       self.selectedForegroundFillImage,
                                                                       self.selectedBackgroundFillImage,
                                                                       error);
    }
    return QCDemoGenerateImageWithPayload(payload,
                                          (QCDemoGenerateSymbology)self.selectedSymbologyIndex,
                                          [self selectedECLevel],
                                          [self selectedPixelSize],
                                          error);
}

@end
