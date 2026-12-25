//
//  QCDetectorInternal.h
//  QCore
//
//  detector 模块内部共享基础类型与内联辅助。
//

#import "QCDetector.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 通用辅助

/// 投影函数块：将模块坐标映射为图像坐标。
/// @param u 模块坐标横向值（以二维码左上角为原点的模块单位）。
/// @param v 模块坐标纵向值（以二维码左上角为原点的模块单位）。
/// @return 返回映射后的图像坐标点（像素）。
typedef QCPoint (^QCProjection)(double u, double v);

/// 检查像素坐标是否位于二值位矩阵边界内。
/// @param bm 二值位矩阵。
/// @param x 像素横坐标（整数）。
/// @param y 像素纵坐标（整数）。
/// @return 位于 [0,width) x [0,height) 范围内返回 YES，否则返回 NO。
static inline BOOL QCDetectorInBounds(QCBitMatrix *bm, int x, int y) {
    return x >= 0 && y >= 0 && x < bm.width && y < bm.height;
}

/// 将整数限制到闭区间 [lo, hi]。
/// @param v 待限制的整数。
/// @param lo 允许的最小值。
/// @param hi 允许的最大值。
/// @return 返回 v 被钳制后的结果（lo <= 结果 <= hi）。
static inline int QCClampInt(int v, int lo, int hi) {
    if (v < lo) { return lo; }
    if (v > hi) { return hi; }
    return v;
}

/// 计算两点之间的欧氏距离。
/// @param a 第一个点。
/// @param b 第二个点。
/// @return 返回两点距离（像素）。
static inline double QCDist(QCPoint a, QCPoint b) {
    return hypot(a.x - b.x, a.y - b.y);
}

/// 计算两点之间的欧氏距离平方（省去开方，适合比较）。
/// @param a 第一个点。
/// @param b 第二个点。
/// @return 返回两点距离的平方。
static inline double QCDistSq(QCPoint a, QCPoint b) {
    double dx = a.x - b.x;
    double dy = a.y - b.y;
    return dx * dx + dy * dy;
}

/// 将向量单位化；零向量（长度 < 1e-9）返回零向量。
/// @param v 待单位化的向量。
/// @return 返回长度为 1 的同向向量，或零向量。
static inline QCPoint QCNormalizePoint(QCPoint v) {
    double l = hypot(v.x, v.y);
    if (l < 1e-9) { return QCPointZero(); }
    return QCPointMake(v.x / l, v.y / l);
}

/// 将四邻域方向枚举转换为整数单位步长。
/// @param d 方向枚举（右、下、左、上）。
/// @param outDX 输出参数，写入横向步长（-1、0 或 1）。
/// @param outDY 输出参数，写入纵向步长（-1、0 或 1）。
static inline void QCDirectionDelta(QCDirection d, int *outDX, int *outDY) {
    switch (d) {
        case QCDirRight: *outDX = 1; *outDY = 0; break;
        case QCDirDown:  *outDX = 0; *outDY = 1; break;
        case QCDirLeft:  *outDX = -1; *outDY = 0; break;
        default:         *outDX = 0; *outDY = -1; break;
    }
}

/// 返回给定方向的反方向。
/// @param d 原始方向枚举。
/// @return 返回旋转 180 度后的方向（右<->左、上<->下）。
static inline QCDirection QCDirectionTurnBack(QCDirection d) {
    return (QCDirection)(((int)d + 2) % 4);
}

NS_ASSUME_NONNULL_END
