"""PySide6 图形界面冒烟测试（QT_QPA_PLATFORM=offscreen，无需真实窗口）。"""

from __future__ import annotations

import json
import time
import unittest
from pathlib import Path
from unittest import mock

from PIL import Image

from tests._qt_helpers import close_app, make_app, pump, qt_available


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class GuiSmokeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt_app, cls.app, cls.tmp, cls.tmp_path, cls.plugin_dir = make_app("qcore_gui_smoke_")

    @classmethod
    def tearDownClass(cls):
        close_app(cls.qt_app, cls.app, cls.tmp)

    def pump(self, timeout: float = 30.0, condition=None):
        return pump(self.qt_app, self.app, timeout, condition)

    def test_01_builtin_tabs_and_theme(self):
        expected = {"generate", "codegen", "decode", "extract", "blind", "text", "subtitle", "attack", "recovery",
                    "batch", "api", "capacity", "plugins", "console", "settings", "about"}
        self.assertTrue(expected.issubset(set(self.app.tab_instances.keys())))
        for key in expected:
            self.app._select_tab(key)
            self.qt_app.processEvents()
        self.app.toggle_theme()
        self.assertEqual(self.app.theme.name, "dark")
        self.app.toggle_theme()
        self.assertEqual(self.app.theme.name, "light")

    def test_02_generate_and_extract_roundtrip(self):
        app = self.app
        app._select_tab("generate")
        gen = app.tab_instances["generate"]
        out_path = self.tmp_path / "gui_roundtrip.png"
        gen.output_picker.set(str(out_path))
        gen.payload_text.setPlainText("GUISmokePayload")
        gen.width_spin.setValue(600)
        gen.height_spin.setValue(600)
        gen._update_capacity()
        self.assertEqual(gen.error_label.text(), "")
        gen._run_generate()
        self.assertTrue(self.pump(condition=lambda: not app.busy and out_path.exists()))
        self.assertTrue(out_path.exists())
        self.assertIn(str(out_path), gen.result_panel.get_text())

        app._select_tab("extract")
        ext = app.tab_instances["extract"]
        ext.image_picker.set(str(out_path))
        ext._run_extract()
        self.assertTrue(self.pump(condition=lambda: not app.busy))
        self.assertEqual(ext.result_text.toPlainText().strip(), "GUISmokePayload")

    def test_03_blind_and_free_watermark(self):
        app = self.app
        app._select_tab("blind")
        bl = app.tab_instances["blind"]
        fixed_path = self.tmp_path / "fixed.png"
        bl.fixed_output.set(str(fixed_path))
        bl._run_fixed_generate()
        self.assertTrue(self.pump(condition=lambda: not app.busy and fixed_path.exists()))
        bl.fixed_extract_picker.set(str(fixed_path))
        bl._run_fixed_extract()
        self.assertTrue(self.pump(condition=lambda: not app.busy))
        self.assertIn("QcoreScanKit-固定帧盲水印", bl.info_text.toPlainText())

        free_path = self.tmp_path / "free.png"
        bl.free_output.set(str(free_path))
        bl._run_free_generate()
        self.assertTrue(self.pump(condition=lambda: not app.busy and free_path.exists()))
        bl.free_extract_picker.set(str(free_path))
        bl._run_free_extract()
        self.assertTrue(self.pump(condition=lambda: not app.busy))
        self.assertIn("QcoreScanKit-FreeWatermark", bl.info_text.toPlainText())

    def test_04_capacity_and_console(self):
        app = self.app
        app._select_tab("capacity")
        cap = app.tab_instances["capacity"]
        cap._set_size(1200, 1200)
        cap._query_capacity()
        self.qt_app.processEvents()
        self.assertIn("2421", cap.capacity_text.toPlainText())
        cap._fill_sample()
        cap.use_capacity.setChecked(False)
        cap._sync_capacity_entry()
        cap.capacity_bytes_edit.setText("120")
        cap._fit_metadata()
        result = cap.result_text.toPlainText().strip()
        self.assertLessEqual(len(result.encode("utf-8")), 120)
        self.assertTrue(result.startswith("{"))

        app._select_tab("console")
        con = app.tab_instances["console"]
        con.code.setPlainText("value = 6 * 7\nprint('answer', value)\nresult = value\n")
        con._run_code()
        self.assertTrue(self.pump(condition=lambda: not app.busy))
        self.assertIn("answer 42", con.output.toPlainText())
        self.assertEqual(con.namespace.get("value"), 42)

    def test_05_plugin_registration_reload_and_tool(self):
        from qcore_watermark.gui.plugins import EXAMPLE_PLUGIN_SOURCE
        app = self.app
        plugin_file = self.plugin_dir / "smoke_plugin.py"
        plugin_file.write_text(EXAMPLE_PLUGIN_SOURCE, encoding="utf-8")
        app.plugins.load_all()
        app.refresh_plugins_ui()
        self.qt_app.processEvents()
        plugin_keys = [k for k in app.tab_instances if k.startswith("plugin:")]
        self.assertTrue(plugin_keys, "插件页签未注册")
        self.assertTrue(any(t.name == "查看当前图片信息" for t in app.plugins.tools))
        app._select_tab("plugins")
        pt = app.tab_instances["plugins"]
        index = next(i for i, t in enumerate(app.plugins.tools) if t.name == "查看当前图片信息")
        pt.tool_tree.setCurrentItem(pt.tool_tree.topLevelItem(index))
        pt._run_selected()
        self.assertTrue(self.pump(condition=lambda: not app.busy))
        text = pt.result_text.toPlainText()
        self.assertTrue("当前没有打开的图片" in text or "当前图片：" in text)
        plugin_file.unlink()
        app.plugins.load_all()
        app.refresh_plugins_ui()
        self.qt_app.processEvents()
        self.assertFalse([k for k in app.tab_instances if k.startswith("plugin:")])

    def test_06_batch_directory_recursion_and_output_layout(self):
        app = self.app
        app._select_tab("batch")
        bat = app.tab_instances["batch"]
        bat._clear_files()
        root = self.tmp_path / "batch_root"
        (root / "sub1" / "deep").mkdir(parents=True, exist_ok=True)
        (root / ".hidden").mkdir(exist_ok=True)
        files = [
            (root / "a.png", (240, 180)),
            (root / "sub1" / "b.jpg", (320, 240)),
            (root / "sub1" / "deep" / "c.png", (280, 200)),
        ]
        for f, size in files:
            Image.new("RGB", size, (120, 160, 200)).save(f)
        (root / ".hidden" / "ignored.png").write_bytes(b"placeholder")
        (root / "sub1" / "note.txt").write_text("not an image", encoding="utf-8")
        added = bat._add_directory_recursive(str(root))
        self.assertEqual(added, 3)
        self.assertEqual(len(bat._files), 3)
        self.assertEqual(sorted(bat._rel_paths.values()), ["batch_root/a.png", "batch_root/sub1/b.jpg",
                                                           "batch_root/sub1/deep/c.png"])
        self.assertEqual(bat.file_tree.topLevelItemCount(), 3)
        self.assertEqual(bat._add_directory_recursive(str(root)), 0)
        self.assertEqual(len(bat._files), 3)

        out = self.tmp_path / "batch_out"
        bat.operation.setCurrentIndex(1)
        bat._sync_operation()
        bat.output_dir.set(str(out))
        bat.overwrite.setChecked(True)
        bat.gen_w.setValue(600)
        bat.gen_h.setValue(600)
        bat.generate_mode.setCurrentIndex(0)
        bat._sync_operation()
        bat.payload_entry.setText("Batch-{name}-{index}")
        bat._start()
        self.assertTrue(self.pump(timeout=45, condition=lambda: not app.busy and len(bat._results) >= 3))
        for rel in ("batch_root/a_watermarked.png", "batch_root/sub1/b_watermarked.png",
                    "batch_root/sub1/deep/c_watermarked.png"):
            self.assertTrue((out / rel).exists(), rel)
        self.assertEqual(sorted(r["status"] for r in bat._results), ["成功"] * 3)

    def test_07_batch_preview_copy_export_and_carrier_mode(self):
        app = self.app
        app._select_tab("batch")
        bat = app.tab_instances["batch"]
        bat._clear_files()
        src = self.tmp_path / "embed_src.png"
        Image.new("RGB", (360, 240), (90, 140, 190)).save(src)
        bat._add_paths([str(src)])
        self.assertEqual(len(bat._files), 1)
        out = self.tmp_path / "embed_out"
        bat.operation.setCurrentIndex(1)
        bat._sync_operation()
        bat.generate_mode.setCurrentIndex(0)
        bat._sync_operation()
        self.assertFalse(bat.gen_w.isEnabled())
        bat.output_dir.set(str(out))
        bat.overwrite.setChecked(True)
        bat.payload_entry.setText("Embed-{name}")
        bat._start()
        self.assertTrue(self.pump(timeout=45, condition=lambda: not app.busy and len(bat._results) >= 1))
        generated = out / "embed_src_watermarked.png"
        self.assertTrue(generated.exists())
        with Image.open(generated) as im:
            self.assertEqual(im.size, (360, 240))
        item = bat.result_tree.topLevelItem(0)
        bat.result_tree.setCurrentItem(item)
        bat._on_result_select()
        self.qt_app.processEvents()
        self.assertIsNotNone(bat.result_preview.image)
        self.assertIn("Embed-embed_src", bat.result_detail_text.toPlainText())
        self.assertTrue(bat.copy_result_btn.isEnabled())
        self.assertTrue(bat.save_image_btn.isEnabled())
        self.assertTrue(bat.open_result_btn.isEnabled())
        self.assertIsNotNone(bat.result_preview.viewer_provider())
        self.assertEqual(len(bat.result_preview.viewer_provider()()[0]), 1)

        saved_path = self.tmp_path / "batch_saved.png"
        with mock.patch("qcore_watermark.gui.tab_batch.QFileDialog.getSaveFileName",
                        return_value=(str(saved_path), "")):
            bat._save_selected_image()
        self.assertTrue(saved_path.is_file())
        with Image.open(saved_path) as im, Image.open(generated) as ref:
            self.assertEqual(im.size, ref.size)
            self.assertEqual(im.tobytes(), ref.tobytes())

        all_dir = self.tmp_path / "batch_saved_all"
        all_dir.mkdir(exist_ok=True)
        with mock.patch("qcore_watermark.gui.tab_batch.QFileDialog.getExistingDirectory",
                        return_value=str(all_dir)):
            bat._save_all_images()
        self.assertTrue((all_dir / "embed_src_watermarked.png").is_file())

        export_path = self.tmp_path / "batch_export.json"
        bat._export_to_path(str(export_path), "json", reveal=False)
        self.assertTrue(export_path.exists())
        self.assertIn("batch_export.json", bat.export_path_label.text())
        self.assertTrue(bat.open_export_btn.isEnabled())

        bat._clear_files()
        bat._add_paths([str(generated)])
        bat.operation.setCurrentIndex(0)
        bat._sync_operation()
        bat._start()
        self.assertTrue(self.pump(timeout=45, condition=lambda: not app.busy and len(bat._results) >= 1))
        self.assertEqual(bat._results[0]["status"], "成功")
        self.assertEqual(bat._results[0]["text"], "Embed-embed_src")

    def test_08_drag_drop_files_and_directories(self):
        app = self.app
        root = self.tmp_path / "drop_root"
        sub = root / "sub dir"
        sub.mkdir(parents=True, exist_ok=True)
        img1 = root / "a one.png"
        img2 = sub / "b two.png"
        Image.new("RGB", (320, 240), (100, 130, 160)).save(img1)
        Image.new("RGB", (360, 260), (130, 100, 160)).save(img2)
        app._select_tab("batch")
        bat = app.tab_instances["batch"]
        bat._clear_files()
        self.assertTrue(app._on_drop_paths([str(img1), str(root)]))
        self.assertEqual(len(bat._files), 2)
        self.assertEqual(sorted(bat._rel_paths.values()), ["a one.png", "drop_root/sub dir/b two.png"])
        bat._clear_files()
        app._select_tab("generate")
        gen = app.tab_instances["generate"]
        self.assertTrue(app._on_drop_paths([str(root)]))
        self.assertEqual(app.current_key, "batch")
        self.assertEqual(len(bat._files), 2)
        app._select_tab("generate")
        self.assertTrue(app._on_drop_paths([str(img1)]))
        self.assertTrue(gen.custom_radio.isChecked())
        self.assertEqual(gen.carrier_picker.get(), str(img1.resolve()))
        for key in ("extract", "attack", "recovery"):
            app._select_tab(key)
            tab = app.tab_instances[key]
            self.assertTrue(app._on_drop_paths([str(img2)]))
            self.assertEqual(tab.image_picker.get(), str(img2.resolve()))
            self.assertIsNotNone(tab.preview.image)
        app._select_tab("blind")
        blind_tab = app.tab_instances["blind"]
        blind_tab.notebook.setCurrentIndex(0)
        self.assertTrue(app._on_drop_paths([str(img1)]))
        self.assertTrue(blind_tab.fixed_custom_radio.isChecked())
        self.assertEqual(blind_tab.fixed_carrier.get(), str(img1.resolve()))
        blind_tab.notebook.setCurrentIndex(1)
        self.assertTrue(app._on_drop_paths([str(img2)]))
        self.assertTrue(blind_tab.free_custom_radio.isChecked())
        self.assertEqual(blind_tab.free_carrier.get(), str(img2.resolve()))
        app._select_tab("capacity")
        self.assertFalse(app._on_drop_paths([str(img1)]))


if __name__ == "__main__":
    unittest.main()
