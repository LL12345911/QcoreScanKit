//
//  SceneDelegate.m
//  QcoreScanKitDemo
//
//  示例 Demo 场景代理实现。
//

#import "SceneDelegate.h"
#import "ViewController.h"

@implementation SceneDelegate

/// 配置窗口并设置应用根视图控制器。
/// @param scene 参数 scene，用于控制当前方法的处理逻辑。
/// @param session 参数 session，用于控制当前方法的处理逻辑。
/// @param connectionOptions 参数 connectionOptions，用于控制当前方法的处理逻辑。
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    (void)session;
    (void)connectionOptions;
    if (![scene isKindOfClass:[UIWindowScene class]]) {
        return;
    }
    UIWindowScene *windowScene = (UIWindowScene *)scene;
    self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
    ViewController *rootViewController = [[ViewController alloc] init];
    UINavigationController *navigationController =
        [[UINavigationController alloc] initWithRootViewController:rootViewController];
    self.window.rootViewController = navigationController;
    [self.window makeKeyAndVisible];
}

@end
