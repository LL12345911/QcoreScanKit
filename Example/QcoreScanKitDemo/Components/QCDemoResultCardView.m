//
//  QCDemoResultCardView.m
//  QcoreScanKitDemo
//
//  解码结果卡片：展示单条码值、单独复制、一键打开链接与可折叠的技术详情。
//

#import "QCDemoResultCardView.h"
#import "QCDemoLayout.h"

/// 卡片内边距。
static const CGFloat kQCDemoResultCardPadding = 14.0;
/// 卡片顶部「码类 + 来源 + 复制」行高度。
static const CGFloat kQCDemoResultHeaderHeight = 28.0;
/// 复制按钮宽度。
static const CGFloat kQCDemoResultCopyWidth = 52.0;
/// 码类徽标高度。
static const CGFloat kQCDemoResultBadgeHeight = 22.0;
/// 链接按钮高度。
static const CGFloat kQCDemoResultLinkHeight = 32.0;
/// 技术详情切换按钮高度。
static const CGFloat kQCDemoResultToggleHeight = 26.0;

/// 卡片内部各子视图的 Frame 与总高度。
typedef struct {
    CGRect headerRect;
    CGRect badgeRect;
    CGRect copyRect;
    CGRect valueRect;
    CGRect linkRect;
    CGRect toggleRect;
    CGRect detailRect;
    CGFloat totalHeight;
} QCDemoResultCardLayout;

/// 码值字体：随系统动态字体缩放。
static UIFont *QCDemoResultValueFont(void) {
    return [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:[UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium]];
}

/// 技术详情字体：随系统动态字体缩放。
static UIFont *QCDemoResultDetailFont(void) {
    return [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote] scaledFontForFont:[UIFont systemFontOfSize:12.5]];
}

/// 计算多行文本在指定宽度下的高度。
/// @param text 文本。
/// @param font 字体。
/// @param width 可用宽度。
/// @return 向上取整后的高度；文本为空或宽度无效时返回 0。
static CGFloat QCDemoResultTextHeight(NSString *text, UIFont *font, CGFloat width) {
    if (text.length == 0 || width <= 0.0) {
        return 0.0;
    }
    CGRect rect = [text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX)
                                     options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                                  attributes:@{NSFontAttributeName: font}
                                     context:nil];
    return ceil(CGRectGetHeight(rect));
}

/// 生成头部码类徽标文案；多结果时带序号前缀。
/// @param item 结果条目。
/// @param sequenceNumber 结果序号；0 表示不显示。
/// @return 徽标文案。
static NSString *QCDemoResultBadgeText(QCDemoResultItem *item, NSUInteger sequenceNumber) {
    if (sequenceNumber == 0) {
        return item.symbology;
    }
    return [NSString stringWithFormat:@"#%lu · %@", (unsigned long)sequenceNumber, item.symbology];
}

