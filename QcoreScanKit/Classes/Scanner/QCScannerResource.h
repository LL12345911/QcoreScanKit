//
//  QCScannerResource.h
//  QcoreScanKit
//
//  扫描页面内部资源定位与图片加载：
//  - NSBundle 分类定位独立资源包 QcoreScanKit.bundle；
//  - UIImage 分类按 @2x / @3x / 原图读取，并支持 SF Symbols 与尺寸适配回退。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 资源包定位：优先使用类所在 bundle 中的 QcoreScanKit.bundle，兼容主 bundle。
@interface NSBundle (QCScannerResource)

/// 返回 QcoreScanKit 资源包；找不到独立 bundle 时返回类所在 bundle。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
+ (NSBundle *)qc_scannerResourceBundle;

@end

/// 扫描页面图片加载工具。
@interface UIImage (QCScannerResource)

/// 从资源包加载图片：依次尝试 name@2x.png、name@3x.png、name.png，
/// 读取失败时回退宿主 [UIImage imageNamed:name]。
/// @param name 名称。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
+ (UIImage * _Nullable)qc_scannerImageNamed:(NSString *)name;

/// 加载系统 SF Symbol 并按指定字号配置。
/// @param name 名称。
/// @param pointSize 尺寸参数 pointSize。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
+ (UIImage * _Nullable)qc_scannerSymbolNamed:(NSString *)name pointSize:(CGFloat)pointSize;

/// 将图片等比缩放到不超过 maxSize 的尺寸；无需缩放时返回原图。
/// @param image 输入图像。
/// @param maxSize 尺寸参数 maxSize。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
+ (UIImage * _Nullable)qc_scannerFittedImage:(UIImage *)image maxSize:(CGSize)maxSize;

@end

NS_ASSUME_NONNULL_END
