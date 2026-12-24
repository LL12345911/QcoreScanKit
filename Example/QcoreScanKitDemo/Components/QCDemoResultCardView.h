//
//  QCDemoResultCardView.h
//  QcoreScanKitDemo
//
//  解码结果卡片：展示单条码值、单独复制、一键打开链接与可折叠的技术详情。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 解码结果条目：一条码值及其展示所需的元数据。
@interface QCDemoResultItem : NSObject

/// 码值文本。
@property (nonatomic, copy, readonly) NSString *value;
/// 码类名称，如 QR Code、EAN-13、PDF417。
@property (nonatomic, copy, readonly) NSString *symbology;
/// 来源说明，如「QR 图片识别」「连续扫描」；为空时不展示。
@property (nonatomic, copy, readonly, nullable) NSString *source;
/// 技术详情行，如版本、纠错等级、方向、角点；为空时不展示「技术详情」按钮。
@property (nonatomic, copy, readonly) NSArray<NSString *> *detailLines;
/// 码值为链接时的一键打开地址；不是链接时为 nil。
@property (nonatomic, strong, readonly, nullable) NSURL *linkURL;

/// 构造结果条目。
/// @param value 码值文本。
/// @param symbology 码类名称。
/// @param source 来源说明，可为 nil。
/// @param detailLines 技术详情行，可为空数组。
- (instancetype)initWithValue:(NSString *)value
                    symbology:(NSString *)symbology
                       source:(nullable NSString *)source
                  detailLines:(NSArray<NSString *> *)detailLines NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// 转为可持久化的属性列表字典，用于保存最近一次结果会话。
/// @return 包含 value / symbology / source / detailLines 的字典。
- (NSDictionary<NSString *, id> *)dictionaryRepresentation;

/// 由持久化字典恢复结果条目；缺少 value 时返回 nil。
/// @param dictionary 由 dictionaryRepresentation 生成的字典。
/// @return 结果条目或 nil。
+ (nullable instancetype)itemWithDictionary:(NSDictionary<NSString *, id> *)dictionary;

@end

/// 单条解码结果卡片：码值 + 单独复制 + 可折叠技术详情 + 链接一键打开。
@interface QCDemoResultCardView : UIView

/// 当前展示的结果条目。
@property (nonatomic, strong, readonly) QCDemoResultItem *item;
/// 多结果场景下的显示序号（从 1 开始）；0 表示不显示编号。
@property (nonatomic, assign) NSUInteger sequenceNumber;
/// 技术详情是否已展开。
@property (nonatomic, assign, readonly, getter=isExpanded) BOOL expanded;
/// 点击「复制」后的回调。
@property (nonatomic, copy, nullable) void (^onCopy)(QCDemoResultItem *item);
/// 点击「打开链接」后的回调。
@property (nonatomic, copy, nullable) void (^onOpenLink)(NSURL *url);
/// 技术详情展开状态变化后的回调，外层据此重新布局卡片高度。
@property (nonatomic, copy, nullable) void (^onExpansionChange)(QCDemoResultCardView *card);

/// 使用结果条目初始化卡片，默认收起技术详情。
- (instancetype)initWithItem:(QCDemoResultItem *)item;
/// 展开或收起技术详情；状态变化后由外层重新布局。
- (void)setExpanded:(BOOL)expanded;
/// 计算卡片在指定宽度下的高度，宽度与 expanded 需与布局时一致。
+ (CGFloat)heightForItem:(QCDemoResultItem *)item width:(CGFloat)width expanded:(BOOL)expanded;

@end

NS_ASSUME_NONNULL_END