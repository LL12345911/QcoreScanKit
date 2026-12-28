//
//  QCQRCodeStyleEditorViewController.m
//  QcoreScanKitDemo
//
//  QR 可配置样式编辑器实现：所有控件使用 Auto Layout + 纵向滚动，窄屏无裁切。
//

#import "QCQRCodeStyleEditorViewController.h"
#import "QCDemoGenerateSupport.h"
#import <PhotosUI/PhotosUI.h>

@interface QCQRCodeStyleEditorViewController () <PHPickerViewControllerDelegate>
@end

@implementation QCQRCodeStyleEditorViewController {
    NSString *_payload;
    QCQRCodeStyle _style;
    UIImage *_logoImage;
    QCQRGenerateOptions _baseOptions;
    QCQRCodeStyleEditorApplyHandler _applyHandler;
    NSInteger _quietZone;
    NSInteger _version;
    CGFloat _lastLogoScale;
    NSString *_activePresetKey;

    UIScrollView *_scrollView;
    UIStackView *_contentStack;
    UIImageView *_previewImageView;
    UILabel *_previewPlaceholderLabel;
    UILabel *_statusLabel;
    NSArray<UIButton *> *_presetButtons;
    UISegmentedControl *_moduleShapeControl;
    UISegmentedControl *_eyeFrameControl;
    UISegmentedControl *_eyeBallControl;
    UISegmentedControl *_dotFillModeControl;
    UIColorWell *_dotStartWell;
    UIColorWell *_dotEndWell;
    UISlider *_angleSlider;
    UILabel *_angleValueLabel;
    UISwitch *_customEyeSwitch;
    UIColorWell *_eyeFrameWell;
    UIColorWell *_eyeBallWell;
    UIColorWell *_backgroundWell;
    UISwitch *_logoSwitch;
    UIImageView *_logoImageView;
    UIButton *_logoSelectButton;
    UIButton *_logoDefaultButton;
    UISegmentedControl *_logoShapeControl;
    UISlider *_logoScaleSlider;
    UILabel *_logoScaleValueLabel;
    UISlider *_logoPaddingSlider;
    UILabel *_logoPaddingValueLabel;
    UIColorWell *_logoBackgroundWell;
    UIStepper *_quietZoneStepper;
    UILabel *_quietZoneValueLabel;
    UIStepper *_versionStepper;
    UILabel *_versionValueLabel;
}

#pragma mark - Life Cycle

- (instancetype)initWithPayload:(NSString *)payload
                          style:(QCQRCodeStyle)style
                      logoImage:(nullable UIImage *)logoImage
                         options:(QCQRGenerateOptions)options
                   applyHandler:(QCQRCodeStyleEditorApplyHandler)applyHandler {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _payload = [payload copy] ?: @"";
        _style = style;
        _logoImage = logoImage;
        _baseOptions = options;
        _applyHandler = [applyHandler copy];
        _quietZone = MIN(MAX(0, options.quietZone), 32);
        _version = MIN(MAX(0, options.version), 40);
        _lastLogoScale = (style.logoScale > 0.0) ? MIN(MAX(0.06, style.logoScale), 0.35) : 0.22;
        _activePresetKey = [self matchedPresetKeyForStyle:style];
    }
    return self;
}

#pragma mark - Style Helpers

static BOOL QCQRStyleColorEqual(QCQRColor a, QCQRColor b) {
    return fabs(a.red - b.red) < 0.0005 && fabs(a.green - b.green) < 0.0005 &&
           fabs(a.blue - b.blue) < 0.0005 && fabs(a.alpha - b.alpha) < 0.0005;
}

static BOOL QCQRStyleFillEqual(QCQRColorFill a, QCQRColorFill b) {
    if (a.mode != b.mode) {
        return NO;
    }
    if (!QCQRStyleColorEqual(a.startColor, b.startColor)) {
        return NO;
    }
    if (a.mode == QCQRColorFillModeLinearGradient) {
        return QCQRStyleColorEqual(a.endColor, b.endColor) && fabs(a.angle - b.angle) < 0.05;
    }
    return YES;
}

static BOOL QCQRStyleEqual(QCQRCodeStyle a, QCQRCodeStyle b) {
    if (a.moduleShape != b.moduleShape || a.eyeFrameShape != b.eyeFrameShape ||
        a.eyeBallShape != b.eyeBallShape || a.customEyeColors != b.customEyeColors ||
        a.logoShape != b.logoShape) {
        return NO;
    }
    if (fabs(a.logoScale - b.logoScale) > 0.0005 || fabs(a.logoPadding - b.logoPadding) > 0.0005) {
        return NO;
    }
    if (!QCQRStyleColorEqual(a.logoBackgroundColor, b.logoBackgroundColor)) {
        return NO;
    }
    if (!QCQRStyleFillEqual(a.dotFill, b.dotFill) || !QCQRStyleFillEqual(a.backgroundFill, b.backgroundFill)) {
        return NO;
    }
    if (a.customEyeColors) {
        return QCQRStyleFillEqual(a.eyeFrameFill, b.eyeFrameFill) &&
               QCQRStyleFillEqual(a.eyeBallFill, b.eyeBallFill);
    }
    return YES;
}

static UIColor *QCQRUIColorFromColor(QCQRColor color) {
    return [UIColor colorWithRed:MIN(MAX(color.red, 0.0), 1.0)
                           green:MIN(MAX(color.green, 0.0), 1.0)
                            blue:MIN(MAX(color.blue, 0.0), 1.0)
                           alpha:1.0];
}

