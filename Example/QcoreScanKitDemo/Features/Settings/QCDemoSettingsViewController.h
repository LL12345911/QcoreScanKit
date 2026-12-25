//
//  QCDemoSettingsViewController.h
//  QcoreScanKitDemo
//
//  首页设置页：配置首页显示哪些功能入口，以及悬浮扫一扫按钮等更多选项。
//  设置立即生效并持久化到 NSUserDefaults。
//

#import <UIKit/UIKit.h>
#import "QCDemoSettingsModels.h"

NS_ASSUME_NONNULL_BEGIN

/// 设置变更通知：首页入口显隐或悬浮按钮显示状态变化时发出。
FOUNDATION_EXPORT NSNotificationName const QCDemoSettingsDidChangeNotification;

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

/// 相册多码识别开关是否开启，默认 NO（仅返回首个有效结果）。
/// 作用于扫码页相册选图与首页图片识别入口，智能识别按码类逐一应用。
+ (BOOL)isAlbumMultiCodeEnabled;

/// 设置相册多码识别开关，并发送变更通知。
/// @param enabled 是否开启相册多码识别。
+ (void)setAlbumMultiCodeEnabled:(BOOL)enabled;

/// 扫码实时多码选择开关是否开启，默认 NO（仅识别单个二维码）。
/// 开启后标准二维码扫描页同屏识别多个二维码时显示候选框，由用户点击选择结果。
+ (BOOL)isLiveMultiCodeSelectionEnabled;

/// 设置扫码实时多码选择开关，并发送变更通知。
/// @param enabled 是否开启扫码实时多码选择。
+ (void)setLiveMultiCodeSelectionEnabled:(BOOL)enabled;

/// 恢复全部入口、悬浮按钮与相册多码开关为默认状态，并发送变更通知。
+ (void)resetAllSettings;

@end

NS_ASSUME_NONNULL_END