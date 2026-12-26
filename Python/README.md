# QcoreScanKit 图片水印 Python 版（qcore_watermark）

与 iOS `QcoreScanKit` 的 `QCWatermark` / `QCBlindWatermark` / `QCBlindWatermarkAttack` / `QCBlindWatermarkRecovery` 对应的跨平台 Python 实现。  
所有帧格式、GF(256) Reed-Solomon、盲水印（Haar DWT + 4×4 DCT + SVD 量化）、DCT 中频水印、载荷裁剪规则、容量公式均与 iOS 端保持一致，支持：

- iOS 生成 → Python 提取
- Python 生成 → iOS 提取
- 固定帧（256/512 bit）、核心重复帧（2040 bit）、扩展自由水印帧（version 3/4/5）
- 标准 DCT 中频水印（legacy / 512-bit）
- 攻击模拟与几何恢复（裁剪、缩放、亮度、遮挡、椒盐、旋转、截屏留白等）
- 确定性载体渲染：Python `_carrier.py` 与 iOS `QCCarrierRender.h` 使用同一套整数定点 + 4×4 子采样算法，三种载体像素逐字节一致

## 环境要求

- Python 3.8+
- 依赖：`numpy>=1.22`、`Pillow>=9.0`

```bash
# 在仓库的 Python 目录执行
cd Python
pip install -e .
# 如仅使用源码，也可直接运行（不安装）
python3 -m qcore_watermark --help
```

安装后会提供命令行入口 `qcore-watermark`。

## 快速开始

### 1. 高层水印（推荐）

```python
from qcore_watermark import (
    create_carrier_image, extract, WatermarkOptions,
    extended_max_payload_bytes, recommended_payload_capacity,
)

# 默认 DCT 水印（算法 0）
img = create_carrier_image("hello-qcore", 600, 600)
img.save("watermarked.png")
print(extract("watermarked.png").text)  # hello-qcore

# 盲水印/核心帧/扩展帧自动选择（算法 1）
opts = WatermarkOptions(algorithm=1)
img2 = create_carrier_image("需要写入的较长载荷...", 800, 800, opts)
img2.save("watermarked_blind.png")
print(extract("watermarked_blind.png").text)

# 容量查询（与 iOS 完全一致）
print(extended_max_payload_bytes(1200, 1200))       # 2421
print(recommended_payload_capacity(600, 600))       # 120
```

元数据自动裁剪（与 `QCWatermarkCompactPayloadDataFittingCapacity` 一致）：

```python
from qcore_watermark import watermark

meta = {
    "traceId": "trace-001",
    "uploadTime": "2026-12-26T12:34:56+08:00",
    "app": "QcoreScanKitDemo",
    "companyCode": "C001",
    "companyId": "1001",
    "userId": "user-001",
    "realName": "张三",
    "extra": "x" * 100,
}
data, truncated = watermark.compact_payload_data_fitting_capacity(meta, 120)
```

### 2. 底层抗攻击盲水印

```python
from qcore_watermark import blind

img = blind.create_carrier_image("BT-123456", 600, 600)
img.save("blind.png")

res = blind.extract("blind.png")
print(res.text, res.confidence)

# 自由水印：任意文本 / 任意水印图片
carrier = blind.create_blank_carrier_image(600, 600)
marked = blind.embed_raw_string(carrier, "free-watermark-ABC")
bits = blind.raw_string_bit_count("free-watermark-ABC")
print(blind.extract_raw_result(marked, bits).text)

# 提取水印图片（4x3 个比特）
wm_img = blind.extract_watermark_image(marked, 4, 3)
wm_img.save("wm_bits.png")
```

`BlindWatermarkOptions` 字段与 `QCBlindWatermarkOptions` 一一对应：

| Python | iOS | 默认值 |
| --- | --- | --- |
| `d1` | `d1` | `36.0` |
| `d2` | `d2` | `20.0` |
| `password_image` | `passwordImage` | `1` |
| `password_watermark` | `passwordWatermark` | `1` |
| `fast_mode` | `fastMode` | `False` |
| `luma_only` | `lumaOnly` | `False` |
| `adaptive_strength` | `adaptiveStrength` | `False` |

### 3. 攻击模拟

```python
from qcore_watermark import attack

crop = attack.crop("blind.png", (0.1, 0.1, 0.8, 0.8), 1.0)
resized = attack.resize("blind.png", 480, 480)
rotated = attack.rotate("blind.png", 90)
shot = attack.cut_screenshot("blind.png", (0.1, 0.1, 0.8, 0.8), 0.6)
```

