//
//  QCScannerOverlayView.m
//  QcoreScanKit
//
//  扫描覆盖层实现。所有视觉元素均使用图层路径绘制，无图片资源。
//

#import "QCScannerOverlayView.h"

@interface QCScannerOverlayView ()

@property (nonatomic, strong) CAShapeLayer *maskLayer;
@property (nonatomic, strong) CAShapeLayer *cornerLayer;
@property (nonatomic, strong) CALayer *scanLineLayer;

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
}

#pragma mark - Layout

/// 执行 layoutSubviews，根据边界、内容与安全区更新控件布局。
- (void)layoutSubviews {
    [super layoutSubviews];
    [self rebuildPaths];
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
        [self attachScanLineAnimation];
    }
}

#pragma mark - Animation

/// 启动 startScanLineAnimation 相关流程。
- (void)startScanLineAnimation {
    _scanLineAnimating = YES;
    if (self.window == nil || CGRectIsEmpty(_scanRect)) {
        return;
    }
    [self attachScanLineAnimation];
}

/// 停止 stopScanLineAnimation 相关流程。
- (void)stopScanLineAnimation {
    _scanLineAnimating = NO;
    [_scanLineLayer removeAnimationForKey:@"qc.scanLine"];
}

/// 执行 attachScanLineAnimation 对应的业务逻辑。
- (void)attachScanLineAnimation {
    if (CGRectIsEmpty(_scanRect) || _scanLineLayer.hidden) {
        return;
    }
    [_scanLineLayer removeAnimationForKey:@"qc.scanLine"];
    CGFloat travel = MAX(0.0, _scanRect.size.height - 8.0);
    if (travel <= 0.0) {
        return;
    }
    CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
    animation.fromValue = @(0.0);
    animation.toValue = @(travel);
    animation.duration = 2.2;
    animation.autoreverses = YES;
    animation.repeatCount = HUGE_VALF;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_scanLineLayer addAnimation:animation forKey:@"qc.scanLine"];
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
