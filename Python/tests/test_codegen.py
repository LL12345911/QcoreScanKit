"""码生成算法与界面回归测试：QR 编码表/花式样式、一维码、Data Matrix、PDF417、Aztec、MaxiCode 与水印码。"""

from __future__ import annotations

import hashlib
import os
import tempfile
import unittest

from PIL import Image

from qcore_watermark import barcode_gen, qrcode_gen
from tests._qt_helpers import close_app, make_app, pump, qt_available


def _extract_qr_codewords(matrix, dim: int, mask: int):
    """按标准之字形顺序从矩阵提取并去掩码，返回码字列表（仅测试用）。"""

    def is_function(r, c):
        return (
            (r < 9 and c < 9)
            or (r < 9 and c >= dim - 8)
            or (r >= dim - 8 and c < 9)
            or r == 6
            or c == 6
        )

    bits = []
    col = dim - 1
    upward = True
    while col > 0:
        if col == 6:
            col -= 1
        rows = range(dim - 1, -1, -1) if upward else range(dim)
        for r in rows:
            for dc in (0, -1):
                c = col + dc
                if is_function(r, c):
                    continue
                bit = matrix[r][c]
                if qrcode_gen._apply_mask(mask, r, c):
                    bit ^= 1
                bits.append(bit)
        upward = not upward
        col -= 2
    return [int("".join(str(b) for b in bits[i:i + 8]), 2) for i in range(0, len(bits) // 8 * 8, 8)]


class CodeGenAlgorithmTests(unittest.TestCase):
    def test_qr_ec_tables_total_and_v1_golden(self):
        self.assertEqual(qrcode_gen._ec_spec(1, "L")[:4], (26, 7, 1, 19))
        self.assertEqual(qrcode_gen._ec_spec(1, "M")[:4], (26, 10, 1, 16))
        self.assertEqual(qrcode_gen._ec_spec(1, "Q")[:4], (26, 13, 1, 13))
        self.assertEqual(qrcode_gen._ec_spec(1, "H")[:4], (26, 17, 1, 9))
        for version in range(1, 41):
            for level in ("L", "M", "Q", "H"):
                total, ecc, g1c, g1d, g2c, g2d = qrcode_gen._ec_spec(version, level)[:6]
                self.assertEqual(ecc * (g1c + g2c) + g1c * g1d + g2c * g2d, total,
                                 f"v{version}-{level} EC 分块总码字数不一致")

    def test_qr_hello_world_golden_codewords_and_syndrome(self):
        info = qrcode_gen.encode_qr("HELLO WORLD", qrcode_gen.QRGenerateOptions(ec_level="M", mask_pattern=0))
        self.assertEqual((info["version"], info["ec_level"], info["mask"]), (1, "M", 0))
        cws = _extract_qr_codewords(info["matrix"], 21, 0)
        expected = [
            32, 91, 11, 120, 209, 114, 220, 77, 67, 64, 236, 17, 236, 17, 236, 17,
            196, 35, 39, 119, 235, 215, 231, 226, 93, 23,
        ]
        self.assertEqual(cws[:26], expected)
        self.assertEqual(qrcode_gen._rs_ecc(cws[:16], 10), expected[16:])

    def test_qr_multiversion_and_levels_render(self):
        samples = [
            ("HELLO WORLD", "M", 0),
            ("https://caroltech.cn/RoadDoctor/PatrolImgs/20261228-WM.jpg", "Q", 0),
            ("你好，二维码 12345", "H", 0),
            ("Mixed 中文 and ASCII 1234567890", "L", 3),
            ("A" * 180, "M", 0),
        ]
        for text, level, version in samples:
            for shape in ("square", "rounded", "circle"):
                style = qrcode_gen.preset_style("ocean" if shape == "circle" else "classic")
                style.module_shape = shape
                img = qrcode_gen.render_qr_image(
                    text,
                    qrcode_gen.QRGenerateOptions(ec_level=level, version=version, pixel_size=360),
                    style,
                )
                self.assertGreaterEqual(img.width, 200)
                self.assertGreaterEqual(img.height, 200)
                self.assertEqual(img.mode, "RGBA")

    def test_qr_presets_and_style_options(self):
        for name in ("classic", "rounded", "ocean", "sunset", "forest", "violet", "bars", "midnight"):
            style = qrcode_gen.preset_style(name)
            if name == "ocean":
                self.assertEqual(style.module_shape, "circle")
                self.assertEqual(style.dot_fill.mode, "gradient")
            img = qrcode_gen.render_qr_image("PRESET-" + name, qrcode_gen.QRGenerateOptions(pixel_size=320), style)
            self.assertEqual(img.mode, "RGBA")

        style = qrcode_gen.QRCodeStyle(
            module_shape="star",
            eye_frame_shape="circle",
            eye_ball_shape="diamond",
            dot_fill=qrcode_gen.gradient("#2E6BE6", "#7B4DFF", 45),
            custom_eye_colors=True,
            eye_frame_fill=qrcode_gen.solid("#111111"),
            eye_ball_fill=qrcode_gen.solid("#FF5500"),
            background_fill=qrcode_gen.solid("#F5F7FB"),
            logo_shape="circle",
            logo_corner_radius=0.35,
            logo_scale=0.24,
            logo_padding=0.08,
            logo_background=(255, 255, 255, 255),
        )
        logo = Image.new("RGBA", (120, 120), (220, 40, 40, 255))
        img = qrcode_gen.render_qr_image(
            "STYLE-CUSTOM-2026",
            qrcode_gen.QRGenerateOptions(ec_level="H", pixel_size=400, quiet_zone=4),
            style,
            logo,
        )
        self.assertEqual(img.mode, "RGBA")
        rgb = img.convert("RGB")
        colors = rgb.getcolors(maxcolors=10_000_000) or []
        self.assertGreater(len(colors), 8)

        # Logo 圆角可配置：0% 为直角，50% 接近圆形；默认 42%。
        self.assertEqual(qrcode_gen.QRCodeStyle().logo_corner_radius, 0.42)
        corner_logo = Image.new("RGBA", (120, 120), (220, 40, 40, 255))
        base_style = qrcode_gen.QRCodeStyle(
            logo_shape="rounded",
            logo_corner_radius=0.0,
            logo_scale=0.30,
            logo_padding=0.0,
            logo_background=(255, 255, 255, 255),
        )
        qr_opts = qrcode_gen.QRGenerateOptions(ec_level="H", pixel_size=400, quiet_zone=4)
        img_square = qrcode_gen.render_qr_image("LOGO-RADIUS-2026", qr_opts, base_style, corner_logo)
        base_style.logo_corner_radius = 0.5
        img_circle_corner = qrcode_gen.render_qr_image("LOGO-RADIUS-2026", qr_opts, base_style, corner_logo)
        base_style.logo_corner_radius = 0.2
        img_small_radius = qrcode_gen.render_qr_image("LOGO-RADIUS-2026", qr_opts, base_style, corner_logo)
        self.assertNotEqual(img_square.tobytes(), img_circle_corner.tobytes())
        self.assertNotEqual(img_small_radius.tobytes(), img_circle_corner.tobytes())
        # 400px 画布、Logo 占比 30%、留白 0：Logo 区域从 (140,140) 到 (260,260)
        self.assertEqual(img_square.getpixel((142, 142)), (220, 40, 40, 255))
        self.assertNotEqual(img_circle_corner.getpixel((142, 142)), (220, 40, 40, 255))

    def test_qr_extended_shapes_eye_styles_and_image_fills(self):
        from qcore_watermark.decoder import DecodeOptions, decode_qr_all

        self.assertEqual(len(qrcode_gen.MODULE_SHAPES), 14)
        self.assertEqual(len(qrcode_gen.EYE_STYLE_PRESETS), 13)
        self.assertEqual(len(qrcode_gen.FOREGROUND_PATTERNS), 14)

        text = "STYLE-ALL-2026"
        opts = qrcode_gen.QRGenerateOptions(ec_level="M", pixel_size=360, quiet_zone=4)
        decode_opts = DecodeOptions(effort="balanced")

        def assert_case(name: str, style) -> None:
            img = qrcode_gen.render_qr_image(text, opts, style)
            self.assertEqual(img.size, (360, 360), name)
            results = decode_qr_all(img, decode_opts)
            self.assertIn(text, [item.text for item in results], name)

        # 14 种码点形状
        for _label, shape in qrcode_gen.MODULE_SHAPES:
            style = qrcode_gen.preset_style("classic")
            style.module_shape = shape
            style.dot_fill = qrcode_gen.solid("#1D4ED8")
            assert_case("module=" + shape, style)
        # 13 种码眼组合样式
        for _key, label, frame, ball in qrcode_gen.EYE_STYLE_PRESETS:
            style = qrcode_gen.preset_style("classic")
            style.eye_frame_shape = frame
            style.eye_ball_shape = ball
            assert_case("eye=" + label, style)
        # 径向渐变与 14 个内置前景图
        style = qrcode_gen.preset_style("classic")
        style.dot_fill = qrcode_gen.radial_gradient("#2E6BE6", "#7B4DFF")
        assert_case("radial-gradient", style)
        for index, (label, _key) in enumerate(qrcode_gen.FOREGROUND_PATTERNS):
            style = qrcode_gen.preset_style("classic")
            style.dot_fill = qrcode_gen.foreground(pattern=index)
            assert_case("pattern=" + label, style)
        # 自定义前景图整图填充
        img = Image.new("RGB", (160, 120), (24, 132, 214))
        for x in range(160):
            for y in range(120):
                img.putpixel((x, y), ((x * 3) % 256, (y * 2) % 256, 200))
        style = qrcode_gen.preset_style("classic")
        style.dot_fill = qrcode_gen.foreground(image=img)
        assert_case("custom-image-fill", style)

    def test_qr_star_geometry_and_tilde_logo_path(self):
        class _FakeDraw:
            def __init__(self):
                self.points = None

            def polygon(self, pts, fill=255):
                self.points = pts

        fake = _FakeDraw()
        qrcode_gen._draw_star_polygon(fake, 0.0, 0.0, 100.0)
        self.assertAlmostEqual(fake.points[0][0], 100.0, places=3)
        expected = 100.0 * (0.5 ** 0.5) ** 2.5
        self.assertAlmostEqual(fake.points[3][0], expected, places=3)
        self.assertAlmostEqual(fake.points[3][1], expected, places=3)

        with tempfile.TemporaryDirectory() as tmp:
            Image.new("RGBA", (64, 64), (20, 90, 200, 255)).save(os.path.join(tmp, "logo.png"))
            old_home = os.environ.get("HOME")
            os.environ["HOME"] = tmp
            try:
                img = qrcode_gen.render_qr_image(
                    "TILDE-LOGO",
                    qrcode_gen.QRGenerateOptions(ec_level="H", pixel_size=400),
                    qrcode_gen.preset_style("rounded"),
                    "~/logo.png",
                )
            finally:
                if old_home is None:
                    os.environ.pop("HOME", None)
                else:
                    os.environ["HOME"] = old_home
        self.assertEqual(img.mode, "RGBA")
        self.assertEqual(img.size, (400, 400))

    def test_qr_invalid_options_raise(self):
        with self.assertRaises(ValueError):
            qrcode_gen.encode_qr("", qrcode_gen.QRGenerateOptions())
        with self.assertRaises(ValueError):
            qrcode_gen.encode_qr("X" * 5000, qrcode_gen.QRGenerateOptions())

    def test_barcode_kinds_generate_and_validate(self):
        cases = [
            ("ean13", "123456789012", None, None, (300, 80)),
            ("upca", "12345678901", None, None, (300, 80)),
            ("code128", "ABC123xyz", None, None, (200, 80)),
            ("code39", "HELLO 123", None, None, (200, 80)),
            ("itf", "1234567890123", None, None, (200, 80)),
            ("codabar", "A1234B", None, None, (150, 80)),
            ("datamatrix", "HELLO WORLD", None, barcode_gen.MatrixBarcodeOptions(pixel_size=320), (100, 100)),
            ("pdf417", "PDF417 TEST 12345", None, barcode_gen.MatrixBarcodeOptions(pixel_size=480), (200, 50)),
            ("aztec", "AZTEC TEST 123", None, barcode_gen.MatrixBarcodeOptions(pixel_size=400), (100, 100)),
            ("maxicode", "MAXICODE TEST 12345", None, barcode_gen.MatrixBarcodeOptions(), (100, 100)),
            ("watermark", "wm-payload-2026", None, barcode_gen.MatrixBarcodeOptions(pixel_size=360), (200, 200)),
        ]
        for kind, text, linear_opts, matrix_opts, minimum in cases:
            img = barcode_gen.generate_code_image(
                kind, text,
                linear_opts=linear_opts or barcode_gen.LinearBarcodeOptions(),
                matrix_opts=matrix_opts or barcode_gen.MatrixBarcodeOptions(),
            )
            self.assertGreaterEqual(img.width, minimum[0], kind)
            self.assertGreaterEqual(img.height, minimum[1], kind)
        wm = barcode_gen.generate_code_image(
            "watermark", "wm-payload-2026",
            matrix_opts=barcode_gen.MatrixBarcodeOptions(pixel_size=300),
        )
        self.assertEqual(wm.size, (300, 300))

    def test_datamatrix_multiblock_and_aztec_modes(self):
        # 52×52 及以上为多块符号：ECC 表存的是总纠错码字数，多块数据需保持原顺序再按块交错。
        rows = {row[0]: row for row in barcode_gen._DM_SYMBOLS}
        self.assertEqual(rows[52][4:7], (204, 84, 2))
        self.assertEqual(rows[104][4:7], (816, 336, 6))
        self.assertEqual(rows[144][4:7], (1558, 620, 10))
        for size, row in rows.items():
            self.assertGreater(row[6], 0, f"{size}×{size} 分块数非法")
            self.assertEqual(row[5] % row[6], 0, f"{size}×{size} ECC 总码字数不能被分块数整除")

        mat = barcode_gen.encode_datamatrix_matrix("DM" + "x" * 198)
        self.assertEqual((len(mat), len(mat[0])), (52, 52))
        digest = hashlib.sha256(bytes(b for row in mat for b in row)).hexdigest()
        self.assertEqual(digest, "bbce543e03bc0ae1ffc136a984afb8ddd56dfb015ee1229a3d316efc549a12e7")
        for length, expected in ((240, 64), (280, 64), (330, 72), (380, 80)):
            m = barcode_gen.encode_datamatrix_matrix("DM" + "x" * (length - 2))
            self.assertEqual((len(m), len(m[0])), (expected, expected), f"length={length}")

        self.assertEqual(len(barcode_gen.encode_aztec_matrix("HELLO", compact=True)), 15)
        self.assertEqual(len(barcode_gen.encode_aztec_matrix("HELLO", compact=False)), 19)
        zh = barcode_gen.encode_aztec_matrix("你好世界，Aztec 中文测试", compact=True)
        self.assertEqual((len(zh), len(zh[0])), (27, 27))
        self.assertTrue(all(cell in (0, 1) for row in zh for cell in row))

    def test_barcode_invalid_inputs_raise(self):
        bad_cases = [
            ("ean13", "12345"),
            ("upca", "123"),
            ("code128", "中文"),
            ("itf", "12345"),
            ("pdf417", ""),
            ("aztec", ""),
            ("qrcode", ""),
        ]
        for kind, text in bad_cases:
            with self.assertRaises(Exception, msg=kind):
                barcode_gen.generate_code_image(kind, text)


    def test_10_eye_shapes_orient_by_eye_corner(self):
        from qcore_watermark.qrcode_gen import (
            EYE_STYLE_PRESETS, QRCodeStyle, QRGenerateOptions,
            encode_qr, render_qr_image,
        )

        presets = {key: (frame, ball) for key, _label, frame, ball in EYE_STYLE_PRESETS}
        for key in ("eye", "bubble", "single_rounded"):
            frame, ball = presets[key]
            self.assertEqual(frame, ball, key)

        opts = QRGenerateOptions(pixel_size=294, quiet_zone=0, ec_level="M")
        dim = encode_qr("HELLO", opts)["dim"]
        cell = 14

        def rendered(key):
            frame, ball = presets[key]
            style = QRCodeStyle(module_shape="square",
                                eye_frame_shape=frame, eye_ball_shape=ball)
            return render_qr_image("HELLO", opts=opts, style=style).convert("L")

        def corner_is_sharp(img, er, ec, corner):
            x0, y0 = ec * cell, er * cell
            side = 7 * cell

            def first_dark(seq):
                for i, value in enumerate(seq):
                    if value < 128:
                        return i
                return len(seq)

            if corner == "TL":
                a = [img.getpixel((x0 + i, y0)) for i in range(side)]
                b = [img.getpixel((x0, y0 + i)) for i in range(side)]
            elif corner == "TR":
                a = [img.getpixel((x0 + side - 1 - i, y0)) for i in range(side)]
                b = [img.getpixel((x0 + side - 1, y0 + i)) for i in range(side)]
            elif corner == "BR":
                a = [img.getpixel((x0 + side - 1 - i, y0 + side - 1)) for i in range(side)]
                b = [img.getpixel((x0 + side - 1, y0 + side - 1 - i)) for i in range(side)]
            else:
                a = [img.getpixel((x0 + i, y0 + side - 1)) for i in range(side)]
                b = [img.getpixel((x0, y0 + side - 1 - i)) for i in range(side)]
            return first_dark(a) <= 2 and first_dark(b) <= 2

        # 左上是基准朝向：眼睛=对角线两角尖角，气泡=右上尖角，单圆角=左上圆角；
        # 右上码眼水平镜像，左下码眼垂直镜像。
        expectations = {
            "eye": {
                (0, 0): {"TL": True, "TR": False, "BR": True, "BL": False},
                (0, dim - 7): {"TL": False, "TR": True, "BR": False, "BL": True},
                (dim - 7, 0): {"TL": False, "TR": True, "BR": False, "BL": True},
            },
            "bubble": {
                (0, 0): {"TL": False, "TR": True, "BR": False, "BL": False},
                (0, dim - 7): {"TL": True, "TR": False, "BR": False, "BL": False},
                (dim - 7, 0): {"TL": False, "TR": False, "BR": True, "BL": False},
            },
            "single_rounded": {
                (0, 0): {"TL": False, "TR": True, "BR": True, "BL": True},
                (0, dim - 7): {"TL": True, "TR": False, "BR": True, "BL": True},
                (dim - 7, 0): {"TL": True, "TR": True, "BR": True, "BL": False},
            },
        }
        for key, eye_map in expectations.items():
            img = rendered(key)
            for (er, ec), corner_map in eye_map.items():
                for corner, sharp in corner_map.items():
                    self.assertEqual(corner_is_sharp(img, er, ec, corner), sharp,
                                     f"{key} eye=({er},{ec}) corner={corner}")


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class CodeGenGuiTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt_app, cls.app, cls.tmp, cls.tmp_path, cls.plugin_dir = make_app("qcore_codegen_gui_")

    @classmethod
    def tearDownClass(cls):
        close_app(cls.qt_app, cls.app, cls.tmp)

    def _tab(self):
        self.app._select_tab("codegen")
        self.qt_app.processEvents()
        return self.app.tab_instances["codegen"]

    def test_01_initial_preview_and_all_kinds(self):
        tab = self._tab()
        self.assertEqual(tab.result.status_label.text(), "生成成功")
        self.assertTrue(tab.save_btn.isEnabled())
        cases = [
            ("ean13", "123456789012"), ("upca", "12345678901"),
            ("code128", "ABC123"), ("code39", "HELLO123"),
            ("itf", "1234567890123"), ("codabar", "A1234B"),
            ("datamatrix", "HELLO WORLD"), ("pdf417", "PDF417 TEST 12345"),
            ("aztec", "AZTEC TEST 123"), ("maxicode", "MAXICODE TEST 12345"),
            ("watermark", "wm-payload-2026"), ("qrcode", "https://caroltech.cn"),
        ]
        for kind, text in cases:
            tab.kind_combo.setCurrentIndex(tab.kind_combo.findData(kind))
            tab.content_edit.setPlainText(text)
            tab.generate_preview()
            self.assertEqual(tab.result.status_label.text(), "生成成功", kind)
            self.assertIsNotNone(tab._last_image, kind)
            self.assertEqual(tab.error_label.isVisible(), False, kind)
            if kind == "qrcode":
                self.assertFalse(tab.qr_card.isHidden())
                self.assertTrue(tab.other_card.isHidden())
            else:
                self.assertTrue(tab.qr_card.isHidden())
                self.assertFalse(tab.other_card.isHidden())
        tab.kind_combo.setCurrentIndex(tab.kind_combo.findData("qrcode"))
        tab.content_edit.setPlainText("")

    def test_02_presets_custom_style_and_logo(self):
        tab = self._tab()
        tab.kind_combo.setCurrentIndex(tab.kind_combo.findData("qrcode"))
        tab.content_edit.setPlainText("PRESET-TEST-2026")
        for idx in range(tab.qr_preset.count()):
            tab.qr_preset.setCurrentIndex(idx)
            tab.generate_preview()
            self.assertEqual(tab.result.status_label.text(), "生成成功", tab.qr_preset.currentText())
        ocean = tab.qr_preset.findData("ocean")
        tab.qr_preset.setCurrentIndex(ocean)
        tab.generate_preview()
        self.assertEqual(tab.qr_module.currentData(), "circle")
        self.assertEqual(tab.dot_mode.currentData(), "gradient")

        # 手动调整样式后预设切换为自定义
        tab.dot_mode.setCurrentIndex(tab.dot_mode.findData("solid"))
        tab.qr_module.setCurrentIndex(tab.qr_module.findData("star"))
        tab.generate_preview()
        self.assertEqual(tab.qr_preset.currentData(), "")
        self.assertEqual(tab.result.status_label.text(), "生成成功")

        # Logo 文件选择与清除
        logo_path = self.tmp_path / "logo.png"
        Image.new("RGBA", (96, 96), (30, 120, 220, 255)).save(logo_path)
        tab.logo_edit.setText(str(logo_path))
        tab.logo_shape.setCurrentIndex(tab.logo_shape.findData("circle"))
        self.assertFalse(tab.logo_radius.isEnabled())
        tab.logo_shape.setCurrentIndex(tab.logo_shape.findData("rounded"))
        self.assertTrue(tab.logo_radius.isEnabled())
        tab.logo_radius.setValue(18)
        tab.logo_scale.setValue(20)
        tab.generate_preview()
        self.assertEqual(tab.result.status_label.text(), "生成成功")
        self.assertAlmostEqual(tab._qr_style().logo_corner_radius, 0.18)
        self.assertIn("logo.png", dict(tab.result._details).get("Logo", "") or tab.result.get_text())
        tab.logo_edit.clear()
        tab.generate_preview()
        self.assertEqual(tab.result.status_label.text(), "生成成功")

        # 容错、版本、掩码与渐变角度组合
        tab.qr_ec.setCurrentIndex(tab.qr_ec.findData("H"))
        tab.qr_version.setValue(4)
        tab.qr_mask.setCurrentIndex(tab.qr_mask.findData(3))
        tab.qr_boost.setChecked(True)
        tab.dot_mode.setCurrentIndex(tab.dot_mode.findData("gradient"))
        tab.dot_angle.setValue(135)
        tab.generate_preview()
        self.assertEqual(tab.result.status_label.text(), "生成成功")
        info = qrcode_gen.encode_qr("PRESET-TEST-2026", tab._qr_options())
        self.assertEqual(info["version"], 4)
        self.assertEqual(info["ec_level"], "H")
        self.assertEqual(info["mask"], 3)

    def test_06_extended_shapes_fills_and_layout(self):
        from PySide6.QtWidgets import QScrollArea

        tab = self._tab()
        tab.kind_combo.setCurrentIndex(tab.kind_combo.findData("qrcode"))
        tab.content_edit.setPlainText("STYLE-GUI-2026")
        tab.qr_preset.setCurrentIndex(tab.qr_preset.findData("classic"))
        tab.generate_preview()
        self.assertEqual(tab.result.status_label.text(), "生成成功")

        # 14 种码点、13 种草料码眼样式逐项生成
        self.assertEqual(tab.qr_module.count(), 14)
        self.assertEqual(tab.qr_eye.count(), 13)
        for idx in range(tab.qr_module.count()):
            tab.qr_module.setCurrentIndex(idx)
            tab.generate_preview()
            self.assertEqual(tab.result.status_label.text(), "生成成功", tab.qr_module.currentText())
        for idx in range(tab.qr_eye.count()):
            tab.qr_eye.setCurrentIndex(idx)
            tab.generate_preview()
            self.assertEqual(tab.result.status_label.text(), "生成成功", tab.qr_eye.currentText())

        # 码颜色：纯色 / 渐变（含中心径向）/ 前景图（内置图案与上传图）
        tab.dot_mode.setCurrentIndex(tab.dot_mode.findData("solid"))
        tab.generate_preview()
        self.assertEqual(tab.result.status_label.text(), "生成成功")
        tab.dot_mode.setCurrentIndex(tab.dot_mode.findData("gradient"))
        tab.dot_direction.setCurrentIndex(tab.dot_direction.findData("center"))
        tab.generate_preview()
        self.assertEqual(tab.result.status_label.text(), "生成成功")
        tab.dot_mode.setCurrentIndex(tab.dot_mode.findData("image"))
        self.assertEqual(tab.dot_editor._pattern_buttons[3].isVisible(), True)
        tab.dot_editor._pattern_buttons[3].click()
        tab.generate_preview()
        self.assertEqual(tab.result.status_label.text(), "生成成功")

        # 自定义码眼颜色与码背景色渐变
        tab.custom_eye.setChecked(True)
        tab.bg_editor.mode_combo.setCurrentIndex(tab.bg_editor.mode_combo.findData("gradient"))
        tab.bg_editor.direction_combo.setCurrentIndex(tab.bg_editor.direction_combo.findData("diagonal"))
        tab.generate_preview()
        self.assertEqual(tab.result.status_label.text(), "生成成功")

        # 窄屏下所有可见滚动区不得横向溢出
        self.app.resize(1120, 720)
        self.qt_app.processEvents()
        for area in tab.findChildren(QScrollArea):
            if not area.isVisible() or area.widget() is None:
                continue
            self.assertLessEqual(area.widget().width(), area.viewport().width() + 1,
                                 "扩展样式面板出现横向溢出")
        self.app.resize(1360, 900)
        tab.kind_combo.setCurrentIndex(tab.kind_combo.findData("qrcode"))
        tab.qr_preset.setCurrentIndex(tab.qr_preset.findData("classic"))
        tab.generate_preview()
        self.qt_app.processEvents()

    def test_07_palette_click_logo_drop_and_scrollbar_theme(self):
        from PySide6.QtCore import QMimeData, QPoint, QPointF, Qt, QUrl
        from PySide6.QtGui import QDragEnterEvent, QDropEvent

        tab = self._tab()
        tab.kind_combo.setCurrentIndex(tab.kind_combo.findData("qrcode"))
        tab.content_edit.setPlainText("PALETTE-CLICK-2026")
        tab.qr_preset.setCurrentIndex(tab.qr_preset.findData("classic"))
        tab.generate_preview()
        self.assertEqual(tab.dot_editor.color1_btn.color(), (0, 0, 0, 255))

        # 点击色板中的蓝色色块应真正应用对应颜色，而不是所有色块都落到黑色。
        target_color = None
        target_button = None
        for btn, rgba in tab.dot_editor._palette_buttons:
            if rgba == (46, 107, 230, 255):  # #2E6BE6
                target_color = rgba
                target_button = btn
                break
        self.assertIsNotNone(target_button)
        target_button.click()
        self.qt_app.processEvents()
        self.assertEqual(tab.dot_editor.color1_btn.color(), target_color)
        self.assertEqual(tab.dot_editor.color1_btn.text().upper(), "#2E6BE6")
        self.assertIn(target_color, tab.dot_editor._recent_colors)
        # 再次点击另一个色块也应立即生效
        second_color = (22, 163, 74, 255)  # #16A34A
        second_button = next(btn for btn, rgba in tab.dot_editor._palette_buttons if rgba == second_color)
        second_button.click()
        self.qt_app.processEvents()
        self.assertEqual(tab.dot_editor.color1_btn.color(), second_color)

        # Logo 图片支持页面级 on_drop_paths 与 Logo 输入框拖拽。
        logo_path = self.tmp_path / "logo_drop.png"
        Image.new("RGBA", (96, 96), (30, 120, 220, 255)).save(logo_path)
        tab.kind_combo.setCurrentIndex(tab.kind_combo.findData("ean13"))
        self.assertTrue(tab.on_drop_paths([str(logo_path)]))
        self.assertEqual(tab.kind_combo.currentData(), "qrcode")
        self.assertEqual(tab.logo_edit.text(), str(logo_path))

        tab.logo_edit.clear()
        mime = QMimeData()
        mime.setUrls([QUrl.fromLocalFile(str(logo_path))])
        enter = QDragEnterEvent(QPoint(6, 6), Qt.DropAction.CopyAction, mime,
                                Qt.MouseButton.LeftButton, Qt.KeyboardModifier.NoModifier)
        tab.logo_edit.dragEnterEvent(enter)
        self.assertTrue(enter.isAccepted())
        self.assertTrue(bool(tab.logo_edit.property("dragActive")))
        drop = QDropEvent(QPointF(6, 6), Qt.DropAction.CopyAction, mime,
                          Qt.MouseButton.LeftButton, Qt.KeyboardModifier.NoModifier)
        tab.logo_edit.dropEvent(drop)
        self.assertTrue(drop.isAccepted())
        self.assertFalse(bool(tab.logo_edit.property("dragActive")))
        self.assertEqual(tab.logo_edit.text(), str(logo_path))

        # 主题样式应包含柔和的导航栏滚动条与主滚动条配色。
        qss = self.qt_app.styleSheet()
        self.assertIn("QScrollArea#navScroll QScrollBar", qss)
        self.assertIn(self.app.theme.palette["scrollbar"], qss)
        self.assertIn(self.app.theme.palette["nav_scrollbar"], qss)
        tab.logo_edit.clear()
        tab.qr_preset.setCurrentIndex(tab.qr_preset.findData("classic"))
        tab.generate_preview()
        self.qt_app.processEvents()

    def test_08_shape_icons_visible_in_both_themes(self):
        from PySide6.QtGui import QIcon

        tab = self._tab()

        def assert_icons_visible():
            for combo_name, combo in (("码点形状", tab.qr_module), ("码眼形状", tab.qr_eye)):
                self.assertGreater(combo.count(), 0, combo_name)
                for i in range(combo.count()):
                    icon = combo.itemIcon(i)
                    self.assertFalse(icon.isNull(), f"{combo_name} #{i} icon null")
                    for mode in (QIcon.Mode.Normal, QIcon.Mode.Selected):
                        img = icon.pixmap(24, 24, mode).toImage()
                        nonzero = sum(
                            1 for y in range(img.height()) for x in range(img.width())
                            if img.pixelColor(x, y).alpha() > 0
                        )
                        self.assertGreater(nonzero, 10, f"{combo_name} #{i} mode={mode} blank")

        assert_icons_visible()
        self.app.toggle_theme()
        self.qt_app.processEvents()
        assert_icons_visible()

    def test_11_eye_icons_keep_frame_and_reference_orientation(self):
        from qcore_watermark.gui.tab_codegen import _eye_shape_icon

        # 每个码眼图标必须同时包含外框与内点，并符合参考图朝向：
        # 眼睛=左上/右下尖角，气泡=右下尖角，单圆角=左上圆角，方正/四码眼=四角直角。
        cases = {
            "square": (True, True, True, True),
            "eye": (True, False, True, False),
            "bubble": (False, False, True, False),
            "single_rounded": (False, True, True, True),
            "four_eye": (True, True, True, True),
        }
        for shape, corners in cases.items():
            icon = _eye_shape_icon(shape, shape, 96)
            img = icon.pixmap(96, 96).toImage()
            alpha = lambda x, y: img.pixelColor(x, y).alpha()
            self.assertGreater(alpha(48, 48), 128, f"{shape} center ball missing")
            for (x, y), expected in zip(
                ((1, 1), (94, 1), (94, 94), (1, 94)), corners
            ):
                self.assertEqual(alpha(x, y) > 5, expected, f"{shape} corner {(x, y)}")
        # 外框与内点之间应保留透明间隙，避免内点覆盖外框或整块实心。
        eye_img = _eye_shape_icon("eye", "eye", 96).pixmap(96, 96).toImage()
        self.assertGreater(eye_img.pixelColor(4, 48).alpha(), 128)
        self.assertEqual(eye_img.pixelColor(24, 48).alpha(), 0)

    def test_12_module_icons_show_reference_mosaic(self):
        from PySide6.QtGui import QImage
        from qcore_watermark.gui.tab_codegen import _module_shape_icon, _MODULE_ICON_SAMPLE

        # 码点图标应为 6×6 微型码阵预览，不再是单个形状符号；
        # 6×6 让图标在实际 20px 显示尺寸下仍能分辨每个码点形状。
        self.assertEqual(len(_MODULE_ICON_SAMPLE), 6)
        for row in _MODULE_ICON_SAMPLE:
            self.assertEqual(len(row), 6)
            self.assertTrue(set(row) <= {"#", "."})
        hashes = set()
        for _label, key in qrcode_gen.MODULE_SHAPES:
            icon = _module_shape_icon(key, 96)
            img = icon.pixmap(96, 96).toImage().convertToFormat(QImage.Format.Format_RGBA8888)
            data = bytes(img.constBits()[:img.sizeInBytes()])
            hashes.add(hashlib.md5(data).hexdigest())
            xs, ys = [], []
            for y in range(96):
                for x in range(96):
                    if img.pixelColor(x, y).alpha() > 32:
                        xs.append(x)
                        ys.append(y)
            coverage = len(xs) / (96 * 96)
            self.assertGreater(coverage, 0.05, key)
            self.assertGreaterEqual(max(xs) - min(xs) + 1, 72, key)
            self.assertGreaterEqual(max(ys) - min(ys) + 1, 72, key)
        # 14 种形状的图标必须彼此可区分（网格不能退化成普通方块）。
        self.assertEqual(len(hashes), len(qrcode_gen.MODULE_SHAPES))
        # 实际显示尺寸 20px（1x 与 Retina 2x）下也应保持 14 种图标互不相同。
        for dpr in (1.0, 2.0):
            small_hashes = set()
            for _label, key in qrcode_gen.MODULE_SHAPES:
                icon = _module_shape_icon(key, 20)
                img = icon.pixmap(20, 20).toImage()
                if dpr != 1.0:
                    img = icon.pixmap(20, 20).toImage()
                    # 通过 QIcon.pixmap 的真实 Retina 路径取 2x 位图。
                    from PySide6.QtCore import QSize
                    pix = icon.pixmap(QSize(20, 20), dpr)
                    img = pix.toImage()
                img = img.convertToFormat(QImage.Format.Format_RGBA8888)
                small_hashes.add(hashlib.md5(bytes(img.constBits()[:img.sizeInBytes()])).hexdigest())
            self.assertEqual(len(small_hashes), len(qrcode_gen.MODULE_SHAPES), dpr)
        # 选择器图标缩小为 16px，下拉列表最小行高收紧为 20px，整体更紧凑。
        from PySide6.QtCore import QSize
        tab = self._tab()
        self.assertEqual(tab.qr_module.iconSize(), QSize(16, 16))
        self.assertEqual(tab.qr_eye.iconSize(), QSize(16, 16))
        self.assertLessEqual(tab.qr_module.view().sizeHintForRow(0), 20)
        self.assertLessEqual(tab.qr_eye.view().sizeHintForRow(0), 20)

    def test_13_grid_module_shape_renders_lattice(self):
        opts = qrcode_gen.QRGenerateOptions(pixel_size=480)
        text = "https://caroltech.cn/styles/grid"
        square = qrcode_gen.render_qr_image(
            text, opts, qrcode_gen.QRCodeStyle(module_shape="square")
        ).convert("L")
        grid = qrcode_gen.render_qr_image(
            text, opts, qrcode_gen.QRCodeStyle(module_shape="grid")
        ).convert("L")
        sq_dark = sum(1 for v in square.tobytes() if v < 128) / (480 * 480)
        gr_dark = sum(1 for v in grid.tobytes() if v < 128) / (480 * 480)
        self.assertGreater(sq_dark, 0.2)
        self.assertLess(gr_dark, sq_dark * 0.85)
        self.assertNotEqual(square.tobytes(), grid.tobytes())

    def test_09_all_eye_shape_selections_and_presets_apply(self):
        from qcore_watermark.qrcode_gen import EYE_STYLE_PRESETS, QR_STYLE_PRESETS

        tab = self._tab()
        tab.kind_combo.setCurrentIndex(tab.kind_combo.findData("qrcode"))
        tab.content_edit.setPlainText("EYE-SHAPE-APPLY-2026")

        # 逐一在下拉框选择 13 种码眼形状，确认外框/内点真正应用到生成样式，
        # 而不是因隐藏兼容下拉框缺少 circle / rounded 等真实形状键而静默保持旧值。
        for key, label, frame, ball in EYE_STYLE_PRESETS:
            idx = tab.qr_eye.findData(key)
            self.assertGreaterEqual(idx, 0, key)
            tab.qr_eye.setCurrentIndex(idx)
            self.qt_app.processEvents()
            st = tab._qr_style()
            self.assertEqual((st.eye_frame_shape, st.eye_ball_shape), (frame, ball), label)
            self.assertEqual(tab.qr_frame.currentData(), frame, label)
            self.assertEqual(tab.qr_ball.currentData(), ball, label)
            self.assertEqual(tab.qr_eye.currentData(), key, label)

        # 内置风格预设的码眼外框/内点同样应完整写入（如 ocean/forest/violet 使用 circle、diamond 等）。
        for key in ("rounded", "ocean", "sunset", "forest", "violet", "bars", "midnight"):
            preset = QR_STYLE_PRESETS[key]
            tab._apply_preset(key)
            self.qt_app.processEvents()
            st = tab._qr_style()
            self.assertEqual((st.eye_frame_shape, st.eye_ball_shape),
                             (preset.eye_frame_shape, preset.eye_ball_shape), key)
            self.assertEqual(tab.qr_frame.currentData(), preset.eye_frame_shape, key)
            self.assertEqual(tab.qr_ball.currentData(), preset.eye_ball_shape, key)

    def test_03_error_state_save_and_copy_code(self):
        from unittest import mock
        from qcore_watermark.gui.common import copy_to_clipboard

        tab = self._tab()
        tab.kind_combo.setCurrentIndex(tab.kind_combo.findData("qrcode"))
        tab.content_edit.setPlainText("")
        tab.generate_preview()
        self.assertEqual(tab.result.status_label.text(), "等待输入")
        self.assertFalse(tab.save_btn.isEnabled())
        self.assertTrue(tab.error_label.text())

        tab.content_edit.setPlainText("SAVE-ME-2026")
        tab.generate_preview()
        self.assertEqual(tab.result.status_label.text(), "生成成功")
        out = self.tmp_path / "saved_code.png"
        with mock.patch("qcore_watermark.gui.tab_codegen.QFileDialog.getSaveFileName",
                        return_value=(str(out), "PNG 图片 (*.png)")):
            tab._save_image()
        self.assertTrue(out.is_file())
        with Image.open(out) as saved_img:
            self.assertEqual(saved_img.size, tab._last_image.size)

        with mock.patch("qcore_watermark.gui.tab_codegen.copy_to_clipboard") as cp:
            tab._copy_python_code()
        self.assertTrue(cp.called)
        code = tab._python_code()
        self.assertIn("render_qr_image", code)
        self.assertIn("SAVE-ME-2026", code)

    def test_04_responsive_layout_no_overflow_all_kinds(self):
        from PySide6.QtWidgets import QScrollArea

        app = self.app
        app.show()
        app.resize(1360, 900)
        tab = self._tab()

        def assert_no_overflow(label: str):
            self.qt_app.processEvents()
            for area in tab.findChildren(QScrollArea):
                if not area.isVisible() or area.widget() is None:
                    continue
                self.assertLessEqual(area.widget().width(), area.viewport().width() + 1,
                                     f"codegen {label} 出现横向溢出")

        app.resize(1120, 720)
        for idx in range(tab.kind_combo.count()):
            tab.kind_combo.setCurrentIndex(idx)
            tab.generate_preview()
            assert_no_overflow(str(tab.kind_combo.currentData()))
            if tab.kind_combo.currentData() == "qrcode":
                for pidx in range(tab.qr_preset.count()):
                    tab.qr_preset.setCurrentIndex(pidx)
                    tab.generate_preview()
                    assert_no_overflow("qr " + tab.qr_preset.currentText())
        app.resize(1360, 860)
        self.qt_app.processEvents()
        tab.kind_combo.setCurrentIndex(tab.kind_combo.findData("qrcode"))
        tab.qr_preset.setCurrentIndex(tab.qr_preset.findData("classic"))
        tab.generate_preview()
        app._select_tab("generate")

    def test_05_preview_stays_visible_on_right_while_editing(self):
        from PySide6.QtCore import QPoint, Qt

        app = self.app
        app.show()
        app.resize(1360, 900)
        tab = self._tab()
        self.qt_app.processEvents()
        self.assertEqual(tab.splitter.orientation(), Qt.Orientation.Horizontal)
        editor_x = tab.base_card.mapTo(tab, QPoint(0, 0)).x()
        preview_x = tab.preview_card.mapTo(tab, QPoint(0, 0)).x()
        self.assertGreater(preview_x, editor_x + 200)
        preview_y = tab.preview_card.mapTo(tab, QPoint(0, 0)).y()
        self.assertTrue(tab.preview_card.isVisible())
        # 左侧参数区滚动时，右侧预览位置保持不变，便于边改参数边看结果
        bar = tab.left_scroll.verticalScrollBar()
        bar.setValue(bar.maximum())
        self.qt_app.processEvents()
        self.assertEqual(tab.preview_card.mapTo(tab, QPoint(0, 0)).y(), preview_y)
        self.assertTrue(tab.preview_card.isVisible())


if __name__ == "__main__":
    unittest.main()