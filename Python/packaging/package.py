#!/usr/bin/env python3
"""跨平台打包脚本：把 QcoreScanKit 水印图形界面打成自带运行环境的独立应用。

支持三种使用方式：
1. 在 macOS / Windows / Linux 上直接构建本机平台（PyInstaller，生成 .app / .exe / 可执行目录）；
2. 在同一台主机上通过 micromamba 下载目标平台 Python 3.12 + PySide6 + NumPy + Pillow 运行时，
   交叉组装 Windows / Linux / macOS 独立应用目录，目标机器无需安装 Python 或任何依赖；
3. `--target all` 一次生成 macOS、Windows、Linux 三套产物（当前主机平台优先使用原生 PyInstaller）。

用法：
    python3 packaging/package.py --target all
    python3 packaging/package.py --target windows
    python3 packaging/package.py --target linux --arch x64
    python3 packaging/package.py --target macos --no-archive
    python3 packaging/package.py --target all --cross-only

说明：
- 原生 PyInstaller 仅能构建当前主机；其他平台走“独立运行时 + 启动器”方案（不依赖 Docker / Wine）。
- 跨平台运行时来自 conda-forge（micromamba --platform），Qt/PySide6 与全部依赖均打包在应用目录内。
- 首次交叉打包会下载 micromamba 与目标平台 conda 包，缓存在 .package-cache/ 下。
"""

from __future__ import annotations

import argparse
import os
import platform
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PACKAGING_DIR = Path(__file__).resolve().parent
BUILD_DIR = ROOT / "build" / "pyinstaller"
DIST_ROOT = ROOT / "dist"
CACHE_DIR = ROOT / ".package-cache"
PYTHON_VERSION = "3.12"


def current_target() -> str:
    if sys.platform == "darwin":
        return "macos"
    if sys.platform == "win32":
        return "windows"
    return "linux"


HOST_TARGET = current_target()


def host_arch() -> str:
    machine = platform.machine().lower()
    if machine in ("x86_64", "amd64"):
        return "x64"
    if machine in ("arm64", "aarch64"):
        return "arm64"
    return machine or "unknown"


def default_arch(target: str) -> str:
    if target == "macos":
        return host_arch() if HOST_TARGET == "macos" else "arm64"
    return "x64"


def conda_platform(target: str, arch: str) -> str:
    mapping = {
        ("windows", "x64"): "win-64",
        ("windows", "arm64"): "win-arm64",
        ("linux", "x64"): "linux-64",
        ("linux", "arm64"): "linux-aarch64",
        ("macos", "x64"): "osx-64",
        ("macos", "arm64"): "osx-arm64",
    }
    key = (target, arch)
    if key not in mapping:
        raise SystemExit(f"不支持的平台/架构组合：{target}/{arch}")
    return mapping[key]


def log(message: str) -> None:
    print(f"[package] {message}", flush=True)


def run(cmd: list[str], cwd: Path | None = None, env: dict[str, str] | None = None,
        check: bool = True, capture: bool = False) -> subprocess.CompletedProcess:
    log("$ " + " ".join(str(x) for x in cmd))
    return subprocess.run(
        [str(x) for x in cmd],
        cwd=str(cwd) if cwd else None,
        env=env,
        check=check,
        text=True,
        capture_output=capture,
    )


# --------------------------------------------------------------------------- 本机 Python / PyInstaller
def _probe_python(cmd: list[str]) -> tuple[int, int] | None:
    try:
        proc = subprocess.run(
            cmd + ["-c", "import sys; print(f'{sys.version_info[0]}.{sys.version_info[1]}')"],
            capture_output=True, text=True, timeout=30,
        )
    except Exception:  # noqa: BLE001
        return None
    if proc.returncode != 0:
        return None
    try:
        major, minor = proc.stdout.strip().splitlines()[-1].split(".")
        return int(major), int(minor)
    except Exception:  # noqa: BLE001
        return None


