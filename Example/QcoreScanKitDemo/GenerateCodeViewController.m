//
//  GenerateCodeViewController.m
//  QcoreScanKitDemo
//
//  纯 Frame 手动布局，复用 QcoreScanKit 的 QR / OneD / TwoD 图片生成 API，
//  生成结果可预览并通过 Photos 框架写入系统相册。
//

#import "GenerateCodeViewController.h"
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
/// 生成/保存状态提示。
@property (nonatomic, strong) UILabel *statusLabel;
/// 生成码图按钮。
@property (nonatomic, strong) UIButton *generateButton;
/// 保存到相册按钮。
@property (nonatomic, strong) UIButton *saveButton;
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
        @"任意文本 / URL，自动选择版本，输出 600×600 像素",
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

/// 移除键盘通知监听，避免页面释放后仍收到回调。
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

/// 视图完成布局后同步滚动容器与所有子控件的 Frame。
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGFloat width = CGRectGetWidth(self.view.bounds);
    CGFloat horizontalInset = 20.0;
    CGFloat left = horizontalInset + insets.left;
    CGFloat contentWidth = MAX(0.0, width - left - horizontalInset - insets.right);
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
    y = CGRectGetMaxY(self.typeHintLabel.frame) + 16.0;

    self.previewSectionLabel.frame = CGRectMake(left + 4.0, y, contentWidth - 8.0, 20.0);
    y = CGRectGetMaxY(self.previewSectionLabel.frame) + 10.0;
    self.previewCardView.frame = CGRectMake(left, y, contentWidth, 238.0);
    self.previewImageView.frame = CGRectMake(14.0, 14.0, contentWidth - 28.0, 210.0);
    self.previewPlaceholderLabel.frame = CGRectMake(14.0, (238.0 - 22.0) * 0.5, contentWidth - 28.0, 22.0);
    y = CGRectGetMaxY(self.previewCardView.frame) + 10.0;

    self.statusLabel.frame = CGRectMake(left + 4.0, y, contentWidth - 8.0, 40.0);
    y = CGRectGetMaxY(self.statusLabel.frame) + 10.0;

    CGFloat gap = 12.0;
    CGFloat buttonWidth = (contentWidth - gap) * 0.5;
    self.generateButton.frame = CGRectMake(left, y, buttonWidth, 50.0);
    self.saveButton.frame = CGRectMake(left + buttonWidth + gap, y, buttonWidth, 50.0);
    y = CGRectGetMaxY(self.generateButton.frame) + 24.0;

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
    self.inputTextView.font = [UIFont systemFontOfSize:15.0];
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
    self.inputPlaceholderLabel.font = [UIFont systemFontOfSize:15.0];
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
    self.statusLabel.font = [UIFont systemFontOfSize:12.5];
    self.statusLabel.textColor = [UIColor secondaryLabelColor];
    self.statusLabel.numberOfLines = 2;
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    [self.contentScrollView addSubview:self.statusLabel];

    self.generateButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.generateButton.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    [self.generateButton setTitle:@"生成码图" forState:UIControlStateNormal];
    [self.generateButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.generateButton.backgroundColor = [UIColor systemBlueColor];
    self.generateButton.layer.cornerRadius = 14.0;
    self.generateButton.layer.masksToBounds = YES;
    [self.generateButton addTarget:self action:@selector(generateButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.contentScrollView addSubview:self.generateButton];

    self.saveButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.saveButton.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    [self.saveButton setTitle:@"保存到相册" forState:UIControlStateNormal];
    [self.saveButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.saveButton.backgroundColor = [UIColor systemGrayColor];
    self.saveButton.layer.cornerRadius = 14.0;
    self.saveButton.layer.masksToBounds = YES;
    [self.saveButton addTarget:self action:@selector(saveButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.contentScrollView addSubview:self.saveButton];
    [self refreshSaveButtonState];
}

/// 创建分组标题标签。
/// @param text 标题文本。
/// @return 返回配置完成的标签。
- (UILabel *)makeSectionLabel:(NSString *)text {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    label.textColor = [UIColor secondaryLabelColor];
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
    [self updateInputPlaceholder];
    [self updateExampleButtonState];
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
}

/// 清空预览并恢复保存按钮为不可用状态。
/// @param message 状态提示文案。
- (void)invalidatePreviewWithMessage:(NSString *)message {
    self.generatedImage = nil;
    self.previewImageView.image = nil;
    self.previewImageView.hidden = YES;
    self.previewPlaceholderLabel.hidden = NO;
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
    if (index < 0 || index >= (NSInteger)self.symbologyTitles.count ||
        index == self.selectedSymbologyIndex) {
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
    [self.typeScrollView scrollRectToVisible:sender.frame animated:YES];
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
                                       CGRectGetMaxY(self.generateButton.frame) - targetTop + 16.0);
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
        options.errorCorrectionLevel = QCQRErrorCorrectionLevelM;
        options.pixelSize = 600;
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
