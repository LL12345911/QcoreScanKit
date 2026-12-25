# QcoreScanKit TestImages 码值与对应图片总览

本文档汇总 `TestImages` 下全部测试图片、对应码值/预期结果与场景说明，便于人工核对与回归排查。数据来源：`TestImages/QR/manifest.json`、`TestImages/OneD/manifest.json`、`TestImages/TwoD/manifest.json`、`TestImages/Watermark/manifest.json`，以及 MaxiCode 测试图实测结果。

- 总览：QR 53 张 + OneD 32 张 + TwoD 24 张 + MaxiCode 5 张 + 水印码 60 张（载体图 2 张 + 实拍照片 53 张 + 二维码截图 5 张），共 **174 张**。
- 负样本：预期不解码，`码值` 列标注为「无（负样本）」。
- 多码图：同图可能包含多个码值，已全部列出。
- 水印样本（原 `testImage_water` 58 张 + 2 张载体图）的缩略图总览见 [`Watermark/CATALOG.md`](Watermark/CATALOG.md)。
- 重新校验与生成命令见 [`README.md`](README.md) 与 [`ROBUSTNESS_ONED_TWOD.md`](ROBUSTNESS_ONED_TWOD.md)。

## 一、二维码（QR Code）测试图

共 53 张，覆盖基础编解码、方向极性、几何变形、反光、模糊、遮挡污损、多码、远距离小码、图片格式、真实场景与负样本。

### 1.1 基础编解码

| 图片 | 文件 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="QR/01_clean_v1_numeric.png" width="180" alt="01_clean_v1_numeric.png"> | `QR/01_clean_v1_numeric.png` | clean_v1_numeric_numeric | `0123456789012345` | Version 1 / EC M / Numeric 模式，10px 模块，4 模块静区。 |
| <img src="QR/02_clean_v2_alnum.png" width="180" alt="02_clean_v2_alnum.png"> | `QR/02_clean_v2_alnum.png` | clean_v2_alnum_alphanumeric | `HELLO-QR-2026` | Version 2 / EC M / Alphanumeric 模式。 |
| <img src="QR/03_clean_v4_byte_url.png" width="180" alt="03_clean_v4_byte_url.png"> | `QR/03_clean_v4_byte_url.png` | clean_v4_byte_url | `https://example.com/qcore/scan?id=2026` | Version 4 / EC M / Byte 模式 URL。 |
| <img src="QR/04_clean_v5_utf8_cn.png" width="180" alt="04_clean_v5_utf8_cn.png"> | `QR/04_clean_v5_utf8_cn.png` | clean_v5_utf8_eci | `扫码识别测试-豆包办公-2026` | Version 5 / EC M / UTF-8 Byte 段 + ECI 26 中文文本。 |
| <img src="QR/05_ecl_L_v3.png" width="180" alt="05_ecl_L_v3.png"> | `QR/05_ecl_L_v3.png` | ecl_l_v3 | `EC-LEVEL-L-2026` | Version 3 / EC L，验证低纠错等级格式信息解析。 |
| <img src="QR/06_ecl_Q_v6.png" width="180" alt="06_ecl_Q_v6.png"> | `QR/06_ecl_Q_v6.png` | ecl_q_v6 | `EC-LEVEL-Q-2026` | Version 6 / EC Q，验证 Q 等级与版本 6 布局。 |
| <img src="QR/07_ecl_H_v6.png" width="180" alt="07_ecl_H_v6.png"> | `QR/07_ecl_H_v6.png` | ecl_h_v6 | `EC-LEVEL-H-2026` | Version 6 / EC H，验证 H 等级与版本 6 布局。 |
| <img src="QR/08_clean_v40_dense.png" width="180" alt="08_clean_v40_dense.png"> | `QR/08_clean_v40_dense.png` | clean_v40_dense | `https://example.com/v40-dense/seg00-abcdefghijklmnopqrstuvwxyz0123456789/seg01-abcdefghijklmnopqrstuvwxyz0123456789/seg02-abcdefghijklmnopqrstuvwxyz0123456789/seg03-abcdefghijklmnopqrstuvwxyz0123456789/seg04-abcdefghijklmnopqrstuvwxyz0123456789/seg05-abcdefghijklmnopqrstuvwxyz0123456789/seg06-abcdefghijklmnopqrstuvwxyz0123456789/seg07-abcdefghijklmnopqrstuvwxyz0123456789/seg08-abcdefghijklmnopqrstuvwxyz0123456789/seg09-abcdefghijklmnopqrstuvwxyz0123456789/seg10-abcdefghijklmnopqrstuvwxyz0123456789/seg11-abcdefghijklmnopqrstuvwxyz0123456789/seg12-abcdefghijklmnopqrstuvwxyz0123456789/seg13-abcdefghijklmnopqrstuvwxyz0123456789/seg14-abcdefghijklmnopqrstuvwxyz0123456789/seg15-abcdefghijklmnopqrstuvwxyz0123456789/seg16-abcdefghijklmnopqrstuvwxyz0123456789/seg17-abcdefghijklmnopqrstuvwxyz0123456789/seg18-abcdefghijklmnopqrstuvwxyz0123456789/seg19-abcdefghijklmnopqrstuvwxyz0123456789/seg20-abcdefghijklmnopqrstuvwxyz0123456789/seg21-abcdefghijklmnopqrstuvwxyz0123456789/seg22-abcdefghijklmnopqrstuvwxyz0123456789/seg23-abcdefghijklmnopqrstuvwxyz0123456789/seg24-abcdefghijklmnopqrstuvwxyz0123456789/` | Version 40（177x177）/ EC M / 高密度 Byte 内容，覆盖最高版本、版本信息区与多块交织。 |
| <img src="QR/39_clean_emoji_utf8.png" width="180" alt="39_clean_emoji_utf8.png"> | `QR/39_clean_emoji_utf8.png` | clean_utf8_non_bmp_emoji | `扫码😀-QCore-2026` | Version 4 / EC M / UTF-8 ECI 26 中英文与 emoji（非 BMP 代理对）混合文本。 |

