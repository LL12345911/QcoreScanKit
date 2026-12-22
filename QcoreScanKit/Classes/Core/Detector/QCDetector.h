//
//  QCDetector.h
//  QCore
//
//  QR 码定位与采样：定位图案扫描 / 聚类 / 三元组生成、对齐图案定位、
//  多层级采样（平面单应、分片单应、Coons 曲面、参数化形变）与检测解码入口。
//  由 Go 版 qcore/internal/detector 等价迁移。
//

#import <Foundation/Foundation.h>
#import "QCGeom.h"
#import "QCGeomCurve.h"
#import "QCImage.h"
#import "QCImageProc.h"
#import "QCDecoder.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 结构

/// 定位到的 1:1:3:1:1 同心定位图案（对应 Go ConcentricPattern）。
typedef struct {
    QCPoint center;          ///< 亚像素中心
    double size;             ///< 外接 7x7 图案跨距（像素）
    double moduleSize;       ///< 单个模块估计尺寸（size / 7）
    QCPoint corners[4];      ///< 顺时针 7x7 外角：TL, TR, BR, BL
    BOOL hasCorners;         ///< corners 是否有效
    double score;            ///< 匹配置信度
} QCConcentricPattern;

/// 候选定位图案三元组（对应 Go FinderPatternSet）。
typedef struct {
    QCConcentricPattern bl;
    QCConcentricPattern tl;
    QCConcentricPattern tr;
    double score;
} QCFinderPatternSet;

/// 检测识别强度等级：在保证原有路径顺序不变的前提下，按等级追加补偿尝试。
typedef NS_ENUM(NSInteger, QCDetectorEffort) {
    /// 实时视频快速路径：保留原有级联与轻量采样增强，不执行图像增强恢复。
    QCDetectorEffortFast = 0,
    /// 默认平衡路径（兼容 Go 默认行为）：追加按模块尺寸二值化、Sauvola 与遮挡擦除恢复。
    QCDetectorEffortBalanced = 1,
    /// 静态图片深度路径：在平衡路径基础上追加中值去斑、照度归一化、CLAHE 与锐化恢复。
    QCDetectorEffortDeep = 2,
};

/// 检测选项（对应 Go detector.Options，并扩展识别强度 effort）。
typedef struct {
    BOOL multi;                        ///< 尝试解码多个二维码
    BOOL pureBarcode;                  ///< 纯条码模式（输入仅含 QR，无静区）
    int maxResults;                    ///< > 0 时限制返回结果数
    BOOL returnUnreadableDetections;   ///< 返回检测到但无法解码的结果
    QCDetectorEffort effort;           ///< 识别强度；零值对应 Fast，默认构造返回 Balanced
    double timeBudgetMs;               ///< 本次检测时间预算（毫秒）；<= 0 表示不限制，超时后返回当前已得结果
} QCDetectorOptions;

/// 默认选项（multi/pureBarcode/returnUnreadableDetections 为 NO，maxResults 为 0，默认 Balanced 识别强度）。
/// @return 返回检测选项结构体。
static inline QCDetectorOptions QCDetectorOptionsDefault(void) {
    QCDetectorOptions o = { NO, NO, 0, NO, QCDetectorEffortBalanced, 0.0 };
    return o;
}

/// 平面采样上下文（对应 Go planarContext），供 Tier 3 / Tier 4 复用。
typedef struct {
    int dim;
    QCTransform baseH;
    QCPoint brAlign;
    BOOL brAlignFound;
    BOOL plausible;
} QCPlanarContext;

#pragma mark - 检测解码结果

/// 单个检测/解码结果（对应 Go detector.Result）。
@interface QCDetectorResult : NSObject

/// 解码文本（未解码为空字符串）。
@property (nonatomic, readonly, copy) NSString *text;

/// 原始解码字节（未解码时 nil）。
@property (nonatomic, readonly, copy, nullable) NSData *rawBytes;

/// 图像坐标系下的四角（0=TL, 1=TR, 2=BR, 3=BL）。
@property (nonatomic, readonly) QCQuad quad;

/// QR 版本 1..40（未解码为 0）。
@property (nonatomic, readonly) int version;

/// 纠错等级名 "L"/"M"/"Q"/"H"（未解码为空字符串）。
@property (nonatomic, readonly, copy) NSString *ecLevel;

/// 沿 TL -> TR 边的方向角，单位度，范围 (-180, 180]。
@property (nonatomic, readonly) double orientation;

/// 是否成功解码。
@property (nonatomic, readonly) BOOL decoded;

