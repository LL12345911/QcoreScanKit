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
/// @param n 元素数量或迭代次数。
/// @param enable 布尔开关 enable，控制对应行为是否启用。
/// @param body 并行任务执行块，接收当前分段的起止索引。
FOUNDATION_EXPORT void QCParallelFor(int n, BOOL enable, void (^ _Nonnull body)(int start, int end));

#pragma mark - 位矩阵

/// 稠密二值网格，每像素 1 字节（1 = 黑，0 = 白）。
@interface QCBitMatrix : NSObject

@property (nonatomic, readonly) int width;
@property (nonatomic, readonly) int height;
@property (nonatomic, readonly, nullable) const uint8_t *bits;
@property (nonatomic, readonly, nullable) uint8_t *mutableBits;

/// 分配 w x h 全白矩阵；任一维度 <= 0 返回空矩阵。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithWidth:(int)width height:(int)height NS_DESIGNATED_INITIALIZER;
/// 初始化对象实例。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)init NS_UNAVAILABLE;

/// (x, y) 是否在边界内。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
- (BOOL)isInX:(int)x y:(int)y;

/// 是否黑色；越界返回 NO。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
- (BOOL)getX:(int)x y:(int)y;

/// 置黑 / 置白；越界忽略。
/// @param black 参数 black，用于控制当前方法的处理逻辑。
/// @param x 横坐标。
/// @param y 纵坐标。
- (void)setVal:(BOOL)black x:(int)x y:(int)y;

/// 逐位取反。
- (void)invertBits;

/// 独立拷贝。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)clone;

/// 清空 [x0, x1) x [y0, y1) 为白色，自动钳制边界。
/// @param x0 参数 x0，用于控制当前方法的处理逻辑。
/// @param y0 参数 y0，用于控制当前方法的处理逻辑。
/// @param x1 参数 x1，用于控制当前方法的处理逻辑。
/// @param y1 参数 y1，用于控制当前方法的处理逻辑。
- (void)clearRectX0:(int)x0 y0:(int)y0 x1:(int)x1 y1:(int)y1;

/// 返回第 y 行的可写起始指针；越界返回 NULL。
/// @param y 纵坐标。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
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
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithGrayImage:(QCGrayImage *_Nullable)g NS_DESIGNATED_INITIALIZER;

/// 仅构建 Sum（跳过 SqSum），用于只需局部均值的调用方。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initSumOnlyWithGrayImage:(QCGrayImage *_Nullable)g NS_DESIGNATED_INITIALIZER;

/// 初始化对象实例。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)init NS_UNAVAILABLE;

/// 半开矩形 [x0, x1) x [y0, y1) 的像素和（钳制到边界）。
/// @param x0 参数 x0，用于控制当前方法的处理逻辑。
/// @param y0 参数 y0，用于控制当前方法的处理逻辑。
/// @param x1 参数 x1，用于控制当前方法的处理逻辑。
/// @param y1 参数 y1，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
- (uint64_t)rectSumX0:(int)x0 y0:(int)y0 x1:(int)x1 y1:(int)y1;

/// 半开矩形内像素的均值与总体标准差（钳制到边界）。
/// @param x0 参数 x0，用于控制当前方法的处理逻辑。
/// @param y0 参数 y0，用于控制当前方法的处理逻辑。
/// @param x1 参数 x1，用于控制当前方法的处理逻辑。
/// @param y1 参数 y1，用于控制当前方法的处理逻辑。
/// @param mean 参数 mean，用于控制当前方法的处理逻辑。
/// @param std 参数 std，用于控制当前方法的处理逻辑。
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
/// @param bm 二值位矩阵。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @param dx 方向向量 X 分量。
/// @param dy 方向向量 Y 分量。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCCursorF QCCursorFMake(QCBitMatrix * _Nullable bm, double x, double y, double dx, double dy);

/// 当前整数像素是否在图内。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCursorFIsIn(QCCursorF c);

/// 当前像素是否为黑。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCursorFIsBlack(QCCursorF c);

/// 沿方向前进 n 个单位，返回是否仍在界内。
/// @param c 列索引或计数。
/// @param n 元素数量或迭代次数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCursorFStep(QCCursorF *c, double n);

