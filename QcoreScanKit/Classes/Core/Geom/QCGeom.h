//
//  QCGeom.h
//  QCore
//
//  2D 几何基础类型与算法：点、四边形、透视单应变换、正交回归直线、多边形 IoU。
//  由 Go 版 qcore/internal/geom 等价迁移（float64 精度、边界条件与判定阈值保持一致）。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 基础结构

/// 二维浮点坐标（数学上与 Go 的 geom.PointF 等价，用于像素坐标或方向向量）。
typedef struct {
    double x;
    double y;
} QCPoint;

/// 二维整数像素坐标。
typedef struct {
    int x;
    int y;
} QCPointI;

/// 四边形，顶点顺序为图像坐标系（Y 向下）顺时针：0=TL, 1=TR, 2=BR, 3=BL。
typedef struct {
    QCPoint p[4];
} QCQuad;

/// 轴对齐包围盒。
typedef struct {
    double minX;
    double minY;
    double maxX;
    double maxY;
} QCBBox;

/// 透视单应矩阵，行优先 3x3。
typedef struct {
    double h[9];
} QCTransform;

#pragma mark - 点运算（内联，数值语义与 Go 版一致）

/// QCPointMake：二维码几何计算。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @return 返回计算结果结构体。
static inline QCPoint QCPointMake(double x, double y) {
    QCPoint p; p.x = x; p.y = y; return p;
}

/// 零向量。
/// @return 返回计算结果结构体。
static inline QCPoint QCPointZero(void) {
    return QCPointMake(0.0, 0.0);
}

/// 将整数像素坐标转换为像素中心浮点坐标（各轴 +0.5）。
/// @param p 输入点。
/// @return 返回计算结果结构体。
static inline QCPoint QCPointCentered(QCPointI p) {
    return QCPointMake((double)p.x + 0.5, (double)p.y + 0.5);
}

/// 四舍五入到最近整数像素坐标（对应 Go math.Round，半值远离零）。
/// @param p 输入点。
/// @return 返回计算结果结构体。
static inline QCPointI QCPointToPointI(QCPoint p) {
    QCPointI r;
    r.x = (int)round(p.x);
    r.y = (int)round(p.y);
    return r;
}

/// QCPointAdd：二维码几何计算。
/// @param p 输入点。
/// @param o 另一个输入点。
/// @return 返回计算结果结构体。
static inline QCPoint QCPointAdd(QCPoint p, QCPoint o) { return QCPointMake(p.x + o.x, p.y + o.y); }
/// QCPointSub：二维码几何计算。
/// @param p 输入点。
/// @param o 另一个输入点。
/// @return 返回计算结果结构体。
static inline QCPoint QCPointSub(QCPoint p, QCPoint o) { return QCPointMake(p.x - o.x, p.y - o.y); }
/// QCPointMul：二维码几何计算。
/// @param p 输入点。
/// @param s 标量系数。
/// @return 返回计算结果结构体。
static inline QCPoint QCPointMul(QCPoint p, double s) { return QCPointMake(p.x * s, p.y * s); }

/// 标量除法；s == 0 时返回零向量（与 Go 版一致，不产生 NaN）。
/// @param p 输入点。
/// @param s 标量系数。
/// @return 返回计算结果结构体。
static inline QCPoint QCPointDiv(QCPoint p, double s) {
    if (s == 0.0) { return QCPointZero(); }
    return QCPointMake(p.x / s, p.y / s);
}

/// QCPointDot：二维码几何计算。
/// @param p 输入点。
/// @param o 另一个输入点。
/// @return 返回计算结果。
static inline double QCPointDot(QCPoint p, QCPoint o) { return p.x * o.x + p.y * o.y; }
/// QCPointCross：二维码几何计算。
/// @param p 输入点。
/// @param o 另一个输入点。
/// @return 返回计算结果。
static inline double QCPointCross(QCPoint p, QCPoint o) { return p.x * o.y - p.y * o.x; }
/// QCPointLen：二维码几何计算。
/// @param p 输入点。
/// @return 返回计算结果。
static inline double QCPointLen(QCPoint p) { return hypot(p.x, p.y); }
/// QCPointLenSq：二维码几何计算。
/// @param p 输入点。
/// @return 返回计算结果。
static inline double QCPointLenSq(QCPoint p) { return p.x * p.x + p.y * p.y; }
/// QCPointDist：二维码几何计算。
/// @param p 输入点。
/// @param o 另一个输入点。
/// @return 返回计算结果。
static inline double QCPointDist(QCPoint p, QCPoint o) { return hypot(p.x - o.x, p.y - o.y); }