/// 计算卡片布局；布局与高度计算共用同一份逻辑，保证两者一致。
/// @param item 结果条目。
/// @param sequenceNumber 结果序号；0 表示不显示。
/// @param width 卡片宽度。
/// @param expanded 技术详情是否展开。
/// @return 各子视图 Frame 与总高度。
static QCDemoResultCardLayout QCDemoResultCardComputeLayout(QCDemoResultItem *item, NSUInteger sequenceNumber, CGFloat width, BOOL expanded) {
    QCDemoResultCardLayout layout;
    memset(&layout, 0, sizeof(layout));
    CGFloat contentWidth = MAX(width - kQCDemoResultCardPadding * 2.0, 1.0);
    CGFloat y = kQCDemoResultCardPadding;

    layout.headerRect = CGRectMake(kQCDemoResultCardPadding, y, contentWidth, kQCDemoResultHeaderHeight);
    layout.copyRect = CGRectMake(kQCDemoResultCardPadding + contentWidth - kQCDemoResultCopyWidth,
                                 y,
                                 kQCDemoResultCopyWidth,
                                 kQCDemoResultHeaderHeight);

    // 徽标按码类文字自适应宽度，但要给右侧复制按钮留出空间。
    UIFont *badgeFont = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
    NSString *badgeText = QCDemoResultBadgeText(item, sequenceNumber);
    CGSize badgeTextSize = [badgeText sizeWithAttributes:@{NSFontAttributeName: badgeFont}];
    CGFloat maxBadgeWidth = MAX(contentWidth - kQCDemoResultCopyWidth - 8.0, 32.0);
    CGFloat badgeWidth = MIN(ceil(badgeTextSize.width) + 16.0, maxBadgeWidth);
    layout.badgeRect = CGRectMake(kQCDemoResultCardPadding,
                                  y + (kQCDemoResultHeaderHeight - kQCDemoResultBadgeHeight) * 0.5,
                                  badgeWidth,
                                  kQCDemoResultBadgeHeight);
    y += kQCDemoResultHeaderHeight + 10.0;

    CGFloat valueHeight = MAX(QCDemoResultTextHeight(item.value, QCDemoResultValueFont(), contentWidth), 20.0);
    layout.valueRect = CGRectMake(kQCDemoResultCardPadding, y, contentWidth, valueHeight);
    y += valueHeight;

    if (item.linkURL != nil) {
        y += 8.0;
        layout.linkRect = CGRectMake(kQCDemoResultCardPadding, y, 108.0, kQCDemoResultLinkHeight);
        y += kQCDemoResultLinkHeight;
    }

    if (item.detailLines.count > 0) {
        y += 10.0;
        layout.toggleRect = CGRectMake(kQCDemoResultCardPadding, y, 132.0, kQCDemoResultToggleHeight);
        y += kQCDemoResultToggleHeight;
        if (expanded) {
            NSString *detailText = [item.detailLines componentsJoinedByString:@"\n"];
            CGFloat detailHeight = QCDemoResultTextHeight(detailText, QCDemoResultDetailFont(), contentWidth);
            y += 6.0;
            layout.detailRect = CGRectMake(kQCDemoResultCardPadding, y, contentWidth, detailHeight);
            y += detailHeight;
        }
    }

    layout.totalHeight = y + kQCDemoResultCardPadding;
    return layout;
}

#pragma mark - QCDemoResultItem

@implementation QCDemoResultItem

/// 构造结果条目并识别码值是否为可打开的链接。
- (instancetype)initWithValue:(NSString *)value
                    symbology:(NSString *)symbology
                       source:(nullable NSString *)source
                  detailLines:(NSArray<NSString *> *)detailLines {
    self = [super init];
    if (self) {
        _value = [value copy] ?: @"";
        _symbology = [symbology copy] ?: @"";
        _source = [source copy];
        _detailLines = [detailLines copy] ?: @[];
        _linkURL = QCDemoLinkURLFromText(_value);
    }
    return self;
}

/// 转为可持久化的属性列表字典。
- (NSDictionary<NSString *, id> *)dictionaryRepresentation {
    return @{
        @"value": self.value,
        @"symbology": self.symbology,
        @"source": self.source ?: @"",
        @"detailLines": self.detailLines ?: @[],
    };
}

/// 由持久化字典恢复结果条目；缺少 value 时返回 nil。
+ (nullable instancetype)itemWithDictionary:(NSDictionary<NSString *, id> *)dictionary {
    id value = dictionary[@"value"];
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    id symbology = dictionary[@"symbology"];
    id source = dictionary[@"source"];
    id detailLines = dictionary[@"detailLines"];
    return [[self alloc] initWithValue:(NSString *)value
                             symbology:[symbology isKindOfClass:[NSString class]] ? (NSString *)symbology : @""
                                source:([source isKindOfClass:[NSString class]] && [(NSString *)source length] > 0)
                                       ? (NSString *)source : nil
                           detailLines:[detailLines isKindOfClass:[NSArray class]] ? (NSArray<NSString *> *)detailLines : @[]];
}

/// 判断码值是否为可一键打开的 http / https 链接。
/// @param text 码值文本。
/// @return 合法链接返回 URL，否则返回 nil。
static NSURL * _Nullable QCDemoLinkURLFromText(NSString *text) {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || trimmed.length > 2048) {
        return nil;
    }
    NSString *lowercase = trimmed.lowercaseString;
    if (![lowercase hasPrefix:@"http://"] && ![lowercase hasPrefix:@"https://"]) {
        return nil;
    }
    NSURL *url = [NSURL URLWithString:trimmed];
    if (url == nil || url.host.length == 0) {
        return nil;
    }
    return url;
}

@end

#pragma mark - QCDemoResultCardView

@interface QCDemoResultCardView ()

