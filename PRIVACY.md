# QcoreScanKit 隐私政策（隐私协议）

**更新日期：2026-12-25**
**适用范围：QcoreScanKit Objective-C SDK 及其示例工程（QcoreScanKitDemo / QcoreScanKitStandaloneDemo）**

QcoreScanKit 是一款本地运行的二维码检测、解码、生成与扫描页面 SDK。我们重视用户隐私，本 SDK 不收集、不上传、不共享任何用户数据，也不包含广告、统计、追踪或第三方分析 SDK。

## 1. 我们不收集的信息

QcoreScanKit 不会收集、传输或存储以下任何信息：

- 个人身份信息（姓名、手机号、邮箱、账号等）
- 设备标识符（IDFA、IDFV、IMEI、MAC 地址等）
- 位置信息
- 通讯录、短信、通话记录
- 剪贴板内容
- 使用行为、崩溃统计或分析数据
- 扫描/生成的二维码内容（仅在调用方设备内存中处理）

`QcoreScanKit` 不进行跨应用或跨网站追踪（`NSPrivacyTracking = false`），也不使用任何需要声明原因的隐私敏感 API。

## 2. 相机权限

- 仅当宿主 App 打开 `QCScannerViewController` 等扫描页面并开始扫描，或用户在水印页面主动点击“拍照提取”时，SDK 才会申请并使用相机权限。
- 相机采集的画面仅在设备内存中用于二维码检测、解码或隐藏水印提取，不会录制、保存或上传到任何服务器。
- 宿主 App 必须在 `Info.plist` 中配置 `NSCameraUsageDescription`，例如：`用于扫码识别及水印提取`。
- 用户拒绝相机权限后，扫描页或水印页会显示权限提示；扫描页保留相册选图入口及“前往设置”按钮，水印页保留相册提取入口。

## 3. 相册选择

- 相册选图使用系统 `PHPickerViewController`，由用户在系统界面主动选择图片，SDK 不需要申请相册访问权限。
- 被选中的图片仅在设备本地内存中用于二维码识别，不会保存或上传。
- 如果宿主 App 需要将生成的二维码图片保存到系统相册，应由宿主 App 调用系统能力并自行在 `Info.plist` 中配置 `NSPhotoLibraryAddUsageDescription`。

## 4. 二维码内容与本地文件

- 解码结果（文本、原始字节、四角坐标等）仅返回给宿主 App，由宿主 App 决定如何展示、存储或传输。
- 生成二维码图片时，只有在宿主 App 显式调用 `QCQRWritePNGDataToFile` 或 `-[UIImage qc_writePNGToFile:error:]` 并指定文件路径时，才会将 PNG 写入宿主 App 指定的本地路径。
- SDK 不主动创建、上传或同步任何文件，也不保存扫描历史。

## 5. 隐私清单（PrivacyInfo.xcprivacy）

SDK 随包提供 `QcoreScanKit/PrivacyInfo.xcprivacy`，通过 CocoaPods 资源包 `QcoreScanKit.bundle`（与扫描页图片资源统一打包）分发，声明内容如下：

- `NSPrivacyTracking`: `NO`
- `NSPrivacyTrackingDomains`: 空
- `NSPrivacyCollectedDataTypes`: 空（不收集数据）
- `NSPrivacyAccessedAPITypes`: 空（不使用需声明原因的 API）

## 6. 宿主 App 的合规责任

宿主 App 接入本 SDK 后，应根据自身实际业务功能：

1. 在 App Store Connect 的 App 隐私信息中如实填写相机等权限和数据使用情况；
2. 在 `Info.plist` 中配置 `NSCameraUsageDescription`（使用扫描页时必需）；
3. 如宿主 App 自行保存图片到相册、上传二维码内容或使用其他第三方服务，应在自己的隐私政策中另行说明并取得用户授权；
4. 遵守当地法律法规与 Apple App Store 审核要求。

## 7. 政策更新与联系方式

本政策可能随 SDK 功能调整而更新，更新后将在项目仓库中同步修改本文件并注明更新日期。如有隐私相关问题，请通过项目仓库 Issue 与我们联系。
