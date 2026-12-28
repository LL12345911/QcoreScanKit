"""无原图缩放 + 旋转联合搜索恢复测试。

覆盖：纯缩放、带填充角的小角度旋转、旋转 + 缩放联合、放大攻击、90° 整转 + 缩放、
填充角估计对普通图片不误判、无水印图在超时内返回错误码 7，以及自动旋转恢复对短载荷固定帧的兼容。
"""

from __future__ import annotations

import json
import time
import unittest
from pathlib import Path

import numpy as np
from PIL import Image

from qcore_watermark import QCWatermarkError, recovery, watermark

GOLDEN_DIR = Path(__file__).resolve().parents[2] / "TestImages" / "Watermark" / "Golden"
GOLDEN_JSON = GOLDEN_DIR / "golden.json"
PHOTO = Path(__file__).resolve().parents[2] / "TestImages" / "Watermark" / "Photos" / "00694C99-BC39-4E3E-8068-12E415B4861A.jpeg"


class GeometryRecoveryTests(unittest.TestCase):
    payload = "geo-recovery-test"

    @classmethod
    def setUpClass(cls) -> None:
        cls.source = Image.open(PHOTO).convert("RGBA").resize((768, 1024))
        cls.watermarked = watermark.embed_image(cls.source, cls.payload, watermark.WatermarkOptions(algorithm=1))

    def _extract(self, image: Image.Image, timeout: float = 20.0):
        return recovery.extract_geo_auto_with_timeout(image, timeout)

    def test_downscale_attack_is_recovered(self):
        attacked = self.watermarked.resize((576, 768), Image.BILINEAR)
        result = self._extract(attacked)
        self.assertEqual(result.text, self.payload)
        estimate = recovery.estimate_geometry_auto(attacked, 20.0)
        self.assertEqual(estimate.rotation_degrees, 0.0)
        self.assertEqual(estimate.quarter_turns, 0)
        self.assertLessEqual(abs(estimate.width - 768), 1)

    def test_small_rotation_with_fill_corners_is_recovered(self):
        attacked = self.watermarked.rotate(2.0, resample=Image.BILINEAR)
        self.assertAlmostEqual(recovery.estimate_rotation_from_border(np.asarray(attacked)), 2.0, delta=0.15)
        result = self._extract(attacked)
        self.assertEqual(result.text, self.payload)
        estimate = recovery.estimate_geometry_auto(attacked, 20.0)
        self.assertAlmostEqual(estimate.rotation_degrees, 2.0, delta=0.15)

    def test_rotation_only_on_synthetic_carrier_is_recovered(self):
        """与 iOS 用例对齐：无照片纹理的合成载体仅旋转 2°（原尺寸），真值得分低于放大候选时仍能命中。"""
        yy, xx = np.mgrid[0:600, 0:600]
        base = 90 + 0.12 * xx + 0.08 * yy
        channels = [base + 30 * np.sin(xx / 37.0), base + 30 * np.sin(yy / 53.0 + 1.0), base + 30 * np.sin((xx + yy) / 71.0 + 2.0)]
        carrier = Image.fromarray(np.clip(np.stack(channels, -1), 0, 255).astype(np.uint8), "RGB").convert("RGBA")
        watermarked = watermark.embed_image(carrier, "geo-synthetic", watermark.WatermarkOptions(algorithm=1))
        attacked = watermarked.rotate(2.0, resample=Image.BILINEAR)
        estimate = recovery.estimate_geometry_auto(attacked, 20.0)
        self.assertEqual(estimate.quarter_turns, 0)
        self.assertLessEqual(abs(estimate.width - 600), 1)
        self.assertAlmostEqual(estimate.rotation_degrees, 2.0, delta=0.3)
        self.assertEqual(recovery.apply_geometry(attacked, estimate) is not None, True)
        result = self._extract(attacked)
        self.assertEqual(result.text, "geo-synthetic")

    def test_rotation_and_downscale_combined_is_recovered(self):
        attacked = self.watermarked.rotate(2.0, resample=Image.BILINEAR).resize((576, 768), Image.BILINEAR)
        self.assertEqual(self._extract(attacked).text, self.payload)

    def test_upscale_attack_is_recovered(self):
        # 放大 1.5 倍后的图需要缩小还原；放大整数倍的候选也会得高分，必须选最小宽度。
        attacked = self.watermarked.resize((1152, 1536), Image.BILINEAR)
        estimate = recovery.estimate_geometry_auto(attacked, 20.0)
        self.assertLessEqual(abs(estimate.width - 768), 1)
        self.assertEqual(self._extract(attacked).text, self.payload)

    def test_quarter_turn_with_downscale_is_recovered(self):
        attacked = self.watermarked.transpose(Image.ROTATE_90).resize((819, 614), Image.BILINEAR)
        result = self._extract(attacked, 30.0)
        self.assertEqual(result.text, self.payload)

    def test_plain_images_are_not_mistaken_for_rotation(self):
        self.assertIsNone(recovery.estimate_rotation_from_border(np.asarray(self.source)))
        self.assertIsNone(recovery.estimate_rotation_from_border(np.asarray(self.watermarked)))

    def test_image_without_watermark_reports_timeout(self):
        started = time.perf_counter()
        with self.assertRaises(QCWatermarkError) as context:
            self._extract(self.source.resize((576, 768), Image.BILINEAR), timeout=3.0)
        self.assertEqual(context.exception.code, 7)
        self.assertLess(time.perf_counter() - started, 8.0, "无水印图必须在超时附近返回，不能无限搜索")

    def test_apply_geometry_matches_search_candidate(self):
        attacked = self.watermarked.resize((576, 768), Image.BILINEAR)
        estimate = recovery.estimate_geometry_auto(attacked, 20.0)
        restored = recovery.apply_geometry(attacked, estimate)
        self.assertEqual(restored.size, (estimate.width, estimate.height))
        self.assertEqual(watermark.extract(restored).text, self.payload)

    def test_rotation_auto_recovers_short_payload_fixed_frame(self):
        # 短载荷只有 256/512 固定帧：自动旋转恢复必须先按固定帧解码，不能只依赖核心帧。
        attacked = self.watermarked.transpose(Image.ROTATE_90)
        restored, angle = recovery.recover_rotation_auto(attacked, (768, 1024))
        self.assertEqual(watermark.extract(restored).text, self.payload)
        self.assertIn(round(angle), (90, -90, 270))


if __name__ == "__main__":
    unittest.main()