### 1.2 方向与极性

| 图片 | 文件 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="QR/09_inverted.png" width="180" alt="09_inverted.png"> | `QR/09_inverted.png` | inverted_dark_bg | `INVERTED-QR-2026` | 暗底亮码（反色），四周静区为深色背景。 |
| <img src="QR/10_mirrored.png" width="180" alt="10_mirrored.png"> | `QR/10_mirrored.png` | mirrored_horizontal | `MIRRORED-QR-2026` | 水平镜像二维码，验证镜像码字还原。 |
| <img src="QR/11_rotated_23deg.png" width="180" alt="11_rotated_23deg.png"> | `QR/11_rotated_23deg.png` | rotated_23deg | `ROTATED-23-DEGREES-2026` | 平面二维码顺时针旋转 23 度（双线性/超采样抗锯齿）。 |
| <img src="QR/12_rotated_180deg.png" width="180" alt="12_rotated_180deg.png"> | `QR/12_rotated_180deg.png` | rotated_180deg | `ROTATED-180-DEGREES` | 倒置 180 度二维码。 |
| <img src="QR/13_quiet_zone_2.png" width="180" alt="13_quiet_zone_2.png"> | `QR/13_quiet_zone_2.png` | tight_quiet_zone_2 | `TIGHT-QUIET-ZONE-2` | 仅 2 模块静区（低于标准 4 模块），验证近边缘定位图案检测。 |
| <img src="QR/40_mirrored_v10.png" width="180" alt="40_mirrored_v10.png"> | `QR/40_mirrored_v10.png` | mirrored_version_10 | `MIRRORED-V10-2026` | Version 10 水平镜像，覆盖多块交织 + 版本信息区在镜像方向解码。 |
| <img src="QR/42_inverted_rotated_23deg.png" width="180" alt="42_inverted_rotated_23deg.png"> | `QR/42_inverted_rotated_23deg.png` | inverted_rotated_23deg | `INVERTED-ROTATED-23-2026` | 暗底亮码顺时针旋转 23 度，验证反色恢复与任意角度采样组合。 |

### 1.3 几何变形

| 图片 | 文件 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="QR/14_perspective_oblique.png" width="180" alt="14_perspective_oblique.png"> | `QR/14_perspective_oblique.png` | perspective_oblique | `PERSPECTIVE-OBLIQUE-2026` | 600x520 画幅上的中等强度透视梯形（上边较短，四角定位图案完整）。 |
| <img src="QR/15_perspective_small.png" width="180" alt="15_perspective_small.png"> | `QR/15_perspective_small.png` | perspective_small | `PERSPECTIVE-SMALL-2026` | 340x280 小画幅 + 强透视 + 倾斜，模拟手机远距离斜拍。 |
| <img src="QR/16_curved_surface.png" width="180" alt="16_curved_surface.png"> | `QR/16_curved_surface.png` | curved_surface_bow | `CURVED-SURFACE-QR-2026` | 纸张弯曲导致四边向内抛物弯曲（12px 弓形畸变）。 |
| <img src="QR/43_inverted_perspective_oblique.png" width="180" alt="43_inverted_perspective_oblique.png"> | `QR/43_inverted_perspective_oblique.png` | inverted_perspective_oblique | `INVERTED-PERSPECTIVE-2026` | 600x520 中等透视梯形反色码，验证暗底亮码的透视采样恢复。 |

### 1.4 遮挡与污损

| 图片 | 文件 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="QR/17_occlusion_white.png" width="180" alt="17_occlusion_white.png"> | `QR/17_occlusion_white.png` | occlusion_center_white | `OCCLUSION-WHITE-2026` | Version 4 / EC H，中心 16x16 模块不透明白色遮挡（约 23.5% 面积）。 |
| <img src="QR/18_occlusion_black.png" width="180" alt="18_occlusion_black.png"> | `QR/18_occlusion_black.png` | occlusion_center_black | `OCCLUSION-BLACK-2026` | Version 4 / EC H，中心 16x16 模块不透明黑色遮挡（约 23.5% 面积）。 |
| <img src="QR/19_shadow_gradient.png" width="180" alt="19_shadow_gradient.png"> | `QR/19_shadow_gradient.png` | shadow_gradient_low_contrast | `SHADOW-GRADIENT-QR-2026` | 从左上到右下递减的强阴影梯度并叠加低对比度压缩，模拟单侧背光。 |
| <img src="QR/20_lowcontrast_noise_speckle.png" width="180" alt="20_lowcontrast_noise_speckle.png"> | `QR/20_lowcontrast_noise_speckle.png` | lowcontrast_noise_speckle | `LOW-CONTRAST-NOISE-2026` | 低对比度（±12 噪声）+ 约 3% 黑白 3x3 污渍斑点。 |
| <img src="QR/44_inverted_lowcontrast_noise.png" width="180" alt="44_inverted_lowcontrast_noise.png"> | `QR/44_inverted_lowcontrast_noise.png` | inverted_lowcontrast_noise | `INVERTED-LOW-CONTRAST-2026` | 暗底亮码低对比度（背景 60 / 模块 170）+ ±8 噪声，验证反色低对比度恢复。 |
| <img src="QR/45_inverted_shadow_gradient.png" width="180" alt="45_inverted_shadow_gradient.png"> | `QR/45_inverted_shadow_gradient.png` | inverted_shadow_gradient | `INVERTED-SHADOW-GRADIENT-2026` | 暗底亮码叠加从左上到右下的阴影梯度，验证反色码在单侧背光下的恢复。 |
| <img src="QR/46_inverted_occlusion_white.png" width="180" alt="46_inverted_occlusion_white.png"> | `QR/46_inverted_occlusion_white.png` | inverted_occlusion_center_white | `INVERTED-OCCLUSION-WHITE-2026` | Version 4 / EC H 反色码中心 16x16 模块白色遮挡，验证暗底亮码的遮挡擦除恢复。 |
| <img src="QR/47_inverted_occlusion_black.png" width="180" alt="47_inverted_occlusion_black.png"> | `QR/47_inverted_occlusion_black.png` | inverted_occlusion_center_black | `INVERTED-OCCLUSION-BLACK-2026` | Version 4 / EC H 反色码中心 16x16 模块黑色遮挡，验证暗底亮码的遮挡擦除恢复。 |

