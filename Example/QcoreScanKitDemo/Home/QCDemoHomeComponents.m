//
//  QCDemoHomeComponents.m
//  QcoreScanKitDemo
//
//  首页自定义组件与布局辅助实现，纯 Frame 手动布局。
//

#import "QCDemoHomeComponents.h"
#import "QCDemoLayout.h"

@implementation QCDemoGradientView

/// 使用渐变图层作为根图层。
+ (Class)layerClass {
    return [CAGradientLayer class];
}

/// 初始化渐变色与圆角。
/// @param frame 视图 Frame。
/// @return 返回初始化后的视图。
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        CAGradientLayer *gradientLayer = (CAGradientLayer *)self.layer;
        gradientLayer.startPoint = CGPointMake(0.0, 0.0);
        gradientLayer.endPoint = CGPointMake(1.0, 1.0);
        self.layer.cornerRadius = 22.0;
        self.layer.masksToBounds = YES;
        [self updateGradientColors];
    }
    return self;
}

/// 渐变图层使用 CGColor，不随系统深浅色自动切换，需要在颜色外观变化时手动刷新。
- (void)updateGradientColors {
    CAGradientLayer *gradientLayer = (CAGradientLayer *)self.layer;
    gradientLayer.colors = @[
        (id)[UIColor systemIndigoColor].CGColor,
        (id)[UIColor systemBlueColor].CGColor
    ];
}

/// 深浅色模式切换时刷新渐变颜色。
/// @param previousTraitCollection 变化前的特征集合。
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
        [self updateGradientColors];
    }
}

@end

@interface QCDemoHeaderView ()

@property (nonatomic, strong) UIView *iconBackgroundView;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *brandLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *capabilityLabel;

@end

@implementation QCDemoHeaderView

/// 初始化标题、说明与能力标签。
/// @param frame 视图 Frame。
/// @return 返回初始化后的视图。
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        [self addSubview:self.iconBackgroundView];
        [self.iconBackgroundView addSubview:self.iconView];
        [self addSubview:self.brandLabel];
        [self addSubview:self.subtitleLabel];
        [self addSubview:self.capabilityLabel];
    }
    return self;
}

#pragma mark - Lazy Loading

- (UIView *)iconBackgroundView {
    if (!_iconBackgroundView) {
        _iconBackgroundView = [[UIView alloc] init];
        _iconBackgroundView.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.18];
        _iconBackgroundView.layer.cornerRadius = 15.0;
        _iconBackgroundView.layer.borderWidth = 1.0;
        _iconBackgroundView.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.25].CGColor;
    }
    return _iconBackgroundView;
}

- (UIImageView *)iconView {
    if (!_iconView) {
        _iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"qrcode.viewfinder"]];
        _iconView.tintColor = [UIColor whiteColor];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
    }
    return _iconView;
}

- (UILabel *)brandLabel {
    if (!_brandLabel) {
        _brandLabel = [[UILabel alloc] init];
        _brandLabel.text = @"QcoreScanKit";
        _brandLabel.font = QCDemoScaledFont(UIFontTextStyleTitle2, 24.0, UIFontWeightBold, 30.0);
        _brandLabel.adjustsFontForContentSizeCategory = YES;
        _brandLabel.textColor = [UIColor whiteColor];
    }
    return _brandLabel;
}

- (UILabel *)subtitleLabel {
    if (!_subtitleLabel) {
        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.text = @"全码类识别引擎";
        _subtitleLabel.font = QCDemoScaledFont(UIFontTextStyleSubheadline, 14.0, UIFontWeightMedium, 18.0);
        _subtitleLabel.adjustsFontForContentSizeCategory = YES;
        _subtitleLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.95];
        _subtitleLabel.adjustsFontSizeToFitWidth = YES;
        _subtitleLabel.minimumScaleFactor = 0.85;
    }
    return _subtitleLabel;
}

- (UILabel *)capabilityLabel {
    if (!_capabilityLabel) {
        _capabilityLabel = [[UILabel alloc] init];
        _capabilityLabel.numberOfLines = 0;
        _capabilityLabel.lineBreakMode = NSLineBreakByWordWrapping;
        _capabilityLabel.text = @"支持码类（12 类）：QR、EAN-13、UPC-A、Code 128、Code 39、ITF / ITF-14、Codabar、PDF417、Data Matrix、Aztec、MaxiCode、水印码";
        _capabilityLabel.font = QCDemoScaledFont(UIFontTextStyleCaption1, 10.5, UIFontWeightRegular, 13.0);
        _capabilityLabel.adjustsFontForContentSizeCategory = YES;
        _capabilityLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.82];
    }
    return _capabilityLabel;
}

