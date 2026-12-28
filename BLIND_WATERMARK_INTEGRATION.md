# blind_watermark 完整迁移说明（DWT-DCT-SVD 抗攻击盲水印）

本仓库已将 `/Users/mars/Desktop/blind_watermark-master` 的全部核心与外围能力迁移为原生 Objective-C/C 实现，不依赖 Python、NumPy、OpenCV、PyWavelets 或任何第三方库，仅使用 Foundation / CoreGraphics / ImageIO。

## 文件清单

| 文件 | 对应原仓库 | 能力 |
| --- | --- | --- |
| `QcoreScanKit/Classes/Core/Watermark/QCBlindWatermark.h/.m` | `blind_watermark.py` / `bwm_core.py` | framed 盲水印（256/512-bit 帧 + CRC）、自由水印（str / bit / img）、图片文件与编码 API |
| `QcoreScanKit/Classes/Core/Watermark/QCBlindWatermarkAttack.h/.m` | `att.py` | `cut_att3`/`cut_att2`、`resize_att`、`bright_att`、`shelter_att`、`salt_pepper_att`、`rot_att`、`cut_att_height`、`cut_att_width`、`cut_att`、`anti_cut_att`、`anti_cut_att_old` |
| `QcoreScanKit/Classes/Core/Watermark/QCBlindWatermarkRecovery.h/.m` | `recover.py` | `match_template`（TM_CCOEFF_NORMED）、`search_template`、`estimate_crop_parameters`、`recover_crop` |
| `CLI/main.m` | `cli_tools.py` | `qore watermark --embed/--extract`、`--pwd`、`--wm_shape`，并扩展 bit/img、攻击与恢复子命令 |
| `Tests/QCBlindWatermarkTests.m` | 原仓库示例 | framed 盲水印与 `QCWatermark` 桥接回归（既有权重兼容） |
| `Tests/QCBlindWatermarkFullTests.m` | `examples/*.py` | 自由水印、文件/编码、全部攻击、裁剪恢复与攻击后提取回归测试 |

## 算法映射

| blind_watermark 实现 | QcoreScanKit 实现 | 说明 |
| --- | --- | --- |
| `WaterMarkCore.read_img` → `cv2.cvtColor(BGR2YUV)` | `QCBlindRGBAToYUVPlanes` / `QCBlindChannelFromRGB` | BT.601 full-range YUV；奇数宽高在右/下补 0 到偶数 |
| `pywt.dwt2(..., 'haar')` 的近似子带 `cA` | `QCBlindApproxFromPlane` / `QCBlindApproxFromPixels` | 仅修改 `cA`，逆变换按像素增量 `deltaCA / 2` 写回 |
| `block_shape=[4,4]` 分块 | `QCBlindEmbedChannel` / `QCBlindExtractRawAveragesInternal` | `cA` 上按 4×4 分块，行列优先遍历；三通道投票 |
| `dct` / `idct`（4×4） | `QCBlindDCTForward` / `QCBlindDCTInverse` | 4×4 正交 DCT-II 基矩阵 `gQCBlindDCTBasis` |
| `password_img` 的块内 16 系数置换 | `QCBlindBuildBlockPermutation` | 确定性 splitmix64 + Fisher-Yates；framed 模式另以 `passwordImage` 派生块序号→比特下标仿射映射，密码错误时 CRC 校验失败 |
| `password_wm` 的比特置乱 | `QCBlindBuildWatermarkPermutation` | 确定性置换，嵌入与提取共用 |
| `svd` + 奇异值量化 | `QCBlindSVD` + `QCBlindQuantizeSigma` | 单边 Jacobi SVD（double，奇异值降序）；`d1` 默认 36、`d2` 默认 20，`fastMode` 只量化 `s0` 且跳过块内置换 |
| 提取端 `s % d > d/2`、加权平均 | `QCBlindDemodulateSigma` | 三通道所有 4×4 分块投票平均 |
| `one_dim_kmeans` 阈值 | `QCBlindKMeansBits` | 一维二均值聚类；失败时回退固定阈值 0.5 |
| `read_wm(mode='str'/'bit'/'img')` + `embed` | `QCBlindWatermarkEmbedRawString` / `...EmbedBits` / `...EmbedWatermarkImage` | 自由水印无帧头、无 CRC，块序号→比特下标为 `blockIndex % bitCount`，与原版循环嵌入一致 |
| `extract(wm_shape, mode=...)` | `QCBlindWatermarkExtractRawResult` / `...ExtractRawString` / `...ExtractRawBits` / `...ExtractWatermarkImage` | 返回平均投票、判决比特、按 MSB-first 打包字节、文本、灰度图与置信度 |
| `att.cut_att3/cut_att2` | `QCBlindWatermarkAttackCrop` / `CropPixels` | 归一化或像素矩形裁剪 + 可选双线性缩放 |
| `att.resize_att` | `QCBlindWatermarkAttackResize` | 显式 width / height |
| `att.bright_att` | `QCBlindWatermarkAttackBright` | RGB 同乘 ratio 并截断到 255 |
| `att.shelter_att` | `QCBlindWatermarkAttackShelter` | 随机位置白色矩形遮挡；增加确定性 `seed` |
| `att.salt_pepper_att` | `QCBlindWatermarkAttackSaltPepper` | 按概率置白（与原版一致仅置白）；增加 `seed` |
| `att.rot_att` | `QCBlindWatermarkAttackRotate` | 绕中心旋转，输出尺寸不变，越界填黑；正角度逆时针 |
| `att.cut_att_height` / `cut_att_width` | `QCBlindWatermarkAttackCutHeight` / `CutWidth` | 保留顶部 / 左侧比例区域 |
| `att.cut_att` | `QCBlindWatermarkAttackCutScreenshot` | 区域外填白 + 缩小再放大回原尺寸；修正了原版在非正方形图片上行列混用的写法，统一按 (x, y, width, height) 归一化坐标处理 |
| `att.anti_cut_att` / `anti_cut_att_old` | `QCBlindWatermarkAttackPadToSize` / `TileToSize` | 填白扩展到目标尺寸 / 周期平铺扩展到目标尺寸 |
| `recover.match_template` / `search_template` | `QCBlindWatermarkEstimateCropParameters` | 归一化互相关 + 积分图 O(1) 窗口统计；抗锯齿面积降采样 + 粗/中/原分辨率三级细化 |
| `recover.recover_crop` | `QCBlindWatermarkRecoverCrop` / `QCBlindWatermarkExtractCropTemplate` | 前者在黑色画布上按 cropRect 缩放粘贴模板恢复 DWT 相位；后者支持裁剪+缩放多核/亚像素软投票融合并直接提取核心重复帧水印 |

