//
//  QCSamplerDeform.h
//  QCore
//
//  Tier 4 参数化形变反演采样解码。
//

#import "QCSamplerInternal.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleParametricDeform(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                     QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                     int dim, QCTransform baseH, BOOL brAlignFound,
                                                                     QCQuad *_Nullable outQuad);

NS_ASSUME_NONNULL_END
