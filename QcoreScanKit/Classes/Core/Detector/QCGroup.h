//
//  QCGroup.h
//  QCore
//
//  定位图案三元组生成与缺失定位图案补全。
//

#import "QCDetectorInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// QCGroupGenerateSets：二维码检测相关计算。
/// @param patterns 同心图案数组。
/// @param n 元素数量或迭代次数。
/// @param maxSets 边界参数 maxSets。
/// @param relaxed 参数 relaxed，用于控制当前方法的处理逻辑。
/// @param outCount 输出结果数量指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCFinderPatternSet *_Nullable QCGroupGenerateSets(const QCConcentricPattern *patterns, int n,
                                                           int maxSets, BOOL relaxed, int *outCount);

/// QCGroupSynthesizeSets：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param patterns 同心图案数组。
/// @param n 元素数量或迭代次数。
/// @param outCount 输出结果数量指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCFinderPatternSet *_Nullable QCGroupSynthesizeSets(QCBitMatrix *bm, const QCConcentricPattern *patterns, int n,
                                                            int *outCount);

NS_ASSUME_NONNULL_END
