#!/usr/bin/env python3
"""P3 spike A/B：多级 Haar DWT 档位（level=1/2/3）在各种攻击下的提取成功率、耗时与画质对比。

用法：
    python scripts/eval_multilevel_dwt_ab.py
    python scripts/eval_multilevel_dwt_ab.py --size 800 --json /tmp/multilevel_ab.json
"""

from __future__ import annotations

import argparse
import io
import json
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

PYTHON_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PYTHON_ROOT))

from qcore_watermark import multilevel_dwt  # noqa: E402
from qcore_watermark.errors import BlindWatermarkOptions  # noqa: E402

PAYLOAD = "QcoreScanKit-攻击矩阵-2026"
SAMPLE_SEED = 42


def _make_samples(width: int, height: int) -> dict[str, Image.Image]:
    rng = np.random.default_rng(SAMPLE_SEED)
    samples: dict[str, Image.Image] = {}
    photo = rng.integers(0, 256, (height, width, 3), dtype=np.uint8)
    grad = np.linspace(0, 255, width, dtype=np.uint8)
    rows = height // 3
    photo[:rows, :, 0] = grad[None, :]
    photo[:rows, :, 1] = grad[None, :]
    photo[:rows, :, 2] = grad[None, :]
    samples["photo_like"] = Image.fromarray(photo)
    smooth = np.zeros((height, width, 3), dtype=np.uint8)
    for c in range(3):
        smooth[:, :, c] = grad[None, :]
    samples["smooth"] = Image.fromarray(smooth)
    yy, xx = np.mgrid[0:height, 0:width]
    board = (((yy // 16) + (xx // 16)) % 2 * 255).astype(np.uint8)
    samples["checker16"] = Image.fromarray(np.stack([board] * 3, axis=-1))
    stripe = ((xx // 4) % 2 * 255).astype(np.uint8)
    samples["stripe4"] = Image.fromarray(np.stack([stripe] * 3, axis=-1))
    samples["near_white"] = Image.fromarray(rng.integers(248, 256, (height, width, 3), dtype=np.uint8))
    return samples


def _jpeg(img: Image.Image, quality: int) -> Image.Image:
    buf = io.BytesIO()
    img.convert("RGB").save(buf, format="JPEG", quality=quality)
    buf.seek(0)
    return Image.open(buf).convert("RGBA")


def _brightness(img: Image.Image, factor: float) -> Image.Image:
    arr = np.asarray(img.convert("RGB"), dtype=np.float64) * factor
    return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8)).convert("RGBA")


def _blur(img: Image.Image, radius: float) -> Image.Image:
    return img.filter(ImageFilter.GaussianBlur(radius=radius)).convert("RGBA")


def _salt(img: Image.Image, ratio: float, seed: int = 0) -> Image.Image:
    arr = np.asarray(img.convert("RGB")).copy()
    rng = np.random.default_rng(seed)
    mask = rng.random(arr.shape[:2]) < ratio
    half = rng.random(arr.shape[:2]) < 0.5
    arr[mask & half] = 255
    arr[mask & ~half] = 0
    return Image.fromarray(arr).convert("RGBA")


def _cover(img: Image.Image, ratio: float = 0.05) -> Image.Image:
    rgba = np.asarray(img.convert("RGBA")).copy()
    h, w = rgba.shape[:2]
    rng = np.random.default_rng(7)
    bw, bh = max(8, int(w * ratio)), max(8, int(h * ratio))
    blocks = max(1, int(round(0.10 * h * w / (bw * bh))))
    for _ in range(blocks):
        x = int(rng.integers(0, max(1, w - bw)))
        y = int(rng.integers(0, max(1, h - bh)))
        rgba[y:y + bh, x:x + bw, :3] = rng.integers(0, 256, 3, dtype=np.uint8)
    return Image.fromarray(rgba, "RGBA")


def _psnr(a: Image.Image, b: Image.Image) -> float:
    aa = np.asarray(a.convert("RGB"), dtype=np.float64)
    bb = np.asarray(b.convert("RGB"), dtype=np.float64)
    mse = float(np.mean((aa - bb) ** 2))
    return 99.0 if mse <= 1e-12 else float(10.0 * np.log10(255.0 ** 2 / mse))


def _ssim8(a: Image.Image, b: Image.Image) -> float:
    def _luma(im):
        arr = np.asarray(im.convert("RGB"), dtype=np.float64)
        return 0.299 * arr[..., 0] + 0.587 * arr[..., 1] + 0.114 * arr[..., 2]
    la, lb = _luma(a), _luma(b)
    h8, w8 = la.shape[0] // 8 * 8, la.shape[1] // 8 * 8
    ba = la[:h8, :w8].reshape(h8 // 8, 8, w8 // 8, 8).transpose(0, 2, 1, 3).reshape(-1, 64)
    bb = lb[:h8, :w8].reshape(h8 // 8, 8, w8 // 8, 8).transpose(0, 2, 1, 3).reshape(-1, 64)
    ma, mb = ba.mean(axis=1), bb.mean(axis=1)
    va, vb = ba.var(axis=1), bb.var(axis=1)
    cov = ((ba - ma[:, None]) * (bb - mb[:, None])).mean(axis=1)
    c1, c2 = (0.01 * 255) ** 2, (0.03 * 255) ** 2
    s = ((2 * ma * mb + c1) * (2 * cov + c2)) / ((ma ** 2 + mb ** 2 + c1) * (va + vb + c2))
    return float(s.mean())


def _attacks() -> dict:
    return {
        "clean": lambda im: im,
        "jpeg_q50": lambda im: _jpeg(im, 50),
        "jpeg_q70": lambda im: _jpeg(im, 70),
        "jpeg_q90": lambda im: _jpeg(im, 90),
        "blur_r1": lambda im: _blur(im, 1.0),
        "blur_r2": lambda im: _blur(im, 2.0),
        "bright_+20%": lambda im: _brightness(im, 1.2),
        "bright_-20%": lambda im: _brightness(im, 0.8),
        "salt_10%": lambda im: _salt(im, 0.10, 1),
        "cover_10%": lambda im: _cover(im, 0.05),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--size", type=int, default=800)
    parser.add_argument("--json", default="")
    args = parser.parse_args()
    width = height = int(args.size)
    opts = BlindWatermarkOptions(d1=36.0, d2=20.0, visibility_optimized=True)
    samples = _make_samples(width, height)
    attacks = _attacks()
    levels = (1, 2, 3)
    report = {"size": width, "payload": PAYLOAD, "levels": {}, "details": {}}
    for level in levels:
        ok_total = 0
        total = 0
        psnr_values: list[float] = []
        ssim_values: list[float] = []
        embed_seconds: list[float] = []
        attack_times: list[float] = []
        per_attack = {name: 0 for name in attacks}
        per_sample = {}
        for sample_name, sample in samples.items():
            t0 = time.perf_counter()
            embedded = multilevel_dwt.embed_image(sample, PAYLOAD, level=level, opts=opts)
            embed_seconds.append(time.perf_counter() - t0)
            psnr_values.append(_psnr(sample, embedded))
            ssim_values.append(_ssim8(sample, embedded))
            sample_ok = 0
            for attack_name, attack in attacks.items():
                attacked = attack(embedded)
                t1 = time.perf_counter()
                result = multilevel_dwt.extract(attacked, level=level, opts=opts)
                attack_times.append(time.perf_counter() - t1)
                ok = result is not None and result.text == PAYLOAD
                total += 1
                ok_total += int(ok)
                sample_ok += int(ok)
                per_attack[attack_name] += int(ok)
                report["details"].setdefault(str(level), {}).setdefault(sample_name, {})[attack_name] = ok
            per_sample[sample_name] = f"{sample_ok}/{len(attacks)}"
        report["levels"][str(level)] = {
            "blocks_capacity": multilevel_dwt.capacity_blocks(width, height, level),
            "success": f"{ok_total}/{total}",
            "success_rate": round(ok_total / max(total, 1), 4),
            "psnr_mean": round(float(np.mean(psnr_values)), 2),
            "ssim_mean": round(float(np.mean(ssim_values)), 4),
            "embed_ms_mean": round(float(np.mean(embed_seconds)) * 1000.0, 2),
            "extract_ms_mean": round(float(np.mean(attack_times)) * 1000.0, 2),
            "per_attack": per_attack,
            "per_sample": per_sample,
        }
    print(json.dumps(report, ensure_ascii=False, indent=2))
    if args.json:
        Path(args.json).write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
