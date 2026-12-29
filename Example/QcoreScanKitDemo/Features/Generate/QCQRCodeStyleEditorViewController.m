//
//  QCQRCodeStyleEditorViewController.m
//  QcoreScanKitDemo
//
//  QR 可配置样式编辑器实现：预设模板、14 种码点、13 种码眼、纯色/渐变/前景图填充、
//  色板与最近使用、自定义前景/背景图上传、Logo、静区与版本；所有控件 Auto Layout + 纵向滚动。
//

#import "QCQRCodeStyleEditorViewController.h"
#import "QCDemoGenerateSupport.h"
#import <PhotosUI/PhotosUI.h>
#import <math.h>

#pragma mark - Color / Style Helpers

static BOOL QCQRStyleColorEqual(QCQRColor a, QCQRColor b) {
    return fabs(a.red - b.red) < 0.0005 && fabs(a.green - b.green) < 0.0005 &&
           fabs(a.blue - b.blue) < 0.0005 && fabs(a.alpha - b.alpha) < 0.0005;
}

static BOOL QCQRStyleFillEqual(QCQRColorFill a, QCQRColorFill b) {
    if (a.mode != b.mode) { return NO; }
    if (a.patternIndex != b.patternIndex) { return NO; }
    if (!QCQRStyleColorEqual(a.startColor, b.startColor)) { return NO; }
    if (a.mode == QCQRColorFillModeLinearGradient) {
        return QCQRStyleColorEqual(a.endColor, b.endColor) && fabs(a.angle - b.angle) < 0.05;
    }
    if (a.mode == QCQRColorFillModeRadialGradient) {
        return QCQRStyleColorEqual(a.endColor, b.endColor);
    }
    return YES;
}

static BOOL QCQRStyleEqual(QCQRCodeStyle a, QCQRCodeStyle b) {
    if (a.moduleShape != b.moduleShape || a.eyeFrameShape != b.eyeFrameShape ||
        a.eyeBallShape != b.eyeBallShape || a.customEyeColors != b.customEyeColors ||
        a.logoShape != b.logoShape) {
        return NO;
    }
    if (fabs(a.logoScale - b.logoScale) > 0.0005 || fabs(a.logoPadding - b.logoPadding) > 0.0005 ||
        fabs(a.logoCornerRadius - b.logoCornerRadius) > 0.0005) {
        return NO;
    }
    if (!QCQRStyleColorEqual(a.logoBackgroundColor, b.logoBackgroundColor)) {
        return NO;
    }
    if (!QCQRStyleFillEqual(a.dotFill, b.dotFill) || !QCQRStyleFillEqual(a.backgroundFill, b.backgroundFill)) {
        return NO;
    }
    if (a.customEyeColors) {
        return QCQRStyleFillEqual(a.eyeFrameFill, b.eyeFrameFill) &&
               QCQRStyleFillEqual(a.eyeBallFill, b.eyeBallFill);
    }
    return YES;
}

static UIColor *QCQRUIColorFromColor(QCQRColor color) {
    return [UIColor colorWithRed:MIN(MAX(color.red, 0.0), 1.0)
                           green:MIN(MAX(color.green, 0.0), 1.0)
                            blue:MIN(MAX(color.blue, 0.0), 1.0)
                           alpha:1.0];
}

static QCQRColor QCQRColorFromUIColor(UIColor *color) {
    if (color == nil) { return QCQRColorMake(0.0, 0.0, 0.0, 1.0); }
    CGFloat r = 0.0, g = 0.0, b = 0.0, a = 1.0;
    if ([color getRed:&r green:&g blue:&b alpha:&a]) {
        return QCQRColorMake(r, g, b, a);
    }
    CGFloat w = 0.0;
    if ([color getWhite:&w alpha:&a]) {
        return QCQRColorMake(w, w, w, a);
    }
    CGColorRef cgColor = color.CGColor;
    size_t count = cgColor != NULL ? CGColorGetNumberOfComponents(cgColor) : 0;
    const CGFloat *components = cgColor != NULL ? CGColorGetComponents(cgColor) : NULL;
    if (components != NULL && count >= 4) {
        return QCQRColorMake(components[0], components[1], components[2], components[3]);
    }
    if (components != NULL && count == 2) {
        return QCQRColorMake(components[0], components[0], components[0], components[1]);
    }
    return QCQRColorMake(0.0, 0.0, 0.0, 1.0);
}

static UIColor *QCQRColorFromHex(NSString *hex) {
    NSString *value = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
    unsigned int number = 0;
    NSScanner *scanner = [NSScanner scannerWithString:value];
    [scanner scanHexInt:&number];
    return [UIColor colorWithRed:(CGFloat)((number >> 16) & 0xFF) / 255.0
                           green:(CGFloat)((number >> 8) & 0xFF) / 255.0
                            blue:(CGFloat)(number & 0xFF) / 255.0
                           alpha:1.0];
}

static NSString *QCQRColorKey(UIColor *color) {
    QCQRColor c = QCQRColorFromUIColor(color);
    return [NSString stringWithFormat:@"%d-%d-%d",
            (int)lround(c.red * 255.0), (int)lround(c.green * 255.0), (int)lround(c.blue * 255.0)];
}

/// 与 Python `COLOR_PALETTE` 一致的 25 色常用色板。
static NSArray<NSString *> *QCQRStylePaletteHexes(void) {
    static NSArray<NSString *> *hexes;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        hexes = @[@"#000000", @"#1F2A44", @"#1B4DB1", @"#2E6BE6", @"#3B82F6", @"#60A5FA",
                  @"#0F766E", @"#0D9488", @"#16A34A", @"#65A30D", @"#334155", @"#6B7280",
                  @"#7C2D12", @"#EA580C", @"#F97316", @"#991B1B", @"#B91C1C", @"#E11D48",
                  @"#F43F5E", @"#F59E0B", @"#92400E", @"#78350F", @"#9CA3AF", @"#E5E7EB",
                  @"#FFFFFF"];
    });
    return hexes;
}

static NSArray<NSString *> *QCQRStylePatternNames(void) {
    return @[@"蓝色光晕", @"深蓝旋涡", @"蓝色菱形", @"蓝色圆环", @"青色波浪", @"绿色曲线",
             @"橄榄圆点", @"落日光晕", @"橙红渐变", @"橙青斜纹", @"绿橙斜纹", @"红蓝对角",
             @"红色几何", @"深蓝纹理"];
}

/// 与内置前景图一一对应的二维码缩略图（首次使用时生成一次）。
static NSArray<UIImage *> *QCQRStylePatternThumbnails(void) {
    static NSArray<UIImage *> *images;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableArray<UIImage *> *array = [NSMutableArray arrayWithCapacity:14];
        QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
        opts.pixelSize = 84;
        opts.quietZone = 0;
        opts.errorCorrectionLevel = QCQRErrorCorrectionLevelM;
        QCQRColor fallback = QCQRColorMake(0.16, 0.28, 0.86, 1.0);
        for (NSInteger i = 0; i < 14; i++) {
            QCQRCodeStyle style = QCQRCodeStyleDefault();
            style.dotFill = QCQRColorFillImage(i, fallback);
            style.backgroundFill = QCQRColorFillSolid(QCQRColorMake(1.0, 1.0, 1.0, 1.0));
            NSError *error = nil;
            CGImageRef cgImage = QCQRCreateConfiguredStyleImage(@"A", &opts, style, NULL, &error);
            if (cgImage != NULL) {
                UIImage *image = [[UIImage alloc] initWithCGImage:cgImage scale:2.0 orientation:UIImageOrientationUp];
                [array addObject:image];
                CGImageRelease(cgImage);
            } else {
                [array addObject:[UIImage new]];
            }
        }
        images = [array copy];
    });
    return images;
}

#pragma mark - Icon Drawing Helpers

static CGPathRef QCQRIconCreateStarPath(CGPoint center, CGFloat radius, double exponent) CF_RETURNS_RETAINED {
    CGMutablePathRef path = CGPathCreateMutable();
    const int steps = 24;
    for (int i = 0; i < steps; i++) {
        double t = 2.0 * M_PI * (double)i / (double)steps;
        double c = cos(t), s = sin(t);
        CGFloat x = center.x + radius * (CGFloat)(copysign(pow(fabs(c), exponent), c));
        CGFloat y = center.y + radius * (CGFloat)(copysign(pow(fabs(s), exponent), s));
        if (i == 0) { CGPathMoveToPoint(path, NULL, x, y); }
        else { CGPathAddLineToPoint(path, NULL, x, y); }
    }
    CGPathCloseSubpath(path);
    return path;
}

static void QCQRIconAddDiamond(CGMutablePathRef path, CGRect rect) {
    CGFloat cx = CGRectGetMidX(rect), cy = CGRectGetMidY(rect);
    CGFloat half = MIN(rect.size.width, rect.size.height) * 0.5;
    CGPathMoveToPoint(path, NULL, cx, cy - half);
    CGPathAddLineToPoint(path, NULL, cx + half, cy);
    CGPathAddLineToPoint(path, NULL, cx, cy + half);
    CGPathAddLineToPoint(path, NULL, cx - half, cy);
    CGPathCloseSubpath(path);
}

static void QCQRIconAddRoundedRect(CGMutablePathRef path, CGRect rect, CGFloat radius) {
    CGFloat r = MIN(radius, MIN(rect.size.width, rect.size.height) * 0.5);
    CGPathAddRoundedRect(path, NULL, rect, r, r);
}

static void QCQRIconAddRoundedRect4(CGMutablePathRef path, CGRect rect,
                                    CGFloat rTL, CGFloat rTR, CGFloat rBR, CGFloat rBL) {
    CGFloat x0 = CGRectGetMinX(rect), y0 = CGRectGetMinY(rect);
    CGFloat x1 = CGRectGetMaxX(rect), y1 = CGRectGetMaxY(rect);
    CGFloat limit = MIN(rect.size.width, rect.size.height) * 0.5;
    rTL = MIN(MAX(0.0, rTL), limit); rTR = MIN(MAX(0.0, rTR), limit);
    rBR = MIN(MAX(0.0, rBR), limit); rBL = MIN(MAX(0.0, rBL), limit);
    const int steps = 6;
    struct { CGFloat cx, cy, r, a0, a1; } corners[4] = {
        {x0 + rTL, y0 + rTL, rTL, 180.0, 270.0},
        {x1 - rTR, y0 + rTR, rTR, 270.0, 360.0},
        {x1 - rBR, y1 - rBR, rBR, 0.0, 90.0},
        {x0 + rBL, y1 - rBL, rBL, 90.0, 180.0},
    };
    BOOL first = YES;
    for (int ci = 0; ci < 4; ci++) {
        if (corners[ci].r <= 1e-6) {
            CGPoint pt = CGPointMake(corners[ci].cx, corners[ci].cy);
            if (first) { CGPathMoveToPoint(path, NULL, pt.x, pt.y); first = NO; }
            else { CGPathAddLineToPoint(path, NULL, pt.x, pt.y); }
            continue;
        }
        for (int i = 0; i <= steps; i++) {
            double ang = (corners[ci].a0 + (corners[ci].a1 - corners[ci].a0) * (double)i / (double)steps)
                         * 3.14159265358979323846 / 180.0;
            CGFloat px = corners[ci].cx + corners[ci].r * (CGFloat)cos(ang);
            CGFloat py = corners[ci].cy + corners[ci].r * (CGFloat)sin(ang);
            if (first) { CGPathMoveToPoint(path, NULL, px, py); first = NO; }
            else { CGPathAddLineToPoint(path, NULL, px, py); }
        }
    }
    CGPathCloseSubpath(path);
}

static UIImage *QCQRStyleIconImage(CGSize size, void (^draw)(CGContextRef ctx, CGRect rect)) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = NO;
    format.scale = 0.0;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
        CGContextRef ctx = context.CGContext;
        CGContextSetFillColorWithColor(ctx, [UIColor labelColor].CGColor);
        draw(ctx, CGRectMake(0.0, 0.0, size.width, size.height));
    }];
}

/// 码点形状选择器使用的 6×6 示例码阵，与 Python _MODULE_ICON_SAMPLE 对齐。
/// 图标显示尺寸较小，6×6 让每个模块约 4pt，圆点/星形/条纹/网格等形状更易分辨。
static const uint8_t kQCQRModuleGlyphSample[6][6] = {
    {1, 0, 1, 0, 0, 1},
    {0, 1, 1, 1, 0, 1},
    {1, 1, 0, 1, 1, 1},
    {1, 0, 1, 1, 1, 0},
    {1, 1, 1, 0, 1, 0},
    {1, 0, 0, 1, 0, 1},
};

