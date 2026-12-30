"""Python 解码公共 API、CLI 与扫码识别页测试。"""

from __future__ import annotations

import contextlib
import io
import json
import time
import unittest
from pathlib import Path

from PIL import Image, ImageOps

from qcore_watermark import barcode_gen, cli, qrcode_gen
from qcore_watermark.decoder import (
    BarcodeResult, DecodeError, DecodeOptions, decode, decode_1d, decode_all,
    decode_2d, decode_aztec, decode_datamatrix, decode_maxicode, decode_oned,
    decode_pdf417, decode_qr, decode_qr_all, load_gray,
)

ROOT = Path(__file__).resolve().parents[2]
QR_DIR = ROOT / "TestImages" / "QR"
ONED_DIR = ROOT / "TestImages" / "OneD"
TWOD_DIR = ROOT / "TestImages" / "TwoD"
MAXI_DIR = ROOT / "TestImages" / "MaxiCode"


def _texts(results):
    return [item.text for item in results]


class DecoderApiTests(unittest.TestCase):
    def test_01_public_exports(self):
        for fn in (decode, decode_all, decode_qr, decode_qr_all, decode_oned, decode_1d,
                   decode_datamatrix, decode_aztec, decode_pdf417, decode_maxicode, decode_2d):
            self.assertTrue(callable(fn))
        self.assertIs(decode, decode_all)
        opts = DecodeOptions()
        self.assertEqual(opts.effort, "balanced")
        self.assertFalse(opts.multi)
        self.assertTrue(issubclass(DecodeError, ValueError))
        item = BarcodeResult(text="x", symbology="QR Code")
        self.assertEqual(item.text, "x")

    def test_02_qr_core_variants_and_recovery(self):
        cases = [
            ("01_clean_v1_numeric.png", "balanced", "0123456789012345"),
            ("04_clean_v5_utf8_cn.png", "balanced", "扫码识别测试-豆包办公-2026"),
            ("09_inverted.png", "balanced", "INVERTED-QR-2026"),
            ("10_mirrored.png", "balanced", "MIRRORED-QR-2026"),
            ("14_perspective_oblique.png", "balanced", "PERSPECTIVE-OBLIQUE-2026"),
            ("25_glare_color_channel_deep.png", "balanced", "COLOR-CHANNEL-GLARE-2026"),
            ("16_curved_surface.png", "deep", "CURVED-SURFACE-QR-2026"),
            ("26_wrinkle_crease_deep.png", "deep", "WRINKLE-CREASE-ROBUSTNESS-2026"),
        ]
        for name, effort, expected in cases:
            with self.subTest(name=name, effort=effort):
                results = decode(QR_DIR / name, DecodeOptions(effort=effort, multi=True))
                self.assertIn(expected, _texts(results))
        clean = decode(QR_DIR / "01_clean_v1_numeric.png")
        self.assertEqual(clean[0].symbology, "qrcode")
        self.assertEqual(clean[0].version, 1)
        self.assertEqual(clean[0].ec_level, "M")
        self.assertEqual(len(clean[0].points), 4)
        self.assertGreaterEqual(clean[0].mask, 0)

    def test_03_qr_multi_and_negative(self):
        results = decode(QR_DIR / "30_multi_4_codes.png",
                         DecodeOptions(effort="balanced", multi=True))
        self.assertEqual(set(_texts(results)),
                         {"MULTI-TL", "MULTI-TR", "MULTI-BR", "MULTI-BL"})
        single = decode(QR_DIR / "30_multi_4_codes.png",
                        DecodeOptions(effort="balanced", multi=False))
        self.assertEqual(len(single), 1)
        self.assertEqual(decode(QR_DIR / "33_negative_noise.png",
                                DecodeOptions(effort="deep", multi=True)), [])

    def test_04_oned_variants(self):
        self.assertEqual(_texts(decode_oned(ONED_DIR / "01_ean13_clean.png")),
                         ["4006381333931"])
        self.assertIn("Code128-2026", _texts(decode_1d(ONED_DIR / "03_code128_clean.png")))
        multi = decode_oned(ONED_DIR / "07_multi_ean13_code128.png",
                            DecodeOptions(multi=True))
        self.assertTrue({"4006381333931", "Hello"}.issubset(set(_texts(multi))))
        self.assertIn("LOW-CONTRAST-1D",
                      _texts(decode_oned(ONED_DIR / "10_code128_low_contrast.png")))
        self.assertIn("Code128-2026",
                      _texts(decode_oned(ONED_DIR / "09_code128_rotated_45deg.png",
                                         DecodeOptions(effort="deep"))))

    def test_05_twod_variants(self):
        self.assertEqual(_texts(decode_pdf417(TWOD_DIR / "01_pdf417_clean.png")),
                         ["PDF417-TEST-2026"])
        self.assertEqual(_texts(decode_datamatrix(TWOD_DIR / "02_datamatrix_clean.png")),
                         ["DM-TEST-2026"])
        self.assertEqual(_texts(decode_aztec(TWOD_DIR / "03_aztec_clean.png")),
                         ["AZTEC-TEST-2026"])
        multi = decode_2d(TWOD_DIR / "20_multi_pdf417_aztec.png", DecodeOptions(multi=True))
        self.assertTrue({"PDF417-ROBUST-2026", "AZTEC-ROBUST-2026"}.issubset(set(_texts(multi))))
        self.assertIn("DM-ROBUST-2026",
                      _texts(decode_datamatrix(TWOD_DIR / "12_datamatrix_wrinkle_crease.png",
                                               DecodeOptions(effort="deep"))))

    def test_06_maxicode_modes(self):
        self.assertIn("HELLO-MAXICODE-2026",
                      _texts(decode_maxicode(MAXI_DIR / "maxicode_mode4.png")))
        self.assertIn("HELLO-MAXICODE-2026",
                      _texts(decode_maxicode(MAXI_DIR / "maxicode_mode4_rotated180.png")))
        self.assertIn("Mode2 payload 123",
                      _texts(decode_maxicode(MAXI_DIR / "maxicode_mode2.png")))
        self.assertIn("THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG 0123456789",
                      _texts(decode_maxicode(MAXI_DIR / "maxicode_mode5.png")))

    def test_07_filters_and_image_inputs(self):
        path = QR_DIR / "01_clean_v1_numeric.png"
        with Image.open(path) as img:
            rgb = img.convert("RGB")
        self.assertEqual(_texts(decode(rgb, symbologies="qr")), ["0123456789012345"])
        gray = load_gray(rgb)
        self.assertEqual(_texts(decode(gray, symbologies="qr")), ["0123456789012345"])
        # 仅一维码筛选不应把二维码当成一维码
        self.assertEqual(decode(path, symbologies="1d"), [])
        max_one = decode(QR_DIR / "30_multi_4_codes.png",
                         DecodeOptions(effort="balanced", multi=True, max_results=1))
        self.assertEqual(len(max_one), 1)

    def test_08_cli_decode(self):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            code = cli.main(["decode", str(QR_DIR / "01_clean_v1_numeric.png"),
                             "--effort", "fast", "--json"])
        self.assertEqual(code, 0)
        data = json.loads(buf.getvalue())
        self.assertTrue(data["success"])
        self.assertEqual(data["results"][0]["text"], "0123456789012345")
        self.assertEqual(data["results"][0]["symbology"], "qrcode")

        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            code = cli.main(["decode", str(QR_DIR / "32_negative_blank.png"),
                             "--effort", "fast", "--json"])
        self.assertEqual(code, 1)
        self.assertFalse(json.loads(buf.getvalue())["success"])

        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            code = cli.main(["decode", str(ONED_DIR / "01_ean13_clean.png"),
                             "--types", "1d"])
        self.assertEqual(code, 0)
        self.assertIn("4006381333931", buf.getvalue())

    def test_09_enabled_types_filter_and_validation(self):
        code128 = ONED_DIR / "03_code128_clean.png"
        self.assertEqual(_texts(decode(code128, DecodeOptions(enabled_types=["1d"]))),
                         ["Code128-2026"])
        self.assertEqual(decode(code128, DecodeOptions(enabled_types=["qr"])), [])

        dm_path = TWOD_DIR / "02_datamatrix_clean.png"
        for types in (["datamatrix"], ["DataMatrix"], ["2d"]):
            with self.subTest(namespace="facade", types=types):
                self.assertEqual(_texts(decode(dm_path, DecodeOptions(enabled_types=types))),
                                 ["DM-TEST-2026"])

        ean_path = ONED_DIR / "01_ean13_clean.png"
        upc_path = ONED_DIR / "02_upca_clean.png"
        self.assertEqual(_texts(decode_oned(ean_path, DecodeOptions(enabled_types=["EAN-13"]))),
                         ["4006381333931"])
        self.assertEqual(decode_oned(upc_path, DecodeOptions(enabled_types=["EAN-13"])), [])
        self.assertEqual(_texts(decode_oned(upc_path, DecodeOptions(enabled_types=["UPC-A"]))),
                         ["036000291452"])
        self.assertEqual(decode_oned(ean_path, DecodeOptions(enabled_types=["UPC-A"])), [])

        qr_path = QR_DIR / "01_clean_v1_numeric.png"
        for bad in ("bogus", ["qr", "bogus"]):
            with self.subTest(bad=bad):
                with self.assertRaises(DecodeError):
                    decode(qr_path, symbologies=bad)
        with self.assertRaises(DecodeError):
            decode(qr_path, DecodeOptions(enabled_types=["bogus"]))

        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = cli.main(["decode", str(qr_path), "--types", "bogus", "--json"])
        self.assertEqual(code, 2)
        self.assertFalse(json.loads(out.getvalue())["success"])
        self.assertIn("unknown symbology", json.loads(out.getvalue())["error"])

    def test_10_try_mirrored_option(self):
        mirrored_path = QR_DIR / "10_mirrored.png"
        enabled = decode(mirrored_path, DecodeOptions(try_mirrored=True))
        self.assertEqual(_texts(enabled), ["MIRRORED-QR-2026"])
        self.assertTrue(enabled[0].is_mirrored)
        self.assertEqual(decode(mirrored_path, DecodeOptions(try_mirrored=False)), [])

        normal_path = QR_DIR / "01_clean_v1_numeric.png"
        self.assertEqual(_texts(decode(normal_path, DecodeOptions(try_mirrored=False))),
                         ["0123456789012345"])

        with Image.open(TWOD_DIR / "02_datamatrix_clean.png") as img:
            flipped = ImageOps.mirror(img.convert("RGB"))
        self.assertEqual(_texts(decode_datamatrix(flipped, DecodeOptions(try_mirrored=True))),
                         ["DM-TEST-2026"])
        self.assertEqual(decode_datamatrix(flipped, DecodeOptions(try_mirrored=False)), [])

    def test_11_oned_multi_rejects_false_secondary_results(self):
        results = decode(ONED_DIR / "15_ean13_isbn_addon5.png",
                         DecodeOptions(effort="balanced", multi=True))
        self.assertEqual([(r.symbology, r.text, r.addon_text) for r in results],
                         [("EAN-13", "9787115428028", "25900")])
        results = decode(ONED_DIR / "17_ean13_addon2.png",
                         DecodeOptions(effort="balanced", multi=True))
        self.assertEqual([(r.symbology, r.text, r.addon_text) for r in results],
                         [("EAN-13", "9787115428028", "05")])

        img = barcode_gen.generate_code_image(
            "code39", "HELLO 123",
            linear_opts=barcode_gen.LinearBarcodeOptions(),
            matrix_opts=barcode_gen.MatrixBarcodeOptions())
        results = decode_oned(img, DecodeOptions(effort="balanced", multi=True))
        self.assertEqual([(r.symbology, r.text) for r in results],
                         [("Code39", "HELLO 123")])

    def test_12_styled_qr_presets(self):
        for preset in ("forest", "violet", "classic", "ocean"):
            with self.subTest(preset=preset):
                img = qrcode_gen.render_qr_image(
                    f"PRESET {preset}", qrcode_gen.QRGenerateOptions(pixel_size=400),
                    qrcode_gen.preset_style(preset))
                results = decode(img, DecodeOptions(effort="balanced"), symbologies="qr")
                self.assertEqual(_texts(results), [f"PRESET {preset}"])

    def test_13_aztec_eci_chinese_and_budget(self):
        img = barcode_gen.generate_code_image(
            "aztec", "中文-AZTEC-2026",
            linear_opts=barcode_gen.LinearBarcodeOptions(),
            matrix_opts=barcode_gen.MatrixBarcodeOptions(pixel_size=360))
        for effort in ("fast", "balanced"):
            with self.subTest(effort=effort):
                started = time.perf_counter()
                results = decode_aztec(img, DecodeOptions(effort=effort))
                elapsed = time.perf_counter() - started
                self.assertEqual(_texts(results), ["中文-AZTEC-2026"])
                self.assertLess(elapsed, 5.0)
        # ASCII/模式内容保持兼容
        self.assertEqual(_texts(decode_aztec(TWOD_DIR / "03_aztec_clean.png")),
                         ["AZTEC-TEST-2026"])


class DecoderGuiTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from tests._qt_helpers import make_app, qt_available
        if not qt_available():
            raise unittest.SkipTest("当前环境未安装 PySide6")
        cls.qt_app, cls.app, cls.tmp, cls.tmp_path, cls.plugin_dir = make_app("qcore_decode_gui_")

    @classmethod
    def tearDownClass(cls):
        from tests._qt_helpers import close_app
        close_app(cls.qt_app, cls.app, cls.tmp)

    def pump(self, timeout: float = 30.0, condition=None):
        from tests._qt_helpers import pump
        return pump(self.qt_app, self.app, timeout, condition)

    def test_01_decode_tab_flow(self):
        from PySide6.QtWidgets import QScrollArea
        app = self.app
        app.show()
        app.resize(1360, 900)
        app._select_tab("decode")
        tab = app.tab_instances["decode"]
        self.qt_app.processEvents()
        self.assertIn("decode", app.tab_instances)
        self.assertEqual(tab.result_text.toPlainText(), "")

        self.qt_app.processEvents()
        self.assertLess(tab.left_card.geometry().left(), tab.right_card.geometry().left())

        tab.image_picker.set(str(QR_DIR / "01_clean_v1_numeric.png"))
        tab.effort_combo.setCurrentIndex(0)
        tab.range_combo.setCurrentIndex(1)
        tab.multi_cb.setChecked(True)
        tab._run_decode()
        self.assertTrue(self.pump(condition=lambda: not app.busy))
        self.assertIn("0123456789012345", tab.result_text.toPlainText())
        self.assertEqual(tab.result_panel.status_label.text(), "识别成功 · 共 1 条")
        self.assertEqual(tab._last_payload["results"][0]["version"], 1)
        self.assertEqual(tab._last_payload["results"][0]["symbology"], "qrcode")
        self.assertIn("QR Code", tab.result_text.toPlainText())

        # 空结果/失败状态与清空操作
        tab.image_picker.set(str(QR_DIR / "32_negative_blank.png"))
        tab._run_decode()
        self.assertTrue(self.pump(condition=lambda: not app.busy))
        self.assertIn("未识别到条码", tab.result_panel.status_label.text())
        self.assertTrue(tab.result_panel.hint_label.isVisible())

        tab._clear_result()
        self.assertEqual(tab.result_text.toPlainText(), "")
        self.assertEqual(tab.result_panel.status_label.text(), "就绪")

        # 窄窗口响应式布局无横向溢出
        app.resize(1120, 720)
        self.qt_app.processEvents()
        self.assertGreater(tab.right_card.geometry().top(), tab.left_card.geometry().top())
        for area in tab.findChildren(QScrollArea):
            if area.isVisible() and area.widget() is not None:
                self.assertLessEqual(area.widget().width(), area.viewport().width() + 1)
        app.resize(1360, 900)
        self.qt_app.processEvents()

    def test_02_screenshot_recognition_helpers(self):
        from PySide6.QtCore import QRect, QSize
        from PySide6.QtGui import QColor, QGuiApplication, QImage, QPixmap
        from qcore_watermark.gui.screenshot import crop_screenshot_pixmap

        pix = QPixmap(400, 300)
        pix.fill(QColor("#336699"))
        cropped = crop_screenshot_pixmap(pix, QRect(10, 20, 100, 80), QSize(200, 150))
        self.assertFalse(cropped.isNull())
        self.assertEqual((cropped.width(), cropped.height()), (200, 160))
        self.assertTrue(QRect(10, 20, 100, 80).isValid())

    def test_03_clipboard_screenshot_decode(self):
        from PySide6.QtGui import QGuiApplication, QImage
        app = self.app
        app.show()
        app._select_tab("decode")
        tab = app.tab_instances["decode"]
        self.qt_app.processEvents()
        qr_path = QR_DIR / "01_clean_v1_numeric.png"
        image = QImage(str(qr_path))
        self.assertFalse(image.isNull())
        QGuiApplication.clipboard().setImage(image)
        tab._paste_screenshot()
        self.assertTrue(self.pump(condition=lambda: not app.busy))
        self.assertIn("0123456789012345", tab.result_text.toPlainText())
        self.assertTrue(Path(tab._last_payload["image"]).is_file())

        # 剪贴板无图片时不报错、不启动识别
        QGuiApplication.clipboard().clear()
        tab._clear_result()
        tab._paste_screenshot()
        self.assertEqual(tab.result_text.toPlainText(), "")
        self.assertFalse(app.busy)

    def test_04_screenshot_captured_triggers_decode(self):
        app = self.app
        app.show()
        app._select_tab("decode")
        tab = app.tab_instances["decode"]
        self.qt_app.processEvents()
        tab._clear_result()
        tab._on_screenshot_captured(str(QR_DIR / "01_clean_v1_numeric.png"))
        self.assertTrue(self.pump(condition=lambda: not app.busy))
        self.assertIn("0123456789012345", tab.result_text.toPlainText())
        self.assertIn("QR Code", tab.result_text.toPlainText())

    def test_05_clear_image_clears_preview_and_results(self):
        app = self.app
        app.show()
        img = str(QR_DIR / "01_clean_v1_numeric.png")
        missing = str(self.tmp_path / "not_exists.png")
        cases = [
            ("decode", "image_picker"),
            ("extract", "image_picker"),
            ("attack", "image_picker"),
            ("recovery", "image_picker"),
            ("blind", "fixed_extract_picker"),
        ]
        for key, attr in cases:
            app._select_tab(key)
            self.qt_app.processEvents()
            tab = app.tab_instances[key]
            picker = getattr(tab, attr)
            picker.set(img)
            self.qt_app.processEvents()
            self.assertIsNotNone(tab.preview.current_source(), key)
            # 模拟点击输入框右侧 × 清空路径
            picker.edit.clear()
            self.qt_app.processEvents()
            self.assertEqual(picker.get(), "", key)
            self.assertIsNone(tab.preview.image, key)
            self.assertIsNone(tab.preview.current_source(), key)
            if key == "decode":
                self.assertEqual(tab.result_text.toPlainText(), "")
            if key == "extract":
                self.assertEqual(tab.result_text.toPlainText(), "")
                self.assertIsNone(app.current_image_path)
            if key == "attack":
                self.assertIsNone(tab.original_image)
            # 无效路径同样清除旧预览
            picker.set(img)
            self.qt_app.processEvents()
            self.assertIsNotNone(tab.preview.current_source(), key)
            picker.set(missing)
            self.qt_app.processEvents()
            self.assertIsNone(tab.preview.image, key)

    def test_06_permission_toast_opens_system_settings(self):
        from unittest.mock import patch
        from PySide6.QtCore import Qt
        from PySide6.QtTest import QTest
        from qcore_watermark.gui import screenshot as ss
        from qcore_watermark.gui.common import ToastLabel

        # Toast 动作点击
        label = ToastLabel()
        calls = []
        label.show_message("需要屏幕录制权限", "warning", action_text="打开系统设置",
                           action=lambda: calls.append("opened"))
        label.resize(320, 90)
        self.assertIn("打开系统设置", label.text())
        QTest.mouseClick(label, Qt.MouseButton.LeftButton, pos=label.rect().center())
        self.assertEqual(calls, ["opened"])
        self.assertFalse(label.isVisible())

        # macOS 深链拼接
        with patch.object(ss.sys, "platform", "darwin"), patch.object(ss.subprocess, "Popen") as popen:
            self.assertTrue(ss.open_screen_recording_settings())
            argv = popen.call_args[0][0]
            self.assertEqual(argv[0], "/usr/bin/open")
            self.assertIn("Privacy_ScreenCapture", argv[1])

        # 页面权限提示点击后触发跳转
        app = self.app
        app.show()
        app._select_tab("decode")
        tab = app.tab_instances["decode"]
        self.qt_app.processEvents()
        with patch("qcore_watermark.gui.tab_decode.macos_screen_capture_allowed", return_value=False), \
                patch("qcore_watermark.gui.tab_decode.open_screen_recording_settings",
                      return_value=True) as opener:
            tab._capture_screenshot()
            toast = app._toast_label
            self.assertTrue(toast.isVisible())
            self.assertIn("打开系统设置", toast.text())
            QTest.mouseClick(toast, Qt.MouseButton.LeftButton, pos=toast.rect().center())
            self.assertEqual(opener.call_count, 1)


if __name__ == "__main__":
    unittest.main()