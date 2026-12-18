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
│       ├── QcoreScanKit.h              # 公共伞形头
│       ├── Core/                       # 核心引擎（与扫描 UI 解耦）
│       │   ├── Geom/
│       │   ├── ImageProc/
│       │   ├── Decoder/
│       │   ├── Detector/
│       │   └── Public/                 # QCore.h / QCQR.h
│       └── Scanner/                    # 标准扫描页面
│           ├── QCScannerViewController.h/.m
│           └── QCScannerOverlayView.h/.m
│   └── Assets/                         # Pod 图片资源（打进 QcoreScanKit.bundle）
│       ├── light_off.png
│       ├── light_on.png
│       └── scankit_album.png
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
- `showsTorchButton` / `showsAlbumButton`：控制手电筒与相册入口。
- `qrOptions`：`QCQROptions` 检测选项（默认单码优先）。
- `titleText` / `hintText`：标题与提示文案。
- `scanAreaMaxSide` / `scanAreaHorizontalInset`：取景框尺寸与左右边距。
- `accentColor`：取景框四角、扫描线与按钮强调色。
- `startScanning` / `stopScanning` / `resumeScanning` / `closeScanner`：生命周期控制。

## 资源与图片说明

- `QcoreScanKit/Assets` 下的 `light_off.png`、`light_on.png`、`scankit_album.png` 由 `QcoreScanKit.podspec` 的 `resource_bundles` 打包为独立资源包 `QcoreScanKit.bundle`，避免与宿主工程同名图片冲突。
- 扫描页面通过 `+[NSBundle bundleForClass:]` 定位并读取 `QcoreScanKit.bundle` 中的图片；若宿主以其他方式集成（如直接把源码与资源拖入工程）导致资源包缺失，则自动回退到系统 SF Symbols，不会出现空白按钮或崩溃。
- 关闭按钮使用 SF Symbols；半透明遮罩、四角取景框、扫描线全部由 `CoreGraphics` / `CAShapeLayer` 绘制。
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
