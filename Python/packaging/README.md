# QcoreScanKit 水印工具打包说明

把 `Python/` 下的 Tkinter 图形界面打包成**自带运行环境的独立桌面应用**：成品内已包含 Python 解释器、Tcl/Tk、NumPy、Pillow 与项目源码，终端用户无需安装 Python 或任何依赖，解压即可使用。

## 一、最终产物

| 构建系统 | 产物目录 | 启动方式 | 压缩包 |
| --- | --- | --- | --- |
| macOS | `dist/macos/QcoreWatermark.app` | 双击 `QcoreWatermark.app` | `dist/macos/QcoreWatermark-macos-<arch>.zip` |
| Windows | `dist/windows/QcoreWatermark/` | 双击 `QcoreWatermark.exe` | `dist/windows/QcoreWatermark-windows-<arch>.zip` |
| Linux | `dist/linux/QcoreWatermark/` | 运行 `./QcoreWatermark` | `dist/linux/QcoreWatermark-linux-<arch>.tar.gz` |

其中 `<arch>` 为当前构建机架构（如 `arm64`、`x64`）。

> 注意：PyInstaller **不支持交叉编译**，每个脚本都会显式校验目标平台，不会在 macOS 上误产出 macOS 包冒充 Linux/Windows 产物：
> - macOS：运行 `package_macos.sh`（生成 `.app`）；
> - Linux：在 Linux 上运行 `package_linux.sh`；macOS 安装并启动 Docker Desktop 后运行同一脚本，会自动用 `ubuntu:22.04` 容器在 Linux 环境内构建；可用 `QCORE_DOCKER_PLATFORM=linux/amd64` 指定容器架构，用 `QCORE_LINUX_DOCKER_IMAGE` 替换镜像；
> - Windows：在 Windows 上运行 `package_windows.bat`（macOS 无法执行 `.bat`，也没有本地交叉编译方案）；
> - 三平台同时产出：推送仓库后在 GitHub Actions 手动运行 `Package Desktop Apps` 工作流（`.github/workflows/package-desktop.yml`），分别使用 `macos-14`、`windows-latest`、`ubuntu-22.04` 原生 runner 构建并上传压缩包。

## 二、一键打包

构建机只需要安装 Python 3.9–3.14（需带 tkinter）并能联网安装 PyInstaller；脚本会自动创建按平台隔离的构建虚拟环境 `.package-venv-<target>/`（避免宿主机与 Docker 容器共用 venv）并安装全部构建与运行依赖，不会污染系统环境或已有 `.venv/`。

### macOS

```bash
cd Python
bash package_macos.sh
```

产物：`dist/macos/QcoreWatermark.app` 与 `QcoreWatermark-macos-arm64.zip`。

### Windows

必须在 Windows 上直接双击 `Python/package_windows.bat`，或在命令行执行：

```bat
cd Python
package_windows.bat
```

macOS/Linux 无法运行 `.bat`，也无法直接交叉编译 Windows 程序；请在 Windows 机器执行，或推送仓库后在 GitHub Actions 手动运行 `Package Desktop Apps` 工作流下载 `QcoreWatermark-windows` 产物。

产物：`dist\windows\QcoreWatermark\QcoreWatermark.exe` 与 `QcoreWatermark-windows-x64.zip`。

### Linux

在 Linux 主机上执行：

```bash
cd Python
bash package_linux.sh
```

若系统缺少 tkinter，Debian/Ubuntu 先执行：

```bash
sudo apt-get install -y python3 python3-venv python3-tk
```

在 macOS 上也可以执行同一命令：只要已安装并启动 Docker Desktop，脚本会自动启动 `ubuntu:22.04` 容器安装 `python3-tk` 并在容器内完成 Linux 打包；若没有 Docker，脚本会直接报错说明原因，不会误生成 macOS 包。

```bash
cd Python
bash package_linux.sh
# 需要 x64 Linux 产物时：
QCORE_DOCKER_PLATFORM=linux/amd64 bash package_linux.sh
```

产物：`dist/linux/QcoreWatermark/QcoreWatermark` 与 `QcoreWatermark-linux-<arch>.tar.gz`。

> 建议在尽量老一点的发行版（例如 Ubuntu 20.04/22.04）上构建 Linux 产物，这样新版本系统的 glibc 也能直接运行；Tk 的中文字体由系统字体提供，目标机器建议安装常见中文字体（如 Noto Sans CJK）。

## 三、通用参数

三个平台的入口脚本都只是薄封装，实际逻辑在 `packaging/package.py`，支持以下参数：

