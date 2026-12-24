//
//  QCScannerOverlayView.m
//  QcoreScanKit
//
//  扫描覆盖层实现。所有视觉元素均使用图层路径绘制，无图片资源。
//

#import "QCScannerOverlayView.h"

/// 扫描页图片识别加载视图：半透明遮罩 + 居中卡片（指示器与文案），用于覆盖整页并拦截重复操作。
@interface QCScannerLoadingView : UIView

/// 中央卡片容器。
@property (nonatomic, strong) UIView *panel;
/// 旋转指示器。
@property (nonatomic, strong) UIActivityIndicatorView *indicator;
/// 状态文案。
@property (nonatomic, strong) UILabel *label;

/// 更新提示文案并触发重新布局。
/// @param message 提示文案。
- (void)setMessage:(nullable NSString *)message;

@end

@implementation QCScannerLoadingView

/// 使用指定区域初始化加载视图。
/// @param frame 视图区域。
/// @return 返回初始化后的加载视图。
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.32];
        self.userInteractionEnabled = YES;
        self.accessibilityViewIsModal = YES;

        [self addSubview:self.panel];
        [self.panel addSubview:self.indicator];
        [self.panel addSubview:self.label];
    }
    return self;
}

/// 更新提示文案。
/// @param message 提示文案；nil 或空字符串使用默认文案。
- (void)setMessage:(nullable NSString *)message {
    NSString *text = message.length > 0 ? message : @"正在识别图片中的码…";
    self.label.text = text;
    self.accessibilityLabel = text;
    [self setNeedsLayout];
}

/// 根据安全区与文案尺寸居中排布卡片、指示器与文案。
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    if (CGRectIsEmpty(bounds)) {
        return;
    }
    UIEdgeInsets safeInsets = self.safeAreaInsets;
    CGFloat safeWidth = MAX(0.0, bounds.size.width - safeInsets.left - safeInsets.right);
    CGFloat safeHeight = MAX(0.0, bounds.size.height - safeInsets.top - safeInsets.bottom);
    CGFloat panelWidth = MIN(280.0, MAX(0.0, safeWidth - 48.0));
    if (panelWidth < 160.0) {
        panelWidth = MAX(0.0, safeWidth - 24.0);
    }
    CGFloat labelWidth = MAX(0.0, panelWidth - 32.0);
    CGSize labelSize = [self.label sizeThatFits:CGSizeMake(labelWidth, CGFLOAT_MAX)];
    CGFloat labelHeight = MAX(20.0, ceil(labelSize.height));
    CGFloat indicatorSize = 36.0;
    CGFloat panelHeight = 20.0 + indicatorSize + 12.0 + labelHeight + 20.0;
    CGFloat panelX = round(safeInsets.left + (safeWidth - panelWidth) * 0.5);
    CGFloat panelY = round(safeInsets.top + (safeHeight - panelHeight) * 0.5);
    self.panel.frame = CGRectMake(panelX, panelY, panelWidth, panelHeight);
    self.indicator.frame = CGRectMake(round((panelWidth - indicatorSize) * 0.5), 20.0, indicatorSize, indicatorSize);
    self.label.frame = CGRectMake(16.0, 20.0 + indicatorSize + 12.0, labelWidth, labelHeight);
}

#pragma mark - Lazy Load

/// 中央卡片容器，按需创建。
/// @return 卡片视图。
- (UIView *)panel {
    if (!_panel) {
        _panel = [[UIView alloc] initWithFrame:CGRectZero];
        _panel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.86];
        _panel.layer.cornerRadius = 14.0;
        _panel.layer.masksToBounds = YES;
        _panel.userInteractionEnabled = NO;
    }
    return _panel;
}

/// 旋转指示器，按需创建。
/// @return 活动指示器。
- (UIActivityIndicatorView *)indicator {
    if (!_indicator) {
        _indicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
        _indicator.color = [UIColor whiteColor];
        _indicator.hidesWhenStopped = YES;
    }
    return _indicator;
}

/// 状态文案标签，按需创建。
/// @return 提示标签。
- (UILabel *)label {
    if (!_label) {
        _label = [[UILabel alloc] initWithFrame:CGRectZero];
        _label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        _label.textColor = [UIColor whiteColor];
        _label.textAlignment = NSTextAlignmentCenter;
        _label.numberOfLines = 0;
    }
    return _label;
}

