//
//  QCBlindWatermark.h
//  QcoreScanKit
//
//  抗攻击盲水印（DWT-DCT-SVD）模块公开 API。
//  核心算法移植自 blind_watermark（MIT License，https://github.com/guofei9987/blind_watermark）：
//  YUV 三通道 Haar DWT 近似子带 -> 4×4 分块 DCT -> 图像块密码置乱 -> 奇异值量化嵌入；
//  提取端按相同密码逆置乱并对三分块/三通道多票平均，可抵抗 JPEG 压缩、噪声、局部遮挡与亮度/旋转/缩放还原等常见攻击；
//  默认不参与条码扫码链路，仅在调用相关 API 时启用。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// 抗攻击盲水印错误域。
FOUNDATION_EXPORT NSErrorDomain const QCBlindWatermarkErrorDomain;

/// 抗攻击盲水印错误码。
typedef NS_ENUM(NSInteger, QCBlindWatermarkErrorCode) {
    QCBlindWatermarkErrorInvalidArgument = 1,  ///< 尺寸、选项或输出路径非法。
    QCBlindWatermarkErrorInvalidPayload = 2,   ///< 水印数据为空或长度超限。
    QCBlindWatermarkErrorNilImage = 3,         ///< 输入图像为空。
    QCBlindWatermarkErrorImageTooSmall = 4,    ///< 图像过小，无法容纳完整水印帧。
    QCBlindWatermarkErrorImageRead = 5,        ///< 图像像素读取或内存分配失败。
    QCBlindWatermarkErrorImageWrite = 6,       ///< PNG 生成或文件写出失败。
    QCBlindWatermarkErrorNotDetected = 7,      ///< 未检测到有效水印，或密码/校验失败。
};

/// 抗攻击盲水印容量与默认载体尺寸。
typedef NS_ENUM(NSInteger, QCBlindWatermarkLimits) {
    QCBlindWatermarkMaxPayloadBytes = 58,       ///< 水印数据最大字节数（27..58 字节使用 512-bit 扩容帧）。
    QCBlindWatermarkLegacyMaxPayloadBytes = 26, ///< 不超过 26 字节时沿用 256-bit 兼容帧，保证旧图可提取。
    QCBlindWatermarkDefaultCarrierSize = 600,   ///< 默认载体图片边长（像素）。
};