static void QCQRAddModuleGlyphSubpath(CGMutablePathRef path, CGRect rect, QCQRModuleShape shape,
                                      CGFloat cell, int row, int col,
                                      BOOL darkRight, BOOL darkDown) {
    CGFloat cx = CGRectGetMidX(rect), cy = CGRectGetMidY(rect);
    switch (shape) {
        case QCQRModuleShapeRounded: {
            CGFloat radius = MIN(cell * 0.5, MAX(1.0, cell * 0.24));
            QCQRIconAddRoundedRect(path, rect, radius);
            break;
        }
        case QCQRModuleShapeCircle:
        case QCQRModuleShapeDotSmall: {
            CGFloat inset = (shape == QCQRModuleShapeCircle) ? cell * 0.08 : cell * 0.22;
            CGPathAddEllipseInRect(path, NULL, CGRectInset(rect, inset, inset));
            break;
        }
        case QCQRModuleShapeDotSquare:
            CGPathAddRect(path, NULL, CGRectInset(rect, cell * 0.24, cell * 0.24));
            break;
        case QCQRModuleShapeDiamond: {
            CGFloat inset = MAX(0.5, cell * 0.02);
            QCQRIconAddDiamond(path, CGRectInset(rect, inset, inset));
            break;
        }
        case QCQRModuleShapeStar:
        case QCQRModuleShapeStarThin: {
            CGFloat radius = (shape == QCQRModuleShapeStar) ? cell * 0.5 : cell * 0.48;
            double exponent = (shape == QCQRModuleShapeStar) ? 2.5 : 2.9;
            CGPathRef star = QCQRIconCreateStarPath(CGPointMake(cx, cy), radius, exponent);
            CGPathAddPath(path, NULL, star);
            CGPathRelease(star);
            break;
        }
        case QCQRModuleShapeTile: {
            CGFloat inset = cell * 0.11;
            CGRect box = CGRectInset(rect, inset, inset);
            CGFloat radius = MIN(cell * 0.24, box.size.width * 0.5);
            QCQRIconAddRoundedRect(path, box, radius);
            break;
        }
        case QCQRModuleShapeStripe:
        case QCQRModuleShapeHStripe:
        case QCQRModuleShapeVStripe: {
            BOOL horiz = (shape == QCQRModuleShapeHStripe) ||
                         (shape == QCQRModuleShapeStripe && ((row * 5 + col * 3) % 3) == 0);
            CGFloat bw = horiz ? cell * 0.78 : cell * 0.38;
            CGFloat bh = horiz ? cell * 0.38 : cell * 0.78;
            CGRect bar = CGRectMake(cx - bw * 0.5, cy - bh * 0.5, bw, bh);
            QCQRIconAddRoundedRect(path, bar, MIN(bw, bh) * 0.5);
            break;
        }
        case QCQRModuleShapeLiquid:
        case QCQRModuleShapeLiquidRound: {
            CGFloat connectW = cell * 0.62;
            if (darkRight) {
                CGRect h = CGRectMake(cx, cy - connectW * 0.5, cell, connectW);
                QCQRIconAddRoundedRect(path, h, connectW * 0.5);
                CGPathAddEllipseInRect(path, NULL, CGRectMake(cx + cell - connectW * 0.5,
                                                              cy - connectW * 0.5,
                                                              connectW, connectW));
            }
            if (darkDown) {
                CGRect v = CGRectMake(cx - connectW * 0.5, cy, connectW, cell);
                QCQRIconAddRoundedRect(path, v, connectW * 0.5);
                CGPathAddEllipseInRect(path, NULL, CGRectMake(cx - connectW * 0.5,
                                                              cy + cell - connectW * 0.5,
                                                              connectW, connectW));
            }
            if (shape == QCQRModuleShapeLiquidRound) {
                CGPathAddEllipseInRect(path, NULL, CGRectInset(rect, -cell * 0.05, -cell * 0.05));
            } else {
                int kind = (row * 7 + col * 13) % 3;
                if (kind == 0) {
                    QCQRIconAddRoundedRect(path, rect, cell * 0.36);
                } else if (kind == 1) {
                    CGPathAddEllipseInRect(path, NULL, CGRectInset(rect, cell * 0.04, cell * 0.04));
                } else {
                    QCQRIconAddRoundedRect(path, rect, cell * 0.22);
                }
            }
            break;
        }
        case QCQRModuleShapeGrid: {
            CGFloat inset = cell * 0.16;
            CGPathAddRect(path, NULL, CGRectInset(rect, inset, inset));
            CGFloat bar = MAX(1.0, (CGFloat)lround((double)(cell * 0.24)));
            if (darkRight) {
                CGPathAddRect(path, NULL, CGRectMake(cx, cy - bar * 0.5, cell, bar));
            }
            if (darkDown) {
                CGPathAddRect(path, NULL, CGRectMake(cx - bar * 0.5, cy, bar, cell));
            }
            break;
        }
        default:
            CGPathAddRect(path, NULL, rect);
            break;
    }
}

static void QCQRDrawModuleGlyph(CGContextRef ctx, CGRect rect, QCQRModuleShape shape) {
    // 在 72×72 逻辑坐标（6×6、cell=12）中绘制，与 Python 端 cell=12 的码点几何保持一致。
    const int sampleCount = 6;
    const CGFloat logicalSide = 72.0;
    const CGFloat cell = 12.0;
    CGFloat side = MIN(rect.size.width, rect.size.height);
    CGFloat glyphSide = side * 0.86;
    CGFloat scale = glyphSide / logicalSide;
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, CGRectGetMidX(rect) - glyphSide * 0.5,
                          CGRectGetMidY(rect) - glyphSide * 0.5);
    CGContextScaleCTM(ctx, scale, scale);
    CGMutablePathRef path = CGPathCreateMutable();
    for (int row = 0; row < sampleCount; row++) {
        for (int col = 0; col < sampleCount; col++) {
            if (!kQCQRModuleGlyphSample[row][col]) { continue; }
            BOOL darkRight = (col + 1 < sampleCount) && kQCQRModuleGlyphSample[row][col + 1];
            BOOL darkDown = (row + 1 < sampleCount) && kQCQRModuleGlyphSample[row + 1][col];
            CGRect cellRect = CGRectMake((CGFloat)col * cell, (CGFloat)row * cell, cell, cell);
            QCQRAddModuleGlyphSubpath(path, cellRect, shape, cell, row, col, darkRight, darkDown);
        }
    }
    CGContextAddPath(ctx, path);
    CGContextFillPath(ctx);
    CGPathRelease(path);
    CGContextRestoreGState(ctx);
}

static void QCQRDrawEyeGlyph(CGContextRef ctx, CGRect rect, QCQREyeShape frame, QCQREyeShape ball) {
    CGFloat side = MIN(rect.size.width, rect.size.height);
    CGFloat cell = side * 0.78;
    CGRect outer = CGRectMake(CGRectGetMidX(rect) - cell * 0.5, CGRectGetMidY(rect) - cell * 0.5, cell, cell);
    CGFloat insetFactor = 1.0 / 7.0;
    switch (frame) {
        case QCQREyeShapeRoundedBold: insetFactor = 1.35 / 7.0; break;
        case QCQREyeShapeRoundedMedium: insetFactor = 1.05 / 7.0; break;
        case QCQREyeShapeRoundedThin: insetFactor = 0.72 / 7.0; break;
        case QCQREyeShapeCircleBold: insetFactor = 1.15 / 7.0; break;
        case QCQREyeShapeCircleThin: insetFactor = 0.65 / 7.0; break;
        case QCQREyeShapeStar: insetFactor = 1.05 / 7.0; break;
        default: insetFactor = 1.0 / 7.0; break;
    }
    CGRect inner = CGRectInset(outer, cell * insetFactor, cell * insetFactor);
    CGMutablePathRef ring = CGPathCreateMutable();
    switch (frame) {
        case QCQREyeShapeRounded:
        case QCQREyeShapeRoundedBold:
        case QCQREyeShapeRoundedMedium:
        case QCQREyeShapeRoundedThin:
            QCQRIconAddRoundedRect(ring, outer, cell * 0.2);
            QCQRIconAddRoundedRect(ring, inner, cell * 0.13);
            break;
        case QCQREyeShapeCircle:
        case QCQREyeShapeCircleBold:
        case QCQREyeShapeCircleThin:
            CGPathAddEllipseInRect(ring, NULL, outer);
            CGPathAddEllipseInRect(ring, NULL, inner);
            break;
        case QCQREyeShapeDiamond:
            QCQRIconAddDiamond(ring, outer);
            QCQRIconAddDiamond(ring, inner);
            break;
        case QCQREyeShapeStar: {
            CGPoint c = CGPointMake(CGRectGetMidX(outer), CGRectGetMidY(outer));
            CGPathRef po = QCQRIconCreateStarPath(c, cell * 0.5, 2.5);
            CGPathRef pi = QCQRIconCreateStarPath(c, inner.size.width * 0.5, 2.5);
            CGPathAddPath(ring, NULL, po);
            CGPathAddPath(ring, NULL, pi);
            CGPathRelease(po); CGPathRelease(pi);
            break;
        }
        case QCQREyeShapeBubble: {
            CGFloat m = cell / 7.0;
            QCQRIconAddRoundedRect4(ring, outer, m * 1.85, m * 0.15, m * 1.85, m * 1.85);
            QCQRIconAddRoundedRect4(ring, inner, m * 1.0, m * 0.10, m * 1.0, m * 1.0);
            break;
        }
        case QCQREyeShapeEye: {
            CGFloat m = cell / 7.0;
            QCQRIconAddRoundedRect4(ring, outer, 0.0, m * 1.85, 0.0, m * 1.85);
            QCQRIconAddRoundedRect4(ring, inner, 0.0, m * 1.0, 0.0, m * 1.0);
            break;
        }
        case QCQREyeShapeSingleRounded: {
            CGFloat m = cell / 7.0;
            QCQRIconAddRoundedRect4(ring, outer, m * 1.85, 0.0, 0.0, 0.0);
            QCQRIconAddRoundedRect4(ring, inner, m * 1.0, 0.0, 0.0, 0.0);
            break;
        }
        default:
            CGPathAddRect(ring, NULL, outer);
            CGPathAddRect(ring, NULL, inner);
            break;
    }
    CGContextAddPath(ctx, ring);
    CGContextEOFillPath(ctx);
    CGPathRelease(ring);

    BOOL fourEye = (ball == QCQREyeShapeFourEye);
    CGFloat ballSize = fourEye ? cell * (2.4 / 7.0) : cell * (3.0 / 7.0);
    CGRect ballBox = CGRectMake(CGRectGetMidX(outer) - ballSize * 0.5,
                                CGRectGetMidY(outer) - ballSize * 0.5, ballSize, ballSize);
    CGMutablePathRef bp = CGPathCreateMutable();
    switch (ball) {
        case QCQREyeShapeSquare:
        case QCQREyeShapeFourEye:
            CGPathAddRect(bp, NULL, ballBox);
            break;
        case QCQREyeShapeRounded:
        case QCQREyeShapeRoundedBold:
        case QCQREyeShapeRoundedMedium:
        case QCQREyeShapeRoundedThin:
            QCQRIconAddRoundedRect(bp, ballBox, ballSize * 0.24);
            break;
        case QCQREyeShapeCircle:
        case QCQREyeShapeCircleBold:
        case QCQREyeShapeCircleThin:
            CGPathAddEllipseInRect(bp, NULL, ballBox);
            break;
        case QCQREyeShapeBubble:
            QCQRIconAddRoundedRect4(bp, ballBox, ballSize * 0.30, ballSize * 0.06,
                                    ballSize * 0.30, ballSize * 0.30);
            break;
        case QCQREyeShapeEye:
            QCQRIconAddRoundedRect4(bp, ballBox, 0.0, ballSize * 0.30, 0.0, ballSize * 0.30);
            break;
        case QCQREyeShapeSingleRounded:
            QCQRIconAddRoundedRect4(bp, ballBox, ballSize * 0.30, 0.0, 0.0, 0.0);
            break;
        case QCQREyeShapeDiamond:
            QCQRIconAddDiamond(bp, ballBox);
            break;
        case QCQREyeShapeStar: {
            CGPathRef sp = QCQRIconCreateStarPath(CGPointMake(CGRectGetMidX(ballBox), CGRectGetMidY(ballBox)),
                                                  ballSize * 0.5, 2.6);
            CGPathAddPath(bp, NULL, sp);
            CGPathRelease(sp);
            break;
        }
        default:
            CGPathAddRect(bp, NULL, ballBox);
            break;
    }
    CGContextAddPath(ctx, bp);
    CGContextFillPath(ctx);
    CGPathRelease(bp);
}

#pragma mark - Choice View

/// 带图标与标题的形状选择按钮。
@interface QCQRStyleChoiceView : UIControl
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, assign, getter=isChosen) BOOL chosen;
@end

@implementation QCQRStyleChoiceView

