"""P2：逐通道自适应解码候选（channel_adaptive 开关）回归测试。"""

import unittest

import numpy as np
from PIL import Image, ImageDraw

from qcore_watermark import blind, watermark
from qcore_watermark.errors import BlindWatermarkOptions, WatermarkOptions


def _textured(size: int = 320, seed: int = 3) -> Image.Image:
    rng = np.random.default_rng(seed)
    yy, xx = np.mgrid[0:size, 0:size].astype(np.float64)
    r = 120 + 40 * np.sin(xx / (size / 16.0)) * np.cos(yy / (size / 11.0))
    g = 122 + 35 * np.cos(xx / (size / 21.0) + yy / (size / 15.0))
    b = 124 + 32 * np.sin((xx + yy) / (size / 19.0))
    rgb = np.stack([r, g, b], axis=-1) + rng.normal(0, 5, (size, size, 3))
    img = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8), "RGB")
    draw = ImageDraw.Draw(img)
    for i in range(18):
        x = int(rng.integers(0, size - 30))
        y = int(rng.integers(0, size - 30))
        w = int(rng.integers(10, max(11, size // 8)))
        h = int(rng.integers(10, max(11, size // 8)))
        color = tuple(int(c) for c in rng.integers(60, 200, 3))
        if i % 2 == 0:
            draw.rectangle([x, y, x + w, y + h], fill=color)
        else:
            draw.ellipse([x, y, x + w, y + h], fill=color)
    return img


def _corrupt_y_u(img: Image.Image, seed: int = 1) -> Image.Image:
    """破坏亮度 Y 与色度 U，仅保留 V 通道干净（模拟复合通道攻击）。"""
    arr = np.asarray(img.convert("RGBA"), dtype=np.float64)[:, :, :3]
    r, g, b = arr[..., 0], arr[..., 1], arr[..., 2]
    u = -0.168736 * r - 0.331264 * g + 0.5 * b + 128.0
    v = 0.5 * r - 0.418688 * g - 0.081312 * b + 128.0
    rng = np.random.default_rng(seed)
    y_bad = rng.uniform(30.0, 225.0, r.shape)
    u_bad = rng.uniform(30.0, 225.0, u.shape)
    r_out = y_bad + 1.402 * (v - 128.0)
    g_out = y_bad - 0.344136 * (u_bad - 128.0) - 0.714136 * (v - 128.0)
    b_out = y_bad + 1.772 * (u_bad - 128.0)
    rgb = np.clip(np.stack([r_out, g_out, b_out], axis=-1), 0, 255).astype(np.uint8)
    return Image.fromarray(rgb, "RGB").convert("RGBA")


class P14ChannelAdaptiveDecodeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.payload = "P2-ADAPT-2026"
        cls.carrier = watermark.embed_image(_textured(320), cls.payload,
                                            WatermarkOptions(algorithm=1))
        cls.corrupted = _corrupt_y_u(cls.carrier, seed=1)

    def test_adaptive_recovers_when_old_chain_fails(self):
        self.assertIsNone(blind.extract(self.corrupted))
        result = blind.extract(self.corrupted, channel_adaptive=True)
        self.assertIsNotNone(result)
        self.assertEqual(result.text, self.payload)
        wrapped = watermark.extract(self.corrupted, channel_adaptive=True, use_cache=False)
        self.assertIsNotNone(wrapped)
        self.assertEqual(wrapped.text, self.payload)

    def test_flag_on_keeps_old_success_result_unchanged(self):
        baseline = blind.extract(self.carrier)
        adaptive = blind.extract(self.carrier, channel_adaptive=True)
        self.assertIsNotNone(baseline)
        self.assertIsNotNone(adaptive)
        self.assertEqual(adaptive.text, baseline.text)
        self.assertEqual(adaptive.confidence, baseline.confidence)
        self.assertEqual(adaptive.frame_bits, baseline.frame_bits)
        self.assertEqual(adaptive.block_count, baseline.block_count)
        self.assertEqual(adaptive.payload_data, baseline.payload_data)

    def test_luma_only_skips_adaptive_candidate(self):
        opts = BlindWatermarkOptions(luma_only=True)
        self.assertIsNone(blind.extract(self.corrupted, opts, channel_adaptive=True))


if __name__ == "__main__":
    unittest.main()
