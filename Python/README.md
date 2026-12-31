# QcoreScanKit Python 版（qcore_watermark）

与 iOS `QcoreScanKit` 对应的跨平台 Python 实现，覆盖图片水印与全码类条码编解码：
`QCWatermark` / `QCBlindWatermark` / `QCBlindWatermarkAttack` / `QCBlindWatermarkRecovery`，以及 QR、一维码（EAN-13/UPC-A/Code 128/Code 39/ITF/Codabar）、Data Matrix、PDF417、Aztec、MaxiCode 的生成与识别。  
所有帧格式、GF(256) Reed-Solomon、盲水印（Haar DWT + 4×4 DCT + SVD 量化）、DCT 中频水印、载荷裁剪规则、容量公式均与 iOS 端保持一致，支持：

- iOS 生成 → Python 提取
- Python 生成 → iOS 提取
- 固定帧（256/512 bit）、核心重复帧（2040 bit）、扩展自由水印帧（version 3/4/5）
- 标准 DCT 中频水印（legacy / 512-bit）
- 攻击模拟与几何恢复（裁剪、缩放、亮度、遮挡、椒盐、旋转、截屏留白等）
- 确定性载体渲染：Python `_carrier.py` 与 iOS `QCCarrierRender.h` 使用同一套整数定点 + 4×4 子采样算法，三种载体像素逐字节一致

## 环境要求

- Python 3.12（固定版本，`.python-version` 已声明）
- 依赖：`numpy>=1.22`、`Pillow>=9.0`、`PySide6-Essentials>=6.5`（PySide6/Qt 6 核心组件，跨平台图形界面内置文件/目录拖拽支持）、`opencv-python-headless>=4.8`（字幕移除 opencv 修复后端）
- **统一虚拟环境**：运行、测试、插件和打包全部共用 `Python/.venv`（Python 3.12，内含运行依赖与 PyInstaller），不再创建 `.venv-pyside` 或 `.package-venv-*`

```bash
# 在仓库的 Python 目录执行（首次创建统一环境）
cd Python
python3.12 -m venv .venv
.venv/bin/python -m pip install -e . -r packaging/requirements-build.txt
# 如仅使用源码，也可直接运行（不安装）
.venv/bin/python -m qcore_watermark --help
```

安装后会提供命令行入口 `qcore-toolkit` 与图形界面入口 `qcore-toolkit-gui`。

## 启动图形界面

### 1. Shell 脚本启动（macOS / Linux，推荐）

在 `Python` 目录执行，脚本会自动使用统一虚拟环境 `.venv`，并把参数原样传给 GUI：

```bash
cd Python
./run_gui.sh
./run_gui.sh --theme dark --tab generate
./run_gui.sh --tab extract --plugin-dir /path/to/my_plugins
```

### 2. 代码 / 模块启动

直接通过 Python 模块或安装后的入口命令启动（macOS / Linux 使用 `.venv/bin/python`，Windows 使用 `.venv\Scripts\python.exe`）：

```bash
# macOS / Linux
.venv/bin/python -m qcore_watermark.gui
.venv/bin/python -m qcore_watermark.gui --theme dark --tab extract
.venv/bin/qcore-toolkit-gui
.venv/bin/qcore-toolkit-gui --version

# Windows
.venv\Scripts\python.exe -m qcore_watermark.gui
.venv\Scripts\python.exe -m qcore_watermark.gui --theme dark --tab extract
.venv\Scripts\qcore-toolkit-gui.exe
```

也可以在代码中嵌入启动：

```python
from qcore_watermark.gui import main

raise SystemExit(main(["--theme", "dark", "--tab", "extract"]))
```

> 注意：请使用 `Python/.venv` 中的 Python 3.12；不要使用系统 `python3` 以免误用其他版本。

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

带进度与取消的提取（DCT → 盲水印固定帧 → 扩展帧，`fraction` 为 0..1；回调异常不影响结果）：

```python
from qcore_watermark import watermark

res = watermark.extract(
    "big.jpg",
    progress=lambda stage, frac: print(f"{frac:6.1%} {stage}"),
    cancel=lambda: stop_flag,        # 返回 True 时在下一阶段边界中止，返回 None
)
```

元数据自动裁剪（与 `QCWatermarkCompactPayloadDataFittingCapacity` 一致；始终输出合法 JSON，不再生成 `v1|...` 紧凑串）：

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

# 任意二进制数据 / 图片文件字节（非 UTF-8 也可）
payload = bytes([0xFF, 0x00, 0x81, 0x42, 0xFE, 0x7F])
fixed = blind.create_carrier_image_data(payload, 600, 600)
res = blind.extract(fixed)
assert res.payload_data == payload and res.text is None  # 非法 UTF-8 时 text 为 None

# 自由水印二进制（容量随载体分块数增长）
free = blind.embed_bytes(carrier, payload)
assert blind.extract_bytes(free, len(payload) * 8) == payload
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

恢复接口：`estimate_crop_parameters`、`recover_crop`、`extract_crop_template`、`recover_perspective`、`recover_rotation`、`recover_rotation_auto`、`recover_perspective_auto`、`extract_crop_auto`、`extract_crop_auto_with_timeout`、`extract_crop_auto_rotation_aware`、`extract_crop_auto_rotation_aware_with_timeout`、`estimate_rotation_from_border`、`estimate_geometry_auto`、`apply_geometry`、`extract_geo_auto_with_timeout`。

#### 缩放 + 旋转联合搜索（无原图）

图片被压缩软件缩放（如 0.75×、1.5×）、或带纯色填充角的小角度旋转（如 2°）、或两者叠加时，可直接估计几何参数并还原：

```python
from qcore_watermark import recovery

res = recovery.extract_geo_auto_with_timeout("resized.png", timeout_seconds=10)
print(res.text)

# 只需几何参数 / 想看还原后的图：
est = recovery.estimate_geometry_auto("resized.png", 10)
print(est.width, est.height, est.rotation_degrees, est.quarter_turns)
restored = recovery.apply_geometry("resized.png", est)
```

原理：先用紧邻中心的横带对（还原宽度, 90° 次数）做快速打分（宽度容差 −1..+2 像素，步长 3；常见宽度与常见比例优先），再对高分候选做全图验证；旋转角优先从纯色填充角的四条边界拟合（至少三条一致才采纳）。高分候选按**宽度升序**验证，因为放大整数倍的候选也会得高分，最小宽度才是真实原图。

