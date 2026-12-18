//
//  QCScannerResource.m
//  QcoreScanKit
//

#import "QCScannerResource.h"

/// 用于通过 bundleForClass: 定位当前 Pod / Framework 所在 bundle 的锚点类。
@interface QCScannerResourceAnchor : NSObject
@end

@implementation QCScannerResourceAnchor
@end

@implementation NSBundle (QCScannerResource)

+ (NSBundle *)qc_scannerResourceBundle {
#ifdef SWIFT_PACKAGE
    NSBundle *bundle = SWIFTPM_MODULE_BUNDLE;
#else
    NSBundle *bundle = [NSBundle bundleForClass:[QCScannerResourceAnchor class]];
#endif
    NSURL *url = [bundle URLForResource:@"QcoreScanKit" withExtension:@"bundle"];
    if (!url) {
        // 动态 framework 场景下资源包也可能由宿主拷贝到主 bundle。
        url = [[NSBundle mainBundle] URLForResource:@"QcoreScanKit" withExtension:@"bundle"];
    }
    if (url) {
        bundle = [NSBundle bundleWithURL:url];
    }
    return bundle;
}

@end

@implementation UIImage (QCScannerResource)

+ (UIImage * _Nullable)qc_scannerImageNamed:(NSString *)name {
    if (name.length == 0) {
        return nil;
    }
    NSBundle *imageBundle = [NSBundle qc_scannerResourceBundle];
    NSString *imagePath = [imageBundle pathForResource:[name stringByAppendingString:@"@2x"] ofType:@"png"];
    if (!imagePath) {
        imagePath = [imageBundle pathForResource:[name stringByAppendingString:@"@3x"] ofType:@"png"];
    }
    if (!imagePath) {
        imagePath = [imageBundle pathForResource:name ofType:@"png"];
    }
    UIImage *image = imagePath ? [UIImage imageWithContentsOfFile:imagePath] : nil;
    if (!image) {
        // 兼容业务方自己设置图片的方式（宿主同名图片覆盖）。
        image = [UIImage imageNamed:name];
    }
    return image;
}

+ (UIImage * _Nullable)qc_scannerSymbolNamed:(NSString *)name pointSize:(CGFloat)pointSize {
    if (name.length == 0) {
        return nil;
    }
    UIImageSymbolConfiguration *configuration =
        [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:UIImageSymbolWeightMedium];
    return [UIImage systemImageNamed:name withConfiguration:configuration];
}

+ (UIImage * _Nullable)qc_scannerFittedImage:(UIImage *)image maxSize:(CGSize)maxSize {
    if (!image || image.size.width <= 0.0 || image.size.height <= 0.0) {
        return nil;
    }
    CGFloat scale = MIN(maxSize.width / image.size.width, maxSize.height / image.size.height);
    if (scale >= 1.0) {
        return image;
    }
    CGSize drawSize = CGSizeMake(round(image.size.width * scale), round(image.size.height * scale));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:drawSize format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
        (void)context;
        [image drawInRect:CGRectMake(0.0, 0.0, drawSize.width, drawSize.height)];
    }];
}

@end