### 1.5 模糊

| 图片 | 文件 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="QR/21_defocus_blur.png" width="180" alt="21_defocus_blur.png"> | `QR/21_defocus_blur.png` | defocus_blur_x2 | `DEFOCUS-BLUR-QR-2026` | 3 像素小模块 + 两次 3x3 高斯失焦模糊。 |
| <img src="QR/22_motion_blur.png" width="180" alt="22_motion_blur.png"> | `QR/22_motion_blur.png` | motion_blur_horizontal_r2 | `MOTION-BLUR-QR-2026` | 水平 5 像素均值运动模糊（模拟手持拍摄抖动）。 |
| <img src="QR/48_inverted_defocus_blur.png" width="180" alt="48_inverted_defocus_blur.png"> | `QR/48_inverted_defocus_blur.png` | inverted_defocus_blur | `INVERTED-DEFOCUS-BLUR-2026` | 4 像素模块暗底亮码 + 3x3 失焦模糊，验证反色码模糊恢复。 |

### 1.6 反光

| 图片 | 文件 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="QR/23_glare_data_balanced.png" width="180" alt="23_glare_data_balanced.png"> | `QR/23_glare_data_balanced.png` | specular_glare_data_area | `SPECULAR-GLARE-DATA-2026` | 数据区局部高光核心（饱和至 253）+ 洗白晕边，覆盖约 1/4 数据区。 |
| <img src="QR/24_glare_finder_edge_deep.png" width="180" alt="24_glare_finder_edge_deep.png"> | `QR/24_glare_finder_edge_deep.png` | specular_glare_finder_edge | `SPECULAR-GLARE-FINDER-2026` | 高光覆盖左上定位图案边缘，需要 Deep 档增强、开放外圈定位扫描与通道兜底。 |
| <img src="QR/25_glare_color_channel_deep.png" width="180" alt="25_glare_color_channel_deep.png"> | `QR/25_glare_color_channel_deep.png` | color_channel_fallback | `COLOR-CHANNEL-GLARE-2026` | 彩色反光模拟：亮度通道近似恒定（约 23），红通道保留 0/77 对比，需 Deep 档 CGImage 单通道兜底。；仅 CGImage |

### 1.7 褶皱

| 图片 | 文件 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="QR/26_wrinkle_crease_deep.png" width="180" alt="26_wrinkle_crease_deep.png"> | `QR/26_wrinkle_crease_deep.png` | wrinkle_crease_shadow | `WRINKLE-CREASE-ROBUSTNESS-2026` | 正弦褶皱位移场（振幅 0.70 模块）+ 横向折痕阴影（强度 0.55）。 |

### 1.8 远距离小码

| 图片 | 文件 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="QR/27_far_small_1080p.png" width="180" alt="27_far_small_1080p.png"> | `QR/27_far_small_1080p.png` | far_small_1080p_1_8px | `DISTANT-SMALL-QR-2026` | 1920x1080 画布中央，Version 2、1.8px 模块、±10 噪声。 |
| <img src="QR/28_far_small_blur_deep.png" width="180" alt="28_far_small_blur_deep.png"> | `QR/28_far_small_blur_deep.png` | far_small_blur_2px | `DISTANT-SMALL-BLUR-2026` | 1920x1080 画布中央，Version 2、2.0px 模块 + 3x3 失焦模糊。 |
| <img src="QR/29_far_small_multi_2codes.png" width="180" alt="29_far_small_multi_2codes.png"> | `QR/29_far_small_multi_2codes.png` | far_small_multi_two_codes | `FAR-LEFT-2026`<br>`FAR-RIGHT-2026` | 1920x1080 画布左右各一个 Version 2、2.0px 小码 + ±8 噪声，多码模式。 |
| <img src="QR/51_inverted_far_small_1080p.png" width="180" alt="51_inverted_far_small_1080p.png"> | `QR/51_inverted_far_small_1080p.png` | inverted_far_small_1080p | `FAR-INVERTED-1080P-2026` | 1920x1080 亮色画面中央约 99px 暗底亮码 + ±5 噪声，模拟远距离拍摄反色码。 |

### 1.9 多码