- (instancetype)initWithTitle:(NSString *)title image:(UIImage *)image {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.layer.cornerRadius = 9.0;
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = [UIColor clearColor].CGColor;
        self.backgroundColor = [UIColor clearColor];

        _iconView = [[UIImageView alloc] initWithImage:image];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.userInteractionEnabled = NO;

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.text = title;
        _titleLabel.font = [UIFont systemFontOfSize:10.0 weight:UIFontWeightMedium];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.numberOfLines = 1;
        _titleLabel.adjustsFontSizeToFitWidth = YES;
        _titleLabel.minimumScaleFactor = 0.75;
        _titleLabel.userInteractionEnabled = NO;

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_iconView, _titleLabel]];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 2.0;
        stack.userInteractionEnabled = NO;
        [self addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [stack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor constant:2.0],
            [stack.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-2.0],
            [_iconView.widthAnchor constraintEqualToConstant:26.0],
            [_iconView.heightAnchor constraintEqualToConstant:26.0],
            [self.heightAnchor constraintEqualToConstant:52.0],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityLabel = title;
        self.accessibilityTraits = UIAccessibilityTraitButton;
    }
    return self;
}

- (void)setChosen:(BOOL)chosen {
    _chosen = chosen;
    self.selected = chosen;
    self.layer.borderColor = (chosen ? [UIColor systemBlueColor] : [UIColor clearColor]).CGColor;
    self.backgroundColor = chosen ? [[UIColor systemBlueColor] colorWithAlphaComponent:0.12] : [UIColor clearColor];
    self.titleLabel.textColor = chosen ? [UIColor systemBlueColor] : [UIColor labelColor];
    self.iconView.alpha = chosen ? 1.0 : 0.88;
    self.accessibilityTraits = chosen ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected)
                                      : UIAccessibilityTraitButton;
}

@end

#pragma mark - Fill Editor View

typedef void (^QCQRFillEditorChangeHandler)(QCQRColorFill fill, UIImage * _Nullable customImage);

@interface QCQRFillEditorView : UIView <PHPickerViewControllerDelegate>
@property (nonatomic, copy) QCQRFillEditorChangeHandler onChange;
@property (nonatomic, weak, nullable) UIViewController *hostViewController;
@property (nonatomic, assign) QCQRColorFill fill;
@property (nonatomic, strong, nullable) UIImage *customImage;
- (instancetype)initWithTitle:(NSString *)title
                         fill:(QCQRColorFill)fill
                  customImage:(nullable UIImage *)customImage
                     onChange:(QCQRFillEditorChangeHandler)onChange;
- (void)configureWithFill:(QCQRColorFill)fill customImage:(nullable UIImage *)customImage;
@end

@implementation QCQRFillEditorView {
    UILabel *_titleLabel;
    UISegmentedControl *_modeControl;
    UIStackView *_color1Row;
    UIStackView *_color2Row;
    UIStackView *_directionRow;
    UIStackView *_angleRow;
    UIStackView *_targetRow;
    UIStackView *_paletteStack;
    UIStackView *_recentStack;
    UIStackView *_imageStack;
    UIColorWell *_color1Well;
    UIColorWell *_color2Well;
    UISegmentedControl *_directionControl;
    UISlider *_angleSlider;
    UILabel *_angleValueLabel;
    UISegmentedControl *_targetControl;
    UIButton *_uploadButton;
    NSArray<UIButton *> *_patternButtons;
    NSMutableArray<UIColor *> *_recentColors;
    BOOL _isSyncing;
}

- (instancetype)initWithTitle:(NSString *)title
                         fill:(QCQRColorFill)fill
                  customImage:(nullable UIImage *)customImage
                     onChange:(QCQRFillEditorChangeHandler)onChange {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _onChange = [onChange copy];
        _recentColors = [NSMutableArray array];
        _fill = fill;
        _customImage = customImage;
        [self buildUIWithTitle:title];
        [self configureWithFill:fill customImage:customImage];
    }
    return self;
}

- (UILabel *)makeTitleLabel:(NSString *)text width:(CGFloat)width bold:(BOOL)bold {
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = text;
    label.font = [UIFont systemFontOfSize:bold ? 14.0 : 13.0 weight:bold ? UIFontWeightSemibold : UIFontWeightRegular];
    label.textColor = bold ? [UIColor labelColor] : [UIColor secondaryLabelColor];
    [label.widthAnchor constraintEqualToConstant:width].active = YES;
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return label;
}

- (UIColorWell *)makeWellWithLabel:(NSString *)label action:(SEL)action {
    UIColorWell *well = [[UIColorWell alloc] init];
    well.translatesAutoresizingMaskIntoConstraints = NO;
    well.supportsAlpha = NO;
    [well.widthAnchor constraintEqualToConstant:32.0].active = YES;
    [well.heightAnchor constraintEqualToConstant:32.0].active = YES;
    well.accessibilityLabel = label;
    [well addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    return well;
}

- (UIStackView *)makeRowTitle:(NSString *)title control:(UIView *)control {
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[[self makeTitleLabel:title width:64.0 bold:NO], control]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 8.0;
    return row;
}

- (void)buildUIWithTitle:(NSString *)title {
    UIStackView *root = [[UIStackView alloc] init];
    root.translatesAutoresizingMaskIntoConstraints = NO;
    root.axis = UILayoutConstraintAxisVertical;
    root.alignment = UIStackViewAlignmentFill;
    root.spacing = 8.0;
    [self addSubview:root];
    [NSLayoutConstraint activateConstraints:@[
        [root.topAnchor constraintEqualToAnchor:self.topAnchor],
        [root.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [root.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [root.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];

    _titleLabel = [self makeTitleLabel:title width:64.0 bold:YES];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = YES;
    _modeControl = [[UISegmentedControl alloc] initWithItems:@[@"纯色", @"渐变色", @"前景图"]];
    _modeControl.accessibilityLabel = [NSString stringWithFormat:@"%@填充方式", title];
    [_modeControl addTarget:self action:@selector(modeChanged:) forControlEvents:UIControlEventValueChanged];
    UIStackView *modeRow = [self makeRowTitle:title control:_modeControl];
    [root addArrangedSubview:modeRow];

    _color1Well = [self makeWellWithLabel:@"颜色1" action:@selector(colorWellChanged:)];
    _color2Well = [self makeWellWithLabel:@"颜色2" action:@selector(colorWellChanged:)];
    UILabel *customHint1 = [[UILabel alloc] init];
    customHint1.text = @"自定义颜色";
    customHint1.font = [UIFont systemFontOfSize:11.0];
    customHint1.textColor = [UIColor systemBlueColor];
    customHint1.userInteractionEnabled = NO;
    _color1Row = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self makeTitleLabel:@"颜色 1" width:64.0 bold:NO], _color1Well, customHint1
    ]];
    _color1Row.axis = UILayoutConstraintAxisHorizontal;
    _color1Row.alignment = UIStackViewAlignmentCenter;
    _color1Row.spacing = 8.0;
    [root addArrangedSubview:_color1Row];

    _color2Row = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self makeTitleLabel:@"颜色 2" width:64.0 bold:NO], _color2Well, [self makeColor2Hint]
    ]];
    _color2Row.axis = UILayoutConstraintAxisHorizontal;
    _color2Row.alignment = UIStackViewAlignmentCenter;
    _color2Row.spacing = 8.0;
    [root addArrangedSubview:_color2Row];

    _directionControl = [[UISegmentedControl alloc] initWithItems:@[@"垂直", @"水平", @"对角", @"中心"]];
    _directionControl.accessibilityLabel = @"渐变方向";
    [_directionControl addTarget:self action:@selector(directionChanged:) forControlEvents:UIControlEventValueChanged];
    _directionRow = [self makeRowTitle:@"渐变方向" control:_directionControl];
    [root addArrangedSubview:_directionRow];

    _angleValueLabel = [[UILabel alloc] init];
    _angleValueLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightRegular];
    _angleValueLabel.textColor = [UIColor secondaryLabelColor];
    _angleValueLabel.textAlignment = NSTextAlignmentRight;
    _angleValueLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_angleValueLabel.widthAnchor constraintEqualToConstant:42.0].active = YES;
    _angleSlider = [[UISlider alloc] init];
    _angleSlider.minimumValue = 0.0;
    _angleSlider.maximumValue = 360.0;
    _angleSlider.accessibilityLabel = @"渐变角度";
    [_angleSlider addTarget:self action:@selector(angleChanged:) forControlEvents:UIControlEventValueChanged];
    _angleRow = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self makeTitleLabel:@"角度" width:64.0 bold:NO], _angleSlider, _angleValueLabel
    ]];
    _angleRow.axis = UILayoutConstraintAxisHorizontal;
    _angleRow.alignment = UIStackViewAlignmentCenter;
    _angleRow.spacing = 8.0;
    [root addArrangedSubview:_angleRow];

    _targetControl = [[UISegmentedControl alloc] initWithItems:@[@"颜色 1", @"颜色 2"]];
    _targetControl.selectedSegmentIndex = 0;
    _targetControl.accessibilityLabel = @"色板应用目标";
    _targetRow = [self makeRowTitle:@"色板应用" control:_targetControl];
    [root addArrangedSubview:_targetRow];

    _paletteStack = [self makePaletteGrid];
    [root addArrangedSubview:_paletteStack];

    _recentStack = [[UIStackView alloc] init];
    _recentStack.axis = UILayoutConstraintAxisVertical;
    _recentStack.spacing = 4.0;
    [root addArrangedSubview:_recentStack];

    _imageStack = [self makeImagePanel];
    [root addArrangedSubview:_imageStack];
}

- (UILabel *)makeColor2Hint {
    UILabel *hint = [[UILabel alloc] init];
    hint.text = @"自定义颜色";
    hint.font = [UIFont systemFontOfSize:11.0];
    hint.textColor = [UIColor systemBlueColor];
    hint.userInteractionEnabled = NO;
    return hint;
}

- (UIStackView *)makePaletteGrid {
    NSArray<NSString *> *hexes = QCQRStylePaletteHexes();
    UIStackView *grid = [[UIStackView alloc] init];
    grid.axis = UILayoutConstraintAxisVertical;
    grid.spacing = 4.0;
    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    for (NSUInteger i = 0; i < hexes.count; i++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        button.translatesAutoresizingMaskIntoConstraints = NO;
        button.tag = (NSInteger)i;
        button.backgroundColor = QCQRColorFromHex(hexes[i]);
        button.layer.cornerRadius = 4.0;
        button.layer.borderWidth = 1.0;
        button.layer.borderColor = [[UIColor separatorColor] colorWithAlphaComponent:0.55].CGColor;
        button.accessibilityLabel = [NSString stringWithFormat:@"色板颜色 %@", hexes[i]];
        [button.heightAnchor constraintEqualToConstant:24.0].active = YES;
        [button addTarget:self action:@selector(paletteTapped:) forControlEvents:UIControlEventTouchUpInside];
        [buttons addObject:button];
    }
    const NSInteger columns = 9;
    for (NSUInteger start = 0; start < buttons.count; start += (NSUInteger)columns) {
        UIStackView *row = [[UIStackView alloc] init];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.distribution = UIStackViewDistributionFillEqually;
        row.spacing = 4.0;
        for (NSInteger col = 0; col < columns; col++) {
            NSUInteger index = start + (NSUInteger)col;
            if (index < buttons.count) {
                [row addArrangedSubview:buttons[index]];
            } else {
                UIView *spacer = [[UIView alloc] init];
                [spacer.heightAnchor constraintEqualToConstant:24.0].active = YES;
                [row addArrangedSubview:spacer];
            }
        }
        [grid addArrangedSubview:row];
    }
    return grid;
}

- (UIStackView *)makeImagePanel {
    UIStackView *panel = [[UIStackView alloc] init];
    panel.axis = UILayoutConstraintAxisVertical;
    panel.spacing = 6.0;
    NSArray<UIImage *> *thumbs = QCQRStylePatternThumbnails();
    NSArray<NSString *> *names = QCQRStylePatternNames();

    _uploadButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _uploadButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_uploadButton setTitle:@"上传" forState:UIControlStateNormal];
    [_uploadButton setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
    _uploadButton.titleLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium];
    _uploadButton.backgroundColor = [UIColor tertiarySystemFillColor];
    _uploadButton.layer.cornerRadius = 8.0;
    _uploadButton.layer.borderWidth = 1.0;
    _uploadButton.layer.borderColor = [UIColor clearColor].CGColor;
    _uploadButton.clipsToBounds = YES;
    _uploadButton.accessibilityLabel = @"上传自定义前景图";
    [_uploadButton.heightAnchor constraintEqualToConstant:52.0].active = YES;
    [_uploadButton addTarget:self action:@selector(uploadTapped) forControlEvents:UIControlEventTouchUpInside];

    NSMutableArray<UIButton *> *patButtons = [NSMutableArray arrayWithCapacity:thumbs.count];
    for (NSUInteger i = 0; i < thumbs.count; i++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        button.translatesAutoresizingMaskIntoConstraints = NO;
        button.tag = (NSInteger)i;
        button.backgroundColor = [UIColor tertiarySystemFillColor];
        button.layer.cornerRadius = 8.0;
        button.layer.borderWidth = 2.0;
        button.layer.borderColor = [UIColor clearColor].CGColor;
        button.clipsToBounds = YES;
        [button setImage:thumbs[i] forState:UIControlStateNormal];
        button.imageView.contentMode = UIViewContentModeScaleAspectFit;
        button.accessibilityLabel = [NSString stringWithFormat:@"内置图案 %@", names[i]];
        [button.heightAnchor constraintEqualToConstant:52.0].active = YES;
        [button addTarget:self action:@selector(patternTapped:) forControlEvents:UIControlEventTouchUpInside];
        [patButtons addObject:button];
    }
    _patternButtons = [patButtons copy];

    NSMutableArray<UIView *> *items = [NSMutableArray arrayWithObject:_uploadButton];
    [items addObjectsFromArray:patButtons];
    const NSInteger columns = 5;
    for (NSUInteger start = 0; start < items.count; start += (NSUInteger)columns) {
        UIStackView *row = [[UIStackView alloc] init];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.distribution = UIStackViewDistributionFillEqually;
        row.spacing = 6.0;
        for (NSInteger col = 0; col < columns; col++) {
            NSUInteger index = start + (NSUInteger)col;
            if (index < items.count) {
                [row addArrangedSubview:items[index]];
            } else {
                UIView *spacer = [[UIView alloc] init];
                [spacer.heightAnchor constraintEqualToConstant:52.0].active = YES;
                [row addArrangedSubview:spacer];
            }
        }
        [panel addArrangedSubview:row];
    }
    return panel;
}