/// 计算指定宽度下 Hero 卡片所需高度，确保全部支持码类文案完整显示。
/// @param width 卡片可用宽度。
/// @return 卡片高度。
- (CGFloat)preferredHeightForWidth:(CGFloat)width {
    CGFloat textX = 20.0 + 54.0 + 16.0;
    CGFloat textWidth = MAX(0.0, width - textX - 20.0);
    CGSize capabilitySize = [self.capabilityLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
    CGFloat capabilityHeight = ceil(capabilitySize.height);
    return MAX(132.0, 16.0 + 30.0 + 4.0 + 20.0 + 6.0 + capabilityHeight + 16.0);
}

/// 同步 Hero 卡片内部控件布局。
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    CGFloat iconSide = 54.0;
    self.iconBackgroundView.frame = CGRectMake(20.0, (height - iconSide) * 0.5, iconSide, iconSide);
    self.iconView.frame = CGRectMake((iconSide - 30.0) * 0.5, (iconSide - 30.0) * 0.5, 30.0, 30.0);

    CGFloat textX = CGRectGetMaxX(self.iconBackgroundView.frame) + 16.0;
    CGFloat textWidth = MAX(0.0, width - textX - 20.0);
    CGSize capabilitySize = [self.capabilityLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
    CGFloat capabilityHeight = ceil(capabilitySize.height);
    CGFloat blockHeight = 30.0 + 4.0 + 20.0 + 6.0 + capabilityHeight;
    CGFloat top = MAX(16.0, (height - blockHeight) * 0.5);
    self.brandLabel.frame = CGRectMake(textX, top, textWidth, 30.0);
    self.subtitleLabel.frame = CGRectMake(textX, CGRectGetMaxY(self.brandLabel.frame) + 4.0, textWidth, 20.0);
    self.capabilityLabel.frame = CGRectMake(textX, CGRectGetMaxY(self.subtitleLabel.frame) + 6.0,
                                            textWidth, capabilityHeight);
}

@end

/// QCDemoCardButton：带图标、主标题、副标题与箭头的首页入口卡片按钮。
@interface QCDemoCardButton ()

/// 主标题文本。
@property (nonatomic, copy) NSString *cardTitleText;
/// 副标题说明。
@property (nonatomic, copy) NSString *cardSubtitleText;
/// 图标名。
@property (nonatomic, copy) NSString *cardIconName;
/// 图标强调色。
@property (nonatomic, strong) UIColor *cardAccentColor;
@property (nonatomic, strong) UIView *iconBackgroundView;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *cardTitleLabel;
@property (nonatomic, strong) UILabel *cardSubtitleLabel;
@property (nonatomic, strong) UIImageView *chevronView;
@end

@implementation QCDemoCardButton

/// 初始化入口卡片按钮并配置子视图。
/// @param title 主标题。
/// @param subtitle 副标题说明。
/// @param iconName SF Symbols 图标名。
/// @param accentColor 图标强调色。
/// @return 返回初始化后的按钮。
- (instancetype)initWithTitle:(NSString *)title
                     subtitle:(NSString *)subtitle
                     iconName:(NSString *)iconName
                  accentColor:(UIColor *)accentColor {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _cardTitleText = [title copy];
        _cardSubtitleText = [subtitle copy];
        _cardIconName = [iconName copy];
        _cardAccentColor = accentColor;
        self.translatesAutoresizingMaskIntoConstraints = YES;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        self.layer.cornerRadius = 16.0;
        self.layer.shadowColor = [UIColor blackColor].CGColor;
        self.layer.shadowOpacity = 0.06;
        self.layer.shadowRadius = 10.0;
        self.layer.shadowOffset = CGSizeMake(0.0, 3.0);
        self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", title, subtitle];

        [self addSubview:self.iconBackgroundView];
        [self.iconBackgroundView addSubview:self.iconView];
        [self addSubview:self.cardTitleLabel];
        [self addSubview:self.cardSubtitleLabel];
        [self addSubview:self.chevronView];
    }
    return self;
}

#pragma mark - Lazy Loading

- (UIView *)iconBackgroundView {
    if (!_iconBackgroundView) {
        _iconBackgroundView = [[UIView alloc] init];
        _iconBackgroundView.backgroundColor = [self.cardAccentColor colorWithAlphaComponent:0.13];
        _iconBackgroundView.layer.cornerRadius = 12.0;
        _iconBackgroundView.userInteractionEnabled = NO;
    }
    return _iconBackgroundView;
}

