//
//  QCWatermarkViewController.h
//  QcoreScanKit
//
//  独立的隐藏水印（水印码）页面：支持相册选图或相机拍照提取隐藏水印（自动兼容标准 DCT 与抗攻击盲水印，
//  支持几何搜索与缩放/旋转恢复），也可输入文本选择算法生成默认载体图片，或从相册选择图片将隐藏水印
//  直接嵌入其中；支持多层叠加（标准 DCT + 抗攻击盲水印）与下采样鲁棒（0.5× 缩放可提取）。
//  不依赖条码扫码链路，可作为可选模块单独使用。
//

#import <UIKit/UIKit.h>
#import "QCWatermark.h"

NS_ASSUME_NONNULL_BEGIN

/// 水印提取完成回调；未提取成功时 result 为 nil。回调在主线程执行。
typedef void (^QCWatermarkCompletion)(QCWatermarkResult * _Nullable result);

/// 隐藏水印独立页面。
@interface QCWatermarkViewController : UIViewController

/// 提取完成回调；相册选图、相机拍照与输入文本生成后的提取流程均触发。
@property (nonatomic, copy, nullable) QCWatermarkCompletion completion;

/// 顶部标题，默认“水印码”；设为空字符串时隐藏。
@property (nonatomic, copy) NSString *titleText;

/// 顶部提示文案，默认“相册选图/拍照提取隐藏水印（自动兼容两种算法，支持缩放/旋转恢复），输入文本生成 600×600 水印图，或从相册选图嵌入水印”。
@property (nonatomic, copy) NSString *hintText;

/// 生成水印图时输入框默认文本。
@property (nonatomic, copy) NSString *defaultPayload;

/// 生成水印图时默认选中的算法：抗攻击盲水印（页面默认，适合保存/拍照/转发场景）或标准 DCT；页面上的分段控件可随时切换。
@property (nonatomic, assign) QCWatermarkAlgorithm defaultAlgorithm;

/// 是否显示顶部返回按钮，默认 YES。
@property (nonatomic, assign) BOOL showsBackButton;

/// 直接提取未命中时是否自动尝试“无原图缩放 + 旋转联合搜索”恢复固定帧盲水印，默认 YES。
/// 仅适用于固定帧盲水印（载荷不超过 58 字节）；扩展帧（载荷超过 58 字节）经重采样后无法恢复。
@property (nonatomic, assign) BOOL automaticallyRecoversScaleAndRotation;

/// 缩放 + 旋转联合搜索的最长耗时秒数，默认 10；小于等于 0 时按默认值 10 处理。
@property (nonatomic, assign) NSTimeInterval geometryRecoveryTimeout;

/// 是否启用下采样鲁棒（默认 NO）：抗攻击盲水印在半分辨率（0.5× 下采样）后仍可提取；
/// 仅抗攻击盲水印算法生效，开启多层叠加时不生效。
@property (nonatomic, assign) BOOL downscaleRobustEnabled;

/// 是否启用多层叠加（默认 NO）：在同一张图片上同时嵌入标准 DCT 层与抗攻击盲水印层（两层共用输入文本，最多 58 字节）。
@property (nonatomic, assign) BOOL multiLayerEnabled;

/// 关闭页面：模态进入时 dismiss，导航栈进入时 pop。
- (void)closeScanner;

@end

NS_ASSUME_NONNULL_END