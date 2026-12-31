"""设置页“将所有自定义设置恢复为默认值”与标题栏按钮测试。"""

from __future__ import annotations

import os
import unittest
from unittest import mock

from tests._qt_helpers import close_app, make_app, qt_available


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class GuiSettingsResetTests(unittest.TestCase):
    def setUp(self):
        self.qt_app, self.app, self.tmp, self.tmp_path, self.plugin_dir = make_app("qcore_gui_reset_")
        self.app.show()
        self.qt_app.processEvents()

    def tearDown(self):
        close_app(self.qt_app, self.app, self.tmp)

    def test_01_reset_all_custom_settings_to_defaults(self):
        from PySide6.QtWidgets import QMessageBox
        from qcore_watermark.gui.app import SIDEBAR_DEFAULT_WIDTH
        from qcore_watermark.gui.config import DEFAULT_CONFIG, GuiConfig

        app = self.app
        self.addCleanup(lambda: os.environ.pop("QCORE_RESET_TEST_ENV", None))
        app.toggle_theme()
        app.splitter.setSizes([320, max(1, app.splitter.width() - 320)])
        self.qt_app.processEvents()
        app._on_splitter_moved(320, 1)
        app.toggle_sidebar()

        settings = app.tab_instances["settings"]
        settings.default_out_picker.set(str(self.tmp_path / "custom_out"))
        settings.auto_update_cb.setChecked(True)
        app.set_nav_group_collapsed("水印", True)
        app.set_nav_group_collapsed("码工具", True)
        gen = app.tab_instances["generate"]
        gen.strength_spin.setValue(40)
        ext = app.tab_instances["extract"]
        ext.mode.setCurrentIndex(2)
        dec = app.tab_instances["decode"]
        dec.multi_cb.setChecked(False)
        bat = app.tab_instances["batch"]
        bat.overwrite.setChecked(True)
        bat.output_dir.set(str(self.tmp_path / "batch_out"))
        bat.workers_spin.setValue(6)
        api = app.tab_instances["api"]
        api.url_edit.setText("https://example.invalid/api")
        api.url_text.setPlainText("https://example.invalid/a.jpg")
        api.headers_text.setPlainText("X-Test: 1")
        api.body_text.setPlainText('{"a": 1}')
        api.adv_cb.setChecked(True)
        atk = app.tab_instances["attack"]
        atk.jpeg_quality.setText("0.5")
        atk.auto_extract.setChecked(False)
        con = app.tab_instances["console"]
        con._record_history("print('reset-history')")
        custom_plugin_dir = self.tmp_path / "custom_plugins"
        custom_plugin_dir.mkdir()
        app.plugins.add_configured_dir(custom_plugin_dir)
        app.plugins.set_environment({"QCORE_RESET_TEST_ENV": "custom"})
        app.plugins.save_configuration()
        app.config.save()

        with mock.patch("qcore_watermark.gui.tab_about.QMessageBox.question",
                        return_value=QMessageBox.StandardButton.Yes):
            settings._reset_settings()
        self.qt_app.processEvents()

        self.assertEqual(app.theme.name, "light")
        self.assertEqual(app._sidebar_width, SIDEBAR_DEFAULT_WIDTH)
        self.assertFalse(app._sidebar_collapsed)
        self.assertTrue(app.sidebar.isVisible())
        self.assertEqual(app.sidebar.width(), SIDEBAR_DEFAULT_WIDTH)
        self.assertEqual(app.plugins.configured_dirs(), [])
        self.assertEqual(app.plugins.environment, {})
        self.assertNotIn("QCORE_RESET_TEST_ENV", os.environ)
        self.assertEqual(settings.default_out_picker.get(), "")
        self.assertFalse(settings.auto_update_cb.isChecked())
        for group in ("水印", "码工具"):
            self.assertFalse(app.is_nav_group_collapsed(group))
            body = app._nav_group_bodies[group]
            self.assertTrue(body.isVisible())
            arrow = app._nav_group_arrows[group]
            self.assertEqual(arrow.text(), "▾")
        self.assertEqual(gen.strength_spin.value(), 24)
        self.assertEqual(ext.mode.currentIndex(), 0)
        self.assertTrue(dec.multi_cb.isChecked())
        self.assertFalse(bat.overwrite.isChecked())
        self.assertEqual(bat.output_dir.get(), "")
        self.assertEqual(bat.workers_spin.value(), 2)
        self.assertEqual(api.url_edit.text(), "")
        self.assertEqual(api.url_text.toPlainText(), "")
        self.assertEqual(api.headers_text.toPlainText(), "")
        self.assertEqual(api.body_text.toPlainText(), "{}")
        self.assertFalse(api.adv_cb.isChecked())
        self.assertEqual(atk.jpeg_quality.text(), "0.9")
        self.assertTrue(atk.auto_extract.isChecked())
        self.assertEqual(con._history, [])

        saved = GuiConfig(app.config.path)
        self.assertEqual(saved.get("theme"), DEFAULT_CONFIG["theme"])
        self.assertEqual(saved.get("layout"), DEFAULT_CONFIG["layout"])
        self.assertEqual(saved.get("plugins"), DEFAULT_CONFIG["plugins"])
        self.assertEqual(saved.get("update"), DEFAULT_CONFIG["update"])
        self.assertEqual(saved.get("default_output_dir"), "")
        self.assertEqual(saved.get("recent_dirs"), {})
        self.assertEqual(saved.get("extract"), DEFAULT_CONFIG["extract"])
        decode_cfg = saved.section("decode")
        self.assertEqual(decode_cfg.get("effort"), 1)
        self.assertEqual(decode_cfg.get("range"), 0)
        self.assertTrue(decode_cfg.get("multi"))
        # 关闭时页签回写不应再恢复旧的自定义值。
        for tab in app.tab_instances.values():
            handler = getattr(tab, "on_close", None)
            if callable(handler):
                handler()
        app.config.save()
        saved = GuiConfig(app.config.path)
        self.assertEqual(saved.section("generate").get("strength"), "24")
        self.assertEqual(saved.section("api").get("url"), "")
        self.assertFalse(saved.section("batch").get("overwrite"))

    def test_02_native_titlebar_fallback_keeps_header_button(self):
        app = self.app
        # 非 macOS cocoa（如离屏/其他平台）保留内容头部按钮作为回退。
        self.assertIsNone(app._native_titlebar_window())
        app._install_native_sidebar_button()
        self.assertTrue(app.sidebar_toggle_btn.isVisible())
        self.assertTrue(app.header.isVisible())
        self.assertFalse(app.sidebar_toggle_btn.icon().isNull())
        # 展开态使用实心侧栏图标；收起后切回现有（隐藏态）图标。
        expanded_key = app.sidebar_toggle_btn.icon().cacheKey()
        app.set_sidebar_collapsed(True)
        collapsed_key = app.sidebar_toggle_btn.icon().cacheKey()
        self.assertNotEqual(collapsed_key, expanded_key)
        app.set_sidebar_collapsed(False)
        self.assertEqual(app.sidebar_toggle_btn.icon().cacheKey(), expanded_key)

    def test_03_header_settings_icon_matches_nav_icon(self):
        app = self.app
        self.assertTrue(app.header.isVisible())
        self.assertFalse(app.settings_btn.icon().isNull())
        self.assertEqual(app.settings_btn.icon().cacheKey(),
                         app.nav_buttons["settings"].icon().cacheKey())
        theme_before = app.settings_btn.icon().cacheKey()
        app.toggle_theme()
        self.assertNotEqual(app.settings_btn.icon().cacheKey(), theme_before)
        self.assertEqual(app.settings_btn.icon().cacheKey(),
                         app.nav_buttons["settings"].icon().cacheKey())
        app.toggle_theme()

    def test_04_current_image_chip_visibility_follows_tab(self):
        app = self.app
        for key in ("generate", "extract", "blind", "decode", "attack", "recovery"):
            app._select_tab(key)
            self.assertFalse(app.current_chip.isHidden(), key)
        for key in ("codegen", "text", "subtitle", "batch", "api", "capacity",
                    "plugins", "console", "settings", "about"):
            app._select_tab(key)
            self.assertTrue(app.current_chip.isHidden(), key)
        app._select_tab("generate")
        self.assertFalse(app.current_chip.isHidden())

    def test_05_nav_item_visibility_settings_and_persistence(self):
        app = self.app
        app._select_tab("settings")
        settings_tab = app.tab_instances["settings"]
        self.assertIn("batch", settings_tab.nav_item_checkboxes)
        # 取消勾选后隐藏对应导航按钮并写入配置。
        checkbox = settings_tab.nav_item_checkboxes["batch"]
        checkbox.setChecked(False)
        self.assertTrue(app.nav_buttons["batch"].isHidden())
        self.assertIn("batch", app.config.section("layout").get("hidden_nav_items", []))
        from qcore_watermark.gui.config import GuiConfig
        saved = GuiConfig(app.config.path)
        self.assertIn("batch", saved.section("layout").get("hidden_nav_items", []))
        # 整组全部隐藏时，分类容器一并隐藏。
        group_title = app._nav_group_for_tab("batch")
        group_keys = [k for k in app.nav_buttons if app._nav_group_for_tab(k) == group_title]
        for key in group_keys:
            app.set_nav_item_visible(key, False, save=True)
        self.assertTrue(app._nav_group_widgets[group_title].isHidden())
        for key in group_keys:
            app.set_nav_item_visible(key, True, save=True)
        self.assertFalse(app._nav_group_widgets[group_title].isHidden())
        # 重新勾选后恢复显示并从隐藏列表移除。
        checkbox = settings_tab.nav_item_checkboxes["batch"]
        checkbox.setChecked(True)
        self.assertFalse(app.nav_buttons["batch"].isHidden())
        self.assertNotIn("batch", app.config.section("layout").get("hidden_nav_items", []))
        app._select_tab("generate")


if __name__ == "__main__":
    unittest.main()