@end

@interface QCScannerOverlayView ()

@property (nonatomic, strong) CAShapeLayer *maskLayer;
@property (nonatomic, strong) CAShapeLayer *cornerLayer;
@property (nonatomic, strong) CALayer *scanLineLayer;
@property (nonatomic, strong, nullable) QCScannerLoadingView *loadingView;
@property (nonatomic, assign, readwrite, getter=isLoadingVisible) BOOL loadingVisible;

@end

@implementation QCScannerOverlayView {
    BOOL _scanLineAnimating;
}

#pragma mark - Life Cycle

/// 使用指定参数初始化对象实例。
/// @param frame 图像或视图区域。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        [self commonInit];
    }
    return self;
}

/// 通过 NSCoder 解码初始化视图控制器。
/// @param coder NSCoder 解码器对象。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) {
        [self commonInit];
    }
    return self;
}

#pragma mark - Setup

/// 初始化页面基础配置与界面元素。
- (void)commonInit {
    self.backgroundColor = [UIColor clearColor];
    self.userInteractionEnabled = NO;
    self.contentMode = UIViewContentModeRedraw;

    _maskColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    _accentColor = [UIColor colorWithRed:0.24 green:0.82 blue:1.0 alpha:1.0];
    _cornerLength = 22.0;
    _cornerLineWidth = 3.0;

    _maskLayer = [CAShapeLayer layer];
    _maskLayer.fillRule = kCAFillRuleEvenOdd;
    _maskLayer.fillColor = _maskColor.CGColor;
    _maskLayer.strokeColor = [UIColor clearColor].CGColor;
    [self.layer addSublayer:_maskLayer];

    _cornerLayer = [CAShapeLayer layer];
    _cornerLayer.fillColor = [UIColor clearColor].CGColor;
    _cornerLayer.strokeColor = _accentColor.CGColor;
    _cornerLayer.lineWidth = _cornerLineWidth;
    _cornerLayer.lineCap = kCALineCapRound;
    _cornerLayer.lineJoin = kCALineJoinRound;
    [self.layer addSublayer:_cornerLayer];

    _scanLineLayer = [CALayer layer];
    _scanLineLayer.backgroundColor = _accentColor.CGColor;
    _scanLineLayer.cornerRadius = 1.0;
    _scanLineLayer.shadowColor = _accentColor.CGColor;
    _scanLineLayer.shadowOpacity = 0.9f;
    _scanLineLayer.shadowRadius = 6.0;
    _scanLineLayer.shadowOffset = CGSizeZero;
    [self.layer addSublayer:_scanLineLayer];

    // 应用切后台或从控制中心/来电等打断返回后，Core Animation 可能移除或暂停图层动画；
    // 回到前台时主动校准一次，避免扫描线停在原地。
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleApplicationDidBecomeActive:)
                                                 name:UIApplicationDidBecomeActiveNotification
                                               object:nil];
}

/// 移除通知监听。
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark - Layout

/// 执行 layoutSubviews，根据边界、内容与安全区更新控件布局。
- (void)layoutSubviews {
    [super layoutSubviews];
    [self rebuildPaths];
    if (self.loadingView && self.loadingView.superview) {
        self.loadingView.frame = self.loadingView.superview.bounds;
    }
}

/// 视图移出父视图时收起加载遮罩，避免遮罩残留在原父视图上。
- (void)didMoveToSuperview {
    [super didMoveToSuperview];
    if (self.superview == nil) {
        [self hideLoading];
    } else if (self.loadingVisible && self.loadingView) {
        [self installLoadingViewInContainer:self.superview];
    }
}