- (void)configureWithFill:(QCQRColorFill)fill customImage:(nullable UIImage *)customImage {
    _fill = fill;
    _customImage = customImage;
    if (_fill.mode == QCQRColorFillModeImage && _fill.patternIndex < 0 && _customImage == nil) {
        _fill.patternIndex = 0;
    }
    [self refreshUI];
}

- (void)refreshUI {
    _isSyncing = YES;
    QCQRColorFill fill = _fill;
    BOOL isImage = (fill.mode == QCQRColorFillModeImage);
    BOOL isSolid = (fill.mode == QCQRColorFillModeSolid);
    BOOL isRadial = (fill.mode == QCQRColorFillModeRadialGradient);
    NSInteger modeIndex = isImage ? 2 : (isSolid ? 0 : 1);
    _modeControl.selectedSegmentIndex = modeIndex;

    _color1Well.selectedColor = QCQRUIColorFromColor(fill.startColor);
    _color2Well.selectedColor = QCQRUIColorFromColor(isSolid ? fill.startColor : fill.endColor);

    CGFloat normalizedAngle = fmod(fill.angle, 360.0);
    if (normalizedAngle < 0.0) { normalizedAngle += 360.0; }
    NSInteger dirIndex = 0;
    if (isRadial) {
        dirIndex = 3;
    } else if (fabs(normalizedAngle - 90.0) <= 22.5) {
        dirIndex = 0;
    } else if (normalizedAngle <= 22.5 || normalizedAngle >= 337.5 ||
               fabs(normalizedAngle - 180.0) <= 22.5) {
        dirIndex = 1;
    } else {
        dirIndex = 2;
    }
    _directionControl.selectedSegmentIndex = dirIndex;
    _angleSlider.value = isRadial ? (float)_angleSlider.value : (float)normalizedAngle;
    _angleSlider.enabled = !isRadial;
    _angleValueLabel.text = isRadial ? @"中心" : [NSString stringWithFormat:@"%.0f°", normalizedAngle];

    _color1Row.hidden = isImage;
    _color2Row.hidden = isImage || isSolid;
    _directionRow.hidden = isImage || isSolid;
    _angleRow.hidden = isImage || isSolid || isRadial;
    _targetRow.hidden = isImage || isSolid;
    _paletteStack.hidden = isImage;
    _recentStack.hidden = isImage;
    _imageStack.hidden = !isImage;

    [self refreshPatternSelection];
    [self rebuildRecentRow];
    _isSyncing = NO;
}

- (void)refreshPatternSelection {
    BOOL isImage = (_fill.mode == QCQRColorFillModeImage);
    for (UIButton *button in _patternButtons) {
        BOOL selected = isImage && _fill.patternIndex == button.tag;
        button.layer.borderColor = (selected ? [UIColor systemBlueColor] : [UIColor clearColor]).CGColor;
    }
    BOOL customSelected = isImage && _fill.patternIndex < 0 && _customImage != nil;
    _uploadButton.layer.borderColor = (customSelected ? [UIColor systemBlueColor] : [UIColor clearColor]).CGColor;
    if (_customImage != nil) {
        [_uploadButton setTitle:@"" forState:UIControlStateNormal];
        [_uploadButton setBackgroundImage:_customImage forState:UIControlStateNormal];
        _uploadButton.backgroundColor = [UIColor tertiarySystemFillColor];
        _uploadButton.accessibilityLabel = @"已上传自定义图片，点按更换";
    } else {
        [_uploadButton setBackgroundImage:nil forState:UIControlStateNormal];
        [_uploadButton setTitle:@"上传" forState:UIControlStateNormal];
        _uploadButton.backgroundColor = [UIColor tertiarySystemFillColor];
        _uploadButton.accessibilityLabel = @"上传自定义图片";
    }
}

- (void)rebuildRecentRow {
    for (UIView *view in [_recentStack.arrangedSubviews copy]) {
        [_recentStack removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    UILabel *title = [self makeTitleLabel:@"最近使用" width:64.0 bold:NO];
    title.translatesAutoresizingMaskIntoConstraints = YES;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[title]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 5.0;
    if (_recentColors.count == 0) {
        UILabel *empty = [[UILabel alloc] init];
        empty.text = @"暂无";
        empty.font = [UIFont systemFontOfSize:11.0];
        empty.textColor = [UIColor tertiaryLabelColor];
        [row addArrangedSubview:empty];
    } else {
        for (NSUInteger i = 0; i < _recentColors.count && i < 7; i++) {
            UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
            button.translatesAutoresizingMaskIntoConstraints = NO;
            button.tag = (NSInteger)i;
            button.backgroundColor = _recentColors[i];
            button.layer.cornerRadius = 4.0;
            button.layer.borderWidth = 1.0;
            button.layer.borderColor = [[UIColor separatorColor] colorWithAlphaComponent:0.55].CGColor;
            [button.widthAnchor constraintEqualToConstant:24.0].active = YES;
            [button.heightAnchor constraintEqualToConstant:22.0].active = YES;
            button.accessibilityLabel = @"最近使用颜色";
            [button addTarget:self action:@selector(recentColorTapped:) forControlEvents:UIControlEventTouchUpInside];
            [row addArrangedSubview:button];
        }
    }
    [row addArrangedSubview:[[UIView alloc] init]];
    [_recentStack addArrangedSubview:row];
}

- (void)addRecentColor:(UIColor *)color {
    if (color == nil) { return; }
    NSString *key = QCQRColorKey(color);
    NSIndexSet *matches = [_recentColors indexesOfObjectsPassingTest:^BOOL(UIColor *obj, NSUInteger idx, BOOL *stop) {
        return [QCQRColorKey(obj) isEqualToString:key];
    }];
    if (matches.count > 0) {
        [_recentColors removeObjectsAtIndexes:matches];
    }
    [_recentColors insertObject:color atIndex:0];
    while (_recentColors.count > 7) {
        [_recentColors removeLastObject];
    }
}

- (void)notifyChange {
    if (self.onChange) {
        self.onChange(_fill, _customImage);
    }
}

#pragma mark Fill Actions

- (void)modeChanged:(UISegmentedControl *)sender {
    if (_isSyncing) { return; }
    UIColor *c1 = _color1Well.selectedColor ?: [UIColor blackColor];
    UIColor *c2 = _color2Well.selectedColor ?: c1;
    if (sender.selectedSegmentIndex == 0) {
        _fill = QCQRColorFillSolid(QCQRColorFromUIColor(c1));
    } else if (sender.selectedSegmentIndex == 1) {
        if (QCQRStyleColorEqual(QCQRColorFromUIColor(c1), QCQRColorFromUIColor(c2))) {
            c2 = [UIColor colorWithRed:0.0 green:0.42 blue:0.88 alpha:1.0];
            _color2Well.selectedColor = c2;
        }
        if (_directionControl.selectedSegmentIndex == 3 || _fill.mode == QCQRColorFillModeRadialGradient) {
            _fill = QCQRColorFillRadialGradient(QCQRColorFromUIColor(c1), QCQRColorFromUIColor(c2));
        } else {
            CGFloat angle = _fill.mode == QCQRColorFillModeLinearGradient ? _fill.angle : 45.0;
            _fill = QCQRColorFillGradient(QCQRColorFromUIColor(c1), QCQRColorFromUIColor(c2), angle);
        }
    } else {
        NSInteger pattern = _fill.patternIndex;
        if (_customImage != nil && pattern < 0) {
            _fill = QCQRColorFillImage(-1, QCQRColorFromUIColor(c1));
        } else {
            _fill = QCQRColorFillImage(pattern >= 0 ? pattern : 0, QCQRColorFromUIColor(c1));
        }
    }
    [self refreshUI];
    [self notifyChange];
}

- (void)colorWellChanged:(UIColorWell *)sender {
    if (_isSyncing) { return; }
    UIColor *color = sender.selectedColor ?: [UIColor blackColor];
    if (sender == _color1Well) {
        _fill.startColor = QCQRColorFromUIColor(color);
        if (_fill.mode == QCQRColorFillModeSolid) {
            _fill.endColor = _fill.startColor;
        }
    } else {
        _fill.endColor = QCQRColorFromUIColor(color);
    }
    [self addRecentColor:color];
    [self refreshUI];
    [self notifyChange];
}

- (void)applyPaletteColor:(UIColor *)color {
    if (color == nil) { return; }
    BOOL useColor2 = (_fill.mode == QCQRColorFillModeLinearGradient ||
                      _fill.mode == QCQRColorFillModeRadialGradient) &&
                     _targetControl.selectedSegmentIndex == 1;
    if (useColor2) {
        _color2Well.selectedColor = color;
        _fill.endColor = QCQRColorFromUIColor(color);
    } else {
        _color1Well.selectedColor = color;
        _fill.startColor = QCQRColorFromUIColor(color);
        if (_fill.mode == QCQRColorFillModeSolid) {
            _fill.endColor = _fill.startColor;
        }
    }
    [self addRecentColor:color];
    [self refreshUI];
    [self notifyChange];
}

- (void)paletteTapped:(UIButton *)sender {
    NSArray<NSString *> *hexes = QCQRStylePaletteHexes();
    if (sender.tag < 0 || (NSUInteger)sender.tag >= hexes.count) { return; }
    [self applyPaletteColor:QCQRColorFromHex(hexes[(NSUInteger)sender.tag])];
}

- (void)recentColorTapped:(UIButton *)sender {
    if (sender.tag < 0 || (NSUInteger)sender.tag >= _recentColors.count) { return; }
    [self applyPaletteColor:_recentColors[(NSUInteger)sender.tag]];
}

- (void)directionChanged:(UISegmentedControl *)sender {
    if (_isSyncing) { return; }
    UIColor *c1 = _color1Well.selectedColor ?: [UIColor blackColor];
    UIColor *c2 = _color2Well.selectedColor ?: c1;
    if (sender.selectedSegmentIndex == 3) {
        if (QCQRStyleColorEqual(QCQRColorFromUIColor(c1), QCQRColorFromUIColor(c2))) {
            c2 = [UIColor colorWithRed:0.0 green:0.42 blue:0.88 alpha:1.0];
            _color2Well.selectedColor = c2;
        }
        _fill = QCQRColorFillRadialGradient(QCQRColorFromUIColor(c1), QCQRColorFromUIColor(c2));
    } else {
        static const CGFloat angles[3] = {90.0, 0.0, 45.0};
        NSInteger index = MIN(MAX(0, sender.selectedSegmentIndex), 2);
        _fill.mode = QCQRColorFillModeLinearGradient;
        _fill.startColor = QCQRColorFromUIColor(c1);
        _fill.endColor = QCQRColorFromUIColor(c2);
        _fill.angle = angles[index];
        _fill.patternIndex = -1;
    }
    [self refreshUI];
    [self notifyChange];
}

- (void)angleChanged:(UISlider *)sender {
    if (_isSyncing) { return; }
    CGFloat angle = round(sender.value / 5.0) * 5.0;
    if (angle >= 360.0) { angle = 0.0; }
    sender.value = (float)angle;
    _fill.mode = QCQRColorFillModeLinearGradient;
    _fill.angle = angle;
    _fill.patternIndex = -1;
    [self refreshUI];
    [self notifyChange];
}

- (void)patternTapped:(UIButton *)sender {
    _fill = QCQRColorFillImage(sender.tag, _fill.startColor);
    [self refreshUI];
    [self notifyChange];
}

- (void)uploadTapped {
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    UIViewController *presenter = self.hostViewController;
    if (presenter != nil) {
        [presenter presentViewController:picker animated:YES completion:nil];
    }
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *first = results.firstObject;
    if (!first) { return; }
    NSItemProvider *provider = first.itemProvider;
    if (![provider canLoadObjectOfClass:[UIImage class]]) { return; }
    __weak typeof(self) weakSelf = self;
    [provider loadObjectOfClass:[UIImage class] completionHandler:^(__kindof id<NSItemProviderReading> _Nullable object,
                                                                    NSError * _Nullable error) {
        (void)error;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || ![object isKindOfClass:[UIImage class]]) { return; }
            strongSelf->_customImage = (UIImage *)object;
            strongSelf->_fill = QCQRColorFillImage(-1, strongSelf->_fill.startColor);
            if (strongSelf->_fill.mode != QCQRColorFillModeImage) {
                strongSelf->_fill.mode = QCQRColorFillModeImage;
            }
            [strongSelf refreshUI];
            [strongSelf notifyChange];
        });
    }];
}

