"""PySide6 图形界面功能细节测试：配置、校验、历史、批量、设置、恢复与攻击。"""

from __future__ import annotations

import json
import unittest
from pathlib import Path
from unittest import mock

from PIL import Image

from tests._qt_helpers import close_app, make_app, pump, qt_available


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class GuiFeatureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt_app, cls.app, cls.tmp, cls.tmp_path, cls.plugin_dir = make_app("qcore_gui_feat_")

    @classmethod
    def tearDownClass(cls):
        close_app(cls.qt_app, cls.app, cls.tmp)

    def pump(self, timeout: float = 30.0, condition=None):
        return pump(self.qt_app, self.app, timeout, condition)

    def test_01_config_persistence_recent_and_corrupt_fallback(self):
        from qcore_watermark.gui.config import GuiConfig
        cfg = GuiConfig(self.tmp_path / "cfg_persist.json")
        (self.tmp_path / "recent_a").mkdir(exist_ok=True)
        (self.tmp_path / "recent_b").mkdir(exist_ok=True)
        cfg.set("default_output_dir", str(self.tmp_path / "out_default"))
        cfg.push_recent_dir(str(self.tmp_path / "recent_a"), "image")
        cfg.push_recent_dir(str(self.tmp_path / "recent_b"), "image")
        cfg.save()
        loaded = GuiConfig(self.tmp_path / "cfg_persist.json")
        self.assertEqual(loaded.get("default_output_dir"), str(self.tmp_path / "out_default"))
        self.assertEqual(Path(loaded.recent_dir("image")).resolve(), (self.tmp_path / "recent_b").resolve())
        loaded.clear_recent_dirs()
        self.assertEqual(loaded.recent_dir("image"), "")
        bad = self.tmp_path / "bad_config.json"
        bad.write_text("{not valid json", encoding="utf-8")
        bad_cfg = GuiConfig(bad)
        self.assertEqual(bad_cfg.get("theme"), "light")
        cfg.set("theme", "dark")
        cfg.reset()
        self.assertEqual(cfg.get("theme"), "light")
        self.assertEqual(cfg.get("default_output_dir"), "")

    def test_02_generate_validation_capacity_and_strength(self):
        app = self.app
        app._select_tab("generate")
        gen = app.tab_instances["generate"]
        gen.payload_text.setPlainText("")
        gen._update_capacity()
        # 校验失败时保留生成按钮可见可用，仅提示错误（运行中才隐藏）。
        self.assertTrue(gen.run_btn.isEnabled())
        self.assertTrue(gen.error_label.text())

        gen.payload_text.setPlainText("Validate-2026")
        gen.width_spin.setValue(600)
        gen.height_spin.setValue(600)
        gen.strength_spin.setValue(24)
        gen._update_capacity()
        self.assertTrue(gen.run_btn.isEnabled())
        cap = gen.capacity_label.text()
        self.assertIn("13 字节", cap)
        self.assertIn("600×600", cap)

        gen.strength_spin.setValue(64)
        gen.strength_slider.setValue(200)  # slider 自身范围限制为 8..64
        gen.strength_spin.setValue(99)
        gen.strength_spin.setValue(24)
        gen._on_strength_slider(30)
        self.assertEqual(gen.strength_spin.value(), 30)
        gen._on_strength_spin(24)
        self.assertEqual(gen.strength_slider.value(), 24)

        self.assertGreaterEqual(gen.width_spin.minimum(), 16)
        gen.width_spin.setValue(gen.width_spin.minimum())
        gen.height_spin.setValue(gen.height_spin.minimum())
        gen._update_capacity()
        self.assertTrue(gen.run_btn.isEnabled())
        gen.width_spin.setValue(600)
        gen.height_spin.setValue(600)
        gen._update_capacity()

    def test_03_settings_self_check_and_reset_settings(self):
        app = self.app
        app._select_tab("settings")
        settings = app.tab_instances["settings"]
        settings._run_self_check()
        text = settings.check_text.toPlainText()
        self.assertIn("[通过] PySide6", text)
        self.assertIn("[通过] 水印核心模块", text)
        self.assertIn("[通过] 盲水印模块", text)
        self.assertNotIn("[失败]", text)
        target = self.tmp_path / "default_out_from_picker"
        settings.default_out_picker.set(str(target))
        self.assertEqual(app.config.get("default_output_dir") or "", str(target))
        with mock.patch("qcore_watermark.gui.tab_about.QMessageBox.question",
                        return_value=__import__("PySide6.QtWidgets", fromlist=["QMessageBox"]).QMessageBox.StandardButton.Yes):
            settings._reset_settings()
        self.assertEqual(app.config.get("default_output_dir") or "", "")
        settings._toggle_theme()
        self.assertEqual(app.theme.name, "dark")
        settings._toggle_theme()
        self.assertEqual(app.theme.name, "light")

    def test_04_console_history_persistence(self):
        app = self.app
        app._select_tab("console")
        con = app.tab_instances["console"]
        marker = "history_marker_2026 = 123\nprint('hist', history_marker_2026)\n"
        con.code.setPlainText(marker)
        con._run_code()
        self.assertTrue(self.pump(condition=lambda: not app.busy))
        out_text = con.output.toPlainText()
        self.assertIn("hist 123", out_text)
        self.assertIn("耗时", out_text)
        self.assertTrue(any("history_marker_2026" in item.get("source", "") for item in con._history))
        hist = app.config.get("console", {}).get("history", [])
        self.assertTrue(any("history_marker_2026" in item.get("source", "") for item in hist))
        con.code.setPlainText("")
        con.history_choice.setCurrentIndex(0)
        con._restore_history(0)
        self.assertIn("history_marker_2026", con.code.toPlainText())
        con._reset_namespace()
        self.assertIn("watermark", con.namespace)
        self.assertNotIn("history_marker_2026", con.namespace)

    def test_05_attack_preset_history_filter_and_export(self):
        app = self.app
        app._select_tab("attack")
        atk = app.tab_instances["attack"]
        idx = next(i for i in range(atk.attack_choice.count()) if atk.attack_choice.itemText(i).startswith("rotate（"))
        atk.attack_choice.setCurrentIndex(idx)
        atk._show_params()
        preset_idx = next(i for i in range(atk.preset_choice.count()) if atk.preset_choice.itemText(i) == "轻度")
        atk.preset_choice.setCurrentIndex(preset_idx)
        atk._apply_preset()
        self.assertEqual(atk.param_edits["rotate"]["angle"].text(), "5")
        heavy = next(i for i in range(atk.preset_choice.count()) if atk.preset_choice.itemText(i) == "重度")
        atk.preset_choice.setCurrentIndex(heavy)
        atk._apply_preset()
        self.assertEqual(atk.param_edits["rotate"]["angle"].text(), "30")

        atk._history.clear()
        atk.history_tree.clear()
        atk._append_history({"label": "rotate", "params": {"angle_degrees": 5}, "verify": {"text": "OK-1"},
                             "verify_enabled": True, "path": ""}, "验证成功")
        atk._append_history({"label": "rotate", "params": {"angle_degrees": 30}, "verify": {"error": "未检出"},
                             "verify_enabled": True, "path": ""}, "未检出")
        self.assertEqual(atk.history_tree.topLevelItemCount(), 2)
        atk.only_failed_history.setChecked(True)
        atk._refresh_history_view()
        self.assertEqual(atk.history_tree.topLevelItemCount(), 1)
        self.assertIn("失败/异常 1", atk.history_count_label.text())
        atk.only_success_history.setChecked(True)
        atk._refresh_history_view()
        self.assertFalse(atk.only_failed_history.isChecked())
        self.assertEqual(atk.history_tree.topLevelItemCount(), 1)
        self.assertEqual(atk.history_tree.topLevelItem(0).text(2), "验证成功")
        self.assertIn("成功 1", atk.history_count_label.text())
        atk.only_failed_history.setChecked(True)
        atk._refresh_history_view()
        self.assertFalse(atk.only_success_history.isChecked())
        self.assertEqual(atk.history_tree.topLevelItemCount(), 1)
        self.assertEqual(atk.history_tree.topLevelItem(0).text(2), "未检出")
        atk.only_failed_history.setChecked(False)
        atk._refresh_history_view()
        export_path = self.tmp_path / "attack_history.json"
        with mock.patch("qcore_watermark.gui.tab_attack.QFileDialog.getSaveFileName",
                        return_value=(str(export_path), "JSON (*.json)")):
            atk._export_history()
        self.assertTrue(export_path.exists())
        self.assertIn("未检出", export_path.read_text(encoding="utf-8"))
        atk._clear_history()
        self.assertEqual(len(atk._history), 0)

    def test_06_batch_filter_and_retry_failed(self):
        from qcore_watermark import watermark
        app = self.app
        app._select_tab("batch")
        bat = app.tab_instances["batch"]
        img_path = self.tmp_path / "retry_source.png"
        watermark.create_carrier_image("RetryPayload-2026", 600, 600).save(img_path)
        bat._clear_files()
        bat.operation.setCurrentIndex(0)
        bat._sync_operation()
        bat._results = [
            {"file": str(img_path), "name": img_path.name, "relative": "root/retry_source.png",
             "index": 1, "status": "失败", "summary": "模拟失败", "output": "", "error": "模拟失败",
             "text": "", "payload": "", "algorithm": None, "algorithm_name": "", "extended": False,
             "confidence": 0.0, "frame_bits": 0, "block_count": 0, "width": 0, "height": 0,
             "elapsed_ms": 1, "relative_path": "root/retry_source.png"},
            {"file": str(img_path), "name": "ok.png", "relative": "root/ok.png",
             "index": 2, "status": "成功", "summary": "text='x'", "output": "", "error": "",
             "text": "x", "payload": "x", "algorithm": 0, "algorithm_name": "dct", "extended": False,
             "confidence": 1.0, "frame_bits": 0, "block_count": 0, "width": 600, "height": 600,
             "elapsed_ms": 1, "relative_path": "root/ok.png"},
        ]
        bat._refresh_result_view()
        self.assertEqual(bat.result_tree.topLevelItemCount(), 2)
        self.assertIn("成功 1 / 失败 1", bat.result_count_label.text())
        self.assertTrue(bat.export_json_btn.isEnabled())
        viewer = bat.result_preview.viewer_data()
        self.assertEqual(len(viewer[0]), 2)
        self.assertEqual(viewer[1], 0)
        viewer[3](1)
        self.assertEqual(bat._selected_result_record()["status"], "成功")
        self.assertEqual(bat.result_preview.viewer_data()[1], 1)
        bat.only_failed.setChecked(True)
        bat._refresh_result_view()
        self.assertEqual(bat.result_tree.topLevelItemCount(), 1)
        bat.only_success.setChecked(True)
        bat._refresh_result_view()
        self.assertFalse(bat.only_failed.isChecked())
        self.assertEqual(bat.result_tree.topLevelItemCount(), 1)
        self.assertEqual(bat.result_tree.topLevelItem(0).text(1), "成功")
        bat.only_failed.setChecked(True)
        bat._refresh_result_view()
        self.assertFalse(bat.only_success.isChecked())
        self.assertEqual(bat.result_tree.topLevelItemCount(), 1)
        self.assertEqual(bat.result_tree.topLevelItem(0).text(1), "失败")
        bat._retry_failed()
        self.assertTrue(self.pump(timeout=40, condition=lambda: not app.busy and len(bat._results) >= 1
                                  and bat._results[0].get("status") == "成功"))
        self.assertEqual(len(bat._files), 1)
        self.assertEqual(bat._results[0]["status"], "成功")
        self.assertEqual(bat._results[0]["relative"], "root/retry_source.png")
        bat.only_failed.setChecked(False)
        bat._refresh_result_view()
        self.assertIn("elapsed_ms", bat._results[0])

    def test_065_path_picker_and_busy_state_guards(self):
        from qcore_watermark.gui.common import PathPicker
        app = self.app
        calls = []
        picker = PathPicker(None, "测试路径", mode="open", on_change=calls.append)
        picker.set(str(self.tmp_path / "missing.png"))
        self.assertEqual(len(calls), 1)
        picker.set(str(self.tmp_path / "noext"))
        self.assertEqual(len(calls), 2)
        bad = self.tmp_path / "noext"
        bad.write_text("x", encoding="utf-8")
        picker.edit.setText(str(bad))
        picker._on_focus_out()
        self.assertIn("扩展名", picker.hint_label.text())
        ext = app.tab_instances["extract"]
        ext.image_picker.set(str(self.tmp_path / "definitely_missing.png"))
        self.assertIn("不存在", ext.image_picker.hint_label.text())

        app._select_tab("generate")
        gen = app.tab_instances["generate"]
        gen.payload_text.setPlainText("BusyTest")
        gen.width_spin.setValue(600)
        gen.height_spin.setValue(600)
        gen._update_capacity()
        self.assertTrue(gen.run_btn.isEnabled())
        app._select_tab("extract")
        ext.image_picker.set(str(self.tmp_path / "missing2.png"))
        app.busy = True
        try:
            gen._run_generate()
            self.assertTrue(gen.run_btn.isEnabled())
            ext._run_extract()
            self.assertTrue(ext.run_btn.isEnabled())
        finally:
            app.busy = False

        app._select_tab("capacity")
        cap = app.tab_instances["capacity"]
        cap.width_edit.setText("600")
        cap.height_edit.setText("600")
        cap._query_capacity()
        self.assertIsNotNone(cap._last_capacity_bytes)
        cap.width_edit.setText("0")
        cap._query_capacity()
        self.assertIsNone(cap._last_capacity_bytes)
        self.assertIn("参数错误", cap.capacity_text.toPlainText())

    def test_066_post_callback_exception_does_not_break_queue(self):
        app = self.app
        marker: list[str] = []
        app.post(lambda: (_ for _ in ()).throw(RuntimeError("simulated callback error")))
        app.post(lambda: marker.append("after-bad-callback"))
        self.assertTrue(self.pump(timeout=5, condition=lambda: "after-bad-callback" in marker))

    def test_07_plugin_result_theme_persist(self):
        app = self.app
        app._select_tab("plugins")
        pt = app.tab_instances["plugins"]
        pt._on_tool_result({"text": "hello-plugin"})
        self.assertIn("hello-plugin", pt.result_text.toPlainText())
        pt._on_tool_error(RuntimeError("boom"), "trace")
        self.assertIn("boom", pt.result_text.toPlainText())
        app._select_tab("settings")
        settings = app.tab_instances["settings"]
        settings._toggle_theme()
        self.assertEqual(app.theme.name, "dark")
        self.assertEqual(app.config.get("theme"), "dark")
        settings._toggle_theme()
        self.assertEqual(app.theme.name, "light")
        self.assertEqual(app.config.get("theme"), "light")

    def test_078_plugin_uninstall_managed_and_external(self):
        from PySide6.QtWidgets import QMessageBox
        from qcore_watermark.gui.plugins import EXAMPLE_PLUGIN_SOURCE

        app = self.app
        managed = self.plugin_dir / "uninstall_managed.py"
        external = self.tmp_path / "uninstall_external.py"
        managed.write_text(EXAMPLE_PLUGIN_SOURCE, encoding="utf-8")
        external.write_text(EXAMPLE_PLUGIN_SOURCE, encoding="utf-8")
        self.addCleanup(lambda: managed.unlink() if managed.exists() else None)
        self.addCleanup(lambda: external.unlink() if external.exists() else None)
        app.plugins.add_manual_file(external)
        app.plugins.load_all()
        app.refresh_plugins_ui()
        self.qt_app.processEvents()
        app._select_tab("plugins")
        pt = app.tab_instances["plugins"]
        self.qt_app.processEvents()

        def find_item(name: str):
            for i in range(pt.plugin_tree.topLevelItemCount()):
                item = pt.plugin_tree.topLevelItem(i)
                if item.text(0) == name:
                    return item
            return None

        managed_item = find_item("uninstall_managed")
        self.assertIsNotNone(managed_item)
        pt.plugin_tree.setCurrentItem(managed_item)
        self.qt_app.processEvents()
        self.assertTrue(pt.uninstall_btn.isEnabled())
        with mock.patch("qcore_watermark.gui.tab_plugins.QMessageBox.question",
                        return_value=QMessageBox.StandardButton.Yes):
            pt._uninstall_selected()
        self.qt_app.processEvents()
        self.assertFalse(managed.exists())
        self.assertIsNone(find_item("uninstall_managed"))
        self.assertFalse([k for k in app.tab_instances if "uninstall_managed" in k])

        external_item = find_item("uninstall_external")
        self.assertIsNotNone(external_item)
        pt.plugin_tree.setCurrentItem(external_item)
        self.qt_app.processEvents()
        with mock.patch("qcore_watermark.gui.tab_plugins.QMessageBox.question",
                        return_value=QMessageBox.StandardButton.Yes):
            pt._uninstall_selected()
        self.qt_app.processEvents()
        self.assertTrue(external.exists(), "外部手动插件卸载时不应删除原文件")
        self.assertIsNone(find_item("uninstall_external"))
        self.assertNotIn(external.resolve(), app.plugins.manual_files)
        self.assertFalse([k for k in app.tab_instances if k.startswith("plugin:")])

    def test_075_preview_click_large_view_and_keyboard_switch(self):
        from PySide6.QtCore import Qt
        from PySide6.QtTest import QTest
        from qcore_watermark.gui.common import ImagePreview, ImageViewerDialog
        paths = []
        for idx, color in enumerate(("red", "green", "blue"), start=1):
            path = self.tmp_path / f"viewer_{idx}.png"
            Image.new("RGB", (80 + idx * 10, 60), color).save(path)
            paths.append(path)
        changes = []
        dlg = ImageViewerDialog(paths, 0, titles=["第一张", "第二张", "第三张"],
                                on_index_changed=changes.append)
        dlg.show()
        self.qt_app.processEvents()
        self.assertEqual(dlg.counter_label.text(), "1 / 3")
        self.assertEqual(dlg.title_label.text(), "第一张")
        self.assertEqual(dlg.thumb_list.count(), 3)
        self.assertTrue(dlg._thumb_holder.isVisible())
        self.assertFalse(dlg.thumb_list.item(0).icon().isNull())
        QTest.keyClick(dlg, Qt.Key.Key_Right)
        self.qt_app.processEvents()
        self.assertEqual(dlg.current_index, 1)
        self.assertEqual(dlg.counter_label.text(), "2 / 3")
        self.assertEqual(dlg.title_label.text(), "第二张")
        self.assertEqual(changes[-1], 1)
        QTest.keyClick(dlg, Qt.Key.Key_D)
        self.assertEqual(dlg.current_index, 2)
        QTest.keyClick(dlg, Qt.Key.Key_Right)
        self.assertEqual(dlg.current_index, 0)
        QTest.keyClick(dlg, Qt.Key.Key_Left)
        self.assertEqual(dlg.current_index, 2)
        QTest.keyClick(dlg, Qt.Key.Key_Home)
        self.assertEqual(dlg.current_index, 0)
        dlg._on_thumb_clicked(dlg.thumb_list.item(1))
        self.assertEqual(dlg.current_index, 1)
        self.assertEqual(changes[-1], 1)
        QTest.keyClick(dlg, Qt.Key.Key_End)
        self.assertEqual(dlg.current_index, 2)
        dlg.close()

        preview = ImagePreview(None, min_height=100)
        preview.resize(220, 160)
        preview.set_image(paths[0])
        self.assertEqual(len(preview.viewer_data()[0]), 1)
        with mock.patch("qcore_watermark.gui.common.ImageViewerDialog.exec", return_value=0) as exec_mock:
            QTest.mouseClick(preview, Qt.MouseButton.LeftButton, pos=preview.rect().center())
            self.qt_app.processEvents()
            exec_mock.assert_called_once()
        preview.clear()
        self.assertEqual(preview.viewer_data()[0], [])

    def test_076_ui_visual_assets_selected_state_and_chip(self):
        from PySide6.QtCore import Qt
        from PySide6.QtTest import QTest
        from qcore_watermark.gui.common import asset_path
        app = self.app
        for name in ("logo.png", "empty_batch.png", "empty_api.png", "empty_preview.png",
                     "nav_generate.png", "nav_generate_active.png",
                     "nav_codegen.png", "nav_codegen_active.png",
                     "nav_decode.png", "nav_decode_active.png",
                     "nav_extract.png", "nav_extract_active.png",
                     "check.png", "chevron.png",
                     "chevron_light.png", "chevron_dark.png", "chevron_up_light.png", "chevron_up_dark.png",
                     "checkbox_off.png", "checkbox_on.png", "checkbox_on_hover.png",
                     "checkbox_off_disabled.png", "checkbox_on_disabled.png",
                     "radio_off.png", "radio_on.png", "radio_on_hover.png",
                     "radio_off_disabled.png", "radio_on_disabled.png"):
            self.assertTrue(asset_path(name).is_file(), name)
        sheet = self.qt_app.styleSheet()
        from qcore_watermark.gui.common import DARK_PALETTE, LIGHT_PALETTE
        for token in ("checkbox_on.png", "radio_on.png", "QPushButton#sidebarButton:checked",
                      LIGHT_PALETTE["sidebar_selected_from"], LIGHT_PALETTE["sidebar_border"],
                      "border-left: 4px solid", "QSlider::handle:horizontal",
                      "QWidget#appStatusBar"):
            self.assertIn(token, sheet)
        self.assertEqual(LIGHT_PALETTE["header"], LIGHT_PALETTE["bg"])
        self.assertEqual(DARK_PALETTE["header"], DARK_PALETTE["bg"])
        # 浅色主题采用类似豆包工作的白灰中性配色：浅色侧栏配深色文字。
        self.assertEqual(LIGHT_PALETTE["sidebar"], LIGHT_PALETTE["bg"])
        self.assertEqual(LIGHT_PALETTE["sidebar_top"], LIGHT_PALETTE["bg"])
        self.assertEqual(LIGHT_PALETTE["sidebar_text"], LIGHT_PALETTE["text"])
        self.assertNotEqual(LIGHT_PALETTE["nav_icon"], LIGHT_PALETTE["nav_icon_active"])
        self.assertNotEqual(LIGHT_PALETTE["accent"], "#24292F")
        self.assertEqual(app.nav_buttons["generate"].styleSheet(), "")
        app.show()
        app._select_tab("generate")
        self.qt_app.processEvents()
        for key, button in app.nav_buttons.items():
            self.assertFalse(button.icon().isNull(), key)
        self.assertTrue(app.nav_buttons["generate"].isChecked())
        self.assertFalse(app.nav_buttons["batch"].isChecked())
        self.assertEqual(app.header_group.text(), "水印")
        self.assertIn("Ctrl+1", app.nav_buttons["generate"].toolTip())
        app._select_tab("attack")
        self.assertEqual(app.header_group.text(), "分析与恢复")
        self.assertTrue(app.nav_buttons["attack"].isChecked())
        self.assertFalse(app.nav_buttons["generate"].isChecked())

        img_path = self.tmp_path / "chip_image.png"
        Image.new("RGB", (160, 120), (50, 120, 230)).save(img_path)
        app.set_current_image(str(img_path))
        self.qt_app.processEvents()
        self.assertIn("当前图片：", app.current_image_label.text())
        self.assertIn("chip_image.png", app.current_image_label.text())
        self.assertIsNotNone(app.current_chip.thumb_label.pixmap())
        self.assertEqual(app.current_chip.viewer_data()[0], [str(img_path.resolve())])
        with mock.patch("qcore_watermark.gui.common.ImageViewerDialog.exec", return_value=0) as exec_mock:
            QTest.mouseClick(app.current_chip, Qt.MouseButton.LeftButton,
                             pos=app.current_chip.rect().center())
            self.qt_app.processEvents()
            exec_mock.assert_called_once()

        old_theme = app.theme.name
        before_icon = app.nav_buttons["generate"].icon().cacheKey()
        app.toggle_theme()
        self.assertNotEqual(app.theme.name, old_theme)
        self.assertFalse(app.theme_btn.icon().isNull())
        self.assertNotEqual(app.nav_buttons["generate"].icon().cacheKey(), before_icon)
        app.toggle_theme()
        self.assertEqual(app.theme.name, old_theme)

    def test_077_preview_cache_and_gallery_performance(self):
        import os
        from qcore_watermark.gui import common
        path = self.tmp_path / "cache_source.png"
        Image.new("RGB", (200, 150), (30, 90, 180)).save(path)
        common.clear_preview_cache()
        with mock.patch("qcore_watermark.gui.common.Image.open", wraps=Image.open) as open_mock:
            pix1, thumb1 = common.load_preview(path, max_size=(120, 120))
            pix2, thumb2 = common.load_preview(path, max_size=(120, 120))
            self.assertEqual(open_mock.call_count, 1)
            self.assertEqual(pix1.cacheKey(), pix2.cacheKey())
        self.assertEqual(thumb1.size, (120, 90))
        self.assertLessEqual(thumb1.width, 120)
        stat = path.stat()
        Image.new("RGB", (300, 100), (200, 80, 40)).save(path)
        os.utime(path, ns=(stat.st_atime_ns, stat.st_mtime_ns + 1_000_000_000))
        with mock.patch("qcore_watermark.gui.common.Image.open", wraps=Image.open) as open_mock:
            pix3, thumb3 = common.load_preview(path, max_size=(120, 120))
            self.assertEqual(open_mock.call_count, 1)
        self.assertEqual(thumb3.size, (120, 40))
        self.assertNotEqual(pix1.cacheKey(), pix3.cacheKey())

        big_path = self.tmp_path / "big_preview.png"
        Image.new("RGB", (1800, 1200), (90, 160, 90)).save(big_path)
        preview = common.ImagePreview(None, min_height=100)
        preview.set_image(big_path)
        self.assertIsNotNone(preview.image)
        self.assertLessEqual(preview.image.width, 1400)
        self.assertLess(preview.image.width, 1800)
        preview.clear("暂无预览")
        self.assertFalse(preview.label.pixmap().isNull())
        self.assertIn("暂无预览", preview.empty_label.text())
        common.clear_preview_cache()

    def test_078_card_titles_and_layout_alignment(self):
        from PySide6.QtCore import QPoint
        from PySide6.QtWidgets import QLabel, QSizePolicy
        app = self.app
        app.show()
        app._select_tab("extract")
        ext = app.tab_instances["extract"]
        ext.show_adv.setChecked(False)
        self.qt_app.processEvents()
        left_card = ext.adv_frame.parentWidget()
        self.assertIsNotNone(left_card.title_label)
        self.assertEqual(left_card.title_label.sizePolicy().verticalPolicy(), QSizePolicy.Policy.Fixed)
        self.assertLessEqual(left_card.title_label.mapTo(left_card, QPoint(0, 0)).y(), 24)
        self.assertTrue(ext.adv_frame.isHidden())
        self.assertIsNotNone(left_card.parentWidget().layout())
        ext.show_adv.setChecked(True)
        self.qt_app.processEvents()
        self.assertFalse(ext.adv_frame.isHidden())
        self.assertLessEqual(left_card.title_label.mapTo(left_card, QPoint(0, 0)).y(), 24)

        app._select_tab("plugins")
        plugins = app.tab_instances["plugins"]
        self.qt_app.processEvents()
        plugin_card = plugins.plugin_tree.parentWidget()
        title = plugin_card.findChild(QLabel, "section")
        self.assertIsNotNone(title)
        self.assertLessEqual(title.mapTo(plugin_card, QPoint(0, 0)).y(), 24)
        self.assertGreaterEqual(plugins.plugin_tree.height(), 160)

        app._select_tab("recovery")
        rec = app.tab_instances["recovery"]
        self.assertEqual(rec.holder.objectName(), "recoveryHolder")
        heights = []
        for idx in (0, 4, 6):
            rec.mode_choice.setCurrentIndex(idx)
            self.qt_app.processEvents()
            heights.append(rec.holder.height())
        self.assertEqual(len(set(heights)), 1)

    def test_079_image_viewer_size_and_thumbs_persistence(self):
        from PySide6.QtCore import Qt
        from PySide6.QtTest import QTest
        from qcore_watermark.gui.common import ImageViewerDialog
        from qcore_watermark.gui.config import GuiConfig
        paths = []
        for idx, color in enumerate(("red", "green", "blue"), start=1):
            path = self.tmp_path / f"viewer_pref_{idx}.png"
            Image.new("RGB", (80 + idx * 10, 60), color).save(path)
            paths.append(path)
        cfg_path = self.tmp_path / "viewer_cfg.json"
        cfg = GuiConfig(cfg_path)
        dlg = ImageViewerDialog(paths, 0, titles=["一", "二", "三"], config=cfg)
        dlg.show()
        self.qt_app.processEvents()
        self.assertEqual(dlg.size_combo.count(), 6)
        self.assertTrue(dlg._adaptive_mode)
        self.assertGreaterEqual(dlg.width(), 760)
        self.assertEqual(dlg.width_spin.value(), dlg.width())
        self.assertEqual(dlg.height_spin.value(), dlg.height())
        self.assertTrue(dlg._thumb_holder.isVisible())
        self.assertTrue(dlg.thumbs_button.isVisible())
        self.assertEqual(dlg.thumbs_button.text(), "隐藏缩略图")
        geo = dlg._screen_geo()
        max_w = geo.width() if geo is not None else 1400
        max_h = geo.height() if geo is not None else 900
        target_w = min(800, max_w)
        target_h = min(660, max_h)
        dlg.width_spin.setValue(target_w)
        dlg.height_spin.setValue(target_h)
        self.qt_app.processEvents()
        self.assertEqual(dlg.width(), target_w)
        self.assertEqual(dlg.height(), target_h)
        self.assertFalse(dlg._adaptive_mode)
        self.assertEqual(dlg.size_combo.currentText(), "自定义")
        dlg.size_combo.setCurrentIndex(0)
        self.qt_app.processEvents()
        self.assertTrue(dlg._adaptive_mode)
        self.assertEqual(dlg.size_combo.currentText(), "自适应（按屏幕）")
        dlg.width_spin.setValue(target_w)
        dlg.height_spin.setValue(target_h)
        self.qt_app.processEvents()
        dlg.thumbs_button.click()
        self.qt_app.processEvents()
        self.assertFalse(dlg._thumb_holder.isVisible())
        self.assertEqual(dlg.thumbs_button.text(), "显示缩略图")
        self.assertFalse(cfg.section("viewer")["show_thumbs"])
        dlg.close()
        self.qt_app.processEvents()
        saved = GuiConfig(cfg_path).section("viewer")
        self.assertEqual(saved["width"], target_w)
        self.assertEqual(saved["height"], target_h)
        self.assertFalse(saved["show_thumbs"])

        dlg2 = ImageViewerDialog(paths, 0, titles=["一", "二", "三"], config=GuiConfig(cfg_path))
        dlg2.show()
        self.qt_app.processEvents()
        self.assertEqual(dlg2.width(), target_w)
        self.assertEqual(dlg2.height(), target_h)
        self.assertFalse(dlg2._adaptive_mode)
        self.assertFalse(dlg2._thumb_holder.isVisible())
        self.assertEqual(dlg2.thumbs_button.text(), "显示缩略图")
        QTest.keyClick(dlg2, Qt.Key.Key_T)
        self.qt_app.processEvents()
        self.assertTrue(dlg2._thumb_holder.isVisible())
        self.assertEqual(dlg2.thumbs_button.text(), "隐藏缩略图")
        dlg2.close()
        single = ImageViewerDialog([paths[0]], 0, config=cfg)
        single.show()
        self.qt_app.processEvents()
        self.assertFalse(single._thumb_holder.isVisible())
        self.assertFalse(single.thumbs_button.isVisible())
        single.close()

    def test_080_responsive_layout_no_horizontal_overflow_all_tabs(self):
        from PySide6.QtWidgets import QScrollArea
        app = self.app
        # 先在宽窗口给预览控件加载大图，再缩窄到最小窗口：验证 pixmap 不会反撑最小宽度
        big_preview = self.tmp_path / "responsive_preview.png"
        Image.new("RGB", (1400, 900), (100, 150, 200)).save(big_preview)
        app.show()
        app.resize(1360, 900)
        app._select_tab("recovery")
        rec = app.tab_instances["recovery"]
        rec.preview.set_image(str(big_preview))
        self.qt_app.processEvents()
        app.resize(1120, 720)
        self.qt_app.processEvents()

        def assert_no_h_overflow(tab, label):
            self.qt_app.processEvents()
            for area in tab.findChildren(QScrollArea):
                if not area.isVisible() or area.widget() is None:
                    continue
                self.assertLessEqual(area.widget().width(), area.viewport().width() + 1,
                                     f"{label} 出现横向溢出，右侧内容被裁切")

        keys = ["generate", "codegen", "decode", "extract", "blind", "text", "subtitle", "batch", "api", "attack",
                "recovery", "capacity", "plugins", "console", "settings", "about"]
        for key in keys:
            app._select_tab(key)
            self.qt_app.processEvents()
            tab = app.tab_instances[key]
            assert_no_h_overflow(tab, key)
            if key == "codegen":
                tab.generate_preview()
                assert_no_h_overflow(tab, "codegen 二维码样式")
                current = tab.kind_combo.currentIndex()
                for idx in range(tab.kind_combo.count()):
                    tab.kind_combo.setCurrentIndex(idx)
                    tab.generate_preview()
                    assert_no_h_overflow(tab, "codegen " + str(tab.kind_combo.currentData()))
                tab.kind_combo.setCurrentIndex(current)
                tab.generate_preview()
            elif key == "extract":
                tab.show_adv.setChecked(True)
                assert_no_h_overflow(tab, "extract 高级参数展开")
                self.assertGreater(tab.right_card.geometry().top(), tab.left_card.geometry().top())
                tab.show_adv.setChecked(False)
            elif key == "blind":
                tab.show_adv.setChecked(True)
                assert_no_h_overflow(tab, "blind 高级参数展开")
                tab.show_adv.setChecked(False)
                tab.notebook.setCurrentIndex(1)
                for radio in (tab.free_raw_radio, tab.free_bits_radio, tab.free_image_radio):
                    radio.setChecked(True)
                    assert_no_h_overflow(tab, "blind 自由水印 " + radio.text())
                tab.notebook.setCurrentIndex(0)
                tab.free_raw_radio.setChecked(True)
            elif key == "batch":
                tab.operation.setCurrentIndex(1)
                assert_no_h_overflow(tab, "batch 生成模式")
                tab.operation.setCurrentIndex(0)
            elif key == "api":
                tab.source_url_radio.setChecked(True)
                tab._toggle_source()
                assert_no_h_overflow(tab, "api URL 文本模式")
                tab.adv_cb.setChecked(True)
                assert_no_h_overflow(tab, "api URL 文本模式高级设置")
                tab.adv_cb.setChecked(False)
                tab.source_api_radio.setChecked(True)
                tab._toggle_source()
            elif key == "attack":
                current = tab.attack_choice.currentIndex()
                for idx in range(tab.attack_choice.count()):
                    tab.attack_choice.setCurrentIndex(idx)
                    assert_no_h_overflow(tab, "attack " + tab.attack_choice.currentText())
                tab.attack_choice.setCurrentIndex(current)
            elif key == "recovery":
                self.assertLessEqual(tab.preview.label.pixmap().width(),
                                     tab.preview.label.width() + 1)
                self.assertGreaterEqual(tab.preview.width(), 250)
                current = tab.mode_choice.currentIndex()
                for idx in range(tab.mode_choice.count()):
                    tab.mode_choice.setCurrentIndex(idx)
                    assert_no_h_overflow(tab, "recovery " + tab.mode_choice.currentText())
                tab.mode_choice.setCurrentIndex(current)
            elif key == "capacity":
                self.assertGreater(tab.right_card.geometry().top(), tab.left_card.geometry().top())
                tab._fit_metadata()
                assert_no_h_overflow(tab, "capacity 处理结果")

        app.resize(1360, 900)
        self.qt_app.processEvents()
        for key in ("decode", "extract", "capacity"):
            app._select_tab(key)
            self.qt_app.processEvents()
            tab = app.tab_instances[key]
            assert_no_h_overflow(tab, key + " 宽屏")
            self.assertLess(tab.left_card.geometry().left(), tab.right_card.geometry().left())
            self.assertLessEqual(abs(tab.left_card.geometry().top() - tab.right_card.geometry().top()), 12)
        rec.preview.clear()
        app.resize(1360, 860)
        app._select_tab("generate")
        self.qt_app.processEvents()

    def test_08_recovery_scale_rotate_auto_and_attack_combo(self):
        from qcore_watermark import attack
        from qcore_watermark.gui.tab_recovery import MODE_KEYS, MODES
        app = self.app
        golden = (Path(__file__).resolve().parents[2] / "TestImages" / "Watermark" / "Golden"
                  / "blind_256_600.png")
        if not golden.exists():
            self.skipTest("缺少黄金样本 blind_256_600.png")
        attacked = attack.resize(attack.rotate(Image.open(golden).convert("RGBA"), 2.0), 450, 450)
        attacked_path = self.tmp_path / "geo_attacked.png"
        attacked.save(attacked_path)

        app._select_tab("recovery")
        rec = app.tab_instances["recovery"]
        idx = MODE_KEYS.index("scale_rotate_auto")
        self.assertIn("缩放+旋转联合搜索", MODES[idx])
        rec.mode_choice.setCurrentIndex(idx)
        rec._show_mode()
        rec.image_picker.set(str(attacked_path))
        rec.geo_timeout.setText("0")
        rec._run()
        self.assertIn("超时秒数需大于 0", rec.error_label.text())
        self.assertFalse(app.busy)
        rec.geo_timeout.setText("10")
        rec.auto_extract.setChecked(True)
        rec._run()
        self.assertTrue(self.pump(timeout=40, condition=lambda: not app.busy))
        text = rec.result_panel.get_text()
        self.assertIn("无原图缩放+旋转联合搜索", text)
        self.assertIn("Qcore-golden-blind-256", text)
        self.assertEqual(rec.error_label.text(), "")
        self.assertIsNotNone(rec._last_image)
        self.assertEqual(rec._last_image.size, (600, 600))
        geo = rec._last_data["details"]["geometry"]
        self.assertLessEqual(abs(geo["width"] - 600), 1)
        self.assertAlmostEqual(geo["rotation_degrees"], 2.0, delta=0.3)
        self.assertEqual(geo["quarter_turns"], 0)

        app._select_tab("attack")
        atk = app.tab_instances["attack"]
        atk_idx = next(i for i in range(atk.attack_choice.count()) if atk.attack_choice.itemText(i).startswith("rotate_resize（"))
        atk.attack_choice.setCurrentIndex(atk_idx)
        atk._show_params()
        preset_idx = next(i for i in range(atk.preset_choice.count()) if atk.preset_choice.itemText(i) == "轻度")
        atk.preset_choice.setCurrentIndex(preset_idx)
        atk._apply_preset()
        self.assertEqual(atk.param_edits["rotate_resize"]["angle"].text(), "2")
        self.assertEqual(atk.param_edits["rotate_resize"]["width"].text(), "576")
        self.assertEqual(atk.param_edits["rotate_resize"]["height"].text(), "768")
        out_path = self.tmp_path / "attack_rotate_resize.png"
        atk.image_picker.set(str(attacked_path))
        atk.output_picker.set(str(out_path))
        atk.auto_extract.setChecked(False)
        atk._run_attack()
        self.assertTrue(self.pump(timeout=30, condition=lambda: not app.busy and out_path.exists()))
        with Image.open(out_path) as saved:
            self.assertEqual(saved.size, (576, 768))
        self.assertTrue(atk._history)
        self.assertEqual(atk._history[-1]["key"], "rotate_resize")

    def test_081_application_icon_asset_and_window_icon(self):
        from qcore_watermark.gui.app import _app_icon_path, apply_application_icon

        path = _app_icon_path()
        self.assertIsNotNone(path)
        self.assertTrue(path.is_file())
        self.assertEqual(path.name, "app_icon.png")
        apply_application_icon(self.qt_app)
        self.assertFalse(self.qt_app.windowIcon().isNull())
        self.assertFalse(self.app.windowIcon().isNull())
        sizes = self.qt_app.windowIcon().availableSizes()
        self.assertTrue(sizes)
        self.assertGreaterEqual(max(size.width() for size in sizes), 512)
        # 图标画布需保留 macOS 标准透明边距（824/1024 主体），避免 Dock 中显得过大。
        from PIL import Image
        with Image.open(path) as icon:
            bbox = icon.convert("RGBA").getchannel("A").getbbox()
        self.assertIsNotNone(bbox)
        left, top, right, bottom = bbox
        self.assertEqual((left, top), (100, 100))
        self.assertEqual((right, bottom), (924, 924))

    def test_082_window_min_size_default_and_settings(self):
        from PySide6.QtCore import QSize
        from qcore_watermark.gui.config import (
            DEFAULT_CONFIG, DEFAULT_MIN_WINDOW_HEIGHT, DEFAULT_MIN_WINDOW_WIDTH, GuiConfig,
            MIN_WINDOW_HEIGHT_RANGE, MIN_WINDOW_WIDTH_RANGE, resolve_window_max_size,
        )

        # 默认最小宽高比原 1120×720 更紧凑；最大宽高默认 0 表示跟随屏幕可用最大宽高。
        self.assertEqual((DEFAULT_MIN_WINDOW_WIDTH, DEFAULT_MIN_WINDOW_HEIGHT), (1024, 680))
        self.assertEqual(DEFAULT_CONFIG["window"], {
            "min_width": DEFAULT_MIN_WINDOW_WIDTH,
            "min_height": DEFAULT_MIN_WINDOW_HEIGHT,
            "max_width": 0,
            "max_height": 0,
        })
        # 解析逻辑：0 跟随屏幕，超过屏幕按屏幕夹取，且始终不小于最小宽高。
        self.assertEqual(resolve_window_max_size(0, 0, 1024, 680, 1920, 1080), (1920, 1080))
        self.assertEqual(resolve_window_max_size(1600, 900, 1024, 680, 1920, 1080), (1600, 900))
        self.assertEqual(resolve_window_max_size(3000, 2000, 1024, 680, 1920, 1080), (1920, 1080))
        self.assertEqual(resolve_window_max_size(800, 500, 1024, 680, 1920, 1080), (1024, 680))

        app = self.app
        app._select_tab("settings")
        settings = app.tab_instances["settings"]
        self.assertEqual(settings.min_width_spin.minimum(), MIN_WINDOW_WIDTH_RANGE[0])
        self.assertEqual(settings.min_width_spin.maximum(), MIN_WINDOW_WIDTH_RANGE[1])
        self.assertEqual(settings.min_height_spin.minimum(), MIN_WINDOW_HEIGHT_RANGE[0])
        self.assertEqual(settings.min_height_spin.maximum(), MIN_WINDOW_HEIGHT_RANGE[1])
        upper_w, upper_h = app.window_max_limits(settings.min_width_spin.value(), settings.min_height_spin.value())
        self.assertEqual(settings.max_width_spin.minimum(), settings.min_width_spin.value())
        self.assertEqual(settings.max_width_spin.maximum(), upper_w)
        self.assertEqual(settings.max_height_spin.minimum(), settings.min_height_spin.value())
        self.assertEqual(settings.max_height_spin.maximum(), upper_h)
        self.assertEqual(settings.max_width_spin.value(), app._max_window_width)
        self.assertEqual(settings.max_height_spin.value(), app._max_window_height)
        self.assertEqual(app.maximumSize(), QSize(app._max_window_width, app._max_window_height))

        # 设置页修改最小宽高后立即应用到窗口，并持久化到配置文件。
        settings.min_width_spin.setValue(960)
        settings.min_height_spin.setValue(620)
        self.qt_app.processEvents()
        self.assertEqual(app.minimumSize(), QSize(960, 620))
        self.assertEqual(app._min_window_width, 960)
        self.assertEqual(app._min_window_height, 620)
        saved = GuiConfig(app.config.path)
        self.assertEqual(saved.get("window"), {
            "min_width": 960, "min_height": 620, "max_width": 0, "max_height": 0,
        })

        # 设置页修改最大宽高后立即限制窗口，并持久化（不超过当前屏幕上限）。
        target_w = min(1600, upper_w)
        target_h = min(1000, upper_h)
        settings.max_width_spin.setValue(target_w)
        settings.max_height_spin.setValue(target_h)
        self.qt_app.processEvents()
        self.assertEqual(app.maximumSize(), QSize(target_w, target_h))
        saved = GuiConfig(app.config.path)
        self.assertEqual(saved.get("window"), {
            "min_width": 960, "min_height": 620, "max_width": target_w, "max_height": target_h,
        })

        # 低于下限时由输入框范围夹取。
        settings.min_width_spin.setValue(1)
        settings.min_height_spin.setValue(1)
        self.assertEqual(settings.min_width_spin.value(), MIN_WINDOW_WIDTH_RANGE[0])
        self.assertEqual(settings.min_height_spin.value(), MIN_WINDOW_HEIGHT_RANGE[0])
        self.assertEqual(app.minimumSize(),
                         QSize(MIN_WINDOW_WIDTH_RANGE[0], MIN_WINDOW_HEIGHT_RANGE[0]))

        # 最小高度上调到超过当前最大高度时，最大高度自动跟随抬高，避免上下限冲突。
        raised_h = target_h + 100
        settings.min_height_spin.setValue(raised_h)
        self.qt_app.processEvents()
        self.assertEqual(app.minimumSize().height(), raised_h)
        self.assertEqual(app.maximumSize().height(), raised_h)
        self.assertEqual(settings.max_height_spin.value(), raised_h)
        self.assertEqual(settings.max_height_spin.minimum(), raised_h)

        # 恢复默认设置后最小/最大宽高和输入框同步回到默认值（最大宽高恢复跟随屏幕）。
        yes = __import__("PySide6.QtWidgets", fromlist=["QMessageBox"]).QMessageBox.StandardButton.Yes
        with mock.patch("qcore_watermark.gui.tab_about.QMessageBox.question", return_value=yes):
            settings._reset_settings()
        self.assertEqual(app.minimumSize(), QSize(DEFAULT_MIN_WINDOW_WIDTH, DEFAULT_MIN_WINDOW_HEIGHT))
        self.assertEqual(settings.min_width_spin.value(), DEFAULT_MIN_WINDOW_WIDTH)
        self.assertEqual(settings.min_height_spin.value(), DEFAULT_MIN_WINDOW_HEIGHT)
        self.assertEqual(app.maximumSize(), QSize(app._max_window_width, app._max_window_height))
        self.assertEqual(settings.max_width_spin.value(), app._max_window_width)
        self.assertEqual(settings.max_height_spin.value(), app._max_window_height)
        saved = GuiConfig(app.config.path)
        self.assertEqual(saved.get("window"), {
            "min_width": DEFAULT_MIN_WINDOW_WIDTH, "min_height": DEFAULT_MIN_WINDOW_HEIGHT,
            "max_width": 0, "max_height": 0,
        })

    def test_083_generate_carrier_mode_switch_syncs_controls(self):
        app = self.app
        app._select_tab("generate")
        gen = app.tab_instances["generate"]
        self.qt_app.processEvents()

        # 默认载体模式：载体图片输入禁用、默认载体尺寸可用。
        gen.blank_radio.setChecked(True)
        self.qt_app.processEvents()
        self.assertFalse(gen.carrier_picker.isEnabled())
        self.assertTrue(gen.size_box.isEnabled())
        self.assertIn("600×600", gen.capacity_label.text())
        self.assertEqual(app.config.get("generate", {}).get("source_mode"), "blank")
        self.assertTrue(gen.run_btn.isEnabled())

        # 切换到已有图片载体：输入启用、默认尺寸禁用、容量提示选择载体，生成按钮保持可见可用。
        gen.custom_radio.setChecked(True)
        self.qt_app.processEvents()
        self.assertFalse(gen.blank_radio.isChecked())
        self.assertTrue(gen.custom_radio.isChecked())
        self.assertTrue(gen.carrier_picker.isEnabled())
        self.assertFalse(gen.size_box.isEnabled())
        self.assertIn("请选择载体图片", gen.capacity_label.text())
        self.assertTrue(gen.run_btn.isEnabled())
        self.assertEqual(app.config.get("generate", {}).get("source_mode"), "custom")

        # 选择已有图片后预览、容量和校验恢复。
        carrier = self.tmp_path / "carrier_mode_switch.png"
        Image.new("RGB", (520, 380), (120, 160, 200)).save(carrier)
        gen.carrier_picker.set(str(carrier))
        self.qt_app.processEvents()
        self.assertIn("520×380", gen.capacity_label.text())
        self.assertTrue(gen.run_btn.isEnabled())
        self.assertEqual(gen.error_label.text(), "")

        # 切回默认载体：控件状态与预览/容量全部切回默认载体。
        gen.blank_radio.setChecked(True)
        self.qt_app.processEvents()
        self.assertTrue(gen.blank_radio.isChecked())
        self.assertFalse(gen.carrier_picker.isEnabled())
        self.assertTrue(gen.size_box.isEnabled())
        self.assertIn("600×600", gen.capacity_label.text())
        self.assertTrue(gen.run_btn.isEnabled())
        self.assertEqual(app.config.get("generate", {}).get("source_mode"), "blank")

    def test_084_close_persists_tab_settings_after_radio_switch(self):
        from qcore_watermark.gui.config import GuiConfig

        app = self.app
        app._select_tab("generate")
        gen = app.tab_instances["generate"]
        gen.custom_radio.setChecked(True)
        self.qt_app.processEvents()
        # 阻止真正关闭窗口，仅验证关闭流程中的配置落盘顺序。
        with mock.patch.object(app, "close") as close_mock:
            app._on_close()
            close_mock.assert_called_once()
        app._closing = False
        saved = GuiConfig(app.config.path)
        self.assertEqual(saved.get("generate", {}).get("source_mode"), "custom")
        gen.blank_radio.setChecked(True)
        self.qt_app.processEvents()

    def test_086_large_viewer_live_update_and_save(self):
        from qcore_watermark.gui.common import ImageViewerDialog
        app = self.qt_app
        paths = []
        for idx, color in enumerate(((220, 80, 80), (80, 200, 100), (80, 100, 220)), start=1):
            path = self.tmp_path / f"viewer_live_{idx}.png"
            Image.new("RGB", (120, 90), color).save(path)
            paths.append(path)
        live_images = [paths[0]]
        live_titles = ["结果 1"]
        called = []

        def provider():
            return list(live_images), 0, list(live_titles), lambda idx: called.append(idx)

        dialog = ImageViewerDialog(live_images, 0, titles=live_titles, data_provider=provider)
        try:
            dialog._refresh_timer.stop()
            dialog.show()
            self.qt_app.processEvents()
            self.assertEqual(dialog.counter_label.text(), "1 / 1")
            self.assertTrue(dialog.save_button.isEnabled())

            live_images.append(paths[1])
            live_titles.append("结果 2")
            dialog._refresh_from_provider()
            self.qt_app.processEvents()
            self.assertEqual(len(dialog._images), 2)
            self.assertEqual(dialog.current_index, 1)
            self.assertEqual(dialog.counter_label.text(), "2 / 2")

            saved = self.tmp_path / "viewer_saved.png"
            with mock.patch("qcore_watermark.gui.common.QFileDialog.getSaveFileName",
                            return_value=(str(saved), "")):
                dialog._save_current_image()
            self.assertTrue(saved.is_file())
            self.assertEqual(saved.read_bytes(), paths[1].read_bytes())

            dialog.set_index(0, notify=False)
            live_images.append(paths[2])
            live_titles.append("结果 3")
            dialog._refresh_from_provider()
            self.qt_app.processEvents()
            self.assertEqual(len(dialog._images), 3)
            self.assertEqual(dialog.current_index, 0)
            self.assertEqual(dialog.counter_label.text(), "1 / 3")
        finally:
            dialog.close()

    def test_087_large_viewer_zoom_in_out_and_fit(self):
        from PySide6.QtCore import Qt
        from PySide6.QtTest import QTest
        from qcore_watermark.gui.common import ImageViewerDialog
        path = self.tmp_path / "viewer_zoom.png"
        img = Image.new("RGB", (900, 700), (30, 60, 90))
        for x in range(0, 900, 40):
            for y in range(0, 700, 40):
                if (x // 40 + y // 40) % 2 == 0:
                    img.paste((220, 180, 60), (x, y, min(x + 40, 900), min(y + 40, 700)))
        img.save(path)
        dialog = ImageViewerDialog([path], 0, config=None)
        try:
            dialog.show()
            self.qt_app.processEvents()
            self.assertIsNone(dialog._zoom)
            self.assertIn("适应", dialog.zoom_label.text())
            fit_scale = dialog._fit_scale
            self.assertGreater(fit_scale, 0.0)

            dialog.zoom_in_button.click()
            self.qt_app.processEvents()
            self.assertIsNotNone(dialog._zoom)
            self.assertGreater(dialog._zoom, fit_scale)
            first_zoom = dialog._zoom
            self.assertIn("%", dialog.zoom_label.text())

            dialog.zoom_in_button.click()
            self.assertGreater(dialog._zoom, first_zoom)
            dialog.zoom_out_button.click()
            self.assertLess(dialog._zoom, first_zoom * 1.25)
            self.assertEqual(dialog.zoom_label.text(), f"{int(round(dialog._zoom * 100))}%")

            dialog.zoom_actual_button.click()
            self.qt_app.processEvents()
            self.assertAlmostEqual(dialog._zoom, 1.0, places=5)
            self.assertEqual(dialog.zoom_label.text(), "100%")

            for _ in range(8):
                dialog.zoom_in()
            self.qt_app.processEvents()
            self.assertTrue(dialog.image_scroll.horizontalScrollBar().maximum() > 0
                            or dialog.image_scroll.verticalScrollBar().maximum() > 0)

            dialog.zoom_fit_button.click()
            self.qt_app.processEvents()
            self.assertIsNone(dialog._zoom)
            self.assertIn("适应", dialog.zoom_label.text())

            QTest.keyClick(dialog, Qt.Key.Key_1)
            self.assertAlmostEqual(dialog._zoom, 1.0, places=5)
            QTest.keyClick(dialog, Qt.Key.Key_Minus)
            self.assertLess(dialog._zoom, 1.0)
            QTest.keyClick(dialog, Qt.Key.Key_0)
            self.assertIsNone(dialog._zoom)
        finally:
            dialog.close()

    def test_085_window_bounds_respect_current_screen_and_clamp_min(self):
        from PySide6.QtCore import QSize
        from qcore_watermark.gui.config import (
            DEFAULT_MIN_WINDOW_HEIGHT, DEFAULT_MIN_WINDOW_WIDTH, MIN_WINDOW_HEIGHT_RANGE,
            MIN_WINDOW_WIDTH_RANGE,
        )

        app = self.app
        app._select_tab("settings")
        settings = app.tab_instances["settings"]
        # 模拟 1366×728 的可用屏幕：最小宽高不能超过该屏幕尺寸，最大宽高上限也应跟随。
        with mock.patch.object(app, "_available_screen_max_size", return_value=(1366, 728)):
            min_w_lim, min_h_lim = app.window_min_limits()
            self.assertEqual(min_w_lim, (MIN_WINDOW_WIDTH_RANGE[0], 1366))
            self.assertEqual(min_h_lim, (MIN_WINDOW_HEIGHT_RANGE[0], 728))
            self.assertEqual(app.window_max_limits(1024, 680), (1366, 728))
            # 超出屏幕的最小宽高会被夹取到屏幕可用尺寸，且最大宽高同步等于屏幕尺寸。
            app.apply_window_min_size(1900, 1200, save=True)
            self.assertEqual(app.minimumSize(), QSize(1366, 728))
            self.assertEqual(app.maximumSize(), QSize(1366, 728))
            app.apply_window_max_size(2000, 1300, save=True)
            self.assertEqual(app.maximumSize(), QSize(1366, 728))
        # 恢复默认状态，避免影响其他测试。
        app.apply_window_min_size(DEFAULT_MIN_WINDOW_WIDTH, DEFAULT_MIN_WINDOW_HEIGHT, save=True)
        app.apply_window_max_size(0, 0, save=True)
        app.config.update_section("window", max_width=0, max_height=0)
        app.config.save()
        settings._loading_settings = True
        try:
            settings.min_width_spin.setValue(DEFAULT_MIN_WINDOW_WIDTH)
            settings.min_height_spin.setValue(DEFAULT_MIN_WINDOW_HEIGHT)
            settings._sync_max_window_controls()
        finally:
            settings._loading_settings = False


if __name__ == "__main__":
    unittest.main()