/// 执行 rebuildPaths 对应的业务逻辑。
- (void)rebuildPaths {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    if (CGRectIsEmpty(self.bounds) || CGRectIsEmpty(_scanRect)) {
        _maskLayer.path = NULL;
        _cornerLayer.path = NULL;
        _scanLineLayer.hidden = YES;
        [CATransaction commit];
        return;
    }

    CGRect clipRect = CGRectIntersection(self.bounds, _scanRect);
    UIBezierPath *maskPath = [UIBezierPath bezierPathWithRect:self.bounds];
    [maskPath appendPath:[UIBezierPath bezierPathWithRect:clipRect]];
    _maskLayer.path = maskPath.CGPath;
    _maskLayer.frame = self.bounds;

    CGFloat len = MIN(_cornerLength, MIN(clipRect.size.width, clipRect.size.height) * 0.35);
    CGFloat minX = CGRectGetMinX(clipRect);
    CGFloat maxX = CGRectGetMaxX(clipRect);
    CGFloat minY = CGRectGetMinY(clipRect);
    CGFloat maxY = CGRectGetMaxY(clipRect);
    UIBezierPath *cornerPath = [UIBezierPath bezierPath];
    // 左上
    [cornerPath moveToPoint:CGPointMake(minX, minY + len)];
    [cornerPath addLineToPoint:CGPointMake(minX, minY)];
    [cornerPath addLineToPoint:CGPointMake(minX + len, minY)];
    // 右上
    [cornerPath moveToPoint:CGPointMake(maxX - len, minY)];
    [cornerPath addLineToPoint:CGPointMake(maxX, minY)];
    [cornerPath addLineToPoint:CGPointMake(maxX, minY + len)];
    // 右下
    [cornerPath moveToPoint:CGPointMake(maxX, maxY - len)];
    [cornerPath addLineToPoint:CGPointMake(maxX, maxY)];
    [cornerPath addLineToPoint:CGPointMake(maxX - len, maxY)];
    // 左下
    [cornerPath moveToPoint:CGPointMake(minX + len, maxY)];
    [cornerPath addLineToPoint:CGPointMake(minX, maxY)];
    [cornerPath addLineToPoint:CGPointMake(minX, maxY - len)];
    _cornerLayer.path = cornerPath.CGPath;
    _cornerLayer.frame = self.bounds;

    CGFloat lineInset = 8.0;
    CGFloat lineHeight = 2.0;
    _scanLineLayer.hidden = NO;
    _scanLineLayer.frame = CGRectMake(minX + lineInset,
                                      minY + 4.0,
                                      MAX(0.0, clipRect.size.width - lineInset * 2.0),
                                      lineHeight);

    [CATransaction commit];

    if (_scanLineAnimating) {
        // 布局阶段只补齐缺失动画；已存在且行程未变化时保持当前进度，避免每次 layout
        // 都重建动画导致扫描线回到起点并看起来停住。
        [self attachScanLineAnimationForcingRestart:NO];
    }
}

#pragma mark - Window & Lifecycle

/// 视图移入窗口后补挂动画：扫码页可能在 viewDidAppear 前或转场期间就调用启动，
/// 此时 window 尚未就绪，动画请求不能直接丢弃。
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window == nil) {
        return;
    }
    [self setNeedsLayout];
    if (_scanLineAnimating) {
        // 从相册选择器等模态页面返回时，图层上的动画对象可能仍存在但已暂停；
        // 重新入窗时强制重建，避免扫描线停在原地。
        [self attachScanLineAnimationForcingRestart:YES];
    }
}

/// 应用回到活跃状态时恢复扫描线动画。
/// @param notification 通知对象。
- (void)handleApplicationDidBecomeActive:(NSNotification *)notification {
    (void)notification;
    if (!_scanLineAnimating || self.window == nil) {
        return;
    }
    // 系统暂停后动画对象可能仍在图层上但时间轴不再推进，这里强制重建一次确保恢复。
    [self attachScanLineAnimationForcingRestart:YES];
}

#pragma mark - Animation

/// 启动循环扫描线动画。
- (void)startScanLineAnimation {
    _scanLineAnimating = YES;
    // 显式启动视为需要恢复动画：即使图层上残留旧的动画对象，也强制重建一次。
    [self attachScanLineAnimationForcingRestart:YES];
}

/// 停止循环扫描线动画。
- (void)stopScanLineAnimation {
    _scanLineAnimating = NO;
    [_scanLineLayer removeAnimationForKey:@"qc.scanLine"];
}