适用范围（实测）：
- 256/512 固定帧（载荷 ≤ 58 字节）：纯缩放、填充角旋转、旋转 + 缩放、放大攻击、90° 整转 + 缩放均可恢复，典型 0.5–5 秒。
- 扩展帧（载荷 > 58 字节）：每比特仅 1 票，**任何重采样（缩放、小角度旋转）后都无法恢复**，即使精确还原尺寸也解不出；只有无损的 90° 整转可由 `extract()` 直接处理。需要抗缩放时请缩短载荷到 58 字节以内。
- 无填充角的小角度旋转（边角被裁掉、无纯色背景）不在支持范围内。
- 无水印图片会在超时附近返回错误码 7，默认超时 10 秒。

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

### 6. 条码识别（QR / 一维码 / 二维矩阵 / MaxiCode）

Python 解码器为纯 Python + NumPy 实现（不依赖 OpenCV、ZBar、ZXing 等第三方识别 SDK），算法与 iOS 端对齐，覆盖：

- **QR Code**：定位/对齐图案搜索、透视单应采样、反色、镜像、多码、反光分组擦除、RS 纠错、缺定位图案重建、远距离小码裁剪、强曲面 Coons/TPS 兜底与褶皱低阈值暗掩码恢复；
- **一维码**：EAN-13 / UPC-A（含 ISBN / ISSN / Add-on 2/5）、Code 128、Code 39、ITF-14 / ITF、Codabar，支持多角度旋转、倾斜、透视、曲面、模糊、阴影、遮挡、反色与多码；
- **TwoD**：Data Matrix（ECC 200）、PDF417、Aztec，支持旋转、透视、褶皱/桶形畸变与多码；
- **MaxiCode**：模式 2 / 3 / 4 / 5，支持 180° 旋转。

```python
from qcore_watermark.decoder import decode, DecodeOptions, decode_qr, decode_1d, decode_2d

# 默认 Balanced、单码；复杂图片可切换到 Deep 档并用 multi=True 收集全部结果
results = decode("TestImages/QR/16_curved_surface.png",
                 DecodeOptions(effort="deep", multi=True))
for item in results:
    print(item.symbology, item.text, item.version, item.ec_level, item.points)

# 只看某一类码制（symbologies 支持 qr / 1d / 2d / datamatrix / aztec / pdf417 / maxicode）
print([r.text for r in decode("TestImages/OneD/07_multi_ean13_code128.png",
                              DecodeOptions(multi=True), symbologies="1d")])
print([r.text for r in decode_2d("TestImages/TwoD/20_multi_pdf417_aztec.png",
                                 DecodeOptions(multi=True))])

# 也支持 PIL.Image 或 numpy 灰度数组作为输入
from PIL import Image
with Image.open("TestImages/QR/01_clean_v1_numeric.png") as img:
    print(decode_qr(img.convert("RGB"))[0].text)
```

`DecodeOptions` 字段：

| 字段 | 默认值 | 说明 |
| --- | --- | --- |
| `effort` | `"balanced"` | `fast` 快速 / `balanced` 默认 / `deep` 强恢复（曲面、褶皱、强反光、远距离小码等） |
| `multi` | `False` | `False` 只返回最可靠的一条；`True` 收集图片内全部条码并去重 |
| `max_results` | `0` | 多码模式最多返回数量，`0` 不限制 |
| `enabled_types` | `None` | 同 `symbologies` 的码制过滤列表；未知码制会抛出 `DecodeError` |
| `allow_inverted` | `True` | 允许反色码 |
| `try_mirrored` | `True` | 允许镜像码（QR、Data Matrix、Aztec）；`False` 时跳过镜像方向/变体 |
| `time_budget_ms` | `0` | 时间预算（毫秒，`0` 不限制；Aztec 主循环与兜底搜索按预算提前结束） |

`BarcodeResult` 主要字段：`text`、`symbology`、`raw_bytes`、`points`（左上/右上/右下/左下近似四角）、`orientation`、`is_mirrored`、`version`、`ec_level`、`mask`、`addon_text`、`corrections`、`extra`。

> 性能与误检保护：一维码扫描对整图随机噪声做横纵一致率预筛（避免在纯噪声上执行多角度匹配），并对 EAN/Code 128 强制校验尾部静区、多码聚合过滤 EAN 附加码区域反向匹配产生的虚假 Code 128/EAN-13；Aztec 支持 ECI/UTF-8（中文内容）、兜底前要求中心靶同时具备横纵明暗交替并支持时间预算提前结束；Data Matrix 边框阈值不少于 0.82（避免 QR 负样本误识别）；QR 保留正向手性标注并支持 `try_mirrored`，同时对花式预设（圆形码点/菱形码眼）放宽定位一致性初筛，最终仍由格式位与 RS 强校验。

全量样张回归（`TestImages`，Deep 档、多码模式）结果：QR 53/53、OneD 32/32、TwoD 24/24、MaxiCode 5/5 全部通过，包含曲面、褶皱、强反光、低对比噪声、远距离小码、多码与负样本；Python 单元测试 `tests/test_decoder.py` 覆盖公共 API、CLI 与“扫码识别”页主要流程及代表样张。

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

# 6) 条码识别（默认多码、Balanced 档；--effort deep 开启强恢复）
python3 -m qcore_watermark decode TestImages/QR/01_clean_v1_numeric.png
python3 -m qcore_watermark decode TestImages/QR/16_curved_surface.png --effort deep --json
python3 -m qcore_watermark decode TestImages/OneD/07_multi_ean13_code128.png --types 1d
python3 -m qcore_watermark decode TestImages/TwoD/20_multi_pdf417_aztec.png --types 2d --json
```

`decode` 子命令参数：`--effort fast|balanced|deep`、`--types qr,1d,2d,datamatrix,aztec,pdf417,maxicode`、`--single`（只返回一条，默认多码）、`--max-results N`、`--json`。识别到结果返回 0，无结果返回 1（`--json` 时仍输出 `{"success": false, "results": []}`）；`--types` 含未知码制返回 2 并输出错误，不再静默回退全部码制。

```bash
# 7) 纯文本零宽盲水印（U+2060 / U+FEFF，支持冗余副本）
python3 -m qcore_watermark text-embed original.txt "秘密载荷" -o out.txt --password pw --repeat 2
python3 -m qcore_watermark text-extract out.txt --password pw --json
python3 -m qcore_watermark text-remove out.txt -o cleaned.txt

