#!/usr/bin/env python3
"""水印性能基准：嵌入/提取/恢复耗时，输出机器可读 JSON，便于比较改动前后。

用法：
    python scripts/benchmark_watermark.py                 # 默认三档尺寸 + 一张实拍
    python scripts/benchmark_watermark.py --json out.json # 同时写入 JSON 文件
    python scripts/benchmark_watermark.py --repeat 3      # 每项重复取中位数
"""

from __future__ import annotations

import argparse
import json
import platform
import statistics
import sys
import time
from pathlib import Path

from PIL import Image

PYTHON_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PYTHON_ROOT))

from qcore_watermark import blind, watermark  # noqa: E402
from qcore_watermark.errors import WatermarkOptions  # noqa: E402

SIZES = ((600, 600), (1080, 1920), (2000, 2000))
PHOTO_DIR = PYTHON_ROOT.parent / "TestImages" / "Watermark" / "Photos"


def _median_ms(fn, repeat: int) -> float:
    samples = []
    for _ in range(repeat):
        started = time.perf_counter()
        fn()
        samples.append((time.perf_counter() - started) * 1000.0)
    return round(statistics.median(samples), 1)


def _bench_size(width: int, height: int, repeat: int) -> dict:
    payload = "Qcore-benchmark-payload"
    dct_opts = WatermarkOptions(algorithm=0)
    dct_image = watermark.create_carrier_image(payload, width, height, dct_opts)
    blind_image = blind.create_carrier_image(payload, width, height, blind.default_options())
    extended_image = watermark.create_carrier_image(payload, width, height, WatermarkOptions(algorithm=1))
    return {
        "size": f"{width}x{height}",
        "dct_embed_ms": _median_ms(lambda: watermark.create_carrier_image(payload, width, height, dct_opts), repeat),
        "dct_extract_ms": _median_ms(lambda: watermark.extract(dct_image), repeat),
        "blind_embed_ms": _median_ms(lambda: blind.create_carrier_image(payload, width, height, blind.default_options()), repeat),
        "blind_extract_ms": _median_ms(lambda: blind.extract(blind_image), repeat),
        "extended_embed_ms": _median_ms(lambda: watermark.create_carrier_image(payload, width, height, WatermarkOptions(algorithm=1)), repeat),
        "extended_extract_ms": _median_ms(lambda: watermark.extract(extended_image), repeat),
    }


def _bench_photo(path: Path, repeat: int) -> dict:
    image = Image.open(path).convert("RGBA")
    if image.width * image.height > 4_000_000:
        image.thumbnail((2000, 2000))
    payload = "Qcore-benchmark-photo"
    watermarked = watermark.embed_image(image, payload, WatermarkOptions(algorithm=1))
    return {
        "photo": path.name,
        "size": f"{image.width}x{image.height}",
        "extended_embed_ms": _median_ms(lambda: watermark.embed_image(image, payload, WatermarkOptions(algorithm=1)), repeat),
        "extended_extract_ms": _median_ms(lambda: watermark.extract(watermarked), repeat),
        "no_watermark_extract_ms": _median_ms(lambda: watermark.extract(image, error_on_failure=False), repeat),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="水印性能基准")
    parser.add_argument("--json", type=Path, help="同时写入 JSON 文件")
    parser.add_argument("--repeat", type=int, default=1, help="每项重复次数，取中位数")
    args = parser.parse_args()

    report = {
        "platform": platform.platform(),
        "python": platform.python_version(),
        "sizes": [_bench_size(w, h, args.repeat) for w, h in SIZES],
        "photos": [],
    }
    photos = sorted(PHOTO_DIR.glob("*.jpeg"))[:2]
    for photo in photos:
        report["photos"].append(_bench_photo(photo, args.repeat))

    print(json.dumps(report, ensure_ascii=False, indent=2))
    if args.json:
        args.json.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"[写入] {args.json}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
