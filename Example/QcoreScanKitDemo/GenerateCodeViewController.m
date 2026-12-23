//
//  GenerateCodeViewController.m
//  QcoreScanKitDemo
//
//  纯 Frame 手动布局，复用 QcoreScanKit 的 QR / OneD / TwoD 图片生成 API，
//  生成结果可预览并通过 Photos 框架写入系统相册。
//

#import "GenerateCodeViewController.h"
#import "QCDemoLayout.h"
#import <Photos/Photos.h>
#import <QcoreScanKit/QcoreScanKit.h>

/// 生成码类索引，顺序与展示的码类按钮一致。
typedef NS_ENUM(NSInteger, QCDemoGenerateSymbology) {
    QCDemoGenerateSymbologyQRCode = 0,
    QCDemoGenerateSymbologyEAN13,
    QCDemoGenerateSymbologyUPCA,
    QCDemoGenerateSymbologyCode128,
    QCDemoGenerateSymbologyCode39,
    QCDemoGenerateSymbologyITF,
    QCDemoGenerateSymbologyCodabar,
    QCDemoGenerateSymbologyPDF417,
    QCDemoGenerateSymbologyDataMatrix,
    QCDemoGenerateSymbologyAztec,
    QCDemoGenerateSymbologyMaxiCode,
    QCDemoGenerateSymbologyWatermark,
};

/// QR 图片尺寸候选（像素），顺序与尺寸分段控件一致。
static const NSInteger kQCDemoQRPixelSizes[5] = {300, 600, 1000, 1500, 2000};

/// QR 纠错等级分段控件顺序：L / M / Q / H。
static const NSInteger kQCDemoQRErrorCorrectionLevels[4] = {
    QCQRErrorCorrectionLevelL,
    QCQRErrorCorrectionLevelM,
    QCQRErrorCorrectionLevelQ,
    QCQRErrorCorrectionLevelH,
};

@interface GenerateCodeViewController () <UITextViewDelegate>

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
/// 图片尺寸分段控件：300 / 600 / 1000 像素。
@property (nonatomic, strong) UISegmentedControl *pixelSizeControl;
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

/// 用生成的图片调用对应码类的解码接口。
/// @param image 生成的码图位图。
/// @param symbology 生成的码类。
/// @param outText 输出：解码到的第一个非空文本；未解码时为 nil。
/// @param outReason 输出：未解码时的原因说明。
static void QCDemoVerifyGeneratedImage(CGImageRef image,
                                       QCDemoGenerateSymbology symbology,
                                       NSString * _Nullable * _Nullable outText,
                                       NSString * _Nullable * _Nullable outReason) {
    NSString *firstText = nil;
    NSString *reason = nil;
    NSError *error = nil;
    if (symbology == QCDemoGenerateSymbologyQRCode) {
        QCQROptions options = QCQROptionsDefault();
        options.multi = NO;
        NSArray<QCQRResult *> *results = QCQRDecodeAll(image, &options, &error);
        for (QCQRResult *item in results) {
            if (item.text.length > 0) {
                firstText = item.text;
                break;
            }
        }
    } else if (symbology >= QCDemoGenerateSymbologyEAN13 && symbology <= QCDemoGenerateSymbologyCodabar) {
        QC1DOptions options = QC1DOptionsDefault();
        NSArray<QC1DResult *> *results = QC1DDecodeAll(image, &options, &error);
        for (QC1DResult *item in results) {
            if (item.text.length > 0) {
                firstText = item.text;
                break;
            }
        }
    } else if (symbology >= QCDemoGenerateSymbologyPDF417 && symbology <= QCDemoGenerateSymbologyAztec) {
        QC2DOptions options = QC2DOptionsDefault();
        NSArray<QC2DResult *> *results = QC2DDecodeAll(image, &options, &error);
        for (QC2DResult *item in results) {
            if (item.text.length > 0) {
                firstText = item.text;
                break;
            }
        }
    } else if (symbology == QCDemoGenerateSymbologyMaxiCode) {
        QCMaxiCodeResult *result = QCMaxiCodeDecode(image, &error);
        if (result.text.length > 0) {
            firstText = result.text;
        }
    } else if (symbology == QCDemoGenerateSymbologyWatermark) {
        QCWatermarkResult *result = QCWatermarkExtract(image, &error);
        if (result.text.length > 0) {
            firstText = result.text;
        }
    }
    if (firstText == nil) {
        reason = error.localizedDescription ?: @"未识别到码值";
    }
    if (outText != NULL) {
        *outText = firstText;
    }
    if (outReason != NULL) {
        *outReason = reason;
    }
}

