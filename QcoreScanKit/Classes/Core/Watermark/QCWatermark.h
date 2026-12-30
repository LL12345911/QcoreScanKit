//
//  QCWatermark.h
//  QcoreScanKit
//
//  隐藏式图片数字水印（水印码）生成与提取公开 API。
//  独立可选模块：不参与 QR / OneD / TwoD / MaxiCode 扫码链路，默认不引入。
//  采用 8×8 DCT 中频系数差分嵌入，支持同尺寸图片（含 PNG / JPEG 再压缩）提取。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// 水印模块错误域。
FOUNDATION_EXPORT NSErrorDomain const QCWatermarkErrorDomain;

/// 水印模块错误码。
typedef NS_ENUM(NSInteger, QCWatermarkErrorCode) {
    QCWatermarkErrorInvalidArgument = 1,   ///< 尺寸、选项或输出路径非法。
    QCWatermarkErrorInvalidPayload = 2,    ///< 水印文本为空或 UTF-8 长度超限。
    QCWatermarkErrorNilImage = 3,          ///< 输入图像为空。
    QCWatermarkErrorImageTooSmall = 4,     ///< 输入图像过小，无法容纳完整水印帧。
    QCWatermarkErrorImageRead = 5,         ///< 图像像素读取失败。
    QCWatermarkErrorImageWrite = 6,        ///< PNG 生成或文件写出失败。
    QCWatermarkErrorNotDetected = 7,       ///< 未检测到有效水印，或校验失败。
};

/// 水印容量与默认载体尺寸。
typedef NS_ENUM(NSInteger, QCWatermarkLimits) {
    QCWatermarkMaxPayloadBytes = 58,       ///< 固定帧模式水印文本 UTF-8 最大字节数（27..58 字节使用 512-bit 扩容帧，约 19 个汉字）；抗攻击盲水印超过 58 字节时自动切换扩展自由水印模式，容量见 QCWatermarkExtendedMaxPayloadBytes。
    QCWatermarkDefaultCarrierSize = 600,   ///< 默认载体图片边长（像素）。
    QCWatermarkLegacyMaxPayloadBytes = 26, ///< 旧版 256-bit 帧的兼容载荷上限；不超过 26 字节时沿用旧版帧，保证旧图可继续提取。
    QCWatermarkCoreRobustMaxPayloadBytes = 120, ///< 高鲁棒核心重复帧（RS 128 / 2040 bit，全图分块重复投票）最大载荷字节数；载荷 59..120 字节且载体分块足够时自动启用，优先保留重要字段。
};

/// 水印嵌入算法。
typedef NS_ENUM(NSInteger, QCWatermarkAlgorithm) {
    /// 标准 8×8 DCT 中频系数差分算法：同尺寸图片（含 PNG / JPEG 再压缩）提取，旧版本默认行为。
    QCWatermarkAlgorithmDCTDifferential = 0,
    /// 抗攻击盲水印算法（Haar DWT + 4×4 DCT + SVD 奇异值量化）：可抵抗 JPEG、噪声、遮挡与亮度/旋转/缩放还原等攻击；通过 QCWatermarkOptions.algorithm 显式开启。
    QCWatermarkAlgorithmBlindDWT = 1,
};