/// 挂载扫描线动画；已有时按需复用。
/// @param forceRestart YES 时无条件重建动画，用于应用回到前台后的时间轴校准。
- (void)attachScanLineAnimationForcingRestart:(BOOL)forceRestart {
    if (!_scanLineAnimating || self.window == nil || CGRectIsEmpty(_scanRect) || _scanLineLayer.hidden) {
        return;
    }
    CGFloat travel = MAX(0.0, _scanRect.size.height - 8.0);
    if (travel <= 0.0) {
        [_scanLineLayer removeAnimationForKey:@"qc.scanLine"];
        return;
    }
    CAAnimation *existing = [_scanLineLayer animationForKey:@"qc.scanLine"];
    if (!forceRestart && [existing isKindOfClass:[CABasicAnimation class]]) {
        CABasicAnimation *basic = (CABasicAnimation *)existing;
        if ([basic.toValue isKindOfClass:[NSNumber class]] &&
            fabs([basic.toValue doubleValue] - travel) < 0.5) {
            return;
        }
    }
    [_scanLineLayer removeAnimationForKey:@"qc.scanLine"];
    CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
    animation.fromValue = @(0.0);
    animation.toValue = @(travel);
    animation.duration = 2.2;
    animation.autoreverses = YES;
    animation.repeatCount = HUGE_VALF;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_scanLineLayer addAnimation:animation forKey:@"qc.scanLine"];
}

#pragma mark - Loading

/// 显示图片识别加载遮罩。
/// @param message 提示文案；nil 或空字符串时使用默认文案。
- (void)showLoadingWithMessage:(nullable NSString *)message {
    UIView *container = self.superview;
    if (!container) {
        return;
    }
    if (!self.loadingView) {
        self.loadingView = [[QCScannerLoadingView alloc] initWithFrame:container.bounds];
    }
    [self installLoadingViewInContainer:container];
    [self.loadingView setMessage:message];
    self.loadingView.hidden = NO;
    self.loadingVisible = YES;
    [self.loadingView.indicator startAnimating];
    [self.loadingView setNeedsLayout];
}

/// 更新加载提示文案。
/// @param message 新的提示文案。
- (void)updateLoadingMessage:(NSString *)message {
    if (!self.loadingView || !self.loadingVisible) {
        return;
    }
    [self.loadingView setMessage:message];
    [self.loadingView setNeedsLayout];
}

/// 隐藏图片识别加载遮罩并停止指示器动画。
- (void)hideLoading {
    self.loadingVisible = NO;
    [self.loadingView.indicator stopAnimating];
    self.loadingView.hidden = YES;
}

/// 将加载遮罩安装到宿主视图最上层，确保盖住返回、手电筒与相册按钮。
/// @param container 宿主视图。
- (void)installLoadingViewInContainer:(UIView *)container {
    if (!self.loadingView || !container) {
        return;
    }
    if (self.loadingView.superview != container) {
        [self.loadingView removeFromSuperview];
        [container addSubview:self.loadingView];
    }
    self.loadingView.frame = container.bounds;
    self.loadingView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [container bringSubviewToFront:self.loadingView];
}

#pragma mark - Setters

/// 设置 ScanRect: 对应的属性值并刷新界面。
/// @param scanRect 取景框区域。
- (void)setScanRect:(CGRect)scanRect {
    if (CGRectEqualToRect(_scanRect, scanRect)) {
        return;
    }
    _scanRect = scanRect;
    [self setNeedsLayout];
}

/// 设置 MaskColor: 对应的属性值并刷新界面。
/// @param maskColor 参数 maskColor，用于控制当前方法的处理逻辑。
- (void)setMaskColor:(UIColor *)maskColor {
    _maskColor = [maskColor copy];
    _maskLayer.fillColor = _maskColor.CGColor;
}

/// 设置 AccentColor: 对应的属性值并刷新界面。
/// @param accentColor 强调色。
- (void)setAccentColor:(UIColor *)accentColor {
    _accentColor = [accentColor copy];
    _cornerLayer.strokeColor = _accentColor.CGColor;
    _scanLineLayer.backgroundColor = _accentColor.CGColor;
    _scanLineLayer.shadowColor = _accentColor.CGColor;
}

/// 设置 CornerLength: 对应的属性值并刷新界面。
/// @param cornerLength 参数 cornerLength，用于控制当前方法的处理逻辑。
- (void)setCornerLength:(CGFloat)cornerLength {
    _cornerLength = cornerLength;
    [self setNeedsLayout];
}

/// 设置 CornerLineWidth: 对应的属性值并刷新界面。
/// @param cornerLineWidth 尺寸参数 cornerLineWidth。
- (void)setCornerLineWidth:(CGFloat)cornerLineWidth {
    _cornerLineWidth = cornerLineWidth;
    _cornerLayer.lineWidth = cornerLineWidth;
}

@end