static QCQRColor QCQRColorFromUIColor(UIColor *color) {
    if (color == nil) {
        return QCQRColorMake(0.0, 0.0, 0.0, 1.0);
    }
    CGFloat r = 0.0, g = 0.0, b = 0.0, a = 1.0;
    if ([color getRed:&r green:&g blue:&b alpha:&a]) {
        return QCQRColorMake(r, g, b, a);
    }
    CGFloat w = 0.0;
    if ([color getWhite:&w alpha:&a]) {
        return QCQRColorMake(w, w, w, a);
    }
    CGColorRef cgColor = color.CGColor;
    size_t count = cgColor != NULL ? CGColorGetNumberOfComponents(cgColor) : 0;
    const CGFloat *components = cgColor != NULL ? CGColorGetComponents(cgColor) : NULL;
    if (components != NULL && count >= 4) {
        return QCQRColorMake(components[0], components[1], components[2], components[3]);
    }
    if (components != NULL && count == 2) {
        return QCQRColorMake(components[0], components[0], components[0], components[1]);
    }
    return QCQRColorMake(0.0, 0.0, 0.0, 1.0);
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)presetDefinitions {
    return @[
        @{ @"key": @"classic", @"title": @"经典" },
        @{ @"key": @"rounded", @"title": @"圆点" },
        @{ @"key": @"ocean", @"title": @"海洋" },
        @{ @"key": @"sunset", @"title": @"日落" },
        @{ @"key": @"forest", @"title": @"森林" },
        @{ @"key": @"violet", @"title": @"紫罗兰" },
        @{ @"key": @"bars", @"title": @"条码" },
        @{ @"key": @"midnight", @"title": @"午夜" },
    ];
}

- (nullable NSString *)matchedPresetKeyForStyle:(QCQRCodeStyle)style {
    for (NSDictionary<NSString *, NSString *> *preset in [self presetDefinitions]) {
        QCQRCodeStyle candidate = QCQRCodeStylePreset(preset[@"key"]);
        if (QCQRStyleEqual(style, candidate)) {
            return preset[@"key"];
        }
    }
    return nil;
}

/// 当前用于预览/生成的 Logo：选择过相册图片则用相册图片，否则回退内置默认 Logo。
- (UIImage *)resolvedLogoImage {
    return _logoImage ?: QCDemoGenerateDefaultQRLogoImage();
}

#pragma mark - View Life Cycle

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"二维码样式";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"取消"
                                                                             style:UIBarButtonItemStylePlain
                                                                            target:self
                                                                            action:@selector(cancelTapped)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"应用"
                                                                              style:UIBarButtonItemStyleDone
                                                                             target:self
                                                                             action:@selector(applyTapped)];
    [self setupViewHierarchy];
    [self syncControlsFromStyle];
    [self refreshPresetSelection];
    [self refreshPreviewNow];
}

- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
}

#pragma mark - UI Construction

- (void)setupViewHierarchy {
    _scrollView = [[UIScrollView alloc] init];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView.alwaysBounceVertical = YES;
    _scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:_scrollView];

    UIView *contentView = [[UIView alloc] init];
    contentView.translatesAutoresizingMaskIntoConstraints = NO;
    [_scrollView addSubview:contentView];

    _contentStack = [[UIStackView alloc] init];
    _contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    _contentStack.axis = UILayoutConstraintAxisVertical;
    _contentStack.alignment = UIStackViewAlignmentFill;
    _contentStack.spacing = 14.0;
    [contentView addSubview:_contentStack];

    [NSLayoutConstraint activateConstraints:@[
        [_scrollView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [_scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [contentView.topAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.topAnchor],
        [contentView.leadingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.leadingAnchor],
        [contentView.trailingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.trailingAnchor],
        [contentView.bottomAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.bottomAnchor],
        [contentView.widthAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.widthAnchor],

        [_contentStack.topAnchor constraintEqualToAnchor:contentView.topAnchor constant:16.0],
        [_contentStack.bottomAnchor constraintEqualToAnchor:contentView.bottomAnchor constant:-24.0],
        [_contentStack.centerXAnchor constraintEqualToAnchor:contentView.centerXAnchor],
        [_contentStack.widthAnchor constraintLessThanOrEqualToConstant:620.0],
    ]];
    NSLayoutConstraint *stackWidth = [_contentStack.widthAnchor constraintEqualToAnchor:contentView.widthAnchor
                                                                                constant:-40.0];
    stackWidth.priority = UILayoutPriorityDefaultHigh;
    stackWidth.active = YES;

    // 顶部实时预览
    UIView *previewContainer = [[UIView alloc] init];
    previewContainer.backgroundColor = [UIColor whiteColor];
    previewContainer.layer.cornerRadius = 16.0;
    previewContainer.layer.borderWidth = 1.0;
    previewContainer.layer.borderColor = [[UIColor systemGray4Color] colorWithAlphaComponent:0.35].CGColor;
    previewContainer.layer.masksToBounds = YES;
    previewContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [previewContainer.heightAnchor constraintEqualToConstant:230.0],
    ]];

    _previewImageView = [[UIImageView alloc] init];
    _previewImageView.translatesAutoresizingMaskIntoConstraints = NO;
    _previewImageView.contentMode = UIViewContentModeScaleAspectFit;
    _previewImageView.image = nil;
    [previewContainer addSubview:_previewImageView];

    _previewPlaceholderLabel = [[UILabel alloc] init];
    _previewPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _previewPlaceholderLabel.text = @"请输入编码内容后查看样式预览";
    _previewPlaceholderLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    _previewPlaceholderLabel.textColor = [UIColor systemGray2Color];
    _previewPlaceholderLabel.textAlignment = NSTextAlignmentCenter;
    _previewPlaceholderLabel.numberOfLines = 0;
    [previewContainer addSubview:_previewPlaceholderLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_previewImageView.topAnchor constraintEqualToAnchor:previewContainer.topAnchor constant:12.0],
        [_previewImageView.leadingAnchor constraintEqualToAnchor:previewContainer.leadingAnchor constant:12.0],
        [_previewImageView.trailingAnchor constraintEqualToAnchor:previewContainer.trailingAnchor constant:-12.0],
        [_previewImageView.bottomAnchor constraintEqualToAnchor:previewContainer.bottomAnchor constant:-12.0],
        [_previewPlaceholderLabel.centerYAnchor constraintEqualToAnchor:previewContainer.centerYAnchor],
        [_previewPlaceholderLabel.leadingAnchor constraintEqualToAnchor:previewContainer.leadingAnchor constant:20.0],
        [_previewPlaceholderLabel.trailingAnchor constraintEqualToAnchor:previewContainer.trailingAnchor constant:-20.0],
    ]];
    [_contentStack addArrangedSubview:previewContainer];

    _statusLabel = [[UILabel alloc] init];
    _statusLabel.font = [UIFont systemFontOfSize:12.5];
    _statusLabel.textColor = [UIColor secondaryLabelColor];
    _statusLabel.textAlignment = NSTextAlignmentCenter;
    _statusLabel.numberOfLines = 2;
    _statusLabel.text = @"正在生成预览…";
    [_contentStack addArrangedSubview:_statusLabel];

    [self buildPresetSection];
    [self buildShapeSection];
    [self buildColorSection];
    [self buildLogoSection];
    [self buildParameterSection];

    UIButton *applyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [applyButton setTitle:@"应用样式" forState:UIControlStateNormal];
    applyButton.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    [applyButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    applyButton.backgroundColor = [UIColor systemBlueColor];
    applyButton.layer.cornerRadius = 14.0;
    applyButton.layer.masksToBounds = YES;
    applyButton.translatesAutoresizingMaskIntoConstraints = NO;
    [applyButton.heightAnchor constraintEqualToConstant:48.0].active = YES;
    [applyButton addTarget:self action:@selector(applyTapped) forControlEvents:UIControlEventTouchUpInside];
    [_contentStack addArrangedSubview:applyButton];
}