/// 码类徽标。
@property (nonatomic, strong) UILabel *badgeLabel;
/// 来源说明。
@property (nonatomic, strong) UILabel *sourceLabel;
/// 单独复制按钮。
@property (nonatomic, strong) UIButton *itemCopyButton;
/// 码值文本。
@property (nonatomic, strong) UILabel *valueLabel;
/// 打开链接按钮。
@property (nonatomic, strong) UIButton *linkButton;
/// 技术详情展开 / 收起按钮。
@property (nonatomic, strong) UIButton *toggleButton;
/// 技术详情文本。
@property (nonatomic, strong) UILabel *detailLabel;

@end

@implementation QCDemoResultCardView

/// 使用结果条目初始化卡片并创建全部子视图。
- (instancetype)initWithItem:(QCDemoResultItem *)item {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _item = item;
        _expanded = NO;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        self.layer.cornerRadius = 14.0;
        self.layer.masksToBounds = YES;
        [self buildSubviews];
        [self populateSubviews];
    }
    return self;
}

/// 添加卡片内的全部子视图，具体样式由各子视图懒加载 getter 配置。
- (void)buildSubviews {
    [self addSubview:self.badgeLabel];
    [self addSubview:self.sourceLabel];
    [self addSubview:self.itemCopyButton];
    [self addSubview:self.valueLabel];
    [self addSubview:self.linkButton];
    [self addSubview:self.toggleButton];
    [self addSubview:self.detailLabel];
}

#pragma mark - Lazy Loading

/// 码类徽标。
- (UILabel *)badgeLabel {
    if (!_badgeLabel) {
        _badgeLabel = [[UILabel alloc] init];
        _badgeLabel.font = QCDemoScaledFont(UIFontTextStyleCaption2, 11.0, UIFontWeightSemibold, 13.0);
        _badgeLabel.textColor = [UIColor systemBlueColor];
        _badgeLabel.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.12];
        _badgeLabel.textAlignment = NSTextAlignmentCenter;
        _badgeLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _badgeLabel.layer.cornerRadius = 6.0;
        _badgeLabel.layer.masksToBounds = YES;
    }
    return _badgeLabel;
}

/// 来源说明。
- (UILabel *)sourceLabel {
    if (!_sourceLabel) {
        _sourceLabel = [[UILabel alloc] init];
        _sourceLabel.font = QCDemoScaledFont(UIFontTextStyleCaption1, 12.0, UIFontWeightRegular, 13.5);
        _sourceLabel.textColor = [UIColor secondaryLabelColor];
        _sourceLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    }
    return _sourceLabel;
}