@end

#pragma mark - Editor View Controller

@interface QCQRCodeStyleEditorViewController () <PHPickerViewControllerDelegate>
@end

@implementation QCQRCodeStyleEditorViewController {
    NSString *_payload;
    QCQRCodeStyle _style;
    QCQRImageStyle _legacyStyle;
    UIImage *_logoImage;
    UIImage *_foregroundImage;
    UIImage *_backgroundImage;
    QCQRGenerateOptions _baseOptions;
    QCQRCodeStyleEditorApplyHandler _applyHandler;
    NSInteger _quietZone;
    NSInteger _version;
    CGFloat _lastLogoScale;
    NSString *_activePresetKey;

    UIScrollView *_scrollView;
    UIStackView *_contentStack;
    UIImageView *_previewImageView;
    UILabel *_previewPlaceholderLabel;
    UILabel *_statusLabel;
    UIScrollView *_presetScrollView;
    NSArray<UIButton *> *_presetButtons;
    NSArray<QCQRStyleChoiceView *> *_moduleChoices;
    NSArray<QCQRStyleChoiceView *> *_eyeChoices;
    QCQRFillEditorView *_dotFillEditor;
    QCQRFillEditorView *_backgroundFillEditor;
    UISwitch *_customEyeSwitch;
    UIColorWell *_eyeFrameWell;
    UIColorWell *_eyeBallWell;
    UISwitch *_logoSwitch;
    UIImageView *_logoImageView;
    UIButton *_logoSelectButton;
    UIButton *_logoDefaultButton;
    UISegmentedControl *_logoShapeControl;
    UISlider *_logoCornerRadiusSlider;
    UILabel *_logoCornerRadiusValueLabel;
    UISlider *_logoScaleSlider;
    UILabel *_logoScaleValueLabel;
    UISlider *_logoPaddingSlider;
    UILabel *_logoPaddingValueLabel;
    UIColorWell *_logoBackgroundWell;
    UIStepper *_quietZoneStepper;
    UILabel *_quietZoneValueLabel;
    UIStepper *_versionStepper;
    UILabel *_versionValueLabel;
}

#pragma mark - Life Cycle

- (instancetype)initWithPayload:(NSString *)payload
                          style:(QCQRCodeStyle)style
                    legacyStyle:(QCQRImageStyle)legacyStyle
                      logoImage:(nullable UIImage *)logoImage
                foregroundImage:(nullable UIImage *)foregroundImage
                backgroundImage:(nullable UIImage *)backgroundImage
                        options:(QCQRGenerateOptions)options
                   applyHandler:(QCQRCodeStyleEditorApplyHandler)applyHandler {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _payload = [payload copy] ?: @"";
        _style = style;
        _legacyStyle = (legacyStyle >= QCQRImageStyleClassic && legacyStyle <= QCQRImageStyleCornerAccentWithCenterLogo)
            ? legacyStyle : QCQRImageStyleClassic;
        _logoImage = logoImage;
        _foregroundImage = foregroundImage;
        _backgroundImage = backgroundImage;
        _baseOptions = options;
        _applyHandler = [applyHandler copy];
        _quietZone = MIN(MAX(0, options.quietZone), 32);
        _version = MIN(MAX(0, options.version), 40);
        _lastLogoScale = (style.logoScale > 0.0) ? MIN(MAX(0.06, style.logoScale), 0.35) : 0.22;
        if (_legacyStyle != QCQRImageStyleClassic) {
            _activePresetKey = [self matchedPresetKeyForLegacyStyle:_legacyStyle];
        } else {
            _activePresetKey = [self matchedPresetKeyForStyle:style];
        }
    }
    return self;
}

- (NSArray<NSDictionary<NSString *, id> *> *)presetDefinitions {
    return @[
        @{ @"key": @"classic", @"title": @"经典黑白" },
        @{ @"key": @"rounded", @"title": @"圆点" },
        @{ @"key": @"ocean", @"title": @"海洋" },
        @{ @"key": @"sunset", @"title": @"日落" },
        @{ @"key": @"forest", @"title": @"森林" },
        @{ @"key": @"violet", @"title": @"紫罗兰" },
        @{ @"key": @"bars", @"title": @"条码" },
        @{ @"key": @"midnight", @"title": @"午夜" },
        @{ @"key": @"legacy-pattern", @"title": @"图案", @"legacy": @(QCQRImageStyleLogoModules) },
        @{ @"key": @"legacy-red", @"title": @"红底", @"legacy": @(QCQRImageStyleRedWithLogoBackground) },
        @{ @"key": @"legacy-alternate", @"title": @"交替", @"legacy": @(QCQRImageStyleAlternatingLogoModules) },
        @{ @"key": @"legacy-teal", @"title": @"青绿", @"legacy": @(QCQRImageStyleTealWithCenterLogo) },
        @{ @"key": @"legacy-corner", @"title": @"红角", @"legacy": @(QCQRImageStyleCornerAccentWithCenterLogo) },
    ];
}

- (NSArray<NSDictionary<NSString *, id> *> *)moduleShapeDefinitions {
    return @[
        @{ @"title": @"普通", @"shape": @(QCQRModuleShapeSquare) },
        @{ @"title": @"液化", @"shape": @(QCQRModuleShapeLiquid) },
        @{ @"title": @"圆液化", @"shape": @(QCQRModuleShapeLiquidRound) },
        @{ @"title": @"条纹", @"shape": @(QCQRModuleShapeStripe) },
        @{ @"title": @"横条纹", @"shape": @(QCQRModuleShapeHStripe) },
        @{ @"title": @"竖条纹", @"shape": @(QCQRModuleShapeVStripe) },
        @{ @"title": @"瓷砖", @"shape": @(QCQRModuleShapeTile) },
        @{ @"title": @"大圆点", @"shape": @(QCQRModuleShapeCircle) },
        @{ @"title": @"小圆点", @"shape": @(QCQRModuleShapeDotSmall) },
        @{ @"title": @"粗星形", @"shape": @(QCQRModuleShapeStar) },
        @{ @"title": @"细星形", @"shape": @(QCQRModuleShapeStarThin) },
        @{ @"title": @"网格", @"shape": @(QCQRModuleShapeGrid) },
        @{ @"title": @"菱形", @"shape": @(QCQRModuleShapeDiamond) },
        @{ @"title": @"小方点", @"shape": @(QCQRModuleShapeDotSquare) },
    ];
}

- (NSArray<NSDictionary<NSString *, id> *> *)eyeStyleDefinitions {
    return @[
        @{ @"title": @"方正", @"frame": @(QCQREyeShapeSquare), @"ball": @(QCQREyeShapeSquare) },
        @{ @"title": @"圆角", @"frame": @(QCQREyeShapeRounded), @"ball": @(QCQREyeShapeCircle) },
        @{ @"title": @"粗圆角", @"frame": @(QCQREyeShapeRoundedBold), @"ball": @(QCQREyeShapeRoundedBold) },
        @{ @"title": @"中圆角", @"frame": @(QCQREyeShapeRoundedMedium), @"ball": @(QCQREyeShapeRoundedMedium) },
        @{ @"title": @"细圆角", @"frame": @(QCQREyeShapeRoundedThin), @"ball": @(QCQREyeShapeRoundedThin) },
        @{ @"title": @"粗圆形", @"frame": @(QCQREyeShapeCircleBold), @"ball": @(QCQREyeShapeCircleBold) },
        @{ @"title": @"细圆形", @"frame": @(QCQREyeShapeCircleThin), @"ball": @(QCQREyeShapeCircleThin) },
        @{ @"title": @"菱形", @"frame": @(QCQREyeShapeCircleBold), @"ball": @(QCQREyeShapeDiamond) },
        @{ @"title": @"星形", @"frame": @(QCQREyeShapeCircleBold), @"ball": @(QCQREyeShapeStar) },
        @{ @"title": @"气泡", @"frame": @(QCQREyeShapeBubble), @"ball": @(QCQREyeShapeBubble) },
        @{ @"title": @"眼睛", @"frame": @(QCQREyeShapeEye), @"ball": @(QCQREyeShapeEye) },
        @{ @"title": @"单圆角", @"frame": @(QCQREyeShapeSingleRounded), @"ball": @(QCQREyeShapeSingleRounded) },
        @{ @"title": @"四码眼", @"frame": @(QCQREyeShapeFourEye), @"ball": @(QCQREyeShapeFourEye) },
    ];
}

- (nullable NSString *)matchedPresetKeyForStyle:(QCQRCodeStyle)style {
    for (NSDictionary<NSString *, id> *preset in [self presetDefinitions]) {
        if (preset[@"legacy"] != nil) { continue; }
        NSString *key = (NSString *)preset[@"key"];
        QCQRCodeStyle candidate = QCQRCodeStylePreset(key);
        if (QCQRStyleEqual(style, candidate)) {
            return key;
        }
    }
    return nil;
}

- (nullable NSString *)matchedPresetKeyForLegacyStyle:(QCQRImageStyle)legacyStyle {
    for (NSDictionary<NSString *, id> *preset in [self presetDefinitions]) {
        NSNumber *legacy = (NSNumber *)preset[@"legacy"];
        if (legacy != nil && legacy.integerValue == legacyStyle) {
            return (NSString *)preset[@"key"];
        }
    }
    return nil;
}

- (UIImage *)resolvedLogoImage {
    return _logoImage ?: QCDemoGenerateDefaultQRLogoImage();
}

#pragma mark - View Life Cycle

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"二维码样式";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"取消"
                                                                             style:UIBarButtonItemStylePlain
                                                                            target:self
                                                                            action:@selector(cancelTapped)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"应用"
                                                                              style:UIBarButtonItemStyleDone
                                                                             target:self
                                                                             action:@selector(applyTapped)];
    [self setupViewHierarchy];
    [self syncControlsFromStyle];
    [self refreshPresetSelection];
    [self refreshPreviewNow];
}

- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
}

#pragma mark - UI Construction

