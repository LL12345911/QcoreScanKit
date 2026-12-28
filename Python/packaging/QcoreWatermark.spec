# -*- mode: python ; coding: utf-8 -*-
"""PyInstaller 打包配置（macOS / Windows / Linux 通用）。

使用 packaging/package.py 调用本文件；会按当前平台自动产出：
- macOS：dist/macos/QcoreWatermark.app
- Windows：dist/windows/QcoreWatermark/QcoreWatermark.exe
- Linux：dist/linux/QcoreWatermark/QcoreWatermark
"""

import os
import re
import sys
from pathlib import Path

from PyInstaller.utils.hooks import collect_submodules

SPEC_DIR = Path(SPECPATH).resolve()
PROJECT_ROOT = SPEC_DIR.parent
DIST_ROOT = Path(os.environ.get("QCORE_DIST", str(PROJECT_ROOT / "dist")))
APP_NAME = "QcoreWatermark"


def _read_version() -> str:
    try:
        text = (PROJECT_ROOT / "qcore_watermark" / "__init__.py").read_text(encoding="utf-8")
        match = re.search(r'__version__\s*=\s*["\']([^"\']+)["\']', text)
        if match:
            return match.group(1)
    except OSError:
        pass
    return "1.2.0"


VERSION = _read_version()
HIDDEN_IMPORTS = collect_submodules("qcore_watermark") + [
    "PySide6.QtCore",
    "PySide6.QtGui",
    "PySide6.QtWidgets",
]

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
    binaries=[],
    datas=gui_datas,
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
        bundle_identifier="com.qcorescankit.watermark",
        version=VERSION,
        info_plist={
            "CFBundleName": "QcoreScanKit Watermark",
            "CFBundleDisplayName": "QcoreScanKit 水印工具",
            "CFBundleShortVersionString": VERSION,
            "CFBundleVersion": VERSION,
            "NSHighResolutionCapable": True,
            "LSMinimumSystemVersion": "10.15",
            "NSRequiresAquaSystemAppearance": False,
        },
    )