/// 单独复制按钮。
- (UIButton *)itemCopyButton {
    if (!_itemCopyButton) {
        _itemCopyButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _itemCopyButton.titleLabel.font = QCDemoScaledFont(UIFontTextStyleFootnote, 13.0, UIFontWeightSemibold, 15.0);
        [_itemCopyButton setTitle:@"复制" forState:UIControlStateNormal];
        [_itemCopyButton setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
        _itemCopyButton.backgroundColor = [UIColor tertiarySystemFillColor];
        _itemCopyButton.layer.cornerRadius = 8.0;
        _itemCopyButton.accessibilityLabel = @"复制本条码值";
        [_itemCopyButton addTarget:self action:@selector(itemCopyButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _itemCopyButton;
}

/// 码值文本。
- (UILabel *)valueLabel {
    if (!_valueLabel) {
        _valueLabel = [[UILabel alloc] init];
        _valueLabel.font = QCDemoResultValueFont();
        _valueLabel.textColor = [UIColor labelColor];
        _valueLabel.numberOfLines = 0;
        _valueLabel.lineBreakMode = NSLineBreakByCharWrapping;
    }
    return _valueLabel;
}

/// 打开链接按钮。
- (UIButton *)linkButton {
    if (!_linkButton) {
        _linkButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _linkButton.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
        [_linkButton setTitle:@"打开链接 ↗" forState:UIControlStateNormal];
        [_linkButton setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
        _linkButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        _linkButton.accessibilityLabel = @"打开链接";
        [_linkButton addTarget:self action:@selector(linkButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _linkButton;
}

/// 技术详情展开 / 收起按钮。
- (UIButton *)toggleButton {
    if (!_toggleButton) {
        _toggleButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _toggleButton.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
        [_toggleButton setTitleColor:[UIColor secondaryLabelColor] forState:UIControlStateNormal];
        _toggleButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        [_toggleButton addTarget:self action:@selector(toggleButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _toggleButton;
}

/// 技术详情文本。
- (UILabel *)detailLabel {
    if (!_detailLabel) {
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = QCDemoResultDetailFont();
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.numberOfLines = 0;
    }
    return _detailLabel;
}

/// 把结果条目的内容填充到各子视图。
- (void)populateSubviews {
    self.badgeLabel.text = QCDemoResultBadgeText(self.item, self.sequenceNumber);
    self.sourceLabel.text = self.item.source;
    self.valueLabel.text = self.item.value;
    self.detailLabel.text = [self.item.detailLines componentsJoinedByString:@"\n"];
    self.linkButton.hidden = (self.item.linkURL == nil);
    self.toggleButton.hidden = (self.item.detailLines.count == 0);
    self.detailLabel.hidden = (self.item.detailLines.count == 0);
    [self updateToggleTitle];
}

/// 根据展开状态刷新技术详情按钮标题。
- (void)updateToggleTitle {
    NSString *title = self.expanded ? @"收起技术详情 ▴" : @"查看技术详情 ▾";
    [self.toggleButton setTitle:title forState:UIControlStateNormal];
    self.toggleButton.accessibilityLabel = self.expanded ? @"收起技术详情" : @"查看技术详情";
}

/// 同步子视图 Frame。
- (void)layoutSubviews {
    [super layoutSubviews];
    QCDemoResultCardLayout layout = QCDemoResultCardComputeLayout(self.item, self.sequenceNumber, CGRectGetWidth(self.bounds), self.expanded);
    self.badgeLabel.frame = layout.badgeRect;
    self.itemCopyButton.frame = layout.copyRect;

    CGFloat sourceX = CGRectGetMaxX(layout.badgeRect) + 8.0;
    CGFloat sourceWidth = MAX(CGRectGetMinX(layout.copyRect) - 8.0 - sourceX, 0.0);
    self.sourceLabel.frame = CGRectMake(sourceX,
                                        CGRectGetMinY(layout.headerRect) + 4.0,
                                        sourceWidth,
                                        CGRectGetHeight(layout.headerRect) - 8.0);
    self.sourceLabel.hidden = (self.sourceLabel.text.length == 0 || sourceWidth <= 0.0);

    self.valueLabel.frame = layout.valueRect;
    self.linkButton.frame = layout.linkRect;
    self.toggleButton.frame = layout.toggleRect;
    self.detailLabel.frame = layout.detailRect;
}

/// 展开或收起技术详情。
- (void)setExpanded:(BOOL)expanded {
    if (_expanded == expanded) {
        return;
    }
    _expanded = expanded;
    self.detailLabel.hidden = !expanded;
    [self updateToggleTitle];
    [self setNeedsLayout];
}

/// 更新多结果场景下的显示序号并刷新徽标。
/// @param sequenceNumber 结果序号；0 表示不显示编号。
- (void)setSequenceNumber:(NSUInteger)sequenceNumber {
    if (_sequenceNumber == sequenceNumber) {
        return;
    }
    _sequenceNumber = sequenceNumber;
    self.badgeLabel.text = QCDemoResultBadgeText(self.item, sequenceNumber);
    [self setNeedsLayout];
}

/// 计算卡片在指定宽度下的高度。
+ (CGFloat)heightForItem:(QCDemoResultItem *)item width:(CGFloat)width expanded:(BOOL)expanded {
    return QCDemoResultCardComputeLayout(item, 0, width, expanded).totalHeight;
}

#pragma mark - Actions

/// 点击「复制」：把本条码值交给外层写入剪贴板。
- (void)itemCopyButtonTapped {
    if (self.onCopy) {
        self.onCopy(self.item);
    }
}

/// 点击「打开链接」：把链接交给外层打开。
- (void)linkButtonTapped {
    if (self.item.linkURL != nil && self.onOpenLink) {
        self.onOpenLink(self.item.linkURL);
    }
}

/// 点击「查看技术详情 / 收起技术详情」：切换展开状态并通知外层重新布局。
- (void)toggleButtonTapped {
    [self setExpanded:!self.expanded];
    if (self.onExpansionChange) {
        self.onExpansionChange(self);
    }
}

@end