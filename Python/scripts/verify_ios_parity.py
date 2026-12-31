#!/usr/bin/env python3
"""QcoreScanKit 水印 iOS ↔ Python 跨端一致性验证脚本。

用途：
1. 校验 Objective-C `QCCarrierRender.h` 与 Python `qcore_watermark/_carrier.py`
   生成的三种载体像素逐字节一致；
2. 在 macOS 上自动编译 `Python/tools/ios_watermark_harness.m`，验证标准 DCT、
   盲水印固定帧、扩展自由帧、JPEG 重编码在 iOS → Python 与 Python → iOS
   两个方向都能完整生成并提取。

用法：
    python3 Python/scripts/verify_ios_parity.py
    python3 Python/scripts/verify_ios_parity.py --keep-temp   # 保留临时产物便于排查

非 macOS 或找不到 clang 时脚本会提示并跳过（退出码 0）。
"""

from __future__ import annotations

import argparse
import base64
import json
import platform
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Optional

import numpy as np
from PIL import Image, ImageDraw

PYTHON_ROOT = Path(__file__).resolve().parents[1]
REPO_ROOT = PYTHON_ROOT.parent
WATERMARK_DIR = REPO_ROOT / "QcoreScanKit" / "Classes" / "Core" / "Watermark"
HARNESS_SOURCE = PYTHON_ROOT / "tools" / "ios_watermark_harness.m"
sys.path.insert(0, str(PYTHON_ROOT))

from qcore_watermark import _carrier, blind, watermark  # noqa: E402
from qcore_watermark.errors import BlindWatermarkOptions, WatermarkOptions  # noqa: E402


def _log(message: str) -> None:
    print(message, flush=True)


def _run(cmd: list[str], *, capture: bool = True) -> str:
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if proc.returncode != 0:
        raise RuntimeError(
            f"命令失败（退出码 {proc.returncode}）：{' '.join(cmd)}\nstdout: {proc.stdout}\nstderr: {proc.stderr}"
        )
    return proc.stdout.strip() if capture else ""


def _compile_harness(workdir: Path) -> Path:
    binary = workdir / "ios_watermark_harness"
    sources = [
        HARNESS_SOURCE,
        WATERMARK_DIR / "QCBlindWatermark.m",
        WATERMARK_DIR / "QCBlindWatermarkAttack.m",
        WATERMARK_DIR / "QCBlindWatermarkRecovery.m",
        WATERMARK_DIR / "QCWatermark.m",
    ]
    cmd = [
        "clang", "-fobjc-arc", "-O2",
        "-I", str(WATERMARK_DIR),
        "-framework", "Foundation",
        "-framework", "CoreGraphics",
        "-framework", "ImageIO",
        "-framework", "Accelerate",
        *[str(s) for s in sources],
        "-o", str(binary),
    ]
    _log(f"[编译] Objective-C 跨端验证驱动 -> {binary}")
    _run(cmd)
    return binary


def _write_payload(workdir: Path, name: str, payload: str) -> Path:
    path = workdir / f"{name}.txt"
    path.write_text(payload, encoding="utf-8")
    return path


def _rgba_pixels(path: Path) -> np.ndarray:
    return np.asarray(Image.open(path).convert("RGBA"), dtype=np.uint8)


def check_carrier_parity(harness: Path, workdir: Path) -> None:
    """校验三种载体像素及空白载体图片逐字节一致。"""
    for width, height in ((320, 240), (600, 600), (257, 193)):
        for kind in (0, 1, 2):
            raw_path = workdir / f"carrier_{kind}_{width}x{height}.raw"
            _run([str(harness), "carrier", str(kind), str(width), str(height), str(raw_path)])
            c_pixels = np.frombuffer(raw_path.read_bytes(), dtype=np.uint8).reshape(height, width, 4)
            py_pixels = _carrier.render_carrier_pixels(width, height, kind)
            if not np.array_equal(c_pixels, py_pixels):
                diff = np.abs(c_pixels.astype(np.int16) - py_pixels.astype(np.int16))
                raise AssertionError(
                    f"载体像素不一致 kind={kind} size={width}x{height}: "
                    f"差异像素={int(np.count_nonzero(diff))}, 最大通道差={int(diff.max())}"
                )
    _log("[通过] 三种载体像素逐字节一致（320x240 / 600x600 / 257x193）")

    blank_path = workdir / "ios_blank.png"
    _run([str(harness), "bblank", "320", "240", str(blank_path)])
    i_pixels = _rgba_pixels(blank_path)
    py_blank = np.asarray(blind.create_blank_carrier_image(320, 240).convert("RGBA"), dtype=np.uint8)
    if not np.array_equal(i_pixels, py_blank):
        raise AssertionError("iOS 空白载体 PNG 与 Python 空白载体像素不一致")
    _log("[通过] 空白载体 PNG 像素逐字节一致（320x240）")