/// QCPointDistSq：二维码几何计算。
/// @param p 输入点。
/// @param o 另一个输入点。
/// @return 返回计算结果。
static inline double QCPointDistSq(QCPoint p, QCPoint o) {
    double dx = p.x - o.x, dy = p.y - o.y;
    return dx * dx + dy * dy;
}

/// 单位化；零向量返回零向量。
/// @param p 输入点。
/// @return 返回计算结果结构体。
static inline QCPoint QCPointNormalize(QCPoint p) {
    double l = QCPointLen(p);
    if (l == 0.0) { return QCPointZero(); }
    return QCPointMake(p.x / l, p.y / l);
}

/// QCPointMidpoint：二维码几何计算。
/// @param p 输入点。
/// @param o 另一个输入点。
/// @return 返回计算结果结构体。
static inline QCPoint QCPointMidpoint(QCPoint p, QCPoint o) {
    return QCPointMake((p.x + o.x) * 0.5, (p.y + o.y) * 0.5);
}

/// QCPointNeg：二维码几何计算。
/// @param p 输入点。
/// @return 返回计算结果结构体。
static inline QCPoint QCPointNeg(QCPoint p) { return QCPointMake(-p.x, -p.y); }

#pragma mark - 四边形

/// 构造四边形（TL, TR, BR, BL 顺时针）。
/// @param tl 参数 tl，用于控制当前方法的处理逻辑。
/// @param tr 参数 tr，用于控制当前方法的处理逻辑。
/// @param br 参数 br，用于控制当前方法的处理逻辑。
/// @param bl 参数 bl，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
static inline QCQuad QCQuadMake(QCPoint tl, QCPoint tr, QCPoint br, QCPoint bl) {
    QCQuad q; q.p[0] = tl; q.p[1] = tr; q.p[2] = br; q.p[3] = bl; return q;
}

/// 零四边形。
/// @return 返回计算结果结构体。
static inline QCQuad QCQuadZero(void) {
    QCQuad q; memset(q.p, 0, sizeof(q.p)); return q;
}

/// 以 (w, h) 为外框、四边各内缩 inset 构造顺时针矩形四边形。
/// @param w 宽度。
/// @param h 高度。
/// @param inset 向内缩进的距离。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCQuad QCQuadRectangle(double w, double h, double inset);

/// 计算轴对齐包围盒。
/// @param q 四边形顶点数据。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCBBox QCQuadBoundingBox(QCQuad q);

/// 用鞋带公式计算四边形无符号面积。
/// @param q 四边形顶点数据。
/// @return 返回计算结果。
FOUNDATION_EXPORT double QCQuadArea(QCQuad q);

/// 四个顶点的算术质心。
/// @param q 四边形顶点数据。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCPoint QCQuadCenter(QCQuad q);

/// 射线法判断点是否在四边形内。
/// @param q 四边形顶点数据。
/// @param p 输入点。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCQuadContainsPoint(QCQuad q, QCPoint p);

/// 将 4 个点按图像坐标系（Y 向下）顺时针排序为 TL, TR, BR, BL。
/// 起点选择 X+Y 最小的点（并列时依次比较 Y、X）。
/// @param pts 点数组。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCQuad QCQuadOrderCornersClockwise(const QCPoint *_Nonnull pts);

/// 两个四边形的精确交并比（Sutherland-Hodgman 裁剪 + 鞋带面积；
/// 凹四边形拆三角，自相交四边形退化为凸包）。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @return 返回计算结果。
FOUNDATION_EXPORT double QCQuadPolygonIoU(QCQuad a, QCQuad b);

/// 多边形有符号面积（鞋带公式，输入点数 < 3 返回 0）。
/// @param pts 点数组。
/// @param count 数量。
/// @return 返回计算结果。
FOUNDATION_EXPORT double QCPolygonSignedArea(const QCPoint *_Nonnull pts, int count);

#pragma mark - 透视变换

/// 零矩阵（无效变换）。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCTransform QCTransformZero(void);

/// 将单位正方形 (0,0),(1,0),(1,1),(0,1) 映射到 p0,p1,p2,p3 的单应矩阵。
/// @param p0 参数 p0，用于控制当前方法的处理逻辑。
/// @param p1 参数 p1，用于控制当前方法的处理逻辑。
/// @param p2 参数 p2，用于控制当前方法的处理逻辑。
/// @param p3 参数 p3，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCTransform QCTransformSquareToQuadrilateral(QCPoint p0, QCPoint p1, QCPoint p2, QCPoint p3);

