# -*- coding: utf-8 -*-
"""GIF 动图水印（animated.embed_animated / extract_animated / CLI）回归。"""
import io
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image

from qcore_watermark import animated, blind, cli
from qcore_watermark.errors import BlindWatermarkOptions, QCWatermarkError

PAYLOAD = "Qcore-GIF-水印-2026"


def _make_gif(width=600, height=600, frames=3) -> bytes:
    rng = np.random.default_rng(7)
    yy, xx = np.mgrid[0:height, 0:width]
    imgs = []
    for i in range(frames):
        base = 120.0 + 40.0 * np.sin((xx + 15 * i) / 9.0) * np.cos((yy - 10 * i) / 11.0) \
            + rng.normal(0.0, 6.0, (height, width))
        rgb = np.stack([base + 8.0, base, base - 8.0], axis=-1)
        imgs.append(Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8), mode="RGB"))
    buf = io.BytesIO()
    imgs[0].save(buf, format="GIF", save_all=True, append_images=imgs[1:], duration=[80, 90, 100],
                 loop=0, disposal=2)
    return buf.getvalue()


class GifAnimatedTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.src_gif = _make_gif()

    def test_embed_and_extract_votes(self):
        opts = BlindWatermarkOptions(visibility_optimized=True, frame_ecc=True)
        out = animated.embed_animated(self.src_gif, PAYLOAD, opts)
        self.assertEqual(out.n_frames, 3)
        buf = io.BytesIO()
        out.save(buf, format="GIF", save_all=True)
        result = animated.extract_animated(buf.getvalue(), opts)
        self.assertIsNotNone(result)
        self.assertEqual(result.text, PAYLOAD)
        self.assertEqual(result.votes, 3)
        self.assertEqual(result.total_frames, 3)
        self.assertEqual(result.frame_bits, 512)
        self.assertEqual(result.matched_frames, (0, 1, 2))

    def test_single_frame_extractable_by_static_api(self):
        # 任一帧用静态图盲水印接口可直接提取（iOS 端同样可逐帧提取）
        opts = BlindWatermarkOptions(visibility_optimized=True, frame_ecc=True)
        out = animated.embed_animated(self.src_gif, PAYLOAD, opts)
        buf = io.BytesIO()
        out.save(buf, format="GIF", save_all=True)
        frame_img = Image.open(io.BytesIO(buf.getvalue()))
        frame_img.seek(1)
        single = blind.extract(frame_img.convert("RGBA"), opts)
        self.assertIsNotNone(single)
        self.assertEqual(single.text, PAYLOAD)

    def test_static_image_rejected(self):
        img = Image.fromarray(np.full((600, 600, 3), 128, dtype=np.uint8), mode="RGB")
        with self.assertRaises(QCWatermarkError):
            animated.embed_animated(img, PAYLOAD)

    def test_payload_limit_with_ecc(self):
        with self.assertRaises(QCWatermarkError):
            animated.embed_animated(self.src_gif, "x" * 45,
                                    BlindWatermarkOptions(frame_ecc=True))

    def test_cli_roundtrip(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "in.gif"
            dst = Path(tmp) / "out.gif"
            src.write_bytes(self.src_gif)
            self.assertEqual(cli.main(["gif-generate", str(src), PAYLOAD, "-o", str(dst), "--ecc"]), 0)
            self.assertTrue(dst.exists())
            self.assertEqual(cli.main(["gif-extract", str(dst), "--ecc"]), 0)
            # 不带 --ecc 的提取端同样能解出 v3 帧（旧/新帧自动尝试）
            self.assertEqual(cli.main(["gif-extract", str(dst)]), 0)
            # 未嵌入水印的 GIF 提取应失败（返回码 1）
            self.assertEqual(cli.main(["gif-extract", str(src)]), 1)


if __name__ == "__main__":
    unittest.main()