- (UILabel *)makeGroupTitle:(NSString *)text {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    label.textColor = [UIColor labelColor];
    return label;
}

- (UILabel *)makeRowTitle:(NSString *)text {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = [UIFont systemFontOfSize:13.0];
    label.textColor = [UIColor secondaryLabelColor];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return label;
}

- (UIStackView *)makeRowWithTitle:(NSString *)title control:(UIView *)control {
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 10.0;
    UILabel *label = [self makeRowTitle:title];
    [label.widthAnchor constraintGreaterThanOrEqualToConstant:78.0].active = YES;
    [row addArrangedSubview:label];
    [row addArrangedSubview:control];
    return row;
}

- (UIView *)makeCardWithViews:(NSArray<UIView *> *)views {
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:views];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10.0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 14.0;
    card.layer.masksToBounds = YES;
    [card addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:12.0],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12.0],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12.0],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12.0],
    ]];
    return card;
}

- (void)buildPresetSection {
    UIScrollView *presetScroll = [[UIScrollView alloc] init];
    presetScroll.showsHorizontalScrollIndicator = NO;
    presetScroll.alwaysBounceHorizontal = YES;
    UIStackView *presetStack = [[UIStackView alloc] init];
    presetStack.axis = UILayoutConstraintAxisHorizontal;
    presetStack.alignment = UIStackViewAlignmentCenter;
    presetStack.spacing = 8.0;
    presetStack.translatesAutoresizingMaskIntoConstraints = NO;
    presetScroll.translatesAutoresizingMaskIntoConstraints = NO;
    [presetScroll addSubview:presetStack];
    [NSLayoutConstraint activateConstraints:@[
        [presetStack.topAnchor constraintEqualToAnchor:presetScroll.contentLayoutGuide.topAnchor constant:2.0],
        [presetStack.bottomAnchor constraintEqualToAnchor:presetScroll.contentLayoutGuide.bottomAnchor constant:-2.0],
        [presetStack.leadingAnchor constraintEqualToAnchor:presetScroll.contentLayoutGuide.leadingAnchor],
        [presetStack.trailingAnchor constraintEqualToAnchor:presetScroll.contentLayoutGuide.trailingAnchor],
        [presetStack.heightAnchor constraintEqualToAnchor:presetScroll.frameLayoutGuide.heightAnchor constant:-4.0],
        [presetScroll.heightAnchor constraintEqualToConstant:38.0],
    ]];
    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    NSArray<NSDictionary<NSString *, NSString *> *> *defs = [self presetDefinitions];
    for (NSUInteger index = 0; index < defs.count; index++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        [button setTitle:defs[index][@"title"] forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        button.layer.cornerRadius = 16.0;
        button.layer.masksToBounds = YES;
        button.tag = (NSInteger)index;
        button.translatesAutoresizingMaskIntoConstraints = NO;
        [button.widthAnchor constraintGreaterThanOrEqualToConstant:54.0].active = YES;
        [button.heightAnchor constraintEqualToConstant:32.0].active = YES;
        button.accessibilityLabel = [NSString stringWithFormat:@"样式预设 %@", defs[index][@"title"]];
        [button addTarget:self action:@selector(presetTapped:) forControlEvents:UIControlEventTouchUpInside];
        [presetStack addArrangedSubview:button];
        [buttons addObject:button];
    }
    _presetButtons = [buttons copy];
    UIView *card = [self makeCardWithViews:@[[self makeGroupTitle:@"预设模板"], presetScroll]];
    [_contentStack addArrangedSubview:card];
}

- (void)buildShapeSection {
    _moduleShapeControl = [[UISegmentedControl alloc] initWithItems:@[@"方形", @"圆角", @"圆形", @"菱形", @"星形", @"横条"]];
    _moduleShapeControl.accessibilityLabel = @"码点形状";
    [_moduleShapeControl addTarget:self action:@selector(moduleShapeChanged:) forControlEvents:UIControlEventValueChanged];
    _eyeFrameControl = [[UISegmentedControl alloc] initWithItems:@[@"方形", @"圆角", @"圆形", @"菱形"]];
    _eyeFrameControl.accessibilityLabel = @"码眼外框形状";
    [_eyeFrameControl addTarget:self action:@selector(eyeFrameChanged:) forControlEvents:UIControlEventValueChanged];
    _eyeBallControl = [[UISegmentedControl alloc] initWithItems:@[@"方形", @"圆角", @"圆形", @"菱形"]];
    _eyeBallControl.accessibilityLabel = @"码眼内点形状";
    [_eyeBallControl addTarget:self action:@selector(eyeBallChanged:) forControlEvents:UIControlEventValueChanged];

    UIView *card = [self makeCardWithViews:@[
        [self makeGroupTitle:@"码点与码眼形状"],
        [self makeRowWithTitle:@"码点" control:_moduleShapeControl],
        [self makeRowWithTitle:@"码眼外框" control:_eyeFrameControl],
        [self makeRowWithTitle:@"码眼内点" control:_eyeBallControl],
    ]];
    [_contentStack addArrangedSubview:card];
}

- (UIColorWell *)makeColorWellWithAccessibilityLabel:(NSString *)label action:(SEL)action {
    UIColorWell *well = [[UIColorWell alloc] init];
    well.supportsAlpha = NO;
    well.translatesAutoresizingMaskIntoConstraints = NO;
    [well.widthAnchor constraintEqualToConstant:32.0].active = YES;
    [well.heightAnchor constraintEqualToConstant:32.0].active = YES;
    well.accessibilityLabel = label;
    [well addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    return well;
}

- (UIStackView *)makeColorRowWithTitle:(NSString *)title
                                wells:(NSArray<UIColorWell *> *)wells
                              extras:(NSArray<UIView *> *)extras {
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 10.0;
    UILabel *label = [self makeRowTitle:title];
    [row addArrangedSubview:label];
    for (UIView *view in wells) {
        [row addArrangedSubview:view];
    }
    for (UIView *view in extras) {
        [row addArrangedSubview:view];
    }
    return row;
}

- (void)buildColorSection {
    _dotFillModeControl = [[UISegmentedControl alloc] initWithItems:@[@"纯色", @"线性渐变"]];
    _dotFillModeControl.accessibilityLabel = @"码点填充方式";
    [_dotFillModeControl addTarget:self action:@selector(dotFillModeChanged:) forControlEvents:UIControlEventValueChanged];

    _dotStartWell = [self makeColorWellWithAccessibilityLabel:@"码点起始颜色" action:@selector(dotStartColorChanged:)];
    _dotEndWell = [self makeColorWellWithAccessibilityLabel:@"码点结束颜色" action:@selector(dotEndColorChanged:)];

    UILabel *arrowLabel = [[UILabel alloc] init];
    arrowLabel.text = @"→";
    arrowLabel.textColor = [UIColor tertiaryLabelColor];
    arrowLabel.font = [UIFont systemFontOfSize:14.0];
    [arrowLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _angleValueLabel = [[UILabel alloc] init];
    _angleValueLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightRegular];
    _angleValueLabel.textColor = [UIColor secondaryLabelColor];
    _angleValueLabel.textAlignment = NSTextAlignmentRight;
    _angleValueLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_angleValueLabel.widthAnchor constraintEqualToConstant:46.0].active = YES;

    _angleSlider = [[UISlider alloc] init];
    _angleSlider.minimumValue = 0.0;
    _angleSlider.maximumValue = 360.0;
    _angleSlider.accessibilityLabel = @"渐变角度";
    [_angleSlider addTarget:self action:@selector(angleChanged:) forControlEvents:UIControlEventValueChanged];

    _customEyeSwitch = [[UISwitch alloc] init];
    _customEyeSwitch.accessibilityLabel = @"自定义码眼颜色";
    [_customEyeSwitch addTarget:self action:@selector(customEyeSwitchChanged:) forControlEvents:UIControlEventValueChanged];

    _eyeFrameWell = [self makeColorWellWithAccessibilityLabel:@"码眼外框颜色" action:@selector(eyeFrameColorChanged:)];
    _eyeBallWell = [self makeColorWellWithAccessibilityLabel:@"码眼内点颜色" action:@selector(eyeBallColorChanged:)];
    _backgroundWell = [self makeColorWellWithAccessibilityLabel:@"背景颜色" action:@selector(backgroundChanged:)];

    NSArray<UIView *> *dotColorCard = @[
        [self makeGroupTitle:@"颜色"],
        [self makeRowWithTitle:@"码点填充" control:_dotFillModeControl],
        [self makeColorRowWithTitle:@"码点颜色" wells:@[_dotStartWell, arrowLabel, _dotEndWell] extras:@[]],
        [self makeColorRowWithTitle:@"渐变角度" wells:@[] extras:@[_angleSlider, _angleValueLabel]],
        [self makeRowWithTitle:@"自定义码眼" control:_customEyeSwitch],
        [self makeColorRowWithTitle:@"外框 / 内点" wells:@[_eyeFrameWell, _eyeBallWell] extras:@[]],
        [self makeColorRowWithTitle:@"背景颜色" wells:@[_backgroundWell] extras:@[]],
    ];
    UIView *card = [self makeCardWithViews:dotColorCard];
    [_contentStack addArrangedSubview:card];
}

- (void)buildLogoSection {
    _logoSwitch = [[UISwitch alloc] init];
    _logoSwitch.accessibilityLabel = @"显示中心 Logo";
    [_logoSwitch addTarget:self action:@selector(logoSwitchChanged:) forControlEvents:UIControlEventValueChanged];

    _logoImageView = [[UIImageView alloc] init];
    _logoImageView.contentMode = UIViewContentModeScaleAspectFit;
    _logoImageView.backgroundColor = [UIColor tertiarySystemFillColor];
    _logoImageView.layer.cornerRadius = 10.0;
    _logoImageView.layer.masksToBounds = YES;
    _logoImageView.layer.borderWidth = 1.0;
    _logoImageView.layer.borderColor = [[UIColor separatorColor] colorWithAlphaComponent:0.55].CGColor;
    _logoImageView.translatesAutoresizingMaskIntoConstraints = NO;
    [_logoImageView.widthAnchor constraintEqualToConstant:48.0].active = YES;
    [_logoImageView.heightAnchor constraintEqualToConstant:48.0].active = YES;

    _logoSelectButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_logoSelectButton setTitle:@"选择 Logo" forState:UIControlStateNormal];
    _logoSelectButton.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    _logoSelectButton.backgroundColor = [UIColor secondarySystemFillColor];
    _logoSelectButton.layer.cornerRadius = 9.0;
    _logoSelectButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_logoSelectButton.heightAnchor constraintEqualToConstant:34.0].active = YES;
    [_logoSelectButton addTarget:self action:@selector(logoSelectTapped) forControlEvents:UIControlEventTouchUpInside];

    _logoDefaultButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_logoDefaultButton setTitle:@"默认 Logo" forState:UIControlStateNormal];
    _logoDefaultButton.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    _logoDefaultButton.backgroundColor = [UIColor secondarySystemFillColor];
    _logoDefaultButton.layer.cornerRadius = 9.0;
    _logoDefaultButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_logoDefaultButton.heightAnchor constraintEqualToConstant:34.0].active = YES;
    [_logoDefaultButton addTarget:self action:@selector(logoDefaultTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *logoButtonRow = [[UIStackView alloc] initWithArrangedSubviews:@[_logoSelectButton, _logoDefaultButton]];
    logoButtonRow.axis = UILayoutConstraintAxisHorizontal;
    logoButtonRow.spacing = 8.0;
    logoButtonRow.distribution = UIStackViewDistributionFillEqually;

    UIStackView *logoSummaryRow = [[UIStackView alloc] initWithArrangedSubviews:@[_logoImageView, logoButtonRow]];
    logoSummaryRow.axis = UILayoutConstraintAxisHorizontal;
    logoSummaryRow.alignment = UIStackViewAlignmentCenter;
    logoSummaryRow.spacing = 10.0;

    _logoShapeControl = [[UISegmentedControl alloc] initWithItems:@[@"原图", @"圆角", @"圆形"]];
    _logoShapeControl.accessibilityLabel = @"Logo 形状";
    [_logoShapeControl addTarget:self action:@selector(logoShapeChanged:) forControlEvents:UIControlEventValueChanged];

    _logoScaleValueLabel = [self makeValueLabel];
    _logoScaleSlider = [[UISlider alloc] init];
    _logoScaleSlider.minimumValue = 0.06f;
    _logoScaleSlider.maximumValue = 0.35f;
    _logoScaleSlider.accessibilityLabel = @"Logo 占比";
    [_logoScaleSlider addTarget:self action:@selector(logoScaleChanged:) forControlEvents:UIControlEventValueChanged];

    _logoPaddingValueLabel = [self makeValueLabel];
    _logoPaddingSlider = [[UISlider alloc] init];
    _logoPaddingSlider.minimumValue = 0.0f;
    _logoPaddingSlider.maximumValue = 0.25f;
    _logoPaddingSlider.accessibilityLabel = @"Logo 留白";
    [_logoPaddingSlider addTarget:self action:@selector(logoPaddingChanged:) forControlEvents:UIControlEventValueChanged];

    _logoBackgroundWell = [self makeColorWellWithAccessibilityLabel:@"Logo 底色" action:@selector(logoBackgroundChanged:)];

    UIView *card = [self makeCardWithViews:@[
        [self makeGroupTitle:@"中心 Logo"],
        [self makeRowWithTitle:@"显示 Logo" control:_logoSwitch],
        logoSummaryRow,
        [self makeRowWithTitle:@"Logo 形状" control:_logoShapeControl],
        [self makeColorRowWithTitle:@"占比" wells:@[] extras:@[_logoScaleSlider, _logoScaleValueLabel]],
        [self makeColorRowWithTitle:@"留白" wells:@[] extras:@[_logoPaddingSlider, _logoPaddingValueLabel]],
        [self makeColorRowWithTitle:@"Logo 底色" wells:@[_logoBackgroundWell] extras:@[]],
    ]];
    [_contentStack addArrangedSubview:card];
}

- (UILabel *)makeValueLabel {
    UILabel *label = [[UILabel alloc] init];
    label.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightRegular];
    label.textColor = [UIColor secondaryLabelColor];
    label.textAlignment = NSTextAlignmentRight;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [label.widthAnchor constraintEqualToConstant:50.0].active = YES;
    return label;
}

