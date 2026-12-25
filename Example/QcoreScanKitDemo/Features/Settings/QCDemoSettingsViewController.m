//
//  QCDemoSettingsViewController.m
//  QcoreScanKitDemo
//
//  纯 Frame 手动布局，不使用 UIStackView / xib / storyboard。
//  开关变化后立即写入 NSUserDefaults 并发出 QCDemoSettingsDidChangeNotification。
//

#import "QCDemoSettingsViewController.h"
#import "QCDemoLayout.h"
#import "QCDemoSettingsComponents.h"

NSNotificationName const QCDemoSettingsDidChangeNotification = @"QCDemoSettingsDidChangeNotification";

/// 隐藏入口标识数组的持久化键。
static NSString * const kQCDemoHiddenEntriesKey = @"QCDemoHiddenEntries";
/// 悬浮扫一扫按钮隐藏标记的持久化键。
static NSString * const kQCDemoFloatingScanHiddenKey = @"QCDemoFloatingScanHidden";
/// 相册多码识别开关的持久化键。
static NSString * const kQCDemoAlbumMultiCodeEnabledKey = @"QCDemoAlbumMultiCodeEnabled";
/// 扫码实时多码选择开关的持久化键。
static NSString * const kQCDemoLiveMultiCodeSelectionEnabledKey = @"QCDemoLiveMultiCodeSelectionEnabled";
/// 悬浮按钮行的特殊标识。
static NSString * const kQCDemoFloatingScanIdentifier = @"home.floating.scan";
/// 相册多码开关行的特殊标识。
static NSString * const kQCDemoAlbumMultiCodeIdentifier = @"scan.album.multi";
/// 扫码实时多码选择开关行的特殊标识。
static NSString * const kQCDemoLiveMultiCodeIdentifier = @"scan.live.multi";
/// 设置行高度。
static const CGFloat kQCDemoSettingRowHeight = 52.0;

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
/// 相册多码识别开关设置行。
@property (nonatomic, strong) QCDemoSettingRowView *albumMultiCodeRow;
/// 扫码实时多码选择开关设置行。
@property (nonatomic, strong) QCDemoSettingRowView *liveMultiCodeRow;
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

/// 相册多码识别开关是否开启，默认 NO（仅返回首个有效结果）。
+ (BOOL)isAlbumMultiCodeEnabled {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kQCDemoAlbumMultiCodeEnabledKey];
}

/// 设置相册多码识别开关，并发送变更通知。
/// @param enabled 是否开启相册多码识别。
+ (void)setAlbumMultiCodeEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kQCDemoAlbumMultiCodeEnabledKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:QCDemoSettingsDidChangeNotification object:self];
}

/// 多码返回方式开关是否开启，默认 YES（点选返回：多码时不自动返回，点击候选返回对应码值）；关闭为自动返回。
+ (BOOL)isLiveMultiCodeSelectionEnabled {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:kQCDemoLiveMultiCodeSelectionEnabledKey] == nil) {
        return YES;
    }
    return [defaults boolForKey:kQCDemoLiveMultiCodeSelectionEnabledKey];
}

/// 设置多码返回方式开关（YES 点选返回 / NO 自动返回），并发送变更通知。
/// @param enabled YES 为多码点击返回，NO 为多码自动返回。
+ (void)setLiveMultiCodeSelectionEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kQCDemoLiveMultiCodeSelectionEnabledKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:QCDemoSettingsDidChangeNotification object:self];
}

/// 恢复全部入口、悬浮按钮与相册多码开关为默认状态，并发送变更通知。
+ (void)resetAllSettings {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults removeObjectForKey:kQCDemoHiddenEntriesKey];
    [defaults removeObjectForKey:kQCDemoFloatingScanHiddenKey];
    [defaults removeObjectForKey:kQCDemoAlbumMultiCodeEnabledKey];
    [defaults removeObjectForKey:kQCDemoLiveMultiCodeSelectionEnabledKey];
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

    [self.view addSubview:self.scrollView];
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

    [self.scrollView addSubview:self.moreSectionHeader];
    [self.scrollView addSubview:self.moreCardView];
    [self.moreCardView addSubview:self.floatingRow];
    [self.moreCardView addSubview:self.albumMultiCodeRow];
    [self.moreCardView addSubview:self.liveMultiCodeRow];
    [self.allRows addObject:self.floatingRow];
    [self.allRows addObject:self.albumMultiCodeRow];
    [self.allRows addObject:self.liveMultiCodeRow];

    [self.scrollView addSubview:self.footerCardView];
    [self.footerCardView addSubview:self.footerIconView];
    [self.footerCardView addSubview:self.footerLabel];
    [self.scrollView addSubview:self.resetButton];
}

