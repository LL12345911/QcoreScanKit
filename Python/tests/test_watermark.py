"""QcoreScanKit Python 水印实现自测（与 iOS 端帧格式/算法兼容）。"""

import io
import json
import math
import unittest

import numpy as np
from PIL import Image

from qcore_watermark import attack, blind, recovery, watermark
from qcore_watermark._image import load_image


class WatermarkTests(unittest.TestCase):
    def test_dct_legacy_roundtrip(self):
        img = watermark.create_carrier_image("hello-qcore", 300, 300)
        self.assertEqual(watermark.extract(img).text, "hello-qcore")

    def test_dct_expanded_roundtrip(self):
        payload = "x" * 40
        img = watermark.create_carrier_image(payload, 300, 300)
        r = watermark.extract(img)
        self.assertEqual(r.text, payload)
        self.assertEqual(r.frame_bits, 512)

    def test_dct_jpeg_rotation_scale(self):
        img = watermark.create_carrier_image("rotate-scale-test", 300, 300)
        buf = io.BytesIO()
        img.convert("RGB").save(buf, format="JPEG", quality=88)
        self.assertEqual(watermark.extract(buf.getvalue()).text, "rotate-scale-test")
        self.assertEqual(watermark.extract(attack.rotate(img, 90)).text, "rotate-scale-test")
        self.assertEqual(watermark.extract(attack.resize(img, 240, 240)).text, "rotate-scale-test")

    def test_blind_fixed_roundtrip(self):
        img = blind.create_carrier_image("BT-123456", 300, 300)
        r = blind.extract(img)
        self.assertEqual(r.text, "BT-123456")
        self.assertGreater(r.confidence, 0.9)

    def test_blind_fixed_under_attacks(self):
        img = blind.create_carrier_image("attack-test", 300, 300)
        # 亮度容差与 Objective-C 版一致：固定帧在 1.01 / 0.95 可解，1.1 超过容差后
        # 高层 watermark.extract 会回退核心帧/扩展帧处理。
        for attacked in (attack.bright(img, 1.01), attack.bright(img, 0.95),
                         attack.shelter(img, 0.12, 2, 7),
                         attack.salt_pepper(img, 0.005, 3)):
            self.assertEqual(blind.extract(attacked).text, "attack-test")
        # 与原版一致：底层 blind.extract 不处理旋转，高层入口自动处理 90° 旋转。
        self.assertEqual(watermark.extract(attack.rotate(img, 90)).text, "attack-test")

    def test_blind_raw_string_and_image(self):
        carrier = blind.create_blank_carrier_image(300, 300)
        img = blind.embed_raw_string(carrier, "free-watermark-ABC")
        bits = blind.raw_string_bit_count("free-watermark-ABC")
        r = blind.extract_raw_result(img, bits)
        self.assertEqual(r.text, "free-watermark-ABC")
        out = blind.extract_watermark_image(img, 4, 3)
        self.assertEqual(out.size, (4, 3))

    def test_core_robust_frame(self):
        payload = "REC-" + "K" * 70
        img = watermark.create_carrier_image(payload, 600, 600, watermark.WatermarkOptions(algorithm=1))
        r = watermark.extract(img)
        self.assertEqual(r.text, payload)
        self.assertEqual(r.frame_bits, 2040)
        self.assertTrue(r.extended)

    def test_extended_free_frame(self):
        payload = "EXT-" + "Z" * 150
        img = watermark.create_carrier_image(payload, 800, 800, watermark.WatermarkOptions(algorithm=1))
        r = watermark.extract(img)
        self.assertEqual(r.text, payload)
        self.assertTrue(r.extended)
        self.assertEqual(r.frame_bits, (7 + len(payload)) * 8)

    def test_compact_payload(self):
        meta = {
            "traceId": "trace-中文-1",
            "uploadTime": "2026-12-26T12:34:56+08:00",
            "app": "QcoreScanKitDemo",
            "companyCode": "C001",
            "companyId": "1001",
            "userId": "user-甲乙",
            "extra": "x" * 100,
            "realName": "张三",
        }
        data, truncated = watermark.compact_payload_data_fitting_capacity(meta, 120)
        self.assertTrue(truncated)
        self.assertLessEqual(len(data), 120)
        self.assertTrue(data.startswith(b"v1|QcoreScanKitDemo|C001|1001|user-"))

    def test_capacity(self):
        self.assertGreater(watermark.extended_max_payload_bytes(1200, 1200), 2000)
        self.assertGreater(watermark.extended_max_payload_bytes(5000, 5000), 0)
        self.assertGreaterEqual(watermark.recommended_payload_capacity(600, 600), 120)
        self.assertEqual(watermark.compact_payload_data_fitting_capacity({}, 100), None)

    def test_crop_estimate_and_extract(self):
        payload = "CROP-" + "Q" * 70
        original = watermark.create_carrier_image(payload, 600, 600, watermark.WatermarkOptions(algorithm=1))
        template = attack.crop(original, (0.12, 0.10, 0.72, 0.76), 0.9)
        match = recovery.estimate_crop_parameters(original, template)
        self.assertLess(abs(match.crop_rect[0] - 72), 3)
        self.assertLess(abs(match.crop_rect[1] - 60), 3)
        result = recovery.extract_crop_template(template, match.crop_rect, match.original_size)
        self.assertEqual(result.text, payload)

    def test_rotation_auto_core(self):
        payload = "ROTATE-" + "K" * 66
        original = watermark.create_carrier_image(payload, 600, 600, watermark.WatermarkOptions(algorithm=1))
        # 与 Objective-C 版一致的 5° 粗扫网格：10° 旋转可自动命中并校正。
        rotated = attack.rotate(original, 10)
        restored, angle = recovery.recover_rotation_auto(rotated, (600, 600))
        self.assertLess(abs(angle - 10), 1.0)
        self.assertEqual(watermark.extract(restored).text, payload)

    def test_screenshot_border_auto(self):
        payload = "SHOT-" + "K" * 68
        original = watermark.create_carrier_image(payload, 600, 600, watermark.WatermarkOptions(algorithm=1))
        shot = attack.cut_screenshot(original, (0.1, 0.1, 0.8, 0.8), 0.6)
        restored, _quad = recovery.recover_perspective_auto(shot, (600, 600))
        self.assertEqual(watermark.extract(restored).text, payload)
        self.assertEqual(recovery.extract_crop_auto(shot).text, payload)

    def test_errors(self):
        with self.assertRaises(Exception):
            watermark.create_carrier_image("x" * 60, 300, 300)  # DCT 超过 58 字节且未切盲水印
        with self.assertRaises(Exception):
            watermark.create_carrier_image("x" * 10000, 500, 500, watermark.WatermarkOptions(algorithm=1))


if __name__ == "__main__":
    unittest.main()