//
//  QCSamplerInternal.h
//  QCore
//
//  sampler 内部共享入口：聚合检测模块内部声明与采样公共辅助函数。
//

#import "QCDetectorInternal.h"

NS_ASSUME_NONNULL_BEGIN

/// 网格采样校验统计：核心图案命中、行列比例、格式与版本匹配结果。
typedef struct {
    BOOL valid;        ///< 采样结果是否通过全部校验（可直接解码）。
    int coreHits;      ///< 采样矩阵核心功能区命中数（定位/时序图案等）。
    double rowRatio;   ///< 采样矩阵行方向时序图案命中比例（0..1）。
    double colRatio;   ///< 采样矩阵列方向时序图案命中比例（0..1）。
    BOOL fmtOK;        ///< 两份格式信息副本是否都落在可纠错范围内。
    int fmtHD;         ///< 两份格式信息的最小汉明距离。
    BOOL verMatched;   ///< 版本信息（版本 7+）是否校验通过。
} QCGridValidateStats;

NS_ASSUME_NONNULL_END

#import "QCSamplerCommon.h"
