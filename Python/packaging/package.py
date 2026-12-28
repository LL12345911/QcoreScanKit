#!/usr/bin/env python3
"""跨平台打包脚本：把 QcoreScanKit 水印图形界面打成自带运行环境的独立应用。

用法：
    python3 packaging/package.py                  # 自动选择可用的构建 Python
    python3 packaging/package.py --python /path/to/python3.12
    python3 packaging/package.py --no-archive     # 只生成应用目录，不压缩
    python3 packaging/package.py --recreate-venv  # 重建独立构建虚拟环境

说明：
- PyInstaller 不支持交叉编译：macOS / Windows / Linux 产物必须在对应系统上构建；
- 入口脚本会显式传入 --target 校验主机，避免在 macOS 上误产出 macOS 包；
- 构建机只需要有 Python 3.9+（带 tkinter）和网络来安装 PyInstaller，最终产物自带
  Python 解释器、Tcl/Tk、numpy、Pillow 以及项目源码，目标机器无需安装任何环境。
"""

from __future__ import annotations

import argparse
import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PACKAGING_DIR = Path(__file__).resolve().parent
BUILD_DIR = ROOT / "build" / "pyinstaller"
DIST_ROOT = ROOT / "dist"


def current_target() -> str:
    if sys.platform == "darwin":
        return "macos"
    if sys.platform == "win32":
        return "windows"
    return "linux"


HOST_TARGET = current_target()
# 按主机平台隔离构建虚拟环境，避免 Docker/Linux 容器与宿主机共用同一个 venv 导致解释器失效。
VENV_DIR = ROOT / f".package-venv-{HOST_TARGET}"


def detect_arch() -> str:
    machine = platform.machine().lower()
    if machine in ("x86_64", "amd64"):
        return "x64"
    if machine in ("arm64", "aarch64"):
        return "arm64"
    return machine or "unknown"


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


def _probe_python(cmd: list[str]) -> tuple[int, int] | None:
    try:
        proc = subprocess.run(
            cmd + ["-c", "import sys, tkinter; print(f'{sys.version_info[0]}.{sys.version_info[1]}')"],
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
        for ver in ("3.12", "3.13", "3.11", "3.10", "3.14", "3.9"):
            candidates.append(["py", f"-{ver}"])
        candidates.extend([["py", "-3"], ["python"], ["python3"]])
    else:
        home = Path.home()
        for ver in ("3.12", "3.13", "3.11", "3.10", "3.14", "3.9"):
            found = shutil.which(f"python{ver}")
            if found:
                candidates.append([found])
            for base in (Path("/opt/homebrew/bin"), Path("/usr/local/bin"), home / ".local/bin"):
                item = base / f"python{ver}"
                if item.exists():
                    candidates.append([str(item)])
        venv_python = ROOT / ".venv" / "bin" / "python"
        if venv_python.exists():
            candidates.append([str(venv_python)])
        candidates.append([sys.executable])
        candidates.append(["python3"])
    # 去重
    seen: set[tuple[str, ...]] = set()
    unique: list[list[str]] = []
    for item in candidates:
        key = tuple(item)
        if key not in seen:
            seen.add(key)
            unique.append(item)
    return unique


def select_build_python(explicit: str | None) -> list[str]:
    """选择用于创建构建虚拟环境的 Python（要求带 tkinter，且版本受 PyInstaller 支持）。"""
    last_error = ""
    for cmd in _candidate_pythons(explicit):
        version = _probe_python(cmd)
        if version is None:
            continue
        major, minor = version
        if major == 3 and 9 <= minor <= 14:
            log(f"选择构建 Python：{' '.join(cmd)}（Python {major}.{minor}）")
            return cmd
        last_error = f"{' '.join(cmd)} 的 Python {major}.{minor} 不在推荐范围（3.9–3.14）"
    if explicit:
        raise SystemExit(
            f"指定的 Python 不可用：{explicit}\n"
            "请确认它已安装且包含 tkinter（Linux 需安装 python3-tk）。"
        )
    raise SystemExit(
        "未找到可用的 Python 3.9–3.14（需带 tkinter）。\n"
        "请先安装 Python，或通过 --python 指定解释器路径；"
        f"最近一次尝试：{last_error or '无可用候选'}"
    )


def venv_python_path() -> Path:
    if sys.platform == "win32":
        return VENV_DIR / "Scripts" / "python.exe"
    return VENV_DIR / "bin" / "python"


def ensure_build_venv(python_cmd: list[str], recreate: bool) -> Path:
    if recreate and VENV_DIR.exists():
        log(f"移除旧构建虚拟环境：{VENV_DIR}")
        shutil.rmtree(VENV_DIR, ignore_errors=True)
    if not venv_python_path().exists():
        log(f"创建独立构建虚拟环境：{VENV_DIR}")
        run(python_cmd + ["-m", "venv", str(VENV_DIR)])
    py = venv_python_path()
    run([str(py), "-m", "pip", "install", "--upgrade", "pip", "wheel", "setuptools"])
    log("安装打包工具（PyInstaller）")
    run([str(py), "-m", "pip", "install", "-r", str(PACKAGING_DIR / "requirements-build.txt")])
    log("安装项目与运行依赖到构建环境")
    run([str(py), "-m", "pip", "install", "--no-build-isolation", str(ROOT)])
    return py


def ensure_icons(py: Path) -> None:
    log("生成应用图标")
    run([str(py), str(PACKAGING_DIR / "make_icon.py")])


def pyinstaller_env(target: str) -> dict[str, str]:
    env = os.environ.copy()
    env["PYTHONUTF8"] = "1"
    env["PYTHONIOENCODING"] = "utf-8"
    # 清理可能干扰打包的环境变量
    for key in ("PYTHONPATH", "PYTHONHOME", "TCL_LIBRARY", "TK_LIBRARY"):
        env.pop(key, None)
    return env


def build(py: Path, target: str, recreate: bool) -> Path:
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
    run(cmd, cwd=ROOT, env=pyinstaller_env(target))

    if target == "macos":
        app = out_dir / "QcoreWatermark.app"
        if not app.exists():
            raise SystemExit(f"打包失败：未生成 {app}")
        exe = app / "Contents" / "MacOS" / "QcoreWatermark"
        # 本机自签名，避免未经签名导致无法打开（右键打开仍可绕过 Gatekeeper）
        if shutil.which("codesign"):
            log("Ad-hoc 签名应用")
            run(["codesign", "--force", "--deep", "--sign", "-", str(app)], check=False)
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


def archive_artifact(target: str, artifact: Path) -> Path | None:
    arch = detect_arch()
    if target == "macos":
        zip_path = DIST_ROOT / target / f"QcoreWatermark-macos-{arch}.zip"
        if workspace_has("ditto"):
            if zip_path.exists():
                zip_path.unlink()
            log(f"压缩 .app（保留符号链接与权限）：{zip_path.name}")
            run(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(artifact), str(zip_path)])
        else:
            zip_path = Path(shutil.make_archive(str(zip_path.with_suffix("")), "zip",
                                                root_dir=str(artifact.parent), base_dir=artifact.name))
        return zip_path
    if target == "windows":
        zip_base = DIST_ROOT / target / f"QcoreWatermark-windows-{arch}"
        log("压缩 Windows 应用目录（zip）")
        return Path(shutil.make_archive(str(zip_base), "zip", root_dir=str(artifact.parent),
                                        base_dir=artifact.name))
    tar_base = DIST_ROOT / target / f"QcoreWatermark-linux-{arch}"
    log("压缩 Linux 应用目录（tar.gz）")
    archive = tar_base.with_suffix(".tar.gz")
    import tarfile
    with tarfile.open(archive, "w:gz") as tf:
        tf.add(artifact, arcname=artifact.name)
    return archive