# 8) 图片/视频硬字幕区域移除（ROI 掩码修复，默认纯 NumPy 后端）
python3 -m qcore_watermark subtitle-remove-image in.png -o out.png -r 40,60,140,36 --backend classical
python3 -m qcore_watermark subtitle-remove-video in.mp4 -o out.mp4 -r 20,20,100,40 --backend opencv --preset fast
# 视频可选外部检测命令（按帧采样 + 场景切换重检）：--detect-backend external --detect-command ... --sample-step auto
```

## 图形界面（跨平台 GUI）

提供基于 **PySide6（Qt 6）** 的桌面图形界面，所有耗时操作在 `QThread` 后台执行，带状态栏进度、取消按钮、明暗主题、统一字体/间距、非阻塞 toast 提示与运行日志。配置自动持久化（主题、窗口尺寸、最近目录、各页默认参数）。支持从 Finder / 资源管理器 / 文件管理器直接拖入图片与目录（多重拖入、含空格路径、`file://` URI）；滚动条槽位固定、图片预览框与结果明细区固定高度、页面参数区固定高度、路径校验提示常驻占位，切换结果/图片/模式时布局保持稳定不抖动；所有图片预览均支持点击（或聚焦后按 Enter / Space）打开大图查看器，查看器内用 ← / →（或 A / D、PageUp / PageDown）快速切换、Home / End 跳到首尾、T 键显示/隐藏底部缩略图、Esc 关闭；底部缩略图胶片条可点击跳转并跟随高亮当前图片，也可通过“隐藏缩略图/显示缩略图”按钮切换并持久化；查看器支持缩放查看：底部“− / ＋ / 适应 / 1:1”按钮、鼠标滚轮缩放、快捷键 + / - 缩放、0 适应窗口、1 按 100% 原尺寸显示，放大后可用滚动条或按住鼠标左键/中键拖拽平移查看细节（抓手光标反馈）；查看器支持点击“保存图片…”或按 S 把当前大图另存到本地（后缀一致时直接保留原始字节）；批量处理与接口批量提取任务运行期间，大图会实时同步新增结果，停留在末尾时自动跟随最新图片，查看较早图片时保持当前图片不跳动；查看器顶部工具栏支持选择“自适应（按屏幕）/ 900×640 / 1100×760 / 1360×900 / 1600×1000 / 自定义”，也可直接修改宽高或拖拽窗口边缘，窗口尺寸与缩略图显隐状态自动保存并在下次打开时恢复；批量处理与接口批量提取页切换大图时自动同步左侧结果选中项，只看成功/只看失败筛选后的可见结果即为切换列表；界面采用内置图标导航（未选中/选中双态图标，选中项使用蓝色渐变背景胶囊高亮）、卡片标题装饰条、空状态插画、顶部当前图片缩略图 chip（点击直达大图）；单选框/复选框/滑块全部使用高分辨率自绘图标与统一样式；所有表格列宽均可拖动表头分隔线自由调整；各页面按当前模式、来源、运行与结果状态联动，只显示当前可用控件，暂不可用的控件自动隐藏而非以灰色禁用态占位；预览图与查看器缩放结果使用 LRU 缓存（按路径+修改时间失效）并驻留缩略图，批量/接口结果画廊复用缓存列表避免重复遍历；提取/生成/攻击/恢复任务完成后自动滚动露出结果面板，后台消息队列单条异常不影响其他页签继续操作。

启动方式见上方「启动图形界面」；常用可选参数如下（Shell 脚本与 Python 模块启动均可透传）：

```bash
./run_gui.sh --theme dark --tab generate --plugin-dir /path/to/my_plugins
.venv/bin/python -m qcore_watermark.gui --theme dark --tab generate --plugin-dir /path/to/my_plugins
```

功能页一览：

