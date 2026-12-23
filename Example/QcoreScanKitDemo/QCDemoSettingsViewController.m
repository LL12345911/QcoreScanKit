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

/// QCDemoSettingRowView：一行「标题 + 开关」的设置项。
@interface QCDemoSettingRowView : UIView

/// 入口标识。
@property (nonatomic, copy) NSString *identifier;
/// 标题标签。
@property (nonatomic, strong) UILabel *titleLabel;
/// 开关控件。
@property (nonatomic, strong) UISwitch *toggle;

/// 初始化设置行。
/// @param title 标题。
/// @param identifier 入口标识。
/// @param on 开关初始状态。
- (instancetype)initWithTitle:(NSString *)title identifier:(NSString *)identifier on:(BOOL)on;

@end

@implementation QCDemoSettingRowView

/// 初始化设置行并创建子视图。
/// @param title 标题。
/// @param identifier 入口标识。
/// @param on 开关初始状态。
- (instancetype)initWithTitle:(NSString *)title identifier:(NSString *)identifier on:(BOOL)on {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.identifier = identifier;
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

/// 同步标题与开关的 Frame。
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    CGFloat toggleWidth = self.toggle.intrinsicContentSize.width;
    self.toggle.frame = CGRectMake(width - 16.0 - toggleWidth, (height - 31.0) * 0.5, toggleWidth, 31.0);
    CGFloat titleWidth = MAX(0.0, CGRectGetMinX(self.toggle.frame) - 12.0 - 16.0);
    self.titleLabel.frame = CGRectMake(16.0, 0.0, titleWidth, height);
}

@end

@interface QCDemoSettingsViewController ()

