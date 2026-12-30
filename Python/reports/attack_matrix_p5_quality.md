# P5 嵌入画质开关评测留档（默认 off，双端同批）

两个新增开关，关闭时位流与旧版逐字节一致（已对 HEAD 基线校验：DCT 默认 / 盲水印默认 / 盲水印 visibility_optimized 三组 257×193 输出全等）。

## 1. adaptiveStrength / adaptive_strength（标准 DCT 自适应强度）

- 规则：按 8×8 亮度块 2×2 内高频纹理度量，将差分强度从 base 提升到 base..min(1.5·base, 34/28 映射)，平滑区不降低；仅改幅度不改符号，提取端符号判决零改动。
- 归约顺序双端严格一致（br/bc 行优先链加），开启态载体像素逐字节一致（parity 已固化）。
- 实测（5 样本 × JPEG q40/50/60/70，600×600）：提取成功 8/20 → 9/20；photo_like PSNR 34.48 → 33.72（纹理区 stronger 嵌入的预期代价）。
- 适用：纹理丰富照片 + 有损重编码链路；平滑文档类无收益。

## 2. textureVisibility / texture_visibility（盲水印纹理区可见性优化）

- 规则：visibility_optimized 的安全边界量化从平滑块（detail<4，margin 0.08）扩展到纹理块（detail≥4，margin 0.15，边界 0.35/0.65）。
- 实测 PSNR（600×600，visibility_optimized=True 基础上）：
  - photo_like 38.25 → 39.89（+1.64dB）
  - stripe2 46.75 → 47.91（+1.16dB）
  - smooth / near_white / checker16 不变（纹理块少或已居中）
- 代价：0.35/0.65 的噪声容限低于居中量化 0.25/0.75。photo_like quick 攻击矩阵 8/13 → 5/13（JPEG q50、复合攻击退化）。
  曾试验 margin 0.18/0.20/0.22/0.25：0.25 等价"仅跳过已达标块的多余移动"，鲁棒性基本持平但 PSNR 收益≈0；
  0.15 为画质收益最大的档位。结论：画质优先场景开启，鲁棒性优先保持关闭。
- 开启态双端像素最大差 13（≤16 float32 舍入容差），双向提取一致（parity 已固化）。

## 门禁

- off 态：与 HEAD 逐字节一致；golden/parity 既有项全过。
- on 态：parity check_p5_on_state（DCT 逐字节 + 盲水印 ≤16 + 双向提取）。
- 提取端零改动：v1..v6 旧图提取不受影响（开关仅作用嵌入）。