```bash
python3 packaging/package.py --help
python3 packaging/package.py --target macos                  # 目标平台必须与当前主机一致
python3 packaging/package.py --python /path/to/python3.12   # 指定用于构建的 Python
python3 packaging/package.py --no-archive                   # 只生成应用，不压缩
python3 packaging/package.py --recreate-venv                # 重建当前平台的 .package-venv-<target>
python3 packaging/package.py --skip-venv-update             # 复用现有构建环境，不重装依赖
```

对应环境变量：`PACKAGE_PYTHON=/path/to/python3.12`。

脚本执行流程：

1. 探测带 `tkinter` 且版本在 3.9–3.14 的 Python（优先 3.12 / 3.13 / 3.11），也支持复用项目 `.venv`；
2. 创建独立构建虚拟环境 `Python/.package-venv-<target>/`，安装 `packaging/requirements-build.txt`（PyInstaller）和项目本身（含 `numpy`、`Pillow`）；
3. 运行 `packaging/make_icon.py` 生成 `app_icon.png` / `app_icon.ico` / `app_icon.icns`；
4. 通过 `packaging/QcoreWatermark.spec` 调用 PyInstaller 生成 onedir 应用（macOS 额外生成 `.app`）；
5. macOS 自动执行 ad-hoc 签名；macOS/Linux 执行 `--version` 验证可执行文件；
6. 生成 zip（macOS 用 `ditto` 保留符号链接与权限）或 tar.gz 压缩包。

## 四、目录说明

```text
Python/
├── package_macos.sh          # macOS 一键打包入口
├── package_windows.bat       # Windows 一键打包入口
├── package_linux.sh          # Linux 一键打包入口
├── packaging/
│   ├── package.py            # 跨平台打包主脚本
│   ├── QcoreWatermark.spec   # PyInstaller 打包配置
│   ├── launch_gui.py         # 冻结应用入口，调用 qcore_watermark.gui.main()
│   ├── make_icon.py          # 生成 PNG / ICO / ICNS 图标
│   ├── requirements-build.txt# 构建期依赖（pyinstaller>=6.10）
│   └── README.md             # 本文档
├── .package-venv-<target>/   # 按平台隔离的构建虚拟环境（自动创建，不提交）
├── build/                    # PyInstaller 中间文件（不提交）
└── dist/                     # 最终产物（不提交）
```

## 五、运行与分发说明

- **无需安装环境**：成品内已包含 Python 解释器、Tk/Tcl 运行库、NumPy、Pillow 和 `qcore_watermark` 全部源码；目标机器不需要安装 Python、pip 或任何依赖。
- **macOS Gatekeeper**：产物使用 ad-hoc 签名（未使用 Apple Developer ID 公证）。从网络下载解压后如提示“无法验证开发者”，右键应用选择“打开”，或执行：
  ```bash
  xattr -dr com.apple.quarantine /path/to/QcoreWatermark.app
  ```
- **Windows SmartScreen**：首次运行未签名 exe 可能提示“Windows 已保护你的电脑”，点击“更多信息 → 仍要运行”即可。分发给最终用户时建议使用代码签名证书签名 `QcoreWatermark.exe`。
- **Linux**：给可执行文件保留执行权限；压缩包使用 `tar -xzf` 解压可保留权限。若解压后丢失权限，执行 `chmod +x QcoreWatermark/QcoreWatermark`。
- **命令验证**：macOS 可执行文件位于 `QcoreWatermark.app/Contents/MacOS/QcoreWatermark`，可用 `--version`、`--theme dark`、`--tab generate`、`--plugin-dir DIR` 等参数，与源码运行一致。
- **配置与插件**：配置默认在 `~/.qcore_watermark/gui_config.json`，插件默认在 `~/.qcore_watermark/plugins/`，打包版与源码版一致。
- **构建产物不提交 Git**：`packaging/app_icon.*`、`.package-venv*/`、`build/`、`dist/` 均已加入 `.gitignore`，每次打包自动重新生成。

## 六、已验证情况

- macOS（arm64，Python 3.12.14，PyInstaller 6.22.3）：已实际执行 `bash package_macos.sh` 成功生成 `QcoreWatermark.app` 和 `QcoreWatermark-macos-arm64.zip`；`codesign --verify --deep --strict` 通过，应用二进制 `--version` 输出 `qcore-watermark-gui 1.2.0`，GUI 进程可正常启动。
- Windows / Linux：当前开发机为 macOS，无法在本地交叉构建验证；请分别在对应系统运行 `package_windows.bat` / `package_linux.sh`，或在 GitHub Actions 手动运行 `Package Desktop Apps` 工作流验证。
- 平台校验：已在 macOS 上验证 `bash package_linux.sh`、`packaging/package.py --target linux`、`--target windows` 均会明确拒绝并退出，不会覆盖或误生成 `dist/linux`、`dist/windows`。