"""二进制/图片水印支持与大图拖拽平移测试。"""

from __future__ import annotations

import unittest
from pathlib import Path
from unittest import mock

import numpy as np
from PIL import Image

from qcore_watermark import blind, watermark
from tests._qt_helpers import close_app, make_app, pump, qt_available


class BinaryMediaWattermarkTests(unittest.TestCase):
    def test_raw_bits_helpers_roundtrip(self):
        payload = bytes([0x00, 0xFF, 0x10, 0x80, 0x7F, 0x01, 0xFE])
        bits, count = blind.raw_bits_from_bytes(payload)
        self.assertEqual(count, len(payload) * 8)
        self.assertEqual(len(bits), count)
        self.assertEqual(blind.raw_bytes_from_bits(bits, count), payload)
        self.assertEqual(blind.raw_bytes_from_bits(bits), payload)

    def test_fixed_frame_binary_invalid_utf8_roundtrip(self):
        payload = bytes([0xFF, 0x00, 0xFE, 0x81, 0x42, 0xC0, 0xAF, 0x7F]) * 3
        carrier = blind.create_carrier_image_data(payload, 600, 600)
        result = blind.extract(carrier)
        self.assertIsNotNone(result)
        assert result is not None
        self.assertTrue(result.valid)
        self.assertEqual(result.payload_data, payload)
        self.assertIsNone(result.text)

    def test_fixed_frame_utf8_text_still_decodes(self):
        carrier = blind.create_carrier_image("二进制兼容-文本", 600, 600)
        result = blind.extract(carrier)
        self.assertIsNotNone(result)
        assert result is not None
        self.assertEqual(result.payload_data, "二进制兼容-文本".encode("utf-8"))
        self.assertEqual(result.text, "二进制兼容-文本")

    def test_free_binary_embed_extract(self):
        payload = bytes(range(1, 49)) + bytes([0xFF, 0x00, 0xAA, 0x55])
        carrier = blind.create_blank_carrier_image(600, 600)
        embedded = blind.embed_bytes(carrier, payload)
        extracted = blind.extract_bytes(embedded, len(payload) * 8)
        self.assertEqual(extracted, payload)

    def test_watermark_image_roundtrip(self):
        carrier = blind.create_blank_carrier_image(600, 600)
        wm = Image.fromarray((np.indices((16, 16)).sum(axis=0) % 2 * 255).astype(np.uint8))
        embedded = blind.embed_watermark_image(carrier, wm)
        extracted = blind.extract_watermark_image(embedded, 16, 16)
        self.assertEqual(extracted.size, (16, 16))
        a = np.asarray(wm.convert("L")) > 128
        b = np.asarray(extracted) > 128
        self.assertGreaterEqual(float(np.mean(a == b)), 0.9)


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class GuiIntegrationAndPanTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt_app, cls.app, cls.tmp, cls.tmp_path, cls.plugin_dir = make_app("qcore_gui_bin_pan_")

    @classmethod
    def tearDownClass(cls):
        close_app(cls.qt_app, cls.app, cls.tmp)

    def _pump(self, timeout: float = 60.0, condition=None):
        return pump(self.qt_app, self.app, timeout, condition)

    def test_image_viewer_drag_pan(self):
        from PySide6.QtCore import QEvent, QPointF, Qt
        from qcore_watermark.gui.common import ImageViewerDialog

        tmp_img = self.tmp_path / "big.png"
        Image.fromarray(np.full((1200, 1600, 3), 180, dtype=np.uint8)).save(tmp_img)
        dialog = ImageViewerDialog([str(tmp_img)], 0)
        dialog.resize(420, 320)
        dialog.show()
        self.qt_app.processEvents()
        dialog._zoom = 1.0
        dialog._render()
        for _ in range(3):
            self.qt_app.processEvents()
        self.assertTrue(dialog._is_pannable())
        hbar = dialog.image_scroll.horizontalScrollBar()
        vbar = dialog.image_scroll.verticalScrollBar()
        hbar.setValue(hbar.minimum() + 100)
        vbar.setValue(vbar.minimum() + 80)

        class _Evt:
            def __init__(self, etype, pos=None, button=Qt.MouseButton.LeftButton):
                self._type = etype
                self._pos = pos or QPointF(0, 0)
                self._button = button

            def type(self):
                return self._type

            def button(self):
                return self._button

            def globalPosition(self):
                return self._pos

            def accept(self):
                return None

        viewport = dialog.image_scroll.viewport()
        self.assertTrue(dialog.eventFilter(viewport, _Evt(QEvent.Type.MouseButtonPress, QPointF(200, 200))))
        self.assertTrue(dialog._panning)
        self.assertTrue(dialog.eventFilter(viewport, _Evt(QEvent.Type.MouseMove, QPointF(130, 160))))
        self.assertEqual(hbar.value(), hbar.minimum() + 170)
        self.assertEqual(vbar.value(), vbar.minimum() + 120)
        self.assertTrue(dialog.eventFilter(viewport, _Evt(QEvent.Type.MouseButtonRelease, QPointF(130, 160))))
        self.assertFalse(dialog._panning)
        dialog.close()

    def test_binary_modes_ui_roundtrip(self):
        app = self.app
        payload = bytes([0xFF, 0x00, 0x81, 0x42, 0xFE, 0x7F, 0x10, 0xAB])
        bin_path = self.tmp_path / "payload.bin"
        bin_path.write_bytes(payload)
        self._pump(condition=lambda: not app.busy)
        app._select_tab("blind")
        bl = app.tab_instances["blind"]
        bl.fixed_output.set(str(self.tmp_path / "fixed_bin.png"))
        bl.fixed_binary_radio.setChecked(True)
        bl.fixed_binary_picker.set(str(bin_path))
        bl._run_fixed_generate()
        self.assertTrue(self._pump(condition=lambda: not app.busy and (self.tmp_path / "fixed_bin.png").exists()))
        bl.fixed_extract_picker.set(str(self.tmp_path / "fixed_bin.png"))
        bl._run_fixed_extract()
        self.assertTrue(self._pump(condition=lambda: not app.busy))
        self.assertEqual(bl._last_fixed_payload, payload)
        self.assertTrue(bl.fixed_save_payload_btn.isEnabled())
        self.assertIn("ff008142fe7f10ab", bl.info_text.toPlainText())

        bl.free_binary_radio.setChecked(True)
        bl.free_output.set(str(self.tmp_path / "free_bin.png"))
        bl.free_binary_picker.set(str(bin_path))
        bl._run_free_generate()
        self.assertTrue(self._pump(condition=lambda: not app.busy and (self.tmp_path / "free_bin.png").exists()))
        self.assertEqual(bl.free_extract_binary_bits_edit.text(), str(len(payload) * 8))
        bl.free_extract_picker.set(str(self.tmp_path / "free_bin.png"))
        bl._run_free_extract()
        self.assertTrue(self._pump(condition=lambda: not app.busy))
        self.assertEqual(bl._last_free_bytes, payload)
        self.assertTrue(bl.free_save_bytes_btn.isEnabled())
        self.assertIn("已提取二进制数据", bl.info_text.toPlainText())

    def test_main_pages_embed_extract_binary_watermark(self):
        app = self.app
        payload = bytes([0x00, 0xFF, 0x10, 0x80, 0x7F, 0x01, 0xFE, 0xAB,
                         0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xAA, 0xBB])
        bin_path = self.tmp_path / "main_payload.bin"
        bin_path.write_bytes(payload)
        out_path = self.tmp_path / "main_bin.png"
        self._pump(condition=lambda: not app.busy)
        app._select_tab("generate")
        gen = app.tab_instances["generate"]
        gen.payload_kind.setCurrentIndex(2)
        gen.free_binary_picker.set(str(bin_path))
        gen.output_picker.set(str(out_path))
        self.qt_app.processEvents()
        self.assertTrue(gen._refresh_validation(), gen.error_label.text())
        self.assertIn("二进制文件", gen.capacity_label.text())
        gen._run_generate()
        self.assertTrue(self._pump(condition=lambda: not app.busy and out_path.exists()))
        self.assertEqual(gen._last_info.get("payload_kind"), 2)
        self.assertEqual(gen._last_info.get("bit_count"), len(payload) * 8)

        ex = app.tab_instances["extract"]
        self.assertEqual(ex.free_extract_kind.currentIndex(), 1)
        self.assertEqual(ex.free_bits_spin.value(), len(payload) * 8)
        self.assertEqual(Path(ex.image_picker.get()).resolve(), out_path.resolve())
        ex._run_free_extract()
        self.assertTrue(self._pump(condition=lambda: not app.busy))
        self.assertEqual(ex._last_free_bytes, payload)
        self.assertTrue(ex.free_save_bytes_btn.isEnabled())
        saved = self.tmp_path / "restored.bin"
        with mock.patch("qcore_watermark.gui.tab_extract.QFileDialog.getSaveFileName",
                        return_value=(str(saved), "")):
            ex._save_free_bytes()
        self.assertEqual(saved.read_bytes(), payload)

    def test_main_pages_embed_extract_watermark_image(self):
        app = self.app
        wm = ((np.indices((16, 16)).sum(axis=0) % 2) * 255).astype(np.uint8)
        wm_path = self.tmp_path / "main_wm.png"
        Image.fromarray(wm).save(wm_path)
        out_path = self.tmp_path / "main_wm_out.png"
        self._pump(condition=lambda: not app.busy)
        app._select_tab("generate")
        gen = app.tab_instances["generate"]
        gen.payload_kind.setCurrentIndex(1)
        gen.free_wm_picker.set(str(wm_path))
        gen.output_picker.set(str(out_path))
        self.qt_app.processEvents()
        self.assertTrue(gen._refresh_validation(), gen.error_label.text())
        self.assertIn("水印图片", gen.capacity_label.text())
        gen._run_generate()
        self.assertTrue(self._pump(condition=lambda: not app.busy and out_path.exists()))
        self.assertEqual(gen._last_info.get("payload_kind"), 1)
        self.assertEqual(gen._last_info.get("wm_size"), (16, 16))

        ex = app.tab_instances["extract"]
        self.assertEqual(ex.free_extract_kind.currentIndex(), 0)
        self.assertEqual((ex.free_wm_w_spin.value(), ex.free_wm_h_spin.value()), (16, 16))
        ex._run_free_extract()
        self.assertTrue(self._pump(condition=lambda: not app.busy))
        self.assertIsNotNone(ex._last_free_image)
        self.assertEqual(ex._last_free_image.size, (16, 16))
        self.assertTrue(ex.free_save_img_btn.isEnabled())
        saved = self.tmp_path / "restored_wm.png"
        with mock.patch("qcore_watermark.gui.tab_extract.QFileDialog.getSaveFileName",
                        return_value=(str(saved), "")):
            ex._save_free_image()
        self.assertTrue(saved.exists())
        with Image.open(saved) as restored:
            self.assertEqual(restored.size, (16, 16))

    def test_main_page_rejects_oversized_free_watermark(self):
        app = self.app
        big_wm = self.tmp_path / "main_wm_big.png"
        Image.new("L", (100, 100), 255).save(big_wm)  # 10000 bit > 600x600 的 5624 bit
        self._pump(condition=lambda: not app.busy)
        app._select_tab("generate")
        gen = app.tab_instances["generate"]
        gen.payload_kind.setCurrentIndex(1)
        gen.free_wm_picker.set(str(big_wm))
        self.qt_app.processEvents()
        self.assertFalse(gen._refresh_validation())
        self.assertIn("最多可嵌入", gen.error_label.text())

    @staticmethod
    def _make_drop_event(path: str):
        class _Url:
            def isLocalFile(self):
                return True

            def toLocalFile(self):
                return path

        class _Mime:
            def hasUrls(self):
                return True

            def urls(self):
                return [_Url()]

            def hasText(self):
                return False

        class _Event:
            def __init__(self):
                self.accepted = False
                self.ignored = False

            def mimeData(self):
                return _Mime()

            def acceptProposedAction(self):
                self.accepted = True

            def ignore(self):
                self.ignored = True

        return _Event()

    def test_watermark_image_picker_accepts_drag_drop(self):
        app = self.app
        wm_path = self.tmp_path / "drag_wm.png"
        Image.new("L", (8, 8), 255).save(wm_path)
        carrier_path = self.tmp_path / "drag_carrier.png"
        Image.new("RGB", (64, 64), (120, 130, 140)).save(carrier_path)
        self._pump(condition=lambda: not app.busy)

        app._select_tab("generate")
        gen = app.tab_instances["generate"]
        gen.payload_kind.setCurrentIndex(1)
        gen.free_wm_picker.set("")
        self.assertTrue(gen.free_wm_picker.acceptDrops())
        event = self._make_drop_event(str(wm_path))
        gen.free_wm_picker.dropEvent(event)
        self.assertTrue(event.accepted)
        self.assertEqual(Path(gen.free_wm_picker.get()).resolve(), wm_path.resolve())

        # 页面级拖拽在水印图片模式下也应写入水印图片（而不是载体）。
        gen.on_drop_paths([str(carrier_path)])
        self.assertEqual(Path(gen.free_wm_picker.get()).resolve(), carrier_path.resolve())
        gen.payload_kind.setCurrentIndex(0)
        gen.custom_radio.setChecked(False)
        gen.blank_radio.setChecked(True)
        gen.free_wm_picker.set("")

    def test_batch_payload_kind_visibility_and_free_watermark_generation(self):
        app = self.app
        self._pump(condition=lambda: not app.busy)
        app._select_tab("batch")
        bat = app.tab_instances["batch"]
        bat._clear_files()
        bat._clear_resume_state()
        bat.operation.setCurrentIndex(1)
        bat.resume_chk.setChecked(False)
        bat.overwrite.setChecked(True)
        bat.workers_spin.setValue(2)
        bat.batch_payload_kind.setCurrentIndex(0)
        bat._sync_operation()
        self.assertFalse(bat.gen_payload_widget.isHidden())
        self.assertFalse(bat.template_widget.isHidden())
        self.assertTrue(bat.gen_image_widget.isHidden())
        self.assertTrue(bat.gen_binary_widget.isHidden())
        self.assertTrue(bat.batch_wm_picker.acceptDrops())
        self.assertTrue(bat.batch_bin_picker.acceptDrops())
        self.assertFalse(bat.algorithm_widget.isHidden())

        bat.batch_payload_kind.setCurrentIndex(1)
        bat._sync_operation()
        self.assertTrue(bat.template_widget.isHidden())
        self.assertFalse(bat.gen_image_widget.isHidden())
        self.assertTrue(bat.gen_binary_widget.isHidden())
        self.assertTrue(bat.algorithm_widget.isHidden())
        self.assertTrue(bat.frame_ecc_widget.isHidden())

        bat.batch_payload_kind.setCurrentIndex(2)
        bat._sync_operation()
        self.assertTrue(bat.gen_image_widget.isHidden())
        self.assertFalse(bat.gen_binary_widget.isHidden())

        # 批量嵌入水印图片（自由水印）并验证提取。
        wm_array = ((np.indices((16, 16)).sum(axis=0) % 2) * 255).astype(np.uint8)
        wm_path = self.tmp_path / "batch_wm.png"
        Image.fromarray(wm_array).save(wm_path)
        src_dir = self.tmp_path / "batch_free_src"
        src_dir.mkdir(exist_ok=True)
        src_path = src_dir / "carrier.png"
        blind.create_blank_carrier_image(320, 320).save(src_path)
        out_dir = self.tmp_path / "batch_free_out"
        out_dir.mkdir(exist_ok=True)
        bat._files = [str(src_path)]
        bat._rel_paths = {str(src_path): src_path.name}
        bat._rebuild_file_tree()
        bat.operation.setCurrentIndex(1)
        bat.generate_mode.setCurrentIndex(0)  # 在所选图片上嵌入
        bat.batch_payload_kind.setCurrentIndex(1)
        bat.batch_wm_picker.set(str(wm_path))
        bat.output_dir.set(str(out_dir), notify=False)
        bat._sync_operation()
        bat._start()
        self.assertTrue(self._pump(timeout=90, condition=lambda: not app.busy and len(bat._results) >= 1))
        rec = bat._results[0]
        self.assertEqual(rec["status"], "成功", rec.get("error"))
        self.assertEqual(int(rec.get("payload_kind", -1)), 1)
        out_path = Path(rec["output"])
        self.assertTrue(out_path.is_file())
        with Image.open(out_path) as embedded:
            restored = blind.extract_watermark_image(embedded, 16, 16)
        mask_a = np.asarray(Image.fromarray(wm_array)) > 128
        mask_b = np.asarray(restored) > 128
        self.assertGreaterEqual(float(np.mean(mask_a == mask_b)), 0.9)

        # 批量嵌入二进制数据（自由水印）并验证提取。
        payload = bytes(range(1, 17)) + bytes([0xFF, 0x00, 0xAA, 0x55])
        bin_path = self.tmp_path / "batch_payload.bin"
        bin_path.write_bytes(payload)
        out_dir2 = self.tmp_path / "batch_free_bin_out"
        out_dir2.mkdir(exist_ok=True)
        bat.operation.setCurrentIndex(1)
        bat.generate_mode.setCurrentIndex(0)
        bat.batch_payload_kind.setCurrentIndex(2)
        bat.batch_bin_picker.set(str(bin_path))
        bat.output_dir.set(str(out_dir2), notify=False)
        bat._clear_files()
        bat._files = [str(src_path)]
        bat._rel_paths = {str(src_path): src_path.name}
        bat._rebuild_file_tree()
        bat._sync_operation()
        bat._start()
        self.assertTrue(self._pump(timeout=90, condition=lambda: not app.busy and len(bat._results) >= 1))
        rec2 = bat._results[0]
        self.assertEqual(rec2["status"], "成功", rec2.get("error"))
        self.assertEqual(int(rec2.get("payload_kind", -1)), 2)
        with Image.open(rec2["output"]) as embedded2:
            restored_bytes = blind.extract_bytes(embedded2, len(payload) * 8)
        self.assertEqual(restored_bytes, payload)

        # 新建空白载体容量不足时应在启动前拒绝。
        big_wm = self.tmp_path / "batch_wm_big.png"
        Image.new("L", (100, 100), 255).save(big_wm)
        bat.batch_payload_kind.setCurrentIndex(1)
        bat.batch_wm_picker.set(str(big_wm))
        bat.generate_mode.setCurrentIndex(1)
        bat.gen_w.setValue(320)
        bat.gen_h.setValue(320)
        with self.assertRaises(ValueError) as ctx:
            bat._validate_generate()
        self.assertIn("最多可嵌入", str(ctx.exception))

        # 还原批量页默认状态，避免影响后续用例。
        bat.batch_payload_kind.setCurrentIndex(0)
        bat.generate_mode.setCurrentIndex(0)
        bat._clear_files()
        bat.resume_chk.setChecked(True)

    def test_batch_extract_payload_kind_visibility(self):
        app = self.app
        self._pump(condition=lambda: not app.busy)
        app._select_tab("batch")
        bat = app.tab_instances["batch"]
        bat.operation.setCurrentIndex(0)
        bat.extract_payload_kind.setCurrentIndex(0)
        bat._sync_operation()
        self.assertFalse(bat.extract_payload_widget.isHidden())
        self.assertTrue(bat.extract_wm_widget.isHidden())
        self.assertTrue(bat.extract_bits_widget.isHidden())
        self.assertTrue(bat.extract_strength_widget.isHidden())
        self.assertTrue(bat.extract_output_dir.isHidden())
        self.assertFalse(bat.extract_payload_kind.isHidden())

        bat.extract_payload_kind.setCurrentIndex(1)
        bat._sync_operation()
        self.assertFalse(bat.extract_wm_widget.isHidden())
        self.assertTrue(bat.extract_bits_widget.isHidden())
        self.assertFalse(bat.extract_strength_widget.isHidden())
        self.assertFalse(bat.extract_output_dir.isHidden())

        bat.extract_payload_kind.setCurrentIndex(2)
        bat._sync_operation()
        self.assertTrue(bat.extract_wm_widget.isHidden())
        self.assertFalse(bat.extract_bits_widget.isHidden())

        bat.extract_payload_kind.setCurrentIndex(3)
        bat._sync_operation()
        self.assertFalse(bat.extract_wm_widget.isHidden())
        self.assertFalse(bat.extract_bits_widget.isHidden())

        bat.extract_payload_kind.setCurrentIndex(0)
        bat._sync_operation()

    def test_batch_extract_free_image_binary_and_mixed_types(self):
        app = self.app
        self._pump(condition=lambda: not app.busy)
        app._select_tab("batch")
        bat = app.tab_instances["batch"]
        bat._clear_files()
        bat._clear_resume_state()
        bat.operation.setCurrentIndex(0)
        bat.resume_chk.setChecked(False)
        bat.workers_spin.setValue(2)

        # 准备三类不同载荷的图片：固定帧文本 / 自由水印图片 / 自由水印二进制。
        wm_array = ((np.indices((16, 16)).sum(axis=0) % 2) * 255).astype(np.uint8)
        base = blind.create_blank_carrier_image(320, 320)
        text_img = watermark.create_carrier_image("batch-mixed-text", 600, 600)
        image_emb = blind.embed_watermark_image(base, Image.fromarray(wm_array))
        binary_payload = bytes(range(1, 17)) + bytes([0xFF, 0x00, 0xAA, 0x55])
        binary_emb = blind.embed_bytes(base, binary_payload)
        src_dir = self.tmp_path / "batch_extract_src"
        src_dir.mkdir(exist_ok=True)
        text_path = src_dir / "text.png"
        img_path = src_dir / "image_wm.png"
        bin_path = src_dir / "binary_wm.png"
        text_img.save(text_path)
        image_emb.save(img_path)
        binary_emb.save(bin_path)

        def set_files(paths):
            bat._files = [str(p) for p in paths]
            bat._rel_paths = {str(p): p.name for p in paths}
            bat._rebuild_file_tree()

        # 1) 纯水印图片批量提取：自动保存还原灰度图。
        img_out = self.tmp_path / "batch_extract_img_out"
        img_out.mkdir(exist_ok=True)
        set_files([img_path])
        bat.extract_payload_kind.setCurrentIndex(1)
        bat.extract_wm_w_spin.setValue(16)
        bat.extract_wm_h_spin.setValue(16)
        bat.extract_strength_spin.setValue(24)
        bat.extract_output_dir.set(str(img_out), notify=False)
        bat._sync_operation()
        bat._start()
        self.assertTrue(self._pump(timeout=90, condition=lambda: not app.busy and len(bat._results) >= 1))
        rec_img = bat._results[0]
        self.assertEqual(rec_img["status"], "成功", rec_img.get("error"))
        self.assertEqual(rec_img["action"], "extract")
        self.assertEqual(int(rec_img["payload_kind"]), 1)
        self.assertTrue(Path(rec_img["output"]).is_file())
        self.assertEqual(Path(rec_img["output"]).suffix, ".png")
        with Image.open(rec_img["output"]) as restored:
            restored_mask = np.asarray(restored.convert("L")) > 128
        original_mask = wm_array > 128
        self.assertGreaterEqual(float(np.mean(restored_mask == original_mask)), 0.9)

        # 2) 纯二进制批量提取：自动保存 .bin，字节精确一致。
        bin_out = self.tmp_path / "batch_extract_bin_out"
        bin_out.mkdir(exist_ok=True)
        set_files([bin_path])
        bat.extract_payload_kind.setCurrentIndex(2)
        bat.extract_bits_spin.setValue(len(binary_payload) * 8)
        bat.extract_output_dir.set(str(bin_out), notify=False)
        bat._sync_operation()
        bat._start()
        self.assertTrue(self._pump(timeout=90, condition=lambda: not app.busy and len(bat._results) >= 1))
        rec_bin = bat._results[0]
        self.assertEqual(rec_bin["status"], "成功", rec_bin.get("error"))
        self.assertEqual(int(rec_bin["payload_kind"]), 2)
        self.assertEqual(Path(rec_bin["output"]).suffix, ".bin")
        self.assertEqual(Path(rec_bin["output"]).read_bytes(), binary_payload)
        # 二进制结果预览回退到源图片，而不是把 .bin 当图片打开。
        self.assertEqual(self.app.tab_instances["batch"]._preview_target(rec_bin), bin_path)

        # 3) 混合模式：同一批三类文件逐张判型，记录命中类型并保存结果。
        mix_out = self.tmp_path / "batch_extract_mix_out"
        mix_out.mkdir(exist_ok=True)
        set_files([text_path, img_path, bin_path])
        bat.extract_payload_kind.setCurrentIndex(3)
        bat.extract_wm_w_spin.setValue(16)
        bat.extract_wm_h_spin.setValue(16)
        bat.extract_bits_spin.setValue(len(binary_payload) * 8)
        bat.extract_strength_spin.setValue(24)
        bat.extract_output_dir.set(str(mix_out), notify=False)
        bat._sync_operation()
        bat._start()
        self.assertTrue(self._pump(timeout=120, condition=lambda: not app.busy and len(bat._results) >= 3),
                        f"混合提取未完成：{len(bat._results)} 项")
        by_file = {str(Path(rec["file"]).resolve()): rec for rec in bat._results}
        rec_text = by_file[str(text_path.resolve())]
        rec_image = by_file[str(img_path.resolve())]
        rec_binary = by_file[str(bin_path.resolve())]
        self.assertEqual(rec_text["status"], "成功", rec_text.get("error"))
        self.assertEqual(rec_text["text"], "batch-mixed-text")
        self.assertEqual(int(rec_text["payload_kind"]), 0)
        self.assertEqual(rec_text["extract_mode"], 3)

        self.assertEqual(rec_image["status"], "成功", rec_image.get("error"))
        self.assertEqual(int(rec_image["payload_kind"]), 1)
        self.assertEqual(Path(rec_image["output"]).suffix, ".png")
        self.assertTrue(Path(rec_image["output"]).is_file())

        self.assertEqual(rec_binary["status"], "成功", rec_binary.get("error"))
        self.assertEqual(int(rec_binary["payload_kind"]), 2)
        self.assertEqual(Path(rec_binary["output"]).suffix, ".bin")
        self.assertEqual(Path(rec_binary["output"]).read_bytes(), binary_payload)

        # 4) 容量不足时逐项失败且给出明确错误。
        too_small = self.tmp_path / "batch_extract_small.png"
        Image.new("RGB", (64, 64), (128, 128, 128)).save(too_small)
        set_files([too_small])
        bat.extract_payload_kind.setCurrentIndex(3)
        bat.extract_wm_w_spin.setValue(16)
        bat.extract_wm_h_spin.setValue(16)
        bat.extract_bits_spin.setValue(128)
        bat.extract_output_dir.set(str(mix_out), notify=False)
        bat._sync_operation()
        bat._start()
        self.assertTrue(self._pump(timeout=60, condition=lambda: not app.busy and len(bat._results) >= 1))
        self.assertEqual(bat._results[0]["status"], "失败")
        self.assertIn("未识别到有效水印", bat._results[0].get("error", "") + bat._results[0].get("summary", ""))

        # 还原默认提取类型与状态。
        bat.extract_payload_kind.setCurrentIndex(0)
        bat._clear_files()
        bat.resume_chk.setChecked(True)
        bat._sync_operation()

    def test_desktop_new_switches_and_modes_exposed(self):
        self.app._select_tab("generate")
        gen = self.app.tab_instances["generate"]
        for attr in ("adaptive_cb", "texture_vis_cb", "frame_ecc_cb", "saturation_cb",
                     "highlight_cb", "downscale_cb", "dual_layer_cb"):
            self.assertTrue(hasattr(gen, attr), attr)
        gen.payload_text.setPlainText("cfg-test")
        for attr in ("adaptive_cb", "texture_vis_cb", "frame_ecc_cb", "saturation_cb",
                     "highlight_cb", "downscale_cb"):
            getattr(gen, attr).setChecked(True)
        opts = gen._build_options("cfg-test")
        self.assertTrue(opts.adaptive_strength and opts.texture_visibility and opts.frame_ecc)
        self.assertTrue(opts.saturation_headroom and opts.highlight_headroom and opts.downscale_robust)

        self.app._select_tab("blind")
        bl = self.app.tab_instances["blind"]
        for attr in ("visibility_cb", "texture_vis_cb", "frame_ecc_cb", "saturation_cb",
                     "highlight_cb", "downscale_cb", "free_binary_radio",
                     "fixed_binary_radio", "fixed_save_payload_btn", "free_save_bytes_btn"):
            self.assertTrue(hasattr(bl, attr), attr)
        bl.frame_ecc_cb.setChecked(True)
        self.assertEqual(bl._fixed_payload_limit(), 44)
        bl.frame_ecc_cb.setChecked(False)
        self.assertEqual(bl._fixed_payload_limit(), blind.BLIND_PAYLOAD_BYTES)

        self.app._select_tab("extract")
        ex = self.app.tab_instances["extract"]
        self.assertEqual(ex.mode.count(), 4)
        self.assertTrue(hasattr(ex, "geometry_search_cb") and hasattr(ex, "confidence_cb"))
        for attr in ("visibility_cb", "texture_vis_cb", "frame_ecc_cb", "saturation_cb",
                     "highlight_cb", "downscale_cb"):
            self.assertTrue(hasattr(ex, attr), attr)

        self.app._select_tab("batch")
        batch = self.app.tab_instances["batch"]
        for attr in ("adaptive_cb", "texture_vis_cb", "frame_ecc_cb", "saturation_cb",
                     "highlight_cb", "downscale_cb", "geometry_cb"):
            self.assertTrue(hasattr(batch, attr), attr)
        flags = batch._option_flags()
        self.assertIn("geometry_search", flags)


if __name__ == "__main__":
    unittest.main()