| 页签 | 功能 |
| --- | --- |
| 生成水印 | 默认载体 / 已有图片载体；自动 / 标准 DCT / 抗攻击盲水印；强度滑块与输入框联动；新增高级开关（adaptiveStrength / textureVisibility / frameEcc / saturationHeadroom / highlightHeadroom / downscaleRobust）与“叠加双层（标准 DCT + 盲水印）”；实时 UTF-8 载荷字节数、容量与算法说明；参数即时校验（非法时内联提示并禁用主按钮）；从文本文件载入、示例 JSON、清空；输出覆盖确认与默认输出目录；结果卡片（耗时/算法/尺寸/载体）与复制摘要、打开文件/目录、Python/CLI 代码导出 |
| 码生成 | 二维码样式编辑器：8 套预设（经典/圆点/海洋蓝/日落橙/森林绿/紫罗兰/条码/午夜），码点与码眼形状、纯色/线性渐变与角度、自定义码眼配色、背景色、Logo 选择/形状/占比/圆角/留白/底色、静区边距、导出边长、容错等级/版本/掩码/自动提升容错；同时支持 EAN-13、UPC-A、Code 128、Code 39、ITF、Codabar、Data Matrix、PDF417（列数/纠错级别）、Aztec（Compact/纠错比例）、MaxiCode（模式 2/3/4/5、邮编/国家码/服务类别、六边形尺寸/静区）、水印码载体生成；实时预览（可点击查看大图）、结果摘要复制、保存 PNG、一键复制 Python 调用代码、参数内联校验，窄宽窗口与各码类型切换无布局溢出 |
| 扫码识别 | 选择或拖入图片识别 QR、一维码、Data Matrix、PDF417、Aztec 与 MaxiCode；支持“截图识别”直接框选屏幕区域截取并自动识别，以及“粘贴截图”识别剪贴板中的截图图片；识别强度 Fast/Balanced/Deep、码制范围（全部/QR/一维码/二维矩阵/MaxiCode）、多码开关并持久化；图片预览可点击看大图；结果区按“码制 + 版本/纠错/掩码 + 内容”展示并附耗时与码制统计；复制识别文本、复制/保存 JSON、清空；空结果、失败、任务运行中状态均有明确提示，窄宽窗口自动上下堆叠无横向溢出 |
| 提取水印 | 自动（DCT → 盲水印/扩展）、仅固定帧盲水印、仅标准 DCT（含四方向旋转回退）、多层提取（标准 DCT + 抗攻击盲水印）；支持几何搜索兜底（±5° 旋转/裁剪/留白/缩放）与置信图/篡改定位；图片路径校验与预览；可展开盲水印高级参数（d1/d2/passwordImage/passwordWatermark/fastMode/lumaOnly/adaptiveStrength/visibilityOptimized/textureVisibility/frameEcc/saturationHeadroom/highlightHeadroom/downscaleRobust）；内联错误与跳转恢复/攻击页；复制文本、复制结果 JSON、保存 JSON、清空 |
| 盲水印 / 自由水印 | 固定帧盲水印生成/提取（默认空白载体或已有图片；载荷支持 UTF-8 文本或任意二进制文件，最多 58 字节，开启 frameEcc 为 44 字节；提取二进制可保存 .bin）；自由水印支持原始字符串、0/1 比特流、整张灰度水印图片、任意二进制文件（按原始字节展开为比特）的嵌入与提取，自动回填提取 bitCount/宽高，并支持将提取的二进制数据保存到本地；**生成水印主页面**提供“水印载荷类型”下拉框（文本 / 水印图片 / 二进制文件）并实时显示自由水印比特容量；**提取水印主页面**提供“自由水印提取（水印图片 / 二进制文件）”区域，支持填写水印宽高或 bitCount、预览还原的水印图并保存图片/`.bin`；盲水印/自由水印页同步保留完整高级参数（visibilityOptimized / textureVisibility / frameEcc / saturationHeadroom / highlightHeadroom / downscaleRobust） |
| 文本水印 | 纯文本零宽字符（U+2060 / U+FEFF）盲水印嵌入与提取：支持密码、插入位置（末尾/开头/随机）、冗余副本（1–9 份，局部破坏后仍可恢复）、嵌入前清理旧标记；含水印文本框可直接编辑/粘贴/复制，结果面板展示载荷类型、字节数、帧版本与置信度 |
| 字幕移除 | 支持拖入图片/视频文件到输入框或本页；图片/视频硬字幕或局部遮挡文字区域修复：手填多个 `X,Y,W,H` 区域或外部检测后端；修复后端 classical（纯 NumPy）/ opencv（TELEA）/ external（外部命令适配器）；视频采用 ffmpeg 流式管道，保留原分辨率、帧率与音轨，支持 CRF/preset、掩码外扩、采样步长、场景阈值、后台进度与取消 |
| 接口批量提取 | 支持两种数据来源：① 接口分页：自动遍历接口所有分页并批量提取图片水印（请求地址支持 `{page}`、`{page_size}`、`{offset}` 占位符，自动/占位符/查询参数/不分页四种模式，支持 GET/POST、自定义请求头、POST JSON 请求体、超时重试；分页可在空页、重复页、总页数字段、总记录数字段、`hasMore` 字段、最大页数或最大图片数时停止；地址中的空格/中文/控制字符会自动编码（例如日期时间 `2026-12-31 23:59:59` 编码为 `2026-12-31%2023%3A59%3A59`）；数据列表字段路径与图片 URL 字段支持点号/下标/方括号键，字段值可包含多个 URL（按分隔符拆分，支持 `\n`/`\t`/空格，数组自动展开），相对地址自动补全并全局去重；支持“解析第一页预览”校验字段配置，后台并发下载并自动提取 DCT/盲水印/扩展水印，结果列表支持只看失败/已取消、只看成功、选中查看对应图片预览（本地缩略图缓存）、完整水印文本（加高文本区可显示更多内容）与算法/置信度/尺寸/错误详情、一键复制水印文本/图片 URL/完整结果、双击复制、复制全部水印文本、导出 JSON/CSV；导出后界面持续显示导出文件路径，提供“打开文件”和“打开所在目录”按钮并自动在文件管理器中定位导出文件；下载的原始图片保存在临时缓存中，支持选中后“保存图片…”另存为本地文件，以及“保存全部图片…”批量保存到指定目录（自动按 URL 文件名命名并避免重名覆盖），导出的 JSON/CSV 不包含内部临时路径；② URL 文本：直接粘贴图片 URL（每行一个或任意包含链接的文本，支持【】括注与中文标点，完整保留 URL 内的括号如 V1.0(1)、(UU18)，自动识别 http/https 链接并去重），可一键从剪贴板粘贴、实时显示识别数量，复用并发/超时/请求头/最大图片数设置下载并提取，结果预览、复制与 JSON/CSV 导出与接口模式一致；配置自动持久化 |
| 攻击模拟 | 覆盖 crop、crop_pixels、resize、bright、shelter、salt_pepper、rotate、rotate_resize（旋转+缩放，带纯色填充角）、cut_height、cut_width、cut_screenshot、pad_to_size、tile_to_size；轻度/中度/重度参数预设；可开启攻击后自动提取验证；内联错误；复制结果 JSON、打开输出文件；攻击历史表格（只看失败/异常、只看成功、导出历史 JSON、清空历史、双击打开输出/复制文本） |
| 几何恢复 | 无原图裁剪自动恢复（普通 / rotation-aware / 超时秒数）、无原图缩放+旋转联合搜索（超时秒数、允许放大还原；输出还原尺寸/旋转角/90° 整转次数/横带得分、还原图预览与提取结果）、旋转自动恢复、透视自动恢复、原图+模板裁剪匹配（minScale/maxScale/searchCount）、手动旋转/透视恢复；模式说明与内联错误/建议；恢复图保存提示、复制/导出恢复 JSON |
| 批量处理 | 支持批量生成/提取水印并接入高级开关（adaptiveStrength / textureVisibility / frameEcc / saturationHeadroom / highlightHeadroom / downscaleRobust）与提取几何搜索兜底； “选择目录 / 图片…”统一对话框可同时多选目录与图片，目录自动递归遍历所有子目录（跳过隐藏目录/符号链接，支持“递归遍历子目录”开关、进入/上级/地址栏跳转、全选图片、一键添加当前目录全部图片）；也支持快速“添加图片…”和“添加目录（递归）…”，并可直接把多个文件/目录拖入窗口（目录递归、自动去重）；列表列头排序、选中计数、空状态提示；批量生成支持“生成方式”选择：默认在所选图片上嵌入水印（保留每张原图内容与尺寸），也可切换“按载体尺寸新建空白载体图”；支持**水印载荷类型**（文本/元数据模板、水印图片、二进制文件），水印图片/二进制输入区可直接拖拽文件；自由水印批量生成会逐张校验载体 4×4 分块容量（新建空白载体在启动前按尺寸校验），结果记录与导出含 `payload_kind`，断点签名绑定载荷内容 SHA-1；文本模板 `{name}`/`{index}`/`{ext}` 实时校验，算法与强度可选（自由水印使用强度映射到自由水印 d1/d2）；**批量提取**支持提取类型选择：文本/元数据（固定帧，兼容扩展帧）、水印图片（自由水印，按宽高还原灰度图）、二进制文件（自由水印，按 bitCount 还原字节）、以及**混合模式**（固定帧优先，失败后按水印宽高与 bitCount 候选参数分别提取自由水印并按置信度 ≥0.62 选择命中类型）；自由水印提取结果自动保存到“提取结果保存目录”（`<源文件名>_extracted_wm.png` / `<源文件名>_extracted_payload.bin`），结果与 CSV/JSON 导出记录 `action`/`extract_mode`/`payload_kind`/`bit_count`/`binary_size`/`payload_hex`；文本/混合文本结果仍显示水印文本、载荷、算法、置信度与尺寸；按 `所选目录名/子目录结构` 保留相对路径，避免同名覆盖；输出目录与覆盖开关；进度与取消；结果统计（成功/失败/跳过）、只看失败/跳过、只看成功、重试失败项；结果区左侧列表、右侧固定详情（对应图片预览 + 只读可复制详情），一键复制水印/载荷、打开结果文件，双击打开文件或复制摘要；导出 JSON/CSV 后持续显示导出文件路径并提供“打开文件/打开所在目录”按钮，自动在文件管理器中定位导出文件；结果图片支持“保存图片…”单张另存和“保存全部图片…”按相对目录结构批量保存到本地，后缀一致时保留原始字节；打开输出目录；导出字段含 `payload`、`algorithm_name`、`frame_bits`、`block_count`、`width`、`height`、`relative`、`elapsed_ms` |
| 全局拖拽与布局 | 拖入图片文件：生成页在水印图片载荷模式下自动设为水印图片、其余模式设为载体图片并预览（水印图片/载体/二进制输入框本身也支持直接拖拽）；提取/攻击/恢复页自动填入输入并预览，盲水印页按当前固定帧/自由水印页签设为载体并预览；在任意页面拖入目录会自动切到“批量处理”并递归导入全部图片；拖拽悬停时鼠标切换为加号并提示松开导入；固定滚动条槽位、固定预览框/结果明细区/模式参数区高度、固定顶部当前图片宽度，避免切换结果、输入路径或模式时视图抖动 |
| 容量与 JSON | 按像素尺寸查询扩展最大/推荐容量/分块数/自由水印比特数；尺寸变更防抖自动计算；常用尺寸与从图片读取尺寸；载荷占用检查与剩余容量提示、“去生成水印”一键带入尺寸/载荷/算法并跳转；构造上传元数据（traceId、uploadTime 按本地时区）；格式化、仅紧凑化、按容量自动裁剪并复制/保存 |
| 插件中心 | 插件汇总状态（已加载/失败/工具/页签数量）；查看已加载插件/工具表格；打开插件目录、添加任意位置插件文件、安装示例插件、重新加载；选中插件后可卸载（插件目录内文件会被删除并重新加载，外部手动添加文件仅从列表移除不删原文件）；加载失败不阻塞并在汇总/结果区提示，双击插件行查看路径与错误详情；执行插件工具并展示文本/图片结果，复制/清空结果 |
| 脚本控制台 | 内置 `watermark`、`blind`、`attack`、`recovery`、`Image`、`Path`、`json`、`np` 等命名空间；变量跨次运行保留与变量数量显示；运行历史下拉（最多 10 条并持久化，可恢复代码）；捕获输出与运行耗时；复制代码/输出、清空代码/输出、重置变量；内置容量/生成提取/盲水印/攻击/JSON 裁剪示例；`Cmd/Ctrl+Enter` 运行 |
| 设置 | 版本与更新（显示当前版本、后台检查 GitHub Releases 最新版本、展示新版本与更新说明、打开发布页、可选启动时自动检查更新并持久化到配置）；主题切换、窗口尺寸、默认输出目录、清除最近目录、恢复默认设置、打开配置目录；环境自检（PySide6/Pillow/NumPy/水印核心回环/盲水印回环/目录可写） |
| 关于 | 版本与运行环境信息（Python / PySide6 / NumPy / Pillow、插件与配置路径）、功能概览、插件开发示例源码、快捷打开插件/项目目录 |

