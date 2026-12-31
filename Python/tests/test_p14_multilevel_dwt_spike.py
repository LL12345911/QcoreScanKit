"""P3 spike：多级 Haar DWT 档位（multilevel_dwt.py）基础回归测试。"""

import unittest

import numpy as np
from PIL import Image, ImageDraw

from qcore_watermark import multilevel_dwt
from qcore_watermark.errors import BlindWatermarkOptions


def _textured(size: int = 800, seed: int = 3) -> Image.Image:
    rng = np.random.default_rng(seed)
    yy, xx = np.mgrid[0:size, 0:size].astype(np.float64)
    r = 110 + 70 * np.sin(xx / 37.0) * np.cos(yy / 53.0)
    g = 120 + 60 * np.cos(xx / 29.0 + yy / 41.0)
    b = 125 + 55 * np.sin((xx + yy) / 31.0)
    rgb = np.stack([r, g, b], axis=-1) + rng.normal(0, 8, (size, size, 3))
    img = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8), "RGB")
    draw = ImageDraw.Draw(img)
    for i in range(24):
        x = int(rng.integers(0, size - 60))
        y = int(rng.integers(0, size - 60))
        w = int(rng.integers(20, 80))
        h = int(rng.integers(20, 80))
        color = tuple(int(c) for c in rng.integers(30, 230, 3))
        if i % 2 == 0:
            draw.rectangle([x, y, x + w, y + h], fill=color)
        else:
            draw.ellipse([x, y, x + w, y + h], fill=color)
    return img


class P14MultilevelDwtSpikeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.payload = "ML-DWT-SPIKE-2026"
        cls.image = _textured(800)

    def test_roundtrip_levels_with_cross_level_isolation(self):
        opts = BlindWatermarkOptions(d1=36.0, d2=20.0, visibility_optimized=True)
        for level in (1, 2, 3):
            embedded = multilevel_dwt.embed_image(self.image, self.payload, level=level, opts=opts)
            result = multilevel_dwt.extract(embedded, level=level, opts=opts)
            self.assertIsNotNone(result)
            self.assertEqual(result.text, self.payload)
            for other in (1, 2, 3):
                if other == level:
                    continue
                cross = multilevel_dwt.extract(embedded, level=other, opts=opts)
                self.assertIsNone(cross)

    def test_invalid_level_raises(self):
        with self.assertRaises(Exception):
            multilevel_dwt.embed_image(self.image, self.payload, level=4)
        with self.assertRaises(Exception):
            multilevel_dwt.extract(self.image, level=0)

    def test_small_image_capacity_error(self):
        small = _textured(128)
        with self.assertRaises(Exception):
            multilevel_dwt.embed_image(small, self.payload, level=2)

    def test_capacity_blocks(self):
        self.assertEqual(multilevel_dwt.capacity_blocks(800, 800, 1), 10000)
        self.assertEqual(multilevel_dwt.capacity_blocks(800, 800, 2), 2500)
        self.assertEqual(multilevel_dwt.capacity_blocks(800, 800, 3), 625)


if __name__ == "__main__":
    unittest.main()