def _candidate_pythons(explicit: str | None) -> list[list[str]]:
    if explicit:
        return [[explicit]]
    env_python = os.environ.get("PACKAGE_PYTHON", "").strip()
    if env_python:
        return [[env_python]]
    candidates: list[list[str]] = []
    if sys.platform == "win32":
        for ver in ("3.12", "3.13", "3.11", "3.10", "3.14"):
            candidates.append(["py", f"-{ver}"])
        candidates.extend([["py", "-3"], ["python"], ["python3"]])
    else:
        home = Path.home()
        for ver in ("3.12", "3.13", "3.11", "3.10", "3.14"):
            found = shutil.which(f"python{ver}")
            if found:
                candidates.append([found])
            for base in (Path("/opt/homebrew/bin"), Path("/usr/local/bin"), home / ".local/bin"):
                item = base / f"python{ver}"
                if item.exists():
                    candidates.append([str(item)])
        for venv_name in (".venv", ".venv-pyside"):
            venv_python = ROOT / venv_name / "bin" / "python"
            if venv_python.exists():
                candidates.append([str(venv_python)])
        candidates.append([sys.executable])
        candidates.append(["python3"])
    seen: set[tuple[str, ...]] = set()
    unique: list[list[str]] = []
    for item in candidates:
        key = tuple(item)
        if key not in seen:
            seen.add(key)
            unique.append(item)
    return unique


def select_build_python(explicit: str | None) -> list[str]:
    """选择用于创建本机 PyInstaller 构建虚拟环境的 Python（3.10–3.14）。"""
    last_error = ""
    for cmd in _candidate_pythons(explicit):
        version = _probe_python(cmd)
        if version is None:
            continue
        major, minor = version
        if major == 3 and 10 <= minor <= 14:
            log(f"选择本机构建 Python：{' '.join(cmd)}（Python {major}.{minor}）")
            return cmd
        last_error = f"{' '.join(cmd)} 的 Python {major}.{minor} 不在推荐范围（3.10–3.14）"
    if explicit:
        raise SystemExit(f"指定的 Python 不可用：{explicit}（{last_error or '无法运行'}）")
    raise SystemExit(
        "未找到可用的 Python 3.10–3.14。\n"
        "请先安装 Python，或通过 --python 指定解释器路径；"
        f"最近一次尝试：{last_error or '无可用候选'}"
    )


def native_venv_dir(target: str, arch: str) -> Path:
    return ROOT / f".package-venv-{target}-{arch}"


def venv_python_path(venv_dir: Path) -> Path:
    if sys.platform == "win32":
        return venv_dir / "Scripts" / "python.exe"
    return venv_dir / "bin" / "python"


def ensure_build_venv(python_cmd: list[str], target: str, arch: str, recreate: bool,
                      skip_update: bool = False) -> Path:
    venv_dir = native_venv_dir(target, arch)
    py = venv_python_path(venv_dir)
    if skip_update and py.exists():
        log(f"复用本机构建环境：{venv_dir}")
        return py
    if recreate and venv_dir.exists():
        log(f"移除旧构建虚拟环境：{venv_dir}")
        shutil.rmtree(venv_dir, ignore_errors=True)
    if not py.exists():
        log(f"创建独立构建虚拟环境：{venv_dir}")
        run(python_cmd + ["-m", "venv", str(venv_dir)])
    run([str(py), "-m", "pip", "install", "--upgrade", "pip", "wheel", "setuptools"])
    log("安装打包工具（PyInstaller）")
    run([str(py), "-m", "pip", "install", "-r", str(PACKAGING_DIR / "requirements-build.txt")])
    log("安装项目与运行依赖（PySide6 / NumPy / Pillow）到构建环境")
    run([str(py), "-m", "pip", "install", "--no-build-isolation", str(ROOT)])
    return py


def ensure_icons(py: Path) -> None:
    log("生成应用图标")
    run([str(py), str(PACKAGING_DIR / "make_icon.py")])


def pyinstaller_env() -> dict[str, str]:
    env = os.environ.copy()
    env["PYTHONUTF8"] = "1"
    env["PYTHONIOENCODING"] = "utf-8"
    # 清理可能干扰打包的环境变量
    for key in ("PYTHONPATH", "PYTHONHOME", "TCL_LIBRARY", "TK_LIBRARY",
                "QT_PLUGIN_PATH", "QML2_IMPORT_PATH", "PYQT5_QT_PLUGINS", "PYSIDE6_QML_IMPORT_PATH"):
        env.pop(key, None)
    return env


