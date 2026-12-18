//
//  QCSamplerPlanar.h
//  QCore
//
//  Tier 1 平面单应采样解码。
//

#import "QCSamplerInternal.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSamplePlanar(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                           QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                           QCPlanarContext *_Nullable outCtx, QCQuad *_Nullable outQuad);

NS_ASSUME_NONNULL_END
