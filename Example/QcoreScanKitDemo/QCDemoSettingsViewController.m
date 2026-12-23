//
//  QCDemoSettingsViewController.m
//  QcoreScanKitDemo
//
//  纯 Frame 手动布局，不使用 UIStackView / xib / storyboard。
//  开关变化后立即写入 NSUserDefaults 并发出 QCDemoSettingsDidChangeNotification。
//

#import "QCDemoSettingsViewController.h"
#import "QCDemoLayout.h"

NSNotificationName const QCDemoSettingsDidChangeNotification = @"QCDemoSettingsDidChangeNotification";

/// 隐藏入口标识数组的持久化键。
static NSString * const kQCDemoHiddenEntriesKey = @"QCDemoHiddenEntries";
/// 悬浮扫一扫按钮隐藏标记的持久化键。
static NSString * const kQCDemoFloatingScanHiddenKey = @"QCDemoFloatingScanHidden";
/// 悬浮按钮行的特殊标识。
static NSString * const kQCDemoFloatingScanIdentifier = @"home.floating.scan";
/// 设置行高度。
static const CGFloat kQCDemoSettingRowHeight = 52.0;

@implementation QCDemoSettingItem

/// 初始化入口描述。
/// @param identifier 入口唯一标识。
/// @param title 入口展示名称。
- (instancetype)initWithIdentifier:(NSString *)identifier title:(NSString *)title {
    self = [super init];
    if (self) {
        _identifier = [identifier copy];
        _title = [title copy];
    }
    return self;
}

@end

@implementation QCDemoSettingSection

/// 初始化分组描述。
/// @param title 分组标题。
/// @param items 分组内的入口列表。
- (instancetype)initWithTitle:(NSString *)title items:(NSArray<QCDemoSettingItem *> *)items {
    self = [super init];
    if (self) {
        _title = [title copy];
        _items = [items copy];
    }
    return self;
}

@end

/// QCDemoSettingsHeaderView：设置页顶部渐变头图卡片，展示图标、标题与说明。
@interface QCDemoSettingsHeaderView : UIView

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

/// 计算指定宽度下卡片所需高度。
/// @param width 卡片宽度。
/// @return 卡片高度。
- (CGFloat)preferredHeightForWidth:(CGFloat)width;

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
        self.gradientLayer = [CAGradientLayer layer];
        self.gradientLayer.startPoint = CGPointMake(0.0, 0.0);
        self.gradientLayer.endPoint = CGPointMake(1.0, 1.0);
        [self.layer addSublayer:self.gradientLayer];
        [self updateGradientColors];

        self.iconBackgroundView = [[UIView alloc] init];
        self.iconBackgroundView.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.18];
        self.iconBackgroundView.layer.cornerRadius = 15.0;
        self.iconBackgroundView.layer.borderWidth = 1.0;
        self.iconBackgroundView.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.25].CGColor;
        [self addSubview:self.iconBackgroundView];

        UIImageSymbolConfiguration *iconConfig = [UIImageSymbolConfiguration configurationWithPointSize:28.0
                                                                                                weight:UIFontWeightSemibold];
        self.iconView = [[UIImageView alloc] initWithImage:[[UIImage systemImageNamed:@"slider.horizontal.3"]
                                                            imageWithConfiguration:iconConfig]];
        self.iconView.tintColor = [UIColor whiteColor];
        self.iconView.contentMode = UIViewContentModeScaleAspectFit;
        [self.iconBackgroundView addSubview:self.iconView];

        self.titleLabel = [[UILabel alloc] init];
        self.titleLabel.text = @"自定义首页";
        self.titleLabel.font = QCDemoScaledFont(UIFontTextStyleTitle2, 21.0, UIFontWeightBold, 27.0);
        self.titleLabel.adjustsFontForContentSizeCategory = YES;
        self.titleLabel.textColor = [UIColor whiteColor];
        [self addSubview:self.titleLabel];

        self.subtitleLabel = [[UILabel alloc] init];
        self.subtitleLabel.numberOfLines = 0;
        self.subtitleLabel.text = @"按需显示功能入口，设置即时生效并保存在本机";
        self.subtitleLabel.font = QCDemoScaledFont(UIFontTextStyleSubheadline, 13.0, UIFontWeightRegular, 17.0);
        self.subtitleLabel.adjustsFontForContentSizeCategory = YES;
        self.subtitleLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.9];
        [self addSubview:self.subtitleLabel];
    }
    return self;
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
@interface QCDemoSectionHeaderView : UIView

