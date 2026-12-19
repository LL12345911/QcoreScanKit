//
//  QCSamplerInternal.h
//  QCore
//
//  sampler 内部共享声明（供 planar / tiled / curved / deform 各文件复用）。
//

#import "QCDetectorInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// 单点采样模块（返回位值；outConf 接收置信度）。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param pt 参数 pt，用于控制当前方法的处理逻辑。
/// @param outConf 输出参数 outConf，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCSampleModule(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                      QCIntegralImage *_Nullable integ, QCPoint pt, uint8_t *outConf);

/// 快速采样一位（失败返回 NO；成功时 *outBit 为位值）。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param pt 参数 pt，用于控制当前方法的处理逻辑。
/// @param outBit 输出参数 outBit，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCSampleBitFast(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                       QCIntegralImage *_Nullable integ, QCPoint pt, BOOL *outBit);

/// 快速几何 + 定时图案校验，返回完整统计。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
FOUNDATION_EXPORT QCGridValidateStats QCQuickValidateGridStats(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                               QCIntegralImage *_Nullable integ, int dim, QCProjection proj);

/// 快速校验（仅 valid 标志）。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCQuickValidateGrid(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                           QCIntegralImage *_Nullable integ, int dim, QCProjection proj);

/// 采样并解码（已通过校验路径）。失败返回 nil。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleAndDecodeValidated(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                       QCIntegralImage *_Nullable integ, int dim,
                                                                       QCProjection proj, QCQuad *_Nullable outQuad);

/// 校验 + 采样解码。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleAndDecode(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                              QCIntegralImage *_Nullable integ, int dim,
                                                              QCProjection proj, QCQuad *_Nullable outQuad);

/// 校验 + 采样解码，并返回校验统计。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @param outStats 输出参数 outStats，用于接收处理结果。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleAndDecodeWithStats(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                       QCIntegralImage *_Nullable integ, int dim,
                                                                       QCProjection proj, QCGridValidateStats *_Nullable outStats,
                                                                       QCQuad *_Nullable outQuad);

/// 校验 + 采样解码，并按 maxShifts 启用平面网格亚像素平移兜底（仅 Tier 1 使用）。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图，用于局部阈值。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 模块坐标到图像坐标的投影。
/// @param outStats 输出校验统计；可为 NULL。
/// @param outQuad 输出二维码四角；可为 NULL。
/// @param maxShifts 最大平移重采样次数（0..6），0 表示不启用。
/// @return 返回解码结果对象；校验失败或失败返回 nil。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleAndDecodeWithStatsShifts(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                             QCIntegralImage *_Nullable integ, int dim,
                                                                             QCProjection proj, QCGridValidateStats *_Nullable outStats,
                                                                             QCQuad *_Nullable outQuad, int maxShifts);

/// 沿 a->b 射线读取对称 1:1:3:1:1 图案估算模块尺寸。
/// @param bm 二值位矩阵。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @param fallbackMS 参数 fallbackMS，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
FOUNDATION_EXPORT double QCEstimateModuleSizeAlongRay(QCBitMatrix *_Nullable bm, QCPoint a, QCPoint b, double fallbackMS);

/// 在给定单应下读取 6x3 + 3x6 版本信息；dim < 45 返回 NO。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param h 高度。
/// @param outVersion 输出参数 outVersion，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCReadVersionBits(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                         QCIntegralImage *_Nullable integ, int dim, QCTransform h, int *outVersion);

/// 将定位图案 4 个 7x7 外角映射到 [0..7]x[0..7] 局部坐标。
/// @param p 输入点。
/// @param uVec 参数 uVec，用于控制当前方法的处理逻辑。
/// @param vVec 参数 vVec，用于控制当前方法的处理逻辑。
/// @param outH 输出参数 outH，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCFinderCornerTransform(QCConcentricPattern p, QCPoint uVec, QCPoint vVec, QCTransform *outH);

/// 基于定位图案局部几何读取版本信息（不依赖全局尺寸估计）。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param outVersion 输出参数 outVersion，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCReadVersionBitsFromFinders(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                    QCIntegralImage *_Nullable integ, QCFinderPatternSet set, int *outVersion);

/// 由三个定位中心 + BR 点构造 dim 模块坐标到图像坐标的单应。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param tl 参数 tl，用于控制当前方法的处理逻辑。
/// @param tr 参数 tr，用于控制当前方法的处理逻辑。
/// @param br 参数 br，用于控制当前方法的处理逻辑。
/// @param bl 参数 bl，用于控制当前方法的处理逻辑。
/// @param brIsOuterCorner 参数 brIsOuterCorner，用于控制当前方法的处理逻辑。
/// @param outH 输出参数 outH，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCMakeFinderTransform(int dim, QCPoint tl, QCPoint tr, QCPoint br, QCPoint bl,
                                             BOOL brIsOuterCorner, QCTransform *outH);

/// 由 TL/TR/BR 对齐中心/BL 构造单应（BR 对齐图案位于 (dim-6.5, dim-6.5)）。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param tl 参数 tl，用于控制当前方法的处理逻辑。
/// @param tr 参数 tr，用于控制当前方法的处理逻辑。
/// @param brAlign 参数 brAlign，用于控制当前方法的处理逻辑。
/// @param bl 参数 bl，用于控制当前方法的处理逻辑。
/// @param outH 输出参数 outH，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCMakeAlignTransform(int dim, QCPoint tl, QCPoint tr, QCPoint brAlign, QCPoint bl, QCTransform *outH);

/// 由有效邻居行/列/平行四边形补全缺失对齐节点。
/// @param centers 参数 centers，用于控制当前方法的处理逻辑。
/// @param m 参数 m，用于控制当前方法的处理逻辑。
/// @param apP 参数 apP，用于控制当前方法的处理逻辑。
/// @param valid 参数 valid，用于控制当前方法的处理逻辑。
/// @param r 半径或行索引。
/// @param c 列索引或计数。
/// @param outPoint 输出参数 outPoint，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCInterpolateMissingNode(const int *centers, int m, const QCPoint *apP, const BOOL *valid,
                                                int r, int c, QCPoint *outPoint);

/// 沿 outDir 从内向外寻找最外侧 黑->白 静区边界偏移。
/// @param bm 二值位矩阵。
/// @param pNom 参数 pNom，用于控制当前方法的处理逻辑。
/// @param outDir 输出参数 outDir，用于接收处理结果。
/// @param maxSag 边界参数 maxSag。
/// @param ms 参数 ms，用于控制当前方法的处理逻辑。
/// @param outOffset 输出参数 outOffset，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCFindOuterEdgeOffset(QCBitMatrix *bm, QCPoint pNom, QCPoint outDir, double maxSag, double ms,
                                             double *outOffset);

/// 判断 (u, v) 模块坐标是否位于三个 7x7 定位图案边缘区域。
/// @param u 参数 u，用于控制当前方法的处理逻辑。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @param d 参数 d（几何点、图形或标量输入）。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCIsFinderEdgePoint(double u, double v, double d);

NS_ASSUME_NONNULL_END