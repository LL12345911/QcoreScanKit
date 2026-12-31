#!/usr/bin/env python3
"""跨平台打包脚本：把 Qcore 工具集图形界面打成自带运行环境的独立应用。

支持三种使用方式：
1. 在 macOS / Windows 上直接构建本机平台（PyInstaller，生成 .app / .exe）；
2. 在同一台主机上通过 micromamba（glibc）或 Alpine APK（musl）下载目标平台 Python 3 + PySide6 + NumPy + Pillow 运行时，
   交叉组装 Windows / Linux（glibc）/ Linux（musl/Alpine）/ macOS 独立应用目录，目标机器无需安装 Python 或任何依赖；
3. `--target all --arch all` 一次构建全部平台与 CPU 架构产物。

用法：
    python3 packaging/package.py --target all
    python3 packaging/package.py --target all --arch all
    python3 packaging/package.py --target windows --arch arm64
    python3 packaging/package.py --target linux --arch x64,arm64
    python3 packaging/package.py --target linux-musl --arch all
    python3 packaging/package.py --target linux --arch x64 --native   # Linux 主机原生 PyInstaller
    python3 packaging/package.py --target macos --no-archive

说明：
- macOS/Windows 默认在本机平台且架构匹配时使用 PyInstaller；Linux glibc 默认使用 conda-forge glibc 2.17 基线运行时，
  以便兼容 Ubuntu/Debian/CentOS/RHEL/Fedora/Arch/openSUSE 等不同 glibc 发行版；`--native` 可显式改用 PyInstaller。
- 支持 CPU 架构：
  - macOS：x64、arm64、arm64e.x1（arm64e.x1 启动器需 macOS 27 + Xcode 27）
  - Windows / Linux（glibc）：x64、arm64
  - Linux（musl / Alpine）：x64、arm64、armv7、ppc64le、riscv64、s390x、loongarch64
- Linux glibc 运行时来自 conda-forge（micromamba --platform）；Windows arm64 的 Python/NumPy/Pillow 来自 conda-forge，
  PySide6 从 PyPI 安装 win_arm64 轮子；Linux musl 运行时由 Alpine 官方 APK 包静态组装，无需 root / Docker / apt。
- 多架构构建时各架构应用目录输出到 dist/<target>/<arch>/，压缩包统一输出到 dist/<target>/。
- 交叉产物会校验 Qt 平台插件与二进制 CPU 架构；单个架构失败时会继续构建其余架构，最后汇总报错并返回非零退出码。
- 首次交叉打包会下载 micromamba / conda 包 / Alpine APK 包，缓存在 .package-cache/ 下。
"""

from __future__ import annotations

import argparse
import os
import platform
import posixpath
import re
import shutil
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import zipfile
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

try:
    from linux_installers import build_linux_installers
except ImportError:  # 作为 packaging.package 模块导入时走相对导入
    from .linux_installers import build_linux_installers

ROOT = Path(__file__).resolve().parent.parent
PACKAGING_DIR = Path(__file__).resolve().parent
BUILD_DIR = ROOT / "build" / "pyinstaller"
DIST_ROOT = ROOT / "dist"
CACHE_DIR = ROOT / ".package-cache"
PYTHON_VERSION = "3.12"
PYSIDE6_VERSION = "6.12.1"
# conda-forge 的 Windows arm64 运行时目前从 Python 3.14 起提供，其余平台/架构固定 3.12。
PYTHON_VERSIONS_BY_TARGET_ARCH = {
    ("windows", "arm64"): "3.14",
}

# Alpine 官方 stable 分支提供 Python/PySide6/NumPy/Pillow 的全架构包（musl Linux）。
def read_app_version() -> str:
    init_file = ROOT / "qcore_watermark" / "__init__.py"
    try:
        match = re.search(r'__version__\s*=\s*["\']([^"\']+)["\']', init_file.read_text(encoding="utf-8"))
        if match:
            return match.group(1)
    except OSError:
        pass
    return "1.3.0"

ALPINE_BRANCH = os.environ.get("QCORE_ALPINE_BRANCH", "v3.24")
ALPINE_MIRROR = os.environ.get("QCORE_ALPINE_MIRROR", "https://dl-cdn.alpinelinux.org/alpine")
ALPINE_ARCH_MAP = {
    "x64": "x86_64",
    "arm64": "aarch64",
    "armv7": "armv7",
    "ppc64le": "ppc64le",
    "riscv64": "riscv64",
    "s390x": "s390x",
    "loongarch64": "loongarch64",
}

# 各目标可打包的 CPU 架构。
SUPPORTED_ARCHES_BY_TARGET = {
    # arm64e.x1：macOS 27 / Apple M6+ 的硬件校验指针运算切片（CPU subtype 12）；
    # 使用原生 arm64e.x1 启动器 + arm64 兼容运行时（上游 Python/Qt 轮子暂无 x1 版本）。
    "macos": ("x64", "arm64", "arm64e.x1"),
    "windows": ("x64", "arm64"),
    # glibc 发行版：conda-forge PySide6 仅提供 x64 / arm64。
    "linux": ("x64", "arm64"),
    # musl/Alpine：Alpine v3.24 官方仓库覆盖全部七种架构。
    "linux-musl": ("x64", "arm64", "armv7", "ppc64le", "riscv64", "s390x", "loongarch64"),
}
ARCH_ALIASES = {
    "x64": "x64",
    "x86_64": "x64",
    "amd64": "x64",
    "arm64": "arm64",
    "aarch64": "arm64",
    "arm": "arm64",
    "arm64e.x1": "arm64e.x1",
    "arm64e-x1": "arm64e.x1",
    "arm64ex1": "arm64e.x1",
    "armv7": "armv7",
    "armhf": "armv7",
    "armv7l": "armv7",
    "ppc64le": "ppc64le",
    "powerpc64le": "ppc64le",
    "riscv64": "riscv64",
    "s390x": "s390x",
    "loongarch64": "loongarch64",
    "loong64": "loongarch64",
}
# conda-forge 提供 PySide6 的平台/架构组合；其余组合通过 PyPI 目标平台轮子补齐。
CONDA_PYSIDE6_PLATFORMS = {
    ("macos", "x64"),
    ("macos", "arm64"),
    ("macos", "arm64e.x1"),
    ("linux", "x64"),
    ("linux", "arm64"),
    ("windows", "x64"),
}
PIP_PYSIDE6_PLATFORMS = {
    ("windows", "arm64"): "win_arm64",
}


def host_is_musl() -> bool:
    if sys.platform != "linux":
        return False
    if Path("/etc/alpine-release").exists():
        return True
    try:
        libc_name, _ = platform.libc_ver()
        return "musl" in (libc_name or "").lower()
    except Exception:  # noqa: BLE001
        return False


def current_target() -> str:
    if sys.platform == "darwin":
        return "macos"
    if sys.platform == "win32":
        return "windows"
    return "linux-musl" if host_is_musl() else "linux"


HOST_TARGET = current_target()


def host_arch() -> str:
    machine = platform.machine().lower()
    return ARCH_ALIASES.get(machine, machine or "unknown")


def normalize_arch(value: str) -> str:
    key = value.strip().lower()
    if key not in ARCH_ALIASES:
        supported = "、".join(ARCH_ALIASES.keys())
        raise SystemExit(f"不支持的 CPU 架构：{value}（可选：{supported}）")
    return ARCH_ALIASES[key]


def default_arch(target: str) -> str:
    supported = SUPPORTED_ARCHES_BY_TARGET[target]
    if target == "macos":
        if HOST_TARGET == "macos" and host_arch() in supported:
            return host_arch()
        return "arm64"
    if target in ("linux", "linux-musl"):
        if HOST_TARGET in ("linux", "linux-musl") and host_arch() in supported:
            return host_arch()
        return "x64"
    return "x64"


def resolve_arches(requested: str, target: str) -> list[str]:
    """解析单个目标的架构列表，支持 auto / all / x64 / arm64 及各 Linux 架构。"""
    supported = SUPPORTED_ARCHES_BY_TARGET[target]
    key = (requested or "auto").strip().lower()
    if key == "auto":
        arch = default_arch(target)
        if arch not in supported:
            arch = supported[0]
        return [arch]
    if key == "all":
        return list(supported)
    arches: list[str] = []
    for part in key.split(","):
        arch = normalize_arch(part)
        if arch not in supported:
            raise SystemExit(
                f"目标 {target} 暂不支持 CPU 架构 {arch}（支持：auto / all / {', '.join(supported)}）；"
                "Linux 的 armv7/ppc64le/riscv64/s390x/loongarch64 请使用 --target linux-musl（Alpine musl 运行时）"
            )
        if arch not in arches:
            arches.append(arch)
    return arches


def runtime_python_version(target: str, arch: str) -> str:
    return PYTHON_VERSIONS_BY_TARGET_ARCH.get((target, arch), PYTHON_VERSION)


def alpine_arch(arch: str) -> str:
    if arch not in ALPINE_ARCH_MAP:
        raise SystemExit(f"Alpine 暂不支持 CPU 架构：{arch}（支持：{', '.join(ALPINE_ARCH_MAP)}）")
    return ALPINE_ARCH_MAP[arch]


