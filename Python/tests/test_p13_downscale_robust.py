# -*- coding: utf-8 -*-
"""P13：downscale_robust 下采样鲁棒嵌入（默认关闭，双端同步新开关）。"""
import unittest

import numpy as np
from PIL import Image

from qcore_watermark import _numeric, blind, watermark
from qcore_watermark.errors import BlindWatermarkOptions, QCWatermarkError, WatermarkOptions

PAYLOAD = "Qcore-P13-下采样鲁棒"


def _checker16(size=600):
    arr = np.zeros((size, size, 3), dtype=np.uint8)
    yy, xx = np.mgrid[0:size, 0:size]
    mask = (((xx // 16) + (yy // 16)) % 2 == 0)
    arr[mask] = 255
    rgba = np.dstack([arr, np.full((size, size, 1), 255, dtype=np.uint8)])
    return Image.fromarray(rgba, mode="RGBA")


def _photo_like(size=600):
    yy, xx = np.mgrid[0:size, 0:size].astype(np.float64)
    rng = np.random.default_rng(20261230)
    r = 180 - 90 * (xx / size) + rng.normal(0, 10, (size, size))
    g = 120 + 80 * (yy / size) + rng.normal(0, 10, (size, size))
    b = 90 + 0.35 * xx + 0.15 * yy + rng.normal(0, 10, (size, size))
    rgb = np.clip(np.stack([r, g, b], axis=-1), 0, 255).astype(np.uint8)
    rgba = np.dstack([rgb, np.full((size, size, 1), 255, dtype=np.uint8)])
    return Image.fromarray(rgba, mode="RGBA")


class DownscaleRobustTests(unittest.TestCase):
    def setUp(self):
        watermark.clear_extract_cache()

    def test_default_off_bitstream_unchanged(self):
        img = _checker16(256)
        payload = "Qcore-P13-off"
        old = blind.embed_image(img, payload, BlindWatermarkOptions(visibility_optimized=True))
        new = blind.embed_image(img, payload, BlindWatermarkOptions(visibility_optimized=True,
                                                                    downscale_robust=False))
        self.assertEqual(np.asarray(old).tobytes(), np.asarray(new).tobytes())
        switched = blind.embed_image(img, payload, BlindWatermarkOptions(visibility_optimized=True,
                                                                         downscale_robust=True))
        self.assertNotEqual(np.asarray(old).tobytes(), np.asarray(switched).tobytes())

    def test_c_and_fallback_pixel_helpers_equal(self):
        for shape in ((300, 300), (301, 299)):
            rgba = np.asarray(_photo_like(max(shape)), dtype=np.uint8)[:shape[0], :shape[1]]
            base, extreme = blind._prepare_downscale_base(rgba)
            base_f, extreme_f = blind._prepare_downscale_base_fallback(rgba)
            self.assertTrue(np.array_equal(base, base_f))
            self.assertAlmostEqual(extreme, extreme_f, places=12)
            hb = blind._half_box(base)
            hb_f = blind._half_box_fallback(base)
            self.assertTrue(np.array_equal(hb, hb_f))
            if _numeric.has_c_numeric_kernel():
                rng = np.random.default_rng(7)
                embedded = rng.integers(0, 256, hb.shape, dtype=np.uint8)
                for amp in (1.0, 1.7):
                    composed = blind._compose_downscale_robust(base, hb, embedded, amp)
                    delta = (embedded.astype(np.float64) - hb.astype(np.float64)) * amp
                    up = blind._bilinear2_fallback(delta)
                    pad = np.zeros(rgba.shape, dtype=np.float64)
                    pad[:up.shape[0], :up.shape[1], :] = up
                    expected = np.floor(np.clip(base.astype(np.float64) + pad, 0, 255) + 0.5).astype(np.uint8)
                    self.assertTrue(np.array_equal(composed, expected), f"{shape} amp={amp}")

    def test_too_small_half_resolution_rejected(self):
        img = _checker16(192)
        with self.assertRaises(QCWatermarkError):
            blind.embed_image(img, PAYLOAD,
                              BlindWatermarkOptions(visibility_optimized=True, frame_ecc=True,
                                                    downscale_robust=True))

    def test_half_downscale_attacks_and_unattacked(self):
        opts = BlindWatermarkOptions(visibility_optimized=True, frame_ecc=True, downscale_robust=True)
        for name, img in (("checker16", _checker16()), ("photo_like", _photo_like())):
            embedded = blind.embed_image(img, PAYLOAD, opts)
            # 未攻击整图：watermark 提取端自动追加 0.5× 盒式候选
            res = watermark.extract(embedded)
            self.assertIsNotNone(res, f"{name} 未攻击整图应可提取")
            self.assertEqual(res.text, PAYLOAD)
            for resample in (Image.Resampling.BILINEAR, Image.Resampling.LANCZOS,
                             Image.Resampling.BICUBIC):
                attacked = embedded.resize((300, 300), resample)
                res = blind.extract(attacked)
                self.assertIsNotNone(res, f"{name} {resample} 0.5× 下采样应可提取")
                self.assertEqual(res.payload_data, PAYLOAD.encode("utf-8"))
                watermark.clear_extract_cache()
                wm_res = watermark.extract(attacked)
                self.assertIsNotNone(wm_res, f"{name} {resample} watermark 链路应可提取")
                self.assertEqual(wm_res.text, PAYLOAD)

    def test_watermark_option_mapping(self):
        opts = WatermarkOptions(algorithm=1, frame_ecc=True, downscale_robust=True)
        carrier = watermark.create_carrier_image(PAYLOAD, 600, 600, opts)
        attacked = carrier.resize((300, 300), Image.Resampling.BILINEAR)
        res = watermark.extract(attacked)
        self.assertIsNotNone(res)
        self.assertEqual(res.text, PAYLOAD)


if __name__ == "__main__":
    unittest.main()
