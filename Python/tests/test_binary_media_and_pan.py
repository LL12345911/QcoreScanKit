"""二进制/图片水印支持与大图拖拽平移测试。"""

from __future__ import annotations

import unittest
from pathlib import Path
from unittest import mock

import numpy as np
from PIL import Image

from qcore_watermark import blind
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