- (void)buildParameterSection {
    _quietZoneValueLabel = [self makeValueLabel];
    _quietZoneStepper = [[UIStepper alloc] init];
    _quietZoneStepper.minimumValue = 0.0;
    _quietZoneStepper.maximumValue = 32.0;
    _quietZoneStepper.stepValue = 1.0;
    _quietZoneStepper.accessibilityLabel = @"静区边距";
    [_quietZoneStepper addTarget:self action:@selector(quietZoneChanged:) forControlEvents:UIControlEventValueChanged];

    _versionValueLabel = [self makeValueLabel];
    _versionStepper = [[UIStepper alloc] init];
    _versionStepper.minimumValue = 0.0;
    _versionStepper.maximumValue = 40.0;
    _versionStepper.stepValue = 1.0;
    _versionStepper.accessibilityLabel = @"二维码版本";
    [_versionStepper addTarget:self action:@selector(versionChanged:) forControlEvents:UIControlEventValueChanged];

    UIView *card = [self makeCardWithViews:@[
        [self makeGroupTitle:@"二维码参数"],
        [self makeRowWithTitle:@"静区边距" control:[self makeValueStackWithLabel:_quietZoneValueLabel control:_quietZoneStepper]],
        [self makeRowWithTitle:@"版本" control:[self makeValueStackWithLabel:_versionValueLabel control:_versionStepper]],
    ]];
    [_contentStack addArrangedSubview:card];
}

