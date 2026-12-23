//
//  QCDemoSettingsViewController.h
//  QcoreScanKitDemo
//
//  首页设置页：配置首页显示哪些功能入口，以及悬浮扫一扫按钮等更多选项。
//  设置立即生效并持久化到 NSUserDefaults。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 设置变更通知：首页入口显隐或悬浮按钮显示状态变化时发出。
FOUNDATION_EXPORT NSNotificationName const QCDemoSettingsDidChangeNotification;

/// 一个可开关的首页功能入口描述。
@interface QCDemoSettingItem : NSObject

/// 入口唯一标识，用于持久化隐藏状态。
@property (nonatomic, copy, readonly) NSString *identifier;
/// 入口展示名称。
@property (nonatomic, copy, readonly) NSString *title;

/// 初始化入口描述。
/// @param identifier 入口唯一标识。
/// @param title 入口展示名称。
- (instancetype)initWithIdentifier:(NSString *)identifier title:(NSString *)title;

@end

/// 设置页的一个分组，对应首页的一组入口。
@interface QCDemoSettingSection : NSObject

/// 分组标题。
@property (nonatomic, copy, readonly) NSString *title;
/// 分组内的入口列表。
@property (nonatomic, copy, readonly) NSArray<QCDemoSettingItem *> *items;

/// 初始化分组描述。
/// @param title 分组标题。
/// @param items 分组内的入口列表。
- (instancetype)initWithTitle:(NSString *)title items:(NSArray<QCDemoSettingItem *> *)items;

@end

/// 首页设置页。
@interface QCDemoSettingsViewController : UIViewController

/// 使用首页提供的分组初始化设置页。
/// @param sections 首页入口分组描述。
- (instancetype)initWithSections:(NSArray<QCDemoSettingSection *> *)sections;

/// 读取当前被隐藏的入口标识集合。
/// @return 隐藏的入口标识集合。
+ (NSSet<NSString *> *)hiddenEntryIdentifiers;

/// 设置某个入口是否隐藏，并发送变更通知。
/// @param identifier 入口唯一标识。
/// @param hidden 是否隐藏。
+ (void)setEntryIdentifier:(NSString *)identifier hidden:(BOOL)hidden;

/// 悬浮「扫一扫」按钮是否被隐藏。
/// @return 隐藏返回 YES。
+ (BOOL)isFloatingScanButtonHidden;

/// 设置悬浮「扫一扫」按钮是否隐藏，并发送变更通知。
/// @param hidden 是否隐藏。
+ (void)setFloatingScanButtonHidden:(BOOL)hidden;

/// 恢复全部入口与悬浮按钮为显示状态，并发送变更通知。
+ (void)resetAllSettings;

@end

NS_ASSUME_NONNULL_END