//
//  QCDemoSettingsComponents.h
//  QcoreScanKitDemo
//
//  设置页内部组件：渐变头图卡片、分组标题、设置行视图。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 设置页顶部渐变头图卡片。
@interface QCDemoSettingsHeaderView : UIView
/// 计算指定宽度下卡片所需高度。
/// @param width 卡片宽度。
/// @return 卡片高度。
- (CGFloat)preferredHeightForWidth:(CGFloat)width;
@end

/// 带图标的设置分组标题。
@interface QCDemoSectionHeaderView : UIView
/// 初始化分组标题。
/// @param title 标题文本。
/// @param iconName SF Symbols 图标名。
/// @return 返回初始化后的视图。
- (instancetype)initWithTitle:(NSString *)title iconName:(NSString *)iconName;
@end

/// 设置行：图标、标题与开关。
@interface QCDemoSettingRowView : UIView
/// 入口标识。
@property (nonatomic, copy, readonly) NSString *identifier;
/// 开关控件。
@property (nonatomic, strong, readonly) UISwitch *toggle;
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

NS_ASSUME_NONNULL_END
