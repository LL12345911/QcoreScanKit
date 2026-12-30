# -*- coding: utf-8 -*-
"""阶段C 高光余量软拐点（highlight_headroom，默认关闭）回归。"""
import unittest

import numpy as np
from PIL import Image

from qcore_watermark import blind, watermark
from qcore_watermark.errors import BlindWatermarkOptions, WatermarkOptions

PAYLOAD = "Qcore-P8-高光余量-提亮"


def _bright_image(width=600, height=600):
    yy, xx = np.mgrid[0:height, 0:width]
    base = np.clip(150.0 + 0.35 * xx + 0.15 * yy, 0, 255)
    rgb = np.stack([base, np.clip(base - 10.0, 0, 255), np.clip(base - 20.0, 0, 255)], axis=-1)
    return Image.fromarray(rgb.astype(np.uint8)).convert("RGBA")


def _brighten(img, factor=1.2):
    a = np.asarray(img.convert("RGB"), dtype=np.float64) * factor
    return Image.fromarray(np.clip(np.rint(a), 0, 255).astype(np.uint8)).convert("RGBA")


class HighlightHeadroomTests(unittest.TestCase):
    def test_default_off(self):
        self.assertFalse(BlindWatermarkOptions().highlight_headroom)
        self.assertFalse(WatermarkOptions().highlight_headroom)

    def test_highlight_survives_brighten_attack(self):
        src = _bright_image()
        opts = BlindWatermarkOptions(visibility_optimized=True, frame_ecc=True, highlight_headroom=True)
        carrier = blind.embed_image(src, PAYLOAD, opts)
        clean = blind.extract(carrier)
        self.assertIsNotNone(clean)
        self.assertEqual(clean.payload_data, PAYLOAD.encode("utf-8"))
        attacked = _brighten(carrier, 1.2)
        result = blind.extract(attacked)
        self.assertIsNotNone(result, "开启高光余量后 +20% 提亮攻击应可提取")
        self.assertEqual(result.payload_data, PAYLOAD.encode("utf-8"))
        # 高光余量确实改变了载体（>200 的高光被压缩到约 205.5）
        self.assertFalse(np.array_equal(np.asarray(src.convert("RGB")), np.asarray(carrier.convert("RGB"))))
        self.assertLessEqual(int(np.max(np.asarray(carrier.convert("RGB")))), 230)

    def test_watermark_blind_path_passes_highlight(self):
        img = watermark.create_carrier_image(
            PAYLOAD, 600, 600,
            WatermarkOptions(algorithm=1, frame_ecc=True, highlight_headroom=True))
        result = watermark.extract(img)
        self.assertIsNotNone(result)
        self.assertEqual(result.text, PAYLOAD)


if __name__ == "__main__":
    unittest.main()