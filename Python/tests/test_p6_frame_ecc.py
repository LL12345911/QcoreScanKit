# -*- coding: utf-8 -*-
"""P6 帧级 Reed-Solomon 纠错（v3 帧，frame_ecc 默认关闭）回归。"""
import unittest

from PIL import Image

from qcore_watermark import blind, watermark
from qcore_watermark.errors import BlindWatermarkOptions, QCWatermarkError, WatermarkOptions

PAYLOAD = "Qcore-P6-帧纠错-RS-0123456789abcdef"  # 38 字节 UTF-8


class P6FrameEccTests(unittest.TestCase):
    def test_default_off_keeps_legacy_frames(self):
        self.assertFalse(BlindWatermarkOptions().frame_ecc)
        self.assertFalse(WatermarkOptions().frame_ecc)
        self.assertEqual(blind._build_frame(b"abc")[1], 256)
        self.assertEqual(blind._build_frame(b"x" * 30)[1], 512)

    def test_frame_roundtrip_and_rs_correction(self):
        frame, bits = blind._build_frame(PAYLOAD.encode("utf-8"), ecc=True)
        self.assertEqual((len(frame), bits), (64, 512))
        self.assertEqual(frame[2], 3)
        self.assertIsNone(blind._parse_frame(frame, 64))
        self.assertEqual(blind._parse_frame_ecc(frame), PAYLOAD.encode("utf-8"))
        # 任意 8 个字节被破坏（含帧头）仍可纠正
        for positions in ([0, 1, 2, 3, 4, 20, 40, 47], list(range(48, 56)), [48, 49, 50, 51, 52, 53, 54, 55]):
            corrupted = bytearray(frame)
            for i in positions:
                corrupted[i] ^= 0xA5
            self.assertIsNone(blind._parse_frame(bytes(corrupted), 64))
            self.assertEqual(blind._parse_frame_ecc(bytes(corrupted)), PAYLOAD.encode("utf-8"))
        # 超过纠错能力（16 字节错）应拒绝
        corrupted = bytearray(frame)
        for i in range(0, 16):
            corrupted[i] ^= 0x3C
        self.assertIsNone(blind._parse_frame_ecc(bytes(corrupted)))

    def test_payload_limit_when_ecc_enabled(self):
        self.assertEqual(len(blind._build_frame(b"a" * 44, ecc=True)[0]), 64)
        with self.assertRaises(QCWatermarkError):
            blind._build_frame(b"a" * 45, ecc=True)

    def test_embed_extract_v3_frame(self):
        carrier = blind.create_blank_carrier_image(600, 600)
        out = blind.embed_image(carrier, PAYLOAD, BlindWatermarkOptions(frame_ecc=True))
        result = blind.extract(out)
        self.assertIsNotNone(result)
        self.assertEqual(result.payload_data, PAYLOAD.encode("utf-8"))
        self.assertEqual(result.frame_bits, 512)
        # 未开启时（v1/v2 帧）依然可被正常提取
        legacy = blind.embed_image(carrier, PAYLOAD)
        legacy_result = blind.extract(legacy)
        self.assertIsNotNone(legacy_result)
        self.assertEqual(legacy_result.payload_data, PAYLOAD.encode("utf-8"))
        self.assertEqual(legacy_result.frame_bits, 512)

    def test_watermark_blind_path_passes_frame_ecc(self):
        img = watermark.create_carrier_image(
            PAYLOAD, 600, 600, WatermarkOptions(algorithm=1, frame_ecc=True))
        result = watermark.extract(img)
        self.assertIsNotNone(result)
        self.assertEqual(result.text, PAYLOAD)
        self.assertEqual(result.algorithm, 1)
        self.assertEqual(result.frame_bits, 512)
        # 默认关闭时 watermark 链路仍生成 v1/v2 帧
        off = watermark.embed_image(Image.new("RGB", (600, 600), (128, 128, 128)), PAYLOAD,
                                    WatermarkOptions(algorithm=1))
        off_result = watermark.extract(off)
        self.assertIsNotNone(off_result)
        self.assertEqual(off_result.text, PAYLOAD)


if __name__ == "__main__":
    unittest.main()