### 界面体验与配置

- **配置文件**：默认 `~/.qcore_watermark/gui_config.json`，可用环境变量 `QCORE_WATERMARK_GUI_CONFIG` 指定其他路径；配置损坏时自动回退默认值；窗口关闭、主题切换、参数修改与任务完成时自动保存。
- **配置内容**：`theme`、`last_tab`、窗口 `geometry`、`default_output_dir`、`recent_dirs`（图片/目录/导出等最近路径）、`layout`（侧边栏宽度、收起状态与导航分类折叠状态）、`viewer`（大图查看器宽度/高度与底部缩略图显隐状态），以及生成/提取/批量/接口批量/盲水印/攻击/控制台的默认参数。
- **侧边栏导航**：按“水印 / 码工具 / 批量与修复 / 分析与恢复 / 扩展 / 插件页签”分组，分类标题可点击折叠（状态持久化，切页到折叠分类自动展开）；侧边栏可拖拽调宽，支持标题栏按钮、`Ctrl+B` 收起与悬停预览。
- **快捷键**：`Cmd/Ctrl+Enter` 执行当前页主操作；`Cmd/Ctrl+L` 聚焦当前页主路径输入框；`Ctrl+1` ~ `Ctrl+9` 在左侧前 9 个页签间快速切换；`Ctrl+B` 收起/展开侧边栏。
- **反馈方式**：右上角非阻塞 toast 提示（成功/警告/错误），参数错误优先内联显示并同步禁用主按钮；底部状态栏显示后台任务进度与取消入口，不弹出阻塞式对话框打断批量任务。
- **设置 / 关于**：设置页包含版本与更新（检查更新 / 打开发布页 / 启动自动检查开关）、主题、窗口尺寸、默认输出目录、清除最近目录、恢复默认设置、打开配置目录、环境自检；关于页包含版本与运行环境、功能概览、插件示例源码与快捷打开目录。
- **CLI 参数**：`--theme light|dark`（省略时读取配置）、`--tab`、`--plugin-dir`、`--version`。