def _ios_wgen(harness: Path, workdir: Path, name: str, payload: str,
              width: int, height: int, algorithm: int, luma: int = 0,
              adaptive: int = 0, texture_vis: int = 0, frame_ecc: int = 0,
              headroom: int = 0, downscale_robust: int = 0) -> Path:
    payload_path = _write_payload(workdir, name, payload)
    out_path = workdir / f"ios_{name}.png"
    _run([str(harness), "wgen", str(payload_path), str(out_path),
          str(width), str(height), str(algorithm), str(luma), str(adaptive), str(texture_vis),
          str(frame_ecc), str(headroom), "0", str(downscale_robust)])
    return out_path


def _ios_bgen(harness: Path, workdir: Path, name: str, payload: str,
              width: int, height: int, luma: int = 0,
              visibility: int = 0, adaptive: int = 0, texture_vis: int = 0,
              frame_ecc: int = 0, headroom: int = 0) -> Path:
    payload_path = _write_payload(workdir, name, payload)
    out_path = workdir / f"ios_{name}.png"
    _run([str(harness), "bgen", str(payload_path), str(out_path),
          str(width), str(height), str(luma), str(visibility), str(adaptive), str(texture_vis),
          str(frame_ecc), str(headroom)])
    return out_path


def _ios_wextract(harness: Path, image_path: Path) -> bytes:
    out = _run([str(harness), "wextract", str(image_path)])
    return base64.b64decode(out)


def _ios_bextract(harness: Path, image_path: Path) -> bytes:
    out = _run([str(harness), "bextract", str(image_path)])
    return base64.b64decode(out)


def check_dct_cross(harness: Path, workdir: Path) -> None:
    payloads = [
        ("dct_short", "Qcore-水印-P2"),
        ("dct_512", "QcoreScanKit-DCT-512-跨端验证-2026-12-26"),
    ]
    for name, payload in payloads:
        expected = payload.encode("utf-8")
        # iOS 生成 → Python 提取
        ios_path = _ios_wgen(harness, workdir, name, payload, 600, 600, 0)
        py_result = watermark.extract(Image.open(ios_path))
        if py_result is None or py_result.text != payload:
            raise AssertionError(f"DCT iOS→Python 提取失败 {name}: {py_result}")
        # Python 生成 → iOS 提取
        py_img = watermark.create_carrier_image(payload, 600, 600, WatermarkOptions())
        py_path = workdir / f"py_{name}.png"
        py_img.save(py_path, format="PNG")
        ios_text = _ios_wextract(harness, py_path)
        if ios_text != expected:
            raise AssertionError(f"DCT Python→iOS 提取失败 {name}: {ios_text!r} != {expected!r}")
    _log("[通过] 标准 DCT 双端双向生成/提取（256-bit 兼容帧 + 512-bit 扩容帧）")


def check_blind_fixed_cross(harness: Path, workdir: Path) -> None:
    payload = "Qcore-盲水印-一致性"
    expected = payload.encode("utf-8")
    ios_path = _ios_bgen(harness, workdir, "blind_fixed", payload, 600, 600)
    py_result = blind.extract(Image.open(ios_path))
    if py_result is None or py_result.payload_data != expected:
        raise AssertionError(f"盲水印固定帧 iOS→Python 提取失败: {py_result}")
    py_img = blind.create_carrier_image(payload, 600, 600, BlindWatermarkOptions())
    py_path = workdir / "py_blind_fixed.png"
    py_img.save(py_path, format="PNG")
    ios_payload = _ios_bextract(harness, py_path)
    if ios_payload != expected:
        raise AssertionError(f"盲水印固定帧 Python→iOS 提取失败: {ios_payload!r}")
    _log("[通过] 抗攻击盲水印固定帧双端双向生成/提取（600x600）")


