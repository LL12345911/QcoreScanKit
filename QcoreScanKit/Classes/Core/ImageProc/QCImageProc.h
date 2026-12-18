//
//  QCImageProc.h
//  QCore
//
//  二值化、积分图、位矩阵、C 游标（浮点射线 / 整数网格）与图像滤波。
//  由 Go 版 qcore/internal/imageproc 等价迁移。
//

#import <Foundation/Foundation.h>
#import "QCImage.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 并行辅助

/// 将 [0, n) 划分为至多 8 段并行执行（enable 为 NO 或 n <= 1 时串行）。
/// body 的各段写同一缓冲区时必须写互不相交的区域。
FOUNDATION_EXPORT void QCParallelFor(int n, BOOL enable, void (^ _Nonnull body)(int start, int end));

#pragma mark - 位矩阵

/// 稠密二值网格，每像素 1 字节（1 = 黑，0 = 白）。
@interface QCBitMatrix : NSObject

@property (nonatomic, readonly) int width;
@property (nonatomic, readonly) int height;
@property (nonatomic, readonly, nullable) const uint8_t *bits;
@property (nonatomic, readonly, nullable) uint8_t *mutableBits;

/// 分配 w x h 全白矩阵；任一维度 <= 0 返回空矩阵。
- (instancetype)initWithWidth:(int)width height:(int)height NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// (x, y) 是否在边界内。
- (BOOL)isInX:(int)x y:(int)y;

/// 是否黑色；越界返回 NO。
- (BOOL)getX:(int)x y:(int)y;

/// 置黑 / 置白；越界忽略。
- (void)setVal:(BOOL)black x:(int)x y:(int)y;

/// 逐位取反。
- (void)invertBits;

/// 独立拷贝。
- (instancetype)clone;

/// 清空 [x0, x1) x [y0, y1) 为白色，自动钳制边界。
- (void)clearRectX0:(int)x0 y0:(int)y0 x1:(int)x1 y1:(int)y1;

/// 返回第 y 行的可写起始指针；越界返回 NULL。
- (uint8_t *_Nullable)rowSliceY:(int)y;

@end

#pragma mark - 积分图

/// 像素强度及其平方的二维前缀和，四周各补 1 像素零边。
@interface QCIntegralImage : NSObject

@property (nonatomic, readonly) int width;
@property (nonatomic, readonly) int height;

/// 强度和（步长 width + 1，长度 (width+1)*(height+1)）；空图为 NULL。
@property (nonatomic, readonly, nullable) const uint64_t *sum;

/// 平方强度和；仅 Sum 模式（sum-only）时为 NULL。
@property (nonatomic, readonly, nullable) const uint64_t *sqSum;

/// 构建完整积分图（Sum + SqSum）。g 为空/空图时返回空积分图。
- (instancetype)initWithGrayImage:(QCGrayImage *_Nullable)g NS_DESIGNATED_INITIALIZER;

/// 仅构建 Sum（跳过 SqSum），用于只需局部均值的调用方。
- (instancetype)initSumOnlyWithGrayImage:(QCGrayImage *_Nullable)g NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

/// 半开矩形 [x0, x1) x [y0, y1) 的像素和（钳制到边界）。
- (uint64_t)rectSumX0:(int)x0 y0:(int)y0 x1:(int)x1 y1:(int)y1;

/// 半开矩形内像素的均值与总体标准差（钳制到边界）。
- (void)rectMeanStdX0:(int)x0 y0:(int)y0 x1:(int)x1 y1:(int)y1 mean:(double *)mean std:(double *)std;

@end

#pragma mark - 方向与游标

/// 屏幕坐标系（+X 右，+Y 下）的四方向。
typedef NS_ENUM(int, QCDirection) {
    QCDirRight = 0,
    QCDirDown = 1,
    QCDirLeft = 2,
    QCDirUp = 3,
};

/// 浮点射线游标（位矩阵上的子像素步进）。
typedef struct {
    __unsafe_unretained QCBitMatrix * _Nullable img;
    double x;
    double y;
    double dx;
    double dy;
} QCCursorF;

/// 构造游标，方向向量会归一化（零向量保持为零）。
FOUNDATION_EXPORT QCCursorF QCCursorFMake(QCBitMatrix * _Nullable bm, double x, double y, double dx, double dy);

/// 当前整数像素是否在图内。
FOUNDATION_EXPORT BOOL QCCursorFIsIn(QCCursorF c);

/// 当前像素是否为黑。
FOUNDATION_EXPORT BOOL QCCursorFIsBlack(QCCursorF c);

/// 沿方向前进 n 个单位，返回是否仍在界内。
FOUNDATION_EXPORT BOOL QCCursorFStep(QCCursorF *c, double n);

/// 反转方向。
FOUNDATION_EXPORT void QCCursorFTurnBack(QCCursorF *c);

/// 步进直到跨过第 nth 次黑白反转；backup 为 YES 时到达后回退 1 步。
/// @return 走过的步数；越界、参数非法或超过 maxSteps 返回 0。
FOUNDATION_EXPORT int QCCursorFStepToEdge(QCCursorF *c, int nth, int maxSteps, BOOL backup);