/// 水印嵌入选项。
typedef struct {
    /// 中频系数差分强度（DCT 系数单位），默认 24；允许范围 8..64。
    /// 数值越大越抗压缩，但对图像细节影响越明显。
    /// 选择 QCWatermarkAlgorithmBlindDWT 时按 d1 = strength * 1.5（默认 36）、
    /// d2 = strength * 5/6（默认 20）映射到盲水印奇异值量化步长。
    double strength;
    /// 嵌入算法，默认 QCWatermarkAlgorithmDCTDifferential；提取端自动兼容两种算法，无需指定。
    QCWatermarkAlgorithm algorithm;
    /// YES 时抗攻击盲水印仅修改亮度通道 Y、保持 U/V 色度不变，默认 NO。
    /// 需要短载荷时可配合不超过 26 字节的紧凑载荷与 strength = 24 使用，降低平滑区域块状痕迹；
    /// 提取端自动兼容仅亮度固定帧与旧版三通道固定帧，无需指定。
    BOOL lumaOnly;
    /// P5 画质开关（默认 NO）：标准 DCT 路径按 8×8 亮度纹理自适应提升差分强度（纹理区最高 34/28 倍，平滑区不降低），
    /// 仅改幅度不改符号，提取端符号判决不受影响；选择盲水印算法时同步映射到 QCBlindWatermarkOptions.adaptiveStrength。
    /// 与 Python WatermarkOptions.adaptive_strength 对齐；关闭时位流与旧版逐字节一致。
    BOOL adaptiveStrength;
    /// P5 画质开关（默认 NO）：盲水印可见性优化扩展到纹理块（0.15 判决余量，纹理区 PSNR 提升但强攻击下可能退化），仅盲水印算法生效；
    /// 映射到 QCBlindWatermarkOptions.textureVisibility。与 Python WatermarkOptions.texture_visibility 对齐。
    BOOL textureVisibility;
    /// 帧级 Reed-Solomon 纠错（默认 NO）：仅盲水印算法生效，映射到 QCBlindWatermarkOptions.frameEcc
    /// （512-bit v3 帧，48 字节数据 + 16 字节 RS 校验，可纠 ≤8 字节错，载荷上限 44 字节）。
    /// 与 Python WatermarkOptions.frame_ecc 对齐；关闭时位流与旧版逐字节一致。
    BOOL frameEcc;
    /// 饱和块余量压缩（默认 NO）：仅盲水印算法生效，映射到 QCBlindWatermarkOptions.saturationHeadroom
    /// （嵌入前压缩饱和 8×8 瓦片，避免棋盘格/高频条纹/近纯白块在重编码后丢帧）。
    /// 与 Python WatermarkOptions.saturation_headroom 对齐；关闭时位流与旧版逐字节一致。
    BOOL saturationHeadroom;
    /// 高光余量软拐点（默认 NO）：仅盲水印算法生效，映射到 QCBlindWatermarkOptions.highlightHeadroom
    /// （嵌入前压缩 >200 的通道值以抵抗提亮类截断攻击）。与 Python WatermarkOptions.highlight_headroom 对齐。
    BOOL highlightHeadroom;
    /// 下采样鲁棒（默认 NO）：仅盲水印算法生效，映射到 QCBlindWatermarkOptions.downscaleRobust
    /// （半分辨率辅助网格嵌入，使 0.5× 下采样后仍可恢复；提取端自动追加 0.5× 候选）。
    /// 与 Python WatermarkOptions.downscale_robust 对齐；关闭时位流与旧版逐字节一致。
    BOOL downscaleRobust;
} QCWatermarkOptions;

/// 默认水印嵌入选项：strength = 24、algorithm = QCWatermarkAlgorithmDCTDifferential、lumaOnly = NO。
/// @return 返回初始化后的选项。
FOUNDATION_EXPORT QCWatermarkOptions QCWatermarkOptionsDefault(void);

/// 计算抗攻击盲水印在指定载体尺寸下的扩展自由水印最大载荷字节数。
/// 当载荷超过 QCWatermarkMaxPayloadBytes（58 字节）且选项为 QCWatermarkAlgorithmBlindDWT 时，
/// 自动改用扩展自由水印：严格对齐 blind_watermark 原版 `wm_size < block_num` 约束，
/// 单通道分块数 = floor((width + (width & 1)) / 8) × floor((height + (height & 1)) / 8)，
/// 可嵌入比特数 = 分块数 - 1；扩展帧（version = 4）包含 7 字节帧头（magic 2 + version 1 + 长度 2 + CRC16 2）与
/// Reed-Solomon（223 字节数据 + 32 字节校验，每块可纠 16 字节错误）纠错开销，其余为载荷。
/// 例如 600×600 为 5625 个分块、最多 600 字节（约 200 个汉字）；1080×1920 最多 3530 字节；2000×2000 最多 6813 字节。
/// 支持宽高均不超过 16384、总像素不超过 200,000,000 的载体（覆盖 4800 万像素照片及 2 亿像素以内超大图）；
/// 因扩展帧 payload 长度字段为 16 位，返回值最多为 65535 字节，与嵌入时的实际可编码上限一致。
/// @param width 载体宽度（像素），传 0 使用默认 600。
/// @param height 载体高度（像素），传 0 使用默认 600。
/// @return 返回最大载荷字节数；尺寸非法、超出支持范围或容量不足 8 字节时返回 0。
FOUNDATION_EXPORT NSUInteger QCWatermarkExtendedMaxPayloadBytes(int width, int height);

