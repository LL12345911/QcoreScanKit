#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""整理 QcoreScanKit/TestImages 并合并 testImage_water 水印样本。

用法：
    python3 Scripts/organize_test_images.py
    python3 Scripts/organize_test_images.py --dry-run
    python3 Scripts/organize_test_images.py --source testImage_water --test-images TestImages

目录约定：
    TestImages/
      QR/                       53 张二维码测试图 + manifest.json
      OneD/                     一维码测试图 + manifest.json
      TwoD/                     二维码/堆叠码（PDF417、Data Matrix、Aztec）测试图 + manifest.json
      MaxiCode/                 5 张 MaxiCode 测试图
      Watermark/
        Carrier/                水印载体图（watermark_carrier*）
        Photos/                 实拍照片水印样本（来自 testImage_water）
        QR/                     二维码截图水印样本（来自 testImage_water）
        manifest.json           水印测试图清单（含尺寸、分类、SHA-256）
        CATALOG.md              水印测试图缩略图总览

脚本可重复执行：已经归类或已合并的文件会跳过；若目标位置存在同名但内容不同的文件，
会直接报错退出，不会覆盖。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import struct
import subprocess
import sys
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Tuple

REPO_ROOT = Path(__file__).resolve().parent.parent

QR_ROOT_RE = re.compile(r"^\d{2}_.+\.(?:png|jpe?g)$", re.IGNORECASE)
MAXICODE_ROOT_RE = re.compile(r"^maxicode_.+\.png$", re.IGNORECASE)
CARRIER_ROOT_RE = re.compile(r"^watermark_carrier.*\.(?:png|jpe?g)$", re.IGNORECASE)

# testImage_water 中确认是二维码截图的 5 个文件（其余 53 个为实拍照片样本）。
WATERMARK_QR_NAMES = {
    "E19C1166-C180-4F49-AA8E-ED504D0F4035_4_5005_c.jpeg",
    "733AB64B-9D32-40EC-8BD5-E473FE3A4780_4_5005_c.jpeg",
    "B37359D5-574D-4C59-BFA5-D2621EFC4E4D_4_5005_c.jpeg",
    "13703B00-0433-4578-8A54-9B8A8BCA3A86_1_105_c.jpeg",
    "A3ED3341-1351-4766-A51B-948796BF33D9_1_105_c.jpeg",
}


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _png_size(data: bytes) -> Optional[Tuple[int, int]]:
    if len(data) >= 24 and data[:8] == b"\x89PNG\r\n\x1a\n" and data[12:16] == b"IHDR":
        width, height = struct.unpack(">II", data[16:24])
        return int(width), int(height)
    return None


def _jpeg_size(data: bytes) -> Optional[Tuple[int, int]]:
    if len(data) < 4 or data[:2] != b"\xff\xd8":
        return None
    i = 2
    n = len(data)
    while i + 3 < n:
        if data[i] != 0xFF:
            i += 1
            continue
        while i < n and data[i] == 0xFF:
            i += 1
        if i >= n:
            break
        marker = data[i]
        i += 1
        if marker in (0xD8, 0xD9) or 0xD0 <= marker <= 0xD7:
            continue
        if i + 1 >= n:
            break
        seg_len = struct.unpack(">H", data[i:i + 2])[0]
        if seg_len < 2 or i + seg_len > n:
            break
        if marker in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7,
                      0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
            if i + 7 < n:
                height, width = struct.unpack(">HH", data[i + 3:i + 7])
                return int(width), int(height)
            break
        i += seg_len
    return None


def _sips_size(path: Path) -> Optional[Tuple[int, int]]:
    sips = shutil.which("sips")
    if not sips:
        return None
    try:
        out = subprocess.check_output(
            [sips, "-g", "pixelWidth", "-g", "pixelHeight", str(path)],
            stderr=subprocess.DEVNULL,
            text=True,
        )
    except (OSError, subprocess.CalledProcessError):
        return None
    width = re.search(r"pixelWidth:\s*(\d+)", out)
    height = re.search(r"pixelHeight:\s*(\d+)", out)
    if width and height:
        return int(width.group(1)), int(height.group(1))
    return None