| 图片 | 文件 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="QR/30_multi_4_codes.png" width="180" alt="30_multi_4_codes.png"> | `QR/30_multi_4_codes.png` | multi_four_clean_codes | `MULTI-TL`<br>`MULTI-TR`<br>`MULTI-BR`<br>`MULTI-BL` | 1000x1000 画幅四角各一个 Version 2 清晰码，验证多码检测与排序去重。 |
| <img src="QR/31_multi_mixed_rotated.png" width="180" alt="31_multi_mixed_rotated.png"> | `QR/31_multi_mixed_rotated.png` | multi_mixed_upright_rotated | `MIXED-UPRIGHT-2026`<br>`MIXED-ROTATED-2026` | 1000x500 画幅左侧正向码 + 右侧旋转 18 度码，验证多码任意方向识别。 |
| <img src="QR/50_mixed_polarity_multi_2codes.png" width="180" alt="50_mixed_polarity_multi_2codes.png"> | `QR/50_mixed_polarity_multi_2codes.png` | multi_mixed_polarity_two_codes | `MIXED-NORMAL-POLARITY-2026`<br>`MIXED-INVERTED-POLARITY-2026` | 900x420 画幅左侧正向码 + 右侧暗底亮码，验证多码模式同时识别两种极性。 |

### 1.10 负样本

| 图片 | 文件 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="QR/32_negative_blank.png" width="180" alt="32_negative_blank.png"> | `QR/32_negative_blank.png` | negative_blank_white | 无（负样本） | 纯白空白图片，不得产生任何检测或解码结果。 |
| <img src="QR/33_negative_noise.png" width="180" alt="33_negative_noise.png"> | `QR/33_negative_noise.png` | negative_random_noise | 无（负样本） | 400x400 随机灰度噪声，验证不存在二维码误识别。 |
| <img src="QR/34_negative_1d_barcode.png" width="180" alt="34_negative_1d_barcode.png"> | `QR/34_negative_1d_barcode.png` | negative_1d_barcode | 无（负样本） | 一维条码条纹图案；当前只支持 QR Code，不得误识别为 QR。 |
| <img src="QR/35_negative_damaged_qr.png" width="180" alt="35_negative_damaged_qr.png"> | `QR/35_negative_damaged_qr.png` | negative_damaged_beyond_rs | 无（负样本） | 定位图案完整但数据区超过 70% 被随机破坏，超出 EC L 纠错能力；不得输出错误解码文本。 |

### 1.11 图片格式

| 图片 | 文件 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="QR/36_jpeg_q60_compression.jpg" width="180" alt="36_jpeg_q60_compression.jpg"> | `QR/36_jpeg_q60_compression.jpg` | jpeg_compression_q60 | `JPEG-COMPRESSION-Q60-2026` | Version 4 / 5px 模块 PNG 转 JPEG（质量 0.60），验证有损压缩容忍度。 |
| <img src="QR/37_jpeg_exif6.jpg" width="180" alt="37_jpeg_exif6.jpg"> | `QR/37_jpeg_exif6.jpg` | jpeg_exif_orientation_6 | `JPEG-EXIF-ORIENTATION-2026` | JPEG 含 EXIF Orientation=6，像素存储为逆时针旋转 90 度，读取时自动校正方向。 |
| <img src="QR/38_pure_barcode_mode.png" width="180" alt="38_pure_barcode_mode.png"> | `QR/38_pure_barcode_mode.png` | pure_barcode_no_quiet_zone | `PURE-BARCODE-MODE-2026` | 二维码无静区、紧贴四边；需开启 pureBarcode 选项解码。；`pureBarcode=YES` |
| <img src="QR/49_inverted_jpeg_q60.jpg" width="180" alt="49_inverted_jpeg_q60.jpg"> | `QR/49_inverted_jpeg_q60.jpg` | inverted_jpeg_compression_q60 | `INVERTED-JPEG-Q60-2026` | 暗底亮码 PNG 转 JPEG（质量 0.60），验证反色码有损压缩容忍度。 |

### 1.12 真实场景

| 图片 | 文件 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="QR/41_inverted_camera_1080p.png" width="180" alt="41_inverted_camera_1080p.png"> | `QR/41_inverted_camera_1080p.png` | inverted_camera_frame_1080p | `INVERTED-CAMERA-1080P-2026` | 1080x1920 白色相机取景画面中央放置暗底亮码（296x296），模拟实时扫描 Auto 升级单码路径。 |
| <img src="QR/52_normal_on_dark_scene_1080p.png" width="180" alt="52_normal_on_dark_scene_1080p.png"> | `QR/52_normal_on_dark_scene_1080p.png` | normal_qr_on_dark_scene_1080p | `NORMAL-ON-DARK-SCENE-2026` | 1080x1920 暗色环境（背景 30）中放置正常亮底二维码卡片，验证暗场亮码识别。 |
| <img src="QR/53_real_bridge_photo.jpg" width="180" alt="53_real_bridge_photo.jpg"> | `QR/53_real_bridge_photo.jpg` | real_bridge_photo_album | `http://www.caroltech.cn/BridgeManage/index.html?code=021QPGLS&id=3572` | 用户相册实拍桥梁管理二维码照片（768x1024，iPhone 6 Plus），验证相册选图与真实照片二维码识别耗时。 |

## 二、一维码（OneD）测试图

共 32 张，覆盖 EAN-13 / UPC-A / Code 128 / Code 39 / ITF-14 / Codabar、ISBN/ISSN、附加码、多码、负样本，以及斜拍、透视、桶形畸变、褶皱、模糊、反光、阴影、遮挡污损等鲁棒性场景。

### 2.1 基础一维码

