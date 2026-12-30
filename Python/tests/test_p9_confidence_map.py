# -*- coding: utf-8 -*-
"""块级置信图 / 局部篡改定位（blind.extract_confidence_map + CLI blind-confidence）。"""
import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

import numpy as np
from PIL import Image

from qcore_watermark import blind, cli
from qcore_watermark.errors import BlindWatermarkOptions

PAYLOAD = "Qcore-P9-置信图-篡改定位"


def _texture_image(width=600, height=600):
    yy, xx = np.mgrid[0:height, 0:width].astype(np.float64)
    arr = np.stack([
        128 + 80 * np.sin(xx / 37.0) + 40 * np.sin(yy / 53.0),
        128 + 70 * np.cos(yy / 41.0) + 30 * np.sin(xx / 29.0),
        128 + 60 * np.sin((xx + yy) / 47.0),
    ], axis=-1)
    return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8)).convert("RGBA")


class ConfidenceMapTests(unittest.TestCase):
    def test_intact_carrier_high_confidence(self):
        carrier = blind.embed_image(_texture_image(), PAYLOAD, BlindWatermarkOptions())
        conf = blind.extract_confidence_map(carrier)
        self.assertIsNotNone(conf)
        self.assertEqual(conf.text, PAYLOAD)
        self.assertEqual(conf.confidence.shape, (conf.block_rows, conf.block_cols))
        self.assertEqual(conf.block_rows, 75)
        self.assertEqual(conf.block_cols, 75)
        self.assertGreater(conf.mean, 0.9)
        self.assertLess(conf.low_ratio, 0.02)
        self.assertEqual(conf.tampered_regions(), [])

    def test_ecc_frame_confidence_map(self):
        carrier = blind.embed_image(_texture_image(), PAYLOAD,
                                    BlindWatermarkOptions(frame_ecc=True))
        conf = blind.extract_confidence_map(carrier)
        self.assertIsNotNone(conf)
        self.assertEqual(conf.text, PAYLOAD)
        self.assertEqual(conf.frame_bits, 512)
        self.assertGreater(conf.mean, 0.9)
        self.assertEqual(conf.tampered_regions(), [])

    def test_local_tamper_region_detected(self):
        carrier = blind.embed_image(_texture_image(), PAYLOAD, BlindWatermarkOptions())
        arr = np.asarray(carrier).copy()
        rng = np.random.default_rng(1)
        arr[220:380, 220:380, :3] = rng.integers(0, 256, (160, 160, 3), dtype=np.uint8)
        arr[220:380, 220:380, 3] = 255
        tampered = Image.fromarray(arr, "RGBA")
        conf = blind.extract_confidence_map(tampered)
        self.assertIsNotNone(conf, "局部篡改后其余瓦片仍可解出水印")
        self.assertEqual(conf.text, PAYLOAD)
        self.assertGreater(conf.low_ratio, 0.02)
        regions = conf.tampered_regions()
        self.assertTrue(regions, "应检出低置信区域")
        r0, c0, r1, c1 = regions[0]
        # 篡改像素 220..380 -> 瓦片 27..48；最大区域应覆盖中心
        self.assertLess(r0, 40)
        self.assertGreater(r1, 35)
        self.assertLess(c0, 40)
        self.assertGreater(c1, 35)

    def test_no_watermark_returns_none(self):
        self.assertIsNone(blind.extract_confidence_map(_texture_image()))

    def test_cli_blind_confidence_json(self):
        carrier = blind.embed_image(_texture_image(), PAYLOAD, BlindWatermarkOptions())
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "carrier.png"
            carrier.save(path)
            buf = io.StringIO()
            with redirect_stdout(buf):
                code = cli.main(["blind-confidence", str(path), "--json"])
            self.assertEqual(code, 0)
            data = json.loads(buf.getvalue())
            self.assertTrue(data["success"])
            self.assertEqual(data["text"], PAYLOAD)
            self.assertGreater(data["mean_confidence"], 0.9)
            self.assertEqual(data["tampered_regions"], [])


if __name__ == "__main__":
    unittest.main()