# QcoreScanKit

纯 Objective-C 的二维码/一维码图片编解码引擎与标准 iOS 扫描页面：支持从图片解码二维码、按文本生成 QR Code / 一维码 / PDF417 / Data Matrix / Aztec 图片，并提供与 QR 核心解耦的一维码模块（EAN-13 / UPC-A / Code 128 / Code 39 / ITF / Codabar）与二维码模块（PDF417 / Data Matrix / Aztec，基于系统 Vision 解码、CoreImage 与内置 ECC 200 生成）。QR 核心由 Go 版 qcore 等价迁移而来，依赖 Foundation、CoreGraphics、ImageIO 与 AVFoundation，无第三方依赖。

> **Android（Kotlin）版本**：见 [QcoreScanKit-Kotlin](https://github.com/LL12345911/QcoreScanKit-Kotlin.git)，与本仓库对应 Android 平台的实现。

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
│   │   │   ├── Decoder/                # QR 解码：入口 QCDecoder.m，内部子模块为单文件 header-only .h
│   │   │   ├── Detector/               # QR 检测：入口 QCDetector.m，内部子模块为单文件 header-only .h
│   │   │   ├── Encoder/                # QR 编码内部实现（header-only .h，由 QCQR.m 包含）
│   │   │   ├── OneD/                   # 一维码独立模块（header-only C + QC1D.m）
│   │   │   ├── TwoD/                   # 二维码独立模块（PDF417 / Data Matrix / Aztec，Vision 识别 + ZXing 风格 Data Matrix 几何校正兜底；QC2DEncode.h 为内部 header-only 生成实现）
│   │   │   ├── MaxiCode/               # 可选模块：MaxiCode 编解码（默认不参与热路径）
│   │   │   ├── Watermark/              # 可选模块：隐藏式 DCT 数字水印生成/提取
│   │   │   └── Public/                 # QCore.h / QCQR.h / QCQRCodec.h
│   │   └── Scanner/                    # 标准扫描页面（含 MaxiCode / 水印可选独立页面）
│   │       ├── QCScannerViewController.h/.m
│   │       ├── QCScannerOverlayView.h/.m
│   │       ├── QCScannerResource.h/.m
│   │       └── UIImage+QCQRCode.h/.m   # UIImage 编解码便捷分类
│   ├── Assets/                         # Pod 图片资源（打进 QcoreScanKit.bundle）
│   │   ├── scankit_back.png
│   │   ├── light_off.png
│   │   ├── light_on.png
│   │   └── scankit_album.png
│   └── PrivacyInfo.xcprivacy           # Apple 隐私清单（与图片一起打进 QcoreScanKit.bundle）
├── Example/                            # 示例 Demo（不编入 Pod）
│   ├── Podfile                         # pod 'QcoreScanKit', :path => '../'
│   └── QcoreScanKitDemo/               # Demo 源码与 Info.plist
├── Tests/                              # 仓库自测（不编入 Pod）
├── CLI/ Bench/ Scripts/                # 仓库工具（不编入 Pod）
└── QcoreScanKit.xcodeproj
```

Pod 包含 `QcoreScanKit/Classes` 下的源码、`QcoreScanKit/Assets` 下的图片资源与 `QcoreScanKit/PrivacyInfo.xcprivacy` 隐私清单；资源通过 `resource_bundles` 统一打包为 `QcoreScanKit.bundle`（图片与隐私清单在同一资源包内），不依赖 xib / storyboard。

## 接入方式

> **发布状态说明**：CocoaPods 官方 Trunk 已于 2026-12-02 转为只读，不再接受新的 Podspec。`QcoreScanKit` 未发布到官方 Trunk，直接写 `pod 'QcoreScanKit'` 无法安装；请使用下方 **Git 源 Pod**、**本地路径 Pod** 或 **Swift Package Manager** 接入。

### Git 源 Pod（CocoaPods 项目推荐）

远程仓库地址：`https://github.com/LL12345911/QcoreScanKit.git`（`QcoreScanKit.podspec` 中的 `homepage` 与 `source` 已同步指向该地址，版本 `1.0.0` 对应仓库标签 `1.0.0`）。在宿主工程 `Podfile` 中：

```ruby
platform :ios, '15.0'

target 'YourApp' do
  pod 'QcoreScanKit', :git => 'https://github.com/LL12345911/QcoreScanKit.git', :tag => '1.0.0'
end
```

执行：

```bash
pod install
```

然后打开 `.xcworkspace` 构建。

### 本地路径 Pod

在宿主工程 `Podfile` 中：

```ruby
platform :ios, '15.0'

target 'YourApp' do
  pod 'QcoreScanKit', :path => '../QcoreScanKit'
end
```

### Subspec 按需接入

Pod 已拆分为 `Core`、`OneD`、`TwoD`、`Scanner`、`OneDScanner`、`TwoDScanner` 六个默认 subspec，默认同时安装，既有 `pod 'QcoreScanKit'` 接入方式保持不变；另有 `MaxiCode`、`Watermark` 与 `MixedScanner` 三个可选 subspec，按需显式声明才会编译，不进入现有 QR / OneD / TwoD 识别热路径：

```ruby
# 仅使用 QR 图片编解码/生成引擎，不引入相机扫描页（不依赖 UIKit / AVFoundation）
pod 'QcoreScanKit/Core', :path => '../QcoreScanKit'

# 仅使用一维码模块（EAN-13 / UPC-A / Code 128 / Code 39 / ITF / Codabar，不依赖 QR 核心、UIKit / AVFoundation）
pod 'QcoreScanKit/OneD', :path => '../QcoreScanKit'

# 仅使用二维码模块（PDF417 / Data Matrix / Aztec，基于系统 Vision，不依赖 QR 核心与 UIKit）
pod 'QcoreScanKit/TwoD', :path => '../QcoreScanKit'

# 仅使用核心引擎与标准 QR 扫描页（Scanner 只依赖 Core，不会带入 OneD / TwoD）
pod 'QcoreScanKit/Scanner', :path => '../QcoreScanKit'

# 按需：在 Scanner 基础上追加一维码相机扫描页（自动带入 OneD）
pod 'QcoreScanKit/OneDScanner', :path => '../QcoreScanKit'

# 按需：在 Scanner 基础上追加 PDF417 / Data Matrix / Aztec 相机扫描页（自动带入 TwoD）
pod 'QcoreScanKit/TwoDScanner', :path => '../QcoreScanKit'

# 同时使用 QR 核心与基础扫描页，且不引入 OneD / TwoD
pod 'QcoreScanKit', :path => '../QcoreScanKit', :subspecs => ['Core', 'Scanner']

# 可选：MaxiCode 编解码与独立扫描页（依赖 Scanner，不影响默认扫码链路）
pod 'QcoreScanKit/MaxiCode', :path => '../QcoreScanKit'

# 可选：隐藏式水印生成/提取与独立页面（依赖 Core 资源包、UIKit 与 AVFoundation；拍照提取需宿主配置 NSCameraUsageDescription）
pod 'QcoreScanKit/Watermark', :path => '../QcoreScanKit'

# 可选：混合扫码页（单页相机 / 相册识别 QR、OneD、TwoD、MaxiCode，相册额外尝试水印）
pod 'QcoreScanKit/MixedScanner', :path => '../QcoreScanKit'
```

`MixedScanner` 不会回写进 `Scanner`：仅声明 `['Core', 'Scanner']` 时仍只编译 QR 核心与标准扫描页，不会带入 OneD / TwoD / MaxiCode / Watermark；只有显式勾选 `MixedScanner` 时才自动带入这些模块。

### Swift Package Manager

仓库根目录提供 `Package.swift`（iOS 15+），可直接作为本地或远程 Swift Package 引入，资源通过 `Bundle.module` 自动加载。在 Xcode 中选择 **File > Add Package Dependencies** 输入仓库地址，或在 `Package.swift` 中添加：

```swift
dependencies: [
  .package(url: "https://github.com/LL12345911/QcoreScanKit.git", from: "1.0.0")
]
```

使用示例：

```swift
import QcoreScanKit

let result = try QcoreScanKit.decodeFile(path, options: nil)
let png = try QcoreScanKit.makePNGData("hello", options: nil)
```

公开 C API 已通过 `NS_SWIFT_NAME` 提供 Swift 友好方法名（如 `decode(_:options:error:)`、`makePNGData(_:options:error:)`），扫描页相关类可通过 `import QcoreScanKit` 直接使用（SwiftPM 聚合头为 `QCoreScanner.h`）。

Swift 中直接使用扫描页：

```swift
import UIKit
import QcoreScanKit

final class ScanViewController: UIViewController {
    func openQRScanner() {
        let scanner = QCScannerViewController()
        scanner.titleText = "扫描二维码"
        scanner.hintText = "将二维码放入框内，即可自动扫描"
        scanner.continuousScan = true
        scanner.resultsHandler = { [weak self] results, source, event in
            guard event == .results, let results = results else { return }
            for result in results {
                self?.handle(text: result.text, symbology: "QR Code")
            }
        }
        present(scanner, animated: true)
    }

    func openMixedScanner() {
        let scanner = QCMixedScannerViewController()
        scanner.resultsHandler = { [weak self] results, source, event in
            guard event == .results, let results = results else { return }
            for result in results {
                self?.handle(text: result.text, symbology: result.symbologyName)
            }
        }
        present(scanner, animated: true)
    }

    private func handle(text: String, symbology: String) {
        print("\(symbology): \(text)")
    }
}
```

### CI

`.github/workflows/ci.yml` 配置了 macOS Runner 上的 `pod lib lint QcoreScanKit.podspec --allow-warnings --skip-tests`、`QCoreTests` 单元测试与 `QCoreScanner` iOS Simulator 构建。

> 宿主工程 `Info.plist` 必须配置相机权限说明：`NSCameraUsageDescription`，例如“用于扫描二维码”。
> 相册选图使用 `PHPickerViewController`，无需配置相册权限。

## 支持的码制与能力

QR 核心（`QCQRDecode*` / `QCQRGenerate*`）支持 QR Code（Model 2，ISO/IEC 18004）；独立的 OneD 模块（`QC1DDecode*` / `QC1DCreateImage` / `QC1DGeneratePNGData`）支持 EAN-13、UPC-A、Code 128、Code 39、ITF / ITF-14、Codabar 的识别与生成，并支持 EAN-13/UPC-A 2 位与 5 位附加码、ISBN/ISSN 业务校验；独立的 TwoD 模块（`QC2DDecode*` / `QC2DCreateImage` / `QC2DGeneratePNGData`）支持 PDF417、Data Matrix、Aztec 的识别与生成。标准扫描页默认仍只走 QR 识别链路，OneD 与 TwoD 均按需独立调用，不改变 QR / OneD 识别能力与实时效率。

| 能力 | 支持范围 |
| --- | --- |
| 支持码制（QR 核心） | QR Code（Model 2） |
| 支持码制（OneD 模块） | EAN-13、UPC-A（首位 0 自动识别并输出 12 位）、Code 128（A/B/C 字符集与校验位）、Code 39（43 字符、起止符 `*`、宽窄比 2/3）、ITF / ITF-14（偶数位数字，14 位校验）、Codabar（A/B/C/D 起止符）；EAN-13/UPC-A 自动解析 2/5 位附加码 |
| 支持码制（TwoD 模块） | PDF417（堆叠式二维码）、Data Matrix（ECC 200）、Aztec；Vision 识别，Data Matrix 增加 ZXing 风格几何检测与透视校正兜底，支持旋转、多码与单码识别 |
| QR 版本 | 版本 1–40（模块边长 21×21 至 177×177），生成时自动选择最小可容纳版本，也可显式指定 1–40 |
| 纠错等级 | L（约 7%）、M（约 15%）、Q（约 25%）、H（约 30%） |
| 解码内容模式 | Numeric、Alphanumeric、Byte、Kanji（Shift-JIS）、ECI（0–170 字符集映射，含 UTF-8 / Shift-JIS / GB18030 / Big5 / Latin 系列等）、FNC1、结构化追加 |
| 解码场景 | 单码 / 多码、旋转、镜像、透视 / 倾斜、模糊、小码、曲面、带 EXIF Orientation 的 JPEG |
| 图片输入 | `CGImageRef`、内存图片数据 `NSData`（PNG / JPEG / GIF 等 ImageIO 支持格式）、文件路径、`QCGrayImage`、`UIImage` |
| 一维码输入 | `CGImageRef`、8 位灰度缓冲区；支持多角度扫描线、水平/旋转/轻度模糊静态图与多码返回 |
| 二维码输入（TwoD） | `CGImageRef`、8 位灰度缓冲区；支持单码 / 多码、旋转、按码制掩码筛选与超时控制 |
| 生成内容模式 | Numeric、Alphanumeric、Byte（UTF-8；非 ASCII 文本自动写入 ECI 26）；Kanji 等其它文本按 UTF-8 Byte 段输出 |
| 生成输出 | `CGImageRef`、PNG `NSData`、`UIImage`；支持指定纠错等级、版本、静区宽度与输出像素边长 |
| 生成优化 | 自动选择最小版本；枚举 8 种掩码并按 ISO/IEC 18004 罚分规则选优；整数倍率最近邻放大，避免模块发虚 |
| 生成输出（OneD / TwoD） | OneD 支持 EAN-13 / UPC-A / Code 128 / Code 39 / ITF / Codabar，输出灰度 `CGImageRef` / PNG `NSData` / PNG 文件；TwoD 支持 PDF417 / Aztec（CoreImage）与 Data Matrix（内置 ECC 200，10×10–52×52），输出同类格式 |
| 容量上限 | QR：版本 40、L 级下最多约 7089 位数字 / 4296 位字母数字 / 2953 字节；OneD：EAN-13/UPC-A 固定长度、Code 128 ≤160 字符、Code 39 ≤100 字符、ITF ≤120 位、Codabar ≤120 字符；TwoD：Data Matrix 52×52 最多 204 数据码字 |
| 不支持（默认模块） | Micro QR、汉信码 / 龙贝码、ColorCode 等其他二维条码；MaxiCode 与水印码为独立可选 subspec（`QcoreScanKit/MaxiCode`、`QcoreScanKit/Watermark`），默认不编译、不进入扫码热路径 |

> `QCQRDecode*` 只返回 QR Code 结果，`QC1DDecode*` 只返回一维码结果，`QC2DDecode*` 只返回 PDF417 / Data Matrix / Aztec 结果，三者互不干扰；需要同时支持时在业务层分别调用即可。生成 API 始终输出黑白 QR Code、默认四周 4 模块白色静区；静区设为 0 时由调用方自行保证周围留白。

## 隐私与合规

- **不收集数据**：QcoreScanKit 不包含统计、广告、追踪或第三方分析 SDK，不收集、不上传任何用户数据。
- **相机**：仅在打开 `QCScannerViewController` 并开始扫描时使用相机，画面只在设备内存中实时检测与解码，不录制、不保存、不上传；宿主 `Info.plist` 必须配置 `NSCameraUsageDescription`。
- **相册**：使用系统 `PHPickerViewController` 选图，无需相册访问权限；选中图片仅在本地内存中解码。若宿主自行保存图片到相册，需自行配置 `NSPhotoLibraryAddUsageDescription`。
- **本地文件**：仅当宿主显式调用 `QCQRWritePNGDataToFile` / `-[UIImage qc_writePNGToFile:error:]` 时才写入宿主指定路径，SDK 不保存扫描历史。
- **Apple 隐私清单**：`QcoreScanKit/PrivacyInfo.xcprivacy` 声明 `NSPrivacyTracking = false`、无收集数据类型、无 Accessed API 类型，通过 Pod 资源包 `QcoreScanKit.bundle`（与扫描图片统一打包）分发给宿主 App。
- 完整隐私政策（隐私协议）见 [PRIVACY.md](PRIVACY.md)。

## 示例 Demo

`Example/` 提供示例工程 `QcoreScanKitDemo.xcodeproj`，包含两个 target：

- `QcoreScanKitDemo`：标准 CocoaPods 示例 target。进入 `Example` 目录执行 `pod install`，打开生成的 `QcoreScanKitDemo.xcworkspace` 运行，Pod 来源为 `pod 'QcoreScanKit', :path => '../'`。
- `QcoreScanKitStandaloneDemo`：不依赖 CocoaPods 的直接源码 target，可立即在模拟器运行。它只引用 `QcoreScanKit/Classes` 下的全部 `.m` 文件（包含仅内部使用的无 `.h` 实现文件）与 `QcoreScanKit/Assets` 下的图片，并在构建阶段复制到独立的 `QcoreScanKit.bundle`。

> 示例中的图片资源统一存放在 `QcoreScanKit/Assets/`，Example 目录不重复保存图片副本。示例工程使用 Xcode 同步文件夹（`PBXFileSystemSynchronizedRootGroup`），在 `Example/QcoreScanKitDemo` 下新增源码会自动加入 Demo target；若已执行过 `pod install`，修改工程设置后需重新执行 `pod install`。

Demo 首页演示了：

- 首页头部能力标签完整列出支持码类（12 类）：QR、EAN-13、UPC-A、Code 128、Code 39、ITF / ITF-14、Codabar、PDF417、Data Matrix、Aztec、MaxiCode、水印码。
- 分别以模态方式与 `UINavigationController` push 方式打开 `QCScannerViewController` 标准扫描页，支持连续扫描开关；并提供「QR 测试（选择图片识别）」相册识别入口。
- 连续扫描模式下按识别顺序逐条累计结果并自动编号（最多保留 200 条）；去重采用「码类 + 码值 + 附加码」身份、按 continuousScanInterval 推导的自适应滑动窗口（默认约 2.25 秒）与角点空间连续性联合判断，仅相邻且位置/尺寸连续的重复识别才忽略；扫描页提示实时更新为已扫描数量或重复码提示；关闭扫描页后保留结果列表与复制内容，不会被“已取消扫描”覆盖。
- 首页内容支持上下滚动；结果区为可选中、可滚动的 `UITextView`；存在解码结果时「复制解码结果」按钮高亮可用，点击复制最近一次结果或连续扫描累计的全部结果。
- 提供「自定义扫描页」入口，源码位于 `Example/QcoreScanKitDemo/Features/Scanner/CustomScannerViewController.h/.m`，演示主题色、取景框尺寸、按钮文案/颜色、自定义返回图片与二次确认关闭，以及安全区内叠加自定义控件。
- 通过 `UIImage (QCQRCode)` 生成内置示例二维码图片，再调用图片解码 API 识别，验证生成与解码闭环。
- 提供「自定义生成码图」入口，源码位于 `Example/QcoreScanKitDemo/Features/Generate/GenerateCodeViewController.h/.m`：可选择 QR Code、EAN-13、UPC-A、Code 128、Code 39、ITF、Codabar、PDF417、Data Matrix、Aztec、MaxiCode、水印码共 12 种码类，输入自定义值后预览生成结果，并通过 Photos 框架保存到系统相册（已配置 `NSPhotoLibraryAddUsageDescription`）。码类枚举、QR 参数映射、码图生成与识别验证拆分在 `Features/Generate/QCDemoGenerateSupport.h/.m`。
- 新增「混合扫码（全部码类）」入口：单页相机识别 QR / 一维码 / PDF417 / Data Matrix / Aztec / MaxiCode，相册选图额外尝试隐藏水印；源码位于 `QcoreScanKit/Classes/Scanner/QCMixedScannerViewController.h/.m`。
- 新增「可选模块」分组：「MaxiCode 独立扫描」打开独立相机 / 相册扫描页；「水印码（生成 / 提取）」打开独立页面，支持生成 600×600 隐藏水印图（载荷上限 58 字节）、保存到相册，以及从相册选图或相机拍照提取水印文本。
- 通过统一 `resultsHandler` 回调接收识别结果与取消事件，单次扫描结束后按进入方式自动 dismiss 或 pop。

## 扫描页面使用

```objc
#import <QcoreScanKit/QcoreScanKit.h>

QCScannerViewController *scanner = [[QCScannerViewController alloc] init];
scanner.titleText = @"扫描二维码";
scanner.hintText = @"将二维码放入框内，即可自动扫描";
scanner.continuousScan = NO; // 设为 YES 可连续扫描
scanner.resultsHandler = ^(NSArray<QCQRResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
    if (event == QCScanCallbackEventCancelled) {
        NSLog(@"已取消扫描");
        return;
    }
    for (QCQRResult *result in results) {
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
           didReceiveResults:(NSArray<QCQRResult *> * _Nullable)results
                      source:(QCScanResultSource)source
                       event:(QCScanCallbackEvent)event {
    // 主线程回调；event == Cancelled 时表示用户取消/关闭
    if (event == QCScanCallbackEventCancelled) {
        return;
    }
    for (QCQRResult *result in results) {
        NSLog(@"%@", result.text);
    }
}
```

### 完整接入示例（扫码 + 混合扫码 + 识图 + 生成）

下面是一个可直接放入业务 `UIViewController` 的完整示例，覆盖二维码扫描、混合码扫描、相册/文件图片全码类识别、生成 QR 并回读校验、保存到相册：

```objc
#import <QcoreScanKit/QcoreScanKit.h>

@interface ScanDemoViewController () <QCMixedScannerViewControllerDelegate>
@property (nonatomic, strong) UILabel *resultLabel;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *results;
@end

@implementation ScanDemoViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.results = [NSMutableOrderedSet orderedSet];
    self.resultLabel = [[UILabel alloc] initWithFrame:CGRectMake(16.0, 80.0,
                                                                 CGRectGetWidth(self.view.bounds) - 32.0, 120.0)];
    self.resultLabel.numberOfLines = 0;
    [self.view addSubview:self.resultLabel];
}

#pragma mark - 1. 标准 QR 扫描页

- (void)openQRScanner {
    QCScannerViewController *scanner = [[QCScannerViewController alloc] init];
    scanner.titleText = @"扫描二维码";
    scanner.hintText = @"将二维码放入框内，即可自动扫描";
    scanner.continuousScan = YES;
    scanner.continuousScanInterval = 1.2;
    scanner.qrOptions = QCQROptionsDefault();
    scanner.qrOptions.effort = QCDetectorEffortBalanced;
    scanner.liveScanMode = QCScannerLiveScanModeAuto;
    scanner.liveFrameTimeBudget = 0.15;
    scanner.albumMultiCodeEnabled = YES; // 相册多码识别开关，默认 NO；仅返回首个有效结果，设为 YES 开启多码
    scanner.albumMaxResults = 8;         // 相册最多返回数量（1–16），默认 8
    scanner.albumDecodeTimeBudget = 15.0;
    scanner.captureSessionPreset = AVCaptureSessionPreset1920x1080;
    scanner.preferredFramesPerSecond = 30;
    scanner.modalPresentationStyle = UIModalPresentationFullScreen;

    __weak typeof(self) weakSelf = self;
    __weak QCScannerViewController *weakScanner = scanner;
    scanner.resultsHandler = ^(NSArray<QCQRResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (event == QCScanCallbackEventCancelled) {
            // 关闭页面时若已有累计结果则保留，不覆盖为“已取消”。
            if (strongSelf.results.count == 0) {
                strongSelf.resultLabel.text = @"已取消扫描";
            }
            return;
        }
        for (QCQRResult *result in results) {
            // 按识别顺序累计；如需去重可在此按业务规则判断。
            [strongSelf.results addObject:result.text];
            strongSelf.resultLabel.text = [NSString stringWithFormat:@"QR（版本 %d，纠错 %@）\n%@",
                                           result.version, result.ecLevel, result.text];
            weakScanner.hintText = [NSString stringWithFormat:@"已扫描 %lu 个，继续扫描",
                                    (unsigned long)strongSelf.results.count];
        }
    };
    [self presentViewController:scanner animated:YES completion:nil];
}

#pragma mark - 2. 混合扫码页

- (void)openMixedScanner {
    QCMixedScannerViewController *scanner = [[QCMixedScannerViewController alloc] init];
    scanner.delegate = self;
    scanner.continuousScan = NO;          // YES 时每次识别都会回调，间隔由 continuousScanInterval 控制
    scanner.continuousScanInterval = 1.5;
    scanner.frameTimeBudget = 0.15;       // QR / TwoD / OneD 单阶段预算（秒）
    scanner.albumDecodeTimeBudget = 15.0; // 相册静态图总预算（秒）
    scanner.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:scanner animated:YES completion:nil];
}

/// 混合扫码代理回调：识别成功与取消共用；按 kind 取对应子模块原始结果展示详情。
- (void)mixedScannerViewController:(QCMixedScannerViewController *)scanner
                didReceiveResults:(NSArray<QCMixedScanResult *> * _Nullable)results
                           source:(QCScanResultSource)source
                            event:(QCScanCallbackEvent)event {
    if (event == QCScanCallbackEventCancelled) {
        return;
    }
    QCMixedScanResult *result = results.firstObject;
    if (!result) {
        return;
    }
    NSString *detail = @"";
    switch (result.kind) {
        case QCMixedScanCodeKindQRCode: {
            QCQRResult *qr = (QCQRResult *)result.rawResult;
            detail = [NSString stringWithFormat:@"版本 %d · 纠错 %@", qr.version, qr.ecLevel];
            break;
        }
        case QCMixedScanCodeKindOneD: {
            QC1DResult *oneD = (QC1DResult *)result.rawResult;
            detail = oneD.addonText.length > 0
                ? [NSString stringWithFormat:@"附加码 %@", oneD.addonText] : @"";
            break;
        }
        case QCMixedScanCodeKindTwoD: {
            QC2DResult *twoD = (QC2DResult *)result.rawResult;
            detail = [NSString stringWithFormat:@"方向 %.1f°", twoD.orientation];
            break;
        }
        case QCMixedScanCodeKindMaxiCode: {
            QCMaxiCodeResult *maxi = (QCMaxiCodeResult *)result.rawResult;
            detail = [NSString stringWithFormat:@"Mode %ld · 纠错码字 %lu",
                      (long)maxi.mode, (unsigned long)maxi.corrections];
            break;
        }
        case QCMixedScanCodeKindWatermark: {
            QCWatermarkResult *wm = (QCWatermarkResult *)result.rawResult;
            detail = [NSString stringWithFormat:@"置信度 %.2f", wm.confidence];
            break;
        }
    }
    self.resultLabel.text = [NSString stringWithFormat:@"%@ %@\n%@",
                             result.symbologyName, detail, result.text];
}

#pragma mark - 3. 相册 / 文件图片全码类识别

- (void)decodeImageData:(NSData *)imageData {
    NSError *error = nil;

    // 3.1 QR（支持 JPEG EXIF Orientation；多码可设 multi = YES）
    QCQROptions qrOptions = QCQROptionsDefault();
    qrOptions.multi = NO;
    qrOptions.maxResults = 1;
    qrOptions.effort = QCDetectorEffortDeep;
    qrOptions.timeBudgetMs = 3000.0;
    QCQRResult *qr = QCQRDecodeData(imageData, &qrOptions, &error);
    if (qr.decoded) {
        self.resultLabel.text = qr.text;
        return;
    }

    UIImage *image = [UIImage imageWithData:imageData];
    CGImageRef cgImage = image ? image.CGImage : NULL;
    if (cgImage == NULL) {
        self.resultLabel.text = @"图片读取失败";
        return;
    }

    // 3.2 一维码（多码时可改用 QC1DDecodeAll）
    QC1DOptions oneOptions = QC1DOptionsDefault();
    oneOptions.multi = NO;
    oneOptions.maxResults = 1;
    oneOptions.timeBudgetMs = 300.0;
    QC1DResult *oneD = QC1DDecode(cgImage, &oneOptions, &error);
    if (oneD.decoded) {
        self.resultLabel.text = oneD.addonText.length > 0
            ? [NSString stringWithFormat:@"%@（附加码 %@）", oneD.text, oneD.addonText]
            : oneD.text;
        return;
    }

    // 3.3 PDF417 / Data Matrix / Aztec
    QC2DOptions twoOptions = QC2DOptionsDefault();
    twoOptions.multi = NO;
    twoOptions.maxResults = 1;
    twoOptions.timeBudgetMs = 500.0;
    QC2DResult *twoD = QC2DDecode(cgImage, &twoOptions, &error);
    if (twoD.decoded) {
        self.resultLabel.text = twoD.text;
        return;
    }

    // 以下两个模块需安装 MaxiCode / Watermark 子模块（或 MixedScanner）；
    // 未安装时可用 #if __has_include("QCMaxiCode.h") 包裹。
    QCMaxiCodeResult *maxi = QCMaxiCodeDecode(cgImage, &error);
    if (maxi.decoded) {
        self.resultLabel.text = maxi.text;
        return;
    }
    QCWatermarkResult *wm = QCWatermarkExtract(cgImage, &error);
    if (wm.valid) {
        self.resultLabel.text = wm.text;
        return;
    }
    self.resultLabel.text = @"未识别到支持的码类";
}

#pragma mark - 4. 生成 QR 并回读校验、保存到相册

- (void)generateQRAndSave {
    QCQRGenerateOptions options = QCQRGenerateOptionsDefault();
    options.errorCorrectionLevel = QCQRErrorCorrectionLevelQ;
    options.version = 0;        // 0 = 自动最小版本
    options.quietZone = 4;
    options.pixelSize = 600;    // 600×600 像素

    NSError *error = nil;
    NSData *png = QCQRGeneratePNGData(@"https://example.com/order/2026", &options, &error);
    if (png == nil) {
        NSLog(@"生成失败：%@", error.localizedDescription);
        return;
    }

    // 生成后立即回读校验。
    QCQRResult *verified = QCQRDecodeData(png, NULL, &error);
    if (!verified.decoded) {
        NSLog(@"生成图片未通过回读校验：%@", error.localizedDescription);
        return;
    }

    // 保存到系统相册：宿主 Info.plist 需配置 NSPhotoLibraryAddUsageDescription。
    UIImage *image = [UIImage imageWithData:png];
    if (image != nil) {
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil);
    }
    NSLog(@"生成并校验成功：%@", verified.text);
}

@end
```

### 统一回调（resultsHandler / Delegate）

五个扫码页（`QCScannerViewController`、`QC1DScannerViewController`、`QC2DScannerViewController`、`QCMaxiCodeScannerViewController`、`QCMixedScannerViewController`）统一使用同一回调处理识别结果与取消，支持 Block 与 Delegate 两种写法：

- `QCScanCallbackEventResults`：识别成功，`results` 为本次识别到的全部结果（非空），`source` 区分来源。
- `QCScanCallbackEventCancelled`：用户取消或关闭扫码页，`results` 为 `nil`，`source` 固定为 `QCScanResultSourceCamera`。
- `QCScanResultSourceCamera`：实时相机扫码或手动多码选码，通常返回单元素数组。
- `QCScanResultSourceAlbum`：相册选图识别，返回图片内识别到的全部结果。
- Block 与 Delegate 同时设置时，Block 优先，同一时刻只会回调一条链路，避免重复回调。
- 各码类继续使用强类型结果模型（`QCQRResult`、`QC1DResult`、`QC2DResult`、`QCMaxiCodeResult`、`QCMixedScanResult`），不合并成通用弱类型。

Block 写法：

```objc
scanner.resultsHandler = ^(NSArray<QCQRResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
    if (event == QCScanCallbackEventCancelled) {
        NSLog(@"扫描已取消");
        return;
    }
    BOOL fromAlbum = (source == QCScanResultSourceAlbum);
    NSLog(@"%@识别到 %lu 个结果", fromAlbum ? @"相册" : @"相机", (unsigned long)results.count);
    for (QCQRResult *result in results) {
        NSLog(@"%@", result.text);
    }
};
```

Delegate 写法：

```objc
@interface MyScannerController () <QCScannerViewControllerDelegate>
@end

@implementation MyScannerController

- (void)scannerViewController:(QCScannerViewController *)scannerViewController
           didReceiveResults:(NSArray<QCQRResult *> * _Nullable)results
                      source:(QCScanResultSource)source
                       event:(QCScanCallbackEvent)event {
    if (event == QCScanCallbackEventCancelled) {
        NSLog(@"扫描已取消");
        return;
    }
    BOOL fromAlbum = (source == QCScanResultSourceAlbum);
    NSLog(@"%@识别到 %lu 个结果", fromAlbum ? @"相册" : @"相机", (unsigned long)results.count);
}

@end
```

其他扫码页的 Delegate 方法名分别为：
- `oneDScannerViewController:didReceiveResults:source:event:`
- `twoDScannerViewController:didReceiveResults:source:event:`
- `maxiCodeScannerViewController:didReceiveResults:source:event:`
- `mixedScannerViewController:didReceiveResults:source:event:`

### 连续扫描与结果收集

`continuousScan = YES` 时，扫描页每次识别成功都会在主线程回调 `QCScanCallbackEventResults`，等待 `continuousScanInterval` 后自动恢复扫描；关闭页面时会触发一次 `QCScanCallbackEventCancelled`、`results == nil` 的取消事件。业务方如需保留多码结果，应自行累计并按需去重（Demo 使用「码类 + 码值 + 附加码」身份、自适应滑动窗口与角点位置/尺寸连续性联合去重，切换不同码或位置/尺寸明显变化后立即重新累计），并在取消事件中判断是否已有结果，避免覆盖为“已取消扫描”。Demo 实现见 `Example/QcoreScanKitDemo/Home/ViewController.m`：

```objc
@property (nonatomic, strong) NSMutableArray<NSString *> *scannedTexts;

scanner.continuousScan = YES;
scanner.continuousScanInterval = 1.2;
__weak QCScannerViewController *weakScanner = scanner;
scanner.resultsHandler = ^(NSArray<QCQRResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
    QCScannerViewController *strongScanner = weakScanner;
    if (event == QCScanCallbackEventCancelled) {
        // 关闭页面：已有累计结果时保留，不覆盖为“已取消扫描”。
        return;
    }
    QCQRResult *result = results.firstObject;
    if (!result) {
        return;
    }
    // 按识别顺序累计；Demo 在短时间窗口内对相邻相同码值做滑动去重。
    [self.scannedTexts addObject:result.text];
    // 更新结果列表，并同步「复制解码结果」对应的累计文本。
    strongScanner.hintText = [NSString stringWithFormat:@"已扫描 %lu 个，继续扫描下一个二维码",
                              (unsigned long)self.scannedTexts.count];
};
```

### 可配置项

- `continuousScan` / `continuousScanInterval`：连续扫描及结果间隔（默认 1.5 秒）。连续扫描每次识别成功都会回调，关闭页面仍会触发统一取消事件（`event == QCScanCallbackEventCancelled`、`results == nil`）；SDK 不限制结果数量，由业务方自行累计、编号和按需做短时间去重。
- `showsBackButton` / `showsTorchButton` / `showsAlbumButton`：控制返回、手电筒与相册入口。
- `backButtonImage` / `backButtonTitle` / `backButtonAccessibilityLabel`：自定义返回按钮图标与标题；默认使用资源包 `scankit_back` 返回箭头，设置标题后与图片组合显示，按钮宽度随内容自适应。
- `backButtonTapHandler`：自定义返回按钮点击行为；设置后替换默认 `closeScanner`，需在回调中自行关闭页面。
- `torchButtonImage` / `torchButtonOnImage`、`albumButtonImage`：自定义手电筒与相册按钮图标；按钮与其它扫码页保持一致，固定为 56pt 圆形，相册位于左下角、手电筒位于右下角，不显示下方文字。`torchButtonTitle` / `albumButtonTitle` 仅为兼容旧调用保留，不再展示。
- `buttonBackgroundColor` / `buttonTintColor`：统一设置顶部返回按钮与底部圆形按钮的背景色、图标与文字颜色。
- `qrOptions`：`QCQROptions` 检测选项（默认单码优先）；其中 `effort` 控制识别强度。相册选图使用多码模式（`multi=YES`，至少返回 8 个结果，`maxResults` 更大时取设置值）和 `Deep` 兜底，读取与解码期间显示“正在识别二维码…”加载遮罩与指示器并拦截重复点击，结果返回后自动隐藏。
- `resultsHandler`：统一回调（`NSArray<QCQRResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event`）；识别成功时 `results` 非空，相机实时扫码返回单元素数组，相册识别返回全部二维码结果；取消时 `results` 为 `nil`、`event` 为 `QCScanCallbackEventCancelled`。非连续模式下页面会停止扫描但不自动关闭，由宿主展示结果后自行关闭；连续模式下按间隔恢复扫描。
- `qrOptions.multi` / `qrOptions.maxResults`：`multi = YES` 开启多码检测，`maxResults = 0` 表示不限制返回数量（或不小于画面内码的数量）。默认单码模式（`multi = NO`、`maxResults = 1`）为最低首帧延迟直接返回首个可解码结果。
- `multiCodeStrategy`：同一帧出现多个可解码二维码时的选择策略，默认 `QCScannerMultiCodeStrategyNearestCenter`（优先离画面中心最近，距离相同取包围盒面积更大，再按检测顺序稳定取舍）；可设为 `QCScannerMultiCodeStrategyLargest`（优先包围盒面积最大，面积相同取更靠近中心）或 `QCScannerMultiCodeStrategyManual`（不自动选择，暂停回调等待用户点击候选，见下方「多码场景示例」）。仅在 `qrOptions.multi = YES` 时生效。
- `showsMultiCodeCandidateBoxes`：`Manual` 策略下是否显示内置可点击候选框，默认 `YES`；设为 `NO` 后需通过 `multiCodeCandidatesHandler` 自行展示候选并调用 `selectMultiCodeResult:` 完成选择。
- `multiCodeCandidatesHandler` / `selectMultiCodeResult:` / `cancelMultiCodeSelection` / `rectForMultiCodeCandidate:`：手动选择模式的候选回调与控制接口，均为主线程调用，见下方「多码场景示例」。
- `liveDeepFrameTimeBudget`：`Auto` 模式下连续未识别后触发的 `Deep` 帧时间预算（秒），默认 `0.30`；小于等于 `0` 时沿用 `liveFrameTimeBudget`。用于给远距离小码、彩色反光码、遮挡等需要多阶段恢复的场景留出完整检测时间，避免每帧在 150ms 处被截断导致长时间无法识别；`Deep` 帧亮度阶段失败且像素缓冲存在明显色度对比时，会为 R/G/B 彩色通道兜底保留独立的短预算（不超过总预算的 60%，上限 180ms、下限 90ms），不再因亮度耗时耗尽剩余预算而跳过彩色恢复。设备严重发热时仍会被热降级策略压缩到 `Balanced` / 100ms。 Auto 模式下若 Deep 帧用满预算、画面中存在疑似二维码候选却仍未识别，会把 Deep 帧预算逐次放大 1.5 倍（以 `liveDeepFrameTimeBudget` 为基数，总上限 1 秒），识别成功后复位；用于性能较弱的设备，避免固定预算在同一位置反复超时导致远距离小码、褶皱等场景长期无法识别。多码自动选择模式下每帧会先做一次单码快速识别作为保底：单码路径对小码、褶皱等场景首次解出更快，且不会在解出一个码后继续全图搜索；多码识别在本帧预算内没有任何结果时使用保底结果，手动选择模式不适用。
- `liveScanMode`：实时相机帧识别策略，默认 `QCScannerLiveScanModeAuto`（前 2 帧 `Fast`，连续未识别后升级 `Balanced`，持续失败时按帧周期尝试 `Deep`）；也可设为 `QCScannerLiveScanModeFast` 固定低延迟，或 `QCScannerLiveScanModeFixed` 严格沿用 `qrOptions`。
- `liveFrameTimeBudget`：`Auto` / `Fast` 模式下单帧检测时间预算（秒），默认 `0.15`；超时后放弃当前帧剩余任务并返回已得结果，避免复杂背景或负样本拖慢实时画面。
- `liveROIReuseEnabled`：`Auto` 模式下是否启用跨帧候选 ROI 复用与跟踪，默认 `YES`；上一帧检测到的不可读候选区域会按 IoU 与已有跟踪关联，使用 EMA 平滑位置/尺寸并估计帧间速度，未命中时按速度外推并衰减置信度，后续帧按置信度优先裁剪（至少 `Balanced` 档，并按运动速度追加安全边距）增强识别，结果坐标自动映射回原始帧；连续丢失超过阈值或连续 3 帧无新候选后自动淘汰。
- `autoZoomRetryEnabled`：`Auto` 模式下连续未识别且画面存在候选时是否启用自动短时变焦重试，默认 `YES`。失败约 6 帧后先升至 `1.5x`，约 2 秒后再升至 `2.0x`，随后复位并冷却约 2 秒；识别成功立即复位，连续无候选 10 帧复位，手动多码选择模式、严重发热状态或 `Fixed`/`Fast` 模式不触发，避免干扰用户手动变焦与低电量/高温场景。
- `captureSessionPreset`：相机采集预设，默认 `AVCaptureSessionPresetHigh`；可设为 `AVCaptureSessionPreset1280x720` 等降低实时像素处理量，设备不支持时回退 `High`（需在首次打开扫描页前设置）。
- `preferredFramesPerSecond`：相机目标帧率上限，默认 `30`；设为 `<= 0` 使用设备默认帧率。
- `adaptiveFrameSkippingEnabled`：上一帧处理耗时超过预算一定比例时自动跳过后续帧，默认 `YES`。
- `thermalThrottlingEnabled`：设备发热时自动限制预算并避免继续尝试 `Deep`，危急状态固定 `Fast` 并跳过 ROI 复用，默认 `YES`；仅影响 `Auto` / `Fast`，`Fixed` 模式保持原配置。
- `albumMultiCodeEnabled`：相册选图识别是否启用多码模式，默认 `NO`。默认只返回首个有效二维码，减少多码搜索与结果整理耗时；设为 `YES` 后返回多个有效结果并受 `albumMaxResults` 限制；实时相机帧不受影响。
- `albumMaxResults`：相册选图识别最多返回的二维码数量，默认 `8`，范围 `1–16`；仅 `albumMultiCodeEnabled = YES` 时生效。最终上限同时兼容 `qrOptions.maxResults` 的更大值（最高 16），避免已有配置失效；去重后超过上限的结果会被截断。
- `albumDecodeTimeBudget`：相册选图识别的单次时间上限（秒），默认 `15.0`；小于等于 `0` 表示不限制。相册路径先对缩放图/原图执行一次短预算 `Fast` 多码/单码预检（默认不超过 500ms），普通照片可快速返回全部可解码结果；预检未识别再使用 `Deep` 档完整恢复链路（最长边超过 2048 像素的图片先识别缩小后的版本，未识别再用原图；Deep 尝试各自受该上限约束）；超过上限后停止识别并提示「识别超时，请尝试更清晰的图片」，保证任何图片都有确定的结束时间。
- `titleText` / `hintText`：标题与提示文案。
- `scanAreaMaxSide` / `scanAreaHorizontalInset`：取景框尺寸与左右边距。
- `accentColor`：取景框四角、扫描线与设置按钮强调色。
- `startScanning` / `stopScanning` / `resumeScanning` / `closeScanner`：生命周期控制。

顶部返回按钮、标题、取景框、提示文案、底部按钮、消息面板与 Toast 均基于 `view.safeAreaInsets` 进行 Frame 手动布局；顶部标题始终相对整个视图宽度水平居中，并通过左右对称宽度避让返回按钮与安全区：自动避开刘海 / 灵动岛 / Home Indicator 与横屏左右安全区，底部按钮间距和按钮标题宽度会随可用宽度收缩。手电筒与相册按钮在全部内置扫码页中保持统一：56pt 圆形，相册位于左下角、手电筒位于右下角，底部安全区上方 24pt。

内置扫码页与加载视图的子视图（预览容器、预览层、扫描遮罩、标题 / 提示、返回 / 手电筒 / 相册按钮、水印页预览与输入控件、加载卡片 / 指示器 / 文案等）均通过懒加载 getter 按需创建，`viewDidLoad` 仅负责组装视图与绑定事件。

相机权限被拒绝时，`QCScannerViewController` 展示「需要相机权限」消息面板与「去设置」按钮；相机不可用时不再显示整页「相机不可用」卡片，改为在取景框下方提示「当前设备没有可用相机。」或「相机初始化失败：…」，与 `QC1DScannerViewController` / `QC2DScannerViewController` / `QCMaxiCodeScannerViewController` / `QCMixedScannerViewController` 保持一致。

### 多码场景示例

画面中同时出现多个二维码时，默认单码模式只返回首个解码结果；需要让用户明确选择时按下列场景配置：

| 场景 | 配置 | 用户体验 |
| --- | --- | --- |
| 只需任意一个结果（默认） | `qrOptions.multi = NO`、`maxResults = 1` | 首帧延迟最低，识别到哪个就返回哪个 |
| 自动取最靠近取景框中心的码 | `multi = YES`、`maxResults = 0`、`multiCodeStrategy = NearestCenter` | 用户把目标码对准取景框中心即可，无需点击 |
| 自动取画面中最大的码 | `multi = YES`、`maxResults = 0`、`multiCodeStrategy = Largest` | 适合近处大码为目标、远处小码为干扰的场景 |
| 用户点击候选框选择（推荐） | `multi = YES`、`maxResults = 0`、`multiCodeStrategy = Manual`、`showsMultiCodeCandidateBoxes = YES` | 识别出 2 个及以上码时暂停回调并显示候选框，点击后返回 |
| 自定义候选列表 UI | `Manual` + `showsMultiCodeCandidateBoxes = NO` + `multiCodeCandidatesHandler` | 候选坐标由 `rectForMultiCodeCandidate:` 提供，业务方自行展示列表并调用 `selectMultiCodeResult:` |

说明：`Manual` 策略下仅识别出 1 个码时直接回调，不会等待点击；候选连续 3 帧消失后自动清空并恢复实时扫描。

#### 1. 自动选择：最靠近中心（默认）/ 最大

```objc
QCScannerViewController *scanner = [[QCScannerViewController alloc] init];
QCQROptions qrOptions = scanner.qrOptions; // 结构体属性需取出副本修改后整体赋回
qrOptions.multi = YES;
qrOptions.maxResults = 0;                  // 不限制返回数量
scanner.qrOptions = qrOptions;
scanner.multiCodeStrategy = QCScannerMultiCodeStrategyNearestCenter; // 或 QCScannerMultiCodeStrategyLargest
scanner.resultsHandler = ^(NSArray<QCQRResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
    if (event == QCScanCallbackEventCancelled) { return; }
    QCQRResult *result = results.firstObject; // 已按策略选定的单个结果
    if (result) { NSLog(@"QR: %@", result.text); }
};
[self presentViewController:scanner animated:YES completion:nil];
```

#### 2. 用户点击候选框选择（内置候选框）

```objc
QCScannerViewController *scanner = [[QCScannerViewController alloc] init];
QCQROptions qrOptions = scanner.qrOptions;
qrOptions.multi = YES;
qrOptions.maxResults = 0;
scanner.qrOptions = qrOptions;
scanner.multiCodeStrategy = QCScannerMultiCodeStrategyManual;
scanner.showsMultiCodeCandidateBoxes = YES; // 默认 YES，可省略
scanner.hintText = @"检测到多个二维码，请点击选择";
scanner.resultsHandler = ^(NSArray<QCQRResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
    if (event == QCScanCallbackEventCancelled) { return; }
    QCQRResult *result = results.firstObject;
    if (result) { NSLog(@"用户选中: %@", result.text); }
};
[self presentViewController:scanner animated:YES completion:nil];
```

#### 3. 自定义候选列表 UI（关闭内置候选框）

```objc
QCScannerViewController *scanner = [[QCScannerViewController alloc] init];
QCQROptions qrOptions = scanner.qrOptions;
qrOptions.multi = YES;
qrOptions.maxResults = 0;
scanner.qrOptions = qrOptions;
scanner.multiCodeStrategy = QCScannerMultiCodeStrategyManual;
scanner.showsMultiCodeCandidateBoxes = NO;
__weak typeof(self) weakSelf = self;
scanner.multiCodeCandidatesHandler = ^(QCScannerViewController *s, NSArray<QCQRResult *> *candidates) {
    // 主线程回调；候选文本集合不变时不会重复回调
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    for (QCQRResult *r in candidates) {
        [texts addObject:r.text ?: @""];
        CGRect rect = [s rectForMultiCodeCandidate:r]; // 扫描页 view 坐标系，可据此绘制自定义标签
        (void)rect;
    }
    [weakSelf showCandidateList:texts inScanner:s]; // 自行展示列表，用户点选后调用下方选择方法
};
scanner.resultsHandler = ^(NSArray<QCQRResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
    if (event == QCScanCallbackEventCancelled) { return; }
    QCQRResult *result = results.firstObject;
    if (result) { NSLog(@"用户选中: %@", result.text); }
};
[self presentViewController:scanner animated:YES completion:nil];

// 用户在自定义列表中点选第 index 项（需缓存最近的 candidates）：
// [scanner selectMultiCodeResult:candidates[index]];
// 用户关闭列表、放弃选择：
// [scanner cancelMultiCodeSelection]; // 清空候选并恢复实时扫描
```

### 自定义扫描页面示例

#### 1. 基于标准扫描页自定义样式与行为（推荐）

`QCScannerViewController` 暴露了文案、取景框、按钮图标、按钮标题、颜色、扫描参数与返回按钮回调，适合在不重写相机与识别逻辑的前提下定制页面。Example 工程中的 `CustomScannerViewController` 即按此方式实现，完整可运行代码也可直接参考 `Example/QcoreScanKitDemo/Features/Scanner/CustomScannerViewController.h/.m`：

```objc
#import <QcoreScanKit/QcoreScanKit.h>

@interface CustomScanController ()
@end

@implementation CustomScanController

- (void)openCustomScanner {
    QCScannerViewController *scanner = [[QCScannerViewController alloc] init];

    // 文案与取景框
    scanner.titleText = @"扫码核验";
    scanner.hintText = @"将二维码放入取景框内，保持手机稳定";
    scanner.accentColor = [UIColor colorWithRed:0.16 green:0.78 blue:0.52 alpha:1.0];
    scanner.scanAreaMaxSide = 260.0;
    scanner.scanAreaHorizontalInset = 32.0;

    // 连续扫描
    scanner.continuousScan = YES;
    scanner.continuousScanInterval = 1.2;

    // 自定义返回按钮（标题、图片、无障碍文案）
    scanner.showsBackButton = YES;
    scanner.backButtonImage = [UIImage systemImageNamed:@"chevron.left"];
    scanner.backButtonTitle = @"返回";
    scanner.backButtonAccessibilityLabel = @"返回上一页";
    // 自定义返回行为：设置后不再自动 dismiss / pop，必须在回调中自行关闭或跳转
    scanner.backButtonTapHandler = ^(QCScannerViewController *scannerController) {
        // 示例：确认后再关闭；实际项目可替换为弹窗确认或业务跳转
        [scannerController closeScanner];
    };

    // 底部手电筒与相册按钮（相册在左下角、手电筒在右下角）
    scanner.showsTorchButton = YES;
    scanner.showsAlbumButton = YES;
    scanner.buttonBackgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    scanner.buttonTintColor = [UIColor whiteColor];

    // 识别参数：单码优先、平衡档位
    QCQROptions options = QCQROptionsDefault();
    options.multi = NO;
    options.maxResults = 1;
    options.effort = QCDetectorEffortBalanced;
    scanner.qrOptions = options;

    // 统一回调；回调均在主线程执行
    scanner.resultsHandler = ^(NSArray<QCQRResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
        if (event == QCScanCallbackEventCancelled) {
            // 关闭页面取消事件；连续扫描已有结果时可按业务需要保留，不要直接清空。
            return;
        }
        for (QCQRResult *result in results) {
            NSLog(@"扫码结果：%@（版本 %d，纠错 %@）", result.text, result.version, result.ecLevel);
        }
    };

    scanner.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:scanner animated:YES completion:nil];
}

@end
```

自定义按钮图片也可以使用宿主自带的图片资源（图片会按 22pt 适配）：

```objc
scanner.backButtonImage = [UIImage imageNamed:@"nav_back"];
scanner.torchButtonImage = [UIImage imageNamed:@"scan_torch_off"];
scanner.torchButtonOnImage = [UIImage imageNamed:@"scan_torch_on"];
scanner.albumButtonImage = [UIImage imageNamed:@"scan_album"];
```

#### 2. 在标准扫描页上叠加自定义控件（安全区适配）

如需在扫描页上增加角标、提示条或自定义按钮，可继承 `QCScannerViewController`，并在 `viewDidLayoutSubviews` 中按 `safeAreaInsets` 手动布局（SDK 本身不依赖 Auto Layout / xib / storyboard）：

```objc
@interface BrandedScannerViewController : QCScannerViewController
@property (nonatomic, strong) UILabel *brandLabel;
@end

@implementation BrandedScannerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.brandLabel = [[UILabel alloc] init];
    self.brandLabel.text = @"LIVE";
    self.brandLabel.textAlignment = NSTextAlignmentRight;
    self.brandLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
    self.brandLabel.textColor = [UIColor whiteColor];
    self.brandLabel.userInteractionEnabled = NO;
    [self.view addSubview:self.brandLabel];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGFloat viewWidth = CGRectGetWidth(self.view.bounds);
    // 放在顶部安全区右侧，避开刘海 / 灵动岛与横屏左右安全区
    self.brandLabel.frame = CGRectMake(viewWidth - insets.right - 16.0 - 64.0,
                                       insets.top + 8.0,
                                       64.0,
                                       44.0);
}

@end
```

使用方式：

```objc
BrandedScannerViewController *scanner = [[BrandedScannerViewController alloc] init];
scanner.titleText = @"品牌自定义扫描页";
scanner.resultsHandler = ^(NSArray<QCQRResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
    if (event == QCScanCallbackEventCancelled) {
        return;
    }
    // 处理 results 中的全部识别结果
};
[self.navigationController pushViewController:scanner animated:YES];
```

#### 3. 完全自定义扫描 UI

如果不使用标准扫描页，可只复用公开的 `QCScannerOverlayView` 与解码 API，自行搭建相机预览页面：

```objc
#import <QcoreScanKit/QcoreScanKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>

@interface CustomScannerPageViewController : UIViewController
@property (nonatomic, strong) QCScannerOverlayView *overlayView;
@property (nonatomic, strong) AVCaptureSession *captureSession;
@end

@implementation CustomScannerPageViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];

    // 1. 在自己的相机预览视图上叠加取景框覆盖层
    self.overlayView = [[QCScannerOverlayView alloc] initWithFrame:self.view.bounds];
    self.overlayView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.overlayView.maskColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    self.overlayView.accentColor = [UIColor systemGreenColor];
    [self.view addSubview:self.overlayView];

    // 2. 自行配置 AVCaptureSession / AVCaptureVideoPreviewLayer，并在视频帧回调中取到 CVPixelBuffer
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat side = MIN(260.0, CGRectGetWidth(self.view.bounds) - 64.0);
    CGRect bounds = self.view.bounds;
    self.overlayView.scanRect = CGRectMake((CGRectGetWidth(bounds) - side) / 2.0,
                                           (CGRectGetHeight(bounds) - side) / 2.0,
                                           side,
                                           side);
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self.overlayView startScanLineAnimation];
    [self.captureSession startRunning];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.overlayView stopScanLineAnimation];
    [self.captureSession stopRunning];
}

// 3. 视频帧回调中：将 CVPixelBuffer 转为 CGImageRef 后解码
//    对实时性要求更高时，可直接拷贝 NV12 的 Y 平面构造 QCGrayImage 并调用 QCQRDecodeGray，避免 CoreImage 转换开销。
- (void)decodePixelBuffer:(CVPixelBufferRef)pixelBuffer {
    if (!pixelBuffer) {
        return;
    }
    CIImage *ciImage = [CIImage imageWithCVPixelBuffer:pixelBuffer];
    static CIContext *ciContext = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ciContext = [CIContext contextWithOptions:nil];
    });
    CGImageRef cgImage = [ciContext createCGImage:ciImage fromRect:ciImage.extent];
    if (!cgImage) {
        return;
    }

    QCQROptions options = QCQROptionsDefault();
    options.multi = NO;
    options.maxResults = 1;
    options.effort = QCDetectorEffortFast; // 实时视频建议 Fast，静态图片可用 Deep

    NSError *error = nil;
    QCQRResult *result = QCQRDecode(cgImage, &options, &error);
    CGImageRelease(cgImage);
    if (result.decoded) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSLog(@"扫码结果：%@", result.text);
        });
    }
}

@end
```

`QCScannerOverlayView` 负责遮罩、四角取景框、循环扫描线与识别加载遮罩（`showLoadingWithMessage:` / `hideLoading`）；相机采集、权限处理、结果提示与页面关闭由宿主自行控制。标准页已内置相机权限引导、手电筒、相册选图与 Toast，除非有特殊 UI 需求，优先使用 `QCScannerViewController`。

### 可选模块：混合扫码

`MixedScanner` subspec 提供独立页面 `QCMixedScannerViewController`，在一个相机页里识别全部支持的码类：QR Code、一维码（EAN-13 / UPC-A / Code 128 / Code 39 / ITF / Codabar）、矩阵二维码（PDF417 / Data Matrix / Aztec）、MaxiCode；相册静态图额外尝试隐藏式水印提取。页面不依赖也不改动 `QCScannerViewController` 等独立扫描页，未接入 `MixedScanner` 的宿主不受任何影响。

```objc
#import <QcoreScanKit/QcoreScanKit.h> // 安装 MixedScanner 后自动导入

QCMixedScannerViewController *scanner = [[QCMixedScannerViewController alloc] init];
scanner.continuousScan = YES;            // 连续扫描，默认 NO（识别首个结果后自动关闭）
scanner.continuousScanInterval = 1.5;    // 连续扫描间隔（秒）
scanner.frameTimeBudget = 0.15;          // QR / TwoD / OneD 单阶段预算（秒）
scanner.albumMultiCodeEnabled = YES;     // 相册多码识别开关，默认 NO；仅返回首个有效结果，设为 YES 开启多码
scanner.albumMaxResults = 8;             // 相册最多返回结果总数（1–16），默认 8
scanner.albumDecodeTimeBudget = 15.0;    // 相册静态图总预算（秒）
scanner.modalPresentationStyle = UIModalPresentationFullScreen;

// 统一回调；主线程执行；识别成功与取消共用。
__weak typeof(self) weakSelf = self;
scanner.resultsHandler = ^(NSArray<QCMixedScanResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
    if (event == QCScanCallbackEventCancelled) {
        return; // 用户取消
    }
    QCMixedScanResult *result = results.firstObject;
    if (!result) {
        return;
    }
    weakSelf.resultLabel.text = [NSString stringWithFormat:@"%@：%@", result.symbologyName, result.text];

    // 按码类读取子模块原始结果（版本、角点、模式、置信度等）。
    switch (result.kind) {
        case QCMixedScanCodeKindQRCode: {
            QCQRResult *qr = (QCQRResult *)result.rawResult;
            NSLog(@"QR v%d ec=%@ text=%@", qr.version, qr.ecLevel, qr.text);
            break;
        }
        case QCMixedScanCodeKindOneD: {
            QC1DResult *oneD = (QC1DResult *)result.rawResult;
            NSLog(@"OneD symbol=%ld addon=%@ text=%@",
                  (long)oneD.symbology, oneD.addonText, oneD.text);
            break;
        }
        case QCMixedScanCodeKindTwoD: {
            QC2DResult *twoD = (QC2DResult *)result.rawResult;
            NSLog(@"TwoD symbol=%ld orientation=%.1f text=%@",
                  (long)twoD.symbology, twoD.orientation, twoD.text);
            break;
        }
        case QCMixedScanCodeKindMaxiCode: {
            QCMaxiCodeResult *maxi = (QCMaxiCodeResult *)result.rawResult;
            NSLog(@"MaxiCode mode=%ld text=%@", (long)maxi.mode, maxi.text);
            break;
        }
        case QCMixedScanCodeKindWatermark: {
            QCWatermarkResult *wm = (QCWatermarkResult *)result.rawResult;
            NSLog(@"Watermark confidence=%.2f text=%@", wm.confidence, wm.text);
            break;
        }
    }
};
[self presentViewController:scanner animated:YES completion:nil];
```

代理方式：

```objc
@interface MixedDemoViewController () <QCMixedScannerViewControllerDelegate>
@end

- (void)openMixedScannerWithDelegate {
    QCMixedScannerViewController *scanner = [[QCMixedScannerViewController alloc] init];
    scanner.delegate = self;
    [self presentViewController:scanner animated:YES completion:nil];
}

- (void)mixedScannerViewController:(QCMixedScannerViewController *)scanner
                didReceiveResults:(NSArray<QCMixedScanResult *> * _Nullable)results
                           source:(QCScanResultSource)source
                            event:(QCScanCallbackEvent)event {
    if (event == QCScanCallbackEventCancelled) {
        NSLog(@"混合扫码已取消");
        return;
    }
    for (QCMixedScanResult *result in results) {
        NSString *display = result.addonText.length > 0
            ? [NSString stringWithFormat:@"%@（附加码 %@）", result.text, result.addonText]
            : result.text;
        NSLog(@"[%@] %@", result.symbologyName, display);
    }
}
```

- 回调结果 `QCMixedScanResult` 包含 `kind`（`QRCode` / `OneD` / `TwoD` / `MaxiCode` / `Watermark`）、`symbologyName`、`text`、`addonText`（一维码附加码）与 `rawResult`（对应子模块原始结果，可按类型取版本、角点等详情）。
- 实时帧调度：每帧都优先以 Fast 模式尝试 QR，未命中时在后续帧轮转调度单个二级解码器（TwoD → OneD → TwoD → OneD → MaxiCode），避免每帧同时跑全部解码器拖慢预览；每个阶段使用 `frameTimeBudget`（默认 0.15s），MaxiCode 低频轮转，不进入 QR 热路径。
- 相册静态图：在 `albumDecodeTimeBudget`（默认 15s）内依次尝试 QR（Deep）、TwoD、OneD、MaxiCode 与水印提取，汇总全部命中结果并按码类+码值去重；`albumMultiCodeEnabled` 默认 `NO`，按上述优先级只返回首个有效结果，设为 `YES` 开启多码；`albumMaxResults` 默认 `8`（1–16），限制结果总数，达到上限后提前结束剩余码类识别，减少无效耗时；读取与识别期间显示全屏加载遮罩、旋转指示器与「正在识别图片中的全部码类…」提示，并拦截重复操作。
- `resultsHandler`：统一回调（`NSArray<QCMixedScanResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event`）；识别成功时相机实时扫码返回单元素数组，相册识别返回全部码类结果；取消时 `results` 为 `nil`、`event` 为 `QCScanCallbackEventCancelled`。
- 取景框默认最大宽度 340pt、高度 300pt（高度同时不超过屏幕高度的 34%），比其它独立扫码页略大，便于同一画面容纳更多码类；可通过 `scanAreaMaxSide`、`scanAreaHeight`、`scanAreaHorizontalInset` 调整。
- 支持连续扫描、手电筒、相册选图与统一 `resultsHandler` / `delegate` 回调；布局为纯 Frame，适配安全区与暗色模式。
- 宿主需在 Info.plist 中配置 `NSCameraUsageDescription`；Demo 首页「扫码」分组提供「混合扫码（全部码类）」入口，并可在设置页开关显隐；设置页「更多选项」中的「相册多码识别」默认关闭，开启后应用于混合扫码及其他扫码页相册选图与首页图片识别入口；「扫码多码选择」默认关闭，开启后标准二维码扫描页实时同屏多码时显示候选框供用户点选。

### 可选模块：MaxiCode

`MaxiCode` subspec 默认不编译，仅显式添加 `pod 'QcoreScanKit/MaxiCode'` 时可用；核心 API 不依赖 UIKit，独立页面提供相机与相册识别。

```objc
#import <QcoreScanKit/QCMaxiCode.h>
#import <QcoreScanKit/QCMaxiCodeScannerViewController.h>

// 1. 生成 Mode 4（默认）：通用消息
QCMaxiCodeGenerateOptions options = QCMaxiCodeGenerateOptionsDefault();
options.scale = 8;      // 六边形模块宽度（1..32）
options.quietZone = 2;  // 白色静区模块数（0..16）
NSError *error = nil;
NSData *png = QCMaxiCodeGeneratePNGData(@"HELLO-MAXICODE", &options, &error);
NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"maxicode.png"];
BOOL saved = QCMaxiCodeWritePNGDataToFile(@"HELLO-MAXICODE", path, &options, &error);

// 2. 生成 Mode 2：携带结构化邮政信息（Mode 3 使用字符邮编）
QCMaxiCodeGenerateOptions mode2 = QCMaxiCodeGenerateOptionsDefault();
mode2.mode = QCMaxiCodeMode2;
mode2.postalCode = "95101";
mode2.countryCode = 840; // 美国
mode2.serviceClass = 1;
NSData *mode2PNG = QCMaxiCodeGeneratePNGData(@"UPS MESSAGE", &mode2, &error);

// 3. 识别（支持 0° / 90° / 180° / 270°、小角度倾斜与轻微透视，支持正色与反色）
QCMaxiCodeResult *result = QCMaxiCodeDecode(image, &error);
if (result.decoded) {
    NSLog(@"mode=%ld text=%@ corrections=%lu postal=%@ country=%ld service=%ld",
          (long)result.mode, result.text, (unsigned long)result.corrections,
          result.postalCode, (long)result.countryCode, (long)result.serviceClass);
}

// 4. 独立扫描页（相机 + 相册 + 连续扫描）
QCMaxiCodeScannerViewController *scanner = [[QCMaxiCodeScannerViewController alloc] init];
scanner.continuousScan = NO;
scanner.titleText = @"扫描 MaxiCode";
scanner.hintText = @"将 MaxiCode 完整放入框内，即可自动扫描";
scanner.resultsHandler = ^(NSArray<QCMaxiCodeResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
    if (event == QCScanCallbackEventCancelled) {
        return;
    }
    for (QCMaxiCodeResult *scanResult in results) {
        NSLog(@"扫描到 MaxiCode：%@", scanResult.text);
    }
};
scanner.modalPresentationStyle = UIModalPresentationFullScreen;
[self presentViewController:scanner animated:YES completion:nil];
```

- Mode 2 / 3 可通过 `postalCode`、`countryCode`、`serviceClass` 携带结构化邮政信息。
- 复杂场景解码：先做全局 Otsu 二值化；识别失败时自动切换局部自适应阈值（积分图均值），候选区域定位支持细/标准/粗三档网格多尺度扫描，并对候选区域依次尝试 0°/90°/270°、±3°~±15° 小角度旋转、轻微剪切与上下宽度差 ≤16% 的梯形透视矫正；同时保留反色识别与 180° 行错位采样兼容。
- 独立扫描页：`QCMaxiCodeScannerViewController`，支持相册选图（识别成功与取消统一通过 `resultsHandler` 回调）、手电筒与连续扫描，相册读取与识别期间显示加载遮罩与指示器，不影响 `QCScannerViewController` 默认链路；相机帧优先裁剪扫描框 ROI 解码，失败后回退整帧，并按清晰度缓存最佳帧，连续 8 帧失败重试最佳帧、12 帧失败自动 2x 变焦重试、18 帧且清晰度偏低时提示保持稳定等待对焦、30 帧失败给出靠近/稳定提示，识别成功触发触觉反馈；会话启动时配置中心连续自动对焦与连续自动曝光。
- 性能参考（Apple Silicon macOS，Release 编译、720×1280 灰度帧）：正常场景约 3.0ms，±12° 倾斜场景约 3.2~5.5ms，空白帧约 6.5ms；倾斜/剪切/透视矫正只在精准解码失败后触发，不影响正常帧路径。
- 当前限制：强透视、曲面弯折、严重遮挡或过小码仍可能无法识别；相机扫描页建议保持平稳、让码完整落入扫描框，弱光时开启手电筒。
- 测试图位于 `TestImages/maxicode_*.png`。

### 可选模块：水印码

`Watermark` subspec 采用隐藏式 8×8 DCT 中频系数差分嵌入（magic、version、长度、payload、CRC16-CCITT），通过多分块投票与 CRC 校验提取；默认不编译，不影响默认扫码链路。

- 载荷不超过 26 个 UTF-8 字节时使用旧版 256-bit 帧（version = 1），保持对既有水印图与 `TestImages/watermark_carrier*.{png,jpg}` 的完全兼容；
- 载荷为 27–58 个 UTF-8 字节时自动切换为 512-bit 扩容帧（version = 2），容量约提升一倍（中文约 19 字），解码端在同一轮 DCT 扫描中同时累计两套投票并依次校验，旧图与新图均可提取。

```objc
#import <QcoreScanKit/QCWatermark.h>
#import <QcoreScanKit/QCWatermarkViewController.h>

// 1. 生成 600×600 载体图并嵌入水印（示例使用扩容载荷，UTF-8 最多 58 字节）
QCWatermarkOptions options = QCWatermarkOptionsDefault();
options.strength = 28.0; // 默认 24，允许 8..64；越大越抗压缩
NSError *error = nil;
NSString *payload = @"bridge-inspect-2026-12-25-上海浦东"; // 约 33 字节，自动使用 512-bit 扩容帧
NSData *png = QCWatermarkGeneratePNGData(payload, 600, 600, &options, &error);
NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"watermark.png"];
BOOL saved = QCWatermarkWritePNGDataToFile(payload, path, 600, 600, &options, &error);

// 2. 从图片提取（同尺寸最优先，失败自动尝试旋转与缩放回退）
QCWatermarkResult *result = QCWatermarkExtract(image, &error);
if (result.valid) {
    NSLog(@"水印文本=%@ confidence=%.2f blocks=%lu",
          result.text, result.confidence, (unsigned long)result.blockCount);
} else {
    NSLog(@"未提取到有效水印：%@", error.localizedDescription ?: @"未知原因");
}

// 3. 独立页面：支持相册提取、拍照提取、输入文本生成、预览与保存到相册
//    拍照提取使用系统相机拍摄原始分辨率照片，宿主需在 Info.plist 配置 NSCameraUsageDescription。
QCWatermarkViewController *wmPage = [[QCWatermarkViewController alloc] init];
wmPage.completion = ^(QCWatermarkResult * _Nullable extracted) {
    if (extracted.valid) {
        NSLog(@"页面提取到水印：%@", extracted.text);
    }
};
[self presentViewController:wmPage animated:YES completion:nil];
```

- 载荷上限 58 个 UTF-8 字节（`QCWatermarkMaxPayloadBytes`，约 19 个汉字）；不超过 26 字节沿用旧版 256-bit 帧（`QCWatermarkLegacyMaxPayloadBytes`，最小载体 128×128 / 256 个 8×8 分块），27–58 字节使用 512-bit 扩容帧（最小载体 192×192 / 512 个 8×8 分块）。支持 PNG 及 JPEG（实测质量 0.7 以上）。
- 水印提取优先按原尺寸对齐提取；失败时自动尝试 90° / 180° / 270° 四分旋转回退，以及 0.5x ~ 2.0x 常用等比缩放（经 8×8 分块重采样后做四方向尝试）回退；独立页面提取在后台队列执行，不阻塞主线程。
- 性能参考（Apple Silicon macOS，Release 编译）：600×600 载体原尺寸提取约 9ms；90°~270° 旋转回退约 12~25ms；缩放回退约 90~135ms。
- 当前限制：大幅裁剪导致分块相位错位、强透视、弯曲或二次压缩严重失真的图片仍可能提取失败。
- 独立页面：`QCWatermarkViewController`，支持相册选图提取、相机拍照提取（系统相机拍摄原图后走 `QCWatermarkExtract`，适合实时扫码难以覆盖的高分辨率静态图）、输入文本生成、预览与保存到相册；页面现在会链接 `AVFoundation` 做相机权限引导，宿主需配置 `NSCameraUsageDescription`。
- 测试图位于 `TestImages/watermark_carrier.png` 与 `TestImages/watermark_carrier_jpeg80.jpg`。

## 资源与图片说明

- `QcoreScanKit/Assets` 下的 `scankit_back.png`、`light_off.png`、`light_on.png`、`scankit_album.png` 由 `QcoreScanKit.podspec` 的 `resource_bundles` 与 `PrivacyInfo.xcprivacy` 一起打包为统一资源包 `QcoreScanKit.bundle`，避免与宿主工程同名图片冲突。
- 图片加载已从 `QCScannerViewController` 抽离到 `QCScannerResource.h/.m`；通过 `NSBundle (QCScannerResource)` 分类定位资源包：`+[NSBundle bundleForClass:]` 查找 `QcoreScanKit.bundle`，找不到时兼容主 bundle。
- 图标通过 `UIImage (QCScannerResource)` 分类读取：先按 `name@2x.png` / `name@3x.png` / `name.png` 在资源包内查找并用 `imageWithContentsOfFile:` 加载，找不到时再回退 `[UIImage imageNamed:name]` 兼容宿主同名图片覆盖；同时提供 `qc_scannerSymbolNamed:pointSize:` 与 `qc_scannerFittedImage:maxSize:`。
- 资源包缺失或图片读取失败时自动回退系统 SF Symbols，不会出现空白按钮或崩溃。
- 返回按钮默认读取资源包 `scankit_back.png` 返回箭头（支持自定义图片与标题）；半透明遮罩、四角取景框、扫描线全部由 `CoreGraphics` / `CAShapeLayer` 绘制。
- 页面采用 Frame 手动布局，不依赖 xib / storyboard。
- 宿主如果没有相机或相机权限被拒绝，页面会展示权限引导，并保留相册选图入口。

## 核心 API

公开头文件为 `QCore.h` / `QCQR.h` / `QCQRCodec.h` / `QC1D.h` / `QC2D.h` / `QCMaxiCode.h` / `QCWatermark.h`（`#import <QcoreScanKit/QcoreScanKit.h>` 会自动导入已安装模块的头文件；仅接入 OneD / TwoD / MaxiCode / Watermark 时可分别单独 `#import <QcoreScanKit/QC1D.h>` / `QC2D.h` / `QCMaxiCode.h` / `QCWatermark.h`）。

### 图片解码

```objc
NSError *error = nil;

// 1. CGImageRef 直接解码单个二维码
QCQRResult *result = QCQRDecode(cgImage, NULL, &error);

// 2. 内存图片数据（PNG / JPEG / GIF 等）解码，自动处理 JPEG EXIF Orientation
NSData *imageData = [NSData dataWithContentsOfFile:imagePath];
QCQRResult *one = QCQRDecodeData(imageData, NULL, &error);
NSArray<QCQRResult *> *all = QCQRDecodeAllData(imageData, NULL, &error);

// 3. UIImage 便捷分类
UIImage *image = [UIImage imageWithData:imageData];
QCQRResult *fromUIImage = [image qc_decodeQRCodeWithError:&error];
NSArray<QCQRResult *> *allFromUIImage = [image qc_decodeQRCodeResultsWithError:&error];

if (result.decoded) {
    NSLog(@"text=%@ version=%d ec=%@", result.text, result.version, result.ecLevel);
}
```

- `QCQRDecode` / `QCQRDecodeData` 返回第一个成功解码的结果，未找到时返回 `QCoreErrorNotFound`。
- `QCQRDecodeAll` / `QCQRDecodeAllData` 返回全部结果；未找到时为空数组，图片读取失败时返回 `nil` 并写入 `QCoreErrorImageRead`。
- `QCQROptions.multi` 控制是否尝试多码，`maxResults` 限制返回数量；`QCQROptionsDefault()` 默认多码模式。

### 一维码识别（OneD）

```objc
#import <QcoreScanKit/QC1D.h> // 仅接入 pod 'QcoreScanKit/OneD' 时使用该头文件

QC1DOptions options = QC1DOptionsDefault();
options.multi = YES; // 多码场景；默认 NO 只返回首个结果
options.maxResults = 4;
options.timeBudgetMs = 150; // 可选：限制本次扫描耗时，<= 0 表示不限制
options.enabledTypes = QC1DBarcodeTypeMaskEAN13 |
                       QC1DBarcodeTypeMaskUPCA |
                       QC1DBarcodeTypeMaskCode128 |
                       QC1DBarcodeTypeMaskCode39 |
                       QC1DBarcodeTypeMaskITF |
                       QC1DBarcodeTypeMaskCodabar;

NSError *error = nil;
QC1DResult *result = QC1DDecode(cgImage, &options, &error);
if (result.decoded) {
    NSLog(@"text=%@ addon=%@ symbology=%ld orientation=%.1f",
          result.text, result.addonText, (long)result.symbology, result.orientation);
}

// 图书/期刊业务辅助：ISBN-10→ISBN-13、校验与 ISSN 还原
NSString *isbn13 = QC1DConvertISBN10ToISBN13(@"7-115-42802-6"); // 9787115428028
BOOL validISBN13 = QC1DValidateISBN13(isbn13);
NSString *issn = QC1DISSNFromEAN13(@"9771234567003");          // 12345679
QC1DBookCodeKind kind = QC1DClassifyBookCode(@"978-7-115-42802-8"); // ISBN13

// 多码：返回数组，未识别到时为空数组；也可直接传入 8 位灰度缓冲避免重复转图
NSArray<QC1DResult *> *all = QC1DDecodeAll(cgImage, &options, &error);
```

- 支持码制：`EAN-13`（13 位）、`UPC-A`（首位 0 的 EAN-13 自动按 UPC-A 返回 12 位）、`Code 128`（A/B/C、SHIFT、FNC1 与校验位）、`Code 39`（标准 43 字符与起止符 `*`，兼容宽窄比 2/3）、`ITF / ITF-14`（偶数位数字，14 位按 GTIN-14 校验）、`Codabar`（A/B/C/D 起止符，输出不含起止符的数据文本）。
- EAN-13 / UPC-A 右侧存在 2 位或 5 位附加码时，主码仍输出在 `text`，附加码写入 `addonText`（JSON 为 `addon_text`）；无附加码时为 `nil`。
- ISBN / ISSN 复用 EAN-13 解码：提供 `QC1DNormalizeBookCode`、`QC1DValidateISBN10`、`QC1DConvertISBN10ToISBN13`、`QC1DValidateISBN13`、`QC1DValidateISSN`、`QC1DClassifyBookCode`、`QC1DISSNFromEAN13` 业务辅助函数。
- 每个结果包含 `text`、`addonText`、`rawBytes`、`symbology`、四角 `quad` 与 `orientation`；`enabledTypes` 可只开启需要识别的码制，`timeBudgetMs` 用于控制单次检测预算。
- `QC1DDecode` / `QC1DDecodeAll` 同步执行多角度扫描，视频流或大图建议放在后台队列，并结合 `timeBudgetMs` 控制单帧耗时。
- OneD 模块不依赖 QR 核心与 UIKit，可单独 `pod 'QcoreScanKit/OneD'` 或直接复制 `Core/OneD/` 到其他工程；未接入时 `QCScannerViewController` 默认链路仍只识别 QR Code，性能与识别能力不受影响。
- 一维码相机扫描页 `QC1DScannerViewController` 支持相册多码识别：`albumMultiCodeEnabled` 默认 `NO`（仅返回首个有效结果，设为 `YES` 开启多码），`albumMaxResults` 默认 `8`、范围 `1–16`（最终上限兼容 `scanOptions.maxResults` 的更大值，最高 16），`albumDecodeTimeBudget` 默认 `15.0` 秒（`<= 0` 不限制，超时提示「识别超时，请尝试更清晰的图片」），去重后按上限截断；读取与识别期间显示加载遮罩与指示器，并拦截重复点击；通过统一 `resultsHandler` 或统一 delegate 可获取相机与相册全部结果与取消事件。

### 生成一维码图片（OneD）

```objc
#import <QcoreScanKit/QC1D.h>

NSError *error = nil;
QC1DGenerateOptions options = QC1DGenerateOptionsDefault(); // 静区 10 模块、模块宽 2px、高 80px
options.moduleWidth = 3;
options.height = 100;

// 支持 EAN13 / UPCA / Code128 / Code39 / ITF / Codabar；调用方负责 CGImageRelease
CGImageRef image = QC1DCreateImage(@"690123456789", QC1DBarcodeTypeEAN13, &options, &error);
if (image != NULL) {
    CGImageRelease(image);
}

// 直接生成 PNG 数据或写入文件（原子写入）
NSData *png = QC1DGeneratePNGData(@"Hello-128!", QC1DBarcodeTypeCode128, &options, &error);
NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"code128.png"];
BOOL saved = QC1DWritePNGDataToFile(@"Hello-128!", QC1DBarcodeTypeCode128, path, &options, &error);
```

- 输入规则：EAN-13 支持 12 位自动补校验位或 13 位校验通过；UPC-A 支持 11 位自动补校验位或 12 位校验通过；Code 128 仅 ASCII `0x20..0x7E`，长度 1..160；Code 39 自动转大写，长度 1..100；ITF 支持偶数位数字 4..120，13 位自动补 ITF-14 校验位；Codabar 支持 `0-9-$:/.+`，可自带成对 A–D 起止符，未指定时自动补 `A...A`。
- 选项范围：`quietZone` 0..64、`moduleWidth` 1..16、`height` 1..1024；输出边长最大 16384 像素。
- 错误码：文本规则不符为 `QC1DErrorEncodeInvalidText`，超长为 `QC1DErrorEncodeTooLong`，选项/码制非法为 `QC1DErrorInvalidArgument`，PNG 写入失败为 `QC1DErrorImageWrite`。

生成后回读校验与保存到相册：

```objc
#import <QcoreScanKit/QC1D.h>

NSError *error = nil;
QC1DGenerateOptions options = QC1DGenerateOptionsDefault();
options.moduleWidth = 3;
options.height = 100;

NSData *png = QC1DGeneratePNGData(@"6901234567892", QC1DBarcodeTypeEAN13, &options, &error);
if (png != nil) {
    UIImage *image = [UIImage imageWithData:png];
    QC1DOptions decodeOptions = QC1DOptionsDefault();
    decodeOptions.multi = NO;
    decodeOptions.maxResults = 1;
    decodeOptions.timeBudgetMs = 300;
    QC1DResult *verified = QC1DDecode(image.CGImage, &decodeOptions, &error);
    NSLog(@"OneD 校验：%@ text=%@", verified.decoded ? @"通过" : @"失败", verified.text);
    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil);
}
```

### 二维码识别（TwoD）

```objc
#import <QcoreScanKit/QC2D.h> // 仅接入 pod 'QcoreScanKit/TwoD' 时使用该头文件

QC2DOptions options = QC2DOptionsDefault();
options.multi = YES; // 多码场景；默认 NO 只返回首个结果
options.maxResults = 4;
options.timeBudgetMs = 300; // 可选：超过预算返回 QC2DErrorTimeout；<= 0 不限制
options.enabledTypes = QC2DBarcodeTypeMaskPDF417 |
                       QC2DBarcodeTypeMaskDataMatrix |
                       QC2DBarcodeTypeMaskAztec;

NSError *error = nil;
QC2DResult *result = QC2DDecode(cgImage, &options, &error);
if (result.decoded) {
    NSLog(@"text=%@ symbology=%ld orientation=%.1f",
          result.text, (long)result.symbology, result.orientation);
}

// 多码：返回数组，未识别到时为空数组并填充 QC2DErrorNotFound
NSArray<QC2DResult *> *all = QC2DDecodeAll(cgImage, &options, &error);
// 也可直接传入 8 位灰度缓冲，避免重复转图
QC2DResult *grayResult = QC2DDecodeGray(gray, width, height, bytesPerRow, &options, &error);
```

- 支持码制：`PDF417`（`QC2DBarcodeTypePDF417`）、`Data Matrix`（`QC2DBarcodeTypeDataMatrix`，ECC 200）、`Aztec`（`QC2DBarcodeTypeAztec`）。
- 结果包含 `text`、`rawBytes`、`symbology`、四角 `quad`（TL/TR/BR/BL，图像像素坐标）与 `orientation`（度，(-180, 180]）；`enabledTypes` 可只开启需要的码制，`timeBudgetMs` 控制单次识别预算。
- TwoD 模块基于系统 `Vision` 框架，独立于 QR 核心与 OneD，可单独 `pod 'QcoreScanKit/TwoD'` 或直接复制 `Core/TwoD/` 到其他工程；未调用 `QC2D*` API 时不会进入 QR / OneD 识别链路，现有识别能力与效率不受影响。
- 测试图片与校验脚本见 `TestImages/TwoD/`（PDF417 / Data Matrix / Aztec、90° 旋转与空白负样本）。
- 内部实现：PDF417 / Data Matrix / Aztec 码图生成实现位于 `Core/TwoD/QC2DEncode.h`，这是内部 header-only 文件，仅由 `QC2D.m` 包含一次，内部辅助函数统一使用 `static inline`；公开函数声明继续保留在 `QC2D.h`，导出符号与外部调用方式不变。
- 实时相机扫描可使用 `QC2DScannerViewController`：直接读取 AVCapture Y 平面并调用 `QC2DDecodeGrayAll`，支持连续扫描、码制筛选、手电筒与相册多码选图；`albumMultiCodeEnabled` 默认 `NO`（仅返回首个有效结果，设为 `YES` 开启多码），`albumMaxResults` 默认 `8`、范围 `1–16`（最终上限兼容 `scanOptions.maxResults` 的更大值，最高 16），`albumDecodeTimeBudget` 默认 `15.0` 秒（`<= 0` 不限制，超时提示「识别超时，请尝试更清晰的图片」），去重后按上限截断；相册读取与识别期间显示加载遮罩与指示器，通过统一 `resultsHandler` 可获取相机与相册全部结果与取消事件，与 `QCScannerViewController` / `QC1DScannerViewController` 链路相互独立。

### 生成二维码图片（TwoD）

```objc
#import <QcoreScanKit/QC2D.h>

NSError *error = nil;
QC2DGenerateOptions options = QC2DGenerateOptionsDefault(); // 模块放大 4px、静区 4 模块
options.scale = 5;

// PDF417 / Aztec 使用系统 CoreImage 生成；Data Matrix 使用内置 ECC 200 编码器
CGImageRef dmImage = QC2DCreateImage(@"HELLO-DATA-MATRIX", QC2DBarcodeTypeDataMatrix, &options, &error);
if (dmImage != NULL) {
    CGImageRelease(dmImage);
}

NSData *pdfPng = QC2DGeneratePNGData(@"HELLO PDF417", QC2DBarcodeTypePDF417, &options, &error);
NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"aztec.png"];
BOOL saved = QC2DWritePNGDataToFile(@"HELLO AZTEC", QC2DBarcodeTypeAztec, path, &options, &error);
```

- Data Matrix 内置 ECC 200 编码器支持 10×10 到 52×52 全部标准正方形符号（数据容量 3..204 码字，52×52 使用双 Reed-Solomon 块交错）；非 ASCII 文本自动写入 ECI 26，生成图片可被现有 TwoD 解码链路回读。
- PDF417 / Aztec 使用 `CIPDF417BarcodeGenerator` / `CIAztecCodeGenerator`，输出按整数倍最近邻放大并补白色静区。
- 选项范围：`scale` 1..32、`quietZone` 0..64；输出边长最大 16384 像素。
- 错误码：文本为空/非法为 `QC2DErrorEncodeInvalidText`，超出容量为 `QC2DErrorEncodeTooLong`，选项/码制非法为 `QC2DErrorInvalidArgument`，系统生成器不可用为 `QC2DErrorUnavailable`，PNG/文件写入失败为 `QC2DErrorImageWrite`。
- 解码结果文本对未声明 ECI 的 UTF-8 载荷（常见于 PDF417 / Aztec）会做一次安全归一化：若 Vision 按 Latin-1 返回的字节可还原为合法 UTF-8，则恢复为原始中文文本。

生成后回读校验与保存到相册：

```objc
#import <QcoreScanKit/QC2D.h>

NSError *error = nil;
QC2DGenerateOptions options = QC2DGenerateOptionsDefault();
options.scale = 5;

NSData *png = QC2DGeneratePNGData(@"HELLO DATA MATRIX", QC2DBarcodeTypeDataMatrix, &options, &error);
if (png != nil) {
    UIImage *image = [UIImage imageWithData:png];
    QC2DOptions decodeOptions = QC2DOptionsDefault();
    decodeOptions.multi = NO;
    decodeOptions.maxResults = 1;
    decodeOptions.timeBudgetMs = 500;
    QC2DResult *verified = QC2DDecode(image.CGImage, &decodeOptions, &error);
    NSLog(@"TwoD 校验：%@ text=%@", verified.decoded ? @"通过" : @"失败", verified.text);
    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil);
}
```

### 生成 QR Code 图片

```objc
NSError *error = nil;

// 默认选项：M 级纠错、自动版本、4 模块静区、300×300 像素
CGImageRef cgImage = QCQRCreateImage(@"https://example.com", NULL, &error);
if (cgImage != NULL) {
    // 调用方拥有所有权，使用完必须释放
    CGImageRelease(cgImage);
}

// 自定义纠错等级、版本与尺寸
QCQRGenerateOptions opts = QCQRGenerateOptionsDefault();
opts.errorCorrectionLevel = QCQRErrorCorrectionLevelH;
opts.version = 0;          // 0 = 自动选择最小版本；1..40 可强制指定
opts.quietZone = 4;        // 四周白色静区模块数
opts.pixelSize = 512;      // 目标输出边长（像素）

// 进阶选项：版本范围、手动掩码、版本不变时自动提升纠错等级
opts.minVersion = 0;              // 自动选版本时的最小版本，0 = 1
opts.maxVersion = 0;              // 自动选版本时的最大版本，0 = 40
opts.maskPattern = -1;            // -1 = 自动评估 8 种掩码；0..7 = 强制指定掩码
opts.boostErrorCorrection = YES;  // 不增大版本的前提下尽量提升 L→M→Q→H
CGImageRef customImage = QCQRCreateImage(@"订单 20261218", &opts, &error);

// 直接生成 PNG 数据，便于保存或上传
NSData *pngData = QCQRGeneratePNGData(@"订单 20261218", &opts, &error);

// UIImage 便捷分类
UIImage *qrImage = [UIImage qc_imageWithQRText:@"https://example.com" error:&error];
UIImage *largeImage = [UIImage qc_imageWithQRText:@"https://example.com"
                                  correctionLevel:QCQRErrorCorrectionLevelH
                                             size:512.0
                                            error:&error];
```

### 配置示例：设置图片大小并直接保存

```objc
NSError *error = nil;

// 1. 配置生成选项：输出 600×600 像素、Q 级纠错、4 模块静区、自动版本
QCQRGenerateOptions options = QCQRGenerateOptionsDefault();
options.errorCorrectionLevel = QCQRErrorCorrectionLevelQ;
options.version = 0;       // 0 = 自动选择最小版本；也可指定 1..40
options.quietZone = 4;     // 四周白色静区模块数
options.pixelSize = 600;   // 图片边长（像素），范围 1..8192

// 2. 直接生成 PNG 并保存到文件（原子写入，目录需已存在）
NSString *filePath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"qrcode.png"];
if (!QCQRWritePNGDataToFile(@"订单 20261218", filePath, &options, &error)) {
    NSLog(@"生成或保存失败：%@", error.localizedDescription);
}

// 3. 先生成 UIImage，再设置大小后保存
UIImage *qrImage = [UIImage qc_imageWithQRText:@"订单 20261218"
                                       options:&options
                                         error:&error];
if (qrImage != nil) {
    BOOL saved = [qrImage qc_writePNGToFile:filePath error:&error];
    NSLog(@"saved=%@ size=%@", @(saved), NSStringFromCGSize(qrImage.size));
}
```

- 图片大小通过 `QCQRGenerateOptions.pixelSize` 设置，输出为正方形 `pixelSize × pixelSize` 像素（最大 8192）。
- QR 编码器的混合分段动态规划、掩码惩罚评分与纠错等级提升策略参考 Project Nayuki QR Code generator（MIT License）。
- 自动做 Numeric / Alphanumeric / Byte 最优混合分段，例如长数字串或数字+字母数字串会按段切换模式以减小版本；非 ASCII 文本统一使用 UTF-8 Byte 段并在开头写入 ECI 26。
- 掩码选择使用完整的 ISO/IEC 18004 惩罚规则与 1:1:3:1:1 定位图案相似片段检测；可通过 `maskPattern` 强制指定 0..7。
- `version` > 0 时强制指定版本；`version == 0` 时可通过 `minVersion` / `maxVersion` 限制自动选版本的范围。
- `boostErrorCorrection = YES` 时，若当前版本仍能容纳更高纠错等级的数据，会自动提升到最高可行等级（L→M→Q→H），不改变版本与尺寸。
- 模块使用整数像素倍率放大并居中于白色画布，避免缩放发虚；当 `pixelSize` 小于 QR 模块总数时按每模块 1 像素输出，实际边长可能大于设定值。
- 保存图片接口：`QCQRWritePNGDataToFile` 可直接从文本生成并写入文件；`-[UIImage qc_writePNGToFile:error:]` 可将已生成的 `UIImage` 写入文件。
- 文本不能为空；超出 QR 版本 40 容量时返回 `QCoreErrorEncodeTooLong`。
- 参数非法（版本、静区、尺寸、纠错等级越界或文件路径为空）返回 `QCoreErrorInvalidArgument`。
- 文件写入失败返回 `QCoreErrorImageWrite`。
- 非 ASCII 文本自动使用 UTF-8 Byte 段并写入 ECI 26，可被本库解码器及其他支持 ECI 的扫码器还原为原文本。

生成后回读校验、保存到系统相册（宿主需配置 `NSPhotoLibraryAddUsageDescription`）：

```objc
NSError *error = nil;
QCQRGenerateOptions options = QCQRGenerateOptionsDefault();
options.errorCorrectionLevel = QCQRErrorCorrectionLevelM;
options.pixelSize = 600;

NSData *png = QCQRGeneratePNGData(@"https://example.com/pay?id=2026", &options, &error);
if (png != nil) {
    // 回读校验：确认生成图片可被本库解码。
    QCQRResult *verified = QCQRDecodeData(png, NULL, &error);
    if (verified.decoded) {
        NSLog(@"校验通过：%@（版本 %d，纠错 %@）", verified.text, verified.version, verified.ecLevel);
    }
    UIImage *image = [UIImage imageWithData:png];
    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil);
}

// 也可以直接生成 CGImage 后自行写入相册或文件。
CGImageRef cgImage = QCQRCreateImage(@"订单 20261223", &options, &error);
if (cgImage != NULL) {
    UIImage *image = [UIImage imageWithCGImage:cgImage];
    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil);
    CGImageRelease(cgImage);
}
```

### 识别强度与鲁棒性（斜拍 / 遮挡 / 重污损 / 反光 / 褶皱 / 远距离小码）

`QCQROptions.effort` 提供三档识别强度，可按场景在速度与鲁棒性之间取舍：

| 档位 | 说明 | 适用场景 |
| --- | --- | --- |
| `QCDetectorEffortFast` | 仅启用基础检测与解码链路，不追加恢复任务 | 实时视频帧、低延迟场景 |
| `QCDetectorEffortBalanced` | 默认档位；在基础链路后追加自适应二值化、Sauvola、去斑（中值滤波）、背景照度归一化等恢复任务；启用模块多点投票采样、平坦/反光洗白遮挡擦除恢复、网格亚像素平移；反光场景增加高光归一化与开放外圈定位扫描；褶皱场景增加高密度外边 Coons 兜底；单码模式支持小码整图放大与候选 ROI 裁剪放大 | 常规图片、扫描页默认配置 |
| `QCDetectorEffortDeep` | 在 Balanced 基础上追加 CLAHE、USM 锐化、高光自适应阈值、小窗口折痕阴影归一化；大图无定位图案时执行 2x2 分块放大检索远距离小码；ROI 放大支持更高倍率与额外二值化候选。亮度通道因彩色反光/互补色失真时，静态图片入口（默认/Balanced/Deep）按红/绿/蓝单通道兜底，实时扫描页的 Deep 帧会从相机 NV12 缓冲重建 R/G/B 通道，并在帧存在色度对比时使用独立的彩色兜底短预算 | 相册静态图、重污损 / 低对比度 / 反光 / 褶皱 / 远距离小码图片 |

```objc
QCQROptions opts = QCQROptionsDefault();
opts.effort = QCDetectorEffortDeep; // 实时视频可结合扫描页自适应策略，简单场景无需固定 Deep
opts.timeBudgetMs = 150.0;          // 可选：本次检测时间预算（毫秒），<= 0 表示不限制
QCQRResult *result = QCQRDecode(cgImage, &opts, &error);
```

`QCQROptions.timeBudgetMs`（对应 `QCDetectorOptions.timeBudgetMs`）用于限制单次检测耗时：检测器会在定位图案处理、级联任务、ROI 救援、放大/分块救援与 Otsu 回退等检查点判断截止时间，超时后尽快返回当前已识别结果；文件/图像/数据入口在彩色通道兜底时会共享同一份总预算，预算耗尽后不再继续尝试剩余通道；非 Fast 档（默认/Balanced/Deep）文件/内存数据入口只解码一次图片，先提取亮度通道，亮度未解码时再按需懒加载红/绿/蓝单通道，避免重复 ImageIO 解码与不必要的四通道提取；Fast 档保持单通道快速路径。实时扫描页面在 Deep 帧亮度解码失败且帧存在色度对比时，再按 R/G/B 单通道尝试恢复（复用通道缓冲；`Auto` 模式 Deep 帧默认 300ms 预算，并为彩色兜底保留独立短预算，避免被亮度深搜耗尽）。默认值为 `0`（不限制），相册静态图可保持默认。检测入口会先做一次低成本的纯噪声预筛（按 64x64 全分辨率窗口检查局部平滑区域，并结合整体平滑比例、平均差分与直方图集中度联合判断），仅当整图不存在任何局部结构时才判定为均匀随机噪声并直接返回空结果，避免 `Deep` 档在无结构噪声上执行大量无效候选恢复任务，同时不会误杀噪声背景上的局部二维码；`Balanced` / `Deep` 档相互独立的二值化与恢复任务（自适应阈值、Sauvola、去斑、背景归一化、反光/CLAHE/锐化/折痕恢复等）会按 CPU 核心数并行执行（最多 4 路），再按固定任务顺序合并结果，保持既有输出确定性，并同步传播时间预算与取消标记。图像处理底层接入 Accelerate/vImage：3x3 高斯模糊使用 `vImageConvolve_Planar8` 向量化卷积，USM 锐化复用该模糊结果，全局 Otsu 直方图使用 `vImageHistogramCalculation_Planar8`；背景照度归一化按行并行执行，并已在 podspec 中声明 `Accelerate` 系统框架依赖。扫描页通过 `os_signpost`（Points of Interest 日志）记录 `FrameProcessed`、`ROIDecode`、`FullDecode` 事件，并公开只读属性 `lastFrameProcessingDuration` 便于业务方监控耗时；测试套件包含 1920x1080 与 4000x3000（12MP）大图 Fast 解码耗时及物理内存增量回归测试。

说明：

- 所有恢复解码结果仍必须通过 Reed-Solomon 校验；对大面积平坦遮挡、反光洗白的激进擦除修复仅在格式信息仍可信（格式信息副本汉明距离 ≤ 1）时启用。
- 对纠错量较大的解码结果追加定位图案/对齐图案结构校验，避免错误版本网格或过度擦除经 RS 纠成另一个合法码字而产生误识别。
- 反光标使用高光感知局部对比归一化（`QCGlareNormalize`）与反光洗白区域低置信擦除；褶皱使用 17 站点未平滑 Coons 外边兜底；远距离小码在 `Balanced` 起单码/多码均支持 ROI 放大，`Deep` 支持大图分块放大与多通道兜底。
- 多码模式（`multi = YES`）对候选集合做两项不影响识别能力的加速：① 按候选版本沿时序图案逐模块单点采样，水平与垂直均呈明暗交替的候选（模块网格与真实码一致）优先处理，使有限时间预算内先解出真实码；② 候选区域包住已解码码的定位图案，或三个定位图案分别属于两个及以上已解码码时，判定为跨码拼接的伪候选直接跳过，不再做整网格采样。两项都只调整处理顺序或跳过不可能解码的候选，单码模式与静态图 不限预算下的识别结果保持不变。
- `HybridBinarizer` 在计算局部阈值权重时忽略纯白（`min >= 240`）与深黑（`max <= 64`）低动态背景块，避免大面积留白、黑边或纯黑模块污染 5x5 阈值平均；实时扫描页对四周存在大留白的画面会裁剪出内容区域做一次快速 `Fast` 兜底解码，并将结果坐标映射回原始帧，提升低对比码、带白边/黑边码在视频流中的可识别率。
- 原有检测顺序、返回结构与 `QCDetectorEffortFast` 基础链路保持不变，不会削弱既有识别能力。

### 强曲面 / 扭曲兜底与视频流增强（畸变证据 + 局部网格/TPS + 最佳帧 + 自动变焦）

在保留“多假设分级 + 逆映射采样 + 自研 Reed-Solomon 校验”主干的基础上，新增以下增强；所有新增路径只在既有路径失败后按条件追加，不替换或缩短既有恢复链路：

- **轻量畸变证据软先验**：由三个定位图案的角点局部朝向一致性、定位中心三角形直角偏离/腿比、三者模块尺寸差异以及右下对齐点相对三定位外推的残差，计算 `curvature` / `perspective` / `alignmentResidual` 等证据，仅用于当前候选内部的 Tier 尝试顺序与 TPS 门控，不做硬分类；证据不足时保持默认 `Coons → 参数形变 → 折叠` 顺序，`Fast` 档不额外增加既有链路成本。
- **局部控制网格 / 正则化 TPS 兜底（Tier 6）**：复用轴向扫描 + 鲁棒 Chebyshev 拟合得到的 33 站点平滑外边界，沿四边等间隔取 9 个控制点（共 32 个）并按需加入右下对齐点 `(dim-6.5, dim-6.5)`；在归一化模块坐标下求解带 `λ=1e-4` 正则项的薄板样条（`φ(r)=0.5*r²*log(r²)`），直接按模块中心逆映射到原灰度图采样并送 RS 校验，不做整图二次重采样。先尝试带对齐锚点模型，失败退回纯边界模型；仅当存在曲率/对齐残差证据、候选定位得分足够且未超时时执行，`Fast` 档最多 1 次，`Balanced`/`Deep` 也设有上限，避免复杂背景和负样本耗时失控。
- **视频流多帧最佳 ROI 补丁**：实时扫描页为最近最多 3 个未识别 ROI 维护历史最佳清晰度灰度补丁（稀疏中心差分梯度能量评估，清晰度超过 1.02 倍才替换，单补丁长边不超过 384 像素，超过 6 帧淘汰）；当前帧 ROI 解码失败后在单次 30ms 限制内回查最佳补丁（每帧最多 2 次），结果四边形自动映射回当前帧，成功后清空补丁。用于缓解运动模糊、瞬时失焦或反光闪烁导致的单帧退化。
- **自动短时变焦重试**：`Auto` 模式下连续 6 帧未识别且仍有候选时，按 `1.5x → 2.0x → 复位` 分级变焦重试（每级约 2 秒，复位后约 2 秒冷却），识别成功或连续无候选 10 帧立即复位；不改变手动变焦/多码手动选择行为，严重发热时禁用。
- **测试图片总览**：`TestImages/CATALOG.md` 汇总全部测试图片缩略图与对应码值（QR / OneD / TwoD / MaxiCode / 水印码）。
- **效率评估（53 张 `TestImages` 全量 `568/568` 项通过）**：相比改动前基线，`single_mode` 全档位耗时中位数差约 `-0.01 ms`，P95 比值约 `1.14`（主要来自失败候选上追加的少量 TPS 尝试）；`52_normal_on_dark_scene_1080p`、`53_real_bridge_photo`、`16_curved_surface` 等关键样本耗时与基线基本持平（如 `52` Fast `22.8 → 22.9 ms`，`53` Deep `35.0 → 35.5 ms`）。TPS 对低可信候选增加 `(ctx.plausible || set.score >= 0.88)` 门控，避免在暗场景等非曲面候选上产生无效开销。

## Bench 与 CLI 使用

仓库内置两个 macOS 命令行工具，均直接链接 `QCore` 静态库、不编入 Pod：

- `qore`（`CLI/main.m`）：命令行 QR 解码工具，支持单文件、目录递归、JSON 输出与 stdin 批处理。
- `qore-bench`（`Bench/main.m`）：基准评测工具，支持 Synthetic 清单与 BoofCV 数据集两种基准模式。

> 两个工具当前封装的是 QR 核心（`QCQR.h`）；OneD / TwoD / MaxiCode / 水印码请使用库 API 或对应扫描页。仓库未内置 Bench 基准数据集，需按下方目录结构自行准备。

### 构建

在仓库根目录执行（Release 构建计时更接近实际性能）：

```bash
# CLI：产物位于 build/Build/Products/Release/qore
xcodebuild -project QcoreScanKit.xcodeproj -scheme qore -configuration Release \
  -destination 'platform=macOS' -derivedDataPath build build

# Bench：产物位于 build/Build/Products/Release/qore-bench
xcodebuild -project QcoreScanKit.xcodeproj -scheme qore-bench -configuration Release \
  -destination 'platform=macOS' -derivedDataPath build build
```

以下示例假设已设置：

```bash
CLI=build/Build/Products/Release/qore
BENCH=build/Build/Products/Release/qore-bench
```

### CLI（qore）

基本用法：

```bash
# 解码单张图片
"$CLI" TestImages/03_clean_v4_byte_url.png

# 递归扫描目录（仅收集 png / jpg / jpeg / gif），按路径字典序输出
"$CLI" TestImages

# 同时传入多个文件或目录
"$CLI" TestImages/01_clean_v1_numeric.png TestImages/03_clean_v4_byte_url.png
```

文本输出格式：

```text
TestImages/03_clean_v4_byte_url.png [0] DECODED (9.03ms): https://example.com/qcore/scan?id=2026
```

- `[0]` 为同一图片中的结果序号；`DECODED` 表示解码成功，`DETECTED` 表示仅检测到疑似码（配合 `-unreadable`）。
- 未识别到结果时输出 `文件路径: (none) [耗时ms]`。
- 文件不存在、读取失败等错误输出到 stderr。

参数：

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `-json` | 关 | 以 JSON 数组输出所有文件的结果；支持单文件与目录 |
| `-multi` | 开 | 多码模式；单码场景可传 `-multi=false` 仅返回首个结果 |
| `-raw` | 关 | 跳过文件入口预处理，直接按亮度通道读取原始灰度后调用灰度解码 |
| `-unreadable` | 关 | 返回未通过 RS 校验的检测结果（文本输出为 `DETECTED`） |
| `-batch-stdin` | 关 | 从 stdin 逐行读取图片路径，固定每行输出一条 JSON（JSON Lines），无需再传 `-json` |
| `-h` / `-help` | — | 打印用法并退出 |
| `--` | — | 结束参数解析，后续内容全部视为路径（支持以 `-` 开头的文件名） |

布尔参数支持 `-flag`、`-flag=true/false`、`-flag=1/0`、`-flag=yes/no`，也支持双横线写法（如 `--json`）。

JSON 输出示例：

```bash
"$CLI" -json TestImages/03_clean_v4_byte_url.png
```

```json
[
  {
    "file": "TestImages/03_clean_v4_byte_url.png",
    "results": [
      {
        "text": "https://example.com/qcore/scan?id=2026",
        "raw_bytes": "aHR0cHM6Ly9leGFtcGxlLmNvbS9xY29yZS9zY2FuP2lkPTIwMjY=",
        "points": [
          {"x": 32, "y": 32},
          {"x": 296, "y": 32},
          {"x": 296, "y": 296},
          {"x": 32, "y": 296}
        ],
        "version": 4,
        "ec_level": "M",
        "orientation": 0,
        "decoded": true
      }
    ],
    "elapsed_ms": 9.03
  }
]
```

结果字段说明：

- `points`：二维码四角坐标（原图像素坐标，顺序为左上、右上、右下、左下）。
- `raw_bytes`：有字节载荷时输出的 Base64 原文，没有则省略。
- `version`：QR 版本号（1–40）；仅 QR 结果输出。`ec_level`：纠错等级（`L` / `M` / `Q` / `H`）。`orientation`：旋转角度（度）。
- `elapsed_ms`：该文件解码耗时（毫秒）；含 `error` 字段时表示读取/解码失败原因。
- 退出码：`0` 成功；`1` 路径不存在；`2` 参数错误或缺少路径。

批处理示例（大目录回归时可显著减少进程启动开销）：

```bash
# 每行一个图片路径，输出 JSON Lines，可直接重定向到文件
find TestImages -type f -name '*.png' | "$CLI" -batch-stdin > qr_results.jsonl

# 单码快速模式 + 批处理
find TestImages -type f -name '*.png' | "$CLI" -batch-stdin -multi=false > qr_single.jsonl
```

### Bench（qore-bench）

用法：

```text
"$BENCH" -synthetic <dir> [-out <outdir>]
"$BENCH" -boofcv <dir>
```

参数：

| 参数 | 说明 |
| --- | --- |
| `-synthetic <dir>` | 运行 Synthetic 基准，读取 `<dir>/manifest.json` |
| `-boofcv <dir>` | 运行 BoofCV 基准，读取 `<dir>/decoding` 与 `<dir>/detection`；若存在 `<dir>/boofcv-v3` 则自动使用该子目录 |
| `-out <outdir>` | Synthetic 失败明细 CSV 输出目录，默认 `benchmark/results`，文件名固定为 `qore_synthetic_failures.csv` |

参数同时支持 `-flag value`、`-flag=value` 与 `--flag value` 写法；`-synthetic` 与 `-boofcv` 可同时传入，按 Synthetic → BoofCV 顺序执行。

#### Synthetic 基准

目录结构：

```text
<dir>/
├── manifest.json
└── 图片文件（manifest 中 filename 指向的文件）
```

`manifest.json` 为数组，每个元素示例：

```json
[
  {
    "filename": "01_clean_v1_numeric.png",
    "scenario": "A1_clean",
    "data_name": "numeric_16",
    "expected": ["0123456789012345"]
  },
  {
    "filename": "30_multi_4_codes.png",
    "scenario": "M1_multi",
    "data_name": "multi_4",
    "expected": ["code-1", "code-2", "code-3", "code-4"]
  }
]
```

- `expected` 可为单个字符串或字符串数组；同一张图解码结果覆盖全部期望值才计为通过。
- 按 `manifest.json` 顺序逐张计数，输出总通过率、平均耗时、按 `scenario` 首字母分类的通过率，以及未达 100% 的场景列表。
- 指定 `-out`（或使用默认目录）会将失败样本写入 `<outdir>/qore_synthetic_failures.csv`，列为 `filename,scenario,data_name,found,decoded,ms`。

运行：

```bash
"$BENCH" -synthetic /path/to/synthetic -out benchmark/results
```

#### BoofCV 基准

目录结构：

```text
<dir>/
├── boofcv-v3/                 # 可选；存在时自动作为数据根目录
│   ├── decoding/
│   │   ├── xxx.png
│   │   └── xxx.txt            # 与图片同名的期望文本
│   └── detection/
│       ├── category_a/
│       │   ├── yyy.png
│       │   └── yyy.txt        # 期望四边形坐标
│       └── category_b/
└── ...
```

- `decoding`：每张图片配同名 `.txt` 期望文本；输出规范化匹配（统一换行并去除首尾空白）与原始精确匹配数量及耗时。
- `detection`：`txt` 支持两种格式：首行为 `SETS` 时每行 8 个数字（4 个角点的 x/y）；否则每行 2 个数字，每 4 行组成一个四边形。按 IoU ≥ 0.3 或双向中心包含匹配预测框与真值框，按分类目录输出图片数、GT 数、解码率、检测率与平均耗时。
- 检测子集使用 `returnUnreadableDetections = YES`，可统计“检测到但未解码”的候选。

运行：

```bash
"$BENCH" -boofcv /path/to/boofcv
```

## 性能基准与回归阈值

`Scripts/run_test_images.m` 对 `TestImages/manifest.json` 中的全部测试图逐档位验证，任一必检项失败即以非 0 退出：

| 检查项 | 说明 | 判定 |
| --- | --- | --- |
| 不限预算正确性 | 文件 API 多码 / 单码 / 内存数据 / CGImage 彩色通道 | `recommended_efforts` 内的档位必须解出全部期望结果 |
| 实时预算正确性 | 多码模式 + 扫描页单帧预算：`Fast` 50ms、`Balanced` 150ms、`Deep` 300ms | `budget_required_efforts` 内的档位必须在预算内解出全部期望结果（50 张图为三档必检，`45` 为 Balanced/Deep，`25` 彩色通道图与负样本不参与） |
| 不限预算耗时上限 | `Fast` ≤ 6000ms、`Balanced` ≤ 8000ms、`Deep` ≤ 12000ms | 超过即失败，防止出现数量级的性能退化；慢速机器可设置环境变量 `QC_MATRIX_TIME_CAP_SCALE`（如 `2.0`）整体放宽 |

运行方式（macOS，需先构建 `QCoreKit`）：

```bash
xcodebuild -project QcoreScanKit.xcodeproj -scheme QCoreKit -configuration Release \
  -destination 'platform=macOS' -derivedDataPath /tmp/qcore-rel build
clang -O2 -fobjc-arc -fmodules $(find QcoreScanKit/Classes/Core -type d -exec printf ' -I %s' {} \;) \
  -F /tmp/qcore-rel/Build/Products/Release -framework Foundation -framework CoreGraphics \
  -framework ImageIO -framework QCore Scripts/run_test_images.m -o /tmp/run_test_images
DYLD_FRAMEWORK_PATH=/tmp/qcore-rel/Build/Products/Release /tmp/run_test_images TestImages > matrix.json
```

Release 构建（Apple Silicon Mac，`-O2`，52 张测试图，多码模式不限预算）基准：

| 档位 | P50 | P95 | 最大值 | 预算内必检通过 |
| --- | --- | --- | --- | --- |
| `Fast` | 3.1 ms | 398 ms | 2436 ms（`52_normal_on_dark_scene_1080p`） | 50 / 50（`25` 彩色通道图、`45` 不参与） |
| `Balanced` | 2.8 ms | 793 ms | 2816 ms（`52_normal_on_dark_scene_1080p`） | 51 / 51 |
| `Deep` | 3.3 ms | 1335 ms | 3580 ms（`52_normal_on_dark_scene_1080p`） | 51 / 51 |

说明：

- 基准机器为开发用 Mac，iOS 真机耗时会高于上表；真机实时识别以扫描页的单帧预算为准，超出预算的帧由后续 `Deep` 帧与跨帧 ROI 复用继续识别。
- 不限预算的最大耗时来自暗场景 / 远距离小码等需要在整图上执行全部分块与恢复任务的图片；扫描页通过单帧预算避免其阻塞实时画面，相册路径由 `albumDecodeTimeBudget`（默认 15 秒）兜底。
- 多码图 `30_multi_4_codes`（4 个码）三档均约 5–7 ms，`150ms` 预算内可返回全部 4 个结果。