#pragma mark - Lazy Loading

/// 滚动容器。
- (UIScrollView *)scrollView {
    if (!_scrollView) {
        _scrollView = [[UIScrollView alloc] init];
        _scrollView.backgroundColor = [UIColor clearColor];
        _scrollView.alwaysBounceVertical = YES;
    }
    return _scrollView;
}

/// 顶部渐变头图卡片。
- (QCDemoSettingsHeaderView *)headerView {
    if (!_headerView) {
        _headerView = [[QCDemoSettingsHeaderView alloc] initWithFrame:CGRectZero];
    }
    return _headerView;
}

/// 各分组标题。
- (NSMutableArray<QCDemoSectionHeaderView *> *)sectionHeaders {
    if (!_sectionHeaders) {
        _sectionHeaders = [NSMutableArray array];
    }
    return _sectionHeaders;
}

/// 各分组卡片容器。
- (NSMutableArray<UIView *> *)sectionCards {
    if (!_sectionCards) {
        _sectionCards = [NSMutableArray array];
    }
    return _sectionCards;
}

/// 各分组内的设置行。
- (NSMutableArray<NSArray<QCDemoSettingRowView *> *> *)sectionRows {
    if (!_sectionRows) {
        _sectionRows = [NSMutableArray array];
    }
    return _sectionRows;
}

/// 全部设置行（含悬浮按钮行），用于按开关反查所在行。
- (NSMutableArray<QCDemoSettingRowView *> *)allRows {
    if (!_allRows) {
        _allRows = [NSMutableArray array];
    }
    return _allRows;
}

/// 「更多选项」分组标题。
- (QCDemoSectionHeaderView *)moreSectionHeader {
    if (!_moreSectionHeader) {
        _moreSectionHeader = [[QCDemoSectionHeaderView alloc] initWithTitle:@"更多选项"
                                                                   iconName:@"ellipsis.circle"];
    }
    return _moreSectionHeader;
}

/// 「更多选项」卡片容器。
- (UIView *)moreCardView {
    if (!_moreCardView) {
        _moreCardView = [self makeCardView];
    }
    return _moreCardView;
}