- (UIImageView *)iconView {
    if (!_iconView) {
        _iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:self.cardIconName]];
        _iconView.tintColor = self.cardAccentColor;
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.userInteractionEnabled = NO;
    }
    return _iconView;
}

- (UILabel *)cardTitleLabel {
    if (!_cardTitleLabel) {
        _cardTitleLabel = [[UILabel alloc] init];
        _cardTitleLabel.text = self.cardTitleText;
        _cardTitleLabel.font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
        _cardTitleLabel.adjustsFontForContentSizeCategory = YES;
        _cardTitleLabel.textColor = [UIColor labelColor];
        _cardTitleLabel.adjustsFontSizeToFitWidth = YES;
        _cardTitleLabel.minimumScaleFactor = 0.85;
        _cardTitleLabel.userInteractionEnabled = NO;
    }
    return _cardTitleLabel;
}

- (UILabel *)cardSubtitleLabel {
    if (!_cardSubtitleLabel) {
        _cardSubtitleLabel = [[UILabel alloc] init];
        _cardSubtitleLabel.text = self.cardSubtitleText;
        _cardSubtitleLabel.font = QCDemoScaledFont(UIFontTextStyleCaption1, 12.5, UIFontWeightRegular, 14.0);
        _cardSubtitleLabel.adjustsFontForContentSizeCategory = YES;
        _cardSubtitleLabel.textColor = [UIColor secondaryLabelColor];
        _cardSubtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _cardSubtitleLabel.adjustsFontSizeToFitWidth = YES;
        _cardSubtitleLabel.minimumScaleFactor = 0.78;
        _cardSubtitleLabel.userInteractionEnabled = NO;
    }
    return _cardSubtitleLabel;
}

- (UIImageView *)chevronView {
    if (!_chevronView) {
        _chevronView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
        _chevronView.tintColor = [UIColor tertiaryLabelColor];
        _chevronView.contentMode = UIViewContentModeScaleAspectFit;
        _chevronView.userInteractionEnabled = NO;
    }
    return _chevronView;
}

/// 同步卡片内部图标、文案与箭头布局。
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    CGFloat iconSide = 40.0;
    self.iconBackgroundView.frame = CGRectMake(14.0, (height - iconSide) * 0.5, iconSide, iconSide);
    self.iconView.frame = CGRectMake((iconSide - 22.0) * 0.5, (iconSide - 22.0) * 0.5, 22.0, 22.0);

    CGFloat chevronWidth = 9.0;
    CGFloat chevronX = width - 16.0 - chevronWidth;
    self.chevronView.frame = CGRectMake(chevronX, (height - 15.0) * 0.5, chevronWidth, 15.0);

    CGFloat textX = CGRectGetMaxX(self.iconBackgroundView.frame) + 13.0;
    CGFloat textWidth = MAX(0.0, chevronX - 8.0 - textX);
    self.cardTitleLabel.frame = CGRectMake(textX, 13.0, textWidth, 22.0);
    self.cardSubtitleLabel.frame = CGRectMake(textX, 36.0, textWidth, 17.0);
}

/// 按压时轻微缩放并降低透明度，提供触控反馈。
/// @param highlighted 是否高亮。
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.12
                     animations:^{
        self.transform = highlighted ? CGAffineTransformMakeScale(0.985, 0.985) : CGAffineTransformIdentity;
        self.alpha = highlighted ? 0.82 : (self.enabled ? 1.0 : 0.45);
    }];
}

/// 禁用时整体置灰，识别处理中避免重复点击。
/// @param enabled 是否可用。
- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    self.alpha = enabled ? 1.0 : 0.45;
}

@end

/// QCDemoFloatingScanButton：悬浮在首页右下角的快捷扫码入口，任意滚动位置都能一键开始扫描。
@interface QCDemoFloatingScanButton ()

@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *textLabel;

@end

@implementation QCDemoFloatingScanButton

/// 初始化快捷扫码按钮并配置图标、标题与阴影。
/// @param frame 视图 Frame。
/// @return 返回初始化后的按钮。
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor systemBlueColor];
        self.layer.cornerRadius = 26.0;
        self.layer.shadowColor = [UIColor blackColor].CGColor;
        self.layer.shadowOpacity = 0.22;
        self.layer.shadowRadius = 12.0;
        self.layer.shadowOffset = CGSizeMake(0.0, 5.0);
        self.accessibilityLabel = @"扫一扫，打开标准扫描页";

        [self addSubview:self.iconView];
        [self addSubview:self.textLabel];
    }
    return self;
}

#pragma mark - Lazy Loading

- (UIImageView *)iconView {
    if (!_iconView) {
        _iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"qrcode.viewfinder"]];
        _iconView.tintColor = [UIColor whiteColor];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.userInteractionEnabled = NO;
    }
    return _iconView;
}

