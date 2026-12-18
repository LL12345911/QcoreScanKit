# QcoreScanKit

纯 Objective-C 的二维码检测/解码引擎与标准 iOS 扫描页面，核心由 Go 版 qcore 等价迁移而来，依赖 Foundation、CoreGraphics、ImageIO 与 AVFoundation，无第三方依赖。

## Pod 库结构

采用标准 CocoaPods 库目录：

```text
QcoreScanKit/
├── QcoreScanKit.podspec
├── LICENSE
├── README.md
├── QcoreScanKit/
│   ├── Classes/
│   │   ├── QcoreScanKit.h              # 公共伞形头
│   │   ├── Core/                       # 核心引擎（与扫描 UI 解耦）
│   │   │   ├── Geom/
│   │   │   ├── ImageProc/
│   │   │   ├── Decoder/
│   │   │   ├── Detector/
│   │   │   └── Public/                 # QCore.h / QCQR.h
│   │   └── Scanner/                    # 标准扫描页面
│   │       ├── QCScannerViewController.h/.m
│   │       ├── QCScannerOverlayView.h/.m
│   │       └── QCScannerResource.h/.m
│   └── Assets/                         # Pod 图片资源（打进 QcoreScanKit.bundle）
│       ├── light_off.png
│       ├── light_on.png
│       └── scankit_album.png
├── Example/                            # 示例 Demo（不编入 Pod）
│   ├── Podfile                         # pod 'QcoreScanKit', :path => '../'
│   └── QcoreScanKitDemo/               # Demo 源码与 Info.plist
├── Tests/                              # 仓库自测（不编入 Pod）
├── CLI/ Bench/ Scripts/                # 仓库工具（不编入 Pod）
└── QcoreScanKit.xcodeproj
```

Pod 包含 `QcoreScanKit/Classes` 下的源码与 `QcoreScanKit/Assets` 下的图片资源；资源通过 `resource_bundles` 打包为独立的 `QcoreScanKit.bundle`，不依赖 xib / storyboard。

## 接入方式

### 本地路径 Pod

在宿主工程 `Podfile` 中：

```ruby
platform :ios, '15.0'

target 'YourApp' do
  pod 'QcoreScanKit', :path => '../QcoreScanKit'
end
```

### Git / 私有源 Pod

将仓库推送到你的 Git 地址，并把 `QcoreScanKit.podspec` 中的 `homepage` / `source` 替换为实际地址后：

```ruby
pod 'QcoreScanKit', :git => 'https://your.git.server/QcoreScanKit.git', :tag => '1.0.0'
```

执行：

```bash
pod install
```

然后打开 `.xcworkspace` 构建。

> 宿主工程 `Info.plist` 必须配置相机权限说明：`NSCameraUsageDescription`，例如“用于扫描二维码”。
> 相册选图使用 `PHPickerViewController`，无需配置相册权限。

## 示例 Demo

`Example/` 提供示例工程 `QcoreScanKitDemo.xcodeproj`，包含两个 target：

- `QcoreScanKitDemo`：标准 CocoaPods 示例 target。进入 `Example` 目录执行 `pod install`，打开生成的 `QcoreScanKitDemo.xcworkspace` 运行，Pod 来源为 `pod 'QcoreScanKit', :path => '../'`。
- `QcoreScanKitStandaloneDemo`：不依赖 CocoaPods 的直接源码 target，可立即在模拟器运行。它只引用 `QcoreScanKit/Classes` 下的全部 `.m` 文件（包含仅内部使用的无 `.h` 实现文件）与 `QcoreScanKit/Assets` 下的图片，并在构建阶段复制到独立的 `QcoreScanKit.bundle`。

> 示例中的图片资源统一存放在 `QcoreScanKit/Assets/`，Example 目录不重复保存图片副本。重新执行 `python3 Scripts/generate_demo_xcodeproj.py` 会重新生成示例工程；若已执行过 `pod install`，需重新执行 `pod install`。

Demo 首页演示了：

- 分别以模态方式与 `UINavigationController` push 方式打开 `QCScannerViewController` 标准扫描页（支持连续扫描开关）。
- 调用 `QCQRDecode` 识别 CoreImage 生成的内置示例二维码。
- 通过 `completion` 回调接收扫描结果，单次扫描结束后按进入方式自动 dismiss 或 pop。

## 扫描页面使用

```objc
#import <QcoreScanKit/QcoreScanKit.h>

QCScannerViewController *scanner = [[QCScannerViewController alloc] init];
scanner.titleText = @"扫描二维码";
scanner.hintText = @"将二维码放入框内，即可自动扫描";
scanner.continuousScan = NO; // 设为 YES 可连续扫描
scanner.completion = ^(QCQRResult * _Nullable result) {
    if (result) {
        NSLog(@"QR: %@", result.text);
    }
};
scanner.modalPresentationStyle = UIModalPresentationFullScreen;
[self presentViewController:scanner animated:YES completion:nil];
```