/// 图标。
@property (nonatomic, strong) UIImageView *iconView;
/// 标题标签。
@property (nonatomic, strong) UILabel *titleLabel;

/// 初始化分组标题。
/// @param title 标题文本。
/// @param iconName SF Symbols 图标名。
/// @return 返回初始化后的视图。
- (instancetype)initWithTitle:(NSString *)title iconName:(NSString *)iconName;

@end

@implementation QCDemoSectionHeaderView

/// 初始化分组标题并创建子视图。
/// @param title 标题文本。
/// @param iconName SF Symbols 图标名。
/// @return 返回初始化后的视图。
- (instancetype)initWithTitle:(NSString *)title iconName:(NSString *)iconName {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:13.0
                                                                                              weight:UIFontWeightSemibold];
        self.iconView = [[UIImageView alloc] initWithImage:[[UIImage systemImageNamed:iconName]
                                                            imageWithConfiguration:config]];
        self.iconView.tintColor = [UIColor secondaryLabelColor];
        self.iconView.contentMode = UIViewContentModeScaleAspectFit;
        [self addSubview:self.iconView];

        self.titleLabel = [[UILabel alloc] init];
        self.titleLabel.text = title;
        self.titleLabel.font = QCDemoScaledFont(UIFontTextStyleFootnote, 13.0, UIFontWeightSemibold, 16.0);
        self.titleLabel.adjustsFontForContentSizeCategory = YES;
        self.titleLabel.textColor = [UIColor secondaryLabelColor];
        [self addSubview:self.titleLabel];
    }
    return self;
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
@interface QCDemoSettingRowView : UIView

/// 入口标识。
@property (nonatomic, copy) NSString *identifier;
/// 图标底板。
@property (nonatomic, strong) UIView *iconBackgroundView;
/// 图标。
@property (nonatomic, strong) UIImageView *iconView;
/// 标题标签。
@property (nonatomic, strong) UILabel *titleLabel;
/// 开关控件。
@property (nonatomic, strong) UISwitch *toggle;

/// 初始化设置行。
/// @param title 标题。
/// @param identifier 入口标识。
/// @param on 开关初始状态。
/// @param iconName SF Symbols 图标名。
/// @param tintColor 图标强调色。
- (instancetype)initWithTitle:(NSString *)title
                   identifier:(NSString *)identifier
                           on:(BOOL)on
                     iconName:(NSString *)iconName
                    tintColor:(UIColor *)tintColor;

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
        self.iconBackgroundView = [[UIView alloc] init];
        self.iconBackgroundView.backgroundColor = [tintColor colorWithAlphaComponent:0.14];
        self.iconBackgroundView.layer.cornerRadius = 9.0;
        self.iconBackgroundView.layer.masksToBounds = YES;
        [self addSubview:self.iconBackgroundView];

        UIImageSymbolConfiguration *iconConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0
                                                                                                weight:UIFontWeightSemibold];
        self.iconView = [[UIImageView alloc] initWithImage:[[UIImage systemImageNamed:iconName ?: @"circle.fill"]
                                                            imageWithConfiguration:iconConfig]];
        self.iconView.tintColor = tintColor;
        self.iconView.contentMode = UIViewContentModeScaleAspectFit;
        [self.iconBackgroundView addSubview:self.iconView];

        self.titleLabel = [[UILabel alloc] init];
        self.titleLabel.font = QCDemoScaledFont(UIFontTextStyleBody, 15.0, UIFontWeightRegular, 17.0);
        self.titleLabel.adjustsFontForContentSizeCategory = YES;
        self.titleLabel.textColor = [UIColor labelColor];
        self.titleLabel.text = title;
        self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        self.titleLabel.userInteractionEnabled = NO;
        [self addSubview:self.titleLabel];

        self.toggle = [[UISwitch alloc] init];
        self.toggle.on = on;
        self.toggle.accessibilityLabel = title;
        [self addSubview:self.toggle];
    }
    return self;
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

@interface QCDemoSettingsViewController ()