def runtime_arch_for(target: str, arch: str) -> str:
    """返回实际运行时二进制使用的架构。

    macOS arm64e.x1 目前仅启动器为原生 x1 切片，Python/Qt 依赖仍使用 arm64 兼容运行时。
    """
    if target == "macos" and arch == "arm64e.x1":
        return "arm64"
    return arch


def conda_platform(target: str, arch: str) -> str:
    arch = runtime_arch_for(target, arch)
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
        candidates.append(["py", f"-{PYTHON_VERSION}"])
        candidates.extend([["py", "-3"], ["python"], ["python3"]])
    else:
        home = Path.home()
        found = shutil.which(f"python{PYTHON_VERSION}")
        if found:
            candidates.append([found])
        for base in (Path("/opt/homebrew/bin"), Path("/usr/local/bin"), home / ".local/bin"):
            item = base / f"python{PYTHON_VERSION}"
            if item.exists():
                candidates.append([str(item)])
        candidates.append([sys.executable])
        candidates.append([f"python{PYTHON_VERSION}"])
    seen: set[tuple[str, ...]] = set()
    unique: list[list[str]] = []
    for item in candidates:
        key = tuple(item)
        if key not in seen:
            seen.add(key)
            unique.append(item)
    return unique


def select_build_python(explicit: str | None) -> list[str]:
    """选择用于初始化统一虚拟环境 `.venv` 的本机 Python（固定 3.12）。"""
    last_error = ""
    for cmd in _candidate_pythons(explicit):
        version = _probe_python(cmd)
        if version is None:
            continue
        major, minor = version
        if major == 3 and f"{major}.{minor}" == PYTHON_VERSION:
            log(f"选择本机构建 Python：{' '.join(cmd)}（Python {major}.{minor}）")
            return cmd
        last_error = f"{' '.join(cmd)} 的 Python {major}.{minor} 不是要求的 {PYTHON_VERSION}"
    if explicit:
        raise SystemExit(f"指定的 Python 不可用：{explicit}（{last_error or '无法运行'}）")
    raise SystemExit(
        f"未找到可用的 Python {PYTHON_VERSION}。\n"
        "请先安装 Python 3.12，或通过 --python 指定解释器路径；"
        f"最近一次尝试：{last_error or '无可用候选'}"
    )


def native_venv_dir(target: str, arch: str) -> Path:
    """所有运行、测试与打包共用同一个虚拟环境：Python/.venv。"""
    return ROOT / ".venv"


def venv_python_path(venv_dir: Path) -> Path:
    if sys.platform == "win32":
        return venv_dir / "Scripts" / "python.exe"
    return venv_dir / "bin" / "python"


def ensure_build_venv(python_cmd: list[str], target: str, arch: str, recreate: bool,
                      skip_update: bool = False) -> Path:
    venv_dir = native_venv_dir(target, arch)
    py = venv_python_path(venv_dir)
    if skip_update and py.exists():
        log(f"复用统一虚拟环境：{venv_dir}")
        return py
    if recreate and venv_dir.exists():
        log(f"移除旧统一虚拟环境：{venv_dir}")
        shutil.rmtree(venv_dir, ignore_errors=True)
    if not py.exists():
        log(f"创建统一虚拟环境：{venv_dir}")
        run(python_cmd + ["-m", "venv", str(venv_dir)])
    run([str(py), "-m", "pip", "install", "--upgrade", "pip", "wheel", "setuptools"])
    log("安装打包工具（PyInstaller）")
    run([str(py), "-m", "pip", "install", "-r", str(PACKAGING_DIR / "requirements-build.txt")])
    log("安装项目与运行依赖（PySide6 / NumPy / Pillow / OpenCV）到构建环境")
    run([str(py), "-m", "pip", "install", "--no-build-isolation", str(ROOT)])
    return py


def _ffmpeg_binary_names(target: str) -> tuple[str, str]:
    if target == "windows":
        return "ffmpeg.exe", "ffprobe.exe"
    return "ffmpeg", "ffprobe"


