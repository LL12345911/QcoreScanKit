//
//  QCDemoSettingsComponents.m
//  QcoreScanKitDemo
//
//  设置页内部组件实现，纯 Frame 手动布局。
//

#import "QCDemoSettingsComponents.h"
#import "QCDemoLayout.h"

/// QCDemoSettingsHeaderView：设置页顶部渐变头图卡片，展示图标、标题与说明。
@interface QCDemoSettingsHeaderView ()

/// 渐变背景层。
@property (nonatomic, strong) CAGradientLayer *gradientLayer;
/// 图标底板。
@property (nonatomic, strong) UIView *iconBackgroundView;
/// 图标。
@property (nonatomic, strong) UIImageView *iconView;
/// 主标题。
@property (nonatomic, strong) UILabel *titleLabel;
/// 副标题说明。
@property (nonatomic, strong) UILabel *subtitleLabel;

@end

@implementation QCDemoSettingsHeaderView

/// 初始化头图卡片并创建子视图。
/// @param frame 视图 Frame。
/// @return 返回初始化后的视图。
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.cornerRadius = 18.0;
        self.layer.masksToBounds = YES;
        [self.layer addSublayer:self.gradientLayer];
        [self updateGradientColors];

        [self addSubview:self.iconBackgroundView];
        [self.iconBackgroundView addSubview:self.iconView];
        [self addSubview:self.titleLabel];
        [self addSubview:self.subtitleLabel];
    }
    return self;
}

#pragma mark - Lazy Loading

/// 渐变背景层。
- (CAGradientLayer *)gradientLayer {
    if (!_gradientLayer) {
        _gradientLayer = [CAGradientLayer layer];
        _gradientLayer.startPoint = CGPointMake(0.0, 0.0);
        _gradientLayer.endPoint = CGPointMake(1.0, 1.0);
    }
    return _gradientLayer;
}

/// 图标底板。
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

/// 图标。
- (UIImageView *)iconView {
    if (!_iconView) {
        UIImageSymbolConfiguration *iconConfig = [UIImageSymbolConfiguration configurationWithPointSize:28.0
                                                                                                weight:UIFontWeightSemibold];
        _iconView = [[UIImageView alloc] initWithImage:[[UIImage systemImageNamed:@"slider.horizontal.3"]
                                                        imageWithConfiguration:iconConfig]];
        _iconView.tintColor = [UIColor whiteColor];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
    }
    return _iconView;
}

/// 主标题。
- (UILabel *)titleLabel {
    if (!_titleLabel) {
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.text = @"自定义首页";
        _titleLabel.font = QCDemoScaledFont(UIFontTextStyleTitle2, 21.0, UIFontWeightBold, 27.0);
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = [UIColor whiteColor];
    }
    return _titleLabel;
}

/// 副标题说明。
- (UILabel *)subtitleLabel {
    if (!_subtitleLabel) {
        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.numberOfLines = 0;
        _subtitleLabel.text = @"按需显示功能入口，设置即时生效并保存在本机";
        _subtitleLabel.font = QCDemoScaledFont(UIFontTextStyleSubheadline, 13.0, UIFontWeightRegular, 17.0);
        _subtitleLabel.adjustsFontForContentSizeCategory = YES;
        _subtitleLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.9];
    }
    return _subtitleLabel;
}

/// 根据当前外观刷新渐变配色。
- (void)updateGradientColors {
    UIColor *start = [UIColor systemBlueColor];
    UIColor *end = [UIColor systemIndigoColor];
    self.gradientLayer.colors = @[(id)start.CGColor, (id)end.CGColor];
}

/// 外观切换时刷新渐变配色。
/// @param previousTraitCollection 之前的特征集合。
- (void)traitCollectionDidChange:(nullable UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (@available(iOS 13.0, *)) {
        if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
            [self updateGradientColors];
        }
    }
}

