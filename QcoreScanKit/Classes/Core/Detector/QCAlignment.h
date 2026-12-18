//
//  QCAlignment.h
//  QCore
//
//  对齐图案定位与定位图案边缘回归直线拟合。
//

#import "QCDetectorInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// 螺旋搜索对齐图案（内部版，无 NSValue 包装）。
FOUNDATION_EXPORT BOOL QCLocateAlignmentPatternImpl(QCBitMatrix *bm, QCGrayImage *_Nullable gray, double moduleSize,
                                                    QCPoint estimate, double searchRadius, QCPoint *outPoint);

/// 在 estimate 周围螺旋搜索 5x5 对齐图案（B:W:B:W:B 核心 1:1:1），并细化亚像素中心。
FOUNDATION_EXPORT BOOL QCLocateAlignmentPattern(QCBitMatrix *_Nullable bm, QCGrayImage *_Nullable gray,
                                                double moduleSize, QCPoint estimate, double searchRadius,
                                                QCPoint *_Nullable outPoint);

/// 沿定位图案第 2/3 层同心边缘追踪（CursorI 边界跟踪）并拟合回归直线。
FOUNDATION_EXPORT QCRegressionLine *_Nonnull QCTraceLine(QCBitMatrix *_Nullable bm, QCPoint p, QCPoint target, int edge);

/// 垂直扫描定位图案边缘并拟合稳健回归直线（多处站点 + 离群裁剪）。
FOUNDATION_EXPORT QCRegressionLine *_Nonnull QCTraceFinderEdge(QCBitMatrix *_Nullable bm, QCPoint center,
                                                               QCPoint tangentDir, QCPoint normalDir,
                                                               double ms, int edgeNum);

NS_ASSUME_NONNULL_END