/// 使用指定参数初始化对象实例。
/// @param text 输入文本。
/// @param rawBytes 原始字节数据。
/// @param quad 二维码四角坐标。
/// @param version 二维码版本号（1..40）。
/// @param ecLevel 纠错等级。
/// @param orientation 方向角（度）。
/// @param decoded 是否已成功解码。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *_Nullable)rawBytes
                        quad:(QCQuad)quad
                     version:(int)version
                     ecLevel:(NSString *)ecLevel
                 orientation:(double)orientation
                     decoded:(BOOL)decoded NS_DESIGNATED_INITIALIZER;
/// 初始化对象实例。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)init NS_UNAVAILABLE;

@end

#pragma mark - 定位图案（finder.go）

/// 扫描二值矩阵中的 1:1:3:1:1 定位图案，按 Score / Size 降序，前 256 个附带 7x7 外角。
/// @param bm 二值位矩阵。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @return NSValue 包装的 QCConcentricPattern 数组。
FOUNDATION_EXPORT NSArray<NSValue *> *QCFindFinderPatterns(QCBitMatrix *_Nullable bm, BOOL tryHarder);

/// 在 (cx, cy) 附近做水平 / 垂直 / 对角交叉验证并细化亚像素中心，成功时附带 7x7 外角。
/// @param bm 二值位矩阵。
/// @param cx 中心横坐标。
/// @param cy 中心纵坐标。
/// @param estimatedModuleSize 估计模块尺寸（像素）。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param outPattern 输出同心图案指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCLocateConcentricPattern(QCBitMatrix *_Nullable bm, double cx, double cy,
                                                 double estimatedModuleSize, BOOL tryHarder,
                                                 QCConcentricPattern *_Nullable outPattern);

/// 以 center 为圆心、moduleSize 为模块尺寸，通过 8 对反向射线细化同心环亚像素中心。
/// @param bm 二值位矩阵。
/// @param center 中心点坐标。
/// @param moduleSize 模块尺寸（像素）。
/// @param outCenter 输出中心点指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCCenterOfRing(QCBitMatrix *_Nullable bm, QCPoint center, double moduleSize,
                                      QCPoint *_Nullable outCenter);

/// 提取 7x7 定位图案的 4 个顺时针外角（TL, TR, BR, BL）。
/// @param bm 二值位矩阵。
/// @param center 中心点坐标。
/// @param moduleSize 模块尺寸（像素）。
/// @param outCorners 输出四个外角点数组。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCFindConcentricPatternCorners(QCBitMatrix *_Nullable bm, QCPoint center, double moduleSize,
                                                      QCPoint *_Nonnull outCorners);

/// 判断 5 段游程 [B,W,B,W,B] 是否近似 1:1:3:1:1（tryHarder 时接受更小尺寸）。
/// @param counts 游程长度数组。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCFindPattern(const int *_Nonnull counts, BOOL tryHarder);

#pragma mark - 分组（group.go）

/// 将检测到的同心图案分组成合法 QR 定位三元组（BL, TL, TR），按 Score 降序。
/// @param patterns 同心图案数组。
/// @param count 数量。
/// @param maxSets 边界参数 maxSets。
/// @param relaxed 参数 relaxed，用于控制当前方法的处理逻辑。
/// @return NSValue 包装的 QCFinderPatternSet 数组。
FOUNDATION_EXPORT NSArray<NSValue *> *QCGenerateFinderPatternSets(const QCConcentricPattern *_Nonnull patterns,
                                                                  int count, int maxSets, BOOL relaxed);

/// 由两个带 7x7 外角的定位图案预测缺失的第三个定位图案，生成补充三元组（最多 8 个）。
/// @param bm 二值位矩阵。
/// @param patterns 同心图案数组。
/// @param count 数量。
/// @return 返回结果数组；失败或为空时返回 nil。
FOUNDATION_EXPORT NSArray<NSValue *> *QCSynthesizeMissingFinderSets(QCBitMatrix *_Nullable bm,
                                                                    const QCConcentricPattern *_Nonnull patterns,
                                                                    int count);

#pragma mark - 对齐图案与边缘（alignment.go）

/// 在 estimate 周围螺旋搜索 5x5 对齐图案（B:W:B:W:B 核心 1:1:1），并细化亚像素中心。
/// @param bm 二值位矩阵。
/// @param gray 预提取的灰度图像。
/// @param moduleSize 模块尺寸（像素）。
/// @param estimate 参数 estimate，用于控制当前方法的处理逻辑。
/// @param searchRadius 参数 searchRadius，用于控制当前方法的处理逻辑。
/// @param outPoint 输出参数 outPoint，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
FOUNDATION_EXPORT BOOL QCLocateAlignmentPattern(QCBitMatrix *_Nullable bm, QCGrayImage *_Nullable gray,
                                                double moduleSize, QCPoint estimate, double searchRadius,
                                                QCPoint *_Nullable outPoint);