def image_size(path: Path) -> Tuple[Optional[int], Optional[int]]:
    try:
        with path.open("rb") as fh:
            head = fh.read(512 * 1024)
    except OSError:
        return None, None
    size = _png_size(head) or _jpeg_size(head) or _sips_size(path)
    if size is None:
        return None, None
    return size


def image_format(path: Path) -> str:
    ext = path.suffix.lower().lstrip(".")
    if ext == "jpg":
        return "jpeg"
    return ext


def move_file(src: Path, dst: Path, dry_run: bool) -> str:
    """将 src 移动到 dst；重复执行时幂等。返回 moved / already / duplicate_source / noop。"""
    if not src.exists():
        return "noop"
    if src.resolve() == dst.resolve():
        return "already"
    if dst.exists():
        if dst.is_file() and sha256_file(dst) == sha256_file(src):
            if not dry_run:
                src.unlink()
            return "duplicate_source"
        raise RuntimeError(
            f"目标文件已存在且内容不同，拒绝覆盖：{dst}（来源 {src}）"
        )
    if dry_run:
        return "moved"
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.move(str(src), str(dst))
    return "moved"


def classify_root(test_images: Path, dry_run: bool) -> List[Tuple[str, str, str]]:
    actions: List[Tuple[str, str, str]] = []
    if not test_images.is_dir():
        return actions
    qr_dir = test_images / "QR"
    maxicode_dir = test_images / "MaxiCode"
    carrier_dir = test_images / "Watermark" / "Carrier"
    for entry in sorted(test_images.iterdir()):
        if not entry.is_file():
            continue
        name = entry.name
        if name == ".DS_Store":
            continue
        if QR_ROOT_RE.match(name) or name == "manifest.json":
            # 根目录 manifest.json 为 QR 清单，随 QR 图片一起归档。
            status = move_file(entry, qr_dir / name, dry_run)
            actions.append((name, f"QR/{name}", status))
        elif MAXICODE_ROOT_RE.match(name):
            status = move_file(entry, maxicode_dir / name, dry_run)
            actions.append((name, f"MaxiCode/{name}", status))
        elif CARRIER_ROOT_RE.match(name):
            status = move_file(entry, carrier_dir / name, dry_run)
            actions.append((name, f"Watermark/Carrier/{name}", status))
    return actions


def merge_watermark_source(source: Path, test_images: Path, dry_run: bool) -> List[Tuple[str, str, str]]:
    actions: List[Tuple[str, str, str]] = []
    if not source.is_dir():
        return actions
    watermark_dir = test_images / "Watermark"
    for entry in sorted(source.iterdir()):
        if not entry.is_file():
            continue
        if entry.name == ".DS_Store":
            if not dry_run:
                entry.unlink()
            continue
        sub = "QR" if entry.name in WATERMARK_QR_NAMES else "Photos"
        dst = watermark_dir / sub / entry.name
        status = move_file(entry, dst, dry_run)
        actions.append((entry.name, f"Watermark/{sub}/{entry.name}", status))
    if not dry_run:
        remaining = [p for p in source.iterdir() if p.name != ".DS_Store"]
        if not remaining:
            shutil.rmtree(source, ignore_errors=True)
    return actions


def manifest_entry(watermark_dir: Path, sub: str, path: Path) -> Dict[str, object]:
    width, height = image_size(path)
    category = {
        "Carrier": "carrier",
        "Photos": "photo",
        "QR": "qr_screenshot",
    }[sub]
    note = ""
    if sub == "Carrier":
        note = "水印算法合成载体图，用于基础提取回归"
    elif sub == "QR":
        if width == 180 and height == 180:
            note = "二维码截图，小尺寸边界样本"
        elif width and height and width * height <= 10000:
            note = "二维码截图，极小尺寸（容量不足时跳过）"
        else:
            note = "二维码截图，水印载体样本"
    else:
        note = "实拍照片水印载体样本"
    return {
        "file": f"{sub}/{path.name}",
        "category": category,
        "format": image_format(path),
        "width": width,
        "height": height,
        "size_bytes": path.stat().st_size,
        "sha256": sha256_file(path),
        "note": note,
    }


