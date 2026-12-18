//
//  QCScannerOverlayView.h
//  QcoreScanKit
//
//  扫描页覆盖层：半透明遮罩、四角取景框与循环扫描线。
//  全部图形由 CoreGraphics / CAShapeLayer 绘制，不依赖任何图片资源。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 纯代码绘制的扫描取景覆盖层。
@interface QCScannerOverlayView : UIView

/// 取景框区域（当前视图坐标）；由扫描页在布局时设置。
@property (nonatomic, assign) CGRect scanRect;

/// 取景框外遮罩颜色，默认黑色 55% 透明度。
@property (nonatomic, strong) UIColor *maskColor;

/// 四角取景框与扫描线强调色。
@property (nonatomic, strong) UIColor *accentColor;

/// 四角折线长度，默认 22pt。
@property (nonatomic, assign) CGFloat cornerLength;

/// 四角折线宽度，默认 3pt。
@property (nonatomic, assign) CGFloat cornerLineWidth;

/// 启动循环扫描线动画；视图不在窗口或取景框为空时不执行。
- (void)startScanLineAnimation;

/// 停止扫描线动画。
- (void)stopScanLineAnimation;

@end

NS_ASSUME_NONNULL_END