| 图片 | 文件 | 码制 | 场景 | 预期码值 / 附加信息 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="OneD/01_ean13_clean.png" width="180" alt="01_ean13_clean.png"> | `OneD/01_ean13_clean.png` | EAN-13 | ean13_clean | `4006381333931` | EAN-13 正放清晰图，5px 模块，4 模块以上静区。 |
| <img src="OneD/02_upca_clean.png" width="180" alt="02_upca_clean.png"> | `OneD/02_upca_clean.png` | UPC-A | upca_clean | `036000291452` | UPC-A 物理条码（EAN-13 首位 0），按 UPC-A 返回 12 位。 |
| <img src="OneD/03_code128_clean.png" width="180" alt="03_code128_clean.png"> | `OneD/03_code128_clean.png` | Code 128 | code128_clean | `Code128-2026` | Code 128B 正放清晰图，含起止符与校验位。 |
| <img src="OneD/04_code39_clean.png" width="180" alt="04_code39_clean.png"> | `OneD/04_code39_clean.png` | Code 39 | code39_clean | `CODE39-2026` | Code 39 正放清晰图，宽窄比 2，含数字与连字符。 |

### 2.2 旋转与模糊

| 图片 | 文件 | 码制 | 场景 | 预期码值 / 附加信息 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="OneD/05_ean13_rotated_30deg.png" width="180" alt="05_ean13_rotated_30deg.png"> | `OneD/05_ean13_rotated_30deg.png` | EAN-13 | ean13_rotated_30deg | `4006381333931` | EAN-13 旋转 30 度，用于验证多角度扫描线。 |
| <img src="OneD/06_code128_blur.png" width="180" alt="06_code128_blur.png"> | `OneD/06_code128_blur.png` | Code 128 | code128_blur | `Code128-2026` | Code 128B 经 3x3 盒式模糊，验证轻度失焦鲁棒性。 |
| <img src="OneD/08_code39_rotated_180deg.png" width="180" alt="08_code39_rotated_180deg.png"> | `OneD/08_code39_rotated_180deg.png` | Code 39 | code39_rotated_180deg | `CODE39-2026` | Code 39 旋转 180 度，验证反向扫描。 |
| <img src="OneD/09_code128_rotated_45deg.png" width="180" alt="09_code128_rotated_45deg.png"> | `OneD/09_code128_rotated_45deg.png` | Code 128 | code128_rotated_45deg | `Code128-2026` | Code 128B 旋转 45 度，验证斜向扫描。 |
| <img src="OneD/14_codabar_rotated_90deg.png" width="180" alt="14_codabar_rotated_90deg.png"> | `OneD/14_codabar_rotated_90deg.png` | Codabar | codabar_rotated_90deg | `123456` | Codabar 旋转 90 度，验证纵向扫描。 |

### 2.3 多码

| 图片 | 文件 | 码制 | 场景 | 预期码值 / 附加信息 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="OneD/07_multi_ean13_code128.png" width="180" alt="07_multi_ean13_code128.png"> | `OneD/07_multi_ean13_code128.png` | EAN-13 + Code 128 | multi_ean13_code128 | `4006381333931`<br>`Hello`<br>多码 | 同一画面左侧 EAN-13、右侧 Code 128，multi=YES 应返回 2 个结果。 |

### 2.4 低对比度

| 图片 | 文件 | 码制 | 场景 | 预期码值 / 附加信息 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="OneD/10_code128_low_contrast.png" width="180" alt="10_code128_low_contrast.png"> | `OneD/10_code128_low_contrast.png` | Code 128 | code128_low_contrast | `LOW-CONTRAST-1D` | 低对比度 Code 128B（黑 70 / 白 180），验证自适应阈值。 |
| <img src="OneD/32_code128_low_contrast_noise.png" width="180" alt="32_code128_low_contrast_noise.png"> | `OneD/32_code128_low_contrast_noise.png` | Code 128 | code128_low_contrast_noise | `LOW-CONTRAST-1D` | 低对比度压缩到 38% 并叠加 ±6 噪声。 |

### 2.5 物流与工业

| 图片 | 文件 | 码制 | 场景 | 预期码值 / 附加信息 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="OneD/12_itf14_clean.png" width="180" alt="12_itf14_clean.png"> | `OneD/12_itf14_clean.png` | ITF-14 | itf14_clean | `12345678901231` | ITF-14 正放清晰图，含上下保护条与 14 位校验位。 |
| <img src="OneD/13_codabar_clean.png" width="180" alt="13_codabar_clean.png"> | `OneD/13_codabar_clean.png` | Codabar | codabar_clean | `123456` | Codabar 正放清晰图，A 起始 B 结束，文本不含起止符。 |

### 2.6 图书与期刊

| 图片 | 文件 | 码制 | 场景 | 预期码值 / 附加信息 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="OneD/15_ean13_isbn_addon5.png" width="180" alt="15_ean13_isbn_addon5.png"> | `OneD/15_ean13_isbn_addon5.png` | EAN-13 + Add-on 5 | ean13_isbn_addon5 | `9787115428028`<br>附加码 `25900`；图书类型 `ISBN13` | ISBN-13 图书码 + 5 位附加码 25900，验证附加码解析。 |
| <img src="OneD/16_ean13_issn.png" width="180" alt="16_ean13_issn.png"> | `OneD/16_ean13_issn.png` | EAN-13 (ISSN) | ean13_issn | `9771234567003`<br>ISSN `12345679` | ISSN 期刊 EAN-13（977 前缀），可还原 8 位 ISSN 12345679。 |
| <img src="OneD/17_ean13_addon2.png" width="180" alt="17_ean13_addon2.png"> | `OneD/17_ean13_addon2.png` | EAN-13 + Add-on 2 | ean13_addon2 | `9787115428028`<br>附加码 `05` | ISBN-13 图书码 + 2 位附加码 05，验证短附加码解析。 |

### 2.7 负样本

| 图片 | 文件 | 码制 | 场景 | 预期码值 / 附加信息 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="OneD/11_negative_blank.png" width="180" alt="11_negative_blank.png"> | `OneD/11_negative_blank.png` | 无 | negative_blank | 无（负样本） | 纯白空白图，应返回未找到。 |

