# QcoreScanKit 测试图片集

本目录按码制/用途分类整理，共 **174 张**图片：

| 目录 | 数量 | 说明 |
| --- | --- | --- |
| `QR/` | 53 | 二维码测试图（含 52 张自动生成图与 1 张真实相册实拍图），附 `manifest.json` |
| `OneD/` | 32 | 一维码测试图（含基础与鲁棒性样本），附 `manifest.json`，见 `OneD/README.md` |
| `TwoD/` | 24 | PDF417 / Data Matrix / Aztec 测试图，附 `manifest.json`，见 `TwoD/README.md` |
| `MaxiCode/` | 5 | MaxiCode Mode 2 / 3 / 4 / 5 与 180° 旋转测试图 |
| `Watermark/` | 60 | 水印测试图，附 `manifest.json` 与 `CATALOG.md` |
| `Watermark/Carrier/` | 2 | 水印算法合成载体图（PNG / JPEG 质量 80） |
| `Watermark/Photos/` | 53 | 实拍照片水印载体样本（原 `testImage_water`） |
| `Watermark/QR/` | 5 | 二维码截图水印压力样本（原 `testImage_water`） |

根目录其余文件：

| 文件 | 说明 |
| --- | --- |
| `CATALOG.md` | QR / OneD / TwoD / MaxiCode / 水印码总览；水印样本明细见 `Watermark/CATALOG.md` |
| `REPORT.md` | QR 测试结论、逐图矩阵与代码审查记录 |
| `test-results.json` | 最近一次 QR 全量能力矩阵结果 |
| `ROBUSTNESS_ONED_TWOD.md` | OneD / TwoD 鲁棒性测试样本、码值与校验报告 |

## 使用方式

1. 用 `QCQRDecodeFile` / `QCQRDecodeAllData` / `QCQRDecode` 加载 `QR/` 图片，设置 `QCQROptions.effort` 为 `QR/manifest.json` 中 `recommended_efforts` 推荐的档位。
2. 正样本应解码出 `expected` 中的全部文本（顺序不限）；`expect_no_decode=true` 的负样本应返回空结果。
3. `pure_barcode=true` 时需设置 `opts.pureBarcode = YES`。
4. 水印样本按 `Watermark/manifest.json` 中的 `category` 区分 `carrier` / `photo` / `qr_screenshot`；`file` 为相对 `Watermark/` 的路径。

## 重新整理分类与合并水印样本

`Scripts/organize_test_images.py` 可重复执行：会把根目录 QR、MaxiCode、水印载体归入对应目录，把 `testImage_water` 合并到 `Watermark/Photos` 与 `Watermark/QR`，并重新生成 `Watermark/manifest.json` 与 `Watermark/CATALOG.md`。

```bash
cd /Users/mars/Desktop/CarolApp/General-Library/QcoreScanKit
python3 Scripts/organize_test_images.py --dry-run   # 预演
python3 Scripts/organize_test_images.py             # 执行（幂等）
```

## 重新生成与验证

```bash
cd /Users/mars/Desktop/CarolApp/General-Library/QcoreScanKit
xcodebuild -project QcoreScanKit.xcodeproj -scheme QCore -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath /tmp/qcore-build build
# QR：编译命令见 Scripts/generate_test_images.m 与 Scripts/run_test_images.m 头部注释
/tmp/generate_test_images TestImages/QR
/tmp/run_test_images TestImages/QR > /tmp/qcore_testimages_result.json

# OneD / TwoD：编译命令见对应脚本头部注释
/tmp/run_oned_test_images TestImages/OneD
/tmp/run_twod_test_images TestImages/TwoD

# 水印全量样本（载体图 + 实拍照片 + 二维码截图）
clang -fobjc-arc -fmodules -isysroot "$(xcrun --show-sdk-path)" \
  -I QcoreScanKit/Classes/Core/Watermark -I QcoreScanKit/Classes/Core/Public \
  -framework Foundation -framework CoreGraphics -framework ImageIO -framework Accelerate \
  /tmp/qcore-build/Build/Products/Debug/libQCore.a -lz \
  -o /tmp/run_watermark_test_images Scripts/run_watermark_test_images.m
/tmp/run_watermark_test_images TestImages/Watermark > /tmp/qcore_watermark_result.json
```

### 水印校验脚本参数与可视化输出

```bash
# 用法：run_watermark_test_images [Watermark目录] [输出目录]
/tmp/run_watermark_test_images                         # 默认 TestImages/Watermark，输出到 TestImages/Watermark/out
/tmp/run_watermark_test_images TestImages/Watermark    # 同上
/tmp/run_watermark_test_images TestImages/Watermark /tmp/watermark-out  # 自定义输出目录
/tmp/run_watermark_test_images --help
```

默认会在 `TestImages/Watermark/out/`（已加入 `.gitignore`）生成：

- `out/Carrier|Photos|QR/<文件名>_watermarked.png`：嵌入水印后的原尺寸无损 PNG，可直接与源图对比观感；
- `out/Carrier|Photos|QR/<文件名>_diff_x20.png`：原图与水印图的亮度差异放大 20 倍灰度图，便于定位水印改动区域与块状痕迹；
- `out/Carrier|Photos|QR/<文件名>_skipped_original.png`：容量不足被跳过或嵌入失败时输出的原图，便于核对未加水印的样本；
- `out/result.json`：完整校验结果（与 stdout 输出的 JSON 相同，包含每张图的载荷、容量、PSNR、平滑区偏移/局部 PSNR/最大亮度误差/块边界接缝、`smooth_quality_ok`、提取结果及 `outputs` 相对路径；summary 同时给出 `smooth_quality_pass/total` 与各项平滑指标最差值）。

`result.json` 中每条记录的 `outputs.watermarked`、`outputs.diff_x20` 或 `outputs.original` 均相对于输出目录（默认 `TestImages/Watermark/out/`），可直接按路径打开查看。

水印脚本的必过检查包括：清单尺寸与实际图片一致、图片成功嵌入、PSNR ≥ 35 dB、照片/载体图直接提取与 JPEG（质量 0.85）提取成功。二维码截图属于高频率压力样本，直接/JPEG/HEIC 提取结果仅记录不阻塞；HEIC 重编码在完整 JSON 载荷下作为信息项记录。任一必过检查失败时脚本以非 0 退出，并在输出 JSON 的 `items` 中保留逐图错误与画质指标。