/// 首页提供的入口分组。
@property (nonatomic, copy) NSArray<QCDemoSettingSection *> *sections;
/// 滚动容器。
@property (nonatomic, strong) UIScrollView *scrollView;
/// 顶部渐变头图卡片。
@property (nonatomic, strong) QCDemoSettingsHeaderView *headerView;
/// 各分组标题。
@property (nonatomic, strong) NSMutableArray<QCDemoSectionHeaderView *> *sectionHeaders;
/// 各分组卡片容器。
@property (nonatomic, strong) NSMutableArray<UIView *> *sectionCards;
/// 各分组内的设置行。
@property (nonatomic, strong) NSMutableArray<NSArray<QCDemoSettingRowView *> *> *sectionRows;
/// 全部设置行（含悬浮按钮行），用于按开关反查所在行。
@property (nonatomic, strong) NSMutableArray<QCDemoSettingRowView *> *allRows;
/// 「更多选项」分组标题。
@property (nonatomic, strong) QCDemoSectionHeaderView *moreSectionHeader;
/// 「更多选项」卡片容器。
@property (nonatomic, strong) UIView *moreCardView;
/// 悬浮扫一扫按钮设置行。
@property (nonatomic, strong) QCDemoSettingRowView *floatingRow;
/// 底部说明卡片容器。
@property (nonatomic, strong) UIView *footerCardView;
/// 底部说明图标。
@property (nonatomic, strong) UIImageView *footerIconView;
/// 底部说明文案。
@property (nonatomic, strong) UILabel *footerLabel;
/// 「恢复全部显示」按钮。
@property (nonatomic, strong) UIButton *resetButton;

@end

@implementation QCDemoSettingsViewController

#pragma mark - Settings Storage

/// 读取当前被隐藏的入口标识集合。
/// @return 隐藏的入口标识集合。
+ (NSSet<NSString *> *)hiddenEntryIdentifiers {
    NSArray *stored = [[NSUserDefaults standardUserDefaults] arrayForKey:kQCDemoHiddenEntriesKey];
    if (![stored isKindOfClass:[NSArray class]]) {
        return [NSSet set];
    }
    NSMutableSet<NSString *> *result = [NSMutableSet set];
    for (id item in stored) {
        if ([item isKindOfClass:[NSString class]]) {
            [result addObject:item];
        }
    }
    return [result copy];
}

/// 写回隐藏入口集合并发送变更通知。
/// @param identifiers 隐藏的入口标识集合。
+ (void)storeHiddenEntryIdentifiers:(NSSet<NSString *> *)identifiers {
    [[NSUserDefaults standardUserDefaults] setObject:[identifiers.allObjects sortedArrayUsingSelector:@selector(compare:)]
                                               forKey:kQCDemoHiddenEntriesKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:QCDemoSettingsDidChangeNotification object:self];
}

/// 设置某个入口是否隐藏，并发送变更通知。
/// @param identifier 入口唯一标识。
/// @param hidden 是否隐藏。
+ (void)setEntryIdentifier:(NSString *)identifier hidden:(BOOL)hidden {
    if (identifier.length == 0) {
        return;
    }
    NSMutableSet<NSString *> *set = [[self hiddenEntryIdentifiers] mutableCopy];
    if (hidden) {
        [set addObject:identifier];
    } else {
        [set removeObject:identifier];
    }
    [self storeHiddenEntryIdentifiers:set];
}

/// 悬浮「扫一扫」按钮是否被隐藏。
/// @return 隐藏返回 YES。
+ (BOOL)isFloatingScanButtonHidden {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kQCDemoFloatingScanHiddenKey];
}

/// 设置悬浮「扫一扫」按钮是否隐藏，并发送变更通知。
/// @param hidden 是否隐藏。
+ (void)setFloatingScanButtonHidden:(BOOL)hidden {
    [[NSUserDefaults standardUserDefaults] setBool:hidden forKey:kQCDemoFloatingScanHiddenKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:QCDemoSettingsDidChangeNotification object:self];
}

/// 恢复全部入口与悬浮按钮为显示状态，并发送变更通知。
+ (void)resetAllSettings {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults removeObjectForKey:kQCDemoHiddenEntriesKey];
    [defaults removeObjectForKey:kQCDemoFloatingScanHiddenKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:QCDemoSettingsDidChangeNotification object:self];
}

#pragma mark - Life Cycle

/// 使用首页提供的分组初始化设置页。
/// @param sections 首页入口分组描述。
- (instancetype)initWithSections:(NSArray<QCDemoSettingSection *> *)sections {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _sections = [sections copy];
    }
    return self;
}