/// 计算建议的紧凑载荷容量：小图（总像素低于 200 万）优先使用高鲁棒核心重复帧容量（120 字节），
/// 分块不足以启用核心重复帧时，按固定帧（256/512 bit）与扩展帧的实际容量取较大值并限制在 120 字节内；
/// 大图返回扩展自由水印最大载荷字节数。
/// 小图容量不足时由调用方结合 QCWatermarkCompactPayloadDataFittingCapacity 按信息重要程度逐项丢弃次要字段，
/// 直到载荷能够容纳；大图仍写入完整优先字段集，不缩短常规载荷。
/// @param width 载体宽度（像素），传 0 使用默认 600。
/// @param height 载体高度（像素），传 0 使用默认 600。
/// @return 返回建议容量字节数；尺寸非法或任何模式都无法容纳水印帧时返回 0。
FOUNDATION_EXPORT NSUInteger QCWatermarkRecommendedPayloadCapacity(int width, int height);

/// 单个图片水印提取结果。
@interface QCWatermarkResult : NSObject

/// 提取到的水印文本。
@property (nonatomic, readonly, copy) NSString *text;

/// 水印帧 CRC 校验是否通过；当前成功返回的结果均为 YES。
@property (nonatomic, readonly) BOOL valid;

/// 平均投票置信度，范围 0..1；越接近 1 表示各分块判定越一致。
@property (nonatomic, readonly) double confidence;

/// 参与投票的分块总数（标准 DCT 为 8×8 分块数，抗攻击盲水印为 4×4 DWT 分块数：三通道为 ×3，仅亮度为 ×1）。
@property (nonatomic, readonly) NSUInteger blockCount;

/// 实际命中的水印算法，用于区分标准 DCT 与抗攻击盲水印提取结果。
@property (nonatomic, readonly) QCWatermarkAlgorithm algorithm;

/// 命中的水印帧比特数（256 为兼容帧，512 为扩容帧；扩展自由水印模式为有效帧头 + 载荷 + CRC 所需比特数）。
@property (nonatomic, readonly) NSUInteger frameBits;

/// 是否命中扩展自由水印模式（载荷超过 58 字节的抗攻击盲水印，按载体分块容量嵌入）。
@property (nonatomic, readonly) BOOL extended;

/// 转为字典表示，便于日志与跨进程传输。
/// @return 返回包含 text、valid、confidence、block_count、algorithm、frame_bits、extended 的字典。
- (NSDictionary<NSString *, id> *)jsonDictionary;

@end

/// 按字段优先级将业务元数据裁剪为可容纳的紧凑 JSON 载荷。
/// 完整数据可容纳时返回未裁剪 JSON（truncated = NO）；容量不足时依次删除 dropOrder 中列出的字段并设置 truncated = YES，
/// 每删除一个字段都会重新序列化为紧凑 JSON（key 排序、无多余空白），直到长度不超过 capacityBytes。
/// schema、version、truncated 三个结构字段不会被删除；dropOrder 中不存在的字段会跳过。
/// @param metadata 业务元数据字典，需为合法 JSON 对象。
/// @param dropOrder 按“最不重要 → 最重要”排列的可丢弃字段名列表；空数组表示不裁剪字段。
/// @param capacityBytes 允许的最大 UTF-8 字节数（通常取 QCWatermarkExtendedMaxPayloadBytes(width, height)）。
/// @param outTruncated 成功返回时写入是否发生了字段裁剪；可为 NULL。
/// @return 成功返回紧凑 JSON 数据；metadata 非法或删完可丢弃字段后仍超出容量返回 nil。
FOUNDATION_EXPORT NSData *_Nullable QCWatermarkCompactJSONDataFittingCapacity(NSDictionary<NSString *, id> *metadata,
                                                                               NSArray<NSString *> *dropOrder,
                                                                               NSUInteger capacityBytes,
                                                                               BOOL *_Nullable outTruncated);

