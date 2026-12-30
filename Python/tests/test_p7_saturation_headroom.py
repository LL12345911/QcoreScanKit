# -*- coding: utf-8 -*-
"""阶段B/C：饱和块余量压缩（saturation_headroom，默认关闭）回归。"""
import io
import unittest

import numpy as np
from PIL import Image

from qcore_watermark import blind, watermark
from qcore_watermark.errors import BlindWatermarkOptions, WatermarkOptions

PAYLOAD = "Qcore-P7-饱和余量-棋盘格"


def _checkerboard(width=600, height=600, cell=16):
    yy, xx = np.mgrid[0:height, 0:width]
    board = (((yy // cell) + (xx // cell)) % 2 * 255).astype(np.uint8)
    return Image.fromarray(np.stack([board] * 3, axis=-1))


def _jpeg(img, quality):
    buf = io.BytesIO()
    img.convert("RGB").save(buf, format="JPEG", quality=quality)
    buf.seek(0)
    return Image.open(buf).convert("RGBA")


class SaturationHeadroomTests(unittest.TestCase):
    def test_default_off(self):
        self.assertFalse(BlindWatermarkOptions().saturation_headroom)
        self.assertFalse(WatermarkOptions().saturation_headroom)

    def test_checkerboard_survives_jpeg_with_headroom(self):
        checker = _checkerboard()
        opts = BlindWatermarkOptions(visibility_optimized=True, frame_ecc=True, saturation_headroom=True)
        carrier = blind.embed_image(checker, PAYLOAD, opts)
        # 默认强度 + 余量压缩：饱和棋盘格像素被向 128 收缩（明显可测）
        self.assertFalse(np.array_equal(np.asarray(checker.convert("RGB")), np.asarray(carrier.convert("RGB"))))
        clean = blind.extract(carrier)
        self.assertIsNotNone(clean)
        self.assertEqual(clean.payload_data, PAYLOAD.encode("utf-8"))
        # 关键收益：对齐 DCT 边界的 16 像素棋盘格在 JPEG q70/q90 重编码后仍可提取
        for quality in (90, 70):
            attacked = _jpeg(carrier, quality)
            result = blind.extract(attacked)
            self.assertIsNotNone(result, f"棋盘格 JPEG q{quality} 重编码后提取失败")
            self.assertEqual(result.payload_data, PAYLOAD.encode("utf-8"))

    def test_watermark_blind_path_passes_headroom(self):
        img = watermark.create_carrier_image(
            PAYLOAD, 600, 600, WatermarkOptions(algorithm=1, frame_ecc=True, saturation_headroom=True))
        result = watermark.extract(img)
        self.assertIsNotNone(result)
        self.assertEqual(result.text, PAYLOAD)


if __name__ == "__main__":
    unittest.main()