/// 抗攻击盲水印嵌入/提取选项；嵌入与提取必须使用相同选项。
typedef struct {
    /// 第一奇异值量化步长，默认 36；允许范围 8..128。数值越大越抗压缩，但载体失真越明显。
    double d1;
    /// 第二奇异值量化步长，默认 20；允许范围 0..64；传 0 时仅量化第一奇异值。
    double d2;
    /// 图像块 DCT 系数置乱密码，默认 1；嵌入与提取必须一致，不一致时无法解出有效水印。
    uint32_t passwordImage;
    /// 水印比特置乱密码，默认 1；嵌入与提取必须一致。
    uint32_t passwordWatermark;
    /// YES 时跳过块内系数置乱与第二奇异值，仅量化第一奇异值（接近 blind_watermark 的 fast 模式），默认 NO。
    BOOL fastMode;
    /// YES 时仅修改/读取亮度通道 Y，保持 U/V 色度不变，避免在平滑或灰色路面上出现彩色块状水印痕迹；
    /// 默认 NO（YUV 三通道同强度投票）。扩展自由水印模式（长载荷）默认使用 YES，旧三通道图片仍可从 Y 通道兼容提取。
    BOOL lumaOnly;
    /// YES 时按 8×8 瓦片 2×2 内高频纹理自适应缩放 d1/d2：平滑区域保持基础强度，纹理丰富区域最高约升到 34/28；
    /// 嵌入与提取使用同一确定性度量，默认 NO。有损重编码会改变高频纹理估计、造成步长漂移，扩展上传水印路径保持固定强度不启用该选项。
    BOOL adaptiveStrength;
    /// YES 时启用可见性优化：仅对低细节平滑块，在保证判决结果正确的前提下将奇异值对齐到当前
    /// 量化周期内 0.5±margin 的安全边界（不跨周期 wrap），已位于正确安全区间的分块保持不变，
    /// 减少块均值偏移与块边界接缝；纹理块仍用居中量化。
    /// 不改变提取端量化规则，默认 NO（保持 raw blind 旧行为）；上传水印链路默认开启，旧图仍可直接提取。
    BOOL visibilityOptimized;
    /// P5 画质开关（默认 NO）：可见性优化扩展到纹理块（detail>=4），纹理块使用 0.15 判决余量
    /// （QCBlindVisibilityTextureDecisionMarginInternal）：纹理区 PSNR +1.2..1.6dB，但噪声容限低于居中量化，
    /// 强 JPEG/复合攻击下成功率可能下降，仅画质优先场景开启；需 visibilityOptimized 同时开启。
    /// 与 Python BlindWatermarkOptions.texture_visibility 对齐；关闭时位流与旧版逐字节一致。
    BOOL textureVisibility;
    /// 帧级 Reed-Solomon 纠错（默认 NO）：YES 时使用 512-bit v3 帧——48 字节数据（4 字节帧头 + 最多 44 字节载荷）
    /// 后接 16 字节 RS 校验（GF(256)，纠正至多 8 个字节错误），载荷上限降为 44 字节；
    /// 关闭时位流与旧版逐字节一致（v1 256-bit / v2 512-bit 帧）。提取端始终依次尝试 v1/v2/v3，无需开启本选项。
    /// 与 Python BlindWatermarkOptions.frame_ecc 对齐。
    BOOL frameEcc;
    /// 饱和块余量压缩（默认 NO）：嵌入前对任一通道值触及 [16, 239] 之外的 8×8 瓦片，将该通道全部像素
    /// 向 128 收缩到 0.95 倍，为嵌入变化量留出不被 0/255 截断的余量，修复棋盘格/高频条纹/近纯白等
    /// 极端块因饱和导致水印被削掉的失败；提取端无需开启。画质代价为饱和区域对比度轻微下降（PSNR 约 32..37dB），
    /// 默认关闭时位流与旧版逐字节一致。与 Python BlindWatermarkOptions.saturation_headroom 对齐。
    BOOL saturationHeadroom;
    /// 高光余量软拐点（默认 NO）：嵌入前把任一通道 > 200 的值按 200 + (v - 200) * 0.10 压缩到约 205.5，
    /// 为提亮类攻击（亮度 +20%）留出不被 255 截断的余量；提取端无需开启。
    /// 画质代价明显（大面积高光区域 PSNR 约 15..25dB），仅极端提亮场景开启；默认关闭时位流与旧版逐字节一致。
    /// 与 Python BlindWatermarkOptions.highlight_headroom 对齐。
    BOOL highlightHeadroom;
    /// 下采样鲁棒（默认 NO）：开启后在半分辨率网格（2×2 盒式下采样）嵌入同一载荷的辅助拷贝：
    /// 先对 RGB 做 0.9 对比度压缩留出截断余量，极大对比样本（任一通道 <16 或 >239 的像素占比 >0.5）
    /// 将半图嵌入差异按 1.7× 放大，再双线性 2× 上采样叠加回压缩基准并四舍五入，使 0.5× 缩小后的图片仍可恢复。
    /// 提取端无需开启，失败时自动追加一次 0.5× 盒式下采样候选。关闭时位流与旧版逐字节一致。
    /// 与 Python BlindWatermarkOptions.downscale_robust 对齐。
    BOOL downscaleRobust;
} QCBlindWatermarkOptions;

