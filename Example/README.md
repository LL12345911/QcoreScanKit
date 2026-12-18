# QcoreScanKitDemo

## 标准 CocoaPods 方式

```bash
cd Example
pod install
open QcoreScanKitDemo.xcworkspace
```

在 Xcode 中选择 `QcoreScanKitDemo` scheme 运行。`Podfile` 使用本地路径：

```ruby
pod 'QcoreScanKit', :path => '../'
```

图片资源位于仓库的 `QcoreScanKit/Assets/`，由 Pod 的 `resource_bundles` 打包为 `QcoreScanKit.bundle`。

## 无 CocoaPods 直接运行

直接打开 `QcoreScanKitDemo.xcodeproj`，选择 `QcoreScanKitStandaloneDemo` scheme 运行。
该 target 直接编译 `QcoreScanKit/Classes` 下的全部 `.m` 实现，并在构建阶段从 `QcoreScanKit/Assets` 复制图片到 App 内的 `QcoreScanKit.bundle`，不会在 Example 目录保留图片副本。

重新生成示例工程：

```bash
python3 Scripts/generate_demo_xcodeproj.py
```