/// 反转方向。
/// @param c 列索引或计数。
FOUNDATION_EXPORT void QCCursorFTurnBack(QCCursorF *c);

/// 步进直到跨过第 nth 次黑白反转；backup 为 YES 时到达后回退 1 步。
/// @param c 列索引或计数。
/// @param nth 参数 nth，用于控制当前方法的处理逻辑。
/// @param maxSteps 边界参数 maxSteps。
/// @param backup 参数 backup，用于控制当前方法的处理逻辑。
/// @return 走过的步数；越界、参数非法或超过 maxSteps 返回 0。
FOUNDATION_EXPORT int QCCursorFStepToEdge(QCCursorF *c, int nth, int maxSteps, BOOL backup);

/// 从中心黑像素起向正反两向对称读取 5 段 B:W:B:W:B 游程 [w0,w1,w2,w3,w4]。
/// maxTotal <= 0 时上限为图像宽+高；任意边缘缺失或总长超限返回 NO。
/// @param c 列索引或计数。
/// @param maxTotal 边界参数 maxTotal。
/// @param out 输出结果指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCursorFReadSymmetricPattern5(QCCursorF *c, int maxTotal, int * _Nullable out);

/// 整数网格游标（沿连通区域边界追踪）。
typedef struct {
    __unsafe_unretained QCBitMatrix * _Nullable img;
    int x;
    int y;
    int dx;
    int dy;
} QCCursorI;

/// QCCursorIMake：图像处理与特征提取计算。
/// @param bm 二值位矩阵。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @param dir 参数 dir，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCCursorI QCCursorIMake(QCBitMatrix * _Nullable bm, int x, int y, QCDirection dir);
/// QCCursorIIsIn：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCursorIIsIn(QCCursorI c);
/// QCCursorIIsBlack：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCursorIIsBlack(QCCursorI c);
/// QCCursorIStep：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @param n 元素数量或迭代次数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCursorIStep(QCCursorI *c, int n);
/// QCCursorITurnLeft：图像处理与特征提取计算。
/// @param c 列索引或计数。
FOUNDATION_EXPORT void QCCursorITurnLeft(QCCursorI *c);
/// QCCursorITurnRight：图像处理与特征提取计算。
/// @param c 列索引或计数。
FOUNDATION_EXPORT void QCCursorITurnRight(QCCursorI *c);
/// QCCursorITurnBack：图像处理与特征提取计算。
/// @param c 列索引或计数。
FOUNDATION_EXPORT void QCCursorITurnBack(QCCursorI *c);
/// QCCursorIEdgeAtFront：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCursorIEdgeAtFront(QCCursorI c);
/// QCCursorIEdgeAtBack：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCursorIEdgeAtBack(QCCursorI c);
/// QCCursorIEdgeAtLeft：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCursorIEdgeAtLeft(QCCursorI c);
/// QCCursorIEdgeAtRight：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCursorIEdgeAtRight(QCCursorI c);

/// 沿边界前进一步：dir < 0 对比度边保持在左侧，dir > 0 在右侧；
/// straight 为 YES 时若斜前方存在对比像素则不向该侧转弯。
/// @param c 列索引或计数。
/// @param dir 参数 dir，用于控制当前方法的处理逻辑。
/// @param straight 参数 straight，用于控制当前方法的处理逻辑。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCursorIStepAlongEdge(QCCursorI *c, int dir, BOOL straight);

#pragma mark - 滤波

/// 对比度受限自适应直方图均衡（tileGrid x tileGrid 分块，clipLimit 归一化裁剪阈值）。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param tileGrid 参数 tileGrid，用于控制当前方法的处理逻辑。
/// @param clipLimit 参数 clipLimit，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCCLAHE(QCGrayImage *g, int tileGrid, double clipLimit);

/// 3x3 二项式高斯模糊 [1 2 1; 2 4 2; 1 2 1]/16（边界复制）。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCGaussianBlur3x3(QCGrayImage *g);

