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
    QCPoint center;          ///< 亚像素中心坐标（像素）。
    double size;             ///< 外接 7x7 图案跨距（像素）。
    double moduleSize;       ///< 单个模块估计尺寸（size / 7，像素）。
    QCPoint corners[4];      ///< 顺时针 7x7 外角：TL, TR, BR, BL（像素）。
    BOOL hasCorners;         ///< corners 是否有效。
    double score;            ///< 匹配置信度（0..1 附近，越大越可信）。
} QCConcentricPattern;

/// 候选定位图案三元组（对应 Go FinderPatternSet）。
typedef struct {
    QCConcentricPattern bl;  ///< 左下（Bottom-Left）定位图案。
    QCConcentricPattern tl;  ///< 左上（Top-Left）定位图案。
    QCConcentricPattern tr;  ///< 右上（Top-Right）定位图案。
    double score;            ///< 三元组几何/尺度一致性置信度（越大越可信）。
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
    BOOL multi;                        ///< 是否尝试解码多个二维码。
    BOOL pureBarcode;                  ///< 纯条码模式（输入仅含 QR，无静区）。
    int maxResults;                    ///< > 0 时限制返回结果数；<= 0 表示不限制。
    BOOL returnUnreadableDetections;   ///< 是否返回检测到但无法解码的结果（decoded == NO）。
    QCDetectorEffort effort;           ///< 识别强度；零值对应 Fast，默认构造返回 Balanced。
    double timeBudgetMs;               ///< 本次检测时间预算（毫秒）；<= 0 表示不限制，超时后返回当前已得结果。
} QCDetectorOptions;

/// 默认选项（multi/pureBarcode/returnUnreadableDetections 为 NO，maxResults 为 0，默认 Balanced 识别强度）。
/// @return 返回检测选项结构体。
static inline QCDetectorOptions QCDetectorOptionsDefault(void) {
    QCDetectorOptions o = { NO, NO, 0, NO, QCDetectorEffortBalanced, 0.0 };
    return o;
}

/// 平面采样上下文（对应 Go planarContext），供 Tier 3 / Tier 4 复用。
typedef struct {
    int dim;                ///< 已识别的模块矩阵边长（0 表示尚未确定）。
    QCTransform baseH;      ///< 由定位图案与对齐图案估计的基准平面单应变换。
    QCPoint brAlign;        ///< 检测到的右下角对齐图案中心坐标（原始/当前坐标）。
    BOOL brAlignFound;      ///< 右下角对齐图案是否有效。
    BOOL plausible;         ///< 当前采样维度是否通过核心结构与比例校验（可信）。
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

/// 使用指定参数初始化检测结果对象。
/// @param text 解码文本（可为空字符串，表示未解码）。
/// @param rawBytes 原始解码字节数据（可为 nil）。
/// @param quad 二维码图像坐标系四角（0=TL, 1=TR, 2=BR, 3=BL）。
/// @param version 二维码版本号（1..40；未解码传 0）。
/// @param ecLevel 纠错等级名称（"L"/"M"/"Q"/"H"；未解码传空字符串）。
/// @param orientation 沿 TL -> TR 边的方向角（度）。
/// @param decoded 是否已成功解码。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *_Nullable)rawBytes
                        quad:(QCQuad)quad
                     version:(int)version
                     ecLevel:(NSString *)ecLevel
                 orientation:(double)orientation
                     decoded:(BOOL)decoded NS_DESIGNATED_INITIALIZER;

/// 不可用的默认初始化方法（请使用指定初始化方法）。
/// @return 始终返回 nil。
- (instancetype)init NS_UNAVAILABLE;

@end

#pragma mark - 定位图案（finder.go）

/// 扫描二值矩阵中的 1:1:3:1:1 定位图案，按 Score / Size 降序，前 256 个附带 7x7 外角。
/// @param bm 二值位矩阵。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @return NSValue 包装的 QCConcentricPattern 数组；无结果时返回空数组。
FOUNDATION_EXPORT NSArray<NSValue *> *QCFindFinderPatterns(QCBitMatrix *_Nullable bm, BOOL tryHarder);

/// 在 (cx, cy) 附近做水平 / 垂直 / 对角交叉验证并细化亚像素中心，成功时附带 7x7 外角。
/// @param bm 二值位矩阵。
/// @param cx 中心横坐标（像素）。
/// @param cy 中心纵坐标（像素）。
/// @param estimatedModuleSize 估计模块尺寸（像素）。
/// @param tryHarder 是否启用更宽松的检测策略。
/// @param outPattern 可选输出，成功时写入识别到的同心图案（中心、尺寸、角点与得分）。
/// @return 验证通过并生成图案返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCLocateConcentricPattern(QCBitMatrix *_Nullable bm, double cx, double cy,
                                                 double estimatedModuleSize, BOOL tryHarder,
                                                 QCConcentricPattern *_Nullable outPattern);