/// 初始化页面数据与界面。
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"设置";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.sectionHeaders = [NSMutableArray array];
    self.sectionCards = [NSMutableArray array];
    self.sectionRows = [NSMutableArray array];
    self.allRows = [NSMutableArray array];

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.backgroundColor = [UIColor clearColor];
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

    self.headerView = [[QCDemoSettingsHeaderView alloc] initWithFrame:CGRectZero];
    [self.scrollView addSubview:self.headerView];

    NSSet<NSString *> *hidden = [QCDemoSettingsViewController hiddenEntryIdentifiers];
    for (QCDemoSettingSection *section in self.sections) {
        QCDemoSectionHeaderView *header = [[QCDemoSectionHeaderView alloc]
            initWithTitle:section.title
                 iconName:[self sectionIconNameForTitle:section.title]];
        [self.scrollView addSubview:header];
        [self.sectionHeaders addObject:header];

        UIView *card = [self makeCardView];
        [self.scrollView addSubview:card];
        [self.sectionCards addObject:card];

        NSMutableArray<QCDemoSettingRowView *> *rows = [NSMutableArray array];
        for (QCDemoSettingItem *item in section.items) {
            BOOL on = ![hidden containsObject:item.identifier];
            QCDemoSettingRowView *row = [[QCDemoSettingRowView alloc] initWithTitle:item.title
                                                                         identifier:item.identifier
                                                                                 on:on
                                                                           iconName:[self iconNameForIdentifier:item.identifier]
                                                                          tintColor:[self tintColorForIdentifier:item.identifier]];
            [row.toggle addTarget:self action:@selector(rowSwitchChanged:) forControlEvents:UIControlEventValueChanged];
            [card addSubview:row];
            [rows addObject:row];
            [self.allRows addObject:row];
        }
        [self.sectionRows addObject:[rows copy]];
    }

    self.moreSectionHeader = [[QCDemoSectionHeaderView alloc] initWithTitle:@"更多选项"
                                                                   iconName:@"ellipsis.circle"];
    [self.scrollView addSubview:self.moreSectionHeader];
    self.moreCardView = [self makeCardView];
    [self.scrollView addSubview:self.moreCardView];
    self.floatingRow = [[QCDemoSettingRowView alloc] initWithTitle:@"悬浮「扫一扫」按钮"
                                                        identifier:kQCDemoFloatingScanIdentifier
                                                                on:![QCDemoSettingsViewController isFloatingScanButtonHidden]
                                                          iconName:@"viewfinder"
                                                         tintColor:[UIColor systemOrangeColor]];
    [self.floatingRow.toggle addTarget:self action:@selector(rowSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [self.moreCardView addSubview:self.floatingRow];
    [self.allRows addObject:self.floatingRow];

    self.footerCardView = [self makeCardView];
    [self.scrollView addSubview:self.footerCardView];
    UIImageSymbolConfiguration *infoConfig = [UIImageSymbolConfiguration configurationWithPointSize:14.0
                                                                                              weight:UIFontWeightSemibold];
    self.footerIconView = [[UIImageView alloc] initWithImage:[[UIImage systemImageNamed:@"info.circle.fill"]
                                                              imageWithConfiguration:infoConfig]];
    self.footerIconView.tintColor = [UIColor secondaryLabelColor];
    self.footerIconView.contentMode = UIViewContentModeScaleAspectFit;
    [self.footerCardView addSubview:self.footerIconView];

    self.footerLabel = [[UILabel alloc] init];
    self.footerLabel.font = QCDemoScaledFont(UIFontTextStyleFootnote, 12.5, UIFontWeightRegular, 14.0);
    self.footerLabel.adjustsFontForContentSizeCategory = YES;
    self.footerLabel.textColor = [UIColor secondaryLabelColor];
    self.footerLabel.numberOfLines = 0;
    self.footerLabel.text = @"关闭的入口会从首页隐藏；设置立即生效并保存在本机，可在下方一键恢复默认。";
    [self.footerCardView addSubview:self.footerLabel];

    self.resetButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *buttonConfig = [UIButtonConfiguration filledButtonConfiguration];
    buttonConfig.title = @"恢复全部显示";
    buttonConfig.image = [UIImage systemImageNamed:@"arrow.counterclockwise"];
    buttonConfig.imagePadding = 8.0;
    buttonConfig.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    buttonConfig.baseBackgroundColor = [UIColor systemBlueColor];
    buttonConfig.baseForegroundColor = [UIColor whiteColor];
    buttonConfig.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attributes) {
        NSMutableDictionary<NSAttributedStringKey, id> *result = [attributes mutableCopy];
        UIFont *font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
        result[NSFontAttributeName] = font;
        return [result copy];
    };
    self.resetButton.configuration = buttonConfig;
    self.resetButton.accessibilityLabel = @"恢复全部显示";
    [self.resetButton addTarget:self action:@selector(resetButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.scrollView addSubview:self.resetButton];
}

/// 视图完成布局后同步滚动容器与所有子控件的 Frame。
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGFloat width = CGRectGetWidth(self.view.bounds);
    CGFloat left = 0.0;
    CGFloat contentWidth = 0.0;
    QCDemoContentMetrics(width, insets, 20.0, &left, &contentWidth);
    self.scrollView.frame = self.view.bounds;

    CGFloat y = 16.0;
    CGFloat headerHeight = [self.headerView preferredHeightForWidth:contentWidth];
    self.headerView.frame = CGRectMake(left, y, contentWidth, headerHeight);
    y = CGRectGetMaxY(self.headerView.frame) + 24.0;

    for (NSUInteger index = 0; index < self.sections.count; index++) {
        QCDemoSectionHeaderView *header = self.sectionHeaders[index];
        UIView *card = self.sectionCards[index];
        NSArray<QCDemoSettingRowView *> *rows = self.sectionRows[index];
        header.frame = CGRectMake(left, y, contentWidth, 20.0);
        y = CGRectGetMaxY(header.frame) + 8.0;
        card.frame = CGRectMake(left, y, contentWidth, rows.count * kQCDemoSettingRowHeight);
        [self layoutRows:rows inCard:card];
        y = CGRectGetMaxY(card.frame) + 24.0;
    }

    self.moreSectionHeader.frame = CGRectMake(left, y, contentWidth, 20.0);
    y = CGRectGetMaxY(self.moreSectionHeader.frame) + 8.0;
    self.moreCardView.frame = CGRectMake(left, y, contentWidth, kQCDemoSettingRowHeight);
    [self layoutRows:@[self.floatingRow] inCard:self.moreCardView];
    y = CGRectGetMaxY(self.moreCardView.frame) + 18.0;

    CGSize footerFit = [self.footerLabel sizeThatFits:CGSizeMake(MAX(0.0, contentWidth - 58.0), CGFLOAT_MAX)];
    CGFloat footerHeight = MAX(56.0, ceil(footerFit.height) + 28.0);
    self.footerCardView.frame = CGRectMake(left, y, contentWidth, footerHeight);
    self.footerIconView.frame = CGRectMake(16.0, (footerHeight - 16.0) * 0.5, 16.0, 16.0);
    self.footerLabel.frame = CGRectMake(42.0, (footerHeight - ceil(footerFit.height)) * 0.5,
                                        MAX(0.0, contentWidth - 58.0), ceil(footerFit.height));
    y = CGRectGetMaxY(self.footerCardView.frame) + 16.0;

    self.resetButton.frame = CGRectMake(left, y, contentWidth, 50.0);
    y = CGRectGetMaxY(self.resetButton.frame) + 24.0;

    self.scrollView.contentSize = CGSizeMake(width, MAX(y, CGRectGetHeight(self.view.bounds)));
}

