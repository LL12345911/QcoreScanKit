# -*- coding: utf-8 -*-
"""P11 提取端增强：结果缓存、几何恢复兜底（小角度旋转 + 裁剪自动）、自适应阈值候选。"""
import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

import numpy as np

from qcore_watermark import attack, blind, cli, watermark
from qcore_watermark.errors import WatermarkOptions

PAYLOAD = "Qcore-P11-旋转-1deg"


class ExtractEnhancementsTests(unittest.TestCase):
    def setUp(self):
        watermark.clear_extract_cache()

    def test_result_cache_skips_repeat_work(self):
        carrier = watermark.create_carrier_image(PAYLOAD, 600, 600)
        with mock.patch.object(watermark, "_extract_with_context",
                               wraps=watermark._extract_with_context) as spy:
            first = watermark.extract(carrier)
            second = watermark.extract(carrier)
            self.assertEqual(spy.call_count, 1, "相同像素与开关应命中结果缓存")
            self.assertEqual(first.text, PAYLOAD)
            self.assertEqual(second.text, PAYLOAD)
            third = watermark.extract(carrier, use_cache=False)
            self.assertEqual(spy.call_count, 2)
            self.assertEqual(third.text, PAYLOAD)
            # 带进度回调时不走缓存（进度语义优先）
            watermark.extract(carrier, progress=lambda *_: None)
            self.assertEqual(spy.call_count, 3)
        watermark.clear_extract_cache()
        with mock.patch.object(watermark, "_extract_with_context",
                               wraps=watermark._extract_with_context) as spy:
            watermark.extract(carrier)
            self.assertEqual(spy.call_count, 1)

    def test_geometry_search_recovers_small_angle_rotation(self):
        carrier = watermark.create_carrier_image(PAYLOAD, 600, 600,
                                                 WatermarkOptions(algorithm=0))
        rotated = attack.rotate(carrier, 1.0)
        self.assertIsNone(watermark.extract(rotated), "常规回退链预期无法恢复 1° 旋转")
        recovered = watermark.extract(rotated, geometry_search=True, geometry_timeout=10.0)
        self.assertIsNotNone(recovered, "几何搜索应恢复 1° 小角度旋转的 DCT 水印")
        self.assertEqual(recovered.text, PAYLOAD)

    def test_adaptive_margin_thresholds_bimodal(self):
        rng = np.random.default_rng(7)
        averages = np.concatenate([rng.normal(0.30, 0.02, 300), rng.normal(0.70, 0.02, 300)])
        candidates = blind.adaptive_margin_thresholds(averages)
        self.assertTrue(candidates)
        self.assertTrue(all(0.05 < t < 0.95 for t in candidates))
        # Otsu 分界应落在两簇之间（低簇约 0.30，高簇约 0.70）
        self.assertGreater(candidates[0], 0.33)
        self.assertLess(candidates[0], 0.67)
        self.assertEqual(blind.adaptive_margin_thresholds(np.zeros(0)), [])

    def test_cli_extract_accepts_geometry_flags(self):
        carrier = watermark.create_carrier_image(PAYLOAD, 600, 600)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "carrier.png"
            carrier.save(path)
            buf = io.StringIO()
            with redirect_stdout(buf):
                code = cli.main(["extract", str(path), "--json", "--geometry-search",
                                 "--geometry-timeout", "1"])
            self.assertEqual(code, 0)
            data = json.loads(buf.getvalue())
            self.assertTrue(data["success"])
            self.assertEqual(data["result"]["text"], PAYLOAD)


if __name__ == "__main__":
    unittest.main()