def build_native(py: Path, target: str, arch: str) -> Path:
    """使用 PyInstaller 构建当前主机平台的独立应用。"""
    out_dir = DIST_ROOT / target
    work_dir = BUILD_DIR / target
    if out_dir.exists():
        log(f"清理旧产物：{out_dir}")
        shutil.rmtree(out_dir, ignore_errors=True)
    if work_dir.exists():
        shutil.rmtree(work_dir, ignore_errors=True)
    out_dir.mkdir(parents=True, exist_ok=True)
    work_dir.mkdir(parents=True, exist_ok=True)

    cmd = [
        str(py), "-m", "PyInstaller",
        "--noconfirm", "--clean",
        "--distpath", str(out_dir),
        "--workpath", str(work_dir),
        str(PACKAGING_DIR / "QcoreWatermark.spec"),
    ]
    run(cmd, cwd=ROOT, env=pyinstaller_env())

    if target == "macos":
        app = out_dir / "QcoreWatermark.app"
        if not app.exists():
            raise SystemExit(f"打包失败：未生成 {app}")
        if shutil.which("codesign"):
            log("Ad-hoc 签名应用")
            run(["codesign", "--force", "--deep", "--sign", "-", str(app)], check=False)
        exe = app / "Contents" / "MacOS" / "QcoreWatermark"
        if exe.exists():
            log("验证应用可执行文件版本")
            run([str(exe), "--version"], check=False)
        return app

    if target == "windows":
        folder = out_dir / "QcoreWatermark"
        exe = folder / "QcoreWatermark.exe"
        if not exe.exists():
            raise SystemExit(f"打包失败：未生成 {exe}")
        return folder

    folder = out_dir / "QcoreWatermark"
    exe = folder / "QcoreWatermark"
    if not exe.exists():
        raise SystemExit(f"打包失败：未生成 {exe}")
    log("验证应用可执行文件版本")
    run([str(exe), "--version"], check=False)
    return folder


# --------------------------------------------------------------------------- 跨平台独立运行时（micromamba / conda-forge）
def _host_micromamba_platform() -> str:
    sysname = platform.system().lower()
    machine = platform.machine().lower()
    if sysname == "darwin":
        return "osx-arm64" if machine == "arm64" else "osx-64"
    if sysname == "windows":
        return "win-64"
    return "linux-aarch64" if machine in ("arm64", "aarch64") else "linux-64"


