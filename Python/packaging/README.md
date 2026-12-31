# Qcore 工具集打包说明

把 `Python/` 下的 **PySide6** 图形界面打包成**自带运行环境的独立桌面应用**：成品内已包含 Python 解释器、PySide6/Qt、NumPy、Pillow、OpenCV（`opencv-python-headless`）、ffmpeg/ffprobe 与项目源码，终端用户**无需安装 Python、pip、ffmpeg 或任何依赖**，解压即可使用。Linux 目标额外自动生成 `.deb`、`.rpm`、`.apk`、`.pkg.tar.zst` 原生安装包。

- ffmpeg/ffprobe：本机 PyInstaller 构建会自动从系统 PATH 准备二进制（也可用 `QCORE_FFMPEG_DIR` 指定目录；macOS 会自动复制并把非系统动态库改写为 `@loader_path` 相对引用）；跨平台构建自动在运行时中加入 `ffmpeg`/`py-opencv`（Alpine 为 `ffmpeg` + `py3-opencv`），并在打包校验阶段确认 `ffmpeg/ffprobe` 与 `cv2` 均存在。

## 一、关键能力：一个平台生成多平台、多 CPU、多 Linux 发行版应用包

当前打包脚本支持在**任意一台主机**上生成多平台、多 CPU 架构的独立应用：

| 命令 | 产物 |
| --- | --- |
| `bash package_all.sh`（macOS / Linux） | 一次生成全部目标平台默认架构产物（macOS / Windows / Linux glibc / Linux musl） |
| `bash package_all.sh --arch all` | 一次生成 macOS 的 x64/arm64/arm64e.x1、Windows/Linux glibc 的 x64+arm64，以及 Linux musl 的七种架构产物（arm64e.x1 需 macOS 27 + Xcode 27 主机） |
| `package_all.bat`（Windows） | 一次生成全部目标平台默认架构产物 |
| `bash package_linux.sh --arch all` | 只生成 Linux glibc（x64/arm64）产物 |
| `bash package_linux_musl.sh --arch all` | 只生成 Alpine/musl Linux 七种架构产物 |
| `python3 packaging/package.py --target linux-all --arch all` | 只生成 Linux glibc + musl 全部架构产物 |
| `python3 packaging/package.py --target all --arch all` | 等价的多平台多架构入口 |

支持的平台与 CPU 架构：

| 平台 | 运行时来源 | CPU 架构 | 说明 |
| --- | --- | --- | --- |
| macOS | conda-forge PySide6 | x64、arm64、arm64e.x1 | 主机平台且架构匹配时默认走 PyInstaller `.app`，否则交叉组装；arm64e.x1 为 macOS 27 / Apple M6+ 原生启动器（`LSMinimumSystemVersion=27.0`），Python/Qt 依赖使用 arm64 兼容运行时，需 macOS 27 + Xcode 27 工具链构建 |
| Windows | conda-forge + PyPI | x64、arm64 | arm64 使用 conda-forge Python 3.14/NumPy/Pillow + PyPI `win_arm64` PySide6 轮子 |
| Linux glibc 发行版 | conda-forge（glibc 2.17 基线） | x64、arm64 | 兼容 Ubuntu / Debian / CentOS / RHEL / Fedora / Arch / openSUSE 等主流 glibc 发行版；Linux 主机也默认使用可移植运行时，`--native` 可显式改用 PyInstaller |
| Linux musl 发行版（Alpine 等） | Alpine 官方 APK（v3.24） | x64、arm64、armv7、ppc64le、riscv64、s390x、loongarch64 | 纯 Python 下载并静态组装 Alpine rootfs，无需 Docker / root / apt；最新稳定分支可通过 `QCORE_ALPINE_BRANCH` 覆盖，镜像可通过 `QCORE_ALPINE_MIRROR` 覆盖 |

实现方式：

