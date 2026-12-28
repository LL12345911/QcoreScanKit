"""PySide6 离屏 GUI 测试辅助。"""

from __future__ import annotations

import os
import tempfile
import time
from pathlib import Path

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")


def qt_available() -> bool:
    try:
        import PySide6  # noqa: F401
        return True
    except Exception:  # noqa: BLE001
        return False


def make_app(prefix: str = "qcore_gui_test_"):
    from PySide6.QtWidgets import QApplication
    from qcore_watermark.gui.app import WatermarkApp

    qt_app = QApplication.instance() or QApplication([])
    tmp = tempfile.TemporaryDirectory(prefix=prefix)
    tmp_path = Path(tmp.name)
    plugin_dir = tmp_path / "plugins"
    plugin_dir.mkdir()
    app = WatermarkApp(
        None, theme_name="light", plugin_dirs=[str(plugin_dir)],
        default_plugin_dir=str(tmp_path / "default_plugins"),
        config_path=str(tmp_path / "gui_config.json"),
    )
    return qt_app, app, tmp, tmp_path, plugin_dir


def close_app(qt_app, app, tmp) -> None:
    try:
        for widget in list(app.tab_widgets.values()):
            handler = getattr(widget, "on_close", None)
            if callable(handler):
                handler()
        app._closing = True
        app.close()
        qt_app.processEvents()
    finally:
        tmp.cleanup()


def pump(qt_app, app, timeout: float = 30.0, condition=None) -> bool:
    deadline = time.time() + timeout
    while time.time() < deadline:
        qt_app.processEvents()
        if condition is not None:
            if condition():
                for _ in range(6):
                    qt_app.processEvents()
                return True
        elif not app.busy:
            for _ in range(6):
                qt_app.processEvents()
            return True
        time.sleep(0.015)
    qt_app.processEvents()
    return condition() if condition is not None else not app.busy