### 2.8 几何变形

| 图片 | 文件 | 码制 | 场景 | 预期码值 / 附加信息 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="OneD/18_code128_skew_12deg.png" width="180" alt="18_code128_skew_12deg.png"> | `OneD/18_code128_skew_12deg.png` | Code 128 | code128_skew_12deg | `Code128-ROBUST-2026` | 12 度细粒度歪斜（未命中 10 度整数角档位），验证细分角度与扫描线穿透。 |
| <img src="OneD/19_code128_skew_35deg.png" width="180" alt="19_code128_skew_35deg.png"> | `OneD/19_code128_skew_35deg.png` | Code 128 | code128_skew_35deg | `Code128-ROBUST-2026` | 35 度斜拍，验证多角度扫描线。 |
| <img src="OneD/20_code128_perspective.png" width="180" alt="20_code128_perspective.png"> | `OneD/20_code128_perspective.png` | Code 128 | code128_perspective | `Code128-ROBUST-2026` | 上窄下宽梯形透视 + 轻微错切，左右条空宽度随高度变化。 |
| <img src="OneD/21_code128_barrel_distortion.png" width="180" alt="21_code128_barrel_distortion.png"> | `OneD/21_code128_barrel_distortion.png` | Code 128 | code128_barrel_distortion | `Code128-ROBUST-2026` | 水平方向桶形非线性缩放，模拟纸张曲面导致的模块宽度渐变。 |
| <img src="OneD/30_code39_perspective.png" width="180" alt="30_code39_perspective.png"> | `OneD/30_code39_perspective.png` | Code 39 | code39_perspective | `CODE39-ROBUST` | Code 39 梯形透视，验证宽窄条比估计。 |

### 2.9 褶皱

| 图片 | 文件 | 码制 | 场景 | 预期码值 / 附加信息 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="OneD/22_code128_wrinkle_wave.png" width="180" alt="22_code128_wrinkle_wave.png"> | `OneD/22_code128_wrinkle_wave.png` | Code 128 | code128_wrinkle_wave | `Code128-ROBUST-2026` | 正弦褶皱位移 + 横向折痕阴影，条空边缘呈波浪形。 |
| <img src="OneD/29_ean13_wrinkle_wave.png" width="180" alt="29_ean13_wrinkle_wave.png"> | `OneD/29_ean13_wrinkle_wave.png` | EAN-13 | ean13_wrinkle_wave | `4006381333931` | EAN-13 褶皱位移与折痕阴影，验证定长码制容错。 |

### 2.10 模糊

| 图片 | 文件 | 码制 | 场景 | 预期码值 / 附加信息 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="OneD/23_code128_defocus_blur.png" width="180" alt="23_code128_defocus_blur.png"> | `OneD/23_code128_defocus_blur.png` | Code 128 | code128_defocus_blur | `Code128-ROBUST-2026` | 3x3 高斯失焦模糊（模块 4px）。 |
| <img src="OneD/24_code128_motion_blur.png" width="180" alt="24_code128_motion_blur.png"> | `OneD/24_code128_motion_blur.png` | Code 128 | code128_motion_blur | `Code128-ROBUST-2026` | 水平 5 样本均值运动模糊，模拟手持拍摄抖动。 |

### 2.11 反光

| 图片 | 文件 | 码制 | 场景 | 预期码值 / 附加信息 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="OneD/25_code128_glare.png" width="180" alt="25_code128_glare.png"> | `OneD/25_code128_glare.png` | Code 128 | code128_glare | `Code128-ROBUST-2026` | 条码中段局部高光核心 + 洗白晕边，覆盖部分条空。 |
| <img src="OneD/31_itf14_glare.png" width="180" alt="31_itf14_glare.png"> | `OneD/31_itf14_glare.png` | ITF-14 | itf14_glare | `12345678901231` | ITF-14 右侧局部强反光，验证低冗余条码的抗反光能力。 |

### 2.12 遮挡污损

| 图片 | 文件 | 码制 | 场景 | 预期码值 / 附加信息 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="OneD/26_code128_shadow_gradient.png" width="180" alt="26_code128_shadow_gradient.png"> | `OneD/26_code128_shadow_gradient.png` | Code 128 | code128_shadow_gradient | `Code128-ROBUST-2026` | 从左到右、从上到下的强光照梯度 + 轻微噪声，验证逐行阈值。 |
| <img src="OneD/27_code128_occlusion_white.png" width="180" alt="27_code128_occlusion_white.png"> | `OneD/27_code128_occlusion_white.png` | Code 128 | code128_occlusion_white | `Code128-ROBUST-2026` | 上半部白色污损遮挡约 40% 条码高度与中段宽度，下半部保留完整扫描线。 |
| <img src="OneD/28_code128_occlusion_black.png" width="180" alt="28_code128_occlusion_black.png"> | `OneD/28_code128_occlusion_black.png` | Code 128 | code128_occlusion_black | `Code128-ROBUST-2026` | 下半部黑色污损遮挡左侧一段，顶部仍保留可扫描线。 |

## 三、二维条码（TwoD）测试图

共 24 张，覆盖 PDF417 / Data Matrix / Aztec，包含旋转、透视、桶形畸变、褶皱、模糊、反光、阴影、低对比度、遮挡污损、多码与负样本。

### 3.1 基础二维码