/// 以 center 为圆心、moduleSize 为模块尺寸，通过 8 对反向射线细化同心环亚像素中心。
/// @param bm 二值位矩阵。
/// @param center 初始中心点坐标。
/// @param moduleSize 单个模块的估计尺寸（像素）。
/// @param outCenter 可选输出，成功时写入细化后的中心；失败时写回原始 center。
/// @return 有效射线权重足够并完成细化返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCCenterOfRing(QCBitMatrix *_Nullable bm, QCPoint center, double moduleSize,
                                      QCPoint *_Nullable outCenter);

/// 提取 7x7 定位图案的 4 个顺时针外角（TL, TR, BR, BL）。
/// @param bm 二值位矩阵。
/// @param center 定位图案中心点坐标。
/// @param moduleSize 单个模块的估计尺寸（像素）。
/// @param outCorners 输出四个外角点数组（长度 4，按顺时针顺序写入）；失败时清零。
/// @return 四个角点均有效返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCFindConcentricPatternCorners(QCBitMatrix *_Nullable bm, QCPoint center, double moduleSize,
                                                      QCPoint *_Nonnull outCorners);

/// 判断 5 段游程 [B,W,B,W,B] 是否近似 1:1:3:1:1（tryHarder 时接受更小尺寸）。
/// @param counts 长度为 5 的游程数组 [外黑, 白, 中心黑, 白, 外黑]。
/// @param tryHarder 是否启用更宽松的匹配阈值。
/// @return 匹配成功返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCFindPattern(const int *_Nonnull counts, BOOL tryHarder);

#pragma mark - 分组（group.go）

/// 将检测到的同心图案分组成合法 QR 定位三元组（BL, TL, TR），按 Score 降序。
/// @param patterns 同心定位图案数组（长度至少 count）。
/// @param count 同心图案数量；少于 3 时无结果。
/// @param maxSets 候选三元组数量上限；大于 0 时生效（内部会按图案规模调整并截断到 400）。
/// @param relaxed 是否放宽尺寸比、边长比与夹角余弦阈值以容纳畸变/透视场景。
/// @return NSValue 包装的 QCFinderPatternSet 数组；无合法三元组时返回空数组。
FOUNDATION_EXPORT NSArray<NSValue *> *QCGenerateFinderPatternSets(const QCConcentricPattern *_Nonnull patterns,
                                                                  int count, int maxSets, BOOL relaxed);

/// 由两个带 7x7 外角的定位图案预测缺失的第三个定位图案，生成补充三元组（最多 8 个）。
/// @param bm 二值位矩阵，用于校验预测角点的黑白结构。
/// @param patterns 同心定位图案数组。
/// @param count 同心图案数量；带外角图案不足 2 个时无补充结果。
/// @return NSValue 包装的 QCFinderPatternSet 数组；无补充结果时返回空数组。
FOUNDATION_EXPORT NSArray<NSValue *> *QCSynthesizeMissingFinderSets(QCBitMatrix *_Nullable bm,
                                                                    const QCConcentricPattern *_Nonnull patterns,
                                                                    int count);

