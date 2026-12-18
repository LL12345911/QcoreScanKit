//
//  QCAlignment.h
//  QCore
//
//  对齐图案定位与定位图案边缘回归直线拟合。
//

#import "QCDetectorInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// 螺旋搜索对齐图案（内部版，无 NSValue 包装）。
/// @param bm 二值位矩阵。
/// @param gray 预提取的灰度图像。
/// @param moduleSize 模块尺寸（像素）。
/// @param estimate 参数 estimate，用于控制当前方法的处理逻辑。
/// @param searchRadius 参数 searchRadius，用于控制当前方法的处理逻辑。
/// @param outPoint 输出参数 outPoint，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCLocateAlignmentPatternImpl(QCBitMatrix *bm, QCGrayImage *_Nullable gray, double moduleSize,
                                                    QCPoint estimate, double searchRadius, QCPoint *outPoint);

/// 在 estimate 周围螺旋搜索 5x5 对齐图案（B:W:B:W:B 核心 1:1:1），并细化亚像素中心。
/// @param bm 二值位矩阵。
/// @param gray 预提取的灰度图像。
/// @param moduleSize 模块尺寸（像素）。
/// @param estimate 参数 estimate，用于控制当前方法的处理逻辑。
/// @param searchRadius 参数 searchRadius，用于控制当前方法的处理逻辑。
/// @param outPoint 输出参数 outPoint，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCLocateAlignmentPattern(QCBitMatrix *_Nullable bm, QCGrayImage *_Nullable gray,
                                                double moduleSize, QCPoint estimate, double searchRadius,
                                                QCPoint *_Nullable outPoint);

/// 沿定位图案第 2/3 层同心边缘追踪（CursorI 边界跟踪）并拟合回归直线。
/// @param bm 二值位矩阵。
/// @param p 输入点。
/// @param target 目标对象。
/// @param edge 参数 edge，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCRegressionLine *_Nonnull QCTraceLine(QCBitMatrix *_Nullable bm, QCPoint p, QCPoint target, int edge);

/// 垂直扫描定位图案边缘并拟合稳健回归直线（多处站点 + 离群裁剪）。
/// @param bm 二值位矩阵。
/// @param center 中心点坐标。
/// @param tangentDir 参数 tangentDir，用于控制当前方法的处理逻辑。
/// @param normalDir 参数 normalDir，用于控制当前方法的处理逻辑。
/// @param ms 参数 ms，用于控制当前方法的处理逻辑。
/// @param edgeNum 参数 edgeNum，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCRegressionLine *_Nonnull QCTraceFinderEdge(QCBitMatrix *_Nullable bm, QCPoint center,
                                                               QCPoint tangentDir, QCPoint normalDir,
                                                               double ms, int edgeNum);

NS_ASSUME_NONNULL_END