## 与既有 QCWatermark 的统一

- `QCWatermarkOptions` 新增 `algorithm` 字段：
  - `QCWatermarkAlgorithmDCTDifferential = 0`：原有 8×8 DCT 中频系数差分算法（默认，旧行为/旧测试不变）。
  - `QCWatermarkAlgorithmBlindDWT = 1`：framed 抗攻击盲水印；`strength` 映射为 `d1 = strength * 1.5`、`d2 = strength * 5/6`，其余使用默认密码与 `fastMode = NO`。
- `QCWatermarkExtract` 先执行原有标准 DCT 提取（常规尺寸含旋转/缩放回退；超过 1600 万像素时改为逐条带读取完成原尺寸对齐提取）；全部失败后尝试抗攻击盲水印固定帧提取（64,000,000 像素以内按 0°/90°/180°/270° 四方向尝试），仍失败时按图片分块数推导 `wm_shape = block_num - 1`，尝试扩展自由水印（version = 3/4/5 帧）提取，超过约 420 万像素时仅尝试原方向与当前抗重编码强度；结果通过 `extended` 字段区分固定帧与扩展模式。
- 核心重复帧（version = 6，`QCWatermarkBuildCoreBits` / `QCWatermarkParseCoreBits` / `QCWatermarkExtractCoreRobust`）：59..120 字节载荷且容量 ≥ 2041 分块时自动使用，固定 2040 bit（127 字节数据 + 128 字节 RS 校验）在全图分块中循环重复投票；小图优先尝试，配合 `QCWatermarkRecommendedPayloadCapacity` 与 `QCWatermarkCompactPayloadDataFittingCapacity` 实现按字段重要性逐项丢弃次要字段直到能容纳（次要字段删完仍超限时继续按 appVersion、userId、companyId、companyCode、app、uploadTime 的顺序裁剪核心字段并最后保留 traceId，必要时移除 schema、version、truncated，始终输出合法 JSON，不再回退紧凑串），并在 `QCBlindWatermarkRecoverPerspective` / `QCBlindWatermarkRecoverRotation` 几何恢复后保持可提取。
- 抗攻击盲水印超过 58 字节时自动使用扩展自由水印：通过 `QCBlindWatermarkEmbedBits` 在 4×4 DWT 分块容量（严格 `wm_size < block_num`）内嵌入 7 字节头 + payload + CRC16；容量富余时自动采用 64/96/128 字节 RS 校验的 version = 5 交织帧，容量紧张时保持 32 字节校验的 version = 4 顺序帧，提取端兼容历史 version = 3/4 帧并用多阈值/可靠性加权投票重试；容量由 `QCWatermarkExtendedMaxPayloadBytes(width, height)` 计算，600×600 为 600 字节、1080×1920 为 3530 字节、2000×2000 为 6813 字节，支持单边最大 16384、总像素不超过 200,000,000 的载体并最多返回 65535 字节。生成页使用中性灰调空白载体 `QCBlindWatermarkCreateBlankCarrierImage` 降低大容量嵌入截断；扩展模式提取要求保持原图尺寸。盲水印嵌入/提取已改为逐条带（每次 8 行 RGBA）读取与逐 8×8 瓦片处理，不再构建整图 RGBA 拷贝与 3 个整图 float YUV 平面，支持单边 16384、总像素 2 亿以内的超大图（Demo 相册生成对超过约 4800 万像素的照片仍会等比缩小以控制耗时）。
- `QCBlindWatermark` 的自由水印、攻击、恢复属于独立 API，不改变 `QCWatermark` 与扫码链路行为；需要 framed 自动兼容时继续使用 `QCWatermark`。
- `QCWatermarkViewController` 保持“标准 DCT / 抗攻击盲水印”分段控件与 `defaultAlgorithm` 属性，页面默认选中抗攻击盲水印；提取结果展示 `QCWatermarkResult.algorithm` 与 `frameBits`，提取期间禁用重复操作按钮；Demo「自定义生成码图」的水印码同先生成抗攻击盲水印。自由水印与攻击/恢复仍为库 API 与 CLI 能力。