#pragma mark - 对齐图案与边缘（alignment.go）

/// 在 estimate 周围螺旋搜索 5x5 对齐图案（B:W:B:W:B 核心 1:1:1），并细化亚像素中心。
/// @param bm 二值位矩阵，用于 1:1:1 核心结构校验。
/// @param gray 可选灰度图，用于亚像素细化；可为 NULL。
/// @param moduleSize 单个模块的估计尺寸（像素），需大于 0。
/// @param estimate 对齐图案的初始估计坐标（像素）。
/// @param searchRadius 搜索半径（像素），需大于 0。
/// @param outPoint 可选输出，找到时写入细化后的对齐图案中心坐标。
/// @return 找到可信对齐图案返回 YES，否则返回 NO。
FOUNDATION_EXPORT BOOL QCLocateAlignmentPattern(QCBitMatrix *_Nullable bm, QCGrayImage *_Nullable gray,
                                                double moduleSize, QCPoint estimate, double searchRadius,
                                                QCPoint *_Nullable outPoint);

/// 沿定位图案第 2/3 层同心边缘追踪（CursorI 边界跟踪）并拟合回归直线。
/// @param bm 二值位矩阵。
/// @param p 追踪起点（位于待追踪边缘上的像素）。
/// @param target 追踪方向参考点；射线从 p 指向 target 决定切向。
/// @param edge 外侧法向的边界跳变序号（正负决定法向取切向的左侧或右侧）。
/// @return 返回拟合得到的回归直线对象；参数无效时返回空直线对象（点数不足）。
FOUNDATION_EXPORT QCRegressionLine *_Nonnull QCTraceLine(QCBitMatrix *_Nullable bm, QCPoint p, QCPoint target, int edge);

/// 垂直扫描定位图案边缘并拟合稳健回归直线（多处站点 + 离群裁剪）。
/// @param bm 二值位矩阵。
/// @param center 定位图案中心点坐标。
/// @param tangentDir 边缘切线方向向量（内部归一化）。
/// @param normalDir 沿切向站点向外扫描的法线方向向量（内部归一化）。
/// @param ms 单个模块的估计尺寸（像素），决定站点分布范围与最大扫描距离。
/// @param edgeNum 向外扫描时遇到的目标黑白跳变序号（从 1 开始，对应第几层边缘）。
/// @return 返回拟合得到的回归直线对象；参数无效或无有效站点时返回空直线对象。
FOUNDATION_EXPORT QCRegressionLine *_Nonnull QCTraceFinderEdge(QCBitMatrix *_Nullable bm, QCPoint center,
                                                               QCPoint tangentDir, QCPoint normalDir,
                                                               double ms, int edgeNum);

#pragma mark - 采样（sampler.go）

/// Tier 1 平面单应采样解码；失败时仍通过 outCtx 返回供后续层级使用的上下文。
/// @param gray 可选灰度图，用于亚像素与置信度采样；与 bm 至少提供一个非 nil。
/// @param bm 可选二值位矩阵，用于模块黑白采样；与 gray 至少提供一个非 nil。
/// @param integ 可选积分图，用于采样过程中的局部阈值判断；可为 NULL。
/// @param set 定位图案三元组（TL/TR/BL 中心、模块尺寸与得分）。
/// @param outCtx 可选输出，写入本次采样得到的平面上下文（维度、初估单应、右下对齐点与合理性）。
/// @param outQuad 可选输出，解码成功时写入图像坐标系下估计的二维码四角（TL, TR, BR, BL）。
/// @return 成功返回解码结果，失败返回 nil。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSamplePlanar(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                           QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                           QCPlanarContext *_Nullable outCtx, QCQuad *_Nullable outQuad);

