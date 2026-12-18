//
//  QCGroup.h
//  QCore
//
//  定位图案三元组生成与缺失定位图案补全。
//

#import "QCDetectorInternal.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT QCFinderPatternSet *_Nullable QCGroupGenerateSets(const QCConcentricPattern *patterns, int n,
                                                           int maxSets, BOOL relaxed, int *outCount);

FOUNDATION_EXPORT QCFinderPatternSet *_Nullable QCGroupSynthesizeSets(QCBitMatrix *bm, const QCConcentricPattern *patterns, int n,
                                                            int *outCount);

NS_ASSUME_NONNULL_END