def write_manifest_and_catalog(test_images: Path, dry_run: bool) -> List[Dict[str, object]]:
    watermark_dir = test_images / "Watermark"
    entries: List[Dict[str, object]] = []
    groups = [("Carrier", "载体图"), ("Photos", "实拍照片"), ("QR", "二维码截图")]
    for sub, _ in groups:
        sub_dir = watermark_dir / sub
        if not sub_dir.is_dir():
            continue
        for path in sorted(sub_dir.iterdir(), key=lambda p: p.name):
            if not path.is_file() or path.name == ".DS_Store":
                continue
            entries.append(manifest_entry(watermark_dir, sub, path))

    counts = {sub: sum(1 for e in entries if e["file"].startswith(sub + "/")) for sub, _ in groups}
    if not dry_run:
        watermark_dir.mkdir(parents=True, exist_ok=True)
        (watermark_dir / "manifest.json").write_text(
            json.dumps(entries, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        lines = [
            "# 水印测试图总览",
            "",
            "本目录汇总水印码回归测试图片。数据来源：各子目录实际文件与 `Watermark/manifest.json`。",
            "",
            "文件由 `Scripts/organize_test_images.py` 自动生成，请勿手工维护路径表。",
            "",
            f"- 总览：载体图 {counts['Carrier']} 张 + 实拍照片 {counts['Photos']} 张 + 二维码截图 {counts['QR']} 张，共 **{len(entries)} 张**。",
            "- 文件尺寸、SHA-256 与机器可读分类见 [`manifest.json`](manifest.json)。",
            "- 校验命令见 [`../README.md`](../README.md)，全量水印回归脚本为 `Scripts/run_watermark_test_images.m`。",
            "",
        ]
        for idx, (sub, title) in enumerate(groups, start=1):
            group_entries = [e for e in entries if str(e["file"]).startswith(sub + "/")]
            lines += [f"## {idx}、{title}（{len(group_entries)} 张）", ""]
            lines += [
                "| 图片 | 文件 | 尺寸 | 分类 | 说明 |",
                "| --- | --- | --- | --- | --- |",
            ]
            for e in group_entries:
                rel = str(e["file"])
                width = e["width"] if e["width"] is not None else "?"
                height = e["height"] if e["height"] is not None else "?"
                lines.append(
                    f"| <img src=\"{rel}\" width=\"140\" alt=\"{rel}\"> | `{rel}` | {width}×{height} | `{e['category']}` | {e['note']} |"
                )
            lines.append("")
        (watermark_dir / "CATALOG.md").write_text("\n".join(lines), encoding="utf-8")
    return entries


def main() -> int:
    parser = argparse.ArgumentParser(description="整理 TestImages 并合并 testImage_water")
    parser.add_argument("--test-images", default=str(REPO_ROOT / "TestImages"),
                        help="TestImages 目录（默认仓库下 TestImages）")
    parser.add_argument("--source", default=str(REPO_ROOT / "testImage_water"),
                        help="待合并的 testImage_water 目录")
    parser.add_argument("--dry-run", action="store_true", help="只打印计划，不移动/写出文件")
    args = parser.parse_args()

    test_images = Path(args.test_images).resolve()
    source = Path(args.source).resolve()
    actions = classify_root(test_images, args.dry_run)
    actions += merge_watermark_source(source, test_images, args.dry_run)
    entries = write_manifest_and_catalog(test_images, args.dry_run)

    moved = [a for a in actions if a[2] in ("moved", "duplicate_source")]
    print(f"TestImages: {test_images}")
    print(f"source: {source} ({'dry-run' if args.dry_run else 'execute'})")
    for src_name, dst_name, status in moved:
        print(f"  [{status}] {src_name} -> {dst_name}")
    if not moved:
        print("  文件已全部归类，无需移动。")
    counts = {}
    for e in entries:
        counts[e["category"]] = counts.get(e["category"], 0) + 1
    print("Watermark manifest 统计: " + ", ".join(f"{k}={v}" for k, v in sorted(counts.items())))
    print(f"Watermark manifest 总数: {len(entries)}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except RuntimeError as exc:
        print(f"错误: {exc}", file=sys.stderr)
        sys.exit(1)