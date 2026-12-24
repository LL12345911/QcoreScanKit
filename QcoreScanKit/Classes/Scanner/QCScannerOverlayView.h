//
//  QCScannerOverlayView.h
//  QcoreScanKit
//
//  扫描页覆盖层：半透明遮罩、四角取景框与循环扫描线。
//  全部图形由 CoreGraphics / CAShapeLayer 绘制，不依赖任何图片资源。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 扫码结果来源。
typedef NS_ENUM(NSInteger, QCScanResultSource) {
    QCScanResultSourceCamera = 0, ///< 实时相机扫码或手动多码选码。
    QCScanResultSourceAlbum = 1,  ///< 相册选图识别。
};

/// 统一扫码回调事件。
typedef NS_ENUM(NSInteger, QCScanCallbackEvent) {
    QCScanCallbackEventResults = 0,   ///< 识别成功，results 非空，source 区分来源。
    QCScanCallbackEventCancelled = 1, ///< 用户取消或关闭扫码页，results 为 nil，source 固定 Camera。
};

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

/// 启动循环扫描线动画；视图尚未入窗或取景框未就绪时会在就绪后自动挂载。
- (void)startScanLineAnimation;

/// 停止扫描线动画。
- (void)stopScanLineAnimation;

/// 是否正在显示图片识别加载遮罩。
@property (nonatomic, assign, readonly, getter=isLoadingVisible) BOOL loadingVisible;

/// 在扫描页显示图片识别加载遮罩，覆盖整页并拦截重复操作。
/// @param message 提示文案；传 nil 或空字符串时使用默认文案。
- (void)showLoadingWithMessage:(nullable NSString *)message;

/// 更新当前加载提示文案；未显示时无效果。
/// @param message 新的提示文案。
- (void)updateLoadingMessage:(NSString *)message;

/// 隐藏图片识别加载遮罩并停止指示器动画。
- (void)hideLoading;

@end

NS_ASSUME_NONNULL_END
