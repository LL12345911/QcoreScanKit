"""Qcore 工具集跨平台图形界面（PySide6）。

入口：
    qcore-toolkit-gui（别名 qcore-watermark-gui）
    python -m qcore_watermark.gui

也可以通过 `from qcore_watermark.gui import WatermarkApp, main` 嵌入使用。
"""

from __future__ import annotations

from typing import Optional

__all__ = ["WatermarkApp", "main"]


def main(argv: Optional[list[str]] = None) -> int:
    from .app import main as _main
    return _main(argv)


def __getattr__(name):
    if name == "WatermarkApp":
        from .app import WatermarkApp
        return WatermarkApp
    raise AttributeError(name)