| 图片 | 文件 | 码制 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="TwoD/01_pdf417_clean.png" width="180" alt="01_pdf417_clean.png"> | `TwoD/01_pdf417_clean.png` | PDF417 | pdf417_clean | `PDF417-TEST-2026` | PDF417 正放清晰图，含白色静区。 |
| <img src="TwoD/02_datamatrix_clean.png" width="180" alt="02_datamatrix_clean.png"> | `TwoD/02_datamatrix_clean.png` | Data Matrix | datamatrix_clean | `DM-TEST-2026` | Data Matrix ECC200（16x16）正放清晰图，含 4 模块白色静区。 |
| <img src="TwoD/03_aztec_clean.png" width="180" alt="03_aztec_clean.png"> | `TwoD/03_aztec_clean.png` | Aztec | aztec_clean | `AZTEC-TEST-2026` | Aztec 正放清晰图，含白色静区。 |

### 3.2 旋转

| 图片 | 文件 | 码制 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="TwoD/04_pdf417_rotated_90deg.png" width="180" alt="04_pdf417_rotated_90deg.png"> | `TwoD/04_pdf417_rotated_90deg.png` | PDF417 | pdf417_rotated_90deg | `PDF417-TEST-2026` | 正放清晰图顺时针旋转 90 度，验证方向鲁棒性。 |
| <img src="TwoD/05_datamatrix_rotated_90deg.png" width="180" alt="05_datamatrix_rotated_90deg.png"> | `TwoD/05_datamatrix_rotated_90deg.png` | Data Matrix | datamatrix_rotated_90deg | `DM-TEST-2026` | 正放清晰图顺时针旋转 90 度，验证方向鲁棒性。 |
| <img src="TwoD/06_aztec_rotated_90deg.png" width="180" alt="06_aztec_rotated_90deg.png"> | `TwoD/06_aztec_rotated_90deg.png` | Aztec | aztec_rotated_90deg | `AZTEC-TEST-2026` | 正放清晰图顺时针旋转 90 度，验证方向鲁棒性。 |

### 3.3 负样本

| 图片 | 文件 | 码制 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="TwoD/07_negative_blank.png" width="180" alt="07_negative_blank.png"> | `TwoD/07_negative_blank.png` | 无 | negative_blank | 无（负样本） | 纯白空白图，应返回未找到。 |

### 3.4 几何变形

| 图片 | 文件 | 码制 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="TwoD/08_pdf417_skew_15deg.png" width="180" alt="08_pdf417_skew_15deg.png"> | `TwoD/08_pdf417_skew_15deg.png` | PDF417 | pdf417_skew_15deg | `PDF417-ROBUST-2026` | 15 度细粒度歪斜，验证斜角检测。 |
| <img src="TwoD/09_datamatrix_skew_25deg.png" width="180" alt="09_datamatrix_skew_25deg.png"> | `TwoD/09_datamatrix_skew_25deg.png` | Data Matrix | datamatrix_skew_25deg | `DM-ROBUST-2026` | Data Matrix 25 度旋转。 |
| <img src="TwoD/10_aztec_perspective.png" width="180" alt="10_aztec_perspective.png"> | `TwoD/10_aztec_perspective.png` | Aztec | aztec_perspective | `AZTEC-ROBUST-2026` | Aztec 梯形透视 + 轻微错切。 |
| <img src="TwoD/11_pdf417_perspective.png" width="180" alt="11_pdf417_perspective.png"> | `TwoD/11_pdf417_perspective.png` | PDF417 | pdf417_perspective | `PDF417-ROBUST-2026` | PDF417 梯形透视，行高与列宽不均匀。 |
| <img src="TwoD/21_datamatrix_barrel_distortion.png" width="180" alt="21_datamatrix_barrel_distortion.png"> | `TwoD/21_datamatrix_barrel_distortion.png` | Data Matrix | datamatrix_barrel_distortion | `DM-ROBUST-2026` | Data Matrix 非线性桶形扭曲，模块行列间距随位置缓变。 |
| <img src="TwoD/22_aztec_barrel_distortion.png" width="180" alt="22_aztec_barrel_distortion.png"> | `TwoD/22_aztec_barrel_distortion.png` | Aztec | aztec_barrel_distortion | `AZTEC-ROBUST-2026` | Aztec 非线性桶形扭曲，定位环与模块均发生几何变形。 |
| <img src="TwoD/23_pdf417_barrel_distortion.png" width="180" alt="23_pdf417_barrel_distortion.png"> | `TwoD/23_pdf417_barrel_distortion.png` | PDF417 | pdf417_barrel_distortion | `PDF417-ROBUST-2026` | PDF417 桶形扭曲，行边界与列宽轻微弯曲。 |

### 3.5 褶皱

| 图片 | 文件 | 码制 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="TwoD/12_datamatrix_wrinkle_crease.png" width="180" alt="12_datamatrix_wrinkle_crease.png"> | `TwoD/12_datamatrix_wrinkle_crease.png` | Data Matrix | datamatrix_wrinkle_crease | `DM-ROBUST-2026` | Data Matrix 正弦褶皱位移 + 横向折痕阴影。 |
| <img src="TwoD/13_aztec_wrinkle_crease.png" width="180" alt="13_aztec_wrinkle_crease.png"> | `TwoD/13_aztec_wrinkle_crease.png` | Aztec | aztec_wrinkle_crease | `AZTEC-ROBUST-2026` | Aztec 褶皱位移 + 折痕阴影。 |

### 3.6 模糊

| 图片 | 文件 | 码制 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="TwoD/14_pdf417_defocus_blur.png" width="180" alt="14_pdf417_defocus_blur.png"> | `TwoD/14_pdf417_defocus_blur.png` | PDF417 | pdf417_defocus_blur | `PDF417-ROBUST-2026` | PDF417 3x3 高斯失焦模糊。 |
| <img src="TwoD/15_datamatrix_motion_blur.png" width="180" alt="15_datamatrix_motion_blur.png"> | `TwoD/15_datamatrix_motion_blur.png` | Data Matrix | datamatrix_motion_blur | `DM-ROBUST-2026` | Data Matrix 水平 5 样本运动模糊。 |

