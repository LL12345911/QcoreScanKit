//
//  QCSamplerInternal.h
//  QCore
//
//  sampler 内部共享声明（供 planar / tiled / curved / deform 各文件复用）。
//

#import "QCDetectorInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// 单点采样模块（返回位值；outConf 接收置信度）。
FOUNDATION_EXPORT BOOL QCSampleModule(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                      QCIntegralImage *_Nullable integ, QCPoint pt, uint8_t *outConf);

/// 快速采样一位（失败返回 NO；成功时 *outBit 为位值）。
FOUNDATION_EXPORT BOOL QCSampleBitFast(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                       QCIntegralImage *_Nullable integ, QCPoint pt, BOOL *outBit);

/// 快速几何 + 定时图案校验，返回完整统计。
FOUNDATION_EXPORT QCGridValidateStats QCQuickValidateGridStats(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                               QCIntegralImage *_Nullable integ, int dim, QCProjection proj);

/// 快速校验（仅 valid 标志）。
FOUNDATION_EXPORT BOOL QCQuickValidateGrid(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                           QCIntegralImage *_Nullable integ, int dim, QCProjection proj);

/// 采样并解码（已通过校验路径）。失败返回 nil。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleAndDecodeValidated(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                       QCIntegralImage *_Nullable integ, int dim,
                                                                       QCProjection proj, QCQuad *_Nullable outQuad);

/// 校验 + 采样解码。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleAndDecode(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                              QCIntegralImage *_Nullable integ, int dim,
                                                              QCProjection proj, QCQuad *_Nullable outQuad);

/// 校验 + 采样解码，并返回校验统计。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleAndDecodeWithStats(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                       QCIntegralImage *_Nullable integ, int dim,
                                                                       QCProjection proj, QCGridValidateStats *_Nullable outStats,
                                                                       QCQuad *_Nullable outQuad);

/// 沿 a->b 射线读取对称 1:1:3:1:1 图案估算模块尺寸。
FOUNDATION_EXPORT double QCEstimateModuleSizeAlongRay(QCBitMatrix *_Nullable bm, QCPoint a, QCPoint b, double fallbackMS);

/// 在给定单应下读取 6x3 + 3x6 版本信息；dim < 45 返回 NO。
FOUNDATION_EXPORT BOOL QCReadVersionBits(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                         QCIntegralImage *_Nullable integ, int dim, QCTransform h, int *outVersion);

/// 将定位图案 4 个 7x7 外角映射到 [0..7]x[0..7] 局部坐标。
FOUNDATION_EXPORT BOOL QCFinderCornerTransform(QCConcentricPattern p, QCPoint uVec, QCPoint vVec, QCTransform *outH);

/// 基于定位图案局部几何读取版本信息（不依赖全局尺寸估计）。
FOUNDATION_EXPORT BOOL QCReadVersionBitsFromFinders(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                    QCIntegralImage *_Nullable integ, QCFinderPatternSet set, int *outVersion);

/// 由三个定位中心 + BR 点构造 dim 模块坐标到图像坐标的单应。
FOUNDATION_EXPORT BOOL QCMakeFinderTransform(int dim, QCPoint tl, QCPoint tr, QCPoint br, QCPoint bl,
                                             BOOL brIsOuterCorner, QCTransform *outH);

/// 由 TL/TR/BR 对齐中心/BL 构造单应（BR 对齐图案位于 (dim-6.5, dim-6.5)）。
FOUNDATION_EXPORT BOOL QCMakeAlignTransform(int dim, QCPoint tl, QCPoint tr, QCPoint brAlign, QCPoint bl, QCTransform *outH);

/// 由有效邻居行/列/平行四边形补全缺失对齐节点。
FOUNDATION_EXPORT BOOL QCInterpolateMissingNode(const int *centers, int m, const QCPoint *apP, const BOOL *valid,
                                                int r, int c, QCPoint *outPoint);

/// 沿 outDir 从内向外寻找最外侧 黑->白 静区边界偏移。
FOUNDATION_EXPORT BOOL QCFindOuterEdgeOffset(QCBitMatrix *bm, QCPoint pNom, QCPoint outDir, double maxSag, double ms,
                                             double *outOffset);

/// 判断 (u, v) 模块坐标是否位于三个 7x7 定位图案边缘区域。
FOUNDATION_EXPORT BOOL QCIsFinderEdgePoint(double u, double v, double d);

NS_ASSUME_NONNULL_END