/// 反锐化掩模：out = g + amount*(g - GaussianBlur3x3(g))。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param amount 参数 amount，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCUnsharpMask(QCGrayImage *g, double amount);
/// 高斯大半径非锐化掩模：通过 sigma 控制模糊半径，恢复强失焦二维码的模块边缘对比。
/// @param g 输入灰度图。
/// @param sigma 高斯核标准差（像素），自动钳制到 0.8..12。
/// @param amount 锐化强度。
/// @return 锐化后的新灰度图；失败返回 nil。
FOUNDATION_EXPORT QCGrayImage *QCUnsharpMaskGaussian(QCGrayImage *g, double sigma, double amount);

/// 4 邻域拉普拉斯锐化：out = p + strength*(4p - up - down - left - right)（边界复制）。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param strength 参数 strength，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCLaplacianSharpen(QCGrayImage *g, double strength);

/// 3x3 中值滤波（Paeth 19 次比较网络，边界复制）。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCMedianFilter3x3(QCGrayImage *g);

/// 5x5 中值滤波（边界复制），用于去除直径 1~3 像素的灰尘、斑点等污渍噪声。
/// @param g 输入灰度图像；为空或空图时返回空图。
/// @return 返回滤波后的新灰度图；调用方持有对象。
FOUNDATION_EXPORT QCGrayImage *QCMedianFilter5x5(QCGrayImage *g);

/// 背景照度归一化：用大窗口局部均值估计背景并做中心化拉伸，压平阴影与明暗渐变。
/// @param g 输入灰度图像；为空或空图时返回空图。
/// @param windowSize 背景估计窗口边长（像素）；< 9 时取 9，自动钳制到图像边长并取奇数。
/// @return 返回归一化后的新灰度图；灰度以 128 为中心，范围 0..255。
FOUNDATION_EXPORT QCGrayImage *QCBackgroundNormalize(QCGrayImage *g, int windowSize);
/// 高光感知局部对比归一化：识别接近饱和的高光像素，用非高光邻域均值估计背景并拉伸局部对比，
/// 恢复反光标强光周边被洗白的黑白模块对比。
/// @param g 输入灰度图像；为空或空图时返回空图。
/// @param windowSize 背景估计窗口边长（像素）；< 9 时取 9，自动钳制到图像边长并取奇数。
/// @return 返回归一化后的新灰度图，范围 0..255。
FOUNDATION_EXPORT QCGrayImage *QCGlareNormalize(QCGrayImage *g, int windowSize);

/// Catmull-Rom 双三次可分离放大。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param scale 缩放比例。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCUpscaleBicubic(QCGrayImage *g, double scale);

/// 分数面积平均缩小（整数倍箱式下采样走快速路径）。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param scale 缩放比例。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCGrayImage *QCDownscaleArea(QCGrayImage *g, double scale);

#pragma mark - 二值化

/// ZXing 风格 8x8 分块 min/max/mean 估计 + 5x5 分块阈值平滑。
/// minDynamicRange < 0 时取默认值 24；更小值（如 6）可恢复低对比度码。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param minDynamicRange 边界参数 minDynamicRange。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCBitMatrix *QCHybridBinarizer(QCGrayImage *g, int minDynamicRange);

/// Bradley-Roth 自适应均值阈值：pix < mean*(1 - bias) 记为黑。integ 为 NULL 时内部计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param windowSize 尺寸参数 windowSize。
/// @param bias 参数 bias，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCBitMatrix *QCAdaptiveMeanBinarizer(QCGrayImage *g, QCIntegralImage *_Nullable integ, int windowSize, double bias);

/// Sauvola 局部阈值：T = mean*(1 + k*(std/128 - 1))。integ 为 NULL 时内部计算。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param windowSize 尺寸参数 windowSize。
/// @param k 索引值。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCBitMatrix *QCSauvolaBinarizer(QCGrayImage *g, QCIntegralImage *_Nullable integ, int windowSize, double k);

/// 256 桶 Otsu 全局阈值（像素 <= 阈值记为黑）。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCBitMatrix *QCGlobalOtsuBinarizer(QCGrayImage *g);

/// 返回 (x, y) 周围 windowSize x windowSize 邻域的局部均值阈值。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @param windowSize 尺寸参数 windowSize。
/// @return 返回计算结果。
FOUNDATION_EXPORT double QCLocalThresholdAt(QCGrayImage *g, QCIntegralImage *_Nullable integ, double x, double y, int windowSize);

NS_ASSUME_NONNULL_END