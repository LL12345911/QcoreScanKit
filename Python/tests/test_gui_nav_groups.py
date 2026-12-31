"""左侧导航分类折叠与「设置」「关于」页拆分测试。"""

from __future__ import annotations

import unittest

from tests._qt_helpers import close_app, make_app, qt_available


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class GuiNavGroupTests(unittest.TestCase):
    def setUp(self):
        self.qt_app, self.app, self.tmp, self.tmp_path, self.plugin_dir = make_app("qcore_gui_navgroups_")
        self.app.show()
        self.qt_app.processEvents()

    def tearDown(self):
        close_app(self.qt_app, self.app, self.tmp)

    def test_01_grouped_navigation_and_split_pages(self):
        from PySide6.QtCore import Qt
        from PySide6.QtTest import QTest
        from qcore_watermark.gui.app import NAV_GROUP_ITEMS

        app = self.app
        expected = [
            ("水印", ["generate", "extract", "blind", "text"]),
            ("码工具", ["codegen", "decode"]),
            ("批量与修复", ["batch", "api", "subtitle"]),
            ("分析与恢复", ["attack", "recovery", "capacity"]),
            ("扩展", ["plugins", "console", "settings", "about"]),
        ]
        self.assertEqual([(g, list(keys)) for g, keys in NAV_GROUP_ITEMS], expected)
        self.assertEqual(list(app.nav_buttons.keys()), [k for _g, keys in expected for k in keys])
        self.assertEqual(list(app._nav_group_headers.keys()), [g for g, _keys in expected])
        for group, _keys in expected:
            header = app._nav_group_headers[group]
            self.assertEqual(header.objectName(), "sidebarGroupButton")
            self.assertIn(group, header.accessibleName())
            self.assertTrue(app._nav_group_bodies[group].isVisible())

        # 「设置」与「关于」拆分为两个独立页面。
        self.assertIn("settings", app.tab_instances)
        self.assertIn("about", app.tab_instances)
        self.assertEqual(app.tab_titles["settings"], "设置")
        self.assertEqual(app.tab_titles["about"], "关于")
        settings = app.tab_instances["settings"]
        about = app.tab_instances["about"]
        for attr in ("default_out_picker", "auto_update_cb", "check_text", "reset_settings_btn"):
            self.assertTrue(hasattr(settings, attr), attr)
        self.assertFalse(hasattr(about, "default_out_picker"))
        self.assertFalse(hasattr(about, "auto_update_cb"))
        for attr in ("open_plugin_dir_btn", "open_python_dir_btn"):
            self.assertTrue(hasattr(about, attr), attr)

        app._select_tab("settings")
        self.assertEqual(app.header_group.text(), "扩展")
        app._select_tab("about")
        self.assertEqual(app.header_group.text(), "扩展")

        # 头部设置按钮进入新「设置」页。
        QTest.mouseClick(app.settings_btn, Qt.MouseButton.LeftButton)
        self.qt_app.processEvents()
        self.assertEqual(app.current_key, "settings")

        sheet = self.qt_app.styleSheet()
        self.assertIn("QPushButton#sidebarGroupButton", sheet)
        self.assertIn("QLabel#sidebarGroupArrow", sheet)

    def test_02_toggle_collapse_hides_buttons_and_persists(self):
        from PySide6.QtCore import Qt
        from PySide6.QtTest import QTest
        from qcore_watermark.gui.config import GuiConfig

        app = self.app
        app._select_tab("generate")
        self.qt_app.processEvents()
        header = app._nav_group_headers["水印"]
        body = app._nav_group_bodies["水印"]
        arrow = app._nav_group_arrows["水印"]
        self.assertTrue(body.isVisible())
        self.assertTrue(app.nav_buttons["generate"].isVisible())
        self.assertEqual(arrow.text(), "▾")

        QTest.mouseClick(header, Qt.MouseButton.LeftButton)
        self.qt_app.processEvents()
        self.assertTrue(app.is_nav_group_collapsed("水印"))
        self.assertFalse(body.isVisible())
        self.assertFalse(app.nav_buttons["generate"].isVisible())
        self.assertTrue(header.isVisible())
        self.assertEqual(arrow.text(), "▸")
        self.assertIn("展开 水印", header.toolTip())
        # 折叠当前页所在分类不改变已打开的页面与选中状态。
        self.assertEqual(app.current_key, "generate")
        self.assertTrue(app.nav_buttons["generate"].isChecked())
        self.assertIs(app.stack.currentWidget(), app.tab_instances["generate"])
        saved = GuiConfig(app.config.path)
        self.assertEqual(saved.get("layout", {}).get("nav_collapsed_groups"), ["水印"])

        QTest.mouseClick(header, Qt.MouseButton.LeftButton)
        self.qt_app.processEvents()
        self.assertFalse(app.is_nav_group_collapsed("水印"))
        self.assertTrue(body.isVisible())
        self.assertTrue(app.nav_buttons["generate"].isVisible())
        self.assertEqual(arrow.text(), "▾")
        self.assertIn("折叠 水印", header.toolTip())
        saved = GuiConfig(app.config.path)
        self.assertEqual(saved.get("layout", {}).get("nav_collapsed_groups"), [])

    def test_03_selecting_collapsed_group_auto_expands(self):
        from qcore_watermark.gui.config import GuiConfig

        app = self.app
        app._select_tab("generate")
        app.set_nav_group_collapsed("水印", True)
        self.assertFalse(app._nav_group_bodies["水印"].isVisible())

        app._select_tab("text")
        self.qt_app.processEvents()
        self.assertFalse(app.is_nav_group_collapsed("水印"))
        self.assertTrue(app._nav_group_bodies["水印"].isVisible())
        self.assertEqual(app._nav_group_arrows["水印"].text(), "▾")
        self.assertTrue(app.nav_buttons["text"].isChecked())
        saved = GuiConfig(app.config.path)
        self.assertEqual(saved.get("layout", {}).get("nav_collapsed_groups"), [])

        # 其他分类的折叠状态不受影响。
        app.set_nav_group_collapsed("码工具", True)
        app._select_tab("text")
        self.assertTrue(app.is_nav_group_collapsed("码工具"))

    def test_04_persistence_restore_and_plugin_group_fold(self):
        from PySide6.QtWidgets import QApplication
        from qcore_watermark.gui.app import PLUGIN_NAV_GROUP, WatermarkApp
        from qcore_watermark.gui.plugins import EXAMPLE_PLUGIN_SOURCE

        app = self.app
        # 插件页签分组：折叠后刷新插件列表仍保持折叠并正常挂接按钮。
        plugin_file = self.plugin_dir / "nav_group_plugin.py"
        plugin_file.write_text(EXAMPLE_PLUGIN_SOURCE, encoding="utf-8")
        app.plugins.load_all()
        app.refresh_plugins_ui()
        self.qt_app.processEvents()
        self.assertIn(PLUGIN_NAV_GROUP, app._nav_group_headers)
        plugin_keys = [k for k in app.nav_buttons if k.startswith("plugin:")]
        self.assertTrue(plugin_keys)
        app.set_nav_group_collapsed(PLUGIN_NAV_GROUP, True)
        self.assertFalse(app._nav_group_bodies[PLUGIN_NAV_GROUP].isVisible())
        plugin_file.unlink()
        plugin_file.write_text(EXAMPLE_PLUGIN_SOURCE, encoding="utf-8")
        app.plugins.load_all()
        app.refresh_plugins_ui()
        self.qt_app.processEvents()
        self.assertTrue(app.is_nav_group_collapsed(PLUGIN_NAV_GROUP))
        self.assertFalse(app._nav_group_bodies[PLUGIN_NAV_GROUP].isVisible())
        plugin_keys = [k for k in app.nav_buttons if k.startswith("plugin:")]
        self.assertTrue(plugin_keys)

        # 重启后恢复折叠分类；当前页所在分类会自动展开。
        cfg_path = self.tmp_path / "restore_nav_cfg.json"
        cfg_path.write_text(
            '{"last_tab": "attack", "layout": {"sidebar_width": 260, '
            '"sidebar_collapsed": false, "nav_collapsed_groups": ["码工具", "水印", "批量与修复"]}}',
            encoding="utf-8",
        )
        second = WatermarkApp(
            None, theme_name="light", plugin_dirs=[],
            default_plugin_dir=str(self.tmp_path / "p2"), config_path=str(cfg_path),
        )
        try:
            second.show()
            QApplication.instance().processEvents()
            self.assertEqual(second.current_key, "attack")
            self.assertTrue(second.is_nav_group_collapsed("码工具"))
            self.assertTrue(second.is_nav_group_collapsed("水印"))
            self.assertTrue(second.is_nav_group_collapsed("批量与修复"))
            self.assertFalse(second.is_nav_group_collapsed("分析与恢复"))
            self.assertEqual(second._nav_group_arrows["码工具"].text(), "▸")
            self.assertTrue(second._nav_group_headers["码工具"].isVisible())
            self.assertFalse(second.nav_buttons["codegen"].isVisible())
            # 折叠当前页所在分类后，再次切页进入自动展开。
            second.set_nav_group_collapsed("分析与恢复", True)
            second._select_tab("recovery")
            self.assertFalse(second.is_nav_group_collapsed("分析与恢复"))
            self.assertTrue(second.nav_buttons["recovery"].isChecked())
            second.reset_sidebar_layout(save=False)
            for group in ("水印", "码工具", "批量与修复", "分析与恢复", "扩展"):
                self.assertFalse(second.is_nav_group_collapsed(group))
                self.assertTrue(second._nav_group_bodies[group].isVisible())
        finally:
            second._closing = True
            second.close()
            QApplication.instance().processEvents()


if __name__ == "__main__":
    unittest.main()