def check_blind_extended_cross(harness: Path, workdir: Path) -> None:
    metadata = {
        "traceId": "p2-parity-20261226",
        "uploadTime": "2026-12-26T12:00:00+08:00",
        "folder": "uploads/2026/12/parity",
        "note": "跨端水印一致性验证：中文 JSON 紧凑载荷",
    }
    payload = json.dumps(metadata, ensure_ascii=False, separators=(",", ":"), sort_keys=True)
    assert len(payload.encode("utf-8")) > 58
    expected = payload.encode("utf-8")
    ios_path = _ios_wgen(harness, workdir, "blind_extended", payload, 600, 600, 1)
    py_result = watermark.extract(Image.open(ios_path))
    if py_result is None or py_result.text != payload:
        raise AssertionError(f"盲水印扩展帧 iOS→Python 提取失败: {py_result}")
    py_img = watermark.create_carrier_image(payload, 600, 600, WatermarkOptions(algorithm=1))
    py_path = workdir / "py_blind_extended.png"
    py_img.save(py_path, format="PNG")
    ios_payload = _ios_wextract(harness, py_path)
    if ios_payload != expected:
        raise AssertionError(f"盲水印扩展帧 Python→iOS 提取失败: {ios_payload!r}")
    _log("[通过] 盲水印扩展自由帧双端双向生成/提取（中文 JSON，>58 字节）")


def check_p5_on_state(harness: Path, workdir: Path) -> None:
    """P5 画质开关开启态双端对照：DCT 自适应强度逐字节一致；盲水印纹理可见性 ≤16 容差。"""
    import numpy as np

    # 1) 标准 DCT + adaptiveStrength：开启态载体像素必须逐字节一致。
    payload = "Qcore-P5-自适应强度"
    ios_path = _ios_wgen(harness, workdir, "p5_dct_adaptive", payload, 600, 600, 0,
                         adaptive=1)
    py_img = watermark.create_carrier_image(payload, 600, 600, WatermarkOptions(adaptive_strength=True))
    py_path = workdir / "py_p5_dct_adaptive.png"
    py_img.save(py_path, format="PNG")
    a = np.asarray(Image.open(ios_path).convert("RGBA"), dtype=np.int16)
    b = np.asarray(py_img.convert("RGBA"), dtype=np.int16)
    if a.shape != b.shape or not np.array_equal(a, b):
        raise AssertionError("P5 DCT 自适应强度开启态双端载体像素不一致")
    if watermark.extract(Image.open(ios_path)).text != payload:
        raise AssertionError("P5 DCT 自适应强度 iOS→Python 提取失败")
    if _ios_wextract(harness, py_path) != payload.encode("utf-8"):
        raise AssertionError("P5 DCT 自适应强度 Python→iOS 提取失败")

    # 2) 盲水印 visibilityOptimized + textureVisibility：开启态像素差 ≤16（float32 舍入容差）。
    payload2 = "Qcore-P5-纹理可见性"
    ios_path2 = _ios_bgen(harness, workdir, "p5_blind_texvis", payload2, 600, 600,
                          visibility=1, texture_vis=1)
    py_img2 = blind.create_carrier_image(payload2, 600, 600,
                                         BlindWatermarkOptions(visibility_optimized=True, texture_visibility=True))
    py_path2 = workdir / "py_p5_blind_texvis.png"
    py_img2.save(py_path2, format="PNG")
    c = np.asarray(Image.open(ios_path2).convert("RGBA"), dtype=np.int16)
    d = np.asarray(py_img2.convert("RGBA"), dtype=np.int16)
    max_diff = int(np.max(np.abs(c - d))) if c.shape == d.shape else 999
    if max_diff > 16:
        raise AssertionError(f"P5 盲水印纹理可见性开启态双端像素差超限: {max_diff}")
    r1 = blind.extract(Image.open(ios_path2))
    if r1 is None or r1.payload_data != payload2.encode("utf-8"):
        raise AssertionError("P5 盲水印纹理可见性 iOS→Python 提取失败")
    if _ios_bextract(harness, py_path2) != payload2.encode("utf-8"):
        raise AssertionError("P5 盲水印纹理可见性 Python→iOS 提取失败")
    _log(f"[通过] P5 画质开关开启态双端对照（DCT 自适应逐字节一致；盲水印纹理可见性最大差={max_diff}≤16）")