/// 按默认字段优先级将业务元数据裁剪为可容纳的水印载荷。
/// 默认优先级（最不重要 → 最重要）：extra、remark、appBuildNumber、timeZone、locale、userName、realName、
/// companyName、device、nameFlag、image、objectKey；核心字段（最重要 → 次要）：traceId、uploadTime、app、
/// companyCode、companyId、userId。
/// 完整紧凑 JSON 能容纳时原样返回（truncated = NO）；否则按默认优先级逐项删除次要字段，
/// 每次删除后重新序列化，一旦长度不超过 capacityBytes 立即停止（保留最多字段）。
/// 若所有次要字段删除后仍超限，则继续按核心字段次要程度依次删除 appVersion、userId、companyId、companyCode、
/// app、uploadTime，保留 traceId 到最后；仍超限时依次移除 schema、version、truncated 结构字段，
/// 始终输出合法 JSON（不再回退 `v1|...` 紧凑串）。
/// @param metadata 业务元数据字典，需为合法 JSON 对象。
/// @param capacityBytes 允许的最大 UTF-8 字节数。
/// @param outTruncated 成功返回时写入是否发生了字段丢弃；可为 NULL。
/// @return 成功返回紧凑 JSON 数据；metadata 非法或仅剩 traceId 仍超出容量返回 nil。
FOUNDATION_EXPORT NSData *_Nullable QCWatermarkCompactPayloadDataFittingCapacity(NSDictionary<NSString *, id> *metadata,
                                                                                 NSUInteger capacityBytes,
                                                                                 BOOL *_Nullable outTruncated);

#pragma mark - 嵌入 / 生成 API

/// 向已有图片嵌入隐藏水印，返回同尺寸新图片。
/// 载荷不超过 26 个 UTF-8 字节时使用 256-bit 帧，最小尺寸 128×128 像素（至少 256 个分块）；
/// 载荷为 27..58 个 UTF-8 字节时使用 512-bit 扩容帧，最小尺寸 192×192 像素（标准 DCT 算法，至少 512 个 8×8 分块；
/// 抗攻击盲水印算法约 184×184 像素，至少 512 个 4×4 DWT 分块）。
/// @param image 输入图像，不能为 NULL；抗攻击盲水印支持单边最大 16384 像素、总像素不超过 200,000,000。
/// @param payload 水印文本，不能为空；标准 DCT 最多 QCWatermarkMaxPayloadBytes（58）字节，
/// 抗攻击盲水印超过 58 字节时自动使用扩展自由水印，上限由 QCWatermarkExtendedMaxPayloadBytes(width, height) 决定（宽高需在 1..16384 且总像素不超过 200,000,000）；
/// 扩展模式固定只写亮度通道 Y、保持 U/V 色度不变；固定帧盲水印在 opts.lumaOnly = YES 时同样只写亮度通道。
/// 提取端自动兼容旧版三通道扩展水印与旧版三通道固定帧水印，无需额外指定。
/// @param opts 嵌入选项；传 NULL 使用默认强度 24 与标准 DCT 算法，传 algorithm = QCWatermarkAlgorithmBlindDWT 启用抗攻击盲水印。
/// @param error 失败时写入错误对象；成功时可传 NULL。
/// @return 返回嵌入水印后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCWatermarkEmbedImage(CGImageRef _Nullable image,
                                                             NSString *payload,
                                                             const QCWatermarkOptions *_Nullable opts,
                                                             NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(embed(image:payload:options:error:));