def workspace_has(name: str) -> bool:
    return shutil.which(name) is not None


def _platform_help(target: str) -> str:
    if target == "windows":
        return (
            "Windows 产物请在 Windows 上执行 package_windows.bat，"
            "或使用 GitHub Actions 的 package-desktop 工作流在 windows-latest 上构建。"
        )
    if target == "linux":
        return (
            "Linux 产物请在 Linux 上执行 package_linux.sh；"
            "macOS 若已安装 Docker，可直接运行 bash package_linux.sh 自动在 Linux 容器内构建，"
            "也可使用 GitHub Actions 的 package-desktop 工作流。"
        )
    return (
        "macOS 产物请在 macOS 上执行 package_macos.sh，"
        "或使用 GitHub Actions 的 package-desktop 工作流在 macos-latest 上构建。"
    )


def resolve_target_requested(requested: str) -> str:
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
    if key not in alias:
        raise SystemExit(f"不支持的目标平台：{requested}（可选：auto / macos / windows / linux）")
    return alias[key]


def validate_target(requested: str) -> str:
    target = resolve_target_requested(requested)
    if target != HOST_TARGET:
        raise SystemExit(
            f"错误：当前主机是 {HOST_TARGET}，不能直接构建 {target} 产物。\n"
            "PyInstaller 不支持交叉编译，打包脚本不会把其他平台的产物伪装成本平台应用。\n"
            + _platform_help(target)
        )
    return target


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="打包 QcoreScanKit 水印图形界面为独立应用（仅支持当前主机平台）")
    parser.add_argument("--target", default="auto",
                        help="目标平台：auto / macos / windows / linux（必须与当前主机一致，PyInstaller 不支持交叉编译）")
    parser.add_argument("--python", default=None, help="用于构建虚拟环境的 Python 解释器路径")
    parser.add_argument("--no-archive", action="store_true", help="只生成应用目录，不生成压缩包")
    parser.add_argument("--recreate-venv", action="store_true", help="重新创建构建虚拟环境")
    parser.add_argument("--skip-venv-update", action="store_true", help="复用构建环境，不重新安装依赖")
    args = parser.parse_args(argv)

    target = validate_target(args.target)
    log(f"目标平台：{target}（主机 {HOST_TARGET}，{platform.machine()}）")

    if args.skip_venv_update and venv_python_path().exists():
        build_py = venv_python_path()
    else:
        python_cmd = select_build_python(args.python)
        build_py = ensure_build_venv(python_cmd, args.recreate_venv)
    ensure_icons(build_py)
    artifact = build(build_py, target, args.recreate_venv)
    log(f"构建完成：{artifact}")

    archive_path = None
    if not args.no_archive:
        archive_path = archive_artifact(target, artifact)
        if archive_path:
            log(f"压缩包：{archive_path}")

    log("全部完成。最终产物：")
    print(f"  应用：{artifact}")
    if archive_path:
        print(f"  压缩包：{archive_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())