#pragma mark - UI

/// 创建分组卡片容器。
/// @return 返回配置完成的卡片视图。
- (UIView *)makeCardView {
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 14.0;
    card.layer.masksToBounds = YES;
    return card;
}

/// 在卡片内自上而下排布设置行。
/// @param rows 设置行列表。
/// @param card 卡片容器。
- (void)layoutRows:(NSArray<QCDemoSettingRowView *> *)rows inCard:(UIView *)card {
    CGFloat width = CGRectGetWidth(card.bounds);
    CGFloat y = 0.0;
    for (QCDemoSettingRowView *row in rows) {
        row.frame = CGRectMake(0.0, y, width, kQCDemoSettingRowHeight);
        y = CGRectGetMaxY(row.frame);
    }
}

/// 返回分组标题对应的图标名。
/// @param title 分组标题。
/// @return SF Symbols 图标名。
- (NSString *)sectionIconNameForTitle:(NSString *)title {
    if ([title isEqualToString:@"扫码"]) {
        return @"qrcode.viewfinder";
    }
    if ([title isEqualToString:@"图片识别"]) {
        return @"photo.on.rectangle.angled";
    }
    if ([title isEqualToString:@"生成与工具"]) {
        return @"wand.and.stars";
    }
    if ([title isEqualToString:@"接入方式示例"]) {
        return @"puzzlepiece.extension";
    }
    return @"square.grid.2x2";
}