- (void)setupViewHierarchy {
    // 顶部固定实时预览区，下方样式选项独立滚动，编辑区占满横向空间。
    UIView *previewHeader = [[UIView alloc] init];
    previewHeader.translatesAutoresizingMaskIntoConstraints = NO;
    previewHeader.backgroundColor = [UIColor systemGroupedBackgroundColor];
    [self.view addSubview:previewHeader];

    UIView *previewContainer = [[UIView alloc] init];
    previewContainer.backgroundColor = [UIColor whiteColor];
    previewContainer.layer.cornerRadius = 16.0;
    previewContainer.layer.borderWidth = 1.0;
    previewContainer.layer.borderColor = [[UIColor systemGray4Color] colorWithAlphaComponent:0.35].CGColor;
    previewContainer.layer.masksToBounds = YES;
    previewContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [previewHeader addSubview:previewContainer];

    _previewImageView = [[UIImageView alloc] init];
    _previewImageView.translatesAutoresizingMaskIntoConstraints = NO;
    _previewImageView.contentMode = UIViewContentModeScaleAspectFit;
    _previewImageView.image = nil;
    [previewContainer addSubview:_previewImageView];

    _previewPlaceholderLabel = [[UILabel alloc] init];
    _previewPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _previewPlaceholderLabel.text = @"请输入编码内容后查看样式预览";
    _previewPlaceholderLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    _previewPlaceholderLabel.textColor = [UIColor systemGray2Color];
    _previewPlaceholderLabel.textAlignment = NSTextAlignmentCenter;
    _previewPlaceholderLabel.numberOfLines = 0;
    [previewContainer addSubview:_previewPlaceholderLabel];

    _statusLabel = [[UILabel alloc] init];
    _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _statusLabel.font = [UIFont systemFontOfSize:12.5];
    _statusLabel.textColor = [UIColor secondaryLabelColor];
    _statusLabel.textAlignment = NSTextAlignmentCenter;
    _statusLabel.numberOfLines = 1;
    _statusLabel.text = @"正在生成预览…";
    [previewHeader addSubview:_statusLabel];

    UIView *headerLine = [[UIView alloc] init];
    headerLine.translatesAutoresizingMaskIntoConstraints = NO;
    headerLine.backgroundColor = [UIColor separatorColor];
    [previewHeader addSubview:headerLine];

    _scrollView = [[UIScrollView alloc] init];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView.alwaysBounceVertical = YES;
    _scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:_scrollView];

    UIView *contentView = [[UIView alloc] init];
    contentView.translatesAutoresizingMaskIntoConstraints = NO;
    [_scrollView addSubview:contentView];

    _contentStack = [[UIStackView alloc] init];
    _contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    _contentStack.axis = UILayoutConstraintAxisVertical;
    _contentStack.alignment = UIStackViewAlignmentFill;
    _contentStack.spacing = 14.0;
    [contentView addSubview:_contentStack];

    [NSLayoutConstraint activateConstraints:@[
        [previewHeader.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [previewHeader.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [previewHeader.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],

        [previewContainer.topAnchor constraintEqualToAnchor:previewHeader.topAnchor constant:8.0],
        [previewContainer.centerXAnchor constraintEqualToAnchor:previewHeader.centerXAnchor],
        [previewContainer.widthAnchor constraintEqualToConstant:214.0],
        [previewContainer.heightAnchor constraintEqualToConstant:214.0],

        [_previewImageView.topAnchor constraintEqualToAnchor:previewContainer.topAnchor constant:12.0],
        [_previewImageView.leadingAnchor constraintEqualToAnchor:previewContainer.leadingAnchor constant:12.0],
        [_previewImageView.trailingAnchor constraintEqualToAnchor:previewContainer.trailingAnchor constant:-12.0],
        [_previewImageView.bottomAnchor constraintEqualToAnchor:previewContainer.bottomAnchor constant:-12.0],
        [_previewPlaceholderLabel.centerYAnchor constraintEqualToAnchor:previewContainer.centerYAnchor],
        [_previewPlaceholderLabel.leadingAnchor constraintEqualToAnchor:previewContainer.leadingAnchor constant:20.0],
        [_previewPlaceholderLabel.trailingAnchor constraintEqualToAnchor:previewContainer.trailingAnchor constant:-20.0],

        [_statusLabel.topAnchor constraintEqualToAnchor:previewContainer.bottomAnchor constant:6.0],
        [_statusLabel.leadingAnchor constraintEqualToAnchor:previewHeader.leadingAnchor constant:16.0],
        [_statusLabel.trailingAnchor constraintEqualToAnchor:previewHeader.trailingAnchor constant:-16.0],
        [_statusLabel.bottomAnchor constraintEqualToAnchor:previewHeader.bottomAnchor constant:-10.0],

        [headerLine.leadingAnchor constraintEqualToAnchor:previewHeader.leadingAnchor],
        [headerLine.trailingAnchor constraintEqualToAnchor:previewHeader.trailingAnchor],
        [headerLine.bottomAnchor constraintEqualToAnchor:previewHeader.bottomAnchor],
        [headerLine.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale],

        [_scrollView.topAnchor constraintEqualToAnchor:previewHeader.bottomAnchor],
        [_scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [contentView.topAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.topAnchor],
        [contentView.leadingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.leadingAnchor],
        [contentView.trailingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.trailingAnchor],
        [contentView.bottomAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.bottomAnchor],
        [contentView.widthAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.widthAnchor],

        [_contentStack.topAnchor constraintEqualToAnchor:contentView.topAnchor constant:12.0],
        [_contentStack.leadingAnchor constraintEqualToAnchor:contentView.leadingAnchor constant:16.0],
        [_contentStack.trailingAnchor constraintEqualToAnchor:contentView.trailingAnchor constant:-16.0],
        [_contentStack.bottomAnchor constraintEqualToAnchor:contentView.bottomAnchor constant:-24.0],
    ]];

    [self buildPresetSection];
    [self buildShapeSection];
    [self buildColorSection];
    [self buildLogoSection];
    [self buildParameterSection];

    UIButton *applyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [applyButton setTitle:@"应用样式" forState:UIControlStateNormal];
    applyButton.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    [applyButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    applyButton.backgroundColor = [UIColor systemBlueColor];
    applyButton.layer.cornerRadius = 14.0;
    applyButton.layer.masksToBounds = YES;
    applyButton.translatesAutoresizingMaskIntoConstraints = NO;
    [applyButton.heightAnchor constraintEqualToConstant:48.0].active = YES;
    [applyButton addTarget:self action:@selector(applyTapped) forControlEvents:UIControlEventTouchUpInside];
    [_contentStack addArrangedSubview:applyButton];
}

- (UILabel *)makeGroupTitle:(NSString *)text {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    label.textColor = [UIColor labelColor];
    return label;
}

- (UILabel *)makeRowTitle:(NSString *)text {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = [UIFont systemFontOfSize:13.0];
    label.textColor = [UIColor secondaryLabelColor];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return label;
}

- (UIStackView *)makeRowWithTitle:(NSString *)title control:(UIView *)control {
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 10.0;
    UILabel *label = [self makeRowTitle:title];
    [label.widthAnchor constraintGreaterThanOrEqualToConstant:78.0].active = YES;
    [row addArrangedSubview:label];
    [row addArrangedSubview:control];
    return row;
}

- (UIView *)makeCardWithViews:(NSArray<UIView *> *)views {
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:views];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10.0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 14.0;
    card.layer.masksToBounds = YES;
    [card addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:12.0],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12.0],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12.0],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12.0],
    ]];
    return card;
}

- (UIView *)makeDivider {
    UIView *view = [[UIView alloc] init];
    view.translatesAutoresizingMaskIntoConstraints = NO;
    view.backgroundColor = [UIColor separatorColor];
    [view.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale].active = YES;
    return view;
}

- (UIStackView *)makeChoiceGrid:(NSArray<UIView *> *)choices columns:(NSInteger)columns {
    UIStackView *grid = [[UIStackView alloc] init];
    grid.axis = UILayoutConstraintAxisVertical;
    grid.spacing = 4.0;
    for (NSUInteger start = 0; start < choices.count; start += (NSUInteger)MAX(1, columns)) {
        UIStackView *row = [[UIStackView alloc] init];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.distribution = UIStackViewDistributionFillEqually;
        row.spacing = 4.0;
        for (NSInteger col = 0; col < columns; col++) {
            NSUInteger index = start + (NSUInteger)col;
            if (index < choices.count) {
                [row addArrangedSubview:choices[index]];
            } else {
                UIView *spacer = [[UIView alloc] init];
                [spacer.heightAnchor constraintEqualToConstant:52.0].active = YES;
                [row addArrangedSubview:spacer];
            }
        }
        [grid addArrangedSubview:row];
    }
    return grid;
}

