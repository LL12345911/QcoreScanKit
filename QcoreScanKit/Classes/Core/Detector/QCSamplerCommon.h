//
//  QCSamplerCommon.h
//  QCore
//
//  采样公共逻辑：单点采样、网格校验、解码、版本信息读取与单应构造。
//

#import "QCSamplerInternal.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT BOOL QCSampleModule(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                      QCIntegralImage *_Nullable integ, QCPoint pt, uint8_t *outConf);

FOUNDATION_EXPORT BOOL QCSampleBitFast(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                       QCIntegralImage *_Nullable integ, QCPoint pt, BOOL *outBit);

FOUNDATION_EXPORT QCGridValidateStats QCQuickValidateGridStats(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                               QCIntegralImage *_Nullable integ, int dim, QCProjection proj);

FOUNDATION_EXPORT BOOL QCQuickValidateGrid(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                           QCIntegralImage *_Nullable integ, int dim, QCProjection proj);

FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleAndDecodeValidated(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                       QCIntegralImage *_Nullable integ, int dim,
                                                                       QCProjection proj, QCQuad *_Nullable outQuad);

FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleAndDecode(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                              QCIntegralImage *_Nullable integ, int dim,
                                                              QCProjection proj, QCQuad *_Nullable outQuad);

FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleAndDecodeWithStats(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                       QCIntegralImage *_Nullable integ, int dim,
                                                                       QCProjection proj, QCGridValidateStats *_Nullable outStats,
                                                                       QCQuad *_Nullable outQuad);

FOUNDATION_EXPORT double QCEstimateModuleSizeAlongRay(QCBitMatrix *_Nullable bm, QCPoint a, QCPoint b, double fallbackMS);

FOUNDATION_EXPORT BOOL QCReadVersionBits(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                         QCIntegralImage *_Nullable integ, int dim, QCTransform h, int *outVersion);

FOUNDATION_EXPORT BOOL QCFinderCornerTransform(QCConcentricPattern p, QCPoint uVec, QCPoint vVec, QCTransform *outH);

FOUNDATION_EXPORT BOOL QCReadVersionBitsFromFinders(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                    QCIntegralImage *_Nullable integ, QCFinderPatternSet set, int *outVersion);

FOUNDATION_EXPORT BOOL QCMakeFinderTransform(int dim, QCPoint tl, QCPoint tr, QCPoint br, QCPoint bl,
                                             BOOL brIsOuterCorner, QCTransform *outH);

FOUNDATION_EXPORT BOOL QCMakeAlignTransform(int dim, QCPoint tl, QCPoint tr, QCPoint brAlign, QCPoint bl, QCTransform *outH);

FOUNDATION_EXPORT BOOL QCInterpolateMissingNode(const int *centers, int m, const QCPoint *apP, const BOOL *valid,
                                                int r, int c, QCPoint *outPoint);

FOUNDATION_EXPORT BOOL QCFindOuterEdgeOffset(QCBitMatrix *bm, QCPoint pNom, QCPoint outDir, double maxSag, double ms,
                                             double *outOffset);

FOUNDATION_EXPORT BOOL QCIsFinderEdgePoint(double u, double v, double d);

/// 从定位三元组射线测量并估算候选 QR 维度（返回 malloc 数组，调用方 free）。
FOUNDATION_EXPORT int *_Nullable QCGuessCandidateDims(QCBitMatrix *bm, QCFinderPatternSet set, int *outCount);

NS_ASSUME_NONNULL_END