def check_p6_frame_ecc(harness: Path, workdir: Path) -> None:
    """P6 帧级纠错（v3 RS 帧）双端对照：帧字节逐字节一致 + 双向提取 + 旧图兼容。"""
    payload = "Qcore-P6-帧纠错-RS"
    expected = payload.encode("utf-8")
    ios_path = _ios_bgen(harness, workdir, "p6_ecc", payload, 600, 600, frame_ecc=1)
    py_img = blind.create_carrier_image(payload, 600, 600, BlindWatermarkOptions(frame_ecc=True))
    py_path = workdir / "py_p6_ecc.png"
    py_img.save(py_path, format="PNG")
    a = np.asarray(Image.open(ios_path).convert("RGBA"), dtype=np.int16)
    b = np.asarray(py_img.convert("RGBA"), dtype=np.int16)
    max_diff = int(np.max(np.abs(a - b))) if a.shape == b.shape else 999
    if max_diff > 16:
        raise AssertionError(f"P6 帧纠错 v3 帧开启态双端像素差超限: {max_diff}")
    r = blind.extract(Image.open(ios_path))
    if r is None or r.payload_data != expected or r.frame_bits != 512:
        raise AssertionError(f"P6 帧纠错 iOS→Python 提取失败: {r}")
    if _ios_bextract(harness, py_path) != expected:
        raise AssertionError("P6 帧纠错 Python→iOS 提取失败")
    # watermark 上传链路（algorithm=blind + frame_ecc）同样走 v3 帧
    py_wm = watermark.create_carrier_image(payload, 600, 600,
                                           WatermarkOptions(algorithm=1, frame_ecc=True))
    py_wm.save(workdir / "py_p6_wm.png", format="PNG")
    if watermark.extract(py_wm).text != payload:
        raise AssertionError("P6 帧纠错 watermark 上传链路提取失败")
    _log(f"[通过] P6 帧级纠错 v3 RS 帧双端对照（像素差={max_diff}≤16、双向提取、watermark 链路生效）")