/// 默认抗攻击盲水印选项：d1 = 36、d2 = 20、passwordImage = 1、passwordWatermark = 1、fastMode = NO、lumaOnly = NO、adaptiveStrength = NO、visibilityOptimized = NO、textureVisibility = NO、frameEcc = NO、saturationHeadroom = NO、highlightHeadroom = NO、downscaleRobust = NO。
/// @return 返回初始化后的选项结构体。
FOUNDATION_EXPORT QCBlindWatermarkOptions QCBlindWatermarkOptionsDefault(void);

/// 抗攻击盲水印提取结果。
@interface QCBlindWatermarkResult : NSObject

/// 提取到的原始水印数据（去掉帧头与 CRC 后的 payload）。
@property (nonatomic, readonly, copy) NSData *payloadData;

/// 按 UTF-8 解码得到的文本；payload 不是合法 UTF-8 时为 nil。
@property (nonatomic, readonly, copy, nullable) NSString *text;

/// 水印帧 magic、version、长度与 CRC 校验是否通过；成功返回的结果均为 YES。
@property (nonatomic, readonly) BOOL valid;

/// 提取置信度，范围 0..1；表示各比特多数投票与最终判定的一致程度。
@property (nonatomic, readonly) double confidence;

/// 参与投票的 4×4 DWT 分块总数（三个通道累计）。
@property (nonatomic, readonly) NSUInteger blockCount;

/// 命中的水印帧比特数（256 表示兼容帧，512 表示扩容帧）。
@property (nonatomic, readonly) NSUInteger frameBits;

/// 转为字典表示，便于日志与跨进程传输。
/// @return 返回包含 text、payload_length、valid、confidence、block_count、frame_bits 的字典。
- (NSDictionary<NSString *, id> *)jsonDictionary;

@end

#pragma mark - 嵌入 / 生成 API

/// 向已有图片嵌入抗攻击盲水印，返回同尺寸新图片。
/// 载荷不超过 26 个 UTF-8 字节时使用 256-bit 帧，最小尺寸 128×128 像素（至少 256 个 4×4 DWT 分块）；
/// 载荷为 27..58 个 UTF-8 字节时使用 512-bit 扩容帧，最小尺寸约 184×184 像素（至少 512 个 4×4 DWT 分块）。
/// 支持单边最大 16384 像素、总像素不超过 200,000,000 的输入图片，采用逐条带读取与逐 8×8 瓦片处理以控制大图内存占用。
/// @param image 输入图像，不能为 NULL；透明区域按白底合成；支持单边最大 16384 像素、总像素不超过 200,000,000。
/// @param payload 水印文本，不能为空，UTF-8 编码不超过 QCBlindWatermarkMaxPayloadBytes 字节。
/// @param opts 嵌入选项；传 NULL 使用 QCBlindWatermarkOptionsDefault。
/// @param error 失败时写入错误对象；成功时可传 NULL。
/// @return 返回嵌入水印后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkEmbedImage(CGImageRef _Nullable image,
                                                                   NSString *payload,
                                                                   const QCBlindWatermarkOptions *_Nullable opts,
                                                                   NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(embed(image:payload:options:error:));

/// 向已有图片嵌入任意二进制载荷的抗攻击盲水印，返回同尺寸新图片。
/// 适合 bit 水印或自定义二进制协议；限制与 QCBlindWatermarkEmbedImage 一致。
/// @param image 输入图像，不能为 NULL；透明区域按白底合成。
/// @param payloadData 水印数据，不能为空，长度 1..QCBlindWatermarkMaxPayloadBytes 字节。
/// @param opts 嵌入选项；传 NULL 使用 QCBlindWatermarkOptionsDefault。
/// @param error 失败时写入错误对象；成功时可传 NULL。
/// @return 返回嵌入水印后的新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkEmbedImageData(CGImageRef _Nullable image,
                                                                       NSData *payloadData,
                                                                       const QCBlindWatermarkOptions *_Nullable opts,
                                                                       NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(embed(image:payloadData:options:error:));