### 插件扩展（开放性）

插件只需是一个 `.py` 文件并定义 `register(api)`：

```python
def register(api):
    def inspect_current(plugin_api):
        path = plugin_api.current_image_path
        return {"text": f"当前图片：{path}" if path else "尚未选择图片"}

    api.register_tool("查看当前图片", inspect_current, description="显示主界面当前图片", group="示例")

    def build_tab(parent, plugin_api):
        from PySide6.QtWidgets import QLabel, QVBoxLayout
        layout = QVBoxLayout(parent)
        layout.addWidget(QLabel("我的插件页签"))
        return parent

    api.register_tab("我的插件", build_tab)
    api.register_hook("image_loaded", lambda path, _api=api: _api.log(f"打开图片：{path}"))
```

可用注册接口：

- `api.register_tool(name, callback, description="", group="插件")`：注册工具到插件中心；`callback(api)` 在后台线程执行，只做计算/文件处理，不要直接操作 Qt 控件；返回值可为字符串、字典（可含 `text`/`message`/`image`/`path`）或 `PIL.Image`。
- `api.register_tab(title, factory, description="")`：注册自定义页签；`factory(parent, api)` 在主线程在 `parent`（QWidget）上构建布局并返回 `parent`（或返回一个 QWidget 子控件），重新加载后自动出现在左侧“插件页签”区域。
- `api.register_hook(event, callback)`：监听 `image_loaded`、`result`、`task_started`、`task_finished`、`app_ready` 事件；回调在主线程执行。
- `api.watermark` / `api.blind` / `api.attack` / `api.recovery` 暴露核心模块；`api.current_image_path`、`api.root`、`api.log(text)`、`api.refresh()` 便于读取状态与刷新界面。

插件加载目录：

1. 默认 `~/.qcore_watermark/plugins/*.py`；
2. 环境变量 `QCORE_WATERMARK_PLUGIN_DIR`，多个目录用系统路径分隔符连接；
3. 启动参数 `--plugin-dir DIR`（可重复）；
4. 界面“插件中心 → 插件环境”添加自定义插件目录（持久化到 GUI 配置 `plugins.directories`，自动重新加载，可移除且不删除目录内文件）；
5. 界面“插件中心 → 添加插件文件…”加载任意 `.py`。

插件环境变量：在“插件中心 → 插件环境”中按每行 `KEY=VALUE` 自定义（持久化到 `plugins.environment`），加载插件前写入 `os.environ`，插件可直接读取 `os.environ` 或通过 `api.environment` / `api.get_env("KEY", default)` 读取；移除配置后自动恢复进程原值。

在插件中心选中已加载插件后点击“卸载选中插件”即可卸载：位于上述插件目录内的 `.py` 文件会被删除并重新加载；通过“添加插件文件…”手动加入的外部文件仅从插件列表移除，不删除原文件。

完整示例插件源码见 `examples/plugins/example_plugin.py`，也可在插件中心点击“安装示例插件”写入默认目录后直接修改重载。示例源码中演示了工具、页签与钩子的注册方式（实际运行版本见该文件）。

## 打包为独立桌面应用（macOS / Windows / Linux glibc / Linux musl）

可将 PySide6 图形界面打包为自带 Python 解释器、PySide6/Qt、NumPy、Pillow、OpenCV（`opencv-python-headless`）、ffmpeg/ffprobe 的独立应用，目标机器**无需安装 Python、ffmpeg 或任何环境**，解压即用。

- 原生构建会自动把系统 `ffmpeg`/`ffprobe` 带入产物（可通过 `QCORE_FFMPEG_DIR` 指定包含两个二进制的目录）；macOS 构建会递归重定位 ffmpeg 非系统动态库为 `@loader_path` 相对引用，避免依赖构建机 Homebrew 路径；
- 跨平台构建会在运行时中自动安装 `ffmpeg` 与 `py-opencv`（musl 使用 `ffmpeg` + `py3-opencv` APK），产物校验同时检查 `ffmpeg/ffprobe` 与 `cv2` 是否存在；运行时 `_ffmpeg.py` 会优先解析随包二进制，再回退环境变量/系统 PATH。

```bash
cd Python
bash package_all.sh              # 任意平台一次生成 macOS + Windows + Linux glibc + Linux musl 默认架构包
bash package_all.sh --arch all   # macOS x64/arm64/arm64e.x1；Windows/Linux glibc x64+arm64；Linux musl 七种架构（arm64e.x1 需 macOS 27 + Xcode 27）
bash package_macos.sh --arch all # macOS → x64/arm64/arm64e.x1 三套 .app + zip
bash package_linux.sh --arch all # Linux glibc → x64/arm64：tar.gz + .deb + .rpm + .pkg.tar.zst（默认用 conda 可移植运行时）
bash package_linux_musl.sh --arch all # Alpine/musl → x64/arm64/armv7/ppc64le/riscv64/s390x/loongarch64：tar.gz + .apk
package_windows.bat --arch all   # Windows → x64/arm64 两套 zip（跨平台用 package.py --target windows --arch all）
```

