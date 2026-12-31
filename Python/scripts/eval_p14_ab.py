#!/usr/bin/env python3
"""P1/P2 A/B 基线对比实验（同输入、同环境、同参数）：旧提取链 vs 新开关。

用法：
    python scripts/eval_p14_ab.py
    python scripts/eval_p14_ab.py --json /tmp/p14_ab.json
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

PYTHON_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PYTHON_ROOT))

from qcore_watermark import registration, watermark  # noqa: E402
from qcore_watermark.errors import WatermarkOptions  # noqa: E402

P1_PAYLOAD = "P14-REG-" + "K" * 50
P2_PAYLOAD = "P2-ADAPT-2026"


def _textured_p1(size: int, seed: int) -> Image.Image:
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


def _textured_p2(size: int, seed: int) -> Image.Image:
    rng = np.random.default_rng(seed)
    yy, xx = np.mgrid[0:size, 0:size].astype(np.float64)
    r = 120 + 40 * np.sin(xx / (size / 16.0)) * np.cos(yy / (size / 11.0))
    g = 122 + 35 * np.cos(xx / (size / 21.0) + yy / (size / 15.0))
    b = 124 + 32 * np.sin((xx + yy) / (size / 19.0))
    rgb = np.stack([r, g, b], axis=-1) + rng.normal(0, 5, (size, size, 3))
    img = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8), "RGB")
    draw = ImageDraw.Draw(img)
    for i in range(18):
        x = int(rng.integers(0, size - 30))
        y = int(rng.integers(0, size - 30))
        w = int(rng.integers(10, max(11, size // 8)))
        h = int(rng.integers(10, max(11, size // 8)))
        color = tuple(int(c) for c in rng.integers(60, 200, 3))
        if i % 2 == 0:
            draw.rectangle([x, y, x + w, y + h], fill=color)
        else:
            draw.ellipse([x, y, x + w, y + h], fill=color)
    return img


def _perspective_warp(img: Image.Image, quad, width: int = 600, height: int = 600) -> Image.Image:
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


def _corrupt_channels(img: Image.Image, corrupt: str, seed: int) -> Image.Image:
    arr = np.asarray(img.convert("RGB"), dtype=np.float64)
    r, g, b = arr[..., 0], arr[..., 1], arr[..., 2]
    y = 0.299 * r + 0.587 * g + 0.114 * b
    u = -0.168736 * r - 0.331264 * g + 0.5 * b + 128.0
    v = 0.5 * r - 0.418688 * g - 0.081312 * b + 128.0
    rng = np.random.default_rng(seed)
    if "Y" in corrupt:
        y = rng.uniform(30.0, 225.0, y.shape)
    if "U" in corrupt:
        u = rng.uniform(30.0, 225.0, u.shape)
    if "V" in corrupt:
        v = rng.uniform(30.0, 225.0, v.shape)
    r_out = y + 1.402 * (v - 128.0)
    g_out = y - 0.344136 * (u - 128.0) - 0.714136 * (v - 128.0)
    b_out = y + 1.772 * (u - 128.0)
    rgb = np.clip(np.stack([r_out, g_out, b_out], axis=-1), 0, 255).astype(np.uint8)
    return Image.fromarray(rgb, "RGB").convert("RGBA")


def _eval_p1() -> dict:
    attacks = {
        "keystone_strong": lambda im: _perspective_warp(
            im, [(40, 20), (575, 0), (560, 590), (20, 575)]),
        "keystone_light": lambda im: _perspective_warp(
            im, [(12, 18), (588, 4), (592, 582), (18, 574)]),
        "rot_10": lambda im: im.rotate(10, resample=Image.Resampling.BILINEAR, expand=False),
        "rot_15": lambda im: im.rotate(15, resample=Image.Resampling.BILINEAR, expand=False),
        "scale_0.9": lambda im: im.resize((540, 540), resample=Image.Resampling.BILINEAR),
    }
    seeds = (3, 5, 7)
    result = {
        "attacks": {name: {"baseline_ok": 0, "new_ok": 0, "total": 0,
                           "new_time_ms": [], "inliers": []} for name in attacks},
        "totals": {"baseline_ok": 0, "new_ok": 0, "total": 0},
    }
    options = registration.ReferenceRegistrationOptions(enabled=True)
    for seed in seeds:
        carrier = watermark.embed_image(_textured_p1(600, seed), P1_PAYLOAD,
                                        WatermarkOptions(algorithm=1))
        for name, attack in attacks.items():
            attacked = attack(carrier)
            baseline_ok = watermark.extract(attacked, use_cache=False) is not None
            t0 = time.perf_counter()
            new_result = registration.recover_perspective_with_reference(
                attacked, carrier, options)
            elapsed = (time.perf_counter() - t0) * 1000.0
            new_ok = new_result is not None and new_result.result.text == P1_PAYLOAD
            entry = result["attacks"][name]
            entry["total"] += 1
            entry["baseline_ok"] += int(baseline_ok)
            entry["new_ok"] += int(new_ok)
            if new_ok:
                entry["new_time_ms"].append(elapsed)
                entry["inliers"].append(new_result.registration.inliers)
            result["totals"]["total"] += 1
            result["totals"]["baseline_ok"] += int(baseline_ok)
            result["totals"]["new_ok"] += int(new_ok)
    for entry in result["attacks"].values():
        times = entry.pop("new_time_ms")
        inliers = entry.pop("inliers")
        entry["new_time_ms_mean"] = round(float(np.mean(times)), 1) if times else None
        entry["inliers_mean"] = round(float(np.mean(inliers)), 1) if inliers else None
    return result


def _eval_p2() -> dict:
    corruptions = {"Y+U": "YU", "Y+V": "YV", "U+V": "UV"}
    seeds = (3, 5, 7)
    result = {
        "corruptions": {name: {"baseline_ok": 0, "adaptive_ok": 0, "total": 0,
                               "adaptive_time_ms": []} for name in corruptions},
        "clean_consistent": 0,
        "clean_total": 0,
    }
    for sample_seed in seeds:
        carrier = watermark.embed_image(_textured_p2(320, sample_seed), P2_PAYLOAD,
                                        WatermarkOptions(algorithm=1))
        base_clean = watermark.extract(carrier, use_cache=False)
        adapt_clean = watermark.extract(carrier, channel_adaptive=True, use_cache=False)
        result["clean_total"] += 1
        result["clean_consistent"] += int(
            base_clean is not None and adapt_clean is not None
            and base_clean.text == adapt_clean.text)
        for index, (name, code) in enumerate(corruptions.items()):
            attacked = _corrupt_channels(carrier, code, seed=index + 1)
            baseline = watermark.extract(attacked, use_cache=False)
            t0 = time.perf_counter()
            adaptive = watermark.extract(attacked, channel_adaptive=True, use_cache=False)
            elapsed = (time.perf_counter() - t0) * 1000.0
            entry = result["corruptions"][name]
            entry["total"] += 1
            entry["baseline_ok"] += int(baseline is not None and baseline.text == P2_PAYLOAD)
            adaptive_ok = adaptive is not None and adaptive.text == P2_PAYLOAD
            entry["adaptive_ok"] += int(adaptive_ok)
            if adaptive_ok:
                entry["adaptive_time_ms"].append(elapsed)
    for entry in result["corruptions"].values():
        times = entry.pop("adaptive_time_ms")
        entry["adaptive_time_ms_mean"] = round(float(np.mean(times)), 1) if times else None
    return result


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--json", default="")
    args = parser.parse_args()
    report = {"p1": _eval_p1(), "p2": _eval_p2()}
    print(json.dumps(report, ensure_ascii=False, indent=2))
    if args.json:
        Path(args.json).write_text(json.dumps(report, ensure_ascii=False, indent=2),
                                   encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
