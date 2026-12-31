"""P1：参考图自动配准 + 透视恢复（registration.py）回归测试。"""

import unittest

import numpy as np
from PIL import Image, ImageDraw

from qcore_watermark import recovery, registration, watermark
from qcore_watermark.registration import (
    ReferenceRegistrationOptions,
    recover_perspective_with_reference,
    register_to_reference,
)
from qcore_watermark.errors import WatermarkOptions


def _textured(size: int = 600, seed: int = 3) -> Image.Image:
    rng = np.random.default_rng(seed)
    yy, xx = np.mgrid[0:size, 0:size].astype(np.float64)
    r = 110 + 70 * np.sin(xx / 37.0) * np.cos(yy / 53.0)
    g = 120 + 60 * np.cos(xx / 29.0 + yy / 41.0)
    b = 125 + 55 * np.sin((xx + yy) / 31.0)
    rgb = np.stack([r, g, b], axis=-1) + rng.normal(0, 8, (size, size, 3))
    img = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8), "RGB")
    draw = ImageDraw.Draw(img)
    for i in range(24):
        x = int(rng.integers(0, size - 60))
        y = int(rng.integers(0, size - 60))
        w = int(rng.integers(20, 80))
        h = int(rng.integers(20, 80))
        color = tuple(int(c) for c in rng.integers(30, 230, 3))
        if i % 2 == 0:
            draw.rectangle([x, y, x + w, y + h], fill=color)
        else:
            draw.ellipse([x, y, x + w, y + h], fill=color)
    return img


def _perspective_warp(img: Image.Image, quad, width: int = 600, height: int = 600) -> Image.Image:
    """将输出图四角映射到原图 quad 四角（模拟斜拍/梯形透视）。"""
    src = np.asarray(quad, dtype=np.float64)
    dst = np.asarray([[0, 0], [width - 1, 0], [width - 1, height - 1], [0, height - 1]],
                     dtype=np.float64)
    a_rows = []
    b_vals = []
    for (dx, dy), (sx, sy) in zip(dst, src):
        a_rows.append([dx, dy, 1, 0, 0, 0, -sx * dx, -sx * dy])
        b_vals.append(sx)
        a_rows.append([0, 0, 0, dx, dy, 1, -sy * dx, -sy * dy])
        b_vals.append(sy)
    coeffs = np.linalg.solve(np.asarray(a_rows), np.asarray(b_vals))
    return img.transform((width, height), Image.Transform.PERSPECTIVE, list(coeffs),
                         resample=Image.Resampling.BILINEAR)


class P14ReferenceRegistrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.payload = "P14-REG-" + "K" * 50
        cls.carrier = watermark.embed_image(_textured(600), cls.payload,
                                            WatermarkOptions(algorithm=1))
        cls.attacked = _perspective_warp(
            cls.carrier, [(40, 20), (575, 0), (560, 590), (20, 575)])

    def test_disabled_by_default_returns_none(self):
        self.assertIsNone(register_to_reference(self.attacked, self.carrier))
        self.assertIsNone(recover_perspective_with_reference(self.attacked, self.carrier))
        disabled = ReferenceRegistrationOptions(enabled=False)
        self.assertIsNone(recover_perspective_with_reference(
            self.attacked, self.carrier, disabled))

    def test_perspective_registration_recovers_watermark(self):
        self.assertIsNone(watermark.extract(self.attacked, use_cache=False))
        options = ReferenceRegistrationOptions(enabled=True)
        result = recover_perspective_with_reference(self.attacked, self.carrier, options)
        self.assertIsNotNone(result)
        self.assertEqual(result.result.text, self.payload)
        self.assertEqual(result.image.size, self.carrier.size)
        self.assertEqual(result.registration.homography.shape, (3, 3))
        self.assertGreaterEqual(result.registration.inliers, options.min_inliers)
        # recovery.py 包装入口等价
        wrapped = recovery.recover_perspective_with_reference(
            self.attacked, self.carrier, options)
        self.assertIsNotNone(wrapped)
        self.assertEqual(wrapped.result.text, self.payload)

    def test_rotated_image_registration_recovers_watermark(self):
        rotated = self.carrier.rotate(15, resample=Image.Resampling.BILINEAR, expand=False)
        result = recover_perspective_with_reference(
            rotated, self.carrier, ReferenceRegistrationOptions(enabled=True))
        self.assertIsNotNone(result)
        self.assertEqual(result.result.text, self.payload)

    def test_custom_extractor_is_used(self):
        options = ReferenceRegistrationOptions(enabled=True)
        sentinel = object()
        result = recover_perspective_with_reference(
            self.attacked, self.carrier, options, extractor=lambda _img: sentinel)
        self.assertIsNotNone(result)
        self.assertIs(result.result, sentinel)
        self.assertEqual(result.image.size, self.carrier.size)


if __name__ == "__main__":
    unittest.main()