- **macOS / Windows 当前主机且架构匹配**：默认使用 PyInstaller 原生构建（macOS → `.app`，Windows → `.exe`）；
- **Linux glibc**：默认不走 PyInstaller，而是通过 `micromamba --platform <目标平台>` 下载 conda-forge 的 glibc 2.17 基线 Python + PySide6 + NumPy + Pillow 运行时并组装，避免产物绑定构建机发行版的 glibc 版本；在 Linux 主机上如需原生构建可显式加 `--native`（仅当前主机与架构匹配时可用）；
- **Linux musl / Alpine**：解析 Alpine 官方 `APKINDEX`、下载并解压 APK，静态组装运行时，再用内置 ELF `DT_NEEDED` 解析器扫描运行时/Qt 插件/Python/NumPy/Pillow/PySide6，缺失的 soname 自动通过 `provides` 反查补包；启动脚本显式调用包内 `ld-musl-*.so.1` 加载器，并配置 Qt 插件、fontconfig、证书与 Python 环境变量；
- **其他目标平台或 CPU 架构**：自动交叉组装；**不需要 Docker、Wine 或目标系统的机器**；
- 首次交叉打包会自动下载 micromamba / conda 包 / Alpine APK，缓存到 `Python/.package-cache/`；后续复用缓存；
- 交叉产物做静态结构校验（Python 运行时、PySide6/Qt 插件、NumPy、Pillow、启动钩子、项目源码、启动器；musl 额外检查 ELF 动态库闭包与 musl 加载器）后再压缩，并按平台校验二进制 CPU 架构（Mach-O / PE / ELF），避免产物与目标架构不一致；
- 批量构建多个架构时，单个架构失败不会中断其他架构，脚本会继续生成其余可用产物，并在收尾汇总失败项且返回非零退出码；
- 也可以用 `--cross-only` 让 macOS/Windows 当前主机也走独立运行时方案。

## 二、快速开始

在仓库 `Python/` 目录下执行（构建机只需有 Python 3.12 与网络；若存在统一虚拟环境 `Python/.venv`，入口脚本会优先使用它）：

```bash
# 一次生成 macOS + Windows + Linux glibc + Linux musl 默认架构的独立应用
bash package_all.sh

# 一次生成全部平台与全部 CPU 架构（macOS x64/arm64/arm64e.x1；Windows/Linux glibc 各 x64+arm64；Linux musl 七架构）
bash package_all.sh --arch all

# 按平台 / CPU 架构单独构建（均支持在当前任意平台运行）
bash package_macos.sh --arch all       # dist/macos/{x64,arm64,arm64e.x1}/QcoreToolkit.app + 各自 zip（arm64e.x1 需 Xcode 27）
bash package_linux.sh --arch all       # Linux glibc x64/arm64 产物
bash package_linux_musl.sh --arch all  # Alpine/musl x64、arm64、armv7、ppc64le、riscv64、s390x、loongarch64
bash package_windows.bat --arch arm64  # Windows arm64；跨平台：python3 packaging/package.py --target windows --arch arm64

# 单架构示例
bash package_linux.sh --arch arm64
bash package_linux_musl.sh --arch arm64
bash package_linux_musl.sh --arch x64,arm64,riscv64
```

也可以直接调用主脚本：

```bash
python3 packaging/package.py --target all
python3 packaging/package.py --target all --arch all
python3 packaging/package.py --target windows --arch arm64
python3 packaging/package.py --target linux --arch x64,arm64
python3 packaging/package.py --target linux-glibc --arch x64
python3 packaging/package.py --target linux-musl --arch x64,arm64,armv7,ppc64le,riscv64,s390x,loongarch64
python3 packaging/package.py --target linux-all --arch all
python3 packaging/package.py --target macos --arch arm64 --no-archive
python3 packaging/package.py --target macos --arch arm64e.x1     # 需 macOS 27 + Xcode 27
python3 packaging/package.py --target macos --arch arm64e.x1 --no-archive
python3 packaging/package.py --help
```

常用参数：