- (void)buildPresetSection {
    UIScrollView *presetScroll = [[UIScrollView alloc] init];
    _presetScrollView = presetScroll;
    presetScroll.showsHorizontalScrollIndicator = NO;
    presetScroll.alwaysBounceHorizontal = YES;
    UIStackView *presetStack = [[UIStackView alloc] init];
    presetStack.axis = UILayoutConstraintAxisHorizontal;
    presetStack.alignment = UIStackViewAlignmentCenter;
    presetStack.spacing = 8.0;
    presetStack.translatesAutoresizingMaskIntoConstraints = NO;
    presetScroll.translatesAutoresizingMaskIntoConstraints = NO;
    [presetScroll addSubview:presetStack];
    [NSLayoutConstraint activateConstraints:@[
        [presetStack.topAnchor constraintEqualToAnchor:presetScroll.contentLayoutGuide.topAnchor constant:2.0],
        [presetStack.bottomAnchor constraintEqualToAnchor:presetScroll.contentLayoutGuide.bottomAnchor constant:-2.0],
        [presetStack.leadingAnchor constraintEqualToAnchor:presetScroll.contentLayoutGuide.leadingAnchor],
        [presetStack.trailingAnchor constraintEqualToAnchor:presetScroll.contentLayoutGuide.trailingAnchor],
        [presetStack.heightAnchor constraintEqualToAnchor:presetScroll.frameLayoutGuide.heightAnchor constant:-4.0],
        [presetScroll.heightAnchor constraintEqualToConstant:38.0],
    ]];
    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    NSArray<NSDictionary<NSString *, id> *> *defs = [self presetDefinitions];
    for (NSUInteger index = 0; index < defs.count; index++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        [button setTitle:(NSString *)defs[index][@"title"] forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        button.layer.cornerRadius = 16.0;
        button.layer.masksToBounds = YES;
        button.tag = (NSInteger)index;
        button.translatesAutoresizingMaskIntoConstraints = NO;
        [button.widthAnchor constraintGreaterThanOrEqualToConstant:54.0].active = YES;
        [button.heightAnchor constraintEqualToConstant:32.0].active = YES;
        button.accessibilityLabel = [NSString stringWithFormat:@"样式预设 %@", (NSString *)defs[index][@"title"]];
        [button addTarget:self action:@selector(presetTapped:) forControlEvents:UIControlEventTouchUpInside];
        [presetStack addArrangedSubview:button];
        [buttons addObject:button];
    }
    _presetButtons = [buttons copy];
    UIView *card = [self makeCardWithViews:@[[self makeGroupTitle:@"预设模板"], presetScroll]];
    [_contentStack addArrangedSubview:card];
}

- (void)buildShapeSection {
    NSArray<NSDictionary<NSString *, id> *> *moduleDefs = [self moduleShapeDefinitions];
    NSMutableArray<QCQRStyleChoiceView *> *moduleChoices = [NSMutableArray array];
    for (NSUInteger i = 0; i < moduleDefs.count; i++) {
        QCQRModuleShape shape = (QCQRModuleShape)[moduleDefs[i][@"shape"] integerValue];
        UIImage *icon = QCQRStyleIconImage(CGSizeMake(28.0, 28.0), ^(CGContextRef ctx, CGRect rect) {
            QCQRDrawModuleGlyph(ctx, rect, shape);
        });
        QCQRStyleChoiceView *choice = [[QCQRStyleChoiceView alloc] initWithTitle:moduleDefs[i][@"title"] image:icon];
        choice.tag = (NSInteger)i;
        [choice addTarget:self action:@selector(moduleChoiceTapped:) forControlEvents:UIControlEventTouchUpInside];
        [moduleChoices addObject:choice];
    }
    _moduleChoices = [moduleChoices copy];

    NSArray<NSDictionary<NSString *, id> *> *eyeDefs = [self eyeStyleDefinitions];
    NSMutableArray<QCQRStyleChoiceView *> *eyeChoices = [NSMutableArray array];
    for (NSUInteger i = 0; i < eyeDefs.count; i++) {
        QCQREyeShape frame = (QCQREyeShape)[eyeDefs[i][@"frame"] integerValue];
        QCQREyeShape ball = (QCQREyeShape)[eyeDefs[i][@"ball"] integerValue];
        UIImage *icon = QCQRStyleIconImage(CGSizeMake(28.0, 28.0), ^(CGContextRef ctx, CGRect rect) {
            QCQRDrawEyeGlyph(ctx, rect, frame, ball);
        });
        QCQRStyleChoiceView *choice = [[QCQRStyleChoiceView alloc] initWithTitle:eyeDefs[i][@"title"] image:icon];
        choice.tag = (NSInteger)i;
        [choice addTarget:self action:@selector(eyeChoiceTapped:) forControlEvents:UIControlEventTouchUpInside];
        [eyeChoices addObject:choice];
    }
    _eyeChoices = [eyeChoices copy];

    UILabel *moduleTitle = [self makeRowTitle:@"码点形状"];
    UILabel *eyeTitle = [self makeRowTitle:@"码眼形状"];
    UIView *card = [self makeCardWithViews:@[
        [self makeGroupTitle:@"码点与码眼形状"],
        moduleTitle,
        [self makeChoiceGrid:moduleChoices columns:7],
        eyeTitle,
        [self makeChoiceGrid:eyeChoices columns:7],
    ]];
    [_contentStack addArrangedSubview:card];
}

- (UIColorWell *)makeColorWellWithAccessibilityLabel:(NSString *)label action:(SEL)action {
    UIColorWell *well = [[UIColorWell alloc] init];
    well.supportsAlpha = NO;
    well.translatesAutoresizingMaskIntoConstraints = NO;
    [well.widthAnchor constraintEqualToConstant:32.0].active = YES;
    [well.heightAnchor constraintEqualToConstant:32.0].active = YES;
    well.accessibilityLabel = label;
    [well addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    return well;
}

- (UIStackView *)makeColorRowWithTitle:(NSString *)title
                                wells:(NSArray<UIColorWell *> *)wells
                              extras:(NSArray<UIView *> *)extras {
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 10.0;
    UILabel *label = [self makeRowTitle:title];
    [label.widthAnchor constraintGreaterThanOrEqualToConstant:78.0].active = YES;
    [row addArrangedSubview:label];
    for (UIView *view in wells) {
        [row addArrangedSubview:view];
    }
    for (UIView *view in extras) {
        [row addArrangedSubview:view];
    }
    return row;
}

- (void)buildColorSection {
    __weak typeof(self) weakSelf = self;
    _dotFillEditor = [[QCQRFillEditorView alloc] initWithTitle:@"码颜色"
                                                         fill:_style.dotFill
                                                  customImage:_foregroundImage
                                                     onChange:^(QCQRColorFill fill, UIImage * _Nullable customImage) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) { return; }
        strongSelf->_style.dotFill = fill;
        if (fill.mode == QCQRColorFillModeImage) {
            strongSelf->_foregroundImage = customImage;
        }
        [strongSelf markStyleCustomized];
        [strongSelf schedulePreview];
    }];
    _dotFillEditor.hostViewController = self;

    _backgroundFillEditor = [[QCQRFillEditorView alloc] initWithTitle:@"码背景色"
                                                                fill:_style.backgroundFill
                                                         customImage:_backgroundImage
                                                            onChange:^(QCQRColorFill fill, UIImage * _Nullable customImage) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) { return; }
        strongSelf->_style.backgroundFill = fill;
        if (fill.mode == QCQRColorFillModeImage) {
            strongSelf->_backgroundImage = customImage;
        }
        [strongSelf markStyleCustomized];
        [strongSelf schedulePreview];
    }];
    _backgroundFillEditor.hostViewController = self;

    _customEyeSwitch = [[UISwitch alloc] init];
    _customEyeSwitch.accessibilityLabel = @"自定义码眼颜色";
    [_customEyeSwitch addTarget:self action:@selector(customEyeSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    _eyeFrameWell = [self makeColorWellWithAccessibilityLabel:@"码外眼颜色" action:@selector(eyeFrameColorChanged:)];
    _eyeBallWell = [self makeColorWellWithAccessibilityLabel:@"码内眼颜色" action:@selector(eyeBallColorChanged:)];

    UIView *card = [self makeCardWithViews:@[
        [self makeGroupTitle:@"颜色与填充"],
        _dotFillEditor,
        [self makeDivider],
        _backgroundFillEditor,
        [self makeDivider],
        [self makeRowWithTitle:@"自定义码眼颜色" control:_customEyeSwitch],
        [self makeColorRowWithTitle:@"码外眼颜色" wells:@[_eyeFrameWell] extras:@[]],
        [self makeColorRowWithTitle:@"码内眼颜色" wells:@[_eyeBallWell] extras:@[]],
    ]];
    [_contentStack addArrangedSubview:card];
}

- (void)buildLogoSection {
    _logoSwitch = [[UISwitch alloc] init];
    _logoSwitch.accessibilityLabel = @"显示中心 Logo";
    [_logoSwitch addTarget:self action:@selector(logoSwitchChanged:) forControlEvents:UIControlEventValueChanged];

    _logoImageView = [[UIImageView alloc] init];
    _logoImageView.contentMode = UIViewContentModeScaleAspectFit;
    _logoImageView.backgroundColor = [UIColor tertiarySystemFillColor];
    _logoImageView.layer.cornerRadius = 10.0;
    _logoImageView.layer.masksToBounds = YES;
    _logoImageView.layer.borderWidth = 1.0;
    _logoImageView.layer.borderColor = [[UIColor separatorColor] colorWithAlphaComponent:0.55].CGColor;
    _logoImageView.translatesAutoresizingMaskIntoConstraints = NO;
    [_logoImageView.widthAnchor constraintEqualToConstant:48.0].active = YES;
    [_logoImageView.heightAnchor constraintEqualToConstant:48.0].active = YES;

    _logoSelectButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_logoSelectButton setTitle:@"选择 Logo" forState:UIControlStateNormal];
    _logoSelectButton.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    _logoSelectButton.backgroundColor = [UIColor secondarySystemFillColor];
    _logoSelectButton.layer.cornerRadius = 9.0;
    _logoSelectButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_logoSelectButton.heightAnchor constraintEqualToConstant:34.0].active = YES;
    [_logoSelectButton addTarget:self action:@selector(logoSelectTapped) forControlEvents:UIControlEventTouchUpInside];

    _logoDefaultButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_logoDefaultButton setTitle:@"默认 Logo" forState:UIControlStateNormal];
    _logoDefaultButton.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    _logoDefaultButton.backgroundColor = [UIColor secondarySystemFillColor];
    _logoDefaultButton.layer.cornerRadius = 9.0;
    _logoDefaultButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_logoDefaultButton.heightAnchor constraintEqualToConstant:34.0].active = YES;
    [_logoDefaultButton addTarget:self action:@selector(logoDefaultTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *logoButtonRow = [[UIStackView alloc] initWithArrangedSubviews:@[_logoSelectButton, _logoDefaultButton]];
    logoButtonRow.axis = UILayoutConstraintAxisHorizontal;
    logoButtonRow.spacing = 8.0;
    logoButtonRow.distribution = UIStackViewDistributionFillEqually;

    UIStackView *logoSummaryRow = [[UIStackView alloc] initWithArrangedSubviews:@[_logoImageView, logoButtonRow]];
    logoSummaryRow.axis = UILayoutConstraintAxisHorizontal;
    logoSummaryRow.alignment = UIStackViewAlignmentCenter;
    logoSummaryRow.spacing = 10.0;

    _logoShapeControl = [[UISegmentedControl alloc] initWithItems:@[@"原图", @"圆角", @"圆形"]];
    _logoShapeControl.accessibilityLabel = @"Logo 形状";
    [_logoShapeControl addTarget:self action:@selector(logoShapeChanged:) forControlEvents:UIControlEventValueChanged];

    _logoCornerRadiusValueLabel = [self makeValueLabel];
    _logoCornerRadiusSlider = [[UISlider alloc] init];
    _logoCornerRadiusSlider.minimumValue = 0.0f;
    _logoCornerRadiusSlider.maximumValue = 0.5f;
    _logoCornerRadiusSlider.accessibilityLabel = @"Logo 圆角";
    [_logoCornerRadiusSlider addTarget:self action:@selector(logoCornerRadiusChanged:) forControlEvents:UIControlEventValueChanged];

    _logoScaleValueLabel = [self makeValueLabel];
    _logoScaleSlider = [[UISlider alloc] init];
    _logoScaleSlider.minimumValue = 0.06f;
    _logoScaleSlider.maximumValue = 0.35f;
    _logoScaleSlider.accessibilityLabel = @"Logo 占比";
    [_logoScaleSlider addTarget:self action:@selector(logoScaleChanged:) forControlEvents:UIControlEventValueChanged];

    _logoPaddingValueLabel = [self makeValueLabel];
    _logoPaddingSlider = [[UISlider alloc] init];
    _logoPaddingSlider.minimumValue = 0.0f;
    _logoPaddingSlider.maximumValue = 0.25f;
    _logoPaddingSlider.accessibilityLabel = @"Logo 留白";
    [_logoPaddingSlider addTarget:self action:@selector(logoPaddingChanged:) forControlEvents:UIControlEventValueChanged];

    _logoBackgroundWell = [self makeColorWellWithAccessibilityLabel:@"Logo 底色" action:@selector(logoBackgroundChanged:)];

    UIView *card = [self makeCardWithViews:@[
        [self makeGroupTitle:@"中心 Logo"],
        [self makeRowWithTitle:@"显示 Logo" control:_logoSwitch],
        logoSummaryRow,
        [self makeRowWithTitle:@"Logo 形状" control:_logoShapeControl],
        [self makeColorRowWithTitle:@"圆角" wells:@[] extras:@[_logoCornerRadiusSlider, _logoCornerRadiusValueLabel]],
        [self makeColorRowWithTitle:@"占比" wells:@[] extras:@[_logoScaleSlider, _logoScaleValueLabel]],
        [self makeColorRowWithTitle:@"留白" wells:@[] extras:@[_logoPaddingSlider, _logoPaddingValueLabel]],
        [self makeColorRowWithTitle:@"Logo 底色" wells:@[_logoBackgroundWell] extras:@[]],
    ]];
    [_contentStack addArrangedSubview:card];
}

- (UILabel *)makeValueLabel {
    UILabel *label = [[UILabel alloc] init];
    label.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightRegular];
    label.textColor = [UIColor secondaryLabelColor];
    label.textAlignment = NSTextAlignmentRight;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [label.widthAnchor constraintEqualToConstant:50.0].active = YES;
    return label;
}

- (void)buildParameterSection {
    _quietZoneValueLabel = [self makeValueLabel];
    _quietZoneStepper = [[UIStepper alloc] init];
    _quietZoneStepper.minimumValue = 0.0;
    _quietZoneStepper.maximumValue = 32.0;
    _quietZoneStepper.stepValue = 1.0;
    _quietZoneStepper.accessibilityLabel = @"静区边距";
    [_quietZoneStepper addTarget:self action:@selector(quietZoneChanged:) forControlEvents:UIControlEventValueChanged];

    _versionValueLabel = [self makeValueLabel];
    _versionStepper = [[UIStepper alloc] init];
    _versionStepper.minimumValue = 0.0;
    _versionStepper.maximumValue = 40.0;
    _versionStepper.stepValue = 1.0;
    _versionStepper.accessibilityLabel = @"二维码版本";
    [_versionStepper addTarget:self action:@selector(versionChanged:) forControlEvents:UIControlEventValueChanged];

    UIView *card = [self makeCardWithViews:@[
        [self makeGroupTitle:@"二维码参数"],
        [self makeRowWithTitle:@"静区边距" control:[self makeValueStackWithLabel:_quietZoneValueLabel control:_quietZoneStepper]],
        [self makeRowWithTitle:@"版本" control:[self makeValueStackWithLabel:_versionValueLabel control:_versionStepper]],
    ]];
    [_contentStack addArrangedSubview:card];
}

- (UIStackView *)makeValueStackWithLabel:(UILabel *)label control:(UIView *)control {
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[label, control]];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 8.0;
    return stack;
}

#pragma mark - Control Sync

- (void)syncControlsFromStyle {
    NSArray<NSDictionary<NSString *, id> *> *moduleDefs = [self moduleShapeDefinitions];
    for (NSUInteger i = 0; i < _moduleChoices.count && i < moduleDefs.count; i++) {
        _moduleChoices[i].chosen = ((QCQRModuleShape)[moduleDefs[i][@"shape"] integerValue] == _style.moduleShape);
    }
    NSArray<NSDictionary<NSString *, id> *> *eyeDefs = [self eyeStyleDefinitions];
    for (NSUInteger i = 0; i < _eyeChoices.count && i < eyeDefs.count; i++) {
        QCQREyeShape frame = (QCQREyeShape)[eyeDefs[i][@"frame"] integerValue];
        QCQREyeShape ball = (QCQREyeShape)[eyeDefs[i][@"ball"] integerValue];
        _eyeChoices[i].chosen = (frame == _style.eyeFrameShape && ball == _style.eyeBallShape);
    }

    [_dotFillEditor configureWithFill:_style.dotFill customImage:_foregroundImage];
    [_backgroundFillEditor configureWithFill:_style.backgroundFill customImage:_backgroundImage];

    _customEyeSwitch.on = _style.customEyeColors;
    _eyeFrameWell.selectedColor = QCQRUIColorFromColor(_style.eyeFrameFill.startColor);
    _eyeBallWell.selectedColor = QCQRUIColorFromColor(_style.eyeBallFill.startColor);
    [self refreshColorControlsEnabledState];

    _logoSwitch.on = (_style.logoScale > 0.0);
    _logoScaleSlider.value = (float)(_style.logoScale > 0.0 ? _style.logoScale : _lastLogoScale);
    _logoPaddingSlider.value = (float)MIN(MAX(0.0, _style.logoPadding), 0.25);
    _logoCornerRadiusSlider.value = (float)MIN(MAX(0.0, _style.logoCornerRadius), 0.5);
    _logoShapeControl.selectedSegmentIndex = (NSInteger)_style.logoShape;
    _logoBackgroundWell.selectedColor = QCQRUIColorFromColor(_style.logoBackgroundColor);
    _logoImageView.image = [self resolvedLogoImage];
    [self refreshLogoValueLabels];
    [self refreshLogoControlsEnabledState];

    _quietZoneStepper.value = (double)_quietZone;
    _quietZoneValueLabel.text = [NSString stringWithFormat:@"%ld", (long)_quietZone];
    _versionStepper.value = (double)_version;
    _versionValueLabel.text = (_version == 0) ? @"自动" : [NSString stringWithFormat:@"版本 %ld", (long)_version];
}

- (void)refreshColorControlsEnabledState {
    BOOL customEye = _customEyeSwitch.isOn;
    _eyeFrameWell.enabled = customEye;
    _eyeFrameWell.alpha = customEye ? 1.0 : 0.35;
    _eyeBallWell.enabled = customEye;
    _eyeBallWell.alpha = customEye ? 1.0 : 0.35;
}

- (void)refreshLogoValueLabels {
    BOOL visible = (_style.logoScale > 0.0);
    _logoScaleValueLabel.text = visible ? [NSString stringWithFormat:@"%.0f%%", _style.logoScale * 100.0] : @"关闭";
    _logoPaddingValueLabel.text = [NSString stringWithFormat:@"%.0f%%", _style.logoPadding * 100.0];
    _logoCornerRadiusValueLabel.text = [NSString stringWithFormat:@"%.0f%%",
                                        MIN(MAX(0.0, _style.logoCornerRadius), 0.5) * 100.0];
}