/// 返回入口标识对应的图标名。
/// @param identifier 入口标识。
/// @return SF Symbols 图标名。
- (NSString *)iconNameForIdentifier:(NSString *)identifier {
    NSDictionary<NSString *, NSString *> *icons = @{
        @"home.scan": @"qrcode.viewfinder",
        @"home.scan.oned": @"barcode.viewfinder",
        @"home.scan.twod": @"qrcode.viewfinder",
        @"home.scan.maxicode": @"hexagon",
        @"home.scan.mixed": @"viewfinder.circle",
        @"home.image.smart": @"sparkles",
        @"home.image.qr": @"photo.on.rectangle",
        @"home.image.oned": @"photo.on.rectangle",
        @"home.image.twod": @"photo.on.rectangle.angled",
        @"home.tool.generate": @"plus.viewfinder",
        @"home.tool.sample": @"checklist",
        @"home.tool.watermark": @"lock.doc",
        @"home.integration.push": @"arrow.up.right.square",
        @"home.integration.custom": @"slider.horizontal.3",
        @"home.integration.multi": @"square.grid.2x2",
    };
    return icons[identifier] ?: @"circle.fill";
}

/// 返回入口标识对应的图标强调色。
/// @param identifier 入口标识。
/// @return 强调色。
- (UIColor *)tintColorForIdentifier:(NSString *)identifier {
    if ([identifier hasPrefix:@"home.scan"]) {
        if ([identifier isEqualToString:@"home.scan.mixed"]) {
            return [UIColor systemGreenColor];
        }
        if ([identifier isEqualToString:@"home.scan.oned"]) {
            return [UIColor systemPinkColor];
        }
        if ([identifier isEqualToString:@"home.scan.twod"]) {
            return [UIColor systemRedColor];
        }
        if ([identifier isEqualToString:@"home.scan.maxicode"]) {
            return [UIColor systemTealColor];
        }
        return [UIColor systemBlueColor];
    }
    if ([identifier hasPrefix:@"home.image"]) {
        if ([identifier isEqualToString:@"home.image.smart"]) {
            return [UIColor systemBlueColor];
        }
        if ([identifier isEqualToString:@"home.image.oned"]) {
            return [UIColor systemPurpleColor];
        }
        if ([identifier isEqualToString:@"home.image.twod"]) {
            return [UIColor systemBrownColor];
        }
        return [UIColor systemIndigoColor];
    }
    if ([identifier hasPrefix:@"home.tool"]) {
        if ([identifier isEqualToString:@"home.tool.generate"]) {
            return [UIColor systemGreenColor];
        }
        if ([identifier isEqualToString:@"home.tool.watermark"]) {
            return [UIColor systemPurpleColor];
        }
        return [UIColor systemTealColor];
    }
    if ([identifier isEqualToString:@"home.integration.multi"]) {
        return [UIColor systemOrangeColor];
    }
    if ([identifier isEqualToString:@"home.integration.custom"]) {
        return [UIColor systemTealColor];
    }
    return [UIColor systemIndigoColor];
}

#pragma mark - Event Response

/// 开关变化：立即持久化并对首页生效。
/// @param sender 发生变化的开关。
- (void)rowSwitchChanged:(UISwitch *)sender {
    QCDemoSettingRowView *targetRow = nil;
    for (QCDemoSettingRowView *row in self.allRows) {
        if (row.toggle == sender) {
            targetRow = row;
            break;
        }
    }
    if (targetRow == nil) {
        return;
    }
    if ([targetRow.identifier isEqualToString:kQCDemoFloatingScanIdentifier]) {
        [QCDemoSettingsViewController setFloatingScanButtonHidden:!sender.isOn];
    } else {
        [QCDemoSettingsViewController setEntryIdentifier:targetRow.identifier hidden:!sender.isOn];
    }
}

/// 点击「恢复全部显示」：清除所有隐藏设置并同步开关状态。
- (void)resetButtonTapped {
    [QCDemoSettingsViewController resetAllSettings];
    NSSet<NSString *> *hidden = [QCDemoSettingsViewController hiddenEntryIdentifiers];
    BOOL floatingHidden = [QCDemoSettingsViewController isFloatingScanButtonHidden];
    for (QCDemoSettingRowView *row in self.allRows) {
        if ([row.identifier isEqualToString:kQCDemoFloatingScanIdentifier]) {
            row.toggle.on = !floatingHidden;
        } else {
            row.toggle.on = ![hidden containsObject:row.identifier];
        }
    }
}

@end