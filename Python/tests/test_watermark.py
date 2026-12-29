"""QcoreScanKit Python 水印实现自测（与 iOS 端帧格式/算法兼容）。"""

import hashlib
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

    def test_visibility_optimized_smooth_samples_quality(self):
        """上传链路默认开启可见性优化：平滑区画质应明显提升，同时直接/JPEG 提取不受影响。"""
        self.assertFalse(blind.default_options().visibility_optimized)
        self.assertTrue(watermark._make_blind_options(24.0).visibility_optimized)
        self.assertFalse(watermark._make_extended_blind_options(24.0).visibility_optimized)
        payload = "W1:AbCdEfGhIjKlMnOpQrStUv"
        for kind in range(3):
            yy, xx = np.mgrid[0:450, 0:800]
            arr = np.zeros((450, 800, 3), dtype=np.float64)
            if kind == 0:
                t = yy / 449.0
                arr[:, :, 0] = 120.0 + 80.0 * t
                arr[:, :, 1] = 145.0 + 70.0 * t
                arr[:, :, 2] = 190.0 + 45.0 * t
            elif kind == 1:
                arr[:] = 215.0
            else:
                arr[:] = 140.0 + (((xx * 37 + yy * 91) % 7 - 3) * 0.6)[:, :, None]
            src = Image.fromarray(np.clip(np.rint(arr), 0, 255).astype(np.uint8), "RGB").convert("RGBA")
            dst = watermark.embed_image(src, payload, watermark.WatermarkOptions(algorithm=1, strength=24.0, luma_only=True))
            s = np.asarray(src, dtype=np.float64)
            d = np.asarray(dst, dtype=np.float64)
            l1 = 0.299 * s[:, :, 0] + 0.587 * s[:, :, 1] + 0.114 * s[:, :, 2]
            l2 = 0.299 * d[:, :, 0] + 0.587 * d[:, :, 1] + 0.114 * d[:, :, 2]
            diff = l2 - l1
            mse = float(np.mean((d[:, :, :3] - s[:, :, :3]) ** 2))
            psnr = 10.0 * math.log10(255.0 * 255.0 / mse) if mse > 0 else 99.0
            shifts = []
            seams = []
            for by in range(450 // 8):
                for bx in range(800 // 8):
                    blk = l1[by * 8:by * 8 + 8, bx * 8:bx * 8 + 8]
                    if blk.max() - blk.min() > 10.0:
                        continue
                    dl = diff[by * 8:by * 8 + 8, bx * 8:bx * 8 + 8]
                    shifts.append(abs(float(dl.mean())))
                    if bx > 0:
                        seams.extend(np.abs(dl[:, 0] - diff[by * 8:by * 8 + 8, bx * 8 - 1]).tolist())
                    if by > 0:
                        seams.extend(np.abs(dl[0, :] - diff[by * 8 - 1, bx * 8:bx * 8 + 8]).tolist())
            self.assertEqual(len(shifts), 100 * 56)
            self.assertGreater(psnr, 42.8, f"kind={kind}")
            self.assertLess(float(np.mean(shifts)), 1.3, f"kind={kind}")
            self.assertLessEqual(float(np.max(shifts)), 3.2, f"kind={kind}")
            self.assertLess(float(np.mean(seams)), 1.65, f"kind={kind}")
            self.assertEqual(watermark.extract(dst).text, payload)
            buf = io.BytesIO()
            dst.convert("RGB").save(buf, format="JPEG", quality=85)
            self.assertEqual(watermark.extract(buf.getvalue()).text, payload)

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
        self.assertFalse(data.startswith(b"v1|"))
        self.assertTrue(data.startswith(b"{"))
        parsed = json.loads(data.decode("utf-8"))
        self.assertEqual(parsed["traceId"], meta["traceId"])
        self.assertTrue(parsed["truncated"])

        # 容量极小时继续裁剪核心字段与结构字段，但始终保持合法 JSON，不再回退 v1| 紧凑串。
        minimal, truncated = watermark.compact_payload_data_fitting_capacity(meta, 40)
        self.assertTrue(truncated)
        self.assertLessEqual(len(minimal), 40)
        minimal_obj = json.loads(minimal.decode("utf-8"))
        self.assertEqual(minimal_obj, {"traceId": meta["traceId"]})
        self.assertEqual(watermark.compact_payload_data_fitting_capacity(meta, 27), None)

        short_meta = {"traceId": "T-1001"}
        short_data, short_truncated = watermark.compact_payload_data_fitting_capacity(short_meta, 20)
        self.assertFalse(short_truncated)
        self.assertEqual(short_data, b'{"traceId":"T-1001"}')
        self.assertEqual(watermark.compact_payload_data_fitting_capacity(short_meta, 19), None)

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


    def test_pure_crop_auto_recovery(self):
        """无原图纯裁剪：非 8×8 对齐裁剪偏移命中 64 相位搜索（1.5× 范围）。"""
        payload = "CROPAUTO-" + "K" * 56
        original = watermark.create_carrier_image(payload, 800, 800,
                                                  watermark.WatermarkOptions(algorithm=1))
        cropped = original.crop((17, 16, 657, 656))  # padX=1, padY=0，裁剪后 640×640
        result = recovery.extract_crop_auto(cropped)
        self.assertEqual(result.text, payload)
        self.assertEqual(result.frame_bits, 2040)

    def test_pure_crop_auto_rotation_aware(self):
        """纯裁剪后叠加 90° 无损整图旋转，rotation-aware 入口可恢复。"""
        payload = "CROPROT-" + "K" * 56
        original = watermark.create_carrier_image(payload, 800, 800,
                                                  watermark.WatermarkOptions(algorithm=1))
        cropped = original.crop((16, 16, 656, 656))  # 8×8 对齐裁剪
        rotated = attack.rotate(cropped, 90)
        result = recovery.extract_crop_auto_rotation_aware(rotated)
        self.assertEqual(result.text, payload)

    def test_pure_crop_auto_expansion_two_times(self):
        """无原图纯裁剪原图宽高在裁剪图 1.5×~2.0× 之间时进入 2.0× 搜索阶段。"""
        payload = "CROP2X-" + "K" * 57
        original = watermark.create_carrier_image(payload, 1000, 1000,
                                                  watermark.WatermarkOptions(algorithm=1))
        cropped = original.crop((16, 16, 656, 656))  # 1000/640 = 1.5625
        result = recovery.extract_crop_auto(cropped)
        self.assertEqual(result.text, payload)

    def test_border_white_and_black_auto(self):
        """白边、黑边留白均能自动定位内容并恢复。"""
        payload = "BORDER-" + "K" * 66
        original = watermark.create_carrier_image(payload, 600, 600,
                                                  watermark.WatermarkOptions(algorithm=1))
        rgba = load_image(original)
        for bg in (255, 0):
            canvas = np.full((700, 700, 4), 255, dtype=np.uint8)
            canvas[:, :, :3] = bg
            canvas[50:650, 50:650, :] = rgba
            bordered = Image.fromarray(canvas, "RGBA")
            restored, _quad = recovery.recover_perspective_auto(bordered, (600, 600))
            self.assertEqual(watermark.extract(restored).text, payload)
            self.assertEqual(recovery.extract_crop_auto(bordered).text, payload)

    def test_crop_auto_timeout_errors(self):
        """超时入口按 iOS 错误码 7 抛出，并区分普通裁剪与旋转裁剪提示。"""
        payload = "TIMEOUT-" + "K" * 60
        original = watermark.create_carrier_image(payload, 600, 600,
                                                  watermark.WatermarkOptions(algorithm=1))
        cropped = original.crop((0, 0, 300, 300))
        with self.assertRaises(Exception) as ctx:
            recovery.extract_crop_auto_with_timeout(cropped, 0.001)
        self.assertEqual(ctx.exception.code, 7)
        self.assertIn("无原图裁剪恢复失败：超过指定超时时间", str(ctx.exception))
        with self.assertRaises(Exception) as ctx2:
            recovery.extract_crop_auto_rotation_aware_with_timeout(cropped, 0.001)
        self.assertEqual(ctx2.exception.code, 7)
        self.assertIn("无原图旋转裁剪恢复失败：超过指定超时时间", str(ctx2.exception))

    def test_fixed_frame_direct_auto_crop(self):
        """固定帧在未裁剪时由自动裁剪入口直接提取，不进入核心帧搜索。"""
        payload = "FIXED-AUTO-" + "K" * 32
        image = blind.create_carrier_image(payload, 600, 600)
        result = recovery.extract_crop_auto(image)
        self.assertEqual(result.text, payload)
        self.assertEqual(result.frame_bits, 512)

    def test_deterministic_carrier_pixel_hashes(self):
        """载体渲染与 iOS `QCCarrierRender.h` 逐字节一致（固定 SHA-256 基线）。"""
        from qcore_watermark import _carrier
        expected = {
            (320, 240, 0): "8428f5418a9ef8488429d9d55335bf4ef361e8b4de4cc045bf777a0ae9f7c028",
            (320, 240, 1): "358afe32a56b144dfdd29ed439753d6e4bf34f8dd17b4949b7dcfa979066e8a1",
            (320, 240, 2): "71118f00eb6a70f80f5cb7f8d14dd08176ea770d9d1abb275eb69c4c5102515b",
            (600, 600, 0): "5aedfdbe7e779c9931ddc929c5db6288c4c2f2cb908bf2f0ddf1aea916b367da",
            (600, 600, 1): "951f1669928e4ad32c0373868c688721838a6438b3be9abf1fca00a65691dd1c",
            (600, 600, 2): "b6c47e50d0aa84806c41e27c90cd58ff75eb7e40d86db24b532dc37af876c564",
        }
        for (w, h, kind), digest in expected.items():
            raw = _carrier.render_carrier_pixels(w, h, kind).tobytes()
            self.assertEqual(hashlib.sha256(raw).hexdigest(), digest)

    def test_errors(self):
        with self.assertRaises(Exception):
            watermark.create_carrier_image("x" * 60, 300, 300)  # DCT 超过 58 字节且未切盲水印
        with self.assertRaises(Exception):
            watermark.create_carrier_image("x" * 10000, 500, 500, watermark.WatermarkOptions(algorithm=1))


if __name__ == "__main__":
    unittest.main()