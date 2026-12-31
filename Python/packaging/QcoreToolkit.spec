# -*- mode: python ; coding: utf-8 -*-
"""PyInstaller 打包配置（macOS / Windows / Linux 通用）。

使用 packaging/package.py 调用本文件；会按当前平台自动产出：
- macOS：dist/macos/QcoreToolkit.app
- Windows：dist/windows/QcoreToolkit/QcoreToolkit.exe
- Linux：dist/linux/QcoreToolkit/QcoreToolkit
"""

import os
import re
import sys
from pathlib import Path

from PyInstaller.utils.hooks import collect_all, collect_submodules

SPEC_DIR = Path(SPECPATH).resolve()
PROJECT_ROOT = SPEC_DIR.parent
DIST_ROOT = Path(os.environ.get("QCORE_DIST", str(PROJECT_ROOT / "dist")))
APP_NAME = "QcoreToolkit"


def _collect_cv2():
    try:
        datas, binaries, hidden = collect_all("cv2")
    except Exception as exc:  # noqa: BLE001
        raise SystemExit(f"打包需要 opencv-python-headless（cv2），但未找到可用安装：{exc}") from exc
    if not binaries and not datas and not hidden:
        raise SystemExit("打包需要 opencv-python-headless（cv2），但 collect_all('cv2') 未收集到任何文件")
    return datas, binaries, hidden


def _collect_ffmpeg():
    stage = os.environ.get("QCORE_FFMPEG_DIR", "").strip()
    if not stage:
        raise SystemExit("缺少环境变量 QCORE_FFMPEG_DIR：打包必须带入 ffmpeg/ffprobe")
    stage_dir = Path(stage)
    names = ("ffmpeg.exe", "ffprobe.exe") if sys.platform == "win32" else ("ffmpeg", "ffprobe")
    for name in names:
        if not (stage_dir / name).is_file():
            raise SystemExit(f"ffmpeg 打包目录缺少 {name}：{stage_dir}")
    # 作为 datas 原样复制到 ffmpeg/ 目录树（含 macOS 重定位后的 lib/），避免 PyInstaller
    # 二次改写 @loader_path 相对依赖；可执行权限由 packaging/package.py 在产物中补回。
    entries = []
    for item in stage_dir.rglob("*"):
        if not item.is_file():
            continue
        rel = item.relative_to(stage_dir)
        dest = Path("ffmpeg") / rel.parent
        entries.append((str(item), str(dest)))
    return entries


CV2_DATAS, CV2_BINARIES, CV2_HIDDEN = _collect_cv2()
FFMPEG_DATAS = _collect_ffmpeg()


def _read_version() -> str:
    try:
        text = (PROJECT_ROOT / "qcore_watermark" / "__init__.py").read_text(encoding="utf-8")
        match = re.search(r'__version__\s*=\s*["\']([^"\']+)["\']', text)
        if match:
            return match.group(1)
    except OSError:
        pass
    return "1.4.0"


VERSION = _read_version()
HIDDEN_IMPORTS = collect_submodules("qcore_watermark") + [
    "PySide6.QtCore",
    "PySide6.QtGui",
    "PySide6.QtWidgets",
] + list(CV2_HIDDEN)

icon_path = ""
if sys.platform == "darwin":
    candidate = SPEC_DIR / "app_icon.icns"
    if candidate.exists():
        icon_path = str(candidate)
elif sys.platform == "win32":
    candidate = SPEC_DIR / "app_icon.ico"
    if candidate.exists():
        icon_path = str(candidate)

GUI_ASSETS = PROJECT_ROOT / "qcore_watermark" / "gui" / "assets"
gui_datas = [(str(GUI_ASSETS), "qcore_watermark/gui/assets")] if GUI_ASSETS.is_dir() else []

a = Analysis(
    [str(SPEC_DIR / "launch_gui.py")],
    pathex=[str(PROJECT_ROOT)],
    binaries=list(CV2_BINARIES),
    datas=list(gui_datas) + list(CV2_DATAS) + list(FFMPEG_DATAS),
    hiddenimports=HIDDEN_IMPORTS,
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=["pytest", "unittest", "test", "tests"],
    noarchive=False,
    optimize=0,
)
pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name=APP_NAME,
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=False,
    console=False,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
    icon=icon_path or None,
)

coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=False,
    upx_exclude=[],
    name=APP_NAME,
)

if sys.platform == "darwin":
    app = BUNDLE(
        coll,
        name=f"{APP_NAME}.app",
        icon=icon_path or None,
        bundle_identifier="com.qcorescankit.toolkit",
        version=VERSION,
        info_plist={
            "CFBundleName": "Qcore Toolkit",
            "CFBundleDisplayName": "Qcore 工具集",
            "CFBundleShortVersionString": VERSION,
            "CFBundleVersion": VERSION,
            "NSHighResolutionCapable": True,
            "LSMinimumSystemVersion": "10.15",
            "NSRequiresAquaSystemAppearance": False,
        },
    )