/// 沿定位图案第 2/3 层同心边缘追踪（CursorI 边界跟踪）并拟合回归直线。
/// @param bm 二值位矩阵。
/// @param p 输入点。
/// @param target 目标对象。
/// @param edge 参数 edge，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCRegressionLine *_Nonnull QCTraceLine(QCBitMatrix *_Nullable bm, QCPoint p, QCPoint target, int edge);

/// 垂直扫描定位图案边缘并拟合稳健回归直线（多处站点 + 离群裁剪）。
/// @param bm 二值位矩阵。
/// @param center 中心点坐标。
/// @param tangentDir 参数 tangentDir，用于控制当前方法的处理逻辑。
/// @param normalDir 参数 normalDir，用于控制当前方法的处理逻辑。
/// @param ms 参数 ms，用于控制当前方法的处理逻辑。
/// @param edgeNum 参数 edgeNum，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCRegressionLine *_Nonnull QCTraceFinderEdge(QCBitMatrix *_Nullable bm, QCPoint center,
                                                               QCPoint tangentDir, QCPoint normalDir,
                                                               double ms, int edgeNum);

#pragma mark - 采样（sampler.go）

/// Tier 1 平面单应采样解码；失败时仍通过 outCtx 返回供后续层级使用的上下文。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param outCtx 输出参数 outCtx，用于接收处理结果。
/// @param outQuad 成功时写入角点四边形
/// @return 成功返回解码结果，失败返回 nil。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSamplePlanar(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                           QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                           QCPlanarContext *_Nullable outCtx, QCQuad *_Nullable outQuad);

/// Tier 2 分片单应采样解码（使用版本 >= 2 的 NxN 对齐图案中心）。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param brAlign 参数 brAlign，用于控制当前方法的处理逻辑。
/// @param brAlignFound 参数 brAlignFound，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleTiledWithAlign(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                   QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                   int dim, QCTransform baseH, QCPoint brAlign,
                                                                   BOOL brAlignFound, QCQuad *_Nullable outQuad);

/// 同上，不带已知 BR 对齐图案。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleTiled(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                          QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                          int dim, QCTransform baseH, QCQuad *_Nullable outQuad);

/// Tier 3 Coons 曲面片曲线边界采样解码。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleCurvedCoons(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                int dim, QCTransform baseH, QCQuad *_Nullable outQuad);

/// 局部控制网格 + 正则化 TPS 强曲面兜底采样（边界控制点 + 可选右下对齐锚点，直接逆映射采样）。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图。
/// @param set 定位图案集合。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param brAlign 右下对齐图案中心。
/// @param brAlignFound 是否找到右下对齐图案。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleCurvedLocalTPS(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                    QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                    int dim, QCTransform baseH, QCPoint brAlign,
                                                                    BOOL brAlignFound, QCQuad *_Nullable outQuad);

/// Tier 4 参数化形变反演（径向 / 柱面 / 正弦波 / BR 角点微调）采样解码。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param brAlignFound 参数 brAlignFound，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleParametricDeform(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                     QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                     int dim, QCTransform baseH, BOOL brAlignFound,
                                                                     QCQuad *_Nullable outQuad);

#pragma mark - 顶层检测入口（detector.go）

/// 对单通道灰度图运行多级 QR 检测与解码级联。返回 QCDetectorResult 数组（无结果为空数组）。
/// @param gray 预提取的灰度图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @return 返回结果数组；失败或为空时返回 nil。
FOUNDATION_EXPORT NSArray<QCDetectorResult *> *QCDetectAndDecodeGray(QCGrayImage *_Nullable gray, QCDetectorOptions opts);

/// 先按亮度提取灰度图再检测解码。
/// @param image 输入图像。
/// @param opts 检测与解码选项；可为 NULL 使用默认值。
/// @return 返回结果数组；失败或为空时返回 nil。
FOUNDATION_EXPORT NSArray<QCDetectorResult *> *QCDetectAndDecodeCGImage(CGImageRef _Nullable image, QCDetectorOptions opts);

#pragma mark - NSValue 包装

@interface NSValue (QCDetector)
/// 执行 qc_valueWithConcentricPattern: 对应的业务逻辑。
/// @param pattern 同心图案数据。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
+ (NSValue *)qc_valueWithConcentricPattern:(QCConcentricPattern)pattern;
/// 执行 qc_concentricPatternValue 对应的业务逻辑。
/// @return 返回计算结果结构体。
- (QCConcentricPattern)qc_concentricPatternValue;
/// 执行 qc_valueWithFinderPatternSet: 对应的业务逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
+ (NSValue *)qc_valueWithFinderPatternSet:(QCFinderPatternSet)set;
/// 执行 qc_finderPatternSetValue 对应的业务逻辑。
/// @return 返回计算结果结构体。
- (QCFinderPatternSet)qc_finderPatternSetValue;
@end

NS_ASSUME_NONNULL_END