/// 生成一张带隐藏水印的默认视觉载体图片。
/// @param payload 水印文本，不能为空；标准 DCT 最多 58 字节（不超过 26 字节使用 256-bit 帧，27..58 字节使用 512-bit 扩容帧）；
/// 抗攻击盲水印超过 58 字节时自动使用扩展自由水印，600×600 载体最多可容纳 600 字节。
/// @param width 输出图片宽度（像素），默认 600，至少 128。
/// @param height 输出图片高度（像素），默认 600，至少 128；width*height 需容纳至少 256 个 8×8 分块（扩容帧需至少 512 个）。
/// @param opts 嵌入选项；传 NULL 使用默认强度。
/// @param error 失败时写入错误对象；成功时可传 NULL。
/// @return 返回新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCWatermarkCreateCarrierImage(NSString *payload,
                                                                     int width,
                                                                     int height,
                                                                     const QCWatermarkOptions *_Nullable opts,
                                                                     NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(makeCarrierImage(payload:width:height:options:error:));

/// 生成带隐藏水印的 PNG 图片数据。
/// 编码规则与 QCWatermarkCreateCarrierImage 一致。
/// @param payload 水印文本。
/// @param width 输出图片宽度（像素）；传 0 使用默认 600。
/// @param height 输出图片高度（像素）；传 0 使用默认 600。
/// @param opts 嵌入选项；传 NULL 使用默认强度。
/// @param error 失败时写入错误对象。
/// @return PNG 数据；失败返回 nil。
FOUNDATION_EXPORT NSData *_Nullable QCWatermarkGeneratePNGData(NSString *payload,
                                                               int width,
                                                               int height,
                                                               const QCWatermarkOptions *_Nullable opts,
                                                               NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(makePNGData(payload:width:height:options:error:));

/// 生成带隐藏水印的 PNG 图片并保存为文件；采用原子写入，已存在同名文件会被覆盖。
/// @param payload 水印文本。
/// @param filePath 输出 PNG 文件路径，不能为空。
/// @param width 输出图片宽度（像素）；传 0 使用默认 600。
/// @param height 输出图片高度（像素）；传 0 使用默认 600。
/// @param opts 嵌入选项；传 NULL 使用默认强度。
/// @param error 失败时写入错误对象。
/// @return 保存成功返回 YES；失败返回 NO。
FOUNDATION_EXPORT BOOL QCWatermarkWritePNGDataToFile(NSString *payload,
                                                     NSString *filePath,
                                                     int width,
                                                     int height,
                                                     const QCWatermarkOptions *_Nullable opts,
                                                     NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(writePNGData(payload:to:width:height:options:error:));

#pragma mark - 提取 API

/// 从图片中提取隐藏水印。
/// 同时兼容旧版 256-bit 帧（载荷 ≤26 字节）与扩容 512-bit 帧（载荷 27..58 字节），
/// 并自动兼容标准 DCT 水印与抗攻击盲水印（先尝试标准 DCT 解码，再回退到盲水印/扩展自由水印提取；超过 1600 万像素的大图标准 DCT 改用逐条带读取完成原尺寸对齐提取，避免一次性分配整图 RGBA 缓冲）。
/// 抗攻击盲水印与扩展自由水印支持单边最大 16384 像素、总像素不超过 200,000,000 的图片；固定帧盲水印在 64,000,000 像素以内保留四方向旋转回退，扩展自由水印在超过约 420 万像素时仅尝试原方向。
/// 标准 DCT 水印对 PNG 与高质量 JPEG 再压缩有较好容忍度，图片被重缩放、旋转、裁剪后由盲水印兜底；
/// 抗攻击盲水印可容忍 JPEG、噪声、局部遮挡与亮度/旋转/缩放还原，但大幅裁剪、强透视或未还原的几何变形仍可能失败。
/// @param image 输入图像，不能为 NULL。
/// @param error 未检测到有效水印或参数非法时写入错误对象；成功时可传 NULL。
/// @return 提取成功返回结果对象；失败返回 nil。
FOUNDATION_EXPORT QCWatermarkResult *_Nullable QCWatermarkExtract(CGImageRef image,
                                                                  NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extract(_:error:));

#pragma mark - 多层水印叠加与几何搜索入口

/// 多层水印叠加中的单层定义：payload + 算法（标准 DCT / 抗攻击盲水印）。
/// 与 Python `qcore_watermark.WatermarkLayer` 对齐；同一算法叠加多层会互相覆盖，仅支持 DCT 层与盲水印层各一层。
@interface QCWatermarkLayer : NSObject
/// 该层水印文本。
@property (nonatomic, readonly, copy) NSString *payload;
/// 该层使用的嵌入算法。
@property (nonatomic, readonly) QCWatermarkAlgorithm algorithm;
/// 创建单层水印定义。
/// @param payload 水印文本，不能为空。
/// @param algorithm 该层使用的算法（标准 DCT 或抗攻击盲水印）。
+ (instancetype)layerWithPayload:(NSString *)payload algorithm:(QCWatermarkAlgorithm)algorithm;
/// 初始化单层水印定义。
/// @param payload 水印文本，不能为空。
/// @param algorithm 该层使用的算法。
- (instancetype)initWithPayload:(NSString *)payload algorithm:(QCWatermarkAlgorithm)algorithm NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

/// 在同一张图上叠加多层水印（标准 DCT 层与抗攻击盲水印层各最多一层）。
/// 标准 DCT 层与盲水印层作用于不同频域，可同时存在；每层固定使用默认强度 24。
/// 与 Python `watermark.embed_layers` 对齐。
/// @param image 输入图像，不能为 NULL。
/// @param layers 水印层数组，不能为空；算法不支持或同一算法重复时返回 nil 并写入错误。
/// @param error 失败时写入错误对象；成功时可传 NULL。
/// @return 返回叠加后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCWatermarkEmbedLayers(CGImageRef _Nullable image,
                                                              NSArray<QCWatermarkLayer *> *layers,
                                                              NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(embedLayers(image:layers:error:));

/// 分别提取同图中的标准 DCT 层与抗攻击盲水印层（DCT 在前），返回命中的层结果列表。
/// 与 Python `watermark.extract_layers` 对齐；未命中任何层时返回空数组。
/// @param image 输入图像，不能为 NULL。
/// @param error 输入非法时写入错误对象；未命中任何层不视为错误。
/// @return 返回命中的层结果数组（可能为空）；输入非法返回 nil。
FOUNDATION_EXPORT NSArray<QCWatermarkResult *> *_Nullable QCWatermarkExtractLayers(CGImageRef _Nullable image,
                                                                                    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extractLayers(_:error:));

/// 带几何搜索兜底的水印提取（对应 Python `watermark.extract(..., geometry_search=True)`）。
/// 先执行普通 QCWatermarkExtract；未命中时按 ±0.5°..±5°（步长 0.5°，由小到大交替）回正旋转后重试，
/// 最后追加无原图裁剪/留白/旋转感知自动恢复（复用 QCBlindWatermarkExtractCropAutoRotationAwareWithTimeout）。
/// @param image 输入图像，不能为 NULL。
/// @param timeoutSeconds 几何搜索最大耗时秒数；小于等于 0 表示不限制（自动裁剪阶段默认最多 3 秒）。
/// @param error 参数非法、未检测到水印或超时写入错误对象；成功时可传 NULL。
/// @return 命中返回水印结果；未命中返回 nil。
FOUNDATION_EXPORT QCWatermarkResult *_Nullable QCWatermarkExtractWithGeometrySearch(
    CGImageRef _Nullable image,
    NSTimeInterval timeoutSeconds,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extractWithGeometrySearch(image:timeoutSeconds:error:));

NS_ASSUME_NONNULL_END