- `--target auto|all|macos|windows|linux|linux-musl|linux-all`：目标平台，默认 `auto`（当前主机；Linux 主机区分 glibc → `linux`、musl/Alpine → `linux-musl`）；`linux` 也接受别名 `linux-glibc` / `glibc`，`linux-musl` 接受 `musl` / `alpine` / `alpine-linux`；
- `--arch auto|all|...`：目标 CPU 架构，支持 `x64`、`arm64`、`arm64e.x1`、`armv7`、`ppc64le`、`riscv64`、`s390x`、`loongarch64` 及逗号组合（如 `x64,arm64`）；macOS 默认跟随主机，Windows/Linux 默认 `x64`（Linux 主机默认跟随主机架构）；`linux`（glibc）仅支持 `x64`/`arm64`，其余 Linux 架构请使用 `--target linux-musl`；macOS `arm64e.x1` 需要 macOS 27 + Xcode 27 工具链，非 macOS 主机会跳过；
- `--cross-only`：即使目标等于当前主机也使用独立运行时组装；
- `--native`：仅在当前主机且架构匹配时使用 PyInstaller 原生构建；与 `--cross-only` 互斥，不支持 `linux-musl`；Linux glibc 主机如需原生 PyInstaller 请显式加此参数；
- `--no-archive`：只生成应用目录，不压缩也不生成安装包；
- `--no-installers`：Linux 目标跳过 `.deb`/`.rpm`/`.pkg.tar.*`/`.apk` 原生安装包，只保留通用 `tar.gz` 归档；
- `--python PATH`：指定本机原生构建使用的 Python 解释器；
- `--recreate-venv` / `--skip-venv-update`：重建或复用统一虚拟环境 `Python/.venv`。

## 三、产物结构

### macOS（原生 PyInstaller 或交叉组装）

```text
dist/macos/QcoreToolkit.app/        # 单架构构建；多架构时为 dist/macos/<arch>/QcoreToolkit.app（含 arm64e.x1）
dist/macos/QcoreToolkit-macos-arm64.zip
dist/macos/QcoreToolkit-macos-x64.zip
dist/macos/QcoreToolkit-macos-arm64e.x1.zip
```

交叉组装的 `.app` 结构：

```text
QcoreToolkit.app/
└── Contents/
    ├── Info.plist
    ├── MacOS/QcoreToolkit          # 启动脚本，调用 Resources/runtime/bin/python3
    └── Resources/
        ├── runtime/                  # Python + PySide6 + NumPy + Pillow
        └── app/                      # qcore_watermark 源码 + run_gui.py
```

### Windows（交叉组装或原生构建）

```text
dist/windows/QcoreToolkit/        # 单架构构建；多架构时为 dist/windows/<arch>/QcoreToolkit
├── QcoreToolkit.bat               # 双击启动（无控制台窗口）
├── runtime/
│   ├── QcoreToolkit.exe           # 由 pythonw.exe 复制而来，通过 .pth 启动钩子自动打开 GUI
│   ├── python3xx.dll ...
│   └── Lib/site-packages/{PySide6,numpy,PIL,qcore_watermark 启动钩子}
└── app/
    ├── run_gui.py
    └── qcore_watermark/
dist/windows/QcoreToolkit-windows-x64.zip
dist/windows/QcoreToolkit-windows-arm64.zip
```

### Linux glibc 发行版（默认可移植运行时；`--native` 可走 PyInstaller）

```text
dist/linux/QcoreToolkit/          # 单架构构建；多架构时为 dist/linux/<arch>/QcoreToolkit
├── QcoreToolkit                   # 可执行启动脚本：runtime/bin/python3 app/run_gui.py
├── runtime/                         # Python + PySide6 + NumPy + Pillow（glibc 2.17 基线）
└── app/
dist/linux/QcoreToolkit-linux-x64.tar.gz
dist/linux/QcoreToolkit-linux-arm64.tar.gz
dist/linux/qcore-toolkit_1.3.0_amd64.deb       # Debian/Ubuntu
dist/linux/qcore-toolkit_1.3.0_arm64.deb
dist/linux/qcore-toolkit-1.3.0-1.x86_64.rpm     # Fedora/RHEL/openSUSE
dist/linux/qcore-toolkit-1.3.0-1.aarch64.rpm
dist/linux/qcore-toolkit-1.3.0-1-x86_64.pkg.tar.zst  # Arch Linux
dist/linux/qcore-toolkit-1.3.0-1-aarch64.pkg.tar.zst
```

### Linux musl 发行版（Alpine 等）

