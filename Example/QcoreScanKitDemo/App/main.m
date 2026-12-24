//
//  main.m
//  QcoreScanKitDemo
//
//  示例 Demo 应用入口。
//

#import <UIKit/UIKit.h>
#import "AppDelegate.h"

/// main：示例工程页面逻辑处理。
/// @param argc 参数 argc，用于控制当前方法的处理逻辑。
/// @param argv 参数 argv，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
int main(int argc, char *argv[]) {
    NSString *appDelegateClassName = NSStringFromClass([AppDelegate class]);
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, appDelegateClassName);
    }
}
