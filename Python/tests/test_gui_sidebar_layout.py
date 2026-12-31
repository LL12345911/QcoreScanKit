"""左侧导航栏宽度调节与收起/展开测试。"""

from __future__ import annotations

import time
import unittest

from tests._qt_helpers import close_app, make_app, qt_available


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class GuiSidebarLayoutTests(unittest.TestCase):
    def setUp(self):
        self.qt_app, self.app, self.tmp, self.tmp_path, self.plugin_dir = make_app("qcore_gui_sidebar_")
        self.app.show()
        self.qt_app.processEvents()

    def tearDown(self):
        close_app(self.qt_app, self.app, self.tmp)

    def wait_for(self, condition, timeout: float = 3.0) -> bool:
        deadline = time.time() + timeout
        while time.time() < deadline:
            self.qt_app.processEvents()
            if condition():
                return True
            time.sleep(0.02)
        self.qt_app.processEvents()
        return condition()

    def test_01_sidebar_defaults_and_width_bounds(self):
        from qcore_watermark.gui.app import (
            SIDEBAR_DEFAULT_WIDTH, SIDEBAR_MAX_WIDTH, SIDEBAR_MIN_WIDTH,
        )
        from qcore_watermark.gui.common import asset_path

        app = self.app
        self.assertTrue(asset_path("icon_sidebar.png").is_file())
        self.assertEqual(SIDEBAR_DEFAULT_WIDTH, 244)
        self.assertEqual(app.sidebar.minimumWidth(), SIDEBAR_MIN_WIDTH)
        self.assertEqual(app.sidebar.maximumWidth(), SIDEBAR_MAX_WIDTH)
        self.assertEqual(app.sidebar.width(), SIDEBAR_DEFAULT_WIDTH)
        self.assertEqual(app.splitter.handleWidth(), 6)
        self.assertFalse(app.sidebar_toggle_btn.icon().isNull())
        self.assertIn("收起侧边栏", app.sidebar_toggle_btn.toolTip())

    def test_02_resize_width_persists_to_config(self):
        from qcore_watermark.gui.config import GuiConfig

        app = self.app
        target = 330
        app.splitter.setSizes([target, max(1, app.splitter.width() - target)])
        self.qt_app.processEvents()
        self.assertEqual(app.sidebar.width(), target)
        app._on_splitter_moved(target, 1)
        cfg_path = self.tmp_path / "gui_config.json"
        self.assertTrue(self.wait_for(
            lambda: GuiConfig(cfg_path).get("layout", {}).get("sidebar_width") == target
        ))
        self.assertEqual(app.config.get("layout", {}).get("sidebar_width"), target)

    def test_03_collapse_and_expand_restores_width(self):
        from qcore_watermark.gui.config import GuiConfig

        app = self.app
        target = 310
        app.splitter.setSizes([target, max(1, app.splitter.width() - target)])
        self.qt_app.processEvents()
        app._on_splitter_moved(target, 1)
        self.assertEqual(app.sidebar.width(), target)

        app.toggle_sidebar()
        self.qt_app.processEvents()
        self.assertTrue(app._sidebar_collapsed)
        self.assertFalse(app.sidebar.isVisible())
        self.assertFalse(app.splitter.handle(1).isVisible())
        self.assertEqual(app.main.width(), app.splitter.width())
        self.assertIn("展开侧边栏", app.sidebar_toggle_btn.toolTip())
        layout_cfg = GuiConfig(self.tmp_path / "gui_config.json").get("layout", {})
        self.assertTrue(layout_cfg.get("sidebar_collapsed"))
        self.assertEqual(layout_cfg.get("sidebar_width"), target)

        app.toggle_sidebar()
        self.qt_app.processEvents()
        self.assertFalse(app._sidebar_collapsed)
        self.assertTrue(app.sidebar.isVisible())
        self.assertTrue(app.splitter.handle(1).isVisible())
        self.assertEqual(app.sidebar.width(), target)
        self.assertIn("收起侧边栏", app.sidebar_toggle_btn.toolTip())

    def test_04_hover_toggle_shows_sidebar_peek_and_click_pins(self):
        from PySide6.QtCore import QPoint

        app = self.app
        app.toggle_sidebar()
        self.qt_app.processEvents()
        self.assertTrue(app._sidebar_collapsed)
        self.assertFalse(app.sidebar.isVisible())
        self.assertEqual(app.splitter.handleWidth(), 0)
        self.assertFalse(app._sidebar_peek_armed)
        app._sidebar_peek_timer.stop()  # 测试中手动驱动悬停检测

        # 点击收起后光标仍在按钮上：不立即弹出预览
        button_rect = app._sidebar_toggle_global_rect()
        self.assertIsNotNone(button_rect)
        app._update_sidebar_peek(button_rect.center())
        self.assertFalse(app._sidebar_peeking)
        self.assertFalse(app.sidebar.isVisible())

        # 移出按钮后再悬停：显示临时侧边栏视图，折叠状态与持久化不变
        app._update_sidebar_peek(QPoint(app.width() - 40, app.height() - 40))
        self.assertTrue(app._sidebar_peek_armed)
        app._update_sidebar_peek(button_rect.center())
        self.qt_app.processEvents()
        self.assertTrue(app._sidebar_peeking)
        self.assertTrue(app._sidebar_collapsed)
        self.assertTrue(app.sidebar.isVisible())
        self.assertEqual(app.sidebar.width(), app._sidebar_width)
        self.assertTrue(app.config.get("layout", {}).get("sidebar_collapsed"))

        # 光标移入侧边栏内部保持显示
        sidebar_center = app.sidebar.mapToGlobal(QPoint(app.sidebar.width() // 2, app.sidebar.height() // 2))
        app._update_sidebar_peek(sidebar_center)
        app._update_sidebar_peek(sidebar_center)
        self.assertTrue(app._sidebar_peeking)
        self.assertTrue(app.sidebar.isVisible())

        # 移出按钮与侧边栏后自动隐藏
        app._update_sidebar_peek(QPoint(app.width() - 40, app.height() - 40))
        app._update_sidebar_peek(QPoint(app.width() - 40, app.height() - 40))
        self.qt_app.processEvents()
        self.assertFalse(app._sidebar_peeking)
        self.assertFalse(app.sidebar.isVisible())
        self.assertTrue(app._sidebar_collapsed)

        # 悬停显示后点击按钮：持久展开并恢复分隔条
        app._update_sidebar_peek(button_rect.center())
        app.toggle_sidebar()
        self.qt_app.processEvents()
        self.assertFalse(app._sidebar_collapsed)
        self.assertFalse(app._sidebar_peeking)
        self.assertTrue(app.sidebar.isVisible())
        self.assertEqual(app.splitter.handleWidth(), 6)
        self.assertFalse(app._sidebar_peek_timer.isActive())

    def test_05_restore_clamped_collapsed_state_and_theme_sync(self):
        from PySide6.QtWidgets import QApplication
        from qcore_watermark.gui.app import SIDEBAR_MAX_WIDTH, WatermarkApp

        app = self.app
        old_theme = app.theme.name
        before_icon = app.sidebar_toggle_btn.icon().cacheKey()
        app.toggle_theme()
        self.assertNotEqual(app.sidebar_toggle_btn.icon().cacheKey(), before_icon)
        self.assertFalse(app.sidebar_toggle_btn.icon().isNull())
        app.toggle_theme()
        self.assertEqual(app.theme.name, old_theme)

        cfg_path = self.tmp_path / "restore_cfg.json"
        cfg_path.write_text(
            '{"layout": {"sidebar_width": 9999, "sidebar_collapsed": true}}',
            encoding="utf-8",
        )
        second = WatermarkApp(
            None, theme_name="light", plugin_dirs=[],
            default_plugin_dir=str(self.tmp_path / "p2"), config_path=str(cfg_path),
        )
        try:
            self.assertEqual(second._sidebar_width, SIDEBAR_MAX_WIDTH)
            self.assertTrue(second._sidebar_collapsed)
            self.assertTrue(second.sidebar.isHidden())
            second.show()
            QApplication.instance().processEvents()
            self.assertFalse(second.sidebar.isVisible())
            second.toggle_sidebar()
            QApplication.instance().processEvents()
            self.assertTrue(second.sidebar.isVisible())
            self.assertEqual(second.sidebar.width(), SIDEBAR_MAX_WIDTH)
        finally:
            second._closing = True
            second.close()
            self.qt_app.processEvents()


if __name__ == "__main__":
    unittest.main()