/// Tier 2 分片单应采样解码（使用版本 >= 2 的 NxN 对齐图案中心）。
/// @param gray 可选灰度图，用于亚像素与置信度采样；与 bm 至少提供一个非 nil。
/// @param bm 可选二值位矩阵，用于模块黑白采样；与 gray 至少提供一个非 nil。
/// @param integ 可选积分图，用于局部阈值判断；可为 NULL。
/// @param set 定位图案三元组（TL/TR/BL 中心、模块尺寸与得分）。
/// @param dim 待采样的模块矩阵边长（21..177）。
/// @param baseH 由定位图案或前序 Tier 估计出的基准平面单应变换。
/// @param brAlign 检测到的右下角对齐图案中心坐标（图像坐标系）。
/// @param brAlignFound 右下角对齐图案是否可信；为 NO 时忽略 brAlign。
/// @param outQuad 可选输出，解码成功时写入图像坐标系下估计的二维码四角。
/// @return 成功返回解码结果，失败返回 nil。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleTiledWithAlign(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                   QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                   int dim, QCTransform baseH, QCPoint brAlign,
                                                                   BOOL brAlignFound, QCQuad *_Nullable outQuad);

/// Tier 2 分片单应采样解码（不带已知的右下角对齐图案）。
/// @param gray 可选灰度图，用于亚像素与置信度采样；与 bm 至少提供一个非 nil。
/// @param bm 可选二值位矩阵，用于模块黑白采样；与 gray 至少提供一个非 nil。
/// @param integ 可选积分图，用于局部阈值判断；可为 NULL。
/// @param set 定位图案三元组（TL/TR/BL 中心、模块尺寸与得分）。
/// @param dim 待采样的模块矩阵边长（21..177）。
/// @param baseH 基准平面单应变换。
/// @param outQuad 可选输出，解码成功时写入图像坐标系下估计的二维码四角。
/// @return 成功返回解码结果，失败返回 nil。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleTiled(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                          QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                          int dim, QCTransform baseH, QCQuad *_Nullable outQuad);

/// Tier 3 Coons 曲面片曲线边界采样解码。
/// @param gray 可选灰度图，用于亚像素与置信度采样；与 bm 至少提供一个非 nil。
/// @param bm 可选二值位矩阵，用于模块黑白采样；与 gray 至少提供一个非 nil。
/// @param integ 可选积分图，用于局部阈值判断；可为 NULL。
/// @param set 定位图案三元组（TL/TR/BL 中心、模块尺寸与得分）。
/// @param dim 待采样的模块矩阵边长（21..177）。
/// @param baseH 由前序 Tier 提供的基准平面单应变换。
/// @param outQuad 可选输出，解码成功时写入图像坐标系下估计的二维码四角。
/// @return 成功返回解码结果，失败返回 nil。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleCurvedCoons(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                int dim, QCTransform baseH, QCQuad *_Nullable outQuad);

/// 局部控制网格 + 正则化 TPS 强曲面兜底采样（边界控制点 + 可选右下对齐锚点，直接逆映射采样）。
/// @param gray 可选灰度图，用于亚像素与置信度采样；与 bm 至少提供一个非 nil。
/// @param bm 可选二值位矩阵，用于模块黑白采样；与 gray 至少提供一个非 nil。
/// @param integ 可选积分图，用于局部阈值判断；可为 NULL。
/// @param set 定位图案三元组（TL/TR/BL 中心、模块尺寸与得分）。
/// @param dim 待采样的模块矩阵边长（21..177）。
/// @param baseH 由前序 Tier 提供的基准平面单应变换。
/// @param brAlign 检测到的右下角对齐图案中心坐标（图像坐标系）。
/// @param brAlignFound 右下角对齐图案是否可信；为 NO 时仅使用定位图案约束。
/// @param outQuad 可选输出，解码成功时写入图像坐标系下估计的二维码四角。
/// @return 成功返回解码结果，失败返回 nil。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleCurvedLocalTPS(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                    QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                    int dim, QCTransform baseH, QCPoint brAlign,
                                                                    BOOL brAlignFound, QCQuad *_Nullable outQuad);

