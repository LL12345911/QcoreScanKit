//
//  QCScannerViewController.h
//  QcoreScanKit
//
//  开箱即用的标准二维码扫描页面。
//  宿主工程需在 Info.plist 中配置 NSCameraUsageDescription 相机权限说明；
//  相册选择使用 PHPickerViewController，无需申请相册权限。
//  扫描图标随 Pod 资源包 QcoreScanKit.bundle 分发，读取失败时回退 SF Symbols；遮罩/取景框/扫描线均由代码绘制。
//

#import <UIKit/UIKit.h>
#import "QCQR.h"

NS_ASSUME_NONNULL_BEGIN

@class QCScannerViewController;

/// 扫描完成回调；取消扫描时 result 为 nil。回调均在主线程执行。
typedef void (^QCScannerCompletion)(QCQRResult * _Nullable result);

/// 扫描页代理回调，均在主线程执行。
@protocol QCScannerViewControllerDelegate <NSObject>

@optional

/// 识别到二维码。连续扫描模式下每次识别成功都会回调。
/// @param scannerViewController 扫描页实例。
/// @param result 识别结果。
- (void)scannerViewController:(QCScannerViewController *)scannerViewController
            didRecognizeResult:(QCQRResult *)result;

/// 用户点击关闭按钮取消扫描；页面随后会自动关闭。
/// @param scannerViewController 扫描页实例。
- (void)scannerViewControllerDidCancel:(QCScannerViewController *)scannerViewController;

@end

/// 标准二维码扫描页面：相机实时预览、取景框动画、手电筒、相册选图、权限引导。
@interface QCScannerViewController : UIViewController

/// 识别与取消回调代理，弱引用。
@property (nonatomic, weak, nullable) id<QCScannerViewControllerDelegate> delegate;

/// Block 回调；取消时传入 nil。与 delegate 可同时使用。
@property (nonatomic, copy, nullable) QCScannerCompletion completion;

/// 是否连续扫描；默认 NO。为 NO 时识别到首个结果后停止，为 YES 时按间隔继续扫描。
@property (nonatomic, assign) BOOL continuousScan;

/// 连续扫描模式下两次识别的间隔（秒），默认 1.5；小于等于 0 时按 1.5 处理。
@property (nonatomic, assign) NSTimeInterval continuousScanInterval;

/// 是否显示手电筒按钮；默认 YES。设备无手电筒时自动隐藏。
@property (nonatomic, assign) BOOL showsTorchButton;

/// 是否显示相册按钮；默认 YES。
@property (nonatomic, assign) BOOL showsAlbumButton;

/// QR 检测选项；默认单码优先（multi = NO、maxResults = 1）。
@property (nonatomic, assign) QCQROptions qrOptions;

/// 顶部标题，默认“扫描二维码”；设为空字符串时隐藏标题。
@property (nonatomic, copy) NSString *titleText;

/// 取景框下方提示文案，默认“将二维码放入框内，即可自动扫描”。
@property (nonatomic, copy) NSString *hintText;

/// 取景框最大边长，默认 280pt。
@property (nonatomic, assign) CGFloat scanAreaMaxSide;

/// 取景框距离屏幕左右边缘的最小间距，默认 40pt。
@property (nonatomic, assign) CGFloat scanAreaHorizontalInset;

/// 取景框四角与扫描线强调色。
@property (nonatomic, strong) UIColor *accentColor;

/// 开始相机权限检查并启动扫描；仅在视图可见时真正运行相机会话。
- (void)startScanning;

/// 停止扫描并停止相机会话。
- (void)stopScanning;

/// 恢复扫描（等价于 startScanning）。
- (void)resumeScanning;

/// 关闭扫描页：触发取消回调并自动 dismiss / pop。
- (void)closeScanner;

@end

NS_ASSUME_NONNULL_END
