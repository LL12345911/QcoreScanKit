#!/usr/bin/env python3
"""嵌入画质/可见性客观评估（PSNR / SSIM / 最差局部 SSIM / CSF 加权 DCT 误差）。

用于比较各嵌入开关（默认、adaptive_strength、texture_visibility、frame_ecc、saturation_headroom）的画质代价：
- PSNR：RGB 全图均方误差（dB），越高越不可见。
- SSIM：亮度（Y=0.299R+0.587G+0.114B）8×8 均匀窗 SSIM，1.0 为完全一致。
- SSIM p1：局部 SSIM 图的第 1 百分位，反映最容易被眼睛注意到的局部块。
- CSF-DCT：每 8×8 亮度块差值 DCT 系数按 JPEG 标准亮度量化表（CSF 近似）归一后的平均绝对误差
  （单位：量化步长）。低频权重大、高频权重小，越接近 0 越不可见。

用法：
    python scripts/eval_visibility.py [--json out.json] [--markdown out.md]
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

PYTHON_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PYTHON_ROOT))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from qcore_watermark import blind  # noqa: E402
from qcore_watermark.errors import BlindWatermarkOptions  # noqa: E402

PAYLOAD = "QcoreScanKit-可见性评估-2026"

# JPEG 标准亮度量化表（Annex K），Q(u,v) 越大表示该频率越不敏感；1/Q 作为 CSF 感知权重近似。
JPEG_LUMA_QUANT = np.array([
    [16, 11, 10, 16, 24, 40, 51, 61],
    [12, 12, 14, 19, 26, 58, 60, 55],
    [14, 13, 16, 24, 40, 57, 69, 56],
    [14, 17, 22, 29, 51, 87, 80, 62],
    [18, 22, 37, 56, 68, 109, 103, 77],
    [24, 35, 55, 64, 81, 104, 113, 92],
    [49, 64, 78, 87, 103, 121, 120, 101],
    [72, 92, 95, 98, 112, 100, 103, 99],
], dtype=np.float64)


def _dct_matrix(n: int = 8) -> np.ndarray:
    k = np.arange(n)[:, None]
    i = np.arange(n)[None, :]
    c = np.cos(np.pi * (2 * i + 1) * k / (2 * n))
    c[0, :] *= np.sqrt(1.0 / n)
    c[1:, :] *= np.sqrt(2.0 / n)
    return c


_DCT8 = _dct_matrix(8)


def luma(rgb: np.ndarray) -> np.ndarray:
    rgb = rgb.astype(np.float64)
    return 0.299 * rgb[..., 0] + 0.587 * rgb[..., 1] + 0.114 * rgb[..., 2]


def psnr(a: np.ndarray, b: np.ndarray) -> float:
    d = a.astype(np.float64) - b.astype(np.float64)
    mse = float(np.mean(d * d))
    if mse <= 0.0:
        return 99.0
    return float(10.0 * np.log10(255.0 * 255.0 / mse))


def ssim_map(y1: np.ndarray, y2: np.ndarray, block: int = 8) -> np.ndarray:
    """8×8 均匀窗 SSIM（亮度平面），返回局部图 (H//8, W//8)。"""
    c1 = (0.01 * 255.0) ** 2
    c2 = (0.03 * 255.0) ** 2
    h = (y1.shape[0] // block) * block
    w = (y1.shape[1] // block) * block

    def blocks(y):
        return y[:h, :w].reshape(h // block, block, w // block, block).swapaxes(1, 2).reshape(-1, block * block)

    x = blocks(y1)
    z = blocks(y2)
    mx = x.mean(axis=1)
    mz = z.mean(axis=1)
    vx = x.var(axis=1)
    vz = z.var(axis=1)
    cov = ((x - mx[:, None]) * (z - mz[:, None])).mean(axis=1)
    out = ((2 * mx * mz + c1) * (2 * cov + c2)) / ((mx * mx + mz * mz + c1) * (vx + vz + c2))
    return out.reshape(h // block, w // block)


def csf_dct_error(y1: np.ndarray, y2: np.ndarray) -> float:
    """8×8 亮度块差值 DCT 系数 / JPEG 亮度量化表的平均绝对值（量化步长单位）。"""
    d = y1 - y2
    h = (d.shape[0] // 8) * 8
    w = (d.shape[1] // 8) * 8
    d = d[:h, :w].reshape(h // 8, 8, w // 8, 8).transpose(0, 2, 1, 3)  # (H/8, W/8, 8, 8)
    coef = _DCT8 @ d @ _DCT8.T
    weighted = np.abs(coef) / JPEG_LUMA_QUANT
    return float(weighted.mean())


def measure(original, carrier) -> dict:
    a = np.asarray(original.convert("RGB"), dtype=np.float64)
    b = np.asarray(carrier.convert("RGB"), dtype=np.float64)
    y1, y2 = luma(a), luma(b)
    smap = ssim_map(y1, y2)
    return {
        "psnr": round(psnr(a, b), 2),
        "ssim": round(float(smap.mean()), 4),
        "ssim_p1": round(float(np.percentile(smap, 1)), 4),
        "csf_dct": round(csf_dct_error(y1, y2), 4),
        "max_abs_diff": int(np.max(np.abs(a - b))) if a.shape == b.shape else 255,
    }


OPTION_SETS = [
    ("默认(可见性优化)", dict(visibility_optimized=True)),
    ("+adaptive_strength", dict(visibility_optimized=True, adaptive_strength=True)),
    ("+texture_visibility", dict(visibility_optimized=True, texture_visibility=True)),
    ("+frame_ecc", dict(visibility_optimized=True, frame_ecc=True)),
    ("+saturation_headroom", dict(visibility_optimized=True, saturation_headroom=True)),
    ("+frame_ecc+headroom", dict(visibility_optimized=True, frame_ecc=True, saturation_headroom=True)),
]
SAMPLE_NAMES = ["photo_like", "smooth", "stripe4", "checker16", "near_white"]


def build_report() -> dict:
    import eval_attack_matrix as ev

    samples = ev.make_samples(600, 600)
    results = {}
    for name in SAMPLE_NAMES:
        src = samples[name]
        results[name] = {}
        for label, kwargs in OPTION_SETS:
            carrier = blind.embed_image(src, PAYLOAD, BlindWatermarkOptions(**kwargs))
            results[name][label] = measure(src, carrier)
    return {"payload": PAYLOAD, "samples": results}


def to_markdown(data: dict) -> str:
    lines = ["# 嵌入画质/可见性客观评估\n",
             f"- 载荷：`{data['payload']}`；样本 600×600（photo_like / smooth / stripe4 / checker16 / near_white）。",
             "- 指标：PSNR(dB，越高越好) / SSIM(亮度 8×8 窗，1.0 最好) / SSIM p1(最差局部块) / CSF-DCT(感知加权误差，越小越好)。",
             "- 选项均以 `visibility_optimized=True` 为基线（上传链路默认）。\n"]
    for name, sets in data["samples"].items():
        lines.append(f"## {name}\n")
        lines.append("| 选项 | PSNR | SSIM | SSIM p1 | CSF-DCT | 最大像素差 |")
        lines.append("|---|---|---|---|---|---|")
        for label, m in sets.items():
            lines.append(f"| {label} | {m['psnr']} | {m['ssim']} | {m['ssim_p1']} | {m['csf_dct']} | {m['max_abs_diff']} |")
        lines.append("")
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description="嵌入画质/可见性客观评估")
    parser.add_argument("--json", default="")
    parser.add_argument("--markdown", default="")
    args = parser.parse_args()
    data = build_report()
    md = to_markdown(data)
    print(md)
    if args.json:
        Path(args.json).write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    if args.markdown:
        Path(args.markdown).write_text(md + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())