/// 生成一张带抗攻击盲水印的默认视觉载体图片。
/// @param payload 水印文本，不能为空，UTF-8 编码不超过 QCBlindWatermarkMaxPayloadBytes 字节。
/// @param width 输出图片宽度（像素），传 0 使用默认 600；取值范围 1..16384 且总像素不超过 200,000,000。
/// @param height 输出图片高度（像素），传 0 使用默认 600；取值范围 1..16384 且总像素不超过 200,000,000。
/// @param opts 嵌入选项；传 NULL 使用默认选项。
/// @param error 失败时写入错误对象；成功时可传 NULL。
/// @return 返回新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkCreateCarrierImage(NSString *payload,
                                                                          int width,
                                                                          int height,
                                                                          const QCBlindWatermarkOptions *_Nullable opts,
                                                                          NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(makeCarrierImage(payload:width:height:options:error:));

/// 生成不含水印的默认视觉载体图片（用于宿主自行调用 QCBlindWatermarkEmbedBits 嵌入自由水印）。
/// @param width 输出图片宽度（像素），传 0 使用默认 600；取值范围 1..16384 且总像素不超过 200,000,000。
/// @param height 输出图片高度（像素），传 0 使用默认 600；取值范围 1..16384 且总像素不超过 200,000,000。
/// @param error 失败时写入错误对象；成功时可传 NULL。
/// @return 返回新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkCreateBlankCarrierImage(int width,
                                                                               int height,
                                                                               NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(makeBlankCarrierImage(width:height:error:));