def stage_native_ffmpeg(target: str, arch: str) -> Path:
    """为本机 PyInstaller 构建准备 ffmpeg/ffprobe：环境变量/内置缓存/系统 PATH。"""
    ff_name, fp_name = _ffmpeg_binary_names(target)
    dest = BUILD_DIR / "ffmpeg" / f"{target}-{arch}"
    env_dir = os.environ.get("QCORE_FFMPEG_DIR", "").strip()
    found: list[Path] = []
    for base, exe_name in (("ffmpeg", ff_name), ("ffprobe", fp_name)):
        candidates: list[Path] = []
        env_direct = os.environ.get(f"QCORE_{base.upper()}", "").strip()
        if env_direct:
            candidates.append(Path(env_direct))
        if env_dir:
            candidates.append(Path(env_dir) / exe_name)
        cached = CACHE_DIR / "ffmpeg" / f"{target}-{arch}" / exe_name
        candidates.append(cached)
        source = next((p for p in candidates if p.is_file()), None)
        if source is None:
            which_name = "ffprobe" if base == "ffprobe" else "ffmpeg"
            found_which = shutil.which(which_name)
            if found_which:
                source = Path(found_which)
        if source is None:
            raise SystemExit(
                f"打包需要 {exe_name}：请安装 ffmpeg，或设置 QCORE_FFMPEG_DIR 指向包含 ffmpeg/ffprobe 的目录"
            )
        found.append(source)
    if dest.exists():
        shutil.rmtree(dest, ignore_errors=True)
    dest.mkdir(parents=True, exist_ok=True)
    for source in found:
        target_path = dest / source.name
        if target_path.exists():
            continue
        shutil.copy2(source, target_path)
        target_path.chmod(target_path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    if target == "macos" and shutil.which("otool") and shutil.which("install_name_tool"):
        _relocate_macos_ffmpeg(dest)
    return dest


def _otool_dependencies(binary: Path) -> list[str]:
    proc = subprocess.run(["otool", "-L", str(binary)], capture_output=True, text=True)
    if proc.returncode != 0:
        return []
    deps: list[str] = []
    for line in proc.stdout.splitlines()[1:]:
        dep = line.strip().split(" (compatibility", 1)[0].strip()
        if dep and not dep.startswith(("/usr/lib/", "/System/Library/")):
            deps.append(dep)
    return deps


def _relocate_macos_ffmpeg(stage_dir: Path) -> None:
    """递归复制 ffmpeg/ffprobe 的非系统动态库，并用 install_name_tool 改为 @loader_path 相对引用。"""
    lib_dir = stage_dir / "lib"
    lib_dir.mkdir(parents=True, exist_ok=True)
    binaries = [stage_dir / "ffmpeg", stage_dir / "ffprobe"]
    queue: list[tuple[Path, bool]] = [(p, False) for p in binaries if p.is_file()]
    copied: dict[str, str] = {}
    seen_files: set[str] = set()
    processed: list[Path] = []
    while queue:
        target, is_lib = queue.pop(0)
        key = str(target.resolve()) if target.exists() else str(target)
        if key in seen_files:
            continue
        seen_files.add(key)
        target.chmod(target.stat().st_mode | stat.S_IWUSR | stat.S_IXUSR | stat.S_IRUSR)
        if is_lib:
            subprocess.run(["install_name_tool", "-id", f"@loader_path/{target.name}", str(target)],
                           capture_output=True)
        deps = _otool_dependencies(target)
        prefix = "@loader_path/" if is_lib else "@loader_path/lib/"
        for dep in deps:
            name = Path(dep).name
            new_ref = f"{prefix}{name}"
            dep_path = Path(dep)
            if dep.startswith("@loader_path/") or dep.startswith("@rpath/") or dep.startswith("@executable_path/"):
                continue
            if not dep_path.is_file():
                continue
            bundled = lib_dir / name
            if name not in copied:
                shutil.copy2(dep_path, bundled)
                bundled.chmod(bundled.stat().st_mode | stat.S_IWUSR | stat.S_IXUSR | stat.S_IRUSR)
                copied[name] = new_ref
                queue.append((bundled, True))
            subprocess.run(["install_name_tool", "-change", dep, new_ref, str(target)],
                           capture_output=True)
        processed.append(target)
    if processed and shutil.which("codesign"):
        for lib in sorted(lib_dir.glob("*.dylib")):
            subprocess.run(["codesign", "--force", "--sign", "-", str(lib)],
                           capture_output=True, check=False)
        for binary in binaries:
            if binary.is_file():
                subprocess.run(["codesign", "--force", "--sign", "-", str(binary)],
                               capture_output=True, check=False)
    log(f"macOS ffmpeg 动态库随包整理完成：{len(copied)} 个依赖库")


def _verify_native_bundle_tools(artifact: Path, target: str) -> None:
    ff_name, fp_name = _ffmpeg_binary_names(target)
    found_tools: set[str] = set()
    found_cv2 = False
    for item in artifact.rglob("*"):
        if item.is_dir():
            if item.name == "cv2":
                found_cv2 = True
            continue
        if item.parent.name == "ffmpeg" and item.name in (ff_name, fp_name):
            found_tools.add(item.name)
            if os.name != "nt":
                try:
                    item.chmod(item.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
                except OSError:
                    pass
        if item.name == "cv2" or item.name.startswith("cv2.") or item.name.startswith("cv2-"):
            found_cv2 = True
    missing = []
    if ff_name not in found_tools:
        missing.append(f"ffmpeg/{ff_name}")
    if fp_name not in found_tools:
        missing.append(f"ffmpeg/{fp_name}")
    if not found_cv2:
        missing.append("cv2（OpenCV）")
    if missing:
        raise SystemExit("应用产物校验失败，缺少：" + "、".join(missing))
    log("产物包含 ffmpeg/ffprobe 与 OpenCV（cv2）")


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


def build_native(py: Path, target: str, arch: str, out_base: Path) -> Path:
    """使用 PyInstaller 构建当前主机与架构匹配的独立应用。"""
    out_dir = out_base
    work_dir = BUILD_DIR / f"{target}-{arch}"
    artifact_name = "QcoreToolkit.app" if target == "macos" else "QcoreToolkit"
    # 只清理当前架构产物，保留同目录下其他架构的压缩包/目录
    stale_artifact = out_dir / artifact_name
    if stale_artifact.exists():
        log(f"清理旧产物：{stale_artifact}")
        shutil.rmtree(stale_artifact, ignore_errors=True)
    if work_dir.exists():
        shutil.rmtree(work_dir, ignore_errors=True)
    out_dir.mkdir(parents=True, exist_ok=True)
    work_dir.mkdir(parents=True, exist_ok=True)

    ffmpeg_stage = stage_native_ffmpeg(target, arch)
    env = pyinstaller_env()
    env["QCORE_FFMPEG_DIR"] = str(ffmpeg_stage)
    cmd = [
        str(py), "-m", "PyInstaller",
        "--noconfirm", "--clean",
        "--distpath", str(out_dir),
        "--workpath", str(work_dir),
        str(PACKAGING_DIR / "QcoreToolkit.spec"),
    ]
    run(cmd, cwd=ROOT, env=env)

    if target == "macos":
        app = out_dir / "QcoreToolkit.app"
        if not app.exists():
            raise SystemExit(f"打包失败：未生成 {app}")
        _verify_native_bundle_tools(app, target)
        if shutil.which("codesign"):
            log("Ad-hoc 签名应用")
            run(["codesign", "--force", "--deep", "--sign", "-", str(app)], check=False)
        exe = app / "Contents" / "MacOS" / "QcoreToolkit"
        if exe.exists():
            log("验证应用可执行文件版本")
            run([str(exe), "--version"], check=False)
        return app

    if target == "windows":
        folder = out_dir / "QcoreToolkit"
        exe = folder / "QcoreToolkit.exe"
        if not exe.exists():
            raise SystemExit(f"打包失败：未生成 {exe}")
        _verify_native_bundle_tools(folder, target)
        return folder

    folder = out_dir / "QcoreToolkit"
    exe = folder / "QcoreToolkit"
    if not exe.exists():
        raise SystemExit(f"打包失败：未生成 {exe}")
    _verify_native_bundle_tools(folder, target)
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
    req = urllib.request.Request(url, headers={"User-Agent": "qcore-toolkit-packager/1.0"})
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
    spec_file = CACHE_DIR / f"runtime-spec-{target}-{arch}.txt"
    spec_file.parent.mkdir(parents=True, exist_ok=True)
    wheel_pyside = (target, arch) in PIP_PYSIDE6_PLATFORMS
    if (target, arch) not in CONDA_PYSIDE6_PLATFORMS and not wheel_pyside:
        raise SystemExit(f"当前未找到 {target}/{arch} 的 PySide6 运行时来源")
    py_version = runtime_python_version(target, arch)
    specs = [f"python={py_version}"]
    if not wheel_pyside:
        specs.append("pyside6")
    specs.extend(["numpy", "pillow", "py-opencv", "ffmpeg"])
    if wheel_pyside:
        specs.append("pip")
    spec_file.write_text("\n".join(specs) + "\n", encoding="utf-8")
    log(f"创建目标平台运行时（{plat}，Python {py_version} + PySide6 + NumPy + Pillow + OpenCV + ffmpeg）")
    run([
        str(mm), "create", "--yes", "--no-rc", "--platform", plat,
        "--prefix", str(runtime_dir), "-c", "conda-forge",
        "--file", str(spec_file),
    ], env=env)
    if wheel_pyside:
        _install_pypi_pyside(target, arch, runtime_dir)
    # 清理 conda 元数据与缓存，只保留运行所需文件
    for rel in ("conda-meta", "pkgs", "conda_env"):
        item = runtime_dir / rel
        if item.exists():
            shutil.rmtree(item, ignore_errors=True)


def _install_pypi_pyside(target: str, arch: str, runtime_dir: Path) -> None:
    """conda-forge 未提供 PySide6 的架构（当前为 Windows arm64）从 PyPI 安装目标平台轮子。"""
    key = (target, arch)
    pip_platform = PIP_PYSIDE6_PLATFORMS.get(key)
    if pip_platform is None:
        raise SystemExit(f"不支持的 PyPI PySide6 平台：{target}/{arch}")
    site_packages = _runtime_site_packages(runtime_dir)
    if site_packages is None:
        raise SystemExit(f"运行时中未找到 site-packages，无法安装 PySide6：{runtime_dir}")
    py_version = runtime_python_version(target, arch)
    abi = f"cp{py_version.replace('.', '')}"
    log(f"从 PyPI 安装 PySide6-Essentials {PYSIDE6_VERSION}（{pip_platform} / {abi}）")
    run([
        sys.executable, "-m", "pip", "install",
        "--disable-pip-version-check", "--no-warn-script-location", "--upgrade",
        "--target", str(site_packages),
        "--platform", pip_platform,
        "--python-version", py_version,
        "--implementation", "cp",
        "--abi", abi,
        "--only-binary=:all:",
        # GUI 只使用 QtCore/QtGui/QtWidgets，安装 Essentials 即可，避免带入体积很大的 Addons/WebEngine
        f"PySide6-Essentials=={PYSIDE6_VERSION}",
    ])


def _copy_project(source: Path, dest: Path) -> None:
    ignore = shutil.ignore_patterns("__pycache__", "*.pyc", "*.pyo", "*.pyd")
    shutil.copytree(source, dest, ignore=ignore)


LAUNCH_HOOK = '''"""Qcore 工具集独立运行时启动钩子（由 .pth 自动导入）。"""

import os
import sys
from pathlib import Path


def _launch_if_renamed():
    exe = Path(sys.executable)
    if exe.stem.lower() != "qcoretoolkit":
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

# macOS arm64e.x1 原生启动器：主进程为 arm64e.x1 Mach-O，只链接系统库，
# 负责定位 .app 内的 Resources 并 exec arm64 兼容运行时中的 Python。
MACOS_X1_LAUNCHER_C = r'''#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    char exe[PATH_MAX];
    uint32_t size = sizeof(exe);
    if (_NSGetExecutablePath(exe, &size) != 0) {
        return 127;
    }
    char resolved[PATH_MAX];
    if (realpath(exe, resolved) == NULL) {
        snprintf(resolved, sizeof(resolved), "%s", exe);
    }
    char *slash = strrchr(resolved, '/');
    if (slash == NULL) {
        return 127;
    }
    *slash = '\0';

    char python[PATH_MAX];
    char script[PATH_MAX];
    snprintf(python, sizeof(python), "%s/../Resources/runtime/bin/python3", resolved);
    snprintf(script, sizeof(script), "%s/../Resources/app/run_gui.py", resolved);

    char **args = (char **)calloc((size_t)argc + 2, sizeof(char *));
    if (args == NULL) {
        return 127;
    }
    args[0] = python;
    args[1] = script;
    for (int i = 1; i < argc; i++) {
        args[i + 1] = argv[i];
    }
    args[argc + 1] = NULL;
    setenv("PYTHONUTF8", "1", 1);
    execv(python, args);
    perror("QcoreToolkit execv");
    return 127;
}
'''


def _build_macos_x1_launcher(path: Path) -> None:
    """编译 arm64e.x1 原生启动器（需要 macOS 27 SDK / Xcode 27 的 clang）。"""
    if sys.platform != "darwin":
        raise SystemExit("macOS arm64e.x1 启动器需要使用 macOS + Xcode 27 工具链构建")
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="qcore-x1-launcher-") as tmp:
        src = Path(tmp) / "launcher.c"
        src.write_text(MACOS_X1_LAUNCHER_C, encoding="utf-8")
        xcrun = shutil.which("xcrun")
        if xcrun:
            cmd = [xcrun, "--sdk", "macosx", "clang"]
        else:
            clang = shutil.which("clang")
            if not clang:
                raise SystemExit("未找到 clang，无法构建 macOS arm64e.x1 启动器")
            cmd = [clang]
        cmd += [
            "-arch", "arm64e.x1",
            "-mmacosx-version-min=27.0",
            "-O2", "-Wall", "-Wextra",
            "-o", str(path), str(src),
        ]
        run(cmd, cwd=ROOT)
    path.chmod(0o755)

WINDOWS_BAT = '''@echo off
rem Qcore 工具集（自带 Python + PySide6 运行时，无需安装环境）
start "" "%~dp0runtime\\QcoreToolkit.exe" %*
'''

def macos_info_plist(min_os: str = "10.15") -> str:
    version = read_app_version()
    return f'''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Qcore Toolkit</string>
    <key>CFBundleDisplayName</key><string>Qcore 工具集</string>
    <key>CFBundleIdentifier</key><string>com.qcorescankit.toolkit</string>
    <key>CFBundleExecutable</key><string>QcoreToolkit</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>{version}</string>
    <key>CFBundleVersion</key><string>{version}</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSMinimumSystemVersion</key><string>{min_os}</string>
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
    for lib_dir in (runtime_dir / "lib", runtime_dir / "usr" / "lib"):
        if lib_dir.exists():
            candidates.extend(sorted(lib_dir.glob("python*/site-packages")))
    for candidate in candidates:
        if candidate.exists():
            return candidate
    return None


def _runtime_ffmpeg_dir(runtime_dir: Path, target: str) -> Path | None:
    names = _ffmpeg_binary_names(target)
    for sub in ("bin", "usr/bin", "Library/bin"):
        directory = runtime_dir / sub
        if all((directory / name).is_file() for name in names):
            return directory
    return None


def _runtime_has_cv2(runtime_dir: Path) -> bool:
    site = _runtime_site_packages(runtime_dir)
    if site is None:
        return False
    if (site / "cv2").exists():
        return True
    return any(site.glob("cv2*.so")) or any(site.glob("cv2*.pyd"))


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


# --------------------------------------------------------------------------- Linux musl / Alpine 运行时（APK 静态组装）
ALPINE_RUNTIME_ROOTS = [
    "python3",
    "py3-numpy",
    "py3-pillow",
    "py3-opencv",
    "ffmpeg",
    "py3-pyside6",
    "py3-shiboken6",
    "qt6-qtbase",
    "qt6-qtbase-x11",
    "fontconfig",
    "ca-certificates-bundle",
    "font-dejavu",
]
# py3-pyside6 的 APK 元数据依赖包含 3D/WebEngine 等全部 Qt 模块，py3-shiboken6 包含 clang 生成器；
# 这里只安装主包，再由 ELF NEEDED 校验补全实际运行所需的最小动态库集合。
ALPINE_SKIP_DEP_EXPANSION = {"py3-pyside6", "py3-shiboken6"}
_ALPINE_BAD_PROVIDER_SUFFIXES = (
    "-dev", "-dbg", "-doc", "-static", "-headers", "-openrc", "-completion", "-copyright",
)

DEFAULT_MUSL_FONTS_CONF = '''<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
    <dir>/usr/share/fonts</dir>
    <dir>/usr/local/share/fonts</dir>
    <dir prefix="relative">../../usr/share/fonts</dir>
    <include ignore_missing="yes">conf.d</include>
    <cachedir prefix="xdg">fontconfig</cachedir>
</fontconfig>
'''


def _alpine_cache_dir(arch: str) -> Path:
    return CACHE_DIR / "alpine" / ALPINE_BRANCH / alpine_arch(arch)


def _download_file(url: str, dest: Path, timeout: int = 180) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists() and dest.stat().st_size > 0:
        return
    tmp = dest.with_name(dest.name + ".part")
    req = urllib.request.Request(url, headers={"User-Agent": "qcore-toolkit-packager/1.0"})
    with urllib.request.urlopen(req, timeout=timeout) as resp, open(tmp, "wb") as fh:
        shutil.copyfileobj(resp, fh)
    tmp.replace(dest)


def _load_alpine_index(arch: str) -> tuple[dict[str, dict], dict[str, list[str]]]:
    """读取（并缓存）Alpine main/community 的 APKINDEX，返回包信息与 provides 索引。"""
    branch = ALPINE_BRANCH
    a_arch = alpine_arch(arch)
    cache_dir = _alpine_cache_dir(arch)
    packages: dict[str, dict] = {}
    provides: dict[str, list[str]] = {}
    for repo in ("main", "community"):
        tar_path = cache_dir / f"APKINDEX-{repo}.tar.gz"
        url = f"{ALPINE_MIRROR}/{branch}/{repo}/{a_arch}/APKINDEX.tar.gz"
        try:
            _download_file(url, tar_path)
        except Exception as exc:  # noqa: BLE001
            raise SystemExit(f"下载 Alpine APKINDEX 失败：{url}（{exc}）") from None
        with tarfile.open(tar_path, "r:gz") as tf:
            member = next((m for m in tf.getmembers() if posixpath.basename(m.name) == "APKINDEX"), None)
            if member is None:
                raise SystemExit(f"Alpine APKINDEX 缺少 APKINDEX 条目：{tar_path}")
            src = tf.extractfile(member)
            if src is None:
                raise SystemExit(f"无法读取 Alpine APKINDEX：{tar_path}")
            text = src.read().decode("utf-8", "ignore")
        for block in text.strip().split("\n\n"):
            data: dict[str, str] = {}
            for line in block.splitlines():
                if ":" in line:
                    key, value = line.split(":", 1)
                    data[key] = value
            name = data.get("P")
            if not name:
                continue
            data["_repo"] = repo
            packages[name] = data
            for provided in data.get("p", "").split():
                virtual = provided.split("=", 1)[0]
                provides.setdefault(virtual, []).append(name)
    return packages, provides


def _alpine_version_key(version: str) -> tuple:
    return tuple((0, int(part)) if part.isdigit() else (1, part) for part in re.findall(r"\d+|[A-Za-z]+", version or ""))


def _alpine_provider_score(name: str, packages: dict[str, dict]) -> tuple:
    data = packages[name]
    bad = 1 if any(name.endswith(suffix) for suffix in _ALPINE_BAD_PROVIDER_SUFFIXES) else 0
    repo_rank = 0 if data.get("_repo") == "main" else 1
    return (bad, repo_rank, _alpine_version_key(data.get("V", "")))


def _resolve_alpine_name(token: str, packages: dict[str, dict], provides: dict[str, list[str]]) -> str | None:
    raw = token.strip()
    if not raw or raw.startswith("!"):
        return None
    name = re.split(r"[<>=~]", raw, maxsplit=1)[0]
    if name in packages:
        return name
    candidates = provides.get(name)
    if not candidates:
        return None
    return max(candidates, key=lambda item: _alpine_provider_score(item, packages))


def _resolve_alpine_packages(
    roots: list[str],
    packages: dict[str, dict],
    provides: dict[str, list[str]],
) -> list[str]:
    selected: list[str] = []
    seen: set[str] = set()
    missing: list[str] = []

    def add(name: str) -> None:
        if name in seen:
            return
        seen.add(name)
        selected.append(name)
        if name in ALPINE_SKIP_DEP_EXPANSION:
            return
        for token in packages[name].get("D", "").split():
            if token.startswith("!"):
                continue
            dep = _resolve_alpine_name(token, packages, provides)
            if dep is None:
                missing.append(f"{token}（来自 {name}）")
                continue
            add(dep)

    for root in roots:
        resolved = _resolve_alpine_name(root, packages, provides)
        if resolved is None:
            if root in ("font-dejavu", "ca-certificates-bundle"):
                # 可选字体/证书包缺失时不影响核心运行时
                log(f"Alpine 仓库缺少可选包，跳过：{root}")
                continue
            raise SystemExit(f"Alpine 仓库中找不到运行时包：{root}（{ALPINE_BRANCH}）")
        add(resolved)
    if missing:
        raise SystemExit("Alpine 依赖解析失败，缺少：\n  " + "\n  ".join(sorted(set(missing))[:20]))
    return selected


def _download_alpine_packages(arch: str, names: list[str], packages: dict[str, dict]) -> list[Path]:
    branch = ALPINE_BRANCH
    a_arch = alpine_arch(arch)
    cache_dir = _alpine_cache_dir(arch) / "pkgs"
    files: list[Path] = []
    todo: list[tuple[str, str, Path]] = []
    for name in names:
        data = packages[name]
        filename = f"{name}-{data['V']}.apk"
        dest = cache_dir / filename
        url = f"{ALPINE_MIRROR}/{branch}/{data['_repo']}/{a_arch}/{filename}"
        files.append(dest)
        if not (dest.exists() and dest.stat().st_size > 0):
            todo.append((name, url, dest))
    if todo:
        log(f"下载 Alpine {branch}/{a_arch} 运行时包：{len(todo)} 个（共 {len(names)} 个，缓存命中 {len(names) - len(todo)} 个）")
        done = 0
        with ThreadPoolExecutor(max_workers=8) as pool:
            futures = {pool.submit(_download_file, url, dest): (name, url) for name, url, dest in todo}
            for future in as_completed(futures):
                name, url = futures[future]
                try:
                    future.result()
                except Exception as exc:  # noqa: BLE001
                    raise SystemExit(f"下载 Alpine 包失败：{name}（{url}）：{exc}") from None
                done += 1
                if done == len(todo) or done % 25 == 0:
                    log(f"Alpine 包下载进度：{done}/{len(todo)}")
    return files


def _safe_runtime_parts(name: str) -> list[str] | None:
    raw = name
    while raw.startswith("./"):
        raw = raw[2:]
    if not raw or raw.startswith("/"):
        return None
    if "/" not in raw and raw.startswith("."):
        return None
    parts = [p for p in raw.split("/") if p not in ("", ".")]
    if not parts or any(p == ".." for p in parts):
        return None
    return parts


def _extract_alpine_apk(
    apk_path: Path,
    runtime_dir: Path,
    pending_symlinks: list[tuple[Path, str]],
    pending_hardlinks: list[tuple[Path, Path]],
) -> None:
    with tarfile.open(apk_path, "r:gz") as tf:
        for member in tf.getmembers():
            parts = _safe_runtime_parts(member.name)
            if parts is None:
                continue
            target_path = runtime_dir.joinpath(*parts)
            if member.isdir():
                target_path.mkdir(parents=True, exist_ok=True)
                try:
                    os.chmod(target_path, (member.mode & 0o777) or 0o755)
                except OSError:
                    pass
            elif member.issym():
                link = member.linkname
                if link.startswith("/"):
                    link = posixpath.relpath(link.lstrip("/"), posixpath.dirname("/".join(parts)))
                pending_symlinks.append((target_path, link))
            elif member.islnk():
                linkname = member.linkname
                while linkname.startswith("./"):
                    linkname = linkname[2:]
                link_parts = [p for p in linkname.lstrip("/").split("/") if p not in ("", ".")]
                if link_parts and ".." not in link_parts:
                    pending_hardlinks.append((target_path, runtime_dir.joinpath(*link_parts)))
            elif member.isfile():
                target_path.parent.mkdir(parents=True, exist_ok=True)
                if target_path.is_symlink():
                    target_path.unlink()
                if target_path.exists():
                    try:
                        target_path.unlink()
                    except OSError:
                        pass
                src = tf.extractfile(member)
                if src is None:
                    continue
                with open(target_path, "wb") as dst:
                    shutil.copyfileobj(src, dst)
                mode = member.mode & 0o777
                if mode:
                    try:
                        os.chmod(target_path, mode)
                    except OSError:
                        pass


def _materialize_alpine_links(
    runtime_dir: Path,
    pending_symlinks: list[tuple[Path, str]],
    pending_hardlinks: list[tuple[Path, Path]],
) -> None:
    for link_path, target in pending_symlinks:
        link_path.parent.mkdir(parents=True, exist_ok=True)
        if link_path.exists() or link_path.is_symlink():
            if link_path.is_dir() and not link_path.is_symlink():
                shutil.rmtree(link_path)
            else:
                link_path.unlink()
        try:
            os.symlink(target, link_path)
        except OSError:
            # Windows 等不允许创建符号链接的主机：回退复制实际目标
            resolved = (link_path.parent / target).resolve()
            if resolved.is_dir():
                shutil.copytree(resolved, link_path)
            elif resolved.exists():
                shutil.copy2(resolved, link_path)
    for link_path, source in pending_hardlinks:
        if link_path.exists() or link_path.is_symlink():
            continue
        link_path.parent.mkdir(parents=True, exist_ok=True)
        try:
            os.link(source, link_path)
        except OSError:
            if source.exists():
                shutil.copy2(source, link_path)


def _elf_needed(path: Path) -> list[str]:
    """解析 ELF 的 DT_NEEDED（支持 32/64 位与大小端），非 ELF 返回空列表。"""
    try:
        with open(path, "rb") as fh:
            head = fh.read(64)
            if len(head) < 52 or head[:4] != b"\x7fELF":
                return []
            fh.seek(0)
            data = fh.read()
    except OSError:
        return []
    try:
        ei_class = data[4]
        ei_data = data[5]
        endian = "<" if ei_data == 1 else ">"
        is64 = ei_class == 2
        load_segments: list[tuple[int, int, int]] = []
        dyn_off: int | None = None
        dyn_size = 0
        if is64:
            if len(data) < 64:
                return []
            e_phoff = struct.unpack_from(endian + "Q", data, 32)[0]
            e_phentsize, e_phnum = struct.unpack_from(endian + "HH", data, 54)
            for i in range(e_phnum):
                off = e_phoff + i * e_phentsize
                if off + 56 > len(data):
                    break
                p_type = struct.unpack_from(endian + "I", data, off)[0]
                if p_type == 1:
                    p_offset = struct.unpack_from(endian + "Q", data, off + 8)[0]
                    p_vaddr = struct.unpack_from(endian + "Q", data, off + 16)[0]
                    p_filesz = struct.unpack_from(endian + "Q", data, off + 32)[0]
                    load_segments.append((p_vaddr, p_filesz, p_offset))
                elif p_type == 2:
                    dyn_off = struct.unpack_from(endian + "Q", data, off + 8)[0]
                    dyn_size = struct.unpack_from(endian + "Q", data, off + 32)[0]
            entry_fmt = endian + "QQ"
            entry_size = 16
        else:
            if len(data) < 52:
                return []
            e_phoff = struct.unpack_from(endian + "I", data, 28)[0]
            e_phentsize, e_phnum = struct.unpack_from(endian + "HH", data, 42)
            for i in range(e_phnum):
                off = e_phoff + i * e_phentsize
                if off + 32 > len(data):
                    break
                p_type = struct.unpack_from(endian + "I", data, off)[0]
                if p_type == 1:
                    p_offset = struct.unpack_from(endian + "I", data, off + 4)[0]
                    p_vaddr = struct.unpack_from(endian + "I", data, off + 8)[0]
                    p_filesz = struct.unpack_from(endian + "I", data, off + 16)[0]
                    load_segments.append((p_vaddr, p_filesz, p_offset))
                elif p_type == 2:
                    dyn_off = struct.unpack_from(endian + "I", data, off + 4)[0]
                    dyn_size = struct.unpack_from(endian + "I", data, off + 16)[0]
            entry_fmt = endian + "II"
            entry_size = 8
        if dyn_off is None or dyn_size <= 0:
            return []
        entries: list[tuple[int, int]] = []
        for pos in range(dyn_off, min(dyn_off + dyn_size, len(data) - entry_size + 1), entry_size):
            tag, value = struct.unpack_from(entry_fmt, data, pos)
            if tag == 0:
                break
            entries.append((tag, value))
        strtab_addr = next((value for tag, value in entries if tag == 5), None)
        if strtab_addr is None:
            return []
        strtab_off = None
        for p_vaddr, p_filesz, p_offset in load_segments:
            if p_vaddr <= strtab_addr < p_vaddr + p_filesz:
                strtab_off = p_offset + (strtab_addr - p_vaddr)
                break
        if strtab_off is None:
            return []
        needed: list[str] = []
        for tag, value in entries:
            if tag != 1:
                continue
            start = strtab_off + value
            if start >= len(data):
                continue
            end = data.find(b"\x00", start)
            if end < 0:
                continue
            needed.append(data[start:end].decode("utf-8", "replace"))
        return needed
    except Exception:  # noqa: BLE001
        return []


def _is_musl_scan_candidate(path: Path) -> bool:
    if path.suffix in (".py", ".pyi", ".h", ".c", ".cpp", ".txt", ".json", ".xml", ".conf", ".png", ".svg", ".qml", ".qm"):
        return False
    return True


def _iter_musl_elf_files(runtime_dir: Path):
    for path in runtime_dir.rglob("*"):
        if not (path.is_file() or path.is_symlink()):
            continue
        try:
            rel = path.relative_to(runtime_dir).as_posix()
        except ValueError:
            continue
        if not _is_musl_scan_candidate(path):
            continue
        # 只校验应用实际运行的 Python 解释器，跳过 usr/bin 下的 shiboken6/xsltproc 等构建工具可执行文件
        # （它们会额外链接 libclang/libxslt 等生成期依赖，运行 GUI 并不需要）。
        if rel.startswith("usr/bin/") and not path.name.startswith("python3"):
            continue
        if rel.startswith("usr/lib/qt6/libexec/"):
            continue
        if rel.startswith("usr/lib/python") and "/site-packages/" in rel:
            after = rel.split("/site-packages/", 1)[1]
            top = after.split("/", 1)[0]
            if top == "PySide6":
                if not path.name.startswith(("QtCore", "QtGui", "QtWidgets", "libpyside6", "shiboken6")):
                    continue
            elif top not in ("numpy", "PIL", "shiboken6"):
                continue
        yield path


def _find_missing_musl_elf_deps(runtime_dir: Path) -> dict[str, str]:
    available = set()
    for path in runtime_dir.rglob("*"):
        if path.is_file() or path.is_symlink():
            if path.exists():
                available.add(path.name)
    missing: dict[str, str] = {}
    for path in _iter_musl_elf_files(runtime_dir):
        for lib in _elf_needed(path):
            if lib in available or lib.startswith("linux-vdso"):
                continue
            missing.setdefault(lib, path.relative_to(runtime_dir).as_posix())
    return missing


def install_alpine_runtime(arch: str, runtime_dir: Path) -> None:
    """从 Alpine 官方 APK 仓库静态组装 musl Linux 运行时（支持七种 CPU 架构）。"""
    a_arch = alpine_arch(arch)
    branch = ALPINE_BRANCH
    log(f"准备 Alpine Linux（musl）运行时：{branch}/{a_arch}，Python/PySide6/NumPy/Pillow")
    packages, provides = _load_alpine_index(arch)
    roots = [name for name in ALPINE_RUNTIME_ROOTS if name in packages]
    selected = _resolve_alpine_packages(roots, packages, provides)
    selected_set = set(selected)
    runtime_dir.mkdir(parents=True, exist_ok=True)
    pending_symlinks: list[tuple[Path, str]] = []
    pending_hardlinks: list[tuple[Path, Path]] = []

    def download_and_extract(names: list[str]) -> None:
        apk_paths = _download_alpine_packages(arch, names, packages)
        for apk_path in apk_paths:
            _extract_alpine_apk(apk_path, runtime_dir, pending_symlinks, pending_hardlinks)
        _materialize_alpine_links(runtime_dir, pending_symlinks, pending_hardlinks)
        pending_symlinks.clear()
        pending_hardlinks.clear()

    download_and_extract(selected)
    for attempt in range(6):
        missing = _find_missing_musl_elf_deps(runtime_dir)
        if not missing:
            break
        additions: list[str] = []
        for soname in sorted(missing):
            provider = _resolve_alpine_name(f"so:{soname}", packages, provides)
            if provider and provider not in selected_set and provider not in additions:
                additions.append(provider)
        if not additions:
            raise SystemExit(
                "Alpine musl 运行时缺少动态库：\n  " +
                "\n  ".join(f"{lib}（需要者 {src}）" for lib, src in sorted(missing.items())[:20])
            )
        log(f"补充 Alpine 动态库依赖（第 {attempt + 1} 轮）：{', '.join(additions)}")
        new_names = [n for n in _resolve_alpine_packages(additions, packages, provides) if n not in selected_set]
        if not new_names:
            raise SystemExit("Alpine 动态库依赖补充失败：" + ", ".join(sorted(missing)))
        selected_set.update(new_names)
        download_and_extract(new_names)

    # 生成兼容宿主机字体目录与运行时自带字体的 fontconfig 配置
    fonts_dir = runtime_dir / "etc" / "fonts"
    fonts_dir.mkdir(parents=True, exist_ok=True)
    (fonts_dir / "fonts.conf").write_text(DEFAULT_MUSL_FONTS_CONF, encoding="utf-8")

    # 确保 /usr/bin/python3 可用
    py3 = runtime_dir / "usr" / "bin" / "python3"
    if not py3.exists():
        candidates = sorted(
            p for p in (runtime_dir / "usr" / "bin").glob("python3.*")
            if p.is_file() and not p.name.endswith("-config")
        )
        if candidates:
            try:
                os.symlink(candidates[0].name, py3)
            except OSError:
                shutil.copy2(candidates[0], py3)


def _find_musl_runtime_paths(runtime_dir: Path) -> tuple[Path, Path, Path]:
    """返回 musl 启动器需要的 (ld-musl loader, python 可执行文件, Qt 插件根目录)。"""
    loaders = []
    for base in (runtime_dir / "lib", runtime_dir / "usr" / "lib"):
        if base.exists():
            loaders.extend(sorted(base.glob("ld-musl-*.so.1")))
    loaders = [p for p in loaders if p.exists()]
    if not loaders:
        raise SystemExit(f"Alpine 运行时缺少 musl 动态加载器：{runtime_dir}")
    loader = loaders[0]

    python_candidates = [runtime_dir / "usr" / "bin" / "python3"]
    python_candidates.extend(sorted(
        p for p in (runtime_dir / "usr" / "bin").glob("python3.*")
        if p.is_file() and not p.name.endswith("-config")
    ))
    python = next((p for p in python_candidates if p.exists()), None)
    if python is None:
        raise SystemExit(f"Alpine 运行时缺少 Python 解释器：{runtime_dir}")

    plugin_candidates = [
        runtime_dir / "usr" / "lib" / "qt6" / "plugins",
        runtime_dir / "usr" / "lib" / "qt6",
        runtime_dir / "usr" / "plugins",
    ]
    plugin_root = next((p for p in plugin_candidates if (p / "platforms" / "libqxcb.so").exists()), None)
    if plugin_root is None:
        matches = list(runtime_dir.rglob("platforms/libqxcb.so"))
        if matches:
            plugin_root = matches[0].parent.parent
    if plugin_root is None:
        raise SystemExit(f"Alpine 运行时缺少 Qt xcb 平台插件：{runtime_dir}")
    return loader, python, plugin_root


def _musl_launcher_script(runtime_dir: Path) -> str:
    loader, python, plugin_root = _find_musl_runtime_paths(runtime_dir)

    def rel(path: Path) -> str:
        return path.relative_to(runtime_dir).as_posix()

    extra_lines = []
    xkb_root = runtime_dir / "usr" / "share" / "X11" / "xkb"
    if xkb_root.exists():
        extra_lines.append('export QT_XKB_CONFIG_ROOT="$RT/usr/share/X11/xkb"')
    fonts_root = runtime_dir / "usr" / "share" / "fonts"
    if fonts_root.exists():
        extra_lines.append('export QT_QPA_FONTDIR="$RT/usr/share/fonts"')
    extra = "\n".join(extra_lines) + ("\n" if extra_lines else "")
    return f'''#!/bin/sh
DIR="$(cd "$(dirname "$0")" && pwd)"
RT="$DIR/runtime"
export PYTHONUTF8=1
export PYTHONNOUSERSITE=1
export PYTHONHOME="$RT/usr"
export LD_LIBRARY_PATH="$RT/lib:$RT/usr/lib"
export QT_PLUGIN_PATH="$RT/{rel(plugin_root)}"
export QT_QPA_PLATFORM_PLUGIN_PATH="$RT/{rel(plugin_root / 'platforms')}"
export FONTCONFIG_PATH="$RT/etc/fonts"
export FONTCONFIG_FILE="$RT/etc/fonts/fonts.conf"
if [ -f "$RT/etc/ssl/certs/ca-certificates.crt" ]; then
    export SSL_CERT_FILE="$RT/etc/ssl/certs/ca-certificates.crt"
fi
{extra}exec "$RT/{rel(loader)}" "$RT/{rel(python)}" "$DIR/app/run_gui.py" "$@"
'''


def verify_musl_bundle(artifact: Path, arch: str) -> None:
    bundle = artifact
    runtime = bundle / "runtime"
    launcher = bundle / "QcoreToolkit"
    if not launcher.is_file():
        raise SystemExit(f"Alpine musl 产物缺少启动器：{launcher}")
    if not (runtime / "etc" / "fonts" / "fonts.conf").is_file():
        raise SystemExit("Alpine musl 产物缺少 fontconfig 配置")
    loader, python, plugin_root = _find_musl_runtime_paths(runtime)
    if not (plugin_root / "platforms" / "libqxcb.so").exists():
        raise SystemExit("Alpine musl 产物缺少 Qt 平台插件 platforms/libqxcb.so")
    _verify_binary_arch(loader, arch, "musl 动态加载器")
    _verify_binary_arch(python, arch, "Alpine 运行时 Python")
    site = _runtime_site_packages(runtime)
    if site is None:
        raise SystemExit(f"Alpine musl 运行时缺少 site-packages：{runtime}")
    required = [
        bundle / "runtime",
        bundle / "app" / "run_gui.py",
        bundle / "app" / "qcore_watermark" / "gui" / "app.py",
        loader,
        python,
        site / "PySide6",
        site / "numpy",
        site / "PIL",
    ]
    missing = [str(p) for p in required if not p.exists()]
    if missing:
        raise SystemExit("Alpine musl 产物校验失败，缺少：\n  " + "\n  ".join(missing))
    if _runtime_ffmpeg_dir(runtime, "linux-musl") is None:
        raise SystemExit("Alpine musl 产物缺少 ffmpeg/ffprobe（usr/bin）")
    if not _runtime_has_cv2(runtime):
        raise SystemExit("Alpine musl 产物缺少 OpenCV（cv2）")
    missing_libs = _find_missing_musl_elf_deps(runtime)
    if missing_libs:
        raise SystemExit(
            "Alpine musl 动态库依赖不完整：\n  " +
            "\n  ".join(f"{lib}（需要者 {src}）" for lib, src in sorted(missing_libs.items())[:20])
        )
    log(
        f"静态校验通过（Alpine/musl）：{artifact.name}（目标 linux-musl/{arch}，"
        f"loader {loader.name}，Qt {plugin_root.relative_to(runtime)}）"
    )

def build_cross(target: str, arch: str, out_base: Path) -> Path:
    """使用独立 Python/Qt 运行时组装目标平台应用（无需目标系统或 Docker）。"""
    is_musl = target == "linux-musl"
    runtime_arch = runtime_arch_for(target, arch)
    plat = f"alpine-{alpine_arch(runtime_arch)}" if is_musl else conda_platform(target, runtime_arch)
    out_dir = out_base
    # macOS 直接产出 QcoreToolkit.app；Windows/Linux 产出 QcoreToolkit 目录
    stale_artifact = out_dir / ("QcoreToolkit.app" if target == "macos" else "QcoreToolkit")
    if stale_artifact.exists():
        log(f"清理旧产物：{stale_artifact}")
        shutil.rmtree(stale_artifact, ignore_errors=True)
    out_dir.mkdir(parents=True, exist_ok=True)
    staging = CACHE_DIR / "runtime-build" / f"{target}-{runtime_arch}"
    runtime_dir = staging / "runtime"
    runtime_ready = (
        staging.exists()
        and (staging / ".runtime-ready").exists()
        and runtime_dir.exists()
        and _runtime_site_packages(runtime_dir) is not None
        and _runtime_ffmpeg_dir(runtime_dir, target) is not None
        and _runtime_has_cv2(runtime_dir)
    )
    if runtime_ready:
        log(f"复用已下载的目标平台运行时缓存：{runtime_dir}")
    else:
        if staging.exists():
            shutil.rmtree(staging, ignore_errors=True)
        staging.mkdir(parents=True, exist_ok=True)
        if is_musl:
            install_alpine_runtime(runtime_arch, runtime_dir)
        else:
            install_runtime_env(target, runtime_arch, runtime_dir)
            _install_launch_hook(runtime_dir)
        (staging / ".runtime-ready").write_text("ok\n", encoding="utf-8")

    if target == "macos":
        app = out_dir / "QcoreToolkit.app"
        contents = app / "Contents"
        macos_dir = contents / "MacOS"
        resources = contents / "Resources"
        macos_dir.mkdir(parents=True, exist_ok=True)
        resources.mkdir(parents=True, exist_ok=True)
        _clone_runtime(runtime_dir, resources / "runtime")
        _prepare_app_payload(resources / "app")
        min_os = "27.0" if arch == "arm64e.x1" else "10.15"
        (contents / "Info.plist").write_text(macos_info_plist(min_os), encoding="utf-8")
        launcher = macos_dir / "QcoreToolkit"
        if arch == "arm64e.x1":
            _build_macos_x1_launcher(launcher)
        else:
            launcher.write_text(MACOS_LAUNCHER, encoding="utf-8")
            launcher.chmod(0o755)
        if sys.platform == "darwin" and shutil.which("codesign"):
            run(["codesign", "--force", "--deep", "--sign", "-", str(app)], check=False)
        artifact = app
        # macOS .app 内部需要保留符号链接，使用 ditto；非 macOS 主机用 tar 兜底打包 zip 时保留链接
    else:
        bundle = out_dir / "QcoreToolkit"
        _clone_runtime(runtime_dir, bundle / "runtime")
        _prepare_app_payload(bundle / "app")
        if target == "windows":
            src_pythonw = bundle / "runtime" / "pythonw.exe"
            if not src_pythonw.exists():
                raise SystemExit(f"运行时缺少 pythonw.exe：{src_pythonw}")
            shutil.copy2(src_pythonw, bundle / "runtime" / "QcoreToolkit.exe")
            (bundle / "QcoreToolkit.bat").write_text(WINDOWS_BAT, encoding="utf-8")
        else:
            launcher = bundle / "QcoreToolkit"
            if is_musl:
                launcher.write_text(_musl_launcher_script(bundle / "runtime"), encoding="utf-8")
            else:
                launcher.write_text(LINUX_LAUNCHER, encoding="utf-8")
            launcher.chmod(0o755)
        artifact = bundle

    # 保留 staging/runtime 作为后续构建的运行时缓存（硬链接复制，不占额外磁盘）
    verify_cross_bundle(target, artifact, arch)
    log(f"跨平台运行时组装完成：{artifact}（{plat}）")
    return artifact


def _binary_arch(path: Path) -> str | None:
    """读取可执行文件/动态库的 CPU 架构，用于校验交叉产物与目标架构一致。"""
    try:
        with open(path, "rb") as fh:
            head = fh.read(4)
            if head == b"\x7fELF":
                fh.seek(0)
                data = fh.read(20)
                if len(data) < 20:
                    return None
                endian = "<" if data[5] == 1 else ">"
                machine = struct.unpack_from(endian + "H", data, 18)[0]
                return {
                    62: "x64",
                    183: "arm64",
                    40: "armv7",
                    21: "ppc64le",
                    243: "riscv64",
                    22: "s390x",
                    258: "loongarch64",
                }.get(machine)
            if head[:2] == b"MZ":
                fh.seek(0x3C)
                raw = fh.read(4)
                if len(raw) < 4:
                    return None
                pe_off = struct.unpack("<I", raw)[0]
                fh.seek(pe_off)
                pe = fh.read(6)
                if len(pe) < 6 or pe[:4] != b"PE\x00\x00":
                    return None
                machine = struct.unpack_from("<H", pe, 4)[0]
                return {0x8664: "x64", 0xAA64: "arm64", 0x014C: "x86"}.get(machine)
            # Mach-O 64-bit（小端）：magic cffaedfe，cputype/cpusubtype 位于偏移 4/8。
            if head in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe"):
                fh.seek(4)
                raw = fh.read(8)
                if len(raw) < 8:
                    return None
                cpu, subtype = struct.unpack("<II", raw)
                if cpu == 0x01000007:
                    return "x64"
                if cpu == 0x0100000C:
                    # ARM64 CPU subtype：0=arm64，2=arm64e，12=arm64e.x1。
                    base = subtype & 0x00FFFFFF
                    return {12: "arm64e.x1", 2: "arm64e"}.get(base, "arm64")
                return None
    except OSError:
        return None
    return None


def _verify_binary_arch(path: Path, expected_arch: str, label: str) -> None:
    actual = _binary_arch(path)
    if actual is None:
        raise SystemExit(f"无法识别 {label} 的二进制格式或架构：{path}")
    if actual != expected_arch:
        raise SystemExit(
            f"{label} 架构不匹配：期望 {expected_arch}，实际 {actual}（{path}）"
        )


def verify_cross_bundle(target: str, artifact: Path, arch: str) -> None:
    """静态校验跨平台产物结构与 CPU 架构，避免在错误平台上产出不完整包。"""
    if target == "linux-musl":
        verify_musl_bundle(artifact, arch)
        return
    if target == "macos":
        bundle = artifact / "Contents" / "Resources"
        launcher = artifact / "Contents" / "MacOS" / "QcoreToolkit"
        plist = artifact / "Contents" / "Info.plist"
        if not (launcher.is_file() and plist.is_file()):
            raise SystemExit("macOS 产物缺少启动器或 Info.plist")
        if arch == "arm64e.x1":
            _verify_binary_arch(launcher, "arm64e.x1", "macOS arm64e.x1 启动器")
    else:
        bundle = artifact
        launcher = artifact / ("QcoreToolkit.bat" if target == "windows" else "QcoreToolkit")
        if not launcher.is_file():
            raise SystemExit(f"产物缺少启动器：{launcher}")
    required = [
        bundle / "runtime",
        bundle / "app" / "run_gui.py",
        bundle / "app" / "qcore_watermark" / "gui" / "app.py",
    ]
    if target == "windows":
        required.append(bundle / "runtime" / "QcoreToolkit.exe")
        if not any((bundle / "runtime").glob("python3*.dll")):
            required.append(bundle / "runtime" / "python3*.dll")
        site = bundle / "runtime" / "Lib" / "site-packages"
    else:
        required += [bundle / "runtime" / "bin" / "python3"]
        site_candidates = list((bundle / "runtime" / "lib").glob("python*/site-packages")) if (bundle / "runtime" / "lib").exists() else []
        site = site_candidates[0] if site_candidates else bundle / "runtime" / "lib" / "site-packages"
    required += [site / "PySide6", site / "numpy", site / "PIL", site / "qcore_launch.py", site / "qcore_launch.pth"]
    missing = [str(p) for p in required if not p.exists()]
    if missing:
        raise SystemExit("跨平台产物校验失败，缺少：\n  " + "\n  ".join(missing))
    runtime_dir = bundle / "runtime"
    if _runtime_ffmpeg_dir(runtime_dir, target) is None:
        raise SystemExit("跨平台产物缺少 ffmpeg/ffprobe（runtime/bin 或 Library/bin）")
    if not _runtime_has_cv2(runtime_dir):
        raise SystemExit("跨平台产物缺少 OpenCV（cv2）")
    # Qt 插件可能位于 PySide6 轮子内的 PySide6/plugins、PySide6/Qt/plugins，
    # 或 conda-forge 的 runtime/plugins、lib/qt6/plugins、Windows Library/lib/qt6/plugins。
    plugin_candidates = [
        site / "PySide6" / "plugins",
        site / "PySide6" / "Qt" / "plugins",
        bundle / "runtime" / "plugins",
        bundle / "runtime" / "lib" / "qt6" / "plugins",
        bundle / "runtime" / "Library" / "plugins",
        bundle / "runtime" / "Library" / "lib" / "qt6" / "plugins",
        bundle / "runtime" / "Library" / "bin" / "plugins",
    ]
    plugin_roots = [p for p in plugin_candidates if p.exists()]
    if not plugin_roots:
        raise SystemExit("跨平台产物缺少 Qt 平台插件目录")
    if target == "macos":
        platform_name = "libqcocoa.dylib"
    elif target == "windows":
        platform_name = "qwindows.dll"
    else:
        platform_name = "libqxcb.so"
    plugin_paths = [root / "platforms" / platform_name for root in plugin_roots]
    plugin_path = next((p for p in plugin_paths if p.exists()), None)
    if plugin_path is None:
        raise SystemExit(f"跨平台产物缺少 Qt 平台插件 platforms/{platform_name}")
    if target == "macos":
        runtime_arch = runtime_arch_for(target, arch)
        runtime_python = bundle / "runtime" / "bin" / "python3"
        _verify_binary_arch(runtime_python, runtime_arch, "macOS 运行时 Python")
        _verify_binary_arch(plugin_path, runtime_arch, f"Qt 插件 {platform_name}")
    elif target == "windows":
        _verify_binary_arch(bundle / "runtime" / "QcoreToolkit.exe", arch, "Windows 启动器")
        _verify_binary_arch(plugin_path, arch, f"Qt 插件 {platform_name}")
    else:
        _verify_binary_arch(bundle / "runtime" / "bin" / "python3", arch, "Linux 运行时 Python")
    log(f"静态校验通过：{artifact.name}（目标 {target}/{arch}）")


# --------------------------------------------------------------------------- 压缩
def archive_artifact(target: str, artifact: Path, arch: str) -> Path | None:
    if target == "macos":
        zip_path = DIST_ROOT / target / f"QcoreToolkit-macos-{arch}.zip"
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
        zip_base = DIST_ROOT / target / f"QcoreToolkit-windows-{arch}"
        if Path(str(zip_base) + ".zip").exists():
            Path(str(zip_base) + ".zip").unlink()
        log("压缩 Windows 应用目录（zip）")
        return Path(shutil.make_archive(str(zip_base), "zip", root_dir=str(artifact.parent),
                                        base_dir=artifact.name))
    if target == "linux-musl":
        tar_base = DIST_ROOT / target / f"QcoreToolkit-linux-musl-{arch}"
    else:
        tar_base = DIST_ROOT / target / f"QcoreToolkit-linux-{arch}"
    archive = tar_base.with_suffix(".tar.gz")
    if archive.exists():
        archive.unlink()
    log(f"压缩 {'Linux musl' if target == 'linux-musl' else 'Linux'} 应用目录（tar.gz）")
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
        "linux-glibc": "linux",
        "glibc": "linux",
        "linux-musl": "linux-musl",
        "musl": "linux-musl",
        "alpine": "linux-musl",
        "alpine-linux": "linux-musl",
    }
    key = (requested or "auto").strip().lower()
    if key == "all":
        # 主机平台放最前，其余固定顺序
        order = [HOST_TARGET] + [t for t in ("macos", "windows", "linux", "linux-musl") if t != HOST_TARGET]
        return order
    if key == "linux-all":
        return ["linux", "linux-musl"]
    if key not in alias:
        raise SystemExit(
            f"不支持的目标平台：{requested}（可选：auto / all / macos / windows / "
            "linux（glibc）/ linux-musl（Alpine）、linux-all）"
        )
    return [alias[key]]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="打包 Qcore 工具集图形界面为独立应用（支持 macOS / Windows / Linux glibc / Linux musl 多平台多 CPU 架构）")
    parser.add_argument("--target", default="auto",
                        help="目标平台：auto（当前主机）/ all（全部平台）/ macos / windows / "
                             "linux（glibc 发行版）/ linux-musl（Alpine 等 musl 发行版）/ linux-all（glibc+musl）")
    parser.add_argument("--arch", default="auto",
                        help="目标 CPU 架构：auto / all / x64 / arm64 / arm64e.x1 / armv7 / ppc64le / riscv64 / s390x / loongarch64，"
                             "也支持逗号组合；glibc 仅 x64/arm64，musl 支持七种架构")
    parser.add_argument("--cross-only", action="store_true",
                        help="即使目标平台等于当前主机也使用独立运行时组装，而不使用 PyInstaller")
    parser.add_argument("--native", action="store_true",
                        help="仅在当前主机且架构匹配时使用 PyInstaller 原生构建（Linux glibc 默认改用可移植运行时）")
    parser.add_argument("--python", default=None, help="本机原生构建使用的 Python 解释器路径")
    parser.add_argument("--no-archive", action="store_true", help="只生成应用目录，不生成压缩包与安装包")
    parser.add_argument("--no-installers", action="store_true",
                        help="Linux 目标只生成通用 tar.gz 应用归档，不生成 .deb/.rpm/.apk/.pkg.tar.zst 原生安装包")
    parser.add_argument("--recreate-venv", action="store_true", help="删除并重新创建统一虚拟环境 .venv")
    parser.add_argument("--skip-venv-update", action="store_true", help="复用统一虚拟环境 .venv，不重新安装依赖")
    args = parser.parse_args(argv)
    if args.cross_only and args.native:
        raise SystemExit("--cross-only 与 --native 不能同时使用")

    targets = resolve_targets(args.target)
    requested_arch = (args.arch or "auto").strip().lower()
    if sys.platform != "darwin" and requested_arch in ("arm64e.x1", "arm64e-x1", "arm64ex1"):
        raise SystemExit("macOS arm64e.x1 产物需要使用 macOS + Xcode 27 工具链构建")
    plan = [(target, resolve_arches(args.arch, target)) for target in targets]
    log(f"主机平台：{HOST_TARGET}/{host_arch()}；目标：" +
        ", ".join(f"{target}[{','.join(arches)}]" for target, arches in plan))
    results: list[tuple[str, str, Path, list[Path]]] = []
    failures: list[tuple[str, str, str]] = []
    for target, arches in plan:
        multi_arch = len(arches) > 1
        for arch in arches:
            out_base = DIST_ROOT / target / arch if multi_arch else DIST_ROOT / target
            try:
                if target == "macos" and arch == "arm64e.x1" and sys.platform != "darwin":
                    log("跳过 macOS/arm64e.x1：需要 macOS + Xcode 27 工具链")
                    continue
                if args.native:
                    if target == "linux-musl":
                        raise SystemExit("--native 不支持 linux-musl；musl 运行时始终由 Alpine APK 组装")
                    if target != HOST_TARGET or arch != host_arch() or arch not in ("x64", "arm64"):
                        raise SystemExit(
                            f"--native 仅支持当前主机与架构匹配的构建：当前 {HOST_TARGET}/{host_arch()}，目标 {target}/{arch}"
                        )
                    use_native = True
                else:
                    # Linux glibc 默认使用 conda-forge glibc 2.17 基线运行时，避免绑定构建机发行版的 glibc 版本
                    use_native = (
                        target in ("macos", "windows")
                        and target == HOST_TARGET
                        and arch == host_arch()
                        and arch in ("x64", "arm64")
                        and not args.cross_only
                    )
                build_mode = "PyInstaller 原生" if use_native else ("Alpine musl 运行时组装" if target == "linux-musl" else "独立运行时组装")
                log(f"===== 构建 {target}/{arch}（{build_mode}）=====")
                if use_native:
                    python_cmd = select_build_python(args.python)
                    build_py = ensure_build_venv(python_cmd, target, arch, args.recreate_venv,
                                                 skip_update=args.skip_venv_update)
                    ensure_icons(build_py)
                    artifact = build_native(build_py, target, arch, out_base)
                else:
                    artifact = build_cross(target, arch, out_base)
                outputs: list[Path] = []
                if not args.no_archive:
                    archive_path = archive_artifact(target, artifact, arch)
                    if archive_path:
                        outputs.append(archive_path)
                    if target in ("linux", "linux-musl") and not args.no_installers:
                        outputs.extend(build_linux_installers(target, artifact, arch, DIST_ROOT / target))
                results.append((target, arch, artifact, outputs))
            except (Exception, SystemExit) as exc:
                message = str(exc) or exc.__class__.__name__
                log(f"构建失败 {target}/{arch}：{message}")
                failures.append((target, arch, message))

    if results:
        log("已完成的产物：")
        for target, arch, artifact, outputs in results:
            print(f"  [{target}/{arch}] 应用：{artifact}")
            for output in outputs:
                label = "安装包" if output.suffix in (".deb", ".rpm", ".apk", ".zst", ".xz") or ".pkg.tar" in output.name else "压缩包"
                print(f"  [{target}/{arch}] {label}：{output}")
    if failures:
        log("以下目标构建失败：")
        for target, arch, message in failures:
            print(f"  [{target}/{arch}] {message}")
        return 1
    log("全部完成。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
