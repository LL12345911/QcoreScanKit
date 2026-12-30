# 嵌入画质/可见性客观评估

- 载荷：`QcoreScanKit-可见性评估-2026`；样本 600×600（photo_like / smooth / stripe4 / checker16 / near_white）。
- 指标：PSNR(dB，越高越好) / SSIM(亮度 8×8 窗，1.0 最好) / SSIM p1(最差局部块) / CSF-DCT(感知加权误差，越小越好)。
- 选项均以 `visibility_optimized=True` 为基线（上传链路默认）。

## photo_like

| 选项 | PSNR | SSIM | SSIM p1 | CSF-DCT | 最大像素差 |
|---|---|---|---|---|---|
| 默认(可见性优化) | 38.21 | 0.9972 | 0.9637 | 0.0246 | 17 |
| +adaptive_strength | 35.54 | 0.997 | 0.9637 | 0.0329 | 23 |
| +texture_visibility | 39.84 | 0.9973 | 0.9637 | 0.0189 | 14 |
| +frame_ecc | 38.08 | 0.9966 | 0.9634 | 0.0249 | 17 |
| +saturation_headroom | 36.53 | 0.9928 | 0.7797 | 0.0342 | 23 |
| +frame_ecc+headroom | 36.46 | 0.992 | 0.7795 | 0.0342 | 23 |

## smooth

| 选项 | PSNR | SSIM | SSIM p1 | CSF-DCT | 最大像素差 |
|---|---|---|---|---|---|
| 默认(可见性优化) | 42.82 | 0.9928 | 0.8026 | 0.0096 | 10 |
| +adaptive_strength | 42.82 | 0.9928 | 0.8026 | 0.0096 | 10 |
| +texture_visibility | 42.82 | 0.9928 | 0.8026 | 0.0096 | 10 |
| +frame_ecc | 41.89 | 0.9912 | 0.8089 | 0.0112 | 10 |
| +saturation_headroom | 38.93 | 0.98 | 0.4046 | 0.0151 | 15 |
| +frame_ecc+headroom | 38.48 | 0.9777 | 0.4046 | 0.0168 | 15 |

## stripe4

| 选项 | PSNR | SSIM | SSIM p1 | CSF-DCT | 最大像素差 |
|---|---|---|---|---|---|
| 默认(可见性优化) | 45.56 | 1.0 | 0.9999 | 0.0163 | 9 |
| +adaptive_strength | 45.56 | 1.0 | 0.9999 | 0.0163 | 9 |
| +texture_visibility | 46.68 | 1.0 | 0.9999 | 0.0126 | 9 |
| +frame_ecc | 45.12 | 1.0 | 0.9999 | 0.0171 | 9 |
| +saturation_headroom | 30.95 | 0.9984 | 0.9979 | 0.1058 | 16 |
| +frame_ecc+headroom | 31.08 | 0.9984 | 0.9979 | 0.1041 | 16 |

## checker16

| 选项 | PSNR | SSIM | SSIM p1 | CSF-DCT | 最大像素差 |
|---|---|---|---|---|---|
| 默认(可见性优化) | 44.41 | 0.9532 | 0.5477 | 0.0118 | 12 |
| +adaptive_strength | 44.41 | 0.9532 | 0.5477 | 0.0118 | 12 |
| +texture_visibility | 44.41 | 0.9532 | 0.5477 | 0.0118 | 12 |
| +frame_ecc | 43.14 | 0.9332 | 0.454 | 0.0151 | 12 |
| +saturation_headroom | 31.65 | 0.5591 | 0.1105 | 0.0536 | 15 |
| +frame_ecc+headroom | 31.59 | 0.5564 | 0.1105 | 0.0547 | 15 |

## near_white

| 选项 | PSNR | SSIM | SSIM p1 | CSF-DCT | 最大像素差 |
|---|---|---|---|---|---|
| 默认(可见性优化) | 42.05 | 0.9964 | 0.9817 | 0.0182 | 7 |
| +adaptive_strength | 42.14 | 0.9964 | 0.9817 | 0.018 | 7 |
| +texture_visibility | 42.05 | 0.9964 | 0.9817 | 0.0182 | 7 |
| +frame_ecc | 42.39 | 0.9948 | 0.9809 | 0.0191 | 7 |
| +saturation_headroom | 31.88 | 0.9949 | 0.9778 | 0.0587 | 13 |
| +frame_ecc+headroom | 32.05 | 0.9929 | 0.9767 | 0.0605 | 13 |