- **单机多平台多 CPU 架构**：支持 macOS 的 x64/arm64/arm64e.x1（arm64e.x1 需 macOS 27 + Xcode 27 主机）、Windows/Linux glibc 的 x64 与 arm64，以及 Linux musl（Alpine）的 x64/arm64/armv7/ppc64le/riscv64/s390x/loongarch64；macOS/Windows 主机且架构匹配时默认用 PyInstaller 原生构建，Linux glibc 默认通过 micromamba 下载 conda-forge 的 glibc 2.17 基线运行时（`--native` 可显式改用 PyInstaller），Linux musl 通过 Alpine 官方 APK 静态组装（纯 Python 下载解压 + ELF 动态库闭包校验），**无需 Docker / Wine / 目标系统机器**；
- Linux glibc 产物可兼容 Ubuntu / Debian / CentOS / RHEL / Fedora / Arch / openSUSE 等主流 glibc 发行版；Linux musl 产物面向 Alpine 等 musl 系统，两种产物目录、归档名与启动器互相独立；
- 构建机只需有 Python 3.12 和网络；所有运行、测试与原生 PyInstaller 构建共用统一虚拟环境 `Python/.venv`，跨平台目标运行时缓存在 `.package-cache/`；
- 支持 `--target all|macos|windows|linux|linux-musl|linux-all`、`--arch auto|all|x64|arm64|arm64e.x1|armv7|ppc64le|riscv64|s390x|loongarch64|逗号组合`、`--native`、`--cross-only`、`--python`、`--no-archive`、`--no-installers`、`--recreate-venv`、`--skip-venv-update`，详见 [`packaging/README.md`](packaging/README.md)；
- Linux 目标除通用 `tar.gz` 外，还会自动生成对应发行版原生安装包：Debian/Ubuntu `.deb`、Fedora/RHEL/openSUSE `.rpm`、Arch `.pkg.tar.zst`、Alpine `.apk`；使用 `--no-installers` 可只保留 `tar.gz`；
- 构建产物 `dist/`、`build/`、`.package-cache/` 与统一虚拟环境 `.venv/` 已加入 `.gitignore`。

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
python3 -m unittest tests.test_gui_smoke -v   # PySide6 离屏运行（QT_QPA_PLATFORM=offscreen），缺少 PySide6 时自动跳过
python3 -m unittest tests.test_gui_features -v
python3 -m unittest tests.test_batch_scan -v
python3 -m unittest tests.test_api_batch -v
python3 -m unittest tests.test_decoder -v
# 或一次运行全部
python3 -m unittest discover -s tests -v
```

当前共 110 项自测（含核心、GUI 冒烟、GUI 功能细节、码生成算法与 GUI、批量目录扫描、15 项接口批量提取测试，以及 14 项条码解码 API/CLI/扫码识别页测试）覆盖：DCT legacy/512-bit/JPEG/旋转/缩放、盲水印固定帧与攻击、自由水印文本与图片、核心重复帧、扩展帧、紧凑 JSON 裁剪、容量、裁剪恢复、旋转自动恢复、截屏留白恢复、无原图纯裁剪（64 相位、旋转感知、2.0× 搜索范围）、白/黑边自动恢复、超时错误码、固定帧直接提取、确定性载体像素哈希基线、错误参数校验；接口批量测试覆盖字段路径（点号/下标/方括号/根节点）、URL 分隔符拆分、字符串数组展开、相对 URL 补全、含空格/中文 URL 编码、URL 文本解析（括注/中文标点/括号保留/去重）、URL 文本直接批量提取（并发、预览、最大图片数、空文本）、模板占位符分页、查询参数分页、POST 请求体分页、`hasMore`/总页数/总记录数停止、空页/重复页停止、跨页与页内去重、第一页预览、HTTP/JSON/参数错误、取消、下载失败与未检测水印记录以及接口页签 GUI 集成（接口分页与 URL 文本两种来源）（请求→分页→下载→提取→选中详情→预览缓存/复制水印/导出路径与打开按钮→配置持久化→清空）；GUI 冒烟覆盖 13 个内置页签构建与主题切换、生成→提取闭环、固定帧/自由水印、容量与 JSON 裁剪、脚本控制台、插件工具/页签注册及重载移除、插件中心卸载（插件目录文件删除与外部手动文件保留）、批量目录递归添加/去重与子目录输出布局（默认嵌入原图并保留尺寸）、批量生成方式切换/结果图片预览/可复制详情/导出路径与打开按钮/生成后重新批量提取；拖拽文件与目录（含空格路径、`file://`、批量递归去重、自动切换批量页、生成/提取/攻击/恢复/盲水印页载入与悬停状态恢复）；全部页面布局稳定性（图片预览加载/清除、结果明细刷新、路径错误提示、攻击类型/恢复模式/盲水印输入模式切换、滚动条槽位宽度固定、内部控件自动滚动到可视区域且不重复抖动）；GUI 功能细节覆盖配置持久化/最近目录/损坏回退、生成页实时校验与容量联动及强度滑块、设置页环境自检与恢复默认、控制台历史持久化/恢复/重置变量、攻击预设与历史筛选/导出/清空、批量结果筛选与失败重试、主题持久化与插件汇总、卡片标题对齐/提取页高级参数展开布局/插件与恢复页布局稳定性、界面图片资源与导航选中态/蓝色渐变背景及左侧框形标示、单复选指示器与滑块样式/分组徽标/当前图片 chip、大图查看器尺寸修改与持久化/缩略图显隐持久化/快捷切换、全页面最小窗口宽度响应式布局（提取/容量窄宽上下堆叠、接口 URL 文本勾选独立行、恢复页操作按钮两行排列、攻击/恢复全模式无横向溢出）、预览图随窗口缩放不反撑最小宽度与结果区详情防重叠、预览 LRU 缓存失效与大图缩略图胶片条；码生成测试覆盖 QR 分块表 40×4 校验与 v1 黄金码字/RS 校验、HELLO WORLD 标准向量、多版本/多纠错级别/多码点形状渲染、8 套预设与自定义渐变/码眼/Logo 样式、无效参数校验、EAN-13/UPC-A/Code 128/Code 39/ITF/Codabar/Data Matrix/PDF417/Aztec/MaxiCode/水印码生成与尺寸、码生成页全码类型切换、预设与自定义样式、Logo/容错/版本/掩码组合、空内容错误态、保存 PNG、复制 Python 代码，以及最小窗口 1120×720 下全码类型/预设无横向溢出；批量目录扫描测试覆盖递归/非递归扫描、目录名根前缀、目录与图片混合多选去重、隐藏目录与符号链接跳过。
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
│   ├── api_batch.py           # 接口批量提取：分页请求、字段路径解析、URL 文本解析、多 URL 拆分、并发下载与提取
│   ├── attack.py              # 攻击模拟
│   ├── text.py                # 纯文本零宽盲水印（帧校验、密码白化、冗余副本）
│   ├── subtitle_removal.py    # 图片/视频 ROI 字幕移除（流式 ffmpeg、可插拔修复/检测后端）
│   ├── recovery.py            # 裁剪/透视/旋转自动恢复
│   ├── qr_tables.py           # QR 版本/纠错分块表与对齐中心表（与 iOS 对齐）
│   ├── qrcode_gen.py          # QR 编码器（分段/RS/掩码）与花式样式渲染器
│   ├── barcode_gen.py         # 一维码/Data Matrix/PDF417/Aztec/MaxiCode/水印码统一生成入口
│   ├── maxicode_tables.py     # MaxiCode 33×30 网格与定向暗模块表
│   ├── decoder/               # 条码解码：公共 API、QR/一维码/Data Matrix/PDF417/Aztec/MaxiCode
│   │   ├── __init__.py        # decode/decode_all/decode_qr/decode_1d/decode_2d 等统一入口
│   │   ├── common.py          # DecodeOptions/BarcodeResult/load_gray/双线性采样
│   │   ├── qr_detector.py     # QR 定位、对齐、透视/曲面/褶皱采样与恢复
│   │   ├── qr_decoder.py      # QR 位流、格式/版本、RS 分组擦除解码
│   │   ├── rs.py / rs_generic.py # GF(256) Reed-Solomon（QR 与通用）
│   │   ├── oned.py            # 一维码解码与多角度扫描（含随机噪声预筛）
│   │   ├── datamatrix.py      # Data Matrix ECC 200 检测与解码
│   │   ├── pdf417.py          # PDF417 检测与解码
│   │   ├── aztec.py           # Aztec 检测、中心靶预筛与透视/褶皱兜底
│   │   └── maxicode.py        # MaxiCode 六边形网格采样与解码
│   ├── vendor/                # 随包内置的纯 Python PDF417/Aztec 参考实现（MIT，含 LICENSE）
│   ├── cli.py                 # 命令行实现
│   └── gui/                   # PySide6 图形界面
│       ├── __init__.py        # gui.main 入口导出
│       ├── __main__.py        # python -m qcore_watermark.gui
│       ├── app.py             # 主窗口、分组侧边栏、后台任务、状态栏、toast、快捷键与插件页签管理
│       ├── config.py          # GUI 配置持久化（主题/窗口/最近目录/各页默认参数）
│       ├── common.py          # 主题配色/字体/样式、内置资源与预览缓存、可滚动容器、当前图片 chip、大图查看器、图片预览、路径选择与基础页签
│       ├── assets/            # 内置界面图片资源（导航双态图标、logo、空状态插画、主题/设置图标、单复选各状态指示器、箭头等 45 个 PNG）
│       ├── plugins.py         # 插件管理器、PluginAPI、工具/页签/钩子注册与示例插件源码
│       ├── tab_generate.py    # 生成水印
│       ├── tab_codegen.py     # 码生成：二维码样式编辑器与一维码/二维码制/水印码生成
│       ├── tab_extract.py     # 提取水印
│       ├── tab_blind.py       # 盲水印 / 自由水印
│       ├── tab_attack.py      # 攻击模拟
│       ├── tab_api.py         # 接口批量提取：分页接口配置 / URL 文本来源、字段解析、预览与结果表
│       ├── tab_recovery.py    # 几何恢复
│       ├── tab_batch.py       # 批量处理
│       ├── chooser.py         # 目录/图片统一选择对话框与递归扫描工具
│       ├── tab_capacity.py    # 容量与 JSON 裁剪
│       ├── tab_plugins.py     # 插件中心
│       ├── tab_console.py     # 脚本控制台
│       └── tab_about.py       # 设置页与关于页（主题/默认输出目录/环境自检/功能概览）
├── examples/
│   └── plugins/
│       └── example_plugin.py  # 可安装的示例插件（工具、页签、钩子）
├── tests/
│   ├── test_watermark.py      # 核心自测（21 项）
│   ├── test_gui_smoke.py      # PySide6 GUI 冒烟测试（8 项，离屏运行）
│   ├── test_gui_features.py   # PySide6 GUI 功能细节测试（15 项，离屏运行）
│   ├── test_codegen.py        # 码生成算法与 GUI 测试（11 项，离屏运行）
│   ├── test_decoder.py        # 条码解码公共 API、CLI 与扫码识别页测试（14 项，离屏运行）
│   ├── test_batch_scan.py     # 批量目录/图片选择与递归扫描测试（5 项）
│   └── test_api_batch.py      # 接口批量提取测试（15 项，含 URL 文本批量提取、GUI 集成、预览复制导出与布局稳定性）
├── tools/
│   └── ios_watermark_harness.m # macOS 跨端验证 Objective-C 驱动
├── scripts/
│   └── verify_ios_parity.py   # iOS ↔ Python 跨端一致性验证脚本
├── packaging/
│   ├── package.py             # 跨平台打包主脚本（PyInstaller + micromamba/glibc + Alpine APK/musl 静态组装）
│   ├── QcoreToolkit.spec    # PyInstaller 打包配置（PySide6）
│   ├── launch_gui.py          # 冻结/独立运行时应用入口
│   ├── make_icon.py           # 生成 PNG / ICO / ICNS 应用图标
│   ├── make_gui_assets.py     # 可重复生成 GUI 内置图标与空状态插画资源
│   ├── requirements-build.txt # 构建期依赖（PyInstaller）
│   └── README.md              # 打包说明
├── package_all.sh             # 单机一键全平台打包（macOS/Linux）
├── package_all.bat            # 单机一键全平台打包（Windows）
├── package_macos.sh           # macOS 打包入口（支持跨平台）
├── package_windows.bat        # Windows 打包入口
├── package_linux.sh           # Linux glibc 打包入口（支持跨平台）
├── package_linux_musl.sh      # Linux musl / Alpine 打包入口（支持七种 Linux CPU 架构）
├── run_gui.sh                 # 统一虚拟环境图形界面运行脚本（参数透传）
├── pyproject.toml
└── README.md
```