### 3.7 反光

| 图片 | 文件 | 码制 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="TwoD/16_aztec_glare.png" width="180" alt="16_aztec_glare.png"> | `TwoD/16_aztec_glare.png` | Aztec | aztec_glare | `AZTEC-ROBUST-2026` | Aztec 局部高光核心与洗白晕边。 |

### 3.8 遮挡污损

| 图片 | 文件 | 码制 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="TwoD/17_datamatrix_shadow_gradient.png" width="180" alt="17_datamatrix_shadow_gradient.png"> | `TwoD/17_datamatrix_shadow_gradient.png` | Data Matrix | datamatrix_shadow_gradient | `DM-ROBUST-2026` | Data Matrix 强阴影梯度 + 轻微噪声。 |
| <img src="TwoD/19_aztec_occlusion_white.png" width="180" alt="19_aztec_occlusion_white.png"> | `TwoD/19_aztec_occlusion_white.png` | Aztec | aztec_occlusion_white | `AZTEC-ROBUST-2026` | Aztec 数据区局部白色遮挡，验证纠错恢复。 |
| <img src="TwoD/24_datamatrix_occlusion_white.png" width="180" alt="24_datamatrix_occlusion_white.png"> | `TwoD/24_datamatrix_occlusion_white.png` | Data Matrix | datamatrix_occlusion_white | `DM-ROBUST-2026` | Data Matrix 内部局部白色污损，验证 ECC200 纠错恢复。 |

### 3.9 低对比度

| 图片 | 文件 | 码制 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="TwoD/18_pdf417_low_contrast_noise.png" width="180" alt="18_pdf417_low_contrast_noise.png"> | `TwoD/18_pdf417_low_contrast_noise.png` | PDF417 | pdf417_low_contrast_noise | `PDF417-ROBUST-2026` | PDF417 低对比度 42% + ±5 噪声。 |

### 3.10 多码

| 图片 | 文件 | 码制 | 场景 | 预期码值 | 说明 |
| --- | --- | --- | --- | --- | --- |
| <img src="TwoD/20_multi_pdf417_aztec.png" width="180" alt="20_multi_pdf417_aztec.png"> | `TwoD/20_multi_pdf417_aztec.png` | PDF417 + Aztec | multi_pdf417_aztec | `PDF417-ROBUST-2026`<br>`AZTEC-ROBUST-2026`<br>多码 | 同一画幅横向并排 PDF417 与 Aztec，multi=YES 应返回两个结果。 |

## 四、MaxiCode 测试图

共 5 张，覆盖 Mode 2 / 3 / 4 / 5 与 180° 旋转，码值由 `QCMaxiCodeDecode` 实测。

| 图片 | 文件 | Mode | 场景 | 预期码值 |
| --- | --- | --- | --- | --- |
| <img src="MaxiCode/maxicode_mode2.png" width="180" alt="maxicode_mode2"> | `MaxiCode/maxicode_mode2.png` | 2 | Mode 2 结构化承运商码 | `Mode2 payload 123` |
| <img src="MaxiCode/maxicode_mode3.png" width="180" alt="maxicode_mode3"> | `MaxiCode/maxicode_mode3.png` | 3 | Mode 3 结构化承运商码 | `Mode3 payload` |
| <img src="MaxiCode/maxicode_mode4.png" width="180" alt="maxicode_mode4"> | `MaxiCode/maxicode_mode4.png` | 4 | Mode 4 标准 6×6 区块 | `HELLO-MAXICODE-2026` |
| <img src="MaxiCode/maxicode_mode4_rotated180.png" width="180" alt="maxicode_mode4_rotated180"> | `MaxiCode/maxicode_mode4_rotated180.png` | 4 | Mode 4 旋转 180° | `HELLO-MAXICODE-2026` |
| <img src="MaxiCode/maxicode_mode5.png" width="180" alt="maxicode_mode5"> | `MaxiCode/maxicode_mode5.png` | 5 | Mode 5 全 ECI/扩展编码 | `THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG 0123456789` |

## 五、水印码测试图（载体样本）

共 2 张，码值由 `QCWatermarkExtract` 实测。

| 图片 | 文件 | 格式 | 预期码值 | 提取置信度 |
| --- | --- | --- | --- | --- |
| <img src="Watermark/Carrier/watermark_carrier.png" width="180" alt="watermark_carrier"> | `Watermark/Carrier/watermark_carrier.png` | PNG 载体 | `bridge-inspect-2026` | 1.00 |
| <img src="Watermark/Carrier/watermark_carrier_jpeg80.jpg" width="180" alt="watermark_carrier_jpeg80"> | `Watermark/Carrier/watermark_carrier_jpeg80.jpg` | JPEG（质量 80） | `bridge-inspect-2026` | 1.00 |

## 六、使用说明

- 正样本：解码结果应包含表中全部预期码值；多码图不限返回顺序。
- 负样本（预期不识别）：应返回空结果，不应产生误识别。
- OneD / TwoD / 混合扫码的完整扫描页支持相册多码识别，默认 `albumMultiCodeEnabled = NO`（仅返回首个有效结果）；需一次返回同图全部码值时设置 `albumMultiCodeEnabled = YES`，数量上限由 `albumMaxResults`（默认 8，范围 1–16）控制。
- QR 档位建议参考 `QR/manifest.json` 中的 `recommended_efforts`；`pure_barcode = true` 的图片需设置 `opts.pureBarcode = YES`。