- (UIStackView *)makeValueStackWithLabel:(UILabel *)label control:(UIView *)control {
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[label, control]];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 8.0;
    return stack;
}

#pragma mark - Control Sync

- (void)syncControlsFromStyle {
    _moduleShapeControl.selectedSegmentIndex = (NSInteger)_style.moduleShape;
    _eyeFrameControl.selectedSegmentIndex = (NSInteger)_style.eyeFrameShape;
    _eyeBallControl.selectedSegmentIndex = (NSInteger)_style.eyeBallShape;
    _dotFillModeControl.selectedSegmentIndex = (_style.dotFill.mode == QCQRColorFillModeLinearGradient) ? 1 : 0;
    _dotStartWell.selectedColor = QCQRUIColorFromColor(_style.dotFill.startColor);
    _dotEndWell.selectedColor = QCQRUIColorFromColor(_style.dotFill.mode == QCQRColorFillModeLinearGradient
                                                     ? _style.dotFill.endColor : _style.dotFill.startColor);
    _angleSlider.value = (float)_style.dotFill.angle;
    _angleValueLabel.text = [NSString stringWithFormat:@"%.0f°", _style.dotFill.angle];

    _customEyeSwitch.on = _style.customEyeColors;
    _eyeFrameWell.selectedColor = QCQRUIColorFromColor(_style.eyeFrameFill.startColor);
    _eyeBallWell.selectedColor = QCQRUIColorFromColor(_style.eyeBallFill.startColor);
    _backgroundWell.selectedColor = QCQRUIColorFromColor(_style.backgroundFill.startColor);
    [self refreshColorControlsEnabledState];

    _logoSwitch.on = (_style.logoScale > 0.0);
    _logoScaleSlider.value = (float)(_style.logoScale > 0.0 ? _style.logoScale : _lastLogoScale);
    _logoPaddingSlider.value = (float)MIN(MAX(0.0, _style.logoPadding), 0.25);
    _logoShapeControl.selectedSegmentIndex = (NSInteger)_style.logoShape;
    _logoBackgroundWell.selectedColor = QCQRUIColorFromColor(_style.logoBackgroundColor);
    _logoImageView.image = [self resolvedLogoImage];
    [self refreshLogoValueLabels];
    [self refreshLogoControlsEnabledState];

    _quietZoneStepper.value = (double)_quietZone;
    _quietZoneValueLabel.text = [NSString stringWithFormat:@"%ld", (long)_quietZone];
    _versionStepper.value = (double)_version;
    _versionValueLabel.text = (_version == 0) ? @"自动" : [NSString stringWithFormat:@"版本 %ld", (long)_version];
}