也支持直接 push 到现有导航栈：

```objc
[self.navigationController pushViewController:scanner animated:YES];
```

两种进入方式说明：

- **模态 present**：点击返回按钮或调用 `closeScanner` 时自动 dismiss 当前扫描页。
- **导航栈 push**：进入扫描页时自动隐藏并保存导航栏状态，离开时恢复；点击返回按钮或调用 `closeScanner` 时自动 `popViewControllerAnimated:`。
- 自定义 `backButtonTapHandler` 时不再自动 dismiss / pop，需要在回调中自行调用 `closeScanner` 或执行自定义跳转。

也可以通过代理获取回调：

```objc
@interface ViewController () <QCScannerViewControllerDelegate>
@end

- (void)scannerViewController:(QCScannerViewController *)scannerController
           didRecognizeResult:(QCQRResult *)result {
    // 主线程回调
}

- (void)scannerViewControllerDidCancel:(QCScannerViewController *)scannerController {
    // 用户点击关闭
}
```

### 可配置项

- `continuousScan` / `continuousScanInterval`：连续扫描及结果间隔（默认 1.5 秒）。
- `showsBackButton` / `showsTorchButton` / `showsAlbumButton`：控制返回、手电筒与相册入口。
- `backButtonImage` / `backButtonTitle` / `backButtonAccessibilityLabel`：自定义返回按钮图标与标题；默认使用资源包 `scankit_back` 返回箭头，设置标题后与图片组合显示，按钮宽度随内容自适应。
- `backButtonTapHandler`：自定义返回按钮点击行为；设置后替换默认 `closeScanner`，需在回调中自行关闭页面。
- `torchButtonImage` / `torchButtonOnImage` / `torchButtonTitle`、`albumButtonImage` / `albumButtonTitle`：自定义手电筒与相册按钮图标、下方标题（标题设为空字符串可隐藏）。
- `buttonBackgroundColor` / `buttonTintColor`：统一设置顶部返回按钮与底部圆形按钮的背景色、图标与文字颜色。
- `qrOptions`：`QCQROptions` 检测选项（默认单码优先）。
- `titleText` / `hintText`：标题与提示文案。
- `scanAreaMaxSide` / `scanAreaHorizontalInset`：取景框尺寸与左右边距。
- `accentColor`：取景框四角、扫描线与设置按钮强调色。
- `startScanning` / `stopScanning` / `resumeScanning` / `closeScanner`：生命周期控制。

顶部返回按钮、标题、取景框、提示文案、底部按钮、消息面板与 Toast 均基于 `view.safeAreaInsets` 进行 Frame 手动布局：自动避开刘海 / 灵动岛 / Home Indicator 与横屏左右安全区，底部按钮间距和按钮标题宽度会随可用宽度收缩。

## 资源与图片说明

- `QcoreScanKit/Assets` 下的 `scankit_back.png`、`light_off.png`、`light_on.png`、`scankit_album.png` 由 `QcoreScanKit.podspec` 的 `resource_bundles` 打包为独立资源包 `QcoreScanKit.bundle`，避免与宿主工程同名图片冲突。
- 图片加载已从 `QCScannerViewController` 抽离到 `QCScannerResource.h/.m`；通过 `NSBundle (QCScannerResource)` 分类定位资源包：`+[NSBundle bundleForClass:]` 查找 `QcoreScanKit.bundle`，找不到时兼容主 bundle。
- 图标通过 `UIImage (QCScannerResource)` 分类读取：先按 `name@2x.png` / `name@3x.png` / `name.png` 在资源包内查找并用 `imageWithContentsOfFile:` 加载，找不到时再回退 `[UIImage imageNamed:name]` 兼容宿主同名图片覆盖；同时提供 `qc_scannerSymbolNamed:pointSize:` 与 `qc_scannerFittedImage:maxSize:`。
- 资源包缺失或图片读取失败时自动回退系统 SF Symbols，不会出现空白按钮或崩溃。
- 返回按钮默认读取资源包 `scankit_back.png` 返回箭头（支持自定义图片与标题）；半透明遮罩、四角取景框、扫描线全部由 `CoreGraphics` / `CAShapeLayer` 绘制。
- 页面采用 Frame 手动布局，不依赖 xib / storyboard。
- 宿主如果没有相机或相机权限被拒绝，页面会展示权限引导，并保留相册选图入口。

## 核心 API

核心检测/解码入口位于 `QCore.h` / `QCQR.h`：

```objc
NSError *error = nil;
QCQRResult *result = QCQRDecode(cgImage, NULL, &error);
if (result) {
    NSLog(@"%@", result.text);
}
```
