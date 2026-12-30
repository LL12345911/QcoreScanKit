# -*- coding: utf-8 -*-
"""P5 嵌入画质开关回归（默认 off；开启态可提取、双端 parity 另行固化）。

与 iOS QCWatermarkTests.testP5DCTAdaptiveStrength / QCBlindWatermarkTests.testP5TextureVisibility 对应。
"""
import unittest

import numpy as np
from PIL import Image

from qcore_watermark import blind, watermark
from qcore_watermark.errors import BlindWatermarkOptions, WatermarkOptions

PAYLOAD = "p5-quality-switch-2026"


def _texture_image(width: int = 600, height: int = 600) -> Image.Image:
    rng = np.random.default_rng(19)
    yy, xx = np.mgrid[0:height, 0:width]
    base = 90.0 + 60.0 * np.sin(xx / 7.0) * np.cos(yy / 9.0)
    noise = rng.normal(0.0, 10.0, (height, width))
    gray = np.clip(base + noise, 0, 255).astype(np.uint8)
    return Image.fromarray(np.stack([gray] * 3, axis=-1), mode="RGB").convert("RGBA")


class P5QualitySwitchTests(unittest.TestCase):
    def test_dct_adaptive_on_changes_pixels_and_extracts(self):
        src = _texture_image()
        off = watermark.embed_image(src, PAYLOAD, WatermarkOptions())
        on = watermark.embed_image(src, PAYLOAD, WatermarkOptions(adaptive_strength=True))
        self.assertFalse(np.array_equal(np.asarray(off), np.asarray(on)),
                         "纹理样本上自适应强度应改变嵌入幅度")
        for img in (off, on):
            result = watermark.extract(img)
            self.assertIsNotNone(result)
            self.assertEqual(result.text, PAYLOAD)
        # 有损重编码后仍可提取
        import io
        buf = io.BytesIO()
        on.convert("RGB").save(buf, format="JPEG", quality=70)
        buf.seek(0)
        result = watermark.extract(Image.open(buf).convert("RGBA"), error_on_failure=False)
        self.assertIsNotNone(result)
        self.assertEqual(result.text, PAYLOAD)

    def test_texture_visibility_on_extracts_and_improves_psnr(self):
        src = _texture_image()
        off = blind.embed_image(src, PAYLOAD, BlindWatermarkOptions(visibility_optimized=True))
        on = blind.embed_image(src, PAYLOAD, BlindWatermarkOptions(visibility_optimized=True,
                                                                   texture_visibility=True))
        for img in (off, on):
            result = blind.extract(img)
            self.assertIsNotNone(result)
            self.assertEqual(result.payload_data, PAYLOAD.encode("utf-8"))

        def mse(a, b):
            d = np.asarray(a, dtype=np.float64) - np.asarray(b, dtype=np.float64)
            return float(np.mean(d * d))

        self.assertLess(mse(src, on), mse(src, off), "纹理可见性优化应降低载体失真")

    def test_switches_default_off(self):
        self.assertFalse(WatermarkOptions().adaptive_strength)
        self.assertFalse(WatermarkOptions().texture_visibility)
        self.assertFalse(BlindWatermarkOptions().texture_visibility)


if __name__ == "__main__":
    unittest.main()