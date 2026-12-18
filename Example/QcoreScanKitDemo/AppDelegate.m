//
//  AppDelegate.m
//  QcoreScanKitDemo
//
//  示例 Demo 应用代理实现。
//

#import "AppDelegate.h"
#import "SceneDelegate.h"

@implementation AppDelegate

/// 处理应用生命周期与场景会话配置回调。
/// @param application 参数 application，用于控制当前方法的处理逻辑。
/// @param launchOptions 参数 launchOptions，用于控制当前方法的处理逻辑。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary<UIApplicationLaunchOptionsKey, id> *)launchOptions {
    (void)application;
    (void)launchOptions;
    return YES;
}

/// 处理应用生命周期与场景会话配置回调。
/// @param application 参数 application，用于控制当前方法的处理逻辑。
/// @param connectingSceneSession 参数 connectingSceneSession，用于控制当前方法的处理逻辑。
/// @param options 配置选项。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession options:(UISceneConnectionOptions *)options {
    (void)application;
    (void)options;
    UISceneConfiguration *configuration =
        [[UISceneConfiguration alloc] initWithName:@"Default Configuration"
                                      sessionRole:connectingSceneSession.role];
    configuration.delegateClass = [SceneDelegate class];
    return configuration;
}

@end
