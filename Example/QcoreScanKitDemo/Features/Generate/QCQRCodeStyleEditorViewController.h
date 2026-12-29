//
//  QCQRCodeStyleEditorViewController.h
//  QcoreScanKitDemo
//
//  QR 可配置样式编辑器：预设模板、14 种码点形状、13 种码眼样式、纯色/渐变/前景图填充、Logo、静区与版本。
//

#import <UIKit/UIKit.h>
#import <QcoreScanKit/QcoreScanKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 应用样式回调：返回编辑后的可配置样式、旧版花式样式、Logo、自定义前景图/背景图、静区宽度与强制版本。
typedef void (^QCQRCodeStyleEditorApplyHandler)(QCQRCodeStyle style,
                                                QCQRImageStyle legacyStyle,
                                                UIImage * _Nullable logoImage,
                                                UIImage * _Nullable foregroundImage,
                                                UIImage * _Nullable backgroundImage,
                                                NSInteger quietZone,
                                                NSInteger version);

/// 二维码样式编辑器（以导航控制器模态呈现，内部实时预览）。
@interface QCQRCodeStyleEditorViewController : UIViewController

/// 初始化样式编辑器。
/// @param payload 待编码文本，用于实时预览。
/// @param style 初始样式。
/// @param legacyStyle 初始旧版花式样式；非 Classic 时预览优先使用旧版样式。
/// @param logoImage 初始 Logo 图片；传 nil 时预览使用内置默认 Logo。
/// @param foregroundImage 初始自定义前景图（码点填充图片）。
/// @param backgroundImage 初始自定义背景图。
/// @param options 编码选项（使用其中的纠错等级、掩码与自动提升纠错；静区与版本可在此页修改）。
/// @param applyHandler 点击“应用样式”后的回调。
- (instancetype)initWithPayload:(NSString *)payload
                          style:(QCQRCodeStyle)style
                    legacyStyle:(QCQRImageStyle)legacyStyle
                      logoImage:(nullable UIImage *)logoImage
                foregroundImage:(nullable UIImage *)foregroundImage
                backgroundImage:(nullable UIImage *)backgroundImage
                        options:(QCQRGenerateOptions)options
                   applyHandler:(QCQRCodeStyleEditorApplyHandler)applyHandler;

@end

NS_ASSUME_NONNULL_END
