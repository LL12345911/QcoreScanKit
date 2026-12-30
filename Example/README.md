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

示例工程使用 Xcode 同步文件夹（`PBXFileSystemSynchronizedRootGroup`），在 `Example/QcoreScanKitDemo` 下新增源码会自动加入 Demo target，无需手动修改 `project.pbxproj`。

## Demo 功能

- 首页入口按用户任务分组：「扫码」（二维码、一维码、PDF417 / Data Matrix / Aztec、MaxiCode 相机扫描）、「图片识别」、「生成与工具」，接入方式示例排在最后。
- 「图片识别」分组首项为「智能识别（自动判断码类）」：选图后无需选择码类，依次调用 QR、一维码、PDF417 / Data Matrix / Aztec、MaxiCode 四个引擎并自动采用命中的结果。判定规则：先跑 QR，命中即返回；否则二维引擎（PDF417 / Data Matrix / Aztec、MaxiCode）任一命中就采用二维结果，全部未命中才采用一维码结果，避免一维码引擎在二维码图上的误检；空文本候选不计入。水印码不在智能识别范围内。
- 首页头部能力标签完整列出支持码类（12 类）：QR、EAN-13、UPC-A、Code 128、Code 39、ITF / ITF-14、Codabar、PDF417、Data Matrix、Aztec、MaxiCode、水印码。
- 启动页采用深蓝渐变背景、居中圆角 Logo、应用名称与「全码类识别引擎」副标题，底部为「扫码 · 识别 · 生成」品牌标语，并配置浅色状态栏适配深色背景。
- `Info.plist` 采用新版 Xcode 生成式管理：开启 `GENERATE_INFOPLIST_FILE`，显示名、权限文案、启动页、状态栏与方向等通过 `INFOPLIST_KEY_*` 构建项配置，`Info.plist` 仅保留 `UIApplicationSceneManifest`。
- 所有页面导航栏固定：系统导航栏统一配置为不透明固定外观，滚动内容时保持可见；水印页自定义标题与返回按钮固定在页面顶部。
- 首页支持上下滚动，结果区采用「摘要行 + 码值卡片」展示（`QCDemoResultCardView`）：每张卡片显示码类徽标、来源、码值（多结果时徽标自动带 `#1`、`#2`… 序号），右上角「复制」可单独复制本条码值；`http://` / `https://` 码值显示「打开链接」可一键跳转；「查看技术详情」可折叠展示版本、纠错等级、方向、角点或模式、邮编等细节。占位、加载中、未识别、已取消等状态仍以消息卡片提示；「复制解码结果」按钮高亮可用时复制单次结果或连续扫描累计的全部结果；分组标题右侧「清空」按钮可一键清除结果与连续扫描累计内容。
- 结果区底部提供「复制解码结果」（复制全部）与「分享」（系统分享面板，iPad 上以 Popover 锚定按钮）两个操作；最近一次结果会话（单次识别或连续扫描累计的条目、摘要与连续扫描标记）持久化到 `NSUserDefaults`（键 `QCDemoResultSession`），下次启动自动恢复卡片展示，不自动滚动；点击「清空」会同时清除持久化会话。
- 首页右下角提供悬浮「扫一扫」快捷入口，任意滚动位置均可一键打开标准扫描页；底部内容预留安全间距，避免遮挡复制与清空操作。
- 相册图片测试开始后立即滚动到结果区并展示加载指示器，识别期间禁用其余图片测试入口，避免并发识别互相覆盖结果；识别完成自动恢复入口并高亮结果卡片。
- 「接入方式示例」分组放在页面靠后位置，包含模态打开、Push 打开、自定义扫描页和多码手动选择示例。
- 连续扫描开关作用于标准扫描页与自定义扫描页：结果按识别顺序逐条累计并自动编号（最多保留 200 条）；去重采用「码类 + 码值 + 附加码」身份、按 continuousScanInterval 推导的自适应滑动窗口（默认约 2.25 秒）和角点空间连续性（中心偏移 ≤ 平均长边 35%、尺寸比例 ≤ 1.4）联合判断，仅相邻且位置/尺寸连续的重复识别才忽略，切换不同码、位置/尺寸明显变化或超时后再次识别均会保留；扫描页提示实时显示已累计数量，重复码会提示“重复码”；关闭扫描页后保留已收集的结果和复制内容。
- 相册选图路径支持 `albumMultiCodeEnabled`（默认 `NO`，仅返回首个有效结果；设为 `YES` 开启多码）与 `albumMaxResults`（默认 8，范围 1–16）配置；使用 `Fast` 预检 + `Deep` 完整恢复，`albumDecodeTimeBudget` 默认 15 秒（`<= 0` 表示不限制），去重后按上限截断，超时提示「识别超时，请尝试更清晰的图片」。
- 内置示例二维码生成、保存与解码验证闭环。
- 内置示例二维码生成、保存与解码验证闭环；生成页进入后自动生成当前码类示例预览，切换码类沿用默认示例时同步刷新预览，提供「恢复示例」快捷按钮，并在键盘弹出时自动调整滚动区域，支持生成后一键保存到相册。
- 生成页增强：选中 QR Code 时显示 QR 生成选项卡片，可切换纠错等级（L / M / Q / H）、图片尺寸（300 / 600 / 1000 / 1500 / 2000 像素）、掩码模式与自动提升纠错，切换后自动按新参数重新生成；新增「花式样式」分段选择（经典 / 图案 / 红底 / 交替 / 青绿 / 红角，对应 `QCQRImageStyle` 6 种样式）与「选择 Logo」相册选图入口（默认使用内置深色渐变 Logo，花式样式自动使用 H 级纠错并禁用纠错/自动提升控件）；生成后新增「识别验证」按钮，在后台调用对应码类解码接口并显示是否识别出与输入一致的码值及耗时；新增「分享」按钮，通过系统分享面板分享生成的码图（iPad 上以 Popover 锚定分享按钮）。
- 宽屏适配：首页、生成页与样本测试页内容区限制最大宽度 720pt 并水平居中；首页分组卡片在内容宽度 ≥ 520pt（iPad 等宽屏）时自动改为两列排布，窄屏保持单列。
- 暗色模式与动态字体：首页渐变、生成页码类按钮边框与预览边框在深浅色切换时刷新动态色；首页头部、入口卡片、分组标题、悬浮扫码按钮，生成页分组标题/输入框/底部按钮，样本测试行与结果卡片徽标等文字接入 `UIFontMetrics` 动态字体（带最大字号上限，避免固定高度卡片在大字号下溢出）。
- 首页设置页：导航栏右侧新增设置按钮，进入后可逐项开关首页功能入口（扫码 / 图片识别 / 生成与工具 / 接入方式示例，共 14 个卡片入口），并可在「更多选项」中开关右下角「扫一扫」悬浮按钮、「相册多码识别」与「多码点击返回」；相册多码识别默认关闭，开启后扫码页相册选图与首页图片识别入口返回全部有效结果（智能识别按码类逐一应用）；多码点击返回默认开启，标准二维码扫描页（含自定义扫描页）实时同屏多码时不自动返回，跨帧累计候选并显示候选框，由用户点击返回对应码值，关闭后改为自动返回离画面中心最近的单个结果；开关状态立即保存到 `NSUserDefaults` 并实时作用于首页布局，被全部隐藏的分组标题会一并隐藏，页面底部提供「恢复默认设置」一键重置。
- 「生成与工具」分组提供「样本测试」入口：`QCDemoSampleTestViewController` 内置 18 张代表性样本（`QcoreScanKitDemo/Samples/`：QR 常规 / 链接 / V40 密集 / 透视 / 曲面 / 反光 / 褶皱 / 远小模糊 / 同屏 4 码 / 实拍桥梁，EAN-13 / Code 128 / ITF-14 / Codabar，PDF417 / Data Matrix / Aztec，MaxiCode Mode 4），点击「开始测试」后在后台逐张调用对应解码接口（QR 使用 Deep 增强），逐行显示通过状态、命中数量、耗时与解码文本预览，顶部汇总通过率与总耗时；测试期间禁用按钮，防止重入。
- 首页「生成与工具」分组提供：「MaxiCode 扫描」支持相机/相册识别、扫描框 ROI 优先解码、多帧最佳帧重试、连续失败自动变焦与对焦配置、成功触觉反馈；「水印码（生成 / 提取）」默认生成抗攻击盲水印图（可切换标准 DCT），支持相册选图生成（选择任意图片直接嵌入水印，按图片尺寸计算扩展容量）、相册选图 / 拍照提取并展示命中算法与帧信息（原尺寸、四分旋转及常用等比缩放回退）；抗攻击盲水印长文本自动启用扩展自由水印，600×600 载体最多 600 字节，输入框下方实时显示字节计数与上限。页面新增高级选项开关：**多层叠加**（同一张图同时嵌入标准 DCT 层与抗攻击盲水印层，两层共用最多 58 字节文本，提取时逐层列出命中的水印文本与帧信息）、**下采样鲁棒**（仅抗攻击盲水印且未开启多层叠加时可用，0.5× 下采样后仍可提取），以及**自适应强度 / 纹理区可见性优化 / 帧纠错（固定帧≤44 字节）/ 饱和余量保护 / 高光余量保护**（按单层/多层与算法切换自动启用或禁用）；提取未命中时改走几何搜索（`QCWatermarkExtractWithGeometrySearch`，±0.5°~±5° 旋转回正 + 裁剪/留白自动恢复）。页面新增**水印载荷类型**分段控件（文本 / 水印图片 / 二进制文件）：选择“水印图片”可从相册选取灰度水印图，选择“二进制文件”可通过 Files 选择任意文件，支持默认 600×600 空白载体或相册选图载体嵌入，并实时校验自由水印比特容量；**提取方式**分段控件提供固定帧 / 水印图片 / 二进制三种模式，生成自由水印后自动回填水印宽高或 bitCount、自动切换提取方式，提取出的水印图片可预览并导出到相册/Files，二进制数据可导出 `.bin` 文件。
- 首页提供「QR 图片识别」入口：从相册选择图片后在后台调用 `QCQRDecodeAll`（`Deep` 增强、最多 8 个结果、15 秒时间预算），展示文本、版本、纠错等级、方向、角点与耗时；有结果时「复制解码结果」按钮同步高亮可用。
- 首页提供「一维码图片识别」入口：从相册选择图片后在后台调用 `QC1DDecodeAll`，覆盖 EAN-13 / UPC-A / Code 128 / Code 39 / ITF / Codabar，展示码制、文本、方向、角点与耗时；有结果时「复制解码结果」按钮同步高亮可用。
- 首页提供「一维码扫描」入口：打开独立 `QC1DScannerViewController`，支持实时 Y 平面扫描、EAN-13/UPC-A/Code 128/Code 39/ITF/Codabar 全类型、EAN 2/5 位附加码、手电筒、相册选图与连续扫描；相册选图后显示识别中加载遮罩与指示器，相机与相册结果及取消事件统一通过 `resultsHandler` 回调，多码图片一次性展示全部识别结果。
- 首页提供「PDF417 / Data Matrix / Aztec 图片识别」入口：从相册选择图片后在后台调用 `QC2DDecodeAll`，识别 PDF417 / Data Matrix / Aztec，展示码制、文本、方向、角点与耗时；有结果时「复制解码结果」按钮同步高亮可用。
- 首页提供「PDF417 / Data Matrix / Aztec 扫描」入口：打开独立 `QC2DScannerViewController`，直接读取 AVCapture Y 平面调用 `QC2DDecodeGrayAll` 实时识别 PDF417 / Data Matrix / Aztec，支持手电筒、相册选图与连续扫描；相册选图后显示识别中加载遮罩与指示器，相机与相册结果及取消事件统一通过 `resultsHandler` 回调，多码图片一次性展示全部识别结果。
- Demo 源码按职责分类：`App/` 为应用入口与代理，`Home/` 为首页流程、首页组件与智能识别，`Components/` 为共享布局、结果卡片与结果构造，`Features/` 下按功能分为 `Generate/`（生成码图）、`SampleTest/`（样本测试）、`Scanner/`（自定义扫描页）、`Settings/`（设置页）。
- 连续扫描与页面流程见 `QcoreScanKitDemo/Home/ViewController.m`；首页组件排布、结果构造与智能识别分别拆分为 `Home/QCDemoHomeComponents.h/.m`、`Components/QCDemoResultFactory.h/.m`、`Home/QCDemoSmartImageDecoder.h/.m`；自定义扫描页实现见 `Features/Scanner/CustomScannerViewController.h/.m`。
- 其余页面按职责继续拆分：设置页内部模型与组件见 `Components/QCDemoSettingsModels.h/.m`、`Components/QCDemoSettingsComponents.h/.m`；样本测试的样本定义、内置样本列表、图片加载与解码辅助及结果行视图见 `Features/SampleTest/QCDemoSampleTestSupport.h/.m`；生成页的码类枚举、QR 参数映射、码图生成与识别验证见 `Features/Generate/QCDemoGenerateSupport.h/.m`；控制器仅保留页面生命周期、交互与布局逻辑。

## 一维码（OneD）模块

示例 Demo 首页已内置「一维码测试（选择图片识别）」入口；一维码模块独立于 QR 核心，也可按需单独接入其他工程：

```ruby
pod 'QcoreScanKit/OneD', :path => '../'

# 需要一维码相机扫描页时追加（自动带入 Scanner 与 OneD）
pod 'QcoreScanKit/OneDScanner', :path => '../'
```

```objc
#import <QcoreScanKit/QC1D.h>

QC1DOptions options = QC1DOptionsDefault();
options.enabledTypes = QC1DBarcodeTypeMaskEAN13 | QC1DBarcodeTypeMaskUPCA |
                       QC1DBarcodeTypeMaskCode128 | QC1DBarcodeTypeMaskCode39 |
                       QC1DBarcodeTypeMaskITF | QC1DBarcodeTypeMaskCodabar;
NSError *error = nil;
QC1DResult *result = QC1DDecode(cgImage, &options, &error);
```

更多多码与灰度缓冲区示例见仓库根目录 `README.md` 的「一维码识别（OneD）」章节。