- (void)refreshColorControlsEnabledState {
    BOOL gradient = (_dotFillModeControl.selectedSegmentIndex == 1);
    _dotEndWell.enabled = gradient;
    _dotEndWell.alpha = gradient ? 1.0 : 0.35;
    _angleSlider.enabled = gradient;
    _angleSlider.alpha = gradient ? 1.0 : 0.35;
    _angleValueLabel.alpha = gradient ? 1.0 : 0.35;

    BOOL customEye = _customEyeSwitch.isOn;
    _eyeFrameWell.enabled = customEye;
    _eyeFrameWell.alpha = customEye ? 1.0 : 0.35;
    _eyeBallWell.enabled = customEye;
    _eyeBallWell.alpha = customEye ? 1.0 : 0.35;
    _eyeFrameControl.enabled = YES;
    _eyeBallControl.enabled = YES;
}

- (void)refreshLogoValueLabels {
    BOOL visible = (_style.logoScale > 0.0);
    _logoScaleValueLabel.text = visible ? [NSString stringWithFormat:@"%.0f%%", _style.logoScale * 100.0] : @"关闭";
    _logoPaddingValueLabel.text = [NSString stringWithFormat:@"%.0f%%", _style.logoPadding * 100.0];
}

- (void)refreshLogoControlsEnabledState {
    BOOL visible = _logoSwitch.isOn;
    _logoScaleSlider.enabled = visible;
    _logoPaddingSlider.enabled = visible;
    _logoShapeControl.enabled = visible;
    _logoBackgroundWell.enabled = visible;
    _logoSelectButton.enabled = visible;
    _logoDefaultButton.enabled = visible;
    CGFloat alpha = visible ? 1.0 : 0.4;
    _logoScaleSlider.alpha = alpha;
    _logoScaleValueLabel.alpha = alpha;
    _logoPaddingSlider.alpha = alpha;
    _logoPaddingValueLabel.alpha = alpha;
    _logoShapeControl.alpha = alpha;
    _logoBackgroundWell.alpha = alpha;
    _logoSelectButton.alpha = alpha;
    _logoDefaultButton.alpha = alpha;
    _logoImageView.alpha = visible ? 1.0 : 0.45;
}