/// 从中心黑像素起向正反两向对称读取 5 段 B:W:B:W:B 游程 [w0,w1,w2,w3,w4]。
/// maxTotal <= 0 时上限为图像宽+高；任意边缘缺失或总长超限返回 NO。
FOUNDATION_EXPORT BOOL QCCursorFReadSymmetricPattern5(QCCursorF *c, int maxTotal, int * _Nullable out);

/// 整数网格游标（沿连通区域边界追踪）。
typedef struct {
    __unsafe_unretained QCBitMatrix * _Nullable img;
    int x;
    int y;
    int dx;
    int dy;
} QCCursorI;

FOUNDATION_EXPORT QCCursorI QCCursorIMake(QCBitMatrix * _Nullable bm, int x, int y, QCDirection dir);
FOUNDATION_EXPORT BOOL QCCursorIIsIn(QCCursorI c);
FOUNDATION_EXPORT BOOL QCCursorIIsBlack(QCCursorI c);
FOUNDATION_EXPORT BOOL QCCursorIStep(QCCursorI *c, int n);
FOUNDATION_EXPORT void QCCursorITurnLeft(QCCursorI *c);
FOUNDATION_EXPORT void QCCursorITurnRight(QCCursorI *c);
FOUNDATION_EXPORT void QCCursorITurnBack(QCCursorI *c);
FOUNDATION_EXPORT BOOL QCCursorIEdgeAtFront(QCCursorI c);
FOUNDATION_EXPORT BOOL QCCursorIEdgeAtBack(QCCursorI c);
FOUNDATION_EXPORT BOOL QCCursorIEdgeAtLeft(QCCursorI c);
FOUNDATION_EXPORT BOOL QCCursorIEdgeAtRight(QCCursorI c);

/// 沿边界前进一步：dir < 0 对比度边保持在左侧，dir > 0 在右侧；
/// straight 为 YES 时若斜前方存在对比像素则不向该侧转弯。
FOUNDATION_EXPORT BOOL QCCursorIStepAlongEdge(QCCursorI *c, int dir, BOOL straight);

#pragma mark - 滤波

/// 对比度受限自适应直方图均衡（tileGrid x tileGrid 分块，clipLimit 归一化裁剪阈值）。
FOUNDATION_EXPORT QCGrayImage *QCCLAHE(QCGrayImage *g, int tileGrid, double clipLimit);

/// 3x3 二项式高斯模糊 [1 2 1; 2 4 2; 1 2 1]/16（边界复制）。
FOUNDATION_EXPORT QCGrayImage *QCGaussianBlur3x3(QCGrayImage *g);

/// 反锐化掩模：out = g + amount*(g - GaussianBlur3x3(g))。
FOUNDATION_EXPORT QCGrayImage *QCUnsharpMask(QCGrayImage *g, double amount);

/// 4 邻域拉普拉斯锐化：out = p + strength*(4p - up - down - left - right)（边界复制）。
FOUNDATION_EXPORT QCGrayImage *QCLaplacianSharpen(QCGrayImage *g, double strength);

/// 3x3 中值滤波（Paeth 19 次比较网络，边界复制）。
FOUNDATION_EXPORT QCGrayImage *QCMedianFilter3x3(QCGrayImage *g);

/// Catmull-Rom 双三次可分离放大。
FOUNDATION_EXPORT QCGrayImage *QCUpscaleBicubic(QCGrayImage *g, double scale);

/// 分数面积平均缩小（整数倍箱式下采样走快速路径）。
FOUNDATION_EXPORT QCGrayImage *QCDownscaleArea(QCGrayImage *g, double scale);

#pragma mark - 二值化

/// ZXing 风格 8x8 分块 min/max/mean 估计 + 5x5 分块阈值平滑。
/// minDynamicRange < 0 时取默认值 24；更小值（如 6）可恢复低对比度码。
FOUNDATION_EXPORT QCBitMatrix *QCHybridBinarizer(QCGrayImage *g, int minDynamicRange);

/// Bradley-Roth 自适应均值阈值：pix < mean*(1 - bias) 记为黑。integ 为 NULL 时内部计算。
FOUNDATION_EXPORT QCBitMatrix *QCAdaptiveMeanBinarizer(QCGrayImage *g, QCIntegralImage *_Nullable integ, int windowSize, double bias);

/// Sauvola 局部阈值：T = mean*(1 + k*(std/128 - 1))。integ 为 NULL 时内部计算。
FOUNDATION_EXPORT QCBitMatrix *QCSauvolaBinarizer(QCGrayImage *g, QCIntegralImage *_Nullable integ, int windowSize, double k);

/// 256 桶 Otsu 全局阈值（像素 <= 阈值记为黑）。
FOUNDATION_EXPORT QCBitMatrix *QCGlobalOtsuBinarizer(QCGrayImage *g);

/// 返回 (x, y) 周围 windowSize x windowSize 邻域的局部均值阈值。
FOUNDATION_EXPORT double QCLocalThresholdAt(QCGrayImage *g, QCIntegralImage *_Nullable integ, double x, double y, int windowSize);

NS_ASSUME_NONNULL_END