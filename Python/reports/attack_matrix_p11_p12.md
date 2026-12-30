# P11/P12 提取增强与数值内核/多层能力留档

- 评测脚本：`scripts/eval_attack_matrix.py --quick --samples photo_like,checker16 --json reports/attack_matrix_p11_p12.json`。
- 样本：`photo_like`、`checker16`（600×600），载荷 `QcoreScanKit-攻击矩阵-2026`，嵌入选项 `visibility_optimized=True`。
- 攻击：`--quick` 13 项（JPEG q50/70/90、亮度 ±20%、缩放 0.5/0.75/1.25、四分旋转、两项复合）。
- 同口径从既有 `baseline` / `p4_python` JSON 提取相同 13 项结果对比。

| 样本 | 基线 | P4 提取优化 | P11/P12 当前 | 相对 P4 新增恢复 |
|---|---|---|---|---|
| photo_like | 5/13 | 8/13 | 8/13 | — |
| checker16 | 2/13 | 4/13 | 5/13 | `jpeg80+rot90+bright0.9` |

汇总（13 项攻击平均）：`photo_like` 8/13，`checker16` 5/13；总成功率相对基线由 7/26 提升至 13/26。

## P11/P12 交付要点

- **P11 提取增强**：提取结果缓存（同图像哈希复用）、顶层 `geometry_search=True` 小角度旋转与无原图裁剪/留白/旋转感知兜底、低质量 JPEG 自适应阈值细化；对应测试 `tests/test_p11_extract_enhancements.py`。
- **P12 缩放与多层**：盲水印缩放搜索追加替代滤波器（含 0.5× 候选）；Python `WatermarkLayer` / `embed_layers` / `extract_layers` 与 iOS 同名 API `QCWatermarkLayer` / `QCWatermarkEmbedLayers` / `QCWatermarkExtractLayers` 对齐；对应测试 `tests/test_p12_scale_and_layers.py` 及跨端 parity 新增 P13 多层/几何搜索检查。
- **数值内核差分门禁**：`scripts/verify_numeric_kernel_parity.py` 现同时对照 NumPy 默认实现、ObjC 共享内核与 Python `_numeric_c` 扩展；264 组 4×4 矩阵上 SVD U/σ/V 与奇异值逐位一致，DCT 最大绝对差 5.684e-14（浮点求和顺序差异，门限 1e-9）。
- **默认位流不变**：P11/P12 全部为提取端/可选入口增强；未启用新开关时嵌入位流与旧版逐字节一致（黄金样本门禁保持全绿）。