- (void)refreshPresetSelection {
    NSArray<NSDictionary<NSString *, NSString *> *> *defs = [self presetDefinitions];
    for (NSUInteger index = 0; index < _presetButtons.count && index < defs.count; index++) {
        UIButton *button = _presetButtons[index];
        BOOL selected = (_activePresetKey != nil && [defs[index][@"key"] isEqualToString:_activePresetKey]);
        button.selected = selected;
        button.backgroundColor = selected ? [UIColor systemBlueColor] : [UIColor secondarySystemFillColor];
        [button setTitleColor:(selected ? [UIColor whiteColor] : [UIColor labelColor]) forState:UIControlStateNormal];
    }
}

- (void)markStyleCustomized {
    _activePresetKey = nil;
    [self refreshPresetSelection];
}

#pragma mark - Preview

- (void)schedulePreview {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshPreviewNow) object:nil];
    [self performSelector:@selector(refreshPreviewNow) withObject:nil afterDelay:0.06];
}

- (void)refreshPreviewNow {
    if (_payload.length == 0) {
        _previewImageView.image = nil;
        _previewPlaceholderLabel.hidden = NO;
        _statusLabel.textColor = [UIColor secondaryLabelColor];
        _statusLabel.text = @"请输入编码内容后查看样式预览";
        return;
    }
    NSError *error = nil;
    UIImage *image = QCDemoGenerateConfiguredQRImageWithPayload(_payload,
                                                                _baseOptions.errorCorrectionLevel,
                                                                360,
                                                                _quietZone,
                                                                _version,
                                                                _baseOptions.maskPattern,
                                                                _baseOptions.boostErrorCorrection,
                                                                _style,
                                                                [self resolvedLogoImage],
                                                                &error);
    if (image != nil) {
        _previewImageView.image = image;
        _previewPlaceholderLabel.hidden = YES;
        _statusLabel.textColor = [UIColor systemGreenColor];
        _statusLabel.text = [NSString stringWithFormat:@"实时预览 · %ld × %ld 像素", (long)image.size.width, (long)image.size.height];
    } else {
        _previewImageView.image = nil;
        _previewPlaceholderLabel.hidden = NO;
        _previewPlaceholderLabel.text = @"当前参数无法生成，请检查内容或版本";
        _statusLabel.textColor = [UIColor systemRedColor];
        _statusLabel.text = [NSString stringWithFormat:@"生成失败：%@", error.localizedDescription ?: @"未知错误"];
    }
}

#pragma mark - Actions

- (void)presetTapped:(UIButton *)sender {
    NSArray<NSDictionary<NSString *, NSString *> *> *defs = [self presetDefinitions];
    if (sender.tag < 0 || (NSUInteger)sender.tag >= defs.count) {
        return;
    }
    NSString *key = defs[(NSUInteger)sender.tag][@"key"];
    _style = QCQRCodeStylePreset(key);
    _activePresetKey = key;
    _lastLogoScale = (_style.logoScale > 0.0) ? MIN(MAX(0.06, _style.logoScale), 0.35) : _lastLogoScale;
    [self syncControlsFromStyle];
    [self refreshPresetSelection];
    [self refreshPreviewNow];
}

- (void)moduleShapeChanged:(UISegmentedControl *)sender {
    if (sender.selectedSegmentIndex < QCQRModuleShapeSquare || sender.selectedSegmentIndex > QCQRModuleShapeBar) {
        return;
    }
    _style.moduleShape = (QCQRModuleShape)sender.selectedSegmentIndex;
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)eyeFrameChanged:(UISegmentedControl *)sender {
    if (sender.selectedSegmentIndex < QCQREyeShapeSquare || sender.selectedSegmentIndex > QCQREyeShapeDiamond) {
        return;
    }
    _style.eyeFrameShape = (QCQREyeShape)sender.selectedSegmentIndex;
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)eyeBallChanged:(UISegmentedControl *)sender {
    if (sender.selectedSegmentIndex < QCQREyeShapeSquare || sender.selectedSegmentIndex > QCQREyeShapeDiamond) {
        return;
    }
    _style.eyeBallShape = (QCQREyeShape)sender.selectedSegmentIndex;
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)dotFillModeChanged:(UISegmentedControl *)sender {
    BOOL gradient = (sender.selectedSegmentIndex == 1);
    if (gradient) {
        QCQRColor start = _style.dotFill.startColor;
        QCQRColor end = _style.dotFill.endColor;
        if (QCQRStyleColorEqual(start, end)) {
            end = QCQRColorMake(0.0, 0.42, 0.88, 1.0);
        }
        _style.dotFill = QCQRColorFillGradient(start, end, fabs(_style.dotFill.angle) < 0.5 ? 45.0 : _style.dotFill.angle);
    } else {
        _style.dotFill = QCQRColorFillSolid(_style.dotFill.startColor);
    }
    [self syncControlsFromStyle];
    [self markStyleCustomized];
    [self refreshPreviewNow];
}