/// Tier 4 参数化形变反演（径向 / 柱面 / 正弦波 / BR 角点微调）采样解码。
/// @param gray 可选灰度图，用于亚像素与置信度采样；与 bm 至少提供一个非 nil。
/// @param bm 可选二值位矩阵，用于模块黑白采样；与 gray 至少提供一个非 nil。
/// @param integ 可选积分图，用于局部阈值判断；可为 NULL。
/// @param set 定位图案三元组（TL/TR/BL 中心、模块尺寸与得分）。
/// @param dim 待采样的模块矩阵边长（21..177）。
/// @param baseH 由前序 Tier 提供的基准平面单应变换。
/// @param brAlignFound 是否存在可信的右下角对齐图案（用于约束形变参数搜索）。
/// @param outQuad 可选输出，解码成功时写入图像坐标系下估计的二维码四角。
/// @return 成功返回解码结果，失败返回 nil。
FOUNDATION_EXPORT QCDecodeResult *_Nullable QCSampleParametricDeform(QCGrayImage *_Nullable gray, QCBitMatrix *_Nullable bm,
                                                                     QCIntegralImage *_Nullable integ, QCFinderPatternSet set,
                                                                     int dim, QCTransform baseH, BOOL brAlignFound,
                                                                     QCQuad *_Nullable outQuad);

#pragma mark - 顶层检测入口（detector.go）

/// 对单通道灰度图运行多级 QR 检测与解码级联。
/// @param gray 输入灰度图；为 nil 或尺寸无效时返回空数组。
/// @param opts 检测与解码选项（multi/effort/maxResults/timeBudgetMs 等；零值按默认 Fast 处理）。
/// @return 返回 QCDetectorResult 数组（按发现顺序，可能包含 decoded == NO 的未解码项）；无结果时返回空数组。
FOUNDATION_EXPORT NSArray<QCDetectorResult *> *QCDetectAndDecodeGray(QCGrayImage *_Nullable gray, QCDetectorOptions opts);

/// 先按亮度提取灰度图再检测解码。
/// @param image 输入 CGImageRef；为 NULL 时返回空数组。
/// @param opts 检测与解码选项（multi/effort/maxResults/timeBudgetMs 等）。
/// @return 返回 QCDetectorResult 数组；无结果或图像无效时返回空数组。
FOUNDATION_EXPORT NSArray<QCDetectorResult *> *QCDetectAndDecodeCGImage(CGImageRef _Nullable image, QCDetectorOptions opts);

#pragma mark - NSValue 包装

@interface NSValue (QCDetector)
/// 将同心定位图案结构体包装为 NSValue。
/// @param pattern 同心定位图案结构体（中心、尺寸、角点与得分）。
/// @return 返回包装后的 NSValue 对象。
+ (NSValue *)qc_valueWithConcentricPattern:(QCConcentricPattern)pattern;
/// 从 NSValue 中取出同心定位图案结构体。
/// @return 返回存储的 QCConcentricPattern 结构体值。
- (QCConcentricPattern)qc_concentricPatternValue;
/// 将定位图案三元组结构体包装为 NSValue。
/// @param set 定位图案三元组结构体（BL/TL/TR 与得分）。
/// @return 返回包装后的 NSValue 对象。
+ (NSValue *)qc_valueWithFinderPatternSet:(QCFinderPatternSet)set;
/// 从 NSValue 中取出定位图案三元组结构体。
/// @return 返回存储的 QCFinderPatternSet 结构体值。
- (QCFinderPatternSet)qc_finderPatternSetValue;
@end

NS_ASSUME_NONNULL_END