## 容量与帧格式

- framed 盲水印：
  - 不超过 26 字节：256-bit 帧（version = 1），单通道至少 256 个 4×4 DWT 分块（正方形最小 128×128）。
  - 27..58 字节：512-bit 帧（version = 2），单通道至少 512 个 4×4 DWT 分块（正方形最小约 184×184）。
  - CRC 为 CRC16-CCITT（多项式 0x1021，初值 0xFFFF），位于帧末尾 2 字节；密码错误或未检测到水印时返回 `NotDetected`。
- 自由水印：
  - 比特数由调用方给定（`bitCount` / `wm_shape`），与 Python 原版 `assert self.wm_size < self.block_num` 严格对齐：必须严格小于图片单通道 4×4 DWT 分块数（偶数宽高时为 `(w/8)×(h/8)`，最多 `分块数 - 1` 个比特；例如 600×600 为 5625 个分块、最大 5624 比特，640×480 为 4800 个分块、最大 4799 比特，1920×1080 为 32400 个分块、最大 32399 比特）；三通道共同投票，因此数据重复冗余约 3 倍。
  - 文本水印有效比特数 = UTF-8 字节序列按大端整数去掉最高位前导 0 后的位数（`QCBlindWatermarkRawStringBitCount`）；`watermark text`（14 字节）为 111 位。
  - 图片水印比特数 = 水印图宽 × 高，灰度 > 128 记为 1；提取输出为 `average × 255` 连续灰度，不额外二值化。
  - 自由水印无帧头、无 CRC；错误密码或未嵌入水印时返回无意义结果，需宿主结合 `confidence` 或业务格式校验。

## 图片文件与编码

- `QCBlindWatermarkCreateImageWithContentsOfFile` / `CreateImageWithData`：使用 ImageIO 解码 PNG / JPEG / HEIC 等格式；读取时若 EXIF orientation 非 1，会通过 `CGImageSourceCreateThumbnailAtIndex` + `kCGImageSourceCreateThumbnailWithTransform` 按方向摆正。
- `QCBlindWatermarkEncodeImageData`：支持 `public.png` 与 `public.jpeg`（JPEG 质量 0..1，PNG 忽略质量）。
- `QCBlindWatermarkWriteImageToFile`：按扩展名选择 JPEG / PNG 写出；其他扩展名按 PNG 处理。

## CLI

