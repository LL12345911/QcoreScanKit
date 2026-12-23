//
//  QCDemoLayout.h
//  QcoreScanKitDemo
//
//  Demo 页面通用布局辅助：内容区在 iPad 等宽屏下限制最大宽度并水平居中。
//

#import <UIKit/UIKit.h>

/// 内容区最大宽度：宽屏下避免卡片被拉得过宽。
static const CGFloat kQCDemoMaxContentWidth = 720.0;

/// 首页分组卡片切换为两列布局的最小内容宽度。
static const CGFloat kQCDemoTwoColumnMinWidth = 520.0;

/// 计算内容区左右起点与宽度：窄屏铺满安全区，宽屏限制最大宽度并水平居中。
/// @param viewWidth 页面总宽度。
/// @param insets 安全区边距。
/// @param horizontalInset 窄屏下的左右边距。
/// @param outLeft 输出：内容区左起点。
/// @param outWidth 输出：内容区宽度。
static inline void QCDemoContentMetrics(CGFloat viewWidth,
                                        UIEdgeInsets insets,
                                        CGFloat horizontalInset,
                                        CGFloat * _Nullable outLeft,
                                        CGFloat * _Nullable outWidth) {
    CGFloat safeWidth = MAX(viewWidth - insets.left - insets.right, 0.0);
    CGFloat contentWidth = MIN(MAX(safeWidth - horizontalInset * 2.0, 0.0), kQCDemoMaxContentWidth);
    CGFloat left = insets.left + (safeWidth - contentWidth) * 0.5;
    if (outLeft != NULL) {
        *outLeft = left;
    }
    if (outWidth != NULL) {
        *outWidth = contentWidth;
    }
}
