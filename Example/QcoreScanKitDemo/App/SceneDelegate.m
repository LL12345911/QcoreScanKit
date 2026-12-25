//
//  SceneDelegate.m
//  QcoreScanKitDemo
//
//  示例 Demo 场景代理实现。
//

#import "SceneDelegate.h"
#import "ViewController.h"

@implementation SceneDelegate

/// 统一配置 Demo 所有系统导航栏的固定不透明外观：滚动内容时导航栏保持可见，背景不随滚动透明变化。
- (void)configureFixedNavigationBarAppearance {
    UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
    [appearance configureWithOpaqueBackground];
    appearance.backgroundColor = [UIColor systemGroupedBackgroundColor];
    appearance.shadowColor = [UIColor separatorColor];
    appearance.titleTextAttributes = @{NSForegroundColorAttributeName: [UIColor labelColor]};
    UINavigationBar *navigationBar = [UINavigationBar appearance];
    navigationBar.standardAppearance = appearance;
    navigationBar.scrollEdgeAppearance = appearance;
    navigationBar.compactAppearance = appearance;
    if (@available(iOS 15.0, *)) {
        navigationBar.compactScrollEdgeAppearance = appearance;
    }
    navigationBar.tintColor = [UIColor systemBlueColor];
}

/// 配置窗口并设置应用根视图控制器。
/// @param scene 参数 scene，用于控制当前方法的处理逻辑。
/// @param session 参数 session，用于控制当前方法的处理逻辑。
/// @param connectionOptions 参数 connectionOptions，用于控制当前方法的处理逻辑。
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) {
        return;
    }
    UIWindowScene *windowScene = (UIWindowScene *)scene;
    self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
    ViewController *rootViewController = [[ViewController alloc] init];
    UINavigationController *navigationController =
        [[UINavigationController alloc] initWithRootViewController:rootViewController];
    [self configureFixedNavigationBarAppearance];
    navigationController.hidesBarsOnSwipe = NO;
    navigationController.hidesBarsOnTap = NO;
    self.window.rootViewController = navigationController;
    [self.window makeKeyAndVisible];
}

@end
