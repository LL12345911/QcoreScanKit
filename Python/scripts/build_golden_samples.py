#!/usr/bin/env python3
"""生成并校验跨端黄金样本 TestImages/Watermark/golden.json。

黄金样本把"固定输入 → 固定像素哈希 / 固定提取结果"固化下来，供 iOS XCTest 与 Python unittest
各自独立对照，任何一端改动导致像素或提取结果漂移都会被本端测试捕获，无需在测试时编译另一端。

- 标准 DCT 载体：两端像素逐字节一致，记录 RGBA 原始字节的 SHA-256（严格匹配）。
- 抗攻击盲水印载体：两端存在 ±1..16 的浮点舍入级差异（SVD/YUV 收敛顺序），
  记录 Python 像素哈希供 Python 严格匹配，iOS 侧只校验提取结果。
- 攻击样本：对每种攻击记录期望提取文本；攻击由 Python 实现生成，iOS 测试直接读取 PNG。

用法：
    python scripts/build_golden_samples.py            # 生成 golden.json 与样本 PNG
    python scripts/build_golden_samples.py --check    # 仅校验现有样本与哈希是否一致
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image

PYTHON_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PYTHON_ROOT))

from qcore_watermark import attack as atk  # noqa: E402
from qcore_watermark import blind, watermark  # noqa: E402
from qcore_watermark.errors import BlindWatermarkOptions, WatermarkOptions  # noqa: E402

GOLDEN_DIR = PYTHON_ROOT.parent / "TestImages" / "Watermark" / "Golden"
GOLDEN_JSON = GOLDEN_DIR / "golden.json"

# (名称, 算法, 宽, 高, 亮度模式, 载荷[, 额外开关])
# 额外开关：frame_ecc（v3 RS 帧）/ saturation_headroom（饱和块余量压缩），用于固化新开关的黄金样本。
CARRIERS = [
    ("dct_256_600", "dct", 600, 600, False, "Qcore-golden-dct-256"),
    ("dct_512_600", "dct", 600, 600, False, "Qcore-golden-dct-512-扩展帧载荷超过二十七字节"),
    ("dct_odd_257", "dct", 257, 193, False, "Qcore-golden-dct-odd"),
    ("blind_256_600", "blind", 600, 600, False, "Qcore-golden-blind-256"),
    ("blind_luma_600", "blind", 600, 600, True, "Qcore-golden-blind-luma"),
    ("blind_ecc_600", "blind", 600, 600, False, "Qcore-golden-blind-ecc-v3", {"frame_ecc": True}),
    ("blind_headroom_600", "blind", 600, 600, False, "Qcore-golden-blind-headroom", {"saturation_headroom": True}),
    ("blind_ecc_headroom_600", "blind", 600, 600, False, "Qcore-golden-blind-ecc+headroom",
     {"frame_ecc": True, "saturation_headroom": True}),
]

# 攻击名称 → (可调用, 参数说明)；攻击后的期望提取文本与原载荷相同。
ATTACKS = [
    ("jpeg90", lambda im: _jpeg(im, 90)),
    ("jpeg70", lambda im: _jpeg(im, 70)),
    ("bright108", lambda im: atk.bright(im, 1.08)),
    ("salt1pct", lambda im: atk.salt_pepper(im, 0.01)),
    ("shelter10", lambda im: atk.shelter(im, 0.1, 10)),
    ("rotate90", lambda im: atk.rotate(im, 90.0)),
]


def _jpeg(image: Image.Image, quality: int) -> Image.Image:
    buf = io.BytesIO()
    image.convert("RGB").save(buf, format="JPEG", quality=quality)
    buf.seek(0)
    return Image.open(buf).convert("RGBA")


def _pixel_sha256(image: Image.Image) -> str:
    rgba = np.asarray(image.convert("RGBA"), dtype=np.uint8)
    return hashlib.sha256(rgba.tobytes()).hexdigest()


def _make_carrier(algo: str, width: int, height: int, luma: bool, payload: str,
                  extra: dict | None = None) -> Image.Image:
    extra = extra or {}
    if algo == "dct":
        return watermark.create_carrier_image(payload, width, height, WatermarkOptions(algorithm=0, **extra))
    opts = BlindWatermarkOptions(luma_only=luma, **extra)
    return blind.create_carrier_image(payload, width, height, opts)


def _extract(image: Image.Image) -> str | None:
    try:
        result = watermark.extract(image, error_on_failure=False)
    except Exception:  # noqa: BLE001
        return None
    return result.text if result is not None else None


def build() -> int:
    GOLDEN_DIR.mkdir(parents=True, exist_ok=True)
    samples = []
    for entry in CARRIERS:
        name, algo, width, height, luma, payload = entry[:6]
        extra = entry[6] if len(entry) > 6 else {}
        image = _make_carrier(algo, width, height, luma, payload, extra)
        png_path = GOLDEN_DIR / f"{name}.png"
        image.save(png_path, format="PNG")
        extracted = _extract(image)
        if extracted != payload:
            print(f"[失败] {name}: 自提取结果 {extracted!r} != {payload!r}")
            return 1
        sample = {
            "name": name,
            "algorithm": algo,
            "width": width,
            "height": height,
            "luma_only": luma,
            "payload": payload,
            "png": png_path.name,
            "pixel_sha256": _pixel_sha256(image),
            "pixel_strict": algo == "dct",
            "options": extra,
            "attacks": [],
        }
        if algo == "blind":
            for attack_name, fn in ATTACKS:
                attacked = fn(image)
                attacked_path = GOLDEN_DIR / f"{name}_{attack_name}.png"
                attacked.save(attacked_path, format="PNG")
                attacked_text = _extract(attacked)
                if attacked_text != payload:
                    print(f"[失败] {name}/{attack_name}: 提取 {attacked_text!r} != {payload!r}")
                    return 1
                sample["attacks"].append({"name": attack_name, "png": attacked_path.name})
        samples.append(sample)
        print(f"[生成] {name} sha256={sample['pixel_sha256'][:16]} 攻击 {len(sample['attacks'])} 项")
    GOLDEN_JSON.write_text(json.dumps({"version": 1, "samples": samples}, ensure_ascii=False, indent=2) + "\n",
                           encoding="utf-8")
    print(f"[完成] 写入 {GOLDEN_JSON}")
    return 0


def check() -> int:
    data = json.loads(GOLDEN_JSON.read_text(encoding="utf-8"))
    failures = 0
    for sample in data["samples"]:
        path = GOLDEN_DIR / sample["png"]
        if not path.exists():
            print(f"[缺失] {path.name}")
            failures += 1
            continue
        image = Image.open(path)
        digest = _pixel_sha256(image)
        if digest != sample["pixel_sha256"]:
            print(f"[哈希不一致] {sample['name']}: {digest[:16]} != {sample['pixel_sha256'][:16]}")
            failures += 1
        text = _extract(image)
        if text != sample["payload"]:
            print(f"[提取不一致] {sample['name']}: {text!r}")
            failures += 1
        for attack in sample["attacks"]:
            attacked_path = GOLDEN_DIR / attack["png"]
            attacked_text = _extract(Image.open(attacked_path))
            if attacked_text != sample["payload"]:
                print(f"[攻击提取不一致] {sample['name']}/{attack['name']}: {attacked_text!r}")
                failures += 1
    if failures:
        print(f"[校验失败] {failures} 项不一致")
        return 1
    print(f"[校验通过] {len(data['samples'])} 个样本全部一致")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="生成/校验水印跨端黄金样本")
    parser.add_argument("--check", action="store_true", help="仅校验现有样本，不重新生成")
    args = parser.parse_args()
    return check() if args.check else build()


if __name__ == "__main__":
    sys.exit(main())