/// 将 p0,p1,p2,p3 映射到单位正方形的单应矩阵；不可逆时返回零矩阵。
/// @param p0 参数 p0，用于控制当前方法的处理逻辑。
/// @param p1 参数 p1，用于控制当前方法的处理逻辑。
/// @param p2 参数 p2，用于控制当前方法的处理逻辑。
/// @param p3 参数 p3，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCTransform QCTransformQuadrilateralToSquare(QCPoint p0, QCPoint p1, QCPoint p2, QCPoint p3);

/// 计算 src[0..3] -> dst[0..3] 的单应矩阵；任一步不可逆或无效时返回 NO。
/// @param src 参数 src，用于控制当前方法的处理逻辑。
/// @param dst 输出缓冲区或目标数组。
/// @param out 输出结果指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCTransformGeneral(QCQuad src, QCQuad dst, QCTransform *out);

/// 将 (u, v) 投影到图像坐标；分母接近 0 时返回 (0, 0)。
/// @param t 参数 t，用于控制当前方法的处理逻辑。
/// @param u 参数 u，用于控制当前方法的处理逻辑。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCPoint QCTransformProject(QCTransform t, double u, double v);

/// 投影点坐标。
/// @param t 参数 t，用于控制当前方法的处理逻辑。
/// @param p 输入点。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCPoint QCTransformProjectPoint(QCTransform t, QCPoint p);

/// 判断矩阵是否有限且非奇异。
/// @param t 参数 t，用于控制当前方法的处理逻辑。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCTransformIsValid(QCTransform t);

/// 矩阵求逆；无效或不可逆返回 NO。
/// @param t 参数 t，用于控制当前方法的处理逻辑。
/// @param out 输出结果指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCTransformInvert(QCTransform t, QCTransform *out);

/// 矩阵乘法 a * b。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCTransform QCTransformMul(QCTransform a, QCTransform b);

#pragma mark - 正交回归直线

/// 累积二维边缘点并拟合正交最小二乘直线 Normal·p = c，支持离群点裁剪。
/// 与 Go 版 RegressionLine 一一对应：Evaluate 后才有效，normal 方向可被入参 inward 约束。
@interface QCRegressionLine : NSObject

/// 追加采样点（调用后 line 失效直至重新 Evaluate）。
/// @param p 输入点。
- (void)addPoint:(QCPoint)p;

/// 当前累积（或裁剪后）的点数。
@property (nonatomic, readonly) NSInteger count;

/// 拷贝出当前点集（NSValue 包装 QCPoint）。
/// @return 返回结果数组；失败或为空时返回 nil。
- (NSArray<NSValue *> *)points;

/// 是否已成功拟合且参数有效。
@property (nonatomic, readonly) BOOL valid;

/// 单位法向量。
@property (nonatomic, readonly) QCPoint normal;

/// 直线方程偏移量 c：Normal·p = c。
@property (nonatomic, readonly) double c;

/// 点到拟合直线的无符号垂直距离。
/// @param p 输入点。
/// @return 返回计算结果。
- (double)distanceToPoint:(QCPoint)p;

/// 设置参考“向内方向”，使 Normal·d >= 0。
/// @param d 参数 d（几何点、图形或标量输入）。
- (void)setDirectionInward:(QCPoint)d;

/// 样本数 >= 5 且沿切线方向跨度 >= 8 像素时视为高分辨率边缘。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
- (BOOL)isHighResolution;

/// 拟合正交回归直线。
/// @param maxDist 大于 0 时要求所有点距离直线不超过该值。
/// @param trim YES 时迭代剔除最差离群点（至少保留原点数一半且不少于 2 个点）。
/// @return 拟合成功返回 YES。
- (BOOL)evaluateWithMaxDistance:(double)maxDist trim:(BOOL)trim;

@end

/// 计算两条有效且不平行的回归直线交点。
/// @param l1 参数 l1，用于控制当前方法的处理逻辑。
/// @param l2 参数 l2，用于控制当前方法的处理逻辑。
/// @param outPoint 输出参数 outPoint，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCRegressionLineIntersect(QCRegressionLine *l1, QCRegressionLine *l2, QCPoint *outPoint);

NS_ASSUME_NONNULL_END