```text
dist/linux-musl/QcoreToolkit/     # 单架构构建；多架构时为 dist/linux-musl/<arch>/QcoreToolkit
├── QcoreToolkit                   # 可执行启动脚本：显式调用 runtime/lib/ld-musl-*.so.1 加载 runtime/usr/bin/python3
├── runtime/
│   ├── lib/ld-musl-*.so.1           # musl 动态加载器
│   ├── usr/bin/python3*             # Python 3.14（Alpine v3.24）
│   ├── usr/lib/python3.*/site-packages/{PySide6,numpy,PIL}
│   ├── usr/lib/qt6/plugins/...      # Qt 平台插件（platforms/libqxcb.so 等）
│   ├── usr/share/fonts/...          # DejaVu 字体
│   └── etc/{fonts/fonts.conf,ssl/certs/...}
└── app/
    ├── run_gui.py
    └── qcore_watermark/
dist/linux-musl/QcoreToolkit-linux-musl-x64.tar.gz
dist/linux-musl/QcoreToolkit-linux-musl-arm64.tar.gz
dist/linux-musl/QcoreToolkit-linux-musl-armv7.tar.gz
dist/linux-musl/QcoreToolkit-linux-musl-ppc64le.tar.gz
dist/linux-musl/QcoreToolkit-linux-musl-riscv64.tar.gz
dist/linux-musl/QcoreToolkit-linux-musl-s390x.tar.gz
dist/linux-musl/QcoreToolkit-linux-musl-loongarch64.tar.gz
dist/linux-musl/qcore-toolkit-1.3.0-r0.x86_64.apk     # Alpine Linux
dist/linux-musl/qcore-toolkit-1.3.0-r0.aarch64.apk
dist/linux-musl/qcore-toolkit-1.3.0-r0.armv7.apk
dist/linux-musl/qcore-toolkit-1.3.0-r0.ppc64le.apk
dist/linux-musl/qcore-toolkit-1.3.0-r0.riscv64.apk
dist/linux-musl/qcore-toolkit-1.3.0-r0.s390x.apk
dist/linux-musl/qcore-toolkit-1.3.0-r0.loongarch64.apk
```

> 多 CPU 架构构建时，应用目录位于 `dist/<target>/<arch>/`，压缩包统一位于 `dist/<target>/`。例如 `bash package_macos.sh --arch all` 生成 `dist/macos/{x64,arm64,arm64e.x1}/QcoreToolkit.app` 与 `dist/macos/QcoreToolkit-macos-*.zip`；`bash package_linux_musl.sh --arch all` 生成 `dist/linux-musl/{x64,arm64,...}/QcoreToolkit` 与 `dist/linux-musl/QcoreToolkit-linux-musl-*.tar.gz`。

启动后界面与源码运行版一致：默认配置 `~/.qcore_watermark/gui_config.json`，插件目录 `~/.qcore_watermark/plugins/`。

## 四、说明与注意事项

- **配置文件与插件**：打包版与源码版一致，见主 README。
- **Linux glibc 发行版**：默认 conda 运行时以 glibc 2.17 为基线，可在较老的 CentOS / RHEL / Debian / Ubuntu 上运行；但 Qt `xcb` 平台插件仍需要目标系统提供基础 X11/OpenGL 图形库（如 `libxcb-cursor0`、`libxkbcommon-x11-0`、`libEGL`、`libGL`）与中文字体。无桌面环境的服务器需安装这些常规图形库。
- **Linux musl 发行版**：产物面向 Alpine 等 musl 系统（x86_64 / aarch64 / armv7 / ppc64le / riscv64 / s390x / loongarch64）；已内置 musl 加载器、Python、Qt 插件与基础依赖，但运行图形界面仍需要目标桌面环境提供 X11/Wayland 显示服务与常规图形驱动。不同 CPU 架构的产物需要在对应架构的 Alpine 环境（或 qemu 模拟环境）中运行；不要在 glibc 发行版上直接执行 musl 产物。
- **glibc 与 musl 区别**：`--target linux` 生成 glibc 产物（`dist/linux`），`--target linux-musl` 生成 musl 产物（`dist/linux-musl`），两者目录、归档名和运行时结构均独立，不会互相覆盖。
- **macOS 签名**：原生构建与交叉组装在 macOS 主机上会尝试 `codesign --force --deep --sign -` 做 ad-hoc 签名；跨平台产出的 `.app` 若从网络下载，首次打开可能需要在“系统设置 → 隐私与安全性”中放行。
- **Windows 杀毒误报**：自解压的独立运行时可能被杀毒软件提示，可添加信任；不依赖目标机器 Python。
- **统一环境**：运行、测试与原生 PyInstaller 构建全部使用 `Python/.venv`；入口脚本会自动优先选择 `.venv/bin/python`（Windows 为 `.venv\Scripts\python.exe`）。
- **构建缓存**：`.package-cache/`、`build/`、`dist/` 与 `.venv/` 均不提交 Git；Alpine 包与 APKINDEX 缓存位于 `.package-cache/alpine/`。
- **CI**：`.github/workflows/package-desktop.yml` 已按 `macos-14`、`windows-latest`、`ubuntu-22.04` 构建 macOS/Windows/Linux glibc 的 x64 与 arm64，以及 Linux musl（Alpine）的 x64 与 arm64 共八套产物，并同时上传 Linux 通用归档与 `.deb`/`.rpm`/`.pkg.tar.zst`/`.apk` 原生安装包；本地单机可执行 `bash package_all.sh --arch all` 或 `bash package_linux_musl.sh --arch all` 生成全部架构（macOS `arm64e.x1` 在 macOS 27 + Xcode 27 主机生成，CI 当前八套产物不含该项）。

