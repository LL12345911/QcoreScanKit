//
//  AppDelegate.h
//  QcoreScanKitDemo
//
//  示例 Demo 应用代理声明。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 示例工程入口：纯代码创建 UIWindow 与导航控制器，不使用 storyboard。
@interface AppDelegate : UIResponder <UIApplicationDelegate>

/// 应用主窗口。
@property (nonatomic, strong) UIWindow *window;

@end

NS_ASSUME_NONNULL_END