/// 计算指定宽度下卡片所需高度。
/// @param width 卡片宽度。
/// @return 卡片高度。
- (CGFloat)preferredHeightForWidth:(CGFloat)width {
    CGFloat textX = 20.0 + 52.0 + 14.0;
    CGFloat textWidth = MAX(0.0, width - textX - 18.0);
    CGSize titleSize = [self.titleLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
    CGSize subtitleSize = [self.subtitleLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
    CGFloat blockHeight = ceil(titleSize.height) + 4.0 + ceil(subtitleSize.height);
    return MAX(108.0, blockHeight + 36.0);
}

/// 同步头图卡片内部控件布局。
- (void)layoutSubviews {
    [super layoutSubviews];
    self.gradientLayer.frame = self.bounds;
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    CGFloat iconSide = 52.0;
    self.iconBackgroundView.frame = CGRectMake(20.0, (height - iconSide) * 0.5, iconSide, iconSide);
    self.iconView.frame = CGRectMake((iconSide - 30.0) * 0.5, (iconSide - 30.0) * 0.5, 30.0, 30.0);

    CGFloat textX = CGRectGetMaxX(self.iconBackgroundView.frame) + 14.0;
    CGFloat textWidth = MAX(0.0, width - textX - 18.0);
    CGSize titleSize = [self.titleLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
    CGSize subtitleSize = [self.subtitleLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
    CGFloat titleHeight = ceil(titleSize.height);
    CGFloat subtitleHeight = ceil(subtitleSize.height);
    CGFloat blockHeight = titleHeight + 4.0 + subtitleHeight;
    CGFloat top = MAX(16.0, (height - blockHeight) * 0.5);
    self.titleLabel.frame = CGRectMake(textX, top, textWidth, titleHeight);
    self.subtitleLabel.frame = CGRectMake(textX, CGRectGetMaxY(self.titleLabel.frame) + 4.0,
                                          textWidth, subtitleHeight);
}

@end

/// QCDemoSectionHeaderView：带图标的设置分组标题。
@interface QCDemoSectionHeaderView ()

/// 图标。
@property (nonatomic, strong) UIImageView *iconView;
/// 标题标签。
@property (nonatomic, strong) UILabel *titleLabel;
/// 分组标题文本。
@property (nonatomic, copy) NSString *headerTitle;
/// 分组图标名。
@property (nonatomic, copy) NSString *headerIconName;

@end

@implementation QCDemoSectionHeaderView

/// 初始化分组标题并创建子视图。
/// @param title 标题文本。
/// @param iconName SF Symbols 图标名。
/// @return 返回初始化后的视图。
- (instancetype)initWithTitle:(NSString *)title iconName:(NSString *)iconName {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _headerTitle = [title copy];
        _headerIconName = [iconName copy];
        [self addSubview:self.iconView];
        [self addSubview:self.titleLabel];
    }
    return self;
}

#pragma mark - Lazy Loading

/// 图标。
- (UIImageView *)iconView {
    if (!_iconView) {
        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:13.0
                                                                                              weight:UIFontWeightSemibold];
        _iconView = [[UIImageView alloc] initWithImage:[[UIImage systemImageNamed:self.headerIconName]
                                                        imageWithConfiguration:config]];
        _iconView.tintColor = [UIColor secondaryLabelColor];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
    }
    return _iconView;
}

/// 标题标签。
- (UILabel *)titleLabel {
    if (!_titleLabel) {
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.text = self.headerTitle;
        _titleLabel.font = QCDemoScaledFont(UIFontTextStyleFootnote, 13.0, UIFontWeightSemibold, 16.0);
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = [UIColor secondaryLabelColor];
    }
    return _titleLabel;
}

/// 同步分组标题内部布局。
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat height = CGRectGetHeight(self.bounds);
    self.iconView.frame = CGRectMake(4.0, (height - 16.0) * 0.5, 16.0, 16.0);
    self.titleLabel.frame = CGRectMake(26.0, 0.0, MAX(0.0, CGRectGetWidth(self.bounds) - 30.0), height);
}

@end

/// QCDemoSettingRowView：一行「图标 + 标题 + 开关」的设置项。
@interface QCDemoSettingRowView ()

/// 入口标识。
@property (nonatomic, copy, readwrite) NSString *identifier;
/// 图标底板。
@property (nonatomic, strong) UIView *iconBackgroundView;
/// 图标。
@property (nonatomic, strong) UIImageView *iconView;
/// 标题标签。
@property (nonatomic, strong) UILabel *titleLabel;
/// 开关控件。
@property (nonatomic, strong, readwrite) UISwitch *toggle;
/// 行标题文本。
@property (nonatomic, copy) NSString *rowTitle;
/// SF Symbols 图标名。
@property (nonatomic, copy) NSString *rowIconName;
/// 图标强调色。
@property (nonatomic, strong) UIColor *rowTintColor;
/// 开关初始状态。
@property (nonatomic, assign) BOOL initialOn;

@end

@implementation QCDemoSettingRowView

/// 初始化设置行并创建子视图。
/// @param title 标题。
/// @param identifier 入口标识。
/// @param on 开关初始状态。
/// @param iconName SF Symbols 图标名。
/// @param tintColor 图标强调色。
/// @return 返回初始化后的行视图。
- (instancetype)initWithTitle:(NSString *)title
                   identifier:(NSString *)identifier
                           on:(BOOL)on
                     iconName:(NSString *)iconName
                    tintColor:(UIColor *)tintColor {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.identifier = identifier;
        _rowTitle = [title copy];
        _rowIconName = [iconName copy];
        _rowTintColor = tintColor;
        _initialOn = on;
        [self addSubview:self.iconBackgroundView];
        [self.iconBackgroundView addSubview:self.iconView];
        [self addSubview:self.titleLabel];
        [self addSubview:self.toggle];
    }
    return self;
}