## 五、Linux 原生安装包

除通用 `tar.gz` 归档外，`--target linux` 与 `--target linux-musl` 还会在 `dist/linux/` 或 `dist/linux-musl/` 自动生成对应发行版的原生安装包，安装布局统一为 `/opt/qcore-toolkit/` 应用目录 + `/usr/bin/qcore-toolkit` 启动命令 + `.desktop` 桌面入口 + 应用图标与许可证文件：

| 目标发行版 | 产物示例（x64） | 安装命令 |
| --- | --- | --- |
| Debian / Ubuntu | `dist/linux/qcore-toolkit_1.3.0_amd64.deb` | `sudo apt install ./qcore-toolkit_1.3.0_amd64.deb` |
| Fedora / RHEL / openSUSE | `dist/linux/qcore-toolkit-1.3.0-1.x86_64.rpm` | `sudo dnf install ./qcore-toolkit-1.3.0-1.x86_64.rpm` 或 `sudo zypper install ./qcore-toolkit-1.3.0-1.x86_64.rpm` |
| Alpine Linux | `dist/linux-musl/qcore-toolkit-1.3.0-r0.x86_64.apk` | `sudo apk add --allow-untrusted ./qcore-toolkit-1.3.0-r0.x86_64.apk` |
| Arch Linux / Arch Linux ARM | `dist/linux/qcore-toolkit-1.3.0-1-x86_64.pkg.tar.zst` | `sudo pacman -U ./qcore-toolkit-1.3.0-1-x86_64.pkg.tar.zst` |

说明：

- 以上安装包全部由纯 Python 生成，**不依赖 Docker、dpkg-deb、rpmbuild、fpm 或对应发行版环境**，可在 macOS/Windows/Linux 构建机上直接交叉产出；
- `--target linux` 每次产出 4 个产物：`tar.gz` + `.deb` + `.rpm` + `.pkg.tar.zst`；`--target linux-musl` 每次产出 2 个产物：`tar.gz` + `.apk`；
- Arch 包优先用 `zstd` 生成 `.pkg.tar.zst`；构建机没有 `zstd` 时自动回退 `xz`（`.pkg.tar.xz`），再回退 gzip（`.pkg.tar.gz`）；
- 本地自建的 `.apk` 未做 Alpine 官方签名，安装时需加 `--allow-untrusted`；正式分发时建议再使用发行版工具签名；
- 安装包依赖目标系统的基础桌面库（Debian/Ubuntu 已写入 `Recommends`，Fedora 等系统可先安装 X11/xcb 与字体相关运行库）；应用主体与 Python/Qt 运行时已全部打包在 `/opt/qcore-toolkit/` 内；
- 如只需通用压缩包、不生成原生安装包，追加 `--no-installers`；`--no-archive` 仍表示只生成应用目录。

## 六、打包脚本组成

```text
Python/
├── package_all.sh / package_all.bat     # 一键全部平台入口（含 Linux glibc + Linux musl）
├── package_macos.sh / package_linux.sh / package_linux_musl.sh / package_windows.bat  # 单平台入口（支持跨平台目标）
└── packaging/
    ├── package.py             # 原生 PyInstaller + micromamba（glibc/Windows/macOS）+ Alpine APK（musl）静态组装
    ├── QcoreToolkit.spec    # PyInstaller 打包配置（PySide6）
    ├── launch_gui.py          # 冻结/独立运行时应用入口
    ├── make_icon.py           # 生成 PNG / ICO / ICNS 图标
    └── requirements-build.txt # 构建期依赖（PyInstaller）
```