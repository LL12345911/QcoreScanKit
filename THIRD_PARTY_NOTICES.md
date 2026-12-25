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

## blind_watermark (MIT)

- 项目：blind_watermark（基于 DWT + DCT + SVD 的频域盲水印库）
- 源码参考：`/Users/mars/Desktop/blind_watermark-master`（本地整理版本，上游 https://github.com/guofei9987/blind_watermark）
- 许可证：MIT License，Copyright (c) 2019 郭飞，完整文本见 `LICENSES/blind-watermark-MIT.txt`
- 接入位置与对应文件：
  - `QcoreScanKit/Classes/Core/Watermark/QCBlindWatermark.{h,m}`
    - 参考 `blind_watermark/bwm_core.py`：YUV 三通道转换、Haar DWT 近似子带、4×4 分块 DCT、密码置乱、SVD 奇异值量化嵌入与提取多块投票
    - 参考 `blind_watermark/blind_watermark.py`：水印嵌入/提取入口与字符串/比特载荷组织方式
    - 结合 QcoreScanKit 现有 256-bit 兼容帧 / 512-bit 扩容帧与 CRC16-CCITT 校验，提供 58 字节容量及独立页面选择入口
- 修改说明：上述算法已使用 Objective-C / C 原生重写（无 Python、NumPy、OpenCV、PyWavelets 运行时依赖），加密置乱采用确定性 PRNG 并增加图像密码到块序号-比特下标的映射；水印帧格式与既有 `QCWatermark` 保持一致，以便统一提取与容量兼容。`recover.py` 的裁剪模板匹配与 `att.py` 的攻击脚本未直接移植。

详细接入范围与兼容性说明见 `BLIND_WATERMARK_INTEGRATION.md`。
