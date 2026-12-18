//
//  QCSamplerTiled.h
//  QCore
//
//  Tier 2 分片单应采样解码（使用版本 >= 2 的 NxN 对齐图案中心）。
//

#import "QCSamplerInternal.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleTiledWithAlign(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                   QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                   int dim, QCTransform baseH, QCPoint brAlign,
                                                                   BOOL brAlignFound, QCQuad *_Nullable outQuad);

FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleTiled(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                          QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                          int dim, QCTransform baseH, QCQuad *_Nullable outQuad);

NS_ASSUME_NONNULL_END
