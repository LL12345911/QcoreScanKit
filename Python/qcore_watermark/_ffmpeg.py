"""ffmpeg/ffprobe 路径解析：优先使用随应用打包/环境变量指定的二进制，其次回退系统 PATH。"""

from __future__ import annotations

import os
import shutil
import sys
from pathlib import Path

__all__ = ["resolve_ffmpeg_tool", "tool_available"]


def _candidate_names(tool: str) -> list[str]:
    if sys.platform == "win32":
        return [f"{tool}.exe", tool]
    return [tool]


def _existing(path: Path) -> str | None:
    try:
        if path.is_file():
            return str(path)
    except OSError:
        pass
    return None


def tool_available(value: str) -> bool:
    """判断工具路径（或 PATH 命令名）是否可用。"""
    if not value:
        return False
    try:
        p = Path(value)
        if p.is_file():
            return True
    except OSError:
        pass
    return shutil.which(value) is not None


def resolve_ffmpeg_tool(value: str | None, default_name: str = "ffmpeg") -> str:
    """解析 ffmpeg/ffprobe 路径。

    当调用方传入自定义路径/命令名时原样返回；传入默认名（ffmpeg/ffprobe）时，
    依次查找：环境变量（QCORE_FFMPEG / QCORE_FFPROBE / QCORE_FFMPEG_DIR）→
    随应用打包目录（PyInstaller _MEIPASS/ffmpeg、应用根目录 ffmpeg、sys.prefix 运行时 bin）→
    系统 PATH。
    """
    names = set(_candidate_names(default_name)) | {default_name, ""}
    if value and value not in names:
        return value
    env_direct = os.environ.get(f"QCORE_{default_name.upper()}", "").strip()
    if env_direct:
        found = _existing(Path(env_direct))
        if found:
            return found
    env_dir = os.environ.get("QCORE_FFMPEG_DIR", "").strip()
    if env_dir:
        for name in _candidate_names(default_name):
            found = _existing(Path(env_dir) / name)
            if found:
                return found
    roots: list[Path] = []
    meipass = getattr(sys, "_MEIPASS", None)
    if meipass:
        roots.append(Path(meipass))
    try:
        roots.append(Path(sys.executable).resolve().parent)
    except OSError:
        pass
    try:
        roots.append(Path(__file__).resolve().parent.parent)
    except OSError:
        pass
    for root in roots:
        for sub in ("ffmpeg", "ffmpeg/bin", "bin"):
            for name in _candidate_names(default_name):
                found = _existing(root / sub / name)
                if found:
                    return found
    try:
        prefix = Path(sys.prefix)
    except Exception:  # noqa: BLE001
        prefix = None
    if prefix is not None:
        for sub in ("bin", "usr/bin", "Library/bin"):
            for name in _candidate_names(default_name):
                found = _existing(prefix / sub / name)
                if found:
                    return found
    found = shutil.which(default_name)
    return found or default_name