- (void)refreshLogoControlsEnabledState {
    BOOL visible = _logoSwitch.isOn;
    BOOL rounded = (_style.logoShape == QCQRLogoShapeRounded);
    _logoScaleSlider.enabled = visible;
    _logoPaddingSlider.enabled = visible;
    _logoCornerRadiusSlider.enabled = visible && rounded;
    _logoShapeControl.enabled = visible;
    _logoBackgroundWell.enabled = visible;
    _logoSelectButton.enabled = visible;
    _logoDefaultButton.enabled = visible;
    CGFloat alpha = visible ? 1.0 : 0.4;
    CGFloat radiusAlpha = (visible && rounded) ? 1.0 : 0.4;
    _logoScaleSlider.alpha = alpha;
    _logoScaleValueLabel.alpha = alpha;
    _logoPaddingSlider.alpha = alpha;
    _logoPaddingValueLabel.alpha = alpha;
    _logoCornerRadiusSlider.alpha = radiusAlpha;
    _logoCornerRadiusValueLabel.alpha = radiusAlpha;
    _logoShapeControl.alpha = alpha;
    _logoBackgroundWell.alpha = alpha;
    _logoSelectButton.alpha = alpha;
    _logoDefaultButton.alpha = alpha;
    _logoImageView.alpha = visible ? 1.0 : 0.45;
}

- (void)refreshPresetSelection {
    NSArray<NSDictionary<NSString *, id> *> *defs = [self presetDefinitions];
    for (NSUInteger index = 0; index < _presetButtons.count && index < defs.count; index++) {
        UIButton *button = _presetButtons[index];
        NSString *key = (NSString *)defs[index][@"key"];
        BOOL selected = (_activePresetKey != nil && [key isEqualToString:_activePresetKey]);
        button.selected = selected;
        button.backgroundColor = selected ? [UIColor systemBlueColor] : [UIColor secondarySystemFillColor];
        [button setTitleColor:(selected ? [UIColor whiteColor] : [UIColor labelColor]) forState:UIControlStateNormal];
    }
}

- (void)markStyleCustomized {
    _legacyStyle = QCQRImageStyleClassic;
    _activePresetKey = nil;
    [self refreshPresetSelection];
}

/// 更换旧版花式样式使用的 Logo 图片时保留旧版预设选中态；可配置样式则视为自定义。
- (void)markLogoAssetChanged {
    if (_legacyStyle != QCQRImageStyleClassic) {
        [self refreshPresetSelection];
    } else {
        [self markStyleCustomized];
    }
}

#pragma mark - Preview

- (void)schedulePreview {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshPreviewNow) object:nil];
    [self performSelector:@selector(refreshPreviewNow) withObject:nil afterDelay:0.06];
}

- (void)refreshPreviewNow {
    if (_payload.length == 0) {
        _previewImageView.image = nil;
        _previewPlaceholderLabel.hidden = NO;
        _statusLabel.textColor = [UIColor secondaryLabelColor];
        _statusLabel.text = @"请输入编码内容后查看样式预览";
        return;
    }
    NSError *error = nil;
    UIImage *image = nil;
    if (_legacyStyle != QCQRImageStyleClassic) {
        image = QCDemoGenerateStyledQRImageWithPayload(_payload,
                                                       _baseOptions.errorCorrectionLevel,
                                                       360,
                                                       _baseOptions.maskPattern,
                                                       _baseOptions.boostErrorCorrection,
                                                       _legacyStyle,
                                                       [self resolvedLogoImage],
                                                       &error);
    } else {
        image = QCDemoGenerateConfiguredQRImageWithPayloadAndFillImages(_payload,
                                                                        _baseOptions.errorCorrectionLevel,
                                                                        360,
                                                                        _quietZone,
                                                                        _version,
                                                                        _baseOptions.maskPattern,
                                                                        _baseOptions.boostErrorCorrection,
                                                                        _style,
                                                                        [self resolvedLogoImage],
                                                                        _foregroundImage,
                                                                        _backgroundImage,
                                                                        &error);
    }
    if (image != nil) {
        _previewImageView.image = image;
        _previewPlaceholderLabel.hidden = YES;
        _statusLabel.textColor = [UIColor systemGreenColor];
        _statusLabel.text = [NSString stringWithFormat:@"实时预览 · %ld × %ld 像素", (long)image.size.width, (long)image.size.height];
    } else {
        _previewImageView.image = nil;
        _previewPlaceholderLabel.hidden = NO;
        _previewPlaceholderLabel.text = @"当前参数无法生成，请检查内容或版本";
        _statusLabel.textColor = [UIColor systemRedColor];
        _statusLabel.text = [NSString stringWithFormat:@"生成失败：%@", error.localizedDescription ?: @"未知错误"];
    }
}

#pragma mark - Actions

- (void)presetTapped:(UIButton *)sender {
    NSArray<NSDictionary<NSString *, id> *> *defs = [self presetDefinitions];
    if (sender.tag < 0 || (NSUInteger)sender.tag >= defs.count) { return; }
    NSDictionary<NSString *, id> *def = defs[(NSUInteger)sender.tag];
    NSString *key = (NSString *)def[@"key"];
    NSNumber *legacy = (NSNumber *)def[@"legacy"];
    _foregroundImage = nil;
    _backgroundImage = nil;
    _activePresetKey = key;
    if (legacy != nil) {
        _legacyStyle = (QCQRImageStyle)legacy.integerValue;
        _style = QCQRCodeStylePreset(@"classic");
    } else {
        _legacyStyle = QCQRImageStyleClassic;
        _style = QCQRCodeStylePreset(key);
    }
    _lastLogoScale = (_style.logoScale > 0.0) ? MIN(MAX(0.06, _style.logoScale), 0.35) : _lastLogoScale;
    [self syncControlsFromStyle];
    [self refreshPresetSelection];
    [self scrollPresetButtonToCenter:sender animated:YES];
    [self refreshPreviewNow];
}

/// 点击预设模板后将对应按钮平滑滚动到可视区域中间，避免右侧预设被裁切看不见。
- (void)scrollPresetButtonToCenter:(UIButton *)button animated:(BOOL)animated {
    UIScrollView *scroll = _presetScrollView;
    if (scroll == nil || button == nil) {
        return;
    }
    [scroll layoutIfNeeded];
    CGFloat viewWidth = CGRectGetWidth(scroll.bounds);
    if (viewWidth <= 0.0) {
        return;
    }
    CGRect rect = [button convertRect:button.bounds toView:scroll];
    CGFloat maxOffsetX = MAX(0.0, scroll.contentSize.width - viewWidth);
    CGFloat targetX = CGRectGetMidX(rect) - viewWidth / 2.0;
    targetX = MIN(MAX(0.0, targetX), maxOffsetX);
    [scroll setContentOffset:CGPointMake(targetX, scroll.contentOffset.y) animated:animated];
}

- (void)moduleChoiceTapped:(QCQRStyleChoiceView *)sender {
    NSArray<NSDictionary<NSString *, id> *> *defs = [self moduleShapeDefinitions];
    if (sender.tag < 0 || (NSUInteger)sender.tag >= defs.count) { return; }
    _style.moduleShape = (QCQRModuleShape)[defs[(NSUInteger)sender.tag][@"shape"] integerValue];
    for (QCQRStyleChoiceView *choice in _moduleChoices) {
        choice.chosen = (choice == sender);
    }
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)eyeChoiceTapped:(QCQRStyleChoiceView *)sender {
    NSArray<NSDictionary<NSString *, id> *> *defs = [self eyeStyleDefinitions];
    if (sender.tag < 0 || (NSUInteger)sender.tag >= defs.count) { return; }
    _style.eyeFrameShape = (QCQREyeShape)[defs[(NSUInteger)sender.tag][@"frame"] integerValue];
    _style.eyeBallShape = (QCQREyeShape)[defs[(NSUInteger)sender.tag][@"ball"] integerValue];
    for (QCQRStyleChoiceView *choice in _eyeChoices) {
        choice.chosen = (choice == sender);
    }
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)customEyeSwitchChanged:(UISwitch *)sender {
    if (sender.isOn && !_style.customEyeColors) {
        QCQRColor color = _style.dotFill.startColor;
        _style.eyeFrameFill = QCQRColorFillSolid(color);
        _style.eyeBallFill = QCQRColorFillSolid(color);
        _eyeFrameWell.selectedColor = QCQRUIColorFromColor(color);
        _eyeBallWell.selectedColor = QCQRUIColorFromColor(color);
    }
    _style.customEyeColors = sender.isOn;
    [self refreshColorControlsEnabledState];
    [self markStyleCustomized];
    [self refreshPreviewNow];
}

- (void)eyeFrameColorChanged:(UIColorWell *)sender {
    _style.eyeFrameFill = QCQRColorFillSolid(QCQRColorFromUIColor(sender.selectedColor));
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)eyeBallColorChanged:(UIColorWell *)sender {
    _style.eyeBallFill = QCQRColorFillSolid(QCQRColorFromUIColor(sender.selectedColor));
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)logoSwitchChanged:(UISwitch *)sender {
    if (sender.isOn) {
        _style.logoScale = MIN(MAX(0.06, _lastLogoScale), 0.35);
    } else {
        if (_style.logoScale > 0.0) { _lastLogoScale = _style.logoScale; }
        _style.logoScale = 0.0;
    }
    [self refreshLogoValueLabels];
    [self refreshLogoControlsEnabledState];
    [self markStyleCustomized];
    [self refreshPreviewNow];
}

- (void)logoSelectTapped {
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)logoDefaultTapped {
    _logoImage = nil;
    _logoImageView.image = [self resolvedLogoImage];
    [self markLogoAssetChanged];
    [self refreshPreviewNow];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    // 该代理只用于 Logo；自定义填充图的 PHPicker 由 QCQRFillEditorView 自行处理。
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *first = results.firstObject;
    if (!first) { return; }
    NSItemProvider *provider = first.itemProvider;
    if (![provider canLoadObjectOfClass:[UIImage class]]) { return; }
    __weak typeof(self) weakSelf = self;
    [provider loadObjectOfClass:[UIImage class] completionHandler:^(__kindof id<NSItemProviderReading> _Nullable object,
                                                                    NSError * _Nullable error) {
        (void)error;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || ![object isKindOfClass:[UIImage class]]) { return; }
            strongSelf->_logoImage = (UIImage *)object;
            strongSelf->_logoImageView.image = [strongSelf resolvedLogoImage];
            if (strongSelf->_legacyStyle == QCQRImageStyleClassic && strongSelf->_style.logoScale <= 0.0) {
                strongSelf->_style.logoScale = MIN(MAX(0.06, strongSelf->_lastLogoScale), 0.35);
                [strongSelf syncControlsFromStyle];
            }
            [strongSelf markLogoAssetChanged];
            [strongSelf refreshPreviewNow];
        });
    }];
}

- (void)logoShapeChanged:(UISegmentedControl *)sender {
    if (sender.selectedSegmentIndex < QCQRLogoShapeOriginal || sender.selectedSegmentIndex > QCQRLogoShapeCircle) {
        return;
    }
    _style.logoShape = (QCQRLogoShape)sender.selectedSegmentIndex;
    [self refreshLogoControlsEnabledState];
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)logoCornerRadiusChanged:(UISlider *)sender {
    CGFloat radius = round(sender.value * 100.0) / 100.0;
    _style.logoCornerRadius = MIN(MAX(0.0, radius), 0.5);
    [self refreshLogoValueLabels];
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)logoScaleChanged:(UISlider *)sender {
    CGFloat scale = round(sender.value * 100.0) / 100.0;
    _style.logoScale = MIN(MAX(0.06, scale), 0.35);
    _lastLogoScale = _style.logoScale;
    [self refreshLogoValueLabels];
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)logoPaddingChanged:(UISlider *)sender {
    CGFloat padding = round(sender.value * 100.0) / 100.0;
    _style.logoPadding = MIN(MAX(0.0, padding), 0.25);
    [self refreshLogoValueLabels];
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)logoBackgroundChanged:(UIColorWell *)sender {
    _style.logoBackgroundColor = QCQRColorFromUIColor(sender.selectedColor);
    [self markStyleCustomized];
    [self schedulePreview];
}

- (void)quietZoneChanged:(UIStepper *)sender {
    _quietZone = (NSInteger)llround(sender.value);
    _quietZoneValueLabel.text = [NSString stringWithFormat:@"%ld", (long)_quietZone];
    [self refreshPreviewNow];
}

- (void)versionChanged:(UIStepper *)sender {
    _version = (NSInteger)llround(sender.value);
    _versionValueLabel.text = (_version == 0) ? @"自动" : [NSString stringWithFormat:@"版本 %ld", (long)_version];
    [self refreshPreviewNow];
}

- (void)cancelTapped {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshPreviewNow) object:nil];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)applyTapped {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshPreviewNow) object:nil];
    if (_applyHandler != nil) {
        _applyHandler(_style, _legacyStyle, _logoImage, _foregroundImage, _backgroundImage, _quietZone, _version);
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end