/// 悬浮扫一扫按钮设置行。
- (QCDemoSettingRowView *)floatingRow {
    if (!_floatingRow) {
        _floatingRow = [[QCDemoSettingRowView alloc] initWithTitle:@"悬浮「扫一扫」按钮"
                                                         identifier:kQCDemoFloatingScanIdentifier
                                                                 on:![QCDemoSettingsViewController isFloatingScanButtonHidden]
                                                           iconName:@"viewfinder"
                                                          tintColor:[UIColor systemOrangeColor]];
        [_floatingRow.toggle addTarget:self action:@selector(rowSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    }
    return _floatingRow;
}

/// 相册多码识别开关设置行，默认关闭。
- (QCDemoSettingRowView *)albumMultiCodeRow {
    if (!_albumMultiCodeRow) {
        _albumMultiCodeRow = [[QCDemoSettingRowView alloc] initWithTitle:@"相册多码识别"
                                                              identifier:kQCDemoAlbumMultiCodeIdentifier
                                                                      on:[QCDemoSettingsViewController isAlbumMultiCodeEnabled]
                                                                iconName:@"square.grid.2x2"
                                                               tintColor:[UIColor systemIndigoColor]];
        [_albumMultiCodeRow.toggle addTarget:self action:@selector(rowSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    }
    return _albumMultiCodeRow;
}

/// 多码返回方式开关设置行，默认开启（点击返回）；关闭为自动返回。
- (QCDemoSettingRowView *)liveMultiCodeRow {
    if (!_liveMultiCodeRow) {
        _liveMultiCodeRow = [[QCDemoSettingRowView alloc] initWithTitle:@"多码点击返回"
                                                               identifier:kQCDemoLiveMultiCodeIdentifier
                                                                       on:[QCDemoSettingsViewController isLiveMultiCodeSelectionEnabled]
                                                                 iconName:@"viewfinder.circle"
                                                                tintColor:[UIColor systemGreenColor]];
        [_liveMultiCodeRow.toggle addTarget:self action:@selector(rowSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    }
    return _liveMultiCodeRow;
}

/// 底部说明卡片容器。
- (UIView *)footerCardView {
    if (!_footerCardView) {
        _footerCardView = [self makeCardView];
    }
    return _footerCardView;
}

/// 底部说明图标。
- (UIImageView *)footerIconView {
    if (!_footerIconView) {
        UIImageSymbolConfiguration *infoConfig = [UIImageSymbolConfiguration configurationWithPointSize:14.0
                                                                                                  weight:UIFontWeightSemibold];
        _footerIconView = [[UIImageView alloc] initWithImage:[[UIImage systemImageNamed:@"info.circle.fill"]
                                                              imageWithConfiguration:infoConfig]];
        _footerIconView.tintColor = [UIColor secondaryLabelColor];
        _footerIconView.contentMode = UIViewContentModeScaleAspectFit;
    }
    return _footerIconView;
}

/// 底部说明文案。
- (UILabel *)footerLabel {
    if (!_footerLabel) {
        _footerLabel = [[UILabel alloc] init];
        _footerLabel.font = QCDemoScaledFont(UIFontTextStyleFootnote, 12.5, UIFontWeightRegular, 14.0);
        _footerLabel.adjustsFontForContentSizeCategory = YES;
        _footerLabel.textColor = [UIColor secondaryLabelColor];
        _footerLabel.numberOfLines = 0;
        _footerLabel.text = @"关闭的入口会从首页隐藏；相册多码识别默认关闭，开启后相册选图与图片识别会返回全部有效结果；多码点击返回默认开启，实时扫码同屏多码时不自动返回，点击候选框返回对应码值，关闭后改为自动返回离画面中心最近的结果；设置立即生效并保存在本机，可在下方一键恢复默认。";
    }
    return _footerLabel;
}

/// 「恢复全部显示」按钮。
- (UIButton *)resetButton {
    if (!_resetButton) {
        _resetButton = [UIButton buttonWithType:UIButtonTypeSystem];
        UIButtonConfiguration *buttonConfig = [UIButtonConfiguration filledButtonConfiguration];
        buttonConfig.title = @"恢复默认设置";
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
        _resetButton.configuration = buttonConfig;
        _resetButton.accessibilityLabel = @"恢复默认设置";
        [_resetButton addTarget:self action:@selector(resetButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _resetButton;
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
    NSArray<QCDemoSettingRowView *> *moreRows = @[self.floatingRow, self.albumMultiCodeRow, self.liveMultiCodeRow];
    self.moreCardView.frame = CGRectMake(left, y, contentWidth, moreRows.count * kQCDemoSettingRowHeight);
    [self layoutRows:moreRows inCard:self.moreCardView];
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
    } else if ([targetRow.identifier isEqualToString:kQCDemoAlbumMultiCodeIdentifier]) {
        [QCDemoSettingsViewController setAlbumMultiCodeEnabled:sender.isOn];
    } else if ([targetRow.identifier isEqualToString:kQCDemoLiveMultiCodeIdentifier]) {
        [QCDemoSettingsViewController setLiveMultiCodeSelectionEnabled:sender.isOn];
    } else {
        [QCDemoSettingsViewController setEntryIdentifier:targetRow.identifier hidden:!sender.isOn];
    }
}

/// 点击「恢复全部显示」：清除所有隐藏设置并同步开关状态。
- (void)resetButtonTapped {
    [QCDemoSettingsViewController resetAllSettings];
    NSSet<NSString *> *hidden = [QCDemoSettingsViewController hiddenEntryIdentifiers];
    BOOL floatingHidden = [QCDemoSettingsViewController isFloatingScanButtonHidden];
    BOOL albumMultiEnabled = [QCDemoSettingsViewController isAlbumMultiCodeEnabled];
    BOOL liveMultiEnabled = [QCDemoSettingsViewController isLiveMultiCodeSelectionEnabled];
    for (QCDemoSettingRowView *row in self.allRows) {
        if ([row.identifier isEqualToString:kQCDemoFloatingScanIdentifier]) {
            row.toggle.on = !floatingHidden;
        } else if ([row.identifier isEqualToString:kQCDemoAlbumMultiCodeIdentifier]) {
            row.toggle.on = albumMultiEnabled;
        } else if ([row.identifier isEqualToString:kQCDemoLiveMultiCodeIdentifier]) {
            row.toggle.on = liveMultiEnabled;
        } else {
            row.toggle.on = ![hidden containsObject:row.identifier];
        }
    }
}

@end