/// 首页提供的入口分组。
@property (nonatomic, copy) NSArray<QCDemoSettingSection *> *sections;
/// 滚动容器。
@property (nonatomic, strong) UIScrollView *scrollView;
/// 各分组标题标签。
@property (nonatomic, strong) NSMutableArray<UILabel *> *sectionLabels;
/// 各分组卡片容器。
@property (nonatomic, strong) NSMutableArray<UIView *> *sectionCards;
/// 各分组内的设置行。
@property (nonatomic, strong) NSMutableArray<NSArray<QCDemoSettingRowView *> *> *sectionRows;
/// 全部设置行（含悬浮按钮行），用于按开关反查所在行。
@property (nonatomic, strong) NSMutableArray<QCDemoSettingRowView *> *allRows;
/// 「更多选项」分组标题。
@property (nonatomic, strong) UILabel *moreSectionLabel;
/// 「更多选项」卡片容器。
@property (nonatomic, strong) UIView *moreCardView;
/// 悬浮扫一扫按钮设置行。
@property (nonatomic, strong) QCDemoSettingRowView *floatingRow;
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
    self.sectionLabels = [NSMutableArray array];
    self.sectionCards = [NSMutableArray array];
    self.sectionRows = [NSMutableArray array];
    self.allRows = [NSMutableArray array];

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.backgroundColor = [UIColor clearColor];
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

    NSSet<NSString *> *hidden = [QCDemoSettingsViewController hiddenEntryIdentifiers];
    for (QCDemoSettingSection *section in self.sections) {
        UILabel *label = [self makeSectionLabel:section.title];
        [self.scrollView addSubview:label];
        [self.sectionLabels addObject:label];

        UIView *card = [self makeCardView];
        [self.scrollView addSubview:card];
        [self.sectionCards addObject:card];

        NSMutableArray<QCDemoSettingRowView *> *rows = [NSMutableArray array];
        for (QCDemoSettingItem *item in section.items) {
            BOOL on = ![hidden containsObject:item.identifier];
            QCDemoSettingRowView *row = [[QCDemoSettingRowView alloc] initWithTitle:item.title
                                                                         identifier:item.identifier
                                                                                 on:on];
            [row.toggle addTarget:self action:@selector(rowSwitchChanged:) forControlEvents:UIControlEventValueChanged];
            [card addSubview:row];
            [rows addObject:row];
            [self.allRows addObject:row];
        }
        [self.sectionRows addObject:[rows copy]];
    }

    self.moreSectionLabel = [self makeSectionLabel:@"更多选项"];
    [self.scrollView addSubview:self.moreSectionLabel];
    self.moreCardView = [self makeCardView];
    [self.scrollView addSubview:self.moreCardView];
    self.floatingRow = [[QCDemoSettingRowView alloc] initWithTitle:@"悬浮「扫一扫」按钮"
                                                        identifier:kQCDemoFloatingScanIdentifier
                                                                on:![QCDemoSettingsViewController isFloatingScanButtonHidden]];
    [self.floatingRow.toggle addTarget:self action:@selector(rowSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [self.moreCardView addSubview:self.floatingRow];
    [self.allRows addObject:self.floatingRow];

    self.footerLabel = [[UILabel alloc] init];
    self.footerLabel.font = QCDemoScaledFont(UIFontTextStyleFootnote, 12.5, UIFontWeightRegular, 14.0);
    self.footerLabel.textColor = [UIColor secondaryLabelColor];
    self.footerLabel.numberOfLines = 0;
    self.footerLabel.text = @"关闭的入口会从首页隐藏；设置立即生效并保存在本机，可在下方一键恢复默认。";
    [self.scrollView addSubview:self.footerLabel];

    self.resetButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.resetButton.titleLabel.font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
    self.resetButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    [self.resetButton setTitle:@"恢复全部显示" forState:UIControlStateNormal];
    [self.resetButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.resetButton.backgroundColor = [UIColor systemBlueColor];
    self.resetButton.layer.cornerRadius = 14.0;
    self.resetButton.layer.masksToBounds = YES;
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
    for (NSUInteger index = 0; index < self.sections.count; index++) {
        UILabel *label = self.sectionLabels[index];
        UIView *card = self.sectionCards[index];
        NSArray<QCDemoSettingRowView *> *rows = self.sectionRows[index];
        label.frame = CGRectMake(left + 4.0, y, contentWidth - 8.0, 20.0);
        y = CGRectGetMaxY(label.frame) + 8.0;
        card.frame = CGRectMake(left, y, contentWidth, rows.count * kQCDemoSettingRowHeight);
        [self layoutRows:rows inCard:card];
        y = CGRectGetMaxY(card.frame) + 24.0;
    }

    self.moreSectionLabel.frame = CGRectMake(left + 4.0, y, contentWidth - 8.0, 20.0);
    y = CGRectGetMaxY(self.moreSectionLabel.frame) + 8.0;
    self.moreCardView.frame = CGRectMake(left, y, contentWidth, kQCDemoSettingRowHeight);
    [self layoutRows:@[self.floatingRow] inCard:self.moreCardView];
    y = CGRectGetMaxY(self.moreCardView.frame) + 14.0;

    CGSize footerFit = [self.footerLabel sizeThatFits:CGSizeMake(contentWidth - 8.0, CGFLOAT_MAX)];
    self.footerLabel.frame = CGRectMake(left + 4.0, y, contentWidth - 8.0, ceil(footerFit.height));
    y = CGRectGetMaxY(self.footerLabel.frame) + 16.0;

    self.resetButton.frame = CGRectMake(left, y, contentWidth, 50.0);
    y = CGRectGetMaxY(self.resetButton.frame) + 24.0;

    self.scrollView.contentSize = CGSizeMake(width, MAX(y, CGRectGetHeight(self.view.bounds)));
}

#pragma mark - UI

/// 创建分组标题标签。
/// @param text 标题文本。
/// @return 返回配置完成的标签。
- (UILabel *)makeSectionLabel:(NSString *)text {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = QCDemoScaledFont(UIFontTextStyleFootnote, 13.0, UIFontWeightSemibold, 16.0);
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = [UIColor secondaryLabelColor];
    return label;
}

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