支持：`crop`、`crop_pixels`、`resize`、`bright`、`shelter`、`salt_pepper`、`rotate`、`cut_height`、`cut_width`、`cut_screenshot`、`pad_to_size`、`tile_to_size`。

### 4. 几何恢复

```python
from qcore_watermark import attack, recovery, watermark

original = watermark.create_carrier_image("CROP-" + "Q" * 70, 600, 600,
                                          watermark.WatermarkOptions(algorithm=1))
template = attack.crop(original, (0.12, 0.10, 0.72, 0.76), 0.9)
match = recovery.estimate_crop_parameters(original, template)
result = recovery.extract_crop_template(template, match.crop_rect, match.original_size)
print(result.text)

rotated = attack.rotate(original, 10)  # 与 iOS 一致：粗扫网格为 5°
restored, angle = recovery.recover_rotation_auto(rotated, (600, 600))
print(angle, watermark.extract(restored).text)

shot = attack.cut_screenshot(original, (0.1, 0.1, 0.8, 0.8), 0.6)
print(recovery.extract_crop_auto(shot).text)

# 无原图纯裁剪：8×8 相位未对齐、原图宽高不超过裁剪图 2 倍
original8 = watermark.create_carrier_image("CROPAUTO-" + "K" * 56, 800, 800,
                                           watermark.WatermarkOptions(algorithm=1))
cropped = original8.crop((17, 16, 657, 656))
print(recovery.extract_crop_auto(cropped).text)
# 裁剪后叠加 90° 无损旋转时使用 rotation-aware 入口
print(recovery.extract_crop_auto_rotation_aware(attack.rotate(cropped, 90)).text)
```

恢复接口：`estimate_crop_parameters`、`recover_crop`、`extract_crop_template`、`recover_perspective`、`recover_rotation`、`recover_rotation_auto`、`recover_perspective_auto`、`extract_crop_auto`、`extract_crop_auto_with_timeout`、`extract_crop_auto_rotation_aware`、`extract_crop_auto_rotation_aware_with_timeout`。

`extract_crop_auto*` 与 iOS 流程一致：

1. 原图直接提取；
2. 白边/黑边留白、截屏边框或透视边框自动恢复（`recover_perspective_auto`，并在内容尺寸与画布尺寸不一致时回退内容尺寸恢复）；
3. 无边框纯裁剪核心重复帧搜索：64 种 8×8 分块相位、4 个旋转方向（`rotation_aware` 时）、原图宽高 1.5×~2.0× 范围、32 bit 核心帧头部快速预筛 + 2040 bit 软投票 + RS 解码；
4. 兼容扩展：常见缩放比例候选恢复；
5. 支持超时中止，超时抛出恢复错误码 7，普通/旋转入口错误文案与 iOS 一致。

> 说明：与 iOS 原版一致，`recover_rotation_auto` 采用 90° 快速通道 + 5° 粗扫 + 1°/0.25° 细化；因此 5° 整数倍角度可稳定自动命中（如 5°、10°），任意非 5° 倍数角度（如 12°）与 iOS 原版行为相同，需先用 `recover_rotation` 传入估计角度。

### 5. 图片/文件辅助函数

```python
from qcore_watermark import blind

img = blind.create_image_with_contents_of_file("input.png")
data = blind.encode_image_data(img, "public.png", 1.0)
blind.write_image_to_file(img, "out.jpg", 0.88)
```

## 命令行（CLI）用法

```bash
# 1) 高层生成 / 提取
python3 -m qcore_watermark generate "hello-qcore" -o out.png --size 600x600
python3 -m qcore_watermark extract out.png --json

# 盲水印算法（自动选择固定帧/核心帧/扩展帧）
python3 -m qcore_watermark generate "$(python3 -c 'print("REC-"+"K"*70)')" \
    -o core.png --size 600x600 --algorithm blind
python3 -m qcore_watermark extract core.png

# 2) 底层盲水印
python3 -m qcore_watermark blind-generate "BT-123456" -o blind.png --size 600x600
python3 -m qcore_watermark blind-extract blind.png --json

# 自由水印文本 / 图片
python3 -m qcore_watermark blind-embed-raw carrier.png -o marked.png --text "raw-text"
python3 -m qcore_watermark blind-extract-raw marked.png --bits 64 --json

# 3) 容量
python3 -m qcore_watermark capacity --size 1200x1200

# 4) 攻击模拟
python3 -m qcore_watermark attack blind.png -o rotated.png --kind rotate --angle 90
python3 -m qcore_watermark attack blind.png -o cropped.png --kind crop --rect 0.1,0.1,0.8,0.8

# 5) 几何恢复
python3 -m qcore_watermark recover rotation-auto rotated.png \
    --output-size 600x600 --output restored.png
python3 -m qcore_watermark recover crop-auto cropped.png --json
python3 -m qcore_watermark recover estimate-crop original.png --template cropped.png
```