/// 生成带抗攻击盲水印的 PNG 图片数据。
/// 编码规则与 QCBlindWatermarkCreateCarrierImage 一致。
/// @param payload 水印文本。
/// @param width 输出图片宽度（像素）；传 0 使用默认 600。
/// @param height 输出图片高度（像素）；传 0 使用默认 600。
/// @param opts 嵌入选项；传 NULL 使用默认选项。
/// @param error 失败时写入错误对象。
/// @return PNG 数据；失败返回 nil。
FOUNDATION_EXPORT NSData *_Nullable QCBlindWatermarkGeneratePNGData(NSString *payload,
                                                                     int width,
                                                                     int height,
                                                                     const QCBlindWatermarkOptions *_Nullable opts,
                                                                     NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(makePNGData(payload:width:height:options:error:));

/// 生成带抗攻击盲水印的 PNG 图片并保存为文件；采用原子写入，已存在同名文件会被覆盖。
/// @param payload 水印文本。
/// @param filePath 输出 PNG 文件路径，不能为空。
/// @param width 输出图片宽度（像素）；传 0 使用默认 600。
/// @param height 输出图片高度（像素）；传 0 使用默认 600。
/// @param opts 嵌入选项；传 NULL 使用默认选项。
/// @param error 失败时写入错误对象。
/// @return 保存成功返回 YES；失败返回 NO。
FOUNDATION_EXPORT BOOL QCBlindWatermarkWritePNGDataToFile(NSString *payload,
                                                          NSString *filePath,
                                                          int width,
                                                          int height,
                                                          const QCBlindWatermarkOptions *_Nullable opts,
                                                          NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(writePNGData(payload:to:width:height:options:error:));

#pragma mark - 提取 API

/// 从图片中提取抗攻击盲水印。
/// 自动兼容 256-bit 兼容帧与 512-bit 扩容帧；对 JPEG 再压缩、椒盐噪声、局部遮挡以及亮度、旋转、缩放还原后的图片具有较好容忍度；大幅裁剪、强透视或未还原的几何变形仍可能失败。
/// 支持单边最大 16384 像素、总像素不超过 200,000,000 的输入图片，逐条带读取扫描分块，不分配整图 YUV 平面。
/// @param image 输入图像，不能为 NULL；支持单边最大 16384 像素、总像素不超过 200,000,000。
/// @param opts 提取选项，必须与嵌入时一致；传 NULL 使用 QCBlindWatermarkOptionsDefault。
/// @param error 未检测到有效水印或参数非法时写入错误对象；成功时可传 NULL。
/// @return 提取成功返回结果对象；失败返回 nil。
FOUNDATION_EXPORT QCBlindWatermarkResult *_Nullable QCBlindWatermarkExtract(CGImageRef _Nullable image,
                                                                            const QCBlindWatermarkOptions *_Nullable opts,
                                                                            NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extract(_:options:error:));

/// 实验性提取入口（P14/P2，默认关闭的旧 API 行为不变）：在标准候选链全部失败后，
/// 追加逐通道（Y/U/V）自适应解码候选，全部候选仍须通过原有帧头与 CRC/RS 校验。
/// @param image 输入图像，不能为 NULL。
/// @param opts 提取选项，传 NULL 使用 QCBlindWatermarkOptionsDefault。
/// @param error 未检测到有效水印或参数非法时写入错误对象；成功时可传 NULL。
/// @return 提取成功返回结果对象；失败返回 nil。
FOUNDATION_EXPORT QCBlindWatermarkResult *_Nullable QCBlindWatermarkExtractAdaptive(CGImageRef _Nullable image,
                                                                                    const QCBlindWatermarkOptions *_Nullable opts,
                                                                                    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extractAdaptive(_:options:error:));

#pragma mark - 自由水印（字符串 / 图片 / 比特，完整对应 blind_watermark WaterMark）

/// 自由水印提取结果（无帧头、无 CRC，长度由调用方指定）。
/// 对应 blind_watermark 的 extract(mode='bit' / 'str' / 'img') 共用底层投票结果。
@interface QCBlindWatermarkRawResult : NSObject

/// 解密后的每个比特平均投票值（0..1），长度等于 bitCount；顺序对应嵌入时的原始比特。
@property (nonatomic, readonly, copy) NSArray<NSNumber *> *averages;

/// 经一维 k-means（失败时回退 0.5 阈值）判决后的比特数组，每个字节为 0 或 1，长度等于 bitCount。
@property (nonatomic, readonly, copy) NSData *bits;

/// 将 bits 按 MSB-first 打包得到的字节数据；bitCount 不是 8 的倍数时在最高位补 0 对齐到字节边界。
@property (nonatomic, readonly, copy) NSData *byteData;

/// 按 UTF-8 解码 byteData 得到的文本；比特流不是合法 UTF-8 时为 nil。
@property (nonatomic, readonly, copy, nullable) NSString *text;

/// 水印比特总数（即调用方传入的 wm_shape）。
@property (nonatomic, readonly) NSUInteger bitCount;

/// 提取置信度，范围 0..1；表示投票平均值与判决比特的接近程度。
@property (nonatomic, readonly) double confidence;

/// 参与投票的 4×4 DWT 分块总数（三个通道累计）。
@property (nonatomic, readonly) NSUInteger blockCount;

/// 转为字典表示，便于日志与跨进程传输。
/// @return 返回包含 text、bit_count、confidence、block_count、bits 的字典。
- (NSDictionary<NSString *, id> *)jsonDictionary;

@end

/// 计算字符串作为自由水印时占用的有效比特数（UTF-8 大端整数去掉最高位前导 0，与 blind_watermark `len(wm_bit)` 一致）。
/// @param text 水印文本；为空或仅包含 0 字节时返回 0。
/// @return 返回有效比特数。
FOUNDATION_EXPORT NSUInteger QCBlindWatermarkRawStringBitCount(NSString *_Nullable text);

/// 将任意 0/1 比特数组作为自由水印嵌入图片（无帧头、无 CRC，比特数必须严格小于图片 4×4 分块数）。
/// @param image 输入图像，不能为 NULL。
/// @param bitBytes 比特数组，每个字节取低 1 位（0/1），长度 1..(图片 4×4 分块数 - 1)。
/// @param opts 嵌入选项；传 NULL 使用默认选项。嵌入与提取必须一致。
/// @param error 失败时写入错误对象；成功时可传 NULL。
/// @return 返回嵌入水印后的同尺寸新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkEmbedBits(CGImageRef _Nullable image,
                                                                  NSData *bitBytes,
                                                                  const QCBlindWatermarkOptions *_Nullable opts,
                                                                  NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(embedBits(image:bits:options:error:));

/// 将文本作为自由水印嵌入图片（无帧头、无 CRC；全文可任意长，只要有效比特数严格小于图片 4×4 分块数）。
/// 文本按 UTF-8 大端比特序列去掉最高位前导 0 后嵌入；提取时把 QCBlindWatermarkRawStringBitCount 的返回值作为 bitCount。
/// @param image 输入图像，不能为 NULL。
/// @param text 水印文本，不能为空。
/// @param opts 嵌入选项；传 NULL 使用默认选项。
/// @param error 失败时写入错误对象；成功时可传 NULL。
/// @return 返回嵌入水印后的同尺寸新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkEmbedRawString(CGImageRef _Nullable image,
                                                                       NSString *text,
                                                                       const QCBlindWatermarkOptions *_Nullable opts,
                                                                       NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(embedRawString(image:text:options:error:));

/// 将灰度图片作为自由水印嵌入图片（无帧头、无 CRC；水印图片每个像素亮度 > 128 记为 1，否则为 0）。
/// 水印比特数等于水印图片宽 × 高，必须严格小于载体图片 4×4 分块数。
/// @param image 输入图像，不能为 NULL。
/// @param watermarkImage 水印图片，不能为 NULL；透明区域按白底合成后转灰度。
/// @param opts 嵌入选项；传 NULL 使用默认选项。
/// @param error 失败时写入错误对象；成功时可传 NULL。
/// @return 返回嵌入水印后的同尺寸新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkEmbedWatermarkImage(CGImageRef _Nullable image,
                                                                            CGImageRef _Nullable watermarkImage,
                                                                            const QCBlindWatermarkOptions *_Nullable opts,
                                                                            NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(embedWatermarkImage(image:watermarkImage:options:error:));

/// 从图片提取指定比特数的自由水印底层结果（平均投票值、判决比特、置信度）。
/// 与 framed 提取不同，自由水印没有 CRC 与长度字段，必须由调用方提供正确的 bitCount 与等价选项。
/// @param image 输入图像，不能为 NULL。
/// @param bitCount 水印比特数（即嵌入时的 wm_shape），必须不小于 1 且严格小于图片 4×4 分块数。
/// @param opts 提取选项，必须与嵌入时一致；传 NULL 使用默认选项。
/// @param error 参数非法、图片过小或内存失败时写入错误对象。
/// @return 成功返回结果对象；失败返回 nil。
FOUNDATION_EXPORT QCBlindWatermarkRawResult *_Nullable QCBlindWatermarkExtractRawResult(
    CGImageRef _Nullable image,
    NSUInteger bitCount,
    const QCBlindWatermarkOptions *_Nullable opts,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extractRawResult(_:bitCount:options:error:));

/// 从图片提取指定比特数的自由水印文本（对应 blind_watermark extract(mode='str')）。
/// @param image 输入图像，不能为 NULL。
/// @param bitCount 嵌入文本的有效比特数（QCBlindWatermarkRawStringBitCount 的返回值）。
/// @param opts 提取选项，必须与嵌入时一致；传 NULL 使用默认选项。
/// @param error 参数非法、图片过小、比特流不是合法 UTF-8 时写入错误对象。
/// @return 成功返回解码文本；失败返回 nil。
FOUNDATION_EXPORT NSString *_Nullable QCBlindWatermarkExtractRawString(CGImageRef _Nullable image,
                                                                        NSUInteger bitCount,
                                                                        const QCBlindWatermarkOptions *_Nullable opts,
                                                                        NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extractRawString(_:bitCount:options:error:));

/// 从图片提取指定比特数的自由水印比特数组（对应 blind_watermark extract(mode='bit')）。
/// @param image 输入图像，不能为 NULL。
/// @param bitCount 水印比特数。
/// @param opts 提取选项，必须与嵌入时一致；传 NULL 使用默认选项。
/// @param error 参数非法、图片过小或内存失败时写入错误对象。
/// @return 成功返回长度 bitCount、每字节 0/1 的 NSData；失败返回 nil。
FOUNDATION_EXPORT NSData *_Nullable QCBlindWatermarkExtractRawBits(CGImageRef _Nullable image,
                                                                    NSUInteger bitCount,
                                                                    const QCBlindWatermarkOptions *_Nullable opts,
                                                                    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(extractRawBits(_:bitCount:options:error:));

/// 提取指定宽高的自由水印灰度图（对应 blind_watermark extract(mode='img')）。
/// 输出像素值为对应比特平均投票值 × 255（0..255 连续灰度，不额外二值化）。
/// @param image 输入图像，不能为 NULL。
/// @param width 水印图片宽度（像素），必须大于 0，且 width × height 严格小于图片 4×4 分块数。
/// @param height 水印图片高度（像素），必须大于 0。
/// @param opts 提取选项，必须与嵌入时一致；传 NULL 使用默认选项。
/// @param error 参数非法、图片过小或内存失败时写入错误对象。
/// @return 返回新灰度 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkExtractWatermarkImage(
    CGImageRef _Nullable image,
    NSInteger width,
    NSInteger height,
    const QCBlindWatermarkOptions *_Nullable opts,
    NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(extractWatermarkImage(_:width:height:options:error:));

#pragma mark - 文件与图片编码工具

/// 从图片文件或内存数据创建 CGImageRef（支持 PNG / JPEG / HEIC 等 ImageIO 可解码格式）。
/// @param filePath 图片文件路径，不能为空。
/// @param error 读取失败时写入错误对象。
/// @return 返回新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkCreateImageWithContentsOfFile(
    NSString *filePath,
    NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(createImage(filePath:error:));

/// 从图片文件数据创建 CGImageRef。
/// @param data 图片文件数据，不能为空。
/// @param error 解码失败时写入错误对象。
/// @return 返回新 CGImageRef（调用方负责 CGImageRelease）；失败返回 NULL。
FOUNDATION_EXPORT CGImageRef _Nullable QCBlindWatermarkCreateImageWithData(
    NSData *data,
    NSError *_Nullable *_Nullable error)
    CF_RETURNS_RETAINED NS_SWIFT_NAME(createImage(data:error:));

/// 将 CGImageRef 编码为 PNG 或 JPEG 数据。
/// @param image 输入图像，不能为 NULL。
/// @param typeIdentifier 输出类型，支持 public.png 与 public.jpeg。
/// @param quality JPEG 压缩质量 0..1；PNG 忽略此参数。
/// @param error 编码失败时写入错误对象。
/// @return 成功返回编码数据；失败返回 nil。
FOUNDATION_EXPORT NSData *_Nullable QCBlindWatermarkEncodeImageData(
    CGImageRef _Nullable image,
    NSString *typeIdentifier,
    double quality,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(encodeImageData(_:typeIdentifier:quality:error:));

/// 将 CGImageRef 写出为 PNG 或 JPEG 文件；扩展名决定格式，JPEG 质量由 quality 控制（0..1）。
/// @param image 输入图像，不能为 NULL。
/// @param filePath 输出路径，不能为空；支持 .png / .jpg / .jpeg，其他扩展名按 PNG 写出。
/// @param quality JPEG 压缩质量 0..1；PNG 忽略此参数。
/// @param error 写出失败时写入错误对象。
/// @return 写出成功返回 YES；失败返回 NO。
FOUNDATION_EXPORT BOOL QCBlindWatermarkWriteImageToFile(
    CGImageRef _Nullable image,
    NSString *filePath,
    double quality,
    NSError *_Nullable *_Nullable error)
    NS_SWIFT_NAME(writeImageToFile(_:to:quality:error:));

NS_ASSUME_NONNULL_END