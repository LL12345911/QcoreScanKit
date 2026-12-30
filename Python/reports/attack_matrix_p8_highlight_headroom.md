# P8 高光余量软拐点（highlight_headroom）攻击矩阵对比

选项：`frame_ecc=True`（基线）对比再加入 `highlight_headroom=True`（默认 off）。
阈值 200、斜率 0.10：通道值 >200 映射为 200+(v−200)×0.10（最大约 205.5），在 8×8 瓦片嵌入前执行。

| 样本 | 配置 | PSNR(dB) | jpeg_q70 | jpeg_q90 | bright_+20% | bright_-20% | jpeg70+bright1.1 |
|---|---|---|---|---|---|---|---|
| near_white | baseline(vis+ecc) | 42.35 | ✓ | ✓ | ✗ | ✓ | ✗ |
| near_white | +highlight_headroom | 14.74 | ✓ | ✓ | ✓ | ✓ | ✗ |
| photo_like | baseline(vis+ecc) | 38.15 | ✓ | ✓ | ✗ | ✗ | ✗ |
| photo_like | +highlight_headroom | 27.82 | ✓ | ✓ | ✓ | ✗ | ✗ |
| smooth | baseline(vis+ecc) | 41.98 | ✓ | ✓ | ✓ | ✓ | ✗ |
| smooth | +highlight_headroom | 25.68 | ✓ | ✓ | ✓ | ✓ | ✗ |

合计通过：基线 9/15 → 高光余量 11/15。

结论：高光余量改善高亮区域在提亮/JPEG 后仍可提取，但会明显压缩 >200 的高光动态范围（PSNR/观感代价高），因此默认 off，仅在需要抗提亮裁剪的高亮素材上显式开启。
