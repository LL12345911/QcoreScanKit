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

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        [self commonInit];
    }
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) {
        [self commonInit];
    }
    return self;
}

#pragma mark - Setup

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

- (void)layoutSubviews {
    [super layoutSubviews];
    [self rebuildPaths];
}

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

- (void)startScanLineAnimation {
    _scanLineAnimating = YES;
    if (self.window == nil || CGRectIsEmpty(_scanRect)) {
        return;
    }
    [self attachScanLineAnimation];
}

- (void)stopScanLineAnimation {
    _scanLineAnimating = NO;
    [_scanLineLayer removeAnimationForKey:@"qc.scanLine"];
}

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

- (void)setScanRect:(CGRect)scanRect {
    if (CGRectEqualToRect(_scanRect, scanRect)) {
        return;
    }
    _scanRect = scanRect;
    [self setNeedsLayout];
}

- (void)setMaskColor:(UIColor *)maskColor {
    _maskColor = [maskColor copy];
    _maskLayer.fillColor = _maskColor.CGColor;
}

- (void)setAccentColor:(UIColor *)accentColor {
    _accentColor = [accentColor copy];
    _cornerLayer.strokeColor = _accentColor.CGColor;
    _scanLineLayer.backgroundColor = _accentColor.CGColor;
    _scanLineLayer.shadowColor = _accentColor.CGColor;
}

- (void)setCornerLength:(CGFloat)cornerLength {
    _cornerLength = cornerLength;
    [self setNeedsLayout];
}

- (void)setCornerLineWidth:(CGFloat)cornerLineWidth {
    _cornerLineWidth = cornerLineWidth;
    _cornerLayer.lineWidth = cornerLineWidth;
}

@end
