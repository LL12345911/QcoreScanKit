# Third-Party Notices

QcoreScanKit 自身以 MIT License 发布（见 `LICENSE`）。以下第三方项目的部分实现思路或代码已被移植/改写进本仓库，按其原许可证保留归属与声明。

## ZXing (Apache-2.0)

- 项目：ZXing（"Zebra Crossing"）条码处理库
- 源码参考：`/Users/mars/Desktop/zxing-master`（本地整理版本，上游 https://github.com/zxing/zxing）
- 许可证：Apache License 2.0，完整文本见 `LICENSES/Apache-2.0.txt`
- 接入位置与对应文件：
  - `QcoreScanKit/Classes/Core/Decoder/QCBitstream.h`
    - 参考 `core/src/main/java/com/google/zxing/common/CharacterSetECI.java`：ECI 0–170 到 IANA 字符集映射表
    - 参考 `core/src/main/java/com/google/zxing/common/StringUtils.java`：`guessCharset` 的 UTF-8 / Shift_JIS / ISO-8859-1 统计启发式
  - `QcoreScanKit/Classes/Core/TwoD/QCDMZXDetector.{h,m}`
    - 参考 `core/src/main/java/com/google/zxing/common/detector/WhiteRectangleDetector.java`：白色矩形边界定位
    - 参考 `core/src/main/java/com/google/zxing/datamatrix/detector/Detector.java`：L 形实边检测、右上角修正、模块中心校正与行列数估算
    - 二值化采用 `HybridBinarizer` 的 8×8 分块阈值思路（简化为局部均值实现）
- 修改说明：上述实现已用 Objective-C / C 重写并适配 QcoreScanKit 的数据结构与超时、去重策略；未直接引入 ZXing Java 运行时。

详细接入范围与兼容性说明见 `ZXING_INTEGRATION.md`。
