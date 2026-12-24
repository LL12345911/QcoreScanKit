//
//  QCDemoHomeComponents.h
//  QcoreScanKitDemo
//
//  首页自定义组件与布局辅助：Hero 卡片、入口卡片按钮、悬浮扫码按钮及分组排布。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 首页入口卡片的固定高度。
static const CGFloat kQCDemoCardHeight = 66.0;
/// 首页同一分组内入口卡片的垂直间距。
static const CGFloat kQCDemoCardSpacing = 10.0;
/// 分组之间的垂直间距。
static const CGFloat kQCDemoSectionSpacing = 24.0;
/// 分组标题与首张卡片之间的间距。
static const CGFloat kQCDemoSectionHeaderSpacing = 10.0;

/// 带渐变背景的首页 Hero 容器。
@interface QCDemoGradientView : UIView
@end

/// Demo 首页顶部品牌与能力概览卡片。
@interface QCDemoHeaderView : QCDemoGradientView
/// 计算指定宽度下 Hero 卡片所需高度，确保全部支持码类文案完整显示。
/// @param width 卡片可用宽度。
/// @return 卡片高度。
- (CGFloat)preferredHeightForWidth:(CGFloat)width;
@end

/// 带图标、主标题、副标题与箭头的首页入口卡片按钮。
@interface QCDemoCardButton : UIButton
/// 创建入口卡片按钮。
/// @param title 主标题。
/// @param subtitle 副标题说明。
/// @param iconName SF Symbols 图标名。
/// @param accentColor 图标强调色。
/// @return 返回初始化后的按钮。
- (instancetype)initWithTitle:(NSString *)title
                     subtitle:(NSString *)subtitle
                     iconName:(NSString *)iconName
                  accentColor:(UIColor *)accentColor;
@end

/// 悬浮在首页右下角的快捷扫码入口，任意滚动位置都能一键开始扫描。
@interface QCDemoFloatingScanButton : UIButton
@end

/// 创建首页主操作按钮。
/// @param title 标题文本。
/// @param backgroundColor 背景颜色。
/// @return 返回配置完成的按钮。
FOUNDATION_EXPORT UIButton *QCDemoMakeButton(NSString *title, UIColor *backgroundColor);

/// 创建首页分组标题标签。
/// @param text 分组标题。
/// @return 返回配置完成的标签。
FOUNDATION_EXPORT UILabel *QCDemoMakeSectionLabel(NSString *text);

/// 自上而下排布一个分组：分组标题 + 若干入口卡片。
/// @param label 分组标题。
/// @param buttons 分组内的入口卡片，按展示顺序排列。
/// @param left 内容左边距。
/// @param width 内容宽度。
/// @param top 分组起始纵坐标。
/// @return 分组底部纵坐标（已包含分组间距）。
FOUNDATION_EXPORT CGFloat QCDemoLayoutSection(UILabel *label,
                                              NSArray<UIButton *> *buttons,
                                              CGFloat left,
                                              CGFloat width,
                                              CGFloat top);

NS_ASSUME_NONNULL_END
