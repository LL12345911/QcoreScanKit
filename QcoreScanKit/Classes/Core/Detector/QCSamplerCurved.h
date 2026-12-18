//
//  QCSamplerCurved.h
//  QCore
//
//  Tier 3 Coons 曲面片曲线边界采样解码。
//

#import "QCSamplerInternal.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleCurvedCoons(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                int dim, QCTransform baseH, QCQuad *_Nullable outQuad);

NS_ASSUME_NONNULL_END