```bash
# 文本水印（语义与原版 cli_tools.py 一致）
qore watermark --embed --pwd 1234 carrier.png "watermark text" embedded.png
qore watermark --extract --pwd 1234 --wm_shape 111 embedded.png

# bit / img 模式
qore watermark --embed --wm-mode bit --pwd 1 carrier.png 1011001 bits.png
qore watermark --extract --wm-mode bit --wm_shape 7 bits.png
qore watermark --embed --wm-mode img --pwd 1 carrier.png wm.png embedded.png
qore watermark --extract --wm-mode img --wm-width 32 --wm-height 32 --wm-out out.png embedded.png

# 攻击与恢复
qore watermark --attack crop --rect 0.1,0.1,0.6,0.6 --scale 0.8 embedded.png attacked.png
qore watermark --attack shelter --ratio 0.1 --count 3 --seed 2026 embedded.png sheltered.png
qore watermark --attack rotate --angle 45 embedded.png rotated.jpg
qore watermark --recover-crop --min-scale 0.5 --max-scale 2.0 --search 200 attacked.png embedded.png recovered.png
qore watermark --recover-placement attacked.png 56 56 389 389 555 555 recovered.png
```

选项说明：`--pwd` 对应 `passwordImage`（原版 CLI 中 `--pwd` 设置 `password_img`），`--wm-pwd` 对应 `passwordWatermark`（默认 1）；`--d1` / `--d2` / `--fast` 对应同名选项；`--wm_shape` 对应原版 `--wm_shape`；`--attack` 支持 `crop`、`resize`、`bright`、`shelter`、`salt-pepper`、`rotate`、`cut-height`、`cut-width`、`screenshot`、`pad`、`tile`；`--rect` 为归一化 `x,y,w,h`。

## 已验证的测试场景

`Tests/QCBlindWatermarkTests.m`（13 项）覆盖 framed 盲水印：

- 600×600 载体生成/提取（256/512-bit 帧、58 字节上限、59 字节拒绝）；
- 纯色图片、二进制载荷、最小尺寸边界；
- `passwordImage` / `passwordWatermark` 不匹配拒绝、未检测到水印返回 `NotDetected`；
- `fastMode`、`d2 = 0`、非法 `d1`；
- 统一 `QCWatermark` 桥接与旋转回退；
- JPEG 0.85、5% 椒盐、约 10% 遮挡、亮度还原、90° 旋转还原、0.75x 缩放还原。

`Tests/QCBlindWatermarkFullTests.m`（14 项）覆盖本轮新增能力：

- 自由字符串水印（非 ASCII 文本、比特数计算、容量不足报错、`RawResult` 字段）；
- 自由比特水印（fastMode、错误密码、非法 bitCount/超容量）；
- 32×32 图片水印往返（逐像素比对误差 ≤ 2）；
- PNG/JPEG 编码、内存/文件读取、非法格式报错；
- 全部攻击函数（裁剪方向/像素、缩放、亮度、遮挡、椒盐可复现、旋转 0/90/180°、纵向/横向裁剪、截屏填白、填白/平铺反裁剪）；
- 自由水印经 JPEG 0.85、0.75x 缩放还原、亮度还原、10% 遮挡后仍可提取；
- 裁剪参数估计与 `recover_crop`（纹理图、精确/估计参数恢复、无缩放特例）；
- 裁剪 + 缩放 + 估计 + 恢复后仍能提取自由比特水印；
- 高频伪二维码网格与模板大于原图（放大 1.2x）时的裁剪估计（验证抗混叠粗搜索与 `scale < 1`）；
- 核心重复帧在精确/估计裁剪区域叠加 0.9 / 0.8 / 0.75 缩放后的 `QCBlindWatermarkExtractCropTemplate` 多候选融合恢复；
- 核心重复帧在 90° 倍数无损旋转与 15° / -20° / 60° / -120° 旋转后的 `QCBlindWatermarkRecoverRotationAuto` 自动角度恢复与提取（全 360° 搜索，按离 0° 由近到远按 5° 粗扫并按 1°/0.25° 细化）；
- 核心重复帧在白色截屏留白（内容 90%，整体缩放 0.85）、非轴对齐黑色背景透视四边形，以及内容约 98%、仅四角残留背景三角区的满屏透视下的 `QCBlindWatermarkRecoverPerspectiveAuto` 自动边框检测与恢复提取。
- 核心重复帧在 665×1182 真实照片裁剪 466×827 后无原图调用 `QCBlindWatermarkExtractCropAuto`，通过 64 相位与 (B0, row0, col0) 候选头部筛选重建分块序号并恢复完整 96 字节 JSON（搜索上限为原图宽高不超过裁剪图 2 倍）；
- 无原图裁剪恢复超时 `QCBlindWatermarkExtractCropAutoWithTimeout` 在极小超时下返回 `QCBlindWatermarkRecoveryErrorTimeout`，跳过后续裁剪搜索。
- 全量样本验收脚本除了整图 PSNR 外，还对 8×8 低方差平滑块输出 `smooth_local_psnr_db`、`smooth_shift_max`、`smooth_seam`/`smooth_seam_max`、`smooth_luma_abs_max` 并生成 `smooth_quality_ok`，summary 汇总最差值，避免整图 PSNR 掩盖天空/白墙/路面等平滑区的局部可见块状痕迹。
- 旋转感知无原图裁剪恢复 `QCBlindWatermarkExtractCropAutoRotationAware` / `QCBlindWatermarkExtractCropAutoRotationAwareWithTimeout`：裁剪后再经 90°/180°/270° 无损整图旋转的图片可自动恢复完整 JSON。