def check_p7_saturation_headroom(harness: Path, workdir: Path) -> None:
    """P6/P7 饱和块余量压缩双端对照：棋盘格样本上嵌入像素差 ≤16 + 双向提取。"""
    width, height = 600, 600
    cell = 16
    yy, xx = np.mgrid[0:height, 0:width]
    board = (((yy // cell) + (xx // cell)) % 2 * 255).astype(np.uint8)
    checker = Image.fromarray(np.stack([board] * 3, axis=-1)).convert("RGBA")
    checker_path = workdir / "checker.png"
    checker.save(checker_path, format="PNG")
    payload = "Qcore-P7-饱和余量-棋盘格"
    expected = payload.encode("utf-8")
    payload_path = _write_payload(workdir, "p7_headroom", payload)
    ios_path = workdir / "ios_p7_headroom.png"
    _run([str(harness), "bembed", str(checker_path), str(payload_path), str(ios_path),
          "0", "1", "1"])  # luma=0 frameEcc=1 saturationHeadroom=1
    py_img = blind.embed_image(checker, payload, BlindWatermarkOptions(frame_ecc=True, saturation_headroom=True))
    a = np.asarray(Image.open(ios_path).convert("RGBA"), dtype=np.int16)
    b = np.asarray(py_img.convert("RGBA"), dtype=np.int16)
    max_diff = int(np.max(np.abs(a - b))) if a.shape == b.shape else 999
    if max_diff > 16:
        raise AssertionError(f"P7 饱和余量开启态双端像素差超限: {max_diff}")
    r = blind.extract(Image.open(ios_path))
    if r is None or r.payload_data != expected:
        raise AssertionError("P7 饱和余量 iOS→Python 提取失败")
    if _ios_bextract(harness, ios_path) != expected:
        raise AssertionError("P7 饱和余量 iOS 自提取失败")
    py_path = workdir / "py_p7_headroom.png"
    py_img.save(py_path, format="PNG")
    if _ios_bextract(harness, py_path) != expected:
        raise AssertionError("P7 饱和余量 Python→iOS 提取失败")
    _log(f"[通过] P7 饱和块余量压缩双端对照（棋盘格嵌入像素差={max_diff}≤16、双向提取）")


def check_p8_highlight_headroom(harness: Path, workdir: Path) -> None:
    """阶段C 高光余量软拐点双端对照：高亮渐变样本嵌入像素差 ≤16 + 双向提取。"""
    width, height = 600, 600
    yy, xx = np.mgrid[0:height, 0:width]
    base = np.clip(150.0 + 0.35 * xx + 0.15 * yy, 0, 255)
    rgb = np.stack([base, np.clip(base - 10.0, 0, 255), np.clip(base - 20.0, 0, 255)], axis=-1).astype(np.uint8)
    bright = Image.fromarray(rgb).convert("RGBA")
    bright_path = workdir / "bright.png"
    bright.save(bright_path, format="PNG")
    payload = "Qcore-P8-高光余量-提亮"
    expected = payload.encode("utf-8")
    payload_path = _write_payload(workdir, "p8_highlight", payload)
    ios_path = workdir / "ios_p8_highlight.png"
    # luma=0 frameEcc=1 saturationHeadroom=0 highlightHeadroom=1
    _run([str(harness), "bembed", str(bright_path), str(payload_path), str(ios_path), "0", "1", "0", "1"])
    py_img = blind.embed_image(bright, payload, BlindWatermarkOptions(frame_ecc=True, highlight_headroom=True))
    a = np.asarray(Image.open(ios_path).convert("RGBA"), dtype=np.int16)
    b = np.asarray(py_img.convert("RGBA"), dtype=np.int16)
    max_diff = int(np.max(np.abs(a - b))) if a.shape == b.shape else 999
    if max_diff > 16:
        raise AssertionError(f"P8 高光余量开启态双端像素差超限: {max_diff}")
    r = blind.extract(Image.open(ios_path))
    if r is None or r.payload_data != expected:
        raise AssertionError("P8 高光余量 iOS→Python 提取失败")
    if _ios_bextract(harness, ios_path) != expected:
        raise AssertionError("P8 高光余量 iOS 自提取失败")
    py_path = workdir / "py_p8_highlight.png"
    py_img.save(py_path, format="PNG")
    if _ios_bextract(harness, py_path) != expected:
        raise AssertionError("P8 高光余量 Python→iOS 提取失败")
    _log(f"[通过] P8 高光余量软拐点双端对照（高亮样本像素差={max_diff}≤16、双向提取）")


def check_jpeg_cross(harness: Path, workdir: Path) -> None:
    payload = "Qcore-盲水印-JPEG-跨端"
    expected = payload.encode("utf-8")
    ios_path = _ios_bgen(harness, workdir, "jpeg_blind", payload, 600, 600)
    jpeg_from_ios = workdir / "ios_blind_q90.jpg"
    Image.open(ios_path).convert("RGB").save(jpeg_from_ios, format="JPEG", quality=90)
    py_result = blind.extract(Image.open(jpeg_from_ios))
    if py_result is None or py_result.payload_data != expected:
        raise AssertionError(f"JPEG 重编码后 Python 提取失败: {py_result}")
    ios_payload = _ios_bextract(harness, jpeg_from_ios)
    if ios_payload != expected:
        raise AssertionError(f"JPEG 重编码后 iOS 提取失败: {ios_payload!r}")

    py_img = blind.create_carrier_image(payload, 600, 600, BlindWatermarkOptions())
    py_png = workdir / "py_jpeg_blind.png"
    py_img.save(py_png, format="PNG")
    jpeg_from_py = workdir / "py_blind_q90.jpg"
    py_img.convert("RGB").save(jpeg_from_py, format="JPEG", quality=90)
    ios_payload2 = _ios_bextract(harness, jpeg_from_py)
    if ios_payload2 != expected:
        raise AssertionError(f"Python 生成经 JPEG 后 iOS 提取失败: {ios_payload2!r}")
    py_result2 = blind.extract(Image.open(jpeg_from_py))
    if py_result2 is None or py_result2.payload_data != expected:
        raise AssertionError(f"Python 生成经 JPEG 后 Python 提取失败: {py_result2}")
    _log("[通过] JPEG quality=90 重编码后双端双向提取")


def check_downscale_robust_cross(harness: Path, workdir: Path) -> None:
    """P13 downscaleRobust 双端像素逐字节一致 + 0.5× 下采样双向提取。"""
    payload = "Qcore-下采样鲁棒-2026"
    expected = payload.encode("utf-8")
    ios_path = _ios_wgen(harness, workdir, "downscale_robust", payload, 600, 600,
                         1, frame_ecc=1, downscale_robust=1)
    py_img = watermark.create_carrier_image(
        payload, 600, 600, WatermarkOptions(algorithm=1, frame_ecc=True, downscale_robust=True))
    ios_pixels = np.asarray(Image.open(ios_path).convert("RGBA"), dtype=np.uint8)
    py_pixels = np.asarray(py_img.convert("RGBA"), dtype=np.uint8)
    diff = np.abs(ios_pixels.astype(np.int16) - py_pixels.astype(np.int16))
    max_diff = int(diff.max()) if diff.size else 0
    if max_diff > 16:
        raise AssertionError(
            f"downscaleRobust 双端像素偏差超过盲水印容差 16: 差异像素={int(np.count_nonzero(diff))}, 最大通道差={max_diff}")
    # 未攻击整图：双端通过 0.5× 盒式/缩放回退提取
    if _ios_bextract(harness, ios_path) != expected:
        raise AssertionError("downscaleRobust iOS 整图提取失败")
    if _ios_wextract(harness, ios_path) != expected:
        raise AssertionError("downscaleRobust iOS 顶层提取整图失败")
    py_result = watermark.extract(py_img)
    if py_result is None or py_result.text != payload:
        raise AssertionError(f"downscaleRobust Python 整图提取失败: {py_result}")
    # 0.5× 双线性下采样攻击：双端提取
    att = py_img.resize((300, 300), Image.Resampling.BILINEAR)
    att_path = workdir / "downscale_robust_half.png"
    att.save(att_path, format="PNG")
    if _ios_bextract(harness, att_path) != expected:
        raise AssertionError("downscaleRobust iOS 0.5× 下采样提取失败")
    py_half = watermark.extract(att)
    if py_half is None or py_half.text != payload:
        raise AssertionError(f"downscaleRobust Python 0.5× 下采样提取失败: {py_half}")
    _log(f"[通过] P13 downscaleRobust 双端像素差={max_diff}≤16 + 0.5× 下采样双向提取")


def check_p13_layers_and_geometry(harness: Path, workdir: Path) -> None:
    """P13 iOS 多层叠加入口 + 顶层几何搜索入口双端验证。"""
    dct_payload = "Qcore-P13-DCT层"
    blind_payload = "Qcore-P13-盲水印层"
    # iOS 叠加 → Python 分别提取两层
    blank_path = workdir / "p13_blank.png"
    blind.create_blank_carrier_image(600, 600).save(blank_path, format="PNG")
    dct_path = _write_payload(workdir, "p13_dct", dct_payload)
    blind_payload_path = _write_payload(workdir, "p13_blind", blind_payload)
    ios_layers_path = workdir / "p13_ios_layers.png"
    _run([str(harness), "wlayers", str(blank_path), str(dct_path), str(blind_payload_path),
          str(ios_layers_path)])
    py_results = watermark.extract_layers(Image.open(ios_layers_path))
    py_by_alg = {int(r.algorithm): r.text for r in py_results}
    if py_by_alg.get(0) != dct_payload or py_by_alg.get(1) != blind_payload:
        raise AssertionError(f"iOS 多层叠加后 Python 提取失败: {py_by_alg}")
    # Python 叠加 → iOS 分别提取两层
    py_layers = watermark.embed_layers(
        blind.create_blank_carrier_image(600, 600),
        [watermark.WatermarkLayer(dct_payload, 0), watermark.WatermarkLayer(blind_payload, 1)])
    py_layers_path = workdir / "p13_py_layers.png"
    py_layers.save(py_layers_path, format="PNG")
    lines = [line for line in _run([str(harness), "wlayersextract", str(py_layers_path)]).splitlines() if line]
    ios_by_alg = {int(line.split("\t")[0]): base64.b64decode(line.split("\t")[1]).decode("utf-8")
                  for line in lines}
    if ios_by_alg.get(0) != dct_payload or ios_by_alg.get(1) != blind_payload:
        raise AssertionError(f"Python 多层叠加后 iOS 提取失败: {ios_by_alg}")

    # 几何搜索入口：小幅旋转攻击后 iOS 几何搜索可恢复
    geom_payload = "Qcore-几何搜索"
    geom_img = watermark.create_carrier_image(
        geom_payload, 600, 600, WatermarkOptions(algorithm=1, frame_ecc=True))
    rotated = geom_img.rotate(2.0, resample=Image.Resampling.BICUBIC, expand=False,
                              fillcolor=(255, 255, 255))
    rotated_path = workdir / "p13_rot2.png"
    rotated.save(rotated_path, format="PNG")
    geom_text = base64.b64decode(_run([str(harness), "wgeomsearch", str(rotated_path), "10"])).decode("utf-8")
    if geom_text != geom_payload:
        raise AssertionError(f"iOS 几何搜索入口提取失败: {geom_text!r}")
    _log("[通过] P13 iOS 多层叠加入口 + 几何搜索入口验证")


def _p14_textured(size: int, seed: int = 3) -> Image.Image:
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


def _p14_p2_textured(size: int = 320, seed: int = 3) -> Image.Image:
    """与 tests/test_p14_channel_adaptive_decode.py 同源的纹理样本。"""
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


def check_p14_ios_adaptive_and_reference(harness: Path, workdir: Path) -> None:
    """校验 iOS P2 逐通道自适应提取与 P1 参考图自动配准（默认关闭的新入口）。"""
    # --- P2：Y/U 破坏、仅 V 保留，旧 bextract 失败而 bextract_adaptive 恢复 ---
    p2_payload = "P2-ADAPT-2026"
    p2_dir = workdir / "p14_p2"
    p2_dir.mkdir(exist_ok=True)
    p2_carrier = watermark.embed_image(_p14_p2_textured(320), p2_payload,
                                       WatermarkOptions(algorithm=1))
    carrier_path = p2_dir / "carrier.png"
    p2_carrier.convert("RGB").save(carrier_path)
    clean = _ios_bextract(harness, carrier_path)
    if clean != p2_payload.encode("utf-8"):
        raise AssertionError(f"P14 P2 正常载体提取不一致: {clean!r}")
    clean_adaptive = _run([str(harness), "bextract_adaptive", str(carrier_path)])
    if base64.b64decode(clean_adaptive) != p2_payload.encode("utf-8"):
        raise AssertionError("P14 P2 正常载体自适应入口结果不一致")
    arr = np.asarray(p2_carrier.convert("RGB"), dtype=np.float64)
    r_, g_, b_ = arr[..., 0], arr[..., 1], arr[..., 2]
    u = -0.168736 * r_ - 0.331264 * g_ + 0.5 * b_ + 128.0
    v = 0.5 * r_ - 0.418688 * g_ - 0.081312 * b_ + 128.0
    rng = np.random.default_rng(1)
    y_bad = rng.uniform(30.0, 225.0, r_.shape)
    u_bad = rng.uniform(30.0, 225.0, u.shape)
    r_out = y_bad + 1.402 * (v - 128.0)
    g_out = y_bad - 0.344136 * (u_bad - 128.0) - 0.714136 * (v - 128.0)
    b_out = y_bad + 1.772 * (u_bad - 128.0)
    corrupt = np.clip(np.stack([r_out, g_out, b_out], axis=-1), 0, 255).astype(np.uint8)
    corrupt_path = p2_dir / "corrupt.png"
    Image.fromarray(corrupt, "RGB").save(corrupt_path)
    old_proc = subprocess.run([str(harness), "bextract", str(corrupt_path)],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if old_proc.returncode == 0:
        raise AssertionError("P14 P2 旧提取链未被破坏通道攻击击穿，测试样本无效")
    adaptive_out = _run([str(harness), "bextract_adaptive", str(corrupt_path)])
    if base64.b64decode(adaptive_out) != p2_payload.encode("utf-8"):
        raise AssertionError("P14 P2 自适应入口未恢复被破坏通道样本")

    # --- P1：透视梯形攻击，brecover 基于参考图自动配准后恢复 ---
    p1_payload = "P14-REG-" + "K" * 50
    p1_dir = workdir / "p14_p1"
    p1_dir.mkdir(exist_ok=True)
    carrier = watermark.embed_image(_p14_textured(600), p1_payload,
                                    WatermarkOptions(algorithm=1))
    ref_path = p1_dir / "ref.png"
    carrier.convert("RGB").save(ref_path)
    width = height = 600
    quad = np.asarray([(40, 20), (575, 0), (560, 590), (20, 575)], dtype=np.float64)
    dst = np.asarray([[0, 0], [width - 1, 0], [width - 1, height - 1], [0, height - 1]],
                     dtype=np.float64)
    a_rows = []
    b_vals = []
    for (dx, dy), (sx, sy) in zip(dst, quad):
        a_rows.append([dx, dy, 1, 0, 0, 0, -sx * dx, -sx * dy])
        b_vals.append(sx)
        a_rows.append([0, 0, 0, dx, dy, 1, -sy * dx, -sy * dy])
        b_vals.append(sy)
    coeffs = np.linalg.solve(np.asarray(a_rows), np.asarray(b_vals))
    attacked = carrier.transform((width, height), Image.Transform.PERSPECTIVE,
                                 list(coeffs), resample=Image.Resampling.BILINEAR)
    attacked_path = p1_dir / "attacked.png"
    attacked.convert("RGB").save(attacked_path)
    recovered = _run([str(harness), "brecover", str(attacked_path), str(ref_path)])
    if base64.b64decode(recovered) != p1_payload.encode("utf-8"):
        raise AssertionError("P14 P1 参考图配准恢复结果不一致")
    _log("[通过] P14 iOS P1 参考图自动配准 + P2 逐通道自适应解码验证")


def main() -> int:
    parser = argparse.ArgumentParser(description="QcoreScanKit iOS ↔ Python 水印跨端一致性验证")
    parser.add_argument("--keep-temp", action="store_true", help="保留临时工作目录")
    args = parser.parse_args()

    if platform.system() != "Darwin" or shutil.which("clang") is None:
        _log("[跳过] 当前环境不是 macOS 或未安装 clang，无法编译 Objective-C 跨端验证驱动。")
        return 0

    started = time.time()
    workdir = Path(tempfile.mkdtemp(prefix="qcore_ios_parity_"))
    try:
        harness = _compile_harness(workdir)
        check_carrier_parity(harness, workdir)
        check_dct_cross(harness, workdir)
        check_blind_fixed_cross(harness, workdir)
        check_blind_extended_cross(harness, workdir)
        check_p5_on_state(harness, workdir)
        check_p6_frame_ecc(harness, workdir)
        check_p7_saturation_headroom(harness, workdir)
        check_p8_highlight_headroom(harness, workdir)
        check_jpeg_cross(harness, workdir)
        check_downscale_robust_cross(harness, workdir)
        check_p13_layers_and_geometry(harness, workdir)
        check_p14_ios_adaptive_and_reference(harness, workdir)
        _log(f"全部跨端一致性验证通过，用时 {time.time() - started:.1f}s")
        return 0
    except Exception as exc:  # noqa: BLE001
        _log(f"[失败] {exc}")
        _log(f"临时产物目录：{workdir}")
        if args.keep_temp:
            return 1
        return 1
    finally:
        if not args.keep_temp and 'workdir' in locals():
            shutil.rmtree(workdir, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())