//
//  QCScannerFrameUtils.h
//  QcoreScanKit
//
//  扫描页帧处理与几何工具：像素缓冲转灰度/彩色通道、多码结果选择、ROI 归一化与 IoU、
//  最佳补丁清晰度评估、坐标映射、留白裁剪与帧率配置。纯函数集合，不持有界面或会话状态。
//

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import "QCQR.h"

NS_ASSUME_NONNULL_BEGIN

/// 将相机输出的 CVPixelBuffer 转为灰度图（优先 NV12 Y 平面，BGRA 回退亮度投影），复用可传入灰度缓冲。
QCGrayImage * _Nullable QCScannerGrayImageFromPixelBuffer(CVPixelBufferRef pixelBuffer,
                                                          QCGrayImage * _Nullable reusable);

/// 判断像素缓冲是否存在明显色度对比（用于决定 Deep 帧是否执行 R/G/B 单通道兜底）。
BOOL QCScannerPixelBufferHasChromaContrast(CVPixelBufferRef pixelBuffer);

/// 从相机像素缓冲直接提取指定 R/G/B 单通道灰度图，复用调用方缓冲。
QCGrayImage * _Nullable QCScannerColorChannelFromPixelBuffer(CVPixelBufferRef pixelBuffer,
                                                             QCChannelMode mode,
                                                             QCGrayImage * _Nullable reusable);

/// 将 UIImage 规范化为正方形像素格式的 CGImage（处理 EXIF 方向与缩放），调用方负责释放。
CGImageRef _Nullable QCScannerCreateNormalizedCGImage(UIImage * image);

/// 将 UIImage 等比缩小到长边不超过 maxSide 的 CGImage，调用方负责释放。
CGImageRef _Nullable QCScannerCreateDownscaledCGImage(UIImage * image, CGFloat maxSide);

/// 将局部裁剪解码结果按偏移量映射回原图坐标。
QCQRResult * _Nullable QCScannerResultByOffset(QCQRResult * _Nullable result, int offsetX, int offsetY);

/// 将检测结果（含不可读候选）转换为归一化 ROI 矩形数组，按面积降序并过滤过小/越界区域。
NSArray<NSValue *> *QCScannerNormalizedROIsFromResults(NSArray<QCQRResult *> *results,
                                                       QCGrayImage *gray);

/// 将归一化矩形限制在 0..1 画面范围内。
CGRect QCScannerClampNormalizedRect(CGRect rect);

/// 按边距比例外扩归一化矩形，并限制在 0..1 画面范围内。
CGRect QCScannerExpandNormalizedRect(CGRect rect, CGFloat margin);

/// 计算两个归一化矩形的 IoU。
double QCScannerRectIoU(CGRect a, CGRect b);

/// 计算灰度补丁清晰度评分（稀疏中心差分梯度能量）。
double QCScannerPatchSharpness(QCGrayImage *image);

/// 将最佳 ROI 补丁上的解码结果按补丁归一化矩形映射回当前灰度帧坐标。
QCQRResult * _Nullable QCScannerResultMappedFromPatch(QCQRResult * _Nullable result,
                                                      int patchWidth, int patchHeight,
                                                      CGRect targetNormRect, QCGrayImage *targetGray);

/// 将采集设备的帧率上限限制到目标值（仅在设备支持范围内生效）。
void QCScannerApplyPreferredFrameRate(AVCaptureDevice *device, NSInteger fps);

/// 检测画面四周大面积纯白/纯黑留白并返回需裁剪的内容区域。
BOOL QCScannerContentCropRect(QCGrayImage *gray, CGRect *outRect);

/// 过滤仅保留已成功解码的结果，保持原顺序。
NSArray<QCQRResult *> *QCScannerDecodedResults(NSArray<QCQRResult *> *results);

/// 按多码策略从检测结果中选择唯一可解码结果；preferLargest 为 YES 时优先面积最大，否则优先距离中心最近。
QCQRResult * _Nullable QCScannerPreferredDecodedResult(NSArray<QCQRResult *> * _Nullable results,
                                                       int width, int height,
                                                       BOOL preferLargest);

NS_ASSUME_NONNULL_END
