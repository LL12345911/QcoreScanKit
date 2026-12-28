# QcoreScanKit 水印工具打包说明

把 `Python/` 下的 **PySide6** 图形界面打包成**自带运行环境的独立桌面应用**：成品内已包含 Python 解释器、PySide6/Qt、NumPy、Pillow 与项目源码，终端用户**无需安装 Python、pip 或任何依赖**，解压即可使用。

## 一、关键能力：一个平台生成三平台应用包

当前打包脚本支持在**任意一台主机**上一次性生成 macOS、Windows、Linux 三套独立应用：

| 命令 | 产物 |
| --- | --- |
| `bash package_all.sh`（macOS / Linux） | 一次生成三平台产物 |
| `package_all.bat`（Windows） | 一次生成三平台产物 |
| `python3 packaging/package.py --target all` | 等价的跨平台入口 |

实现方式：

- **当前主机平台**：优先使用 PyInstaller 原生构建（macOS → `.app`，Windows → `.exe`，Linux → 可执行目录）；
- **其他目标平台**：通过 `micromamba --platform <目标平台>` 从 conda-forge 下载目标平台的 Python 3.12 + PySide6 + NumPy + Pillow 运行时，再把 `qcore_watermark` 源码和启动器组装进应用目录。**不需要 Docker、Wine 或目标系统的机器**；
- 首次交叉打包会自动下载 micromamba 与目标平台 conda 包，缓存到 `Python/.package-cache/`；后续复用缓存；
- 交叉产物做静态结构校验（Python 运行时、PySide6/Qt 插件、NumPy、Pillow、启动钩子、项目源码、启动器）后再压缩；
- 也可以用 `--cross-only` 让当前主机平台也走独立运行时方案。

## 二、快速开始

在仓库 `Python/` 目录下执行（构建机只需有 Python 3.12 与网络；若存在统一虚拟环境 `Python/.venv`，入口脚本会优先使用它）：

```bash
# 一次生成 macOS + Windows + Linux 三套包
bash package_all.sh

# 或按平台单独构建（均支持在当前任意平台运行）
bash package_macos.sh                 # dist/macos/QcoreWatermark.app + zip（.app 内含 runtime/app）
bash package_linux.sh                 # dist/linux/QcoreWatermark/ + tar.gz
bash package_windows.bat              # Windows 双击；或跨平台：python3 packaging/package.py --target windows
```

也可以直接调用主脚本：

```bash
python3 packaging/package.py --target all
python3 packaging/package.py --target windows
python3 packaging/package.py --target linux --arch x64
python3 packaging/package.py --target macos --arch arm64 --no-archive
python3 packaging/package.py --help
```

常用参数：

- `--target auto|all|macos|windows|linux`：目标平台，默认 `auto`（当前主机）；
- `--arch auto|x64|arm64`：目标架构；macOS 默认跟随主机，Windows/Linux 默认 `x64`；
- `--cross-only`：即使目标等于当前主机也使用独立运行时组装；
- `--no-archive`：只生成应用目录，不压缩；
- `--python PATH`：指定本机原生构建使用的 Python 解释器；
- `--recreate-venv` / `--skip-venv-update`：重建或复用统一虚拟环境 `Python/.venv`。

## 三、产物结构

### macOS（原生 PyInstaller 或交叉组装）

```text
dist/macos/QcoreWatermark.app/        # 双击启动
dist/macos/QcoreWatermark-macos-arm64.zip
```

交叉组装的 `.app` 结构：

```text
QcoreWatermark.app/
└── Contents/
    ├── Info.plist
    ├── MacOS/QcoreWatermark          # 启动脚本，调用 Resources/runtime/bin/python3
    └── Resources/
        ├── runtime/                  # Python 3.12 + PySide6 + NumPy + Pillow
        └── app/                      # qcore_watermark 源码 + run_gui.py
```

### Windows（交叉组装）

```text
dist/windows/QcoreWatermark/
├── QcoreWatermark.bat               # 双击启动（无控制台窗口）
├── runtime/
│   ├── QcoreWatermark.exe           # 由 pythonw.exe 复制而来，通过 .pth 启动钩子自动打开 GUI
│   ├── python312.dll ...
│   └── Lib/site-packages/{PySide6,numpy,PIL,qcore_watermark 启动钩子}
└── app/
    ├── run_gui.py
    └── qcore_watermark/
dist/windows/QcoreWatermark-windows-x64.zip
```

### Linux（交叉组装或原生 PyInstaller）

```text
dist/linux/QcoreWatermark/
├── QcoreWatermark                   # 可执行启动脚本：runtime/bin/python3 app/run_gui.py
├── runtime/                         # Python 3.12 + PySide6 + NumPy + Pillow
└── app/
dist/linux/QcoreWatermark-linux-x64.tar.gz
```

启动后界面与源码运行版一致：默认配置 `~/.qcore_watermark/gui_config.json`，插件目录 `~/.qcore_watermark/plugins/`。

## 四、说明与注意事项

- **配置文件与插件**：打包版与源码版一致，见主 README。
- **Linux 系统库**：运行时内已包含 Python/Qt 及其依赖库，但 Qt `xcb` 平台插件仍需目标系统提供基础 X11/OpenGL 库（如 `libxcb-cursor0`、`libxkbcommon-x11-0`、`libEGL`、`libGL`、`libfontconfig`、中文字体）；无桌面环境的服务器需安装这些常规图形库。
- **macOS 签名**：原生构建与交叉组装在 macOS 主机上会尝试 `codesign --force --deep --sign -` 做 ad-hoc 签名；跨平台产出的 `.app` 若从网络下载，首次打开可能需要在“系统设置 → 隐私与安全性”中放行。
- **Windows 杀毒误报**：自解压的独立运行时可能被杀毒软件提示，可添加信任；不依赖目标机器 Python。
- **统一环境**：运行、测试与原生 PyInstaller 构建全部使用 `Python/.venv`；入口脚本会自动优先选择 `.venv/bin/python`（Windows 为 `.venv\Scripts\python.exe`）。
- **构建缓存**：`.package-cache/`、`build/`、`dist/` 与 `.venv/` 均不提交 Git。
- **CI**：`.github/workflows/package-desktop.yml` 仍可在三平台原生 runner 上构建；本地单机请用 `package_all.sh` / `package.py --target all`。

## 五、打包脚本组成

```text
Python/
├── package_all.sh / package_all.bat     # 一键三平台入口
├── package_macos.sh / package_linux.sh / package_windows.bat  # 单平台入口（支持跨平台目标）
└── packaging/
    ├── package.py             # 原生 PyInstaller + micromamba 独立运行时交叉组装
    ├── QcoreWatermark.spec    # PyInstaller 打包配置（PySide6）
    ├── launch_gui.py          # 冻结/独立运行时应用入口
    ├── make_icon.py           # 生成 PNG / ICO / ICNS 图标
    └── requirements-build.txt # 构建期依赖（PyInstaller）
```
