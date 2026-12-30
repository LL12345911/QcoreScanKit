# -*- coding: utf-8 -*-
"""P4 提取端附加回退回归：亮度增益补偿与整体缩放恢复（不改嵌入位流）。

与 iOS 端 QCBlindWatermarkTests.testGainAndScaleRecoveryFallback 对应。
"""
import unittest

import numpy as np
from PIL import Image

from qcore_watermark import blind, watermark
from qcore_watermark.errors import BlindWatermarkOptions

PAYLOAD = "gain-scale-recovery-2026"


def _carrier(width: int = 600, height: int = 600) -> Image.Image:
    """固定种子渐变+噪声样本，嵌入上传链路默认选项（visibility_optimized=True）。"""
    rng = np.random.default_rng(7)
    yy, xx = np.mgrid[0:height, 0:width]
    base = 60.0 + 120.0 * (xx / max(width - 1, 1)) + 40.0 * (yy / max(height - 1, 1))
    noise = rng.normal(0.0, 6.0, (height, width))
    gray = np.clip(base + noise, 0, 255).astype(np.uint8)
    rgb = np.stack([gray, np.clip(gray.astype(int) + 8, 0, 255).astype(np.uint8),
                    np.clip(gray.astype(int) - 6, 0, 255).astype(np.uint8)], axis=-1)
    img = Image.fromarray(rgb, mode="RGB").convert("RGBA")
    opts = BlindWatermarkOptions(visibility_optimized=True)
    return blind.embed_image(img, PAYLOAD, opts)


class AttackRobustnessTests(unittest.TestCase):
    def test_clean_extract_unchanged(self):
        carrier = _carrier()
        result = watermark.extract(carrier)
        self.assertIsNotNone(result)
        self.assertEqual(result.text, PAYLOAD)

    def test_brightness_gain_recovery(self):
        carrier = _carrier()
        arr = np.asarray(carrier.convert("RGB"), dtype=np.float64) * 0.8
        attacked = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8)).convert("RGBA")
        result = watermark.extract(attacked, error_on_failure=False)
        self.assertIsNotNone(result, "亮度 ×0.8 应经增益补偿候选恢复")
        self.assertEqual(result.text, PAYLOAD)

    def test_scale_up_recovery(self):
        carrier = _carrier()
        w, h = carrier.size
        attacked = carrier.resize((round(w * 1.25), round(h * 1.25)), Image.BILINEAR).convert("RGBA")
        result = watermark.extract(attacked, error_on_failure=False)
        self.assertIsNotNone(result, "1.25x 缩放应经缩放恢复搜索命中")
        self.assertEqual(result.text, PAYLOAD)


if __name__ == "__main__":
    unittest.main()