另通过 `qore watermark` 对 `TestImages/QR/08_clean_v40_dense.png`（555×555）验证了多组裁剪/缩放组合（scale 0.5..1.25、含模板大于原图）的估计、恢复与文本水印再提取；Debug 下每次恢复约 1 秒。

## 行为差异与未迁移项

- 未迁移 `pool.py` 的 `CommonPool` / `AutoPool` 多进程、线程池调度；当前 C 实现为单线程、无全局可变状态，调用方可自行在后台队列并行多张图片。
- 透明图按白底合成后处理，输出 alpha 固定为 255；未保留原版对透明通道的特殊处理。
- 随机置换与遮挡/椒盐随机数使用自有确定性 splitmix64 实现，而非 NumPy RandomState；嵌入与提取两端自洽，但与 Python blind_watermark 生成的图片不保证位级互通（framed 与自由水印均不保证跨语言提取）。
- `att.cut_att` 原版在非正方形图片上将 `shape[0]` 用于 x、`shape[1]` 用于 y；本实现按标准 `x / width`、`y / height` 归一化语义处理，修正了该行列混用问题。
- 裁剪恢复在粗/中/原分辨率搜索后增加缩放整数像素与独立目标宽高 ±2 像素精修，修复估计偏差 1 像素导致的 DWT 分块相位错位，核心重复帧在 25% 面积裁剪恢复后可提取；裁剪叠加 0.9..0.75 倍缩放时通过 `QCBlindWatermarkExtractCropTemplate` 的边界残缺分块屏蔽 + 多核/亚像素软投票融合恢复可提取，0.7 倍及以下仍受重采样信息损失限制，过小裁剪区域或强周期纹理也可能因重复分块不足失败。
- 裁剪恢复采用多分辨率近似搜索（原版为全分辨率穷举 `search_num` 档两轮），以降低大图耗时；实测常见裁剪与缩放下位置误差约 0–2 像素，但纹理极度单一、强重复纹理或严重几何变形时仍可能估计偏差或返回 `NotMatched`。
- 裁剪恢复性能优化：双三次/Lanczos3 权重按行列预计算、模板匹配点积改用 Accelerate `vDSP_dotpr`、粗扫搜索步长改为 2，665×1182 真实照片裁剪参数估计约 1.02s→0.41s、裁剪+缩放 0.8 模板多候选恢复约 1.67s→0.63s（Debug 探测），恢复结果与优化前一致。
- 无原图裁剪恢复性能优化：64 种 8×8 分块相位并行搜索，小图（≤100 万像素）按 CPU 核数最多 8 并发、中图最多 4 并发、大图自动降到 2/1 并发控制内存，命中后原子取消其余相位；头部映射由每余数 4 槽简化为首个有效分块单槽；逐块解调改用仅计算前两个奇异值的 4×4 单边 Jacobi 实现（算法与 `QCBlindSVD` 一致）。Debug 探测 665×1182 真实照片裁剪 333×471 约 27s→8s、333×591 约 35s→12s；小图并发提升后 466×827/532×945/665×827 约 5.9s/3.6s/3.0s；新增 `QCBlindWatermarkExtractCropAutoWithTimeout` 支持超时（错误码 `QCBlindWatermarkRecoveryErrorTimeout`），超时检查覆盖阶段边界、分块相位、旋转方向与候选循环。

## 依赖与许可证

本模块不依赖 Python、NumPy、OpenCV 或 PyWavelets，仅使用 Foundation / CoreGraphics / ImageIO；算法来源 blind_watermark 为 MIT License（Copyright (c) 2019 郭飞），归属声明见 `THIRD_PARTY_NOTICES.md`，许可证全文见 `LICENSES/blind-watermark-MIT.txt`。