#pragma mark - Lazy Loading

/// 图标底板。
- (UIView *)iconBackgroundView {
    if (!_iconBackgroundView) {
        _iconBackgroundView = [[UIView alloc] init];
        _iconBackgroundView.backgroundColor = [self.rowTintColor colorWithAlphaComponent:0.14];
        _iconBackgroundView.layer.cornerRadius = 9.0;
        _iconBackgroundView.layer.masksToBounds = YES;
    }
    return _iconBackgroundView;
}

/// 图标。
- (UIImageView *)iconView {
    if (!_iconView) {
        UIImageSymbolConfiguration *iconConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0
                                                                                                weight:UIFontWeightSemibold];
        _iconView = [[UIImageView alloc] initWithImage:[[UIImage systemImageNamed:self.rowIconName ?: @"circle.fill"]
                                                        imageWithConfiguration:iconConfig]];
        _iconView.tintColor = self.rowTintColor;
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
    }
    return _iconView;
}

/// 标题标签。
- (UILabel *)titleLabel {
    if (!_titleLabel) {
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = QCDemoScaledFont(UIFontTextStyleBody, 15.0, UIFontWeightRegular, 17.0);
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.text = self.rowTitle;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.userInteractionEnabled = NO;
    }
    return _titleLabel;
}

/// 开关控件。
- (UISwitch *)toggle {
    if (!_toggle) {
        _toggle = [[UISwitch alloc] init];
        _toggle.on = self.initialOn;
        _toggle.accessibilityLabel = self.rowTitle;
    }
    return _toggle;
}

/// 同步图标、标题与开关的 Frame。
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    CGFloat iconSide = 32.0;
    self.iconBackgroundView.frame = CGRectMake(14.0, (height - iconSide) * 0.5, iconSide, iconSide);
    self.iconView.frame = CGRectMake((iconSide - 18.0) * 0.5, (iconSide - 18.0) * 0.5, 18.0, 18.0);

    CGFloat toggleWidth = self.toggle.intrinsicContentSize.width;
    self.toggle.frame = CGRectMake(width - 16.0 - toggleWidth, (height - 31.0) * 0.5, toggleWidth, 31.0);
    CGFloat titleX = CGRectGetMaxX(self.iconBackgroundView.frame) + 12.0;
    CGFloat titleWidth = MAX(0.0, CGRectGetMinX(self.toggle.frame) - 12.0 - titleX);
    self.titleLabel.frame = CGRectMake(titleX, 0.0, titleWidth, height);
}

@end