## 与 iOS 端一致性说明

1. **帧格式一致**  
   - 固定帧：magic `0x51 0x57`，legacy version 1（32 字节 / 256 bit，最多 26 字节载荷），version 2（64 字节 / 512 bit，最多 58 字节载荷），CRC16-CCITT。  
   - 核心重复帧：version 6，127 字节数据 + 128 字节 RS 校验，共 2040 bit，最多 120 字节载荷。  
   - 扩展自由水印帧：version 3（legacy）、version 4（顺序交织）、version 5（交织 + 可变 parity 32..128）。  
   - 标准 DCT 水印：legacy 256-bit / 512-bit 两套帧位，中频系数差分嵌入。

2. **Reed-Solomon 一致**  
   GF(256) 本原多项式 `0x11D`，支持 2..128 校验字节；Berlekamp-Massey + Chien + Vandermonde 解码，与 `QCWatermarkReedSolomon.h` 完全对应。

3. **容量与裁剪规则一致**  
   `extended_max_payload_bytes`、`recommended_payload_capacity`、`compact_payload_data_fitting_capacity` 在多个尺寸（300×300 ～ 5000×5000）与 iOS 端输出逐字节一致。

4. **双向兼容已验证**  
   - iOS 生成的标准 DCT / 盲水印固定帧 / 核心帧 / 扩展帧图片，Python 均可提取。  
   - Python 生成的标准 DCT / 盲水印固定帧 / 核心帧 / 扩展帧图片（含中文紧凑 JSON、JPEG 载体），iOS `QCWatermarkExtract` / `QCBlindWatermarkExtract` 均可提取。

5. **行为边界一致**  
   - 底层 `blind.extract` 与原版一致，不处理旋转；需要旋转自动处理请使用高层 `watermark.extract`。  
   - 固定帧盲水印对亮度攻击的容差与原版一致（例如 1.01 / 0.95 可解，1.1 超过固定帧容差）。  
   - 错误码与错误域与头文件一致：`com.qcore.watermark.error`、`com.qcore.blindwatermark.error`、`com.qcore.blindwatermark.attack.error`、`com.qcore.blindwatermark.recovery.error`。

## 运行自测

```bash
cd Python
python3 -m unittest tests.test_watermark -v
```

当前 21 项自测覆盖：DCT legacy/512-bit/JPEG/旋转/缩放、盲水印固定帧与攻击、自由水印文本与图片、核心重复帧、扩展帧、紧凑 JSON 裁剪、容量、裁剪恢复、旋转自动恢复、截屏留白恢复、无原图纯裁剪（64 相位、旋转感知、2.0× 搜索范围）、白/黑边自动恢复、超时错误码、固定帧直接提取、确定性载体像素哈希基线、错误参数校验。

## 目录结构

```text
Python/
├── qcore_watermark/
│   ├── __init__.py            # 统一导出
│   ├── __main__.py            # python -m qcore_watermark 入口
│   ├── errors.py              # 错误码、错误域与结果/选项数据类
│   ├── _numeric.py            # DCT8 / DCT4 / Haar / 4x4 SVD / 双线性采样等数值内核
│   ├── _image.py              # 图片编解码与 RGBA 读取
│   ├── _carrier.py            # 与 iOS QCCarrierRender.h 逐字节一致的确定性载体渲染
│   ├── reed_solomon.py        # GF(256) RS 编解码
│   ├── blind.py               # 抗攻击盲水印（固定/核心/扩展/自由水印）
│   ├── watermark.py           # 高层水印 API（DCT + 自动回退）
│   ├── attack.py              # 攻击模拟
│   ├── recovery.py            # 裁剪/透视/旋转自动恢复
│   └── cli.py                 # 命令行实现
├── tests/
│   └── test_watermark.py      # 自测
├── tools/
│   └── ios_watermark_harness.m # macOS 跨端验证 Objective-C 驱动
├── scripts/
│   └── verify_ios_parity.py   # iOS ↔ Python 跨端一致性验证脚本
├── pyproject.toml
└── README.md
```