/// 判断解码文本是否与输入内容一致：完全一致、带校验位 / 起止符的补全（前缀）或包含关系均视为一致。
/// @param decoded 解码文本。
/// @param payload 用户输入内容。
/// @return 一致返回 YES。
static BOOL QCDemoDecodedMatchesPayload(NSString *decoded, NSString *payload) {
    if (decoded.length == 0 || payload.length == 0) {
        return NO;
    }
    if ([decoded isEqualToString:payload]) {
        return YES;
    }
    if ([decoded hasPrefix:payload] || [payload hasPrefix:decoded]) {
        return YES;
    }
    return [decoded containsString:payload];
}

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
        @"任意文本 / URL，自动选择版本，可设置纠错等级与图片尺寸",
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
        @"隐藏式数字水印文本，UTF-8 1–26 字节，生成 600×600 像素载体图"
    ];
    self.selectedSymbologyIndex = QCDemoGenerateSymbologyQRCode;
    self.autoFillText = self.symbologyExamples.firstObject ?: @"";
    [self setupUI];
    [self applySymbologySelection];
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
        self.previewCardView.layer.borderColor = [[UIColor systemGray4Color] colorWithAlphaComponent:0.35].CGColor;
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
    if (!self.qrOptionsCardView.hidden) {
        self.qrOptionsCardView.frame = CGRectMake(left, y, contentWidth, 96.0);
        CGFloat labelWidth = 76.0;
        CGFloat controlLeft = 14.0 + labelWidth;
        CGFloat controlWidth = MAX(contentWidth - controlLeft - 14.0, 40.0);
        self.ecLevelLabel.frame = CGRectMake(14.0, 12.0, labelWidth, 32.0);
        self.ecLevelControl.frame = CGRectMake(controlLeft, 12.0, controlWidth, 32.0);
        self.pixelSizeLabel.frame = CGRectMake(14.0, 52.0, labelWidth, 32.0);
        self.pixelSizeControl.frame = CGRectMake(controlLeft, 52.0, controlWidth, 32.0);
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
    self.contentScrollView = [[UIScrollView alloc] init];
    self.contentScrollView.backgroundColor = [UIColor clearColor];
    self.contentScrollView.alwaysBounceVertical = YES;
    self.contentScrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:self.contentScrollView];

    self.inputSectionLabel = [self makeSectionLabel:@"自定义内容"];
    [self.contentScrollView addSubview:self.inputSectionLabel];

    self.inputCardView = [[UIView alloc] init];
    self.inputCardView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.inputCardView.layer.cornerRadius = 16.0;
    self.inputCardView.layer.masksToBounds = YES;
    [self.contentScrollView addSubview:self.inputCardView];

    self.inputTextView = [[UITextView alloc] init];
    self.inputTextView.backgroundColor = [UIColor clearColor];
    self.inputTextView.textColor = [UIColor labelColor];
    self.inputTextView.font = QCDemoScaledFont(UIFontTextStyleBody, 15.0, UIFontWeightRegular, 17.0);
    self.inputTextView.adjustsFontForContentSizeCategory = YES;
    self.inputTextView.textContainerInset = UIEdgeInsetsMake(10.0, 12.0, 10.0, 12.0);
    self.inputTextView.textContainer.lineFragmentPadding = 0.0;
    self.inputTextView.autocorrectionType = UITextAutocorrectionTypeNo;
    self.inputTextView.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.inputTextView.spellCheckingType = UITextSpellCheckingTypeNo;
    self.inputTextView.delegate = self;
    self.inputTextView.accessibilityLabel = @"自定义内容";
    UIToolbar *toolbar = [[UIToolbar alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 44.0)];
    UIBarButtonItem *flexible = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace
                                                                              target:nil
                                                                              action:nil];
    UIBarButtonItem *doneItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonItemStyleDone
                                                                              target:self
                                                                              action:@selector(dismissKeyboard)];
    toolbar.items = @[flexible, doneItem];
    [toolbar sizeToFit];
    self.inputTextView.inputAccessoryView = toolbar;
    [self.inputCardView addSubview:self.inputTextView];

    self.inputPlaceholderLabel = [[UILabel alloc] init];
    self.inputPlaceholderLabel.font = self.inputTextView.font;
    self.inputPlaceholderLabel.textColor = [UIColor tertiaryLabelColor];
    self.inputPlaceholderLabel.userInteractionEnabled = NO;
    [self.inputCardView addSubview:self.inputPlaceholderLabel];

    self.exampleButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.exampleButton.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    [self.exampleButton setTitle:@"恢复示例" forState:UIControlStateNormal];
    self.exampleButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    self.exampleButton.accessibilityLabel = @"恢复当前码类的默认示例";
    [self.exampleButton addTarget:self action:@selector(exampleButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.contentScrollView addSubview:self.exampleButton];

    self.typeSectionLabel = [self makeSectionLabel:@"码类"];
    [self.contentScrollView addSubview:self.typeSectionLabel];

    self.typeScrollView = [[UIScrollView alloc] init];
    self.typeScrollView.backgroundColor = [UIColor clearColor];
    self.typeScrollView.showsHorizontalScrollIndicator = NO;
    self.typeScrollView.alwaysBounceHorizontal = YES;
    [self.contentScrollView addSubview:self.typeScrollView];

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
    self.typeButtons = [buttons copy];

    self.typeHintLabel = [[UILabel alloc] init];
    self.typeHintLabel.font = [UIFont systemFontOfSize:12.0];
    self.typeHintLabel.textColor = [UIColor secondaryLabelColor];
    self.typeHintLabel.numberOfLines = 2;
    [self.contentScrollView addSubview:self.typeHintLabel];

    self.qrOptionsCardView = [[UIView alloc] init];
    self.qrOptionsCardView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.qrOptionsCardView.layer.cornerRadius = 16.0;
    self.qrOptionsCardView.layer.masksToBounds = YES;
    [self.contentScrollView addSubview:self.qrOptionsCardView];

    self.ecLevelLabel = [[UILabel alloc] init];
    self.ecLevelLabel.font = [UIFont systemFontOfSize:13.0];
    self.ecLevelLabel.textColor = [UIColor secondaryLabelColor];
    self.ecLevelLabel.text = @"纠错等级";
    [self.qrOptionsCardView addSubview:self.ecLevelLabel];

    self.ecLevelControl = [[UISegmentedControl alloc] initWithItems:@[@"L", @"M", @"Q", @"H"]];
    self.ecLevelControl.selectedSegmentIndex = 1;
    self.ecLevelControl.accessibilityLabel = @"QR 纠错等级";
    [self.ecLevelControl addTarget:self action:@selector(qrOptionChanged:) forControlEvents:UIControlEventValueChanged];
    [self.qrOptionsCardView addSubview:self.ecLevelControl];

    self.pixelSizeLabel = [[UILabel alloc] init];
    self.pixelSizeLabel.font = [UIFont systemFontOfSize:13.0];
    self.pixelSizeLabel.textColor = [UIColor secondaryLabelColor];
    self.pixelSizeLabel.text = @"尺寸(px)";
    [self.qrOptionsCardView addSubview:self.pixelSizeLabel];

    self.pixelSizeControl = [[UISegmentedControl alloc] initWithItems:@[@"300", @"600", @"1000", @"1500", @"2000"]];
    self.pixelSizeControl.selectedSegmentIndex = 1;
    self.pixelSizeControl.accessibilityLabel = @"QR 图片尺寸";
    [self.pixelSizeControl addTarget:self action:@selector(qrOptionChanged:) forControlEvents:UIControlEventValueChanged];
    [self.qrOptionsCardView addSubview:self.pixelSizeControl];

    self.previewSectionLabel = [self makeSectionLabel:@"预览"];
    [self.contentScrollView addSubview:self.previewSectionLabel];

    self.previewCardView = [[UIView alloc] init];
    self.previewCardView.backgroundColor = [UIColor whiteColor];
    self.previewCardView.layer.cornerRadius = 16.0;
    self.previewCardView.layer.borderWidth = 1.0;
    self.previewCardView.layer.borderColor = [[UIColor systemGray4Color] colorWithAlphaComponent:0.35].CGColor;
    self.previewCardView.layer.masksToBounds = YES;
    [self.contentScrollView addSubview:self.previewCardView];

    self.previewImageView = [[UIImageView alloc] init];
    self.previewImageView.contentMode = UIViewContentModeScaleAspectFit;
    self.previewImageView.backgroundColor = [UIColor clearColor];
    self.previewImageView.layer.magnificationFilter = kCAFilterNearest;
    self.previewImageView.hidden = YES;
    self.previewImageView.accessibilityLabel = @"生成码图预览";
    [self.previewCardView addSubview:self.previewImageView];

    self.previewPlaceholderLabel = [[UILabel alloc] init];
    self.previewPlaceholderLabel.text = @"点击「生成码图」查看预览";
    self.previewPlaceholderLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    self.previewPlaceholderLabel.textColor = [UIColor systemGray2Color];
    self.previewPlaceholderLabel.textAlignment = NSTextAlignmentCenter;
    [self.previewCardView addSubview:self.previewPlaceholderLabel];

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.font = QCDemoScaledFont(UIFontTextStyleFootnote, 12.5, UIFontWeightRegular, 14.0);
    self.statusLabel.textColor = [UIColor secondaryLabelColor];
    self.statusLabel.numberOfLines = 2;
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    [self.contentScrollView addSubview:self.statusLabel];

    self.generateButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.generateButton.titleLabel.font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
    self.generateButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    [self.generateButton setTitle:@"生成码图" forState:UIControlStateNormal];
    [self.generateButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.generateButton.backgroundColor = [UIColor systemBlueColor];
    self.generateButton.layer.cornerRadius = 14.0;
    self.generateButton.layer.masksToBounds = YES;
    [self.generateButton addTarget:self action:@selector(generateButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.contentScrollView addSubview:self.generateButton];

    self.saveButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.saveButton.titleLabel.font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
    self.saveButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    [self.saveButton setTitle:@"保存到相册" forState:UIControlStateNormal];
    [self.saveButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.saveButton.backgroundColor = [UIColor systemGrayColor];
    self.saveButton.layer.cornerRadius = 14.0;
    self.saveButton.layer.masksToBounds = YES;
    [self.saveButton addTarget:self action:@selector(saveButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.contentScrollView addSubview:self.saveButton];

    self.verifyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.verifyButton.titleLabel.font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
    self.verifyButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    [self.verifyButton setTitle:@"识别验证" forState:UIControlStateNormal];
    [self.verifyButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.verifyButton.backgroundColor = [UIColor systemGrayColor];
    self.verifyButton.layer.cornerRadius = 14.0;
    self.verifyButton.layer.masksToBounds = YES;
    self.verifyButton.accessibilityLabel = @"识别验证生成的码图";
    [self.verifyButton addTarget:self action:@selector(verifyButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.contentScrollView addSubview:self.verifyButton];

    self.shareButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.shareButton.titleLabel.font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
    self.shareButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    [self.shareButton setTitle:@"分享" forState:UIControlStateNormal];
    [self.shareButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.shareButton.backgroundColor = [UIColor systemGrayColor];
    self.shareButton.layer.cornerRadius = 14.0;
    self.shareButton.layer.masksToBounds = YES;
    self.shareButton.accessibilityLabel = @"分享生成的码图";
    [self.shareButton addTarget:self action:@selector(shareButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.contentScrollView addSubview:self.shareButton];

    self.verifyLabel = [[UILabel alloc] init];
    self.verifyLabel.font = QCDemoScaledFont(UIFontTextStyleFootnote, 12.5, UIFontWeightRegular, 14.0);
    self.verifyLabel.textColor = [UIColor secondaryLabelColor];
    self.verifyLabel.numberOfLines = 3;
    [self.contentScrollView addSubview:self.verifyLabel];

    [self refreshSaveButtonState];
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
    return (QCQRErrorCorrectionLevel)kQCDemoQRErrorCorrectionLevels[index];
}

/// 当前选中的 QR 图片尺寸（像素）。
/// @return 图片边长像素。
- (NSInteger)selectedPixelSize {
    NSInteger index = self.pixelSizeControl.selectedSegmentIndex;
    if (index < 0 || index >= 5) {
        index = 1;
    }
    return kQCDemoQRPixelSizes[index];
}

/// 切换 QR 纠错等级或尺寸后，若当前已有预览则按新选项重新生成。
/// @param sender 分段控件。
- (void)qrOptionChanged:(UISegmentedControl *)sender {
    (void)sender;
    if ([self trimmedPayloadText].length == 0) {
        return;
    }
    [self generatePreviewWithScroll:NO];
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
    QCDemoGenerateSymbology symbology = (QCDemoGenerateSymbology)self.selectedSymbologyIndex;
    if (symbology == QCDemoGenerateSymbologyQRCode) {
        QCQRGenerateOptions options = QCQRGenerateOptionsDefault();
        options.errorCorrectionLevel = [self selectedECLevel];
        options.pixelSize = (int)[self selectedPixelSize];
        options.quietZone = 4;
        return [UIImage qc_imageWithQRText:payload options:&options error:error];
    }
    if (symbology >= QCDemoGenerateSymbologyEAN13 && symbology <= QCDemoGenerateSymbologyCodabar) {
        QC1DBarcodeType type = QC1DBarcodeTypeEAN13;
        switch (symbology) {
            case QCDemoGenerateSymbologyEAN13: type = QC1DBarcodeTypeEAN13; break;
            case QCDemoGenerateSymbologyUPCA: type = QC1DBarcodeTypeUPCA; break;
            case QCDemoGenerateSymbologyCode128: type = QC1DBarcodeTypeCode128; break;
            case QCDemoGenerateSymbologyCode39: type = QC1DBarcodeTypeCode39; break;
            case QCDemoGenerateSymbologyITF: type = QC1DBarcodeTypeITF; break;
            case QCDemoGenerateSymbologyCodabar: type = QC1DBarcodeTypeCodabar; break;
            default: break;
        }
        QC1DGenerateOptions options = QC1DGenerateOptionsDefault();
        options.quietZone = 10;
        options.moduleWidth = 3;
        options.height = 120;
        CGImageRef cgImage = QC1DCreateImage(payload, type, &options, error);
        if (!cgImage) {
            return nil;
        }
        UIImage *image = [UIImage imageWithCGImage:cgImage];
        CGImageRelease(cgImage);
        return image;
    }
    if (symbology >= QCDemoGenerateSymbologyPDF417 && symbology <= QCDemoGenerateSymbologyAztec) {
        QC2DBarcodeType type = QC2DBarcodeTypePDF417;
        if (symbology == QCDemoGenerateSymbologyDataMatrix) {
            type = QC2DBarcodeTypeDataMatrix;
        } else if (symbology == QCDemoGenerateSymbologyAztec) {
            type = QC2DBarcodeTypeAztec;
        }
        QC2DGenerateOptions options = QC2DGenerateOptionsDefault();
        options.scale = 6;
        options.quietZone = 4;
        CGImageRef cgImage = QC2DCreateImage(payload, type, &options, error);
        if (!cgImage) {
            return nil;
        }
        UIImage *image = [UIImage imageWithCGImage:cgImage];
        CGImageRelease(cgImage);
        return image;
    }
    if (symbology == QCDemoGenerateSymbologyMaxiCode) {
        QCMaxiCodeGenerateOptions options = QCMaxiCodeGenerateOptionsDefault();
        options.mode = QCMaxiCodeMode4;
        options.scale = 8;
        options.quietZone = 2;
        CGImageRef cgImage = QCMaxiCodeCreateImage(payload, &options, error);
        if (!cgImage) {
            return nil;
        }
        UIImage *image = [UIImage imageWithCGImage:cgImage];
        CGImageRelease(cgImage);
        return image;
    }
    if (symbology == QCDemoGenerateSymbologyWatermark) {
        NSData *pngData = QCWatermarkGeneratePNGData(payload, 0, 0, NULL, error);
        if (!pngData) {
            return nil;
        }
        UIImage *image = [UIImage imageWithData:pngData];
        if (!image && error) {
            *error = [NSError errorWithDomain:@"QcoreScanKitDemoGenerate"
                                         code:2
                                     userInfo:@{NSLocalizedDescriptionKey: @"水印图片数据解析失败"}];
        }
        return image;
    }
    if (error) {
        *error = [NSError errorWithDomain:@"QcoreScanKitDemoGenerate"
                                     code:1
                                 userInfo:@{NSLocalizedDescriptionKey: @"不支持的码类"}];
    }
    return nil;
}

@end
