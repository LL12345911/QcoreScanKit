"""跨端黄金样本回归：固定输入 → 固定像素哈希 / 固定提取结果。

样本由 scripts/build_golden_samples.py 生成到 TestImages/Watermark/Golden/，
iOS XCTest 读取同一目录；任何一端改动导致像素或提取结果漂移都会被本端测试捕获。
"""

from __future__ import annotations

import hashlib
import json
import unittest
from pathlib import Path

import numpy as np
from PIL import Image

from qcore_watermark import watermark

GOLDEN_DIR = Path(__file__).resolve().parents[2] / "TestImages" / "Watermark" / "Golden"
GOLDEN_JSON = GOLDEN_DIR / "golden.json"


def _pixel_sha256(image: Image.Image) -> str:
    rgba = np.asarray(image.convert("RGBA"), dtype=np.uint8)
    return hashlib.sha256(rgba.tobytes()).hexdigest()


@unittest.skipUnless(GOLDEN_JSON.exists(), "黄金样本不存在，先运行 scripts/build_golden_samples.py")
class GoldenSampleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.data = json.loads(GOLDEN_JSON.read_text(encoding="utf-8"))

    def test_carrier_pixels_match_golden(self):
        """DCT 载体像素须与黄金哈希严格一致；盲水印载体亦须与 Python 自身哈希一致。"""
        checked = 0
        for sample in self.data["samples"]:
            path = GOLDEN_DIR / sample["png"]
            self.assertTrue(path.exists(), f"缺少样本 {path.name}")
            digest = _pixel_sha256(Image.open(path))
            self.assertEqual(digest, sample["pixel_sha256"], f"{sample['name']} 像素哈希漂移")
            checked += 1
        self.assertGreaterEqual(checked, 5)

    def test_carrier_extract_matches_golden(self):
        """每个黄金载体的提取文本必须与记录的载荷完全一致。"""
        for sample in self.data["samples"]:
            with self.subTest(sample=sample["name"]):
                result = watermark.extract(Image.open(GOLDEN_DIR / sample["png"]), error_on_failure=False)
                self.assertIsNotNone(result, f"{sample['name']} 提取失败")
                self.assertEqual(result.text, sample["payload"])

    def test_attacked_samples_extract_matches_golden(self):
        """攻击样本（JPEG/亮度/椒盐/遮挡/旋转）提取文本必须与记录的载荷完全一致。"""
        total = 0
        for sample in self.data["samples"]:
            for attack in sample.get("attacks", []):
                with self.subTest(sample=sample["name"], attack=attack["name"]):
                    result = watermark.extract(Image.open(GOLDEN_DIR / attack["png"]), error_on_failure=False)
                    self.assertIsNotNone(result, f"{sample['name']}/{attack['name']} 提取失败")
                    self.assertEqual(result.text, sample["payload"])
                    total += 1
        self.assertGreaterEqual(total, 10)


if __name__ == "__main__":
    unittest.main()
