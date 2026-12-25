# ZXing 优点与算法整合说明

本仓库整理了本地 `zxing-master` 源码的核心能力，按“只增强、不回退”的原则接入 QcoreScanKit。所有接入点都避开 QR / OneD 现有热路径，只有显式命中对应场景才执行。

## 1. 接入总览

| ZXing 模块 / 算法 | QcoreScanKit 接入位置 | 作用 | 是否改变现有链路 |
| --- | --- | --- | --- |
| `common/CharacterSetECI.java` | `Core/Decoder/QCBitstream.h` | 补全 QR Byte 段 ECI 0–170 字符集映射 | 仅影响带 ECI 的 Byte 段；无 ECI 保持 UTF-8 优先 |
| `common/StringUtils.java` `guessCharset` | `Core/Decoder/QCBitstream.h` | 无 ECI 非 UTF-8 字节在 Shift_JIS / ISO-8859-1 之间选择 | 替换原先“非 UTF-8 直接 Latin-1”的粗粒度策略，UTF-8 优先不变 |
| `common/detector/WhiteRectangleDetector.java` | `TwoD/QCDMZXDetector.{h,m}` | 在灰度图中定位条码外接白色矩形 | 仅 TwoD 的 Data Matrix 兜底调用 |
| `datamatrix/detector/Detector.java` | `TwoD/QCDMZXDetector.{h,m}` | 判定 Data Matrix 实边、修正角点、估算模块行列数 | 仅 TwoD 的 Data Matrix 兜底调用 |
| `HybridBinarizer` 分块阈值思路 | `TwoD/QCDMZXDetector.m` | 为检测器生成局部自适应二值图，抵抗阴影/光照梯度 | 仅用于检测器内部，不替换 QR / OneD 二值化 |

## 2. QR 位流：ECI 字符集与编码猜测

原实现只支持 ECI 26（UTF-8）、ECI 20（Shift-JIS），其余 ECI 一律退化为 Latin-1。接入 ZXing 后：

- **ECI 映射表**：覆盖 CP437、ISO-8859-1/2/3/4/5/6/7/8/9/10/11/13/14/15/16、Shift_JIS、windows-1250/1251/1252/1256、UTF-16BE、UTF-8、US-ASCII、Big5、GB18030、EUC-KR。
- **严格字符集解码**：对已知 ECI 优先用 Foundation 的 IANA 字符集转换得到正确 UTF-8 文本；若字节不符合该字符集，则沿用旧策略回退（合法 UTF-8 优先，其次 Latin-1），保证历史码值不会被判失败。
- **无 ECI 猜测**：保留“合法 UTF-8 优先”；对非 UTF-8 字节，移植 ZXing `guessCharset` 的字节统计启发式：
  - 先判断是否可能为合法 UTF-8；
  - 再判断 Shift_JIS 双字节分布与 ISO-8859-1 控制字符比例；
  - 在 Shift_JIS 与 ISO-8859-1 之间选择，Shift_JIS 仍走内置映射表。
- **UTF-16 BOM**：无 ECI 但存在 `FE FF` / `FF FE` BOM 时按 UTF-16BE/LE 解码。

覆盖测试（`Tests/QCDecoderTests.m`）：`testECIISO88591`、`testECIWindows1252`、`testECIGB18030`、`testECIBig5`、`testECIUTF16BE`、`testECICP437`、`testNoECILatin1Heuristic`、`testNoECIShiftJISHeuristic`。

## 3. TwoD：Data Matrix 几何检测与透视校正兜底

`QC2D` 的底层解码仍由系统 Vision 完成。ZXing 更适合处理严重倾斜、梯形、桶形、阴影等几何退化场景，因此作为 **Vision 之后的二次兜底** 接入：

1. 灰度化原图，使用 8×8 分块局部阈值得到二值图；
2. `WhiteRectangleDetector` 从中心区域向外扩张，找到码区外接矩形的四个角点；
3. `DataMatrix Detector`：
   - 按四条边黑白跳变数选出 L 形实边；
   - `correctTopRight` 修正缺角；
   - `shiftToModuleCenter` 把角点移到外角模块中心；
   - 估算水平 / 垂直模块数并补偶数、限制在 8–144；
4. 用四组对应点求解 3×3 透视变换，把码区校正成带 4 模块白色静区的方形灰度图；
5. 把校正图交给 Vision 单独请求 Data Matrix；**只有 Vision 成功解码才接受结果**，并将 Vision 角点逆映射回原图坐标；
6. 与原结果按“码制 + 码值 + 空间位置”去重（相同码值但位置分开的多码会保留），再统一排序和截断。

触发条件严格受限，避免拖慢正常识别：

- 仅在启用 `QC2DBarcodeTypeDataMatrix` 时执行；
- Vision 首轮结果未达到 `maxResults` 才尝试；
- 设置了 `timeBudgetMs` 时只在剩余预算内执行；几何检测与校正完成后会重新扣除耗时，再决定是否发起兜底 Vision，预算耗尽直接跳过；
- 检测失败 / 尺寸非法时快速返回，不产生错误码覆盖；
- 该兜底位于 TwoD 独立 subspec，不进入 QR 与 OneD 识别热路径。

## 4. 评估后暂未接入的 ZXing 算法

| ZXing 能力 | 暂不接入原因 |
| --- | --- |
| Data Matrix 纯 Java 解码链（`BitMatrixParser` / `DataBlock` / `Decoder` / Reed-Solomon） | QcoreScanKit 已有 Data Matrix 生成器与 Vision 解码；再引入整套解码器会重复实现并扩大误识别面。当前先以“几何检测 + Vision 校验”获得鲁棒性收益，后续如有离线/无 Vision 场景再评估 |
| Aztec / PDF417 专用检测与解码 | Vision 当前对现有 24 张 TwoD 样本全部通过；优先保持轻量与稳定 |
| ZXing `ReedSolomonDecoder` 替换 QR 现有纠错 | QR 核心与 Go 版本保持 100% 算法对齐，不替换现有 RS 实现 |
| ZXing `GlobalHistogramBinarizer` | QR 现有二值化与 Go 版本对齐，替换可能影响既有样本结果与效率 |
| ZXing 多格式混合扫描 / 旋转暴力枚举 | 已有自己的检测管线与旋转策略，避免重复计算 |

## 5. 验证结果

| 验证项 | 结果 |
| --- | --- |
| `QCoreTests`（含新增 8 个 ECI 测试、2 个 Data Matrix 检测器测试） | **150 / 150 通过** |
| OneD TestImages | **32 / 32 通过** |
| TwoD TestImages | **24 / 24 通过** |
| Demo iOS Simulator 构建 | `BUILD SUCCEEDED`，0 warning |

## 6. 许可证

ZXing 以 Apache License 2.0 发布。移植部分保留来源注释，完整声明见 `THIRD_PARTY_NOTICES.md` 与 `LICENSES/Apache-2.0.txt`。
