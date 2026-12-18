//
//  SceneDelegate.h
//  QcoreScanKitDemo
//
//  示例 Demo 场景代理声明。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 示例工程 Scene 入口：纯代码创建窗口与根控制器。
@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>

/// 应用主窗口。
@property (nonatomic, strong, nullable) UIWindow *window;

@end

NS_ASSUME_NONNULL_END