def ensure_micromamba() -> Path:
    explicit = os.environ.get("PACKAGE_MICROMAMBA", "").strip()
    if explicit and Path(explicit).exists():
        return Path(explicit)
    found = shutil.which("micromamba")
    if found:
        return Path(found)
    tools_dir = CACHE_DIR / "tools"
    exe_name = "micromamba.exe" if sys.platform == "win32" else "micromamba"
    target = tools_dir / exe_name
    if target.exists():
        return target
    tools_dir.mkdir(parents=True, exist_ok=True)
    plat = _host_micromamba_platform()
    url = f"https://micro.mamba.pm/api/micromamba/{plat}/latest"
    log(f"下载 micromamba（{plat}）：{url}")
    archive = tools_dir / "micromamba.tar.bz2"
    req = urllib.request.Request(url, headers={"User-Agent": "qcore-watermark-packager/1.0"})
    with urllib.request.urlopen(req, timeout=120) as resp, open(archive, "wb") as fh:
        shutil.copyfileobj(resp, fh)
    with tarfile.open(archive, "r:bz2") as tf:
        member = None
        for item in tf.getmembers():
            if item.isfile() and Path(item.name).name.lower() in ("micromamba", "micromamba.exe"):
                member = item
                break
        if member is None:
            raise SystemExit("micromamba 压缩包中未找到可执行文件")
        src = tf.extractfile(member)
        if src is None:
            raise SystemExit("micromamba 解压失败")
        with open(target, "wb") as fh:
            shutil.copyfileobj(src, fh)
    archive.unlink(missing_ok=True)
    if sys.platform != "win32":
        target.chmod(target.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return target


def _micromamba_env(target: str) -> dict[str, str]:
    root = CACHE_DIR / "mamba-root"
    root.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env["MAMBA_ROOT_PREFIX"] = str(root)
    env["CONDA_PKGS_DIRS"] = str(CACHE_DIR / "conda-pkgs")
    env["PYTHONUTF8"] = "1"
    for key in ("PYTHONPATH", "PYTHONHOME"):
        env.pop(key, None)
    # 交叉创建其他平台环境时，conda 需要目标系统的虚拟包版本（glibc / macOS 版本）
    if target == "linux":
        env.setdefault("CONDA_OVERRIDE_LINUX", "5.10")
        env.setdefault("CONDA_OVERRIDE_GLIBC", "2.17")
    elif target == "macos":
        env.setdefault("CONDA_OVERRIDE_OSX", "11.0")
    return env


def install_runtime_env(target: str, arch: str, runtime_dir: Path) -> None:
    plat = conda_platform(target, arch)
    mm = ensure_micromamba()
    env = _micromamba_env(target)
    runtime_dir.parent.mkdir(parents=True, exist_ok=True)
    spec_file = CACHE_DIR / "runtime-spec.txt"
    spec_file.parent.mkdir(parents=True, exist_ok=True)
    spec_file.write_text(
        "\n".join([
            f"python={PYTHON_VERSION}",
            "pyside6",
            "numpy",
            "pillow",
        ]) + "\n",
        encoding="utf-8",
    )
    log(f"创建目标平台运行时（{plat}，Python {PYTHON_VERSION} + PySide6 + NumPy + Pillow）")
    run([
        str(mm), "create", "--yes", "--no-rc", "--platform", plat,
        "--prefix", str(runtime_dir), "-c", "conda-forge",
        "--file", str(spec_file),
    ], env=env)
    # 清理 conda 元数据与缓存，只保留运行所需文件
    for rel in ("conda-meta", "pkgs", "conda_env"):
        item = runtime_dir / rel
        if item.exists():
            shutil.rmtree(item, ignore_errors=True)


def _copy_project(source: Path, dest: Path) -> None:
    ignore = shutil.ignore_patterns("__pycache__", "*.pyc", "*.pyo", "*.pyd")
    shutil.copytree(source, dest, ignore=ignore)


LAUNCH_HOOK = '''"""QcoreScanKit 水印工具独立运行时启动钩子（由 .pth 自动导入）。"""

import os
import sys
from pathlib import Path


def _launch_if_renamed():
    exe = Path(sys.executable)
    if exe.stem.lower() != "qcorewatermark":
        return
    bundle_root = exe.resolve().parent.parent
    app_dir = bundle_root / "app"
    launcher = app_dir / "run_gui.py"
    if not launcher.is_file():
        return
    if str(app_dir) not in sys.path:
        sys.path.insert(0, str(app_dir))
    import runpy
    sys.argv[0] = str(launcher)
    try:
        runpy.run_path(str(launcher), run_name="__main__")
    except SystemExit as exc:
        raise SystemExit(exc.code) from None


_launch_if_renamed()
'''

LINUX_LAUNCHER = '''#!/bin/sh
DIR="$(cd "$(dirname "$0")" && pwd)"
export PYTHONUTF8=1
exec "$DIR/runtime/bin/python3" "$DIR/app/run_gui.py" "$@"
'''

MACOS_LAUNCHER = '''#!/bin/sh
DIR="$(cd "$(dirname "$0")" && pwd)"
RES="$DIR/../Resources"
export PYTHONUTF8=1
exec "$RES/runtime/bin/python3" "$RES/app/run_gui.py" "$@"
'''

WINDOWS_BAT = '''@echo off
rem QcoreScanKit 水印工具（自带 Python + PySide6 运行时，无需安装环境）
start "" "%~dp0runtime\\QcoreWatermark.exe" %*
'''

MACOS_INFO_PLIST = '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>QcoreScanKit Watermark</string>
    <key>CFBundleDisplayName</key><string>QcoreScanKit 水印工具</string>
    <key>CFBundleIdentifier</key><string>com.qcorescankit.watermark</string>
    <key>CFBundleExecutable</key><string>QcoreWatermark</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.2.0</string>
    <key>CFBundleVersion</key><string>1.2.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSMinimumSystemVersion</key><string>10.15</string>
    <key>NSRequiresAquaSystemAppearance</key><false/>
</dict>
</plist>
'''


def _prepare_app_payload(app_dir: Path) -> None:
    if app_dir.exists():
        shutil.rmtree(app_dir)
    app_dir.mkdir(parents=True)
    _copy_project(ROOT / "qcore_watermark", app_dir / "qcore_watermark")
    shutil.copy2(PACKAGING_DIR / "launch_gui.py", app_dir / "run_gui.py")


def _runtime_site_packages(runtime_dir: Path) -> Path | None:
    candidates = [runtime_dir / "Lib" / "site-packages"]
    lib_dir = runtime_dir / "lib"
    if lib_dir.exists():
        candidates.extend(sorted(lib_dir.glob("python*/site-packages")))
    for candidate in candidates:
        if candidate.exists():
            return candidate
    return None


def _install_launch_hook(runtime_dir: Path) -> None:
    site_packages = _runtime_site_packages(runtime_dir)
    if site_packages is None:
        raise SystemExit(f"运行时中未找到 site-packages：{runtime_dir}")
    (site_packages / "qcore_launch.py").write_text(LAUNCH_HOOK, encoding="utf-8")
    (site_packages / "qcore_launch.pth").write_text("import qcore_launch\n", encoding="utf-8")


def _link_or_copy(source: str, destination: str) -> str:
    """优先硬链接以低成本复用缓存运行时，跨文件系统时回退复制。"""
    try:
        os.link(source, destination)
        return destination
    except OSError:
        return shutil.copy2(source, destination)


def _clone_runtime(source: Path, destination: Path) -> None:
    log(f"复用目标平台运行时缓存：{source}")
    shutil.copytree(source, destination, symlinks=True, copy_function=_link_or_copy)


def build_cross(target: str, arch: str) -> Path:
    """使用独立 Python/Qt 运行时组装目标平台应用（无需目标系统或 Docker）。"""
    plat = conda_platform(target, arch)
    out_dir = DIST_ROOT / target
    bundle = out_dir / "QcoreWatermark"
    if out_dir.exists():
        log(f"清理旧产物：{out_dir}")
        shutil.rmtree(out_dir, ignore_errors=True)
    out_dir.mkdir(parents=True, exist_ok=True)
    staging = CACHE_DIR / "runtime-build" / f"{target}-{arch}"
    runtime_dir = staging / "runtime"
    runtime_ready = (
        staging.exists()
        and (staging / ".runtime-ready").exists()
        and runtime_dir.exists()
        and _runtime_site_packages(runtime_dir) is not None
    )
    if runtime_ready:
        log(f"复用已下载的目标平台运行时缓存：{runtime_dir}")
    else:
        if staging.exists():
            shutil.rmtree(staging, ignore_errors=True)
        staging.mkdir(parents=True, exist_ok=True)
        install_runtime_env(target, arch, runtime_dir)
        _install_launch_hook(runtime_dir)
        (staging / ".runtime-ready").write_text("ok\n", encoding="utf-8")

    if target == "macos":
        app = bundle / "QcoreWatermark.app"
        contents = app / "Contents"
        macos_dir = contents / "MacOS"
        resources = contents / "Resources"
        macos_dir.mkdir(parents=True, exist_ok=True)
        resources.mkdir(parents=True, exist_ok=True)
        _clone_runtime(runtime_dir, resources / "runtime")
        _prepare_app_payload(resources / "app")
        (contents / "Info.plist").write_text(MACOS_INFO_PLIST, encoding="utf-8")
        launcher = macos_dir / "QcoreWatermark"
        launcher.write_text(MACOS_LAUNCHER, encoding="utf-8")
        launcher.chmod(0o755)
        if sys.platform == "darwin" and shutil.which("codesign"):
            run(["codesign", "--force", "--deep", "--sign", "-", str(app)], check=False)
        artifact = app
        # macOS .app 内部需要保留符号链接，使用 ditto；非 macOS 主机用 tar 兜底打包 zip 时保留链接
    else:
        _clone_runtime(runtime_dir, bundle / "runtime")
        _prepare_app_payload(bundle / "app")
        if target == "windows":
            src_pythonw = bundle / "runtime" / "pythonw.exe"
            if not src_pythonw.exists():
                raise SystemExit(f"运行时缺少 pythonw.exe：{src_pythonw}")
            shutil.copy2(src_pythonw, bundle / "runtime" / "QcoreWatermark.exe")
            (bundle / "QcoreWatermark.bat").write_text(WINDOWS_BAT, encoding="utf-8")
        else:
            launcher = bundle / "QcoreWatermark"
            launcher.write_text(LINUX_LAUNCHER, encoding="utf-8")
            launcher.chmod(0o755)
        artifact = bundle

    # 保留 staging/runtime 作为后续构建的运行时缓存（硬链接复制，不占额外磁盘）
    verify_cross_bundle(target, artifact, arch)
    log(f"跨平台运行时组装完成：{artifact}（{plat}）")
    return artifact


def verify_cross_bundle(target: str, artifact: Path, arch: str) -> None:
    """静态校验跨平台产物结构，避免在错误平台上产出不完整包。"""
    if target == "macos":
        bundle = artifact / "Contents" / "Resources"
        launcher = artifact / "Contents" / "MacOS" / "QcoreWatermark"
        plist = artifact / "Contents" / "Info.plist"
        if not (launcher.is_file() and plist.is_file()):
            raise SystemExit("macOS 产物缺少启动器或 Info.plist")
    else:
        bundle = artifact
        launcher = artifact / ("QcoreWatermark.bat" if target == "windows" else "QcoreWatermark")
        if not launcher.is_file():
            raise SystemExit(f"产物缺少启动器：{launcher}")
    required = [
        bundle / "runtime",
        bundle / "app" / "run_gui.py",
        bundle / "app" / "qcore_watermark" / "gui" / "app.py",
    ]
    if target == "windows":
        required += [bundle / "runtime" / "QcoreWatermark.exe", bundle / "runtime" / "python312.dll"]
        site = bundle / "runtime" / "Lib" / "site-packages"
    else:
        required += [bundle / "runtime" / "bin" / "python3"]
        site_candidates = list((bundle / "runtime" / "lib").glob("python*/site-packages")) if (bundle / "runtime" / "lib").exists() else []
        site = site_candidates[0] if site_candidates else bundle / "runtime" / "lib" / "site-packages"
    required += [site / "PySide6", site / "numpy", site / "PIL", site / "qcore_launch.py", site / "qcore_launch.pth"]
    missing = [str(p) for p in required if not p.exists()]
    if missing:
        raise SystemExit("跨平台产物校验失败，缺少：\n  " + "\n  ".join(missing))
    if not (site / "PySide6" / "Qt" / "plugins").exists() and not (site / "PySide6" / "plugins").exists():
        # conda-forge 的 Qt 插件可能位于 runtime/plugins、lib/qt6/plugins 或 Windows 的 Library/lib/qt6/plugins
        candidates = [
            bundle / "runtime" / "plugins",
            bundle / "runtime" / "lib" / "qt6" / "plugins",
            bundle / "runtime" / "Library" / "plugins",
            bundle / "runtime" / "Library" / "lib" / "qt6" / "plugins",
            bundle / "runtime" / "Library" / "bin" / "plugins",
        ]
        plugin_roots = [p for p in candidates if p.exists()]
        if not plugin_roots:
            raise SystemExit("跨平台产物缺少 Qt 平台插件目录")
        platform_name = "qwindows.dll" if target == "windows" else "libqxcb.so"
        if not any((root / "platforms" / platform_name).exists() for root in plugin_roots):
            raise SystemExit(f"跨平台产物缺少 Qt 平台插件 platforms/{platform_name}")
    log(f"静态校验通过：{artifact.name}（目标 {target}/{arch}）")


# --------------------------------------------------------------------------- 压缩
def archive_artifact(target: str, artifact: Path, arch: str) -> Path | None:
    if target == "macos":
        zip_path = DIST_ROOT / target / f"QcoreWatermark-macos-{arch}.zip"
        if zip_path.exists():
            zip_path.unlink()
        if shutil.which("ditto"):
            log(f"压缩 .app（保留符号链接与权限）：{zip_path.name}")
            run(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(artifact), str(zip_path)])
        else:
            # zipfile 默认不保留符号链接；跨平台产出时用 zip 并保留可执行脚本
            log(f"压缩 .app（zip）：{zip_path.name}")
            with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as zf:
                for item in artifact.rglob("*"):
                    arc = item.relative_to(artifact.parent)
                    info = zipfile.ZipInfo.from_file(item, arc)
                    if item.is_symlink():
                        info.external_attr = (stat.S_IFLNK | 0o777) << 16
                    elif item.is_dir():
                        info.external_attr = (stat.S_IFDIR | 0o755) << 16
                    elif item.stat().st_mode & stat.S_IXUSR:
                        info.external_attr = (stat.S_IFREG | 0o755) << 16
                    if item.is_dir():
                        zf.writestr(info, b"")
                    elif item.is_symlink():
                        zf.writestr(info, os.readlink(item))
                    else:
                        zf.writestr(info, item.read_bytes())
        return zip_path
    if target == "windows":
        zip_base = DIST_ROOT / target / f"QcoreWatermark-windows-{arch}"
        if Path(str(zip_base) + ".zip").exists():
            Path(str(zip_base) + ".zip").unlink()
        log("压缩 Windows 应用目录（zip）")
        return Path(shutil.make_archive(str(zip_base), "zip", root_dir=str(artifact.parent),
                                        base_dir=artifact.name))
    tar_base = DIST_ROOT / target / f"QcoreWatermark-linux-{arch}"
    archive = tar_base.with_suffix(".tar.gz")
    if archive.exists():
        archive.unlink()
    log("压缩 Linux 应用目录（tar.gz）")
    with tarfile.open(archive, "w:gz") as tf:
        tf.add(artifact, arcname=artifact.name)
    return archive


def resolve_targets(requested: str) -> list[str]:
    alias = {
        "auto": HOST_TARGET,
        "macos": "macos",
        "darwin": "macos",
        "osx": "macos",
        "windows": "windows",
        "win": "windows",
        "win32": "windows",
        "linux": "linux",
    }
    key = (requested or "auto").strip().lower()
    if key == "all":
        # 主机平台放最前，其余固定顺序
        order = [HOST_TARGET] + [t for t in ("macos", "windows", "linux") if t != HOST_TARGET]
        return order
    if key not in alias:
        raise SystemExit(f"不支持的目标平台：{requested}（可选：auto / all / macos / windows / linux）")
    return [alias[key]]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="打包 QcoreScanKit 水印图形界面为独立应用（支持单机生成 macOS / Windows / Linux 三平台产物）")
    parser.add_argument("--target", default="auto",
                        help="目标平台：auto（当前主机）/ all（三平台）/ macos / windows / linux")
    parser.add_argument("--arch", default="auto", choices=["auto", "x64", "arm64"],
                        help="目标架构：auto（macOS 跟随主机，Windows/Linux 默认 x64）")
    parser.add_argument("--cross-only", action="store_true",
                        help="即使目标平台等于当前主机也使用独立运行时组装，而不使用 PyInstaller")
    parser.add_argument("--python", default=None, help="本机原生构建使用的 Python 解释器路径")
    parser.add_argument("--no-archive", action="store_true", help="只生成应用目录，不生成压缩包")
    parser.add_argument("--recreate-venv", action="store_true", help="重新创建本机 PyInstaller 构建虚拟环境")
    parser.add_argument("--skip-venv-update", action="store_true", help="复用本机构建环境，不重新安装依赖")
    args = parser.parse_args(argv)

    targets = resolve_targets(args.target)
    log(f"主机平台：{HOST_TARGET}/{host_arch()}；目标：{', '.join(targets)}")
    results: list[tuple[str, Path, Path | None]] = []
    for target in targets:
        arch = default_arch(target) if args.arch == "auto" else args.arch
        use_native = (target == HOST_TARGET) and not args.cross_only
        log(f"===== 构建 {target}/{arch}（{'PyInstaller 原生' if use_native else '独立运行时组装'}）=====")
        if use_native:
            python_cmd = select_build_python(args.python)
            build_py = ensure_build_venv(python_cmd, target, arch, args.recreate_venv,
                                         skip_update=args.skip_venv_update)
            ensure_icons(build_py)
            artifact = build_native(build_py, target, arch)
        else:
            artifact = build_cross(target, arch)
        archive_path = None
        if not args.no_archive:
            archive_path = archive_artifact(target, artifact, arch)
        results.append((target, artifact, archive_path))

    log("全部完成。最终产物：")
    for target, artifact, archive_path in results:
        print(f"  [{target}] 应用：{artifact}")
        if archive_path:
            print(f"  [{target}] 压缩包：{archive_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