- (UILabel *)textLabel {
    if (!_textLabel) {
        _textLabel = [[UILabel alloc] init];
        _textLabel.text = @"扫一扫";
        _textLabel.font = QCDemoScaledFont(UIFontTextStyleSubheadline, 15.0, UIFontWeightSemibold, 17.0);
        _textLabel.adjustsFontForContentSizeCategory = YES;
        _textLabel.textColor = [UIColor whiteColor];
        _textLabel.userInteractionEnabled = NO;
    }
    return _textLabel;
}

/// 同步图标与标题的居中排列。
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat iconSide = 20.0;
    CGFloat titleWidth = 45.0;
    CGFloat spacing = 5.0;
    CGFloat totalWidth = iconSide + spacing + titleWidth;
    CGFloat startX = (CGRectGetWidth(self.bounds) - totalWidth) * 0.5;
    self.iconView.frame = CGRectMake(startX, (CGRectGetHeight(self.bounds) - iconSide) * 0.5, iconSide, iconSide);
    self.textLabel.frame = CGRectMake(CGRectGetMaxX(self.iconView.frame) + spacing,
                                      (CGRectGetHeight(self.bounds) - 20.0) * 0.5,
                                      titleWidth,
                                      20.0);
}

/// 按压时轻微缩放并降低透明度，提供触控反馈。
/// @param highlighted 是否高亮。
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.12 animations:^{
        self.transform = highlighted ? CGAffineTransformMakeScale(0.94, 0.94) : CGAffineTransformIdentity;
        self.alpha = highlighted ? 0.86 : 1.0;
    }];
}

@end

/// QCDemoMakeButton：创建首页主操作按钮。
/// @param title 标题文本。
/// @param backgroundColor 背景颜色。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
UIButton *QCDemoMakeButton(NSString *title, UIColor *backgroundColor) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = YES;
    button.titleLabel.font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    button.backgroundColor = backgroundColor;
    button.layer.cornerRadius = 14.0;
    button.layer.masksToBounds = YES;
    return button;
}

/// 创建首页分组标题标签。
/// @param text 分组标题。
/// @return 返回配置完成的标签。
UILabel *QCDemoMakeSectionLabel(NSString *text) {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = QCDemoScaledFont(UIFontTextStyleFootnote, 13.0, UIFontWeightSemibold, 16.0);
    label.textColor = [UIColor secondaryLabelColor];
    label.adjustsFontForContentSizeCategory = YES;
    return label;
}

/// 自上而下排布一个分组：分组标题 + 若干入口卡片。
/// @param label 分组标题。
/// @param buttons 分组内的入口卡片，按展示顺序排列。
/// @param left 内容左边距。
/// @param width 内容宽度。
/// @param top 分组起始纵坐标。
/// @return 分组底部纵坐标（已包含分组间距）。
CGFloat QCDemoLayoutSection(UILabel *label,
                                   NSArray<UIButton *> *buttons,
                                   CGFloat left,
                                   CGFloat width,
                                   CGFloat top) {
    CGFloat y = top;
    label.frame = CGRectMake(left + 4.0, y, width - 8.0, 20.0);
    y = CGRectGetMaxY(label.frame) + kQCDemoSectionHeaderSpacing;
    // 宽屏（iPad）下卡片改为两列排布，窄屏保持单列。
    if (buttons.count >= 2 && width >= kQCDemoTwoColumnMinWidth) {
        CGFloat columnWidth = floor((width - kQCDemoCardSpacing) * 0.5);
        NSUInteger index = 0;
        while (index < buttons.count) {
            UIButton *leftButton = buttons[index];
            leftButton.frame = CGRectMake(left, y, columnWidth, kQCDemoCardHeight);
            if (index + 1 < buttons.count) {
                UIButton *rightButton = buttons[index + 1];
                rightButton.frame = CGRectMake(left + columnWidth + kQCDemoCardSpacing, y, columnWidth, kQCDemoCardHeight);
            }
            y += kQCDemoCardHeight + kQCDemoCardSpacing;
            index += 2;
        }
        return y - kQCDemoCardSpacing + kQCDemoSectionSpacing;
    }
    for (UIButton *button in buttons) {
        button.frame = CGRectMake(left, y, width, kQCDemoCardHeight);
        y = CGRectGetMaxY(button.frame) + kQCDemoCardSpacing;
    }
    // 最后一张卡片后面是分组间距，替换掉循环追加的卡片间距。
    return y - kQCDemoCardSpacing + kQCDemoSectionSpacing;
}