- (void)dotStartColorChanged:(UIColorWell *)sender {
    _style.dotFill.startColor = QCQRColorFromUIColor(sender.selectedColor);
    if (_style.dotFill.mode == QCQRColorFillModeSolid) {
        _style.dotFill.endColor = _style.dotFill.startColor;
    }
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)dotEndColorChanged:(UIColorWell *)sender {
    _style.dotFill.endColor = QCQRColorFromUIColor(sender.selectedColor);
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)angleChanged:(UISlider *)sender {
    CGFloat angle = round(sender.value / 5.0) * 5.0;
    sender.value = (float)angle;
    _style.dotFill.angle = angle;
    _angleValueLabel.text = [NSString stringWithFormat:@"%.0f°", angle];
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)customEyeSwitchChanged:(UISwitch *)sender {
    _style.customEyeColors = sender.isOn;
    [self refreshColorControlsEnabledState];
    [self markStyleCustomized];
    [self refreshPreviewNow];
}

- (void)eyeFrameColorChanged:(UIColorWell *)sender {
    _style.eyeFrameFill = QCQRColorFillSolid(QCQRColorFromUIColor(sender.selectedColor));
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)eyeBallColorChanged:(UIColorWell *)sender {
    _style.eyeBallFill = QCQRColorFillSolid(QCQRColorFromUIColor(sender.selectedColor));
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)backgroundChanged:(UIColorWell *)sender {
    _style.backgroundFill = QCQRColorFillSolid(QCQRColorFromUIColor(sender.selectedColor));
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)logoSwitchChanged:(UISwitch *)sender {
    if (sender.isOn) {
        _style.logoScale = MIN(MAX(0.06, _lastLogoScale), 0.35);
    } else {
        if (_style.logoScale > 0.0) {
            _lastLogoScale = _style.logoScale;
        }
        _style.logoScale = 0.0;
    }
    [self refreshLogoValueLabels];
    [self refreshLogoControlsEnabledState];
    [self markStyleCustomized];
    [self refreshPreviewNow];
}

- (void)logoSelectTapped {
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)logoDefaultTapped {
    _logoImage = nil;
    _logoImageView.image = [self resolvedLogoImage];
    [self markStyleCustomized];
    [self refreshPreviewNow];
}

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
    [provider loadObjectOfClass:[UIImage class] completionHandler:^(__kindof id<NSItemProviderReading> _Nullable object,
                                                                    NSError * _Nullable error) {
        (void)error;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || ![object isKindOfClass:[UIImage class]]) {
                return;
            }
            strongSelf->_logoImage = (UIImage *)object;
            strongSelf->_logoImageView.image = [strongSelf resolvedLogoImage];
            if (strongSelf->_style.logoScale <= 0.0) {
                strongSelf->_style.logoScale = MIN(MAX(0.06, strongSelf->_lastLogoScale), 0.35);
                [strongSelf syncControlsFromStyle];
            }
            [strongSelf markStyleCustomized];
            [strongSelf refreshPreviewNow];
        });
    }];
}

- (void)logoShapeChanged:(UISegmentedControl *)sender {
    if (sender.selectedSegmentIndex < QCQRLogoShapeOriginal || sender.selectedSegmentIndex > QCQRLogoShapeCircle) {
        return;
    }
    _style.logoShape = (QCQRLogoShape)sender.selectedSegmentIndex;
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)logoScaleChanged:(UISlider *)sender {
    CGFloat scale = round(sender.value * 100.0) / 100.0;
    _style.logoScale = MIN(MAX(0.06, scale), 0.35);
    _lastLogoScale = _style.logoScale;
    [self refreshLogoValueLabels];
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)logoPaddingChanged:(UISlider *)sender {
    CGFloat padding = round(sender.value * 100.0) / 100.0;
    _style.logoPadding = MIN(MAX(0.0, padding), 0.25);
    [self refreshLogoValueLabels];
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)logoBackgroundChanged:(UIColorWell *)sender {
    _style.logoBackgroundColor = QCQRColorFromUIColor(sender.selectedColor);
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)quietZoneChanged:(UIStepper *)sender {
    _quietZone = (NSInteger)llround(sender.value);
    _quietZoneValueLabel.text = [NSString stringWithFormat:@"%ld", (long)_quietZone];
    [self refreshPreviewNow];
}

- (void)versionChanged:(UIStepper *)sender {
    _version = (NSInteger)llround(sender.value);
    _versionValueLabel.text = (_version == 0) ? @"自动" : [NSString stringWithFormat:@"版本 %ld", (long)_version];
    [self refreshPreviewNow];
}

- (void)cancelTapped {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshPreviewNow) object:nil];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)applyTapped {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshPreviewNow) object:nil];
    if (_applyHandler != nil) {
        _applyHandler(_style, _logoImage, _quietZone, _version);
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end