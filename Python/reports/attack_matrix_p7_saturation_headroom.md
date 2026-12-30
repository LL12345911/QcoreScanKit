# 阶段B/C 饱和块余量压缩评测（saturation_headroom / saturationHeadroom）

- 样本 600×600（checker16 / stripe4 / photo_like / near_white），载荷 `QcoreScanKit-攻击矩阵-2026`。
- 基线：`visibility_optimized=True, frame_ecc=True`；开关态再加 `saturation_headroom=True`（k=0.95，low=16，high=239，三个 YUV 通道）。
- 攻击：`eval_attack_matrix.py --quick` 13 项（JPEG q50/70/90、亮度 ±20%、缩放 0.5/0.75/1.25、四分旋转、复合）。

**汇总：31/52 → 41/52（+10）**

| 样本 | 基线成功 | 开启余量后 | PSNR 基线 → 开启 | 新增恢复 | 丢失 |
|---|---|---|---|---|---|
| checker16 | 4/13 | 10/13 | 43.26 → 31.59 | jpeg_q50, jpeg_q70, scale_0.5, scale_0.75, scale_1.25, jpeg80+rot90+bright0.9 | — |
| stripe4 | 7/13 | 11/13 | 45.19 → 31.06 | jpeg_q50, jpeg_q70, scale_1.25, jpeg80+rot90+bright0.9 | — |
| photo_like | 9/13 | 9/13 | 38.15 → 36.54 | — | — |
| near_white | 11/13 | 11/13 | 42.35 → 32.03 | — | — |

## 结论与取舍

- 收益集中在饱和极端纹理：16px 对齐棋盘格 4→10/13（JPEG q50/q70/q90、亮度、缩放多项恢复），高频条纹 7→11/13。
- 平滑/普通照片样本（photo_like、near_white）无净增益：它们失败的主因不是块饱和（下采样衰减、+20% 高光截断），需另议。
- 代价：饱和瓦片向 128 收缩导致对比度下降，极端纹理 PSNR 从 43..45dB 降至约 32..33dB，photo_like 约 37dB；因此默认关闭，仅在极端纹理或需要高重编码/缩放鲁棒性时开启。
- 提取端不需要该开关；开启前已生成的图仍按原逻辑提取。
