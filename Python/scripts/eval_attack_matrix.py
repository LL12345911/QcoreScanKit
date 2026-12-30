#!/usr/bin/env python3
"""水印攻击矩阵评测：BER / 提取成功率 / SSIM × JPEG / 亮度 / 缩放 / 旋转 / 复合攻击。

用途：
- 量化现有 RS 纠错 + 重复投票的余量（raw BER 与帧提取成功率对照）；
- 覆盖平滑/纹理/棋盘格/高频条纹/近纯黑白等极端样本；
- 可选 --ios-check：固定种子载体双端嵌入像素级一致性（DCT 逐字节、盲水印 ±16 容差）。

用法：
    python scripts/eval_attack_matrix.py                    # 默认矩阵
    python scripts/eval_attack_matrix.py --quick            # 600x600 快速子集
    python scripts/eval_attack_matrix.py --json out.json    # 结果留档
    python scripts/eval_attack_matrix.py --ios-check        # 追加跨端像素一致性检查

指标说明：
- ber_plain / ber_weighted：raw 512-bit 自由水印经攻击后的逐比特错误率
  （软投票 >0.5 判决，未含 RS 纠错；weighted 为块质量加权投票）。
- frame_ok：含 RS 纠错与几何回退的完整提取链是否恢复出原载荷。
- ssim：载体与攻击图的 8×8 非重叠窗口平均 SSIM（亮度通道，缩放攻击先 resize 回原尺寸）。
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image

PYTHON_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PYTHON_ROOT))

from qcore_watermark import blind, watermark  # noqa: E402
from qcore_watermark._image import load_image  # noqa: E402
from qcore_watermark.errors import BlindWatermarkOptions, WatermarkOptions  # noqa: E402

PAYLOAD = "QcoreScanKit-攻击矩阵-2026"
RAW_BITS_SEED = 20261230
RAW_BIT_COUNT = 512
SAMPLE_SEED = 42


# ---------------------------------------------------------------------------
# 样本生成（固定种子，可复现）
# ---------------------------------------------------------------------------

def _gradient_region(arr: np.ndarray, rows: int) -> None:
    w = arr.shape[1]
    grad = np.linspace(0, 255, w, dtype=np.uint8)
    arr[:rows, :, 0] = grad[None, :]
    arr[:rows, :, 1] = grad[None, :]
    arr[:rows, :, 2] = grad[None, :]


def make_samples(width: int, height: int) -> dict[str, Image.Image]:
    rng = np.random.default_rng(SAMPLE_SEED)
    samples: dict[str, Image.Image] = {}
    # 类照片：随机噪声 + 顶部平滑渐变（覆盖纹理与平滑块两类分支）
    photo = rng.integers(0, 256, (height, width, 3), dtype=np.uint8)
    _gradient_region(photo, height // 3)
    samples["photo_like"] = Image.fromarray(photo)
    # 纯平滑渐变
    smooth = np.zeros((height, width, 3), dtype=np.uint8)
    _gradient_region(smooth, height)
    samples["smooth"] = Image.fromarray(smooth)
    # 棋盘格（8×8 与 16×16，对齐/错开 DCT 块边界）
    yy, xx = np.mgrid[0:height, 0:width]
    for cell in (8, 16):
        board = (((yy // cell) + (xx // cell)) % 2 * 255).astype(np.uint8)
        samples[f"checker{cell}"] = Image.fromarray(np.stack([board] * 3, axis=-1))
    # 高频条纹（1/2/4 像素周期）
    for period in (1, 2, 4):
        stripe = ((xx // period) % 2 * 255).astype(np.uint8)
        samples[f"stripe{period}"] = Image.fromarray(np.stack([stripe] * 3, axis=-1))
    # 近纯黑 / 近纯白（低方差极端亮度）
    samples["near_black"] = Image.fromarray(rng.integers(0, 8, (height, width, 3), dtype=np.uint8))
    samples["near_white"] = Image.fromarray(rng.integers(248, 256, (height, width, 3), dtype=np.uint8))
    return samples


# ---------------------------------------------------------------------------
# 攻击
# ---------------------------------------------------------------------------

def _jpeg(img: Image.Image, quality: int) -> Image.Image:
    buf = io.BytesIO()
    img.convert("RGB").save(buf, format="JPEG", quality=quality)
    buf.seek(0)
    return Image.open(buf).convert("RGBA")


def _brightness(img: Image.Image, factor: float) -> Image.Image:
    arr = np.asarray(img.convert("RGB"), dtype=np.float64) * factor
    return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8)).convert("RGBA")


def _scale(img: Image.Image, factor: float) -> Image.Image:
    w, h = img.size
    return img.resize((max(8, int(round(w * factor))), max(8, int(round(h * factor)))),
                      Image.BILINEAR).convert("RGBA")


def _rot90(img: Image.Image, turns: int) -> Image.Image:
    return Image.fromarray(np.rot90(np.asarray(img), turns)).convert("RGBA")


def _resize_to(img: Image.Image, size: tuple[int, int]) -> Image.Image:
    return img.resize(size, Image.BILINEAR).convert("RGBA")


def build_attacks(quick: bool) -> dict:
    """攻击名 -> (攻击函数, 几何对齐函数)。

    对齐函数把攻击图恢复到原尺寸/方向，仅用于 raw BER 测量（帧提取走完整回退链，不用对齐）。
    """
    def scale_attack(factor):
        return (lambda im: _scale(im, factor),
                lambda im, size: _resize_to(im, size))

    def rot_attack(turns):
        return (lambda im: _rot90(im, turns),
                lambda im, size: _rot90(im, (4 - turns) % 4))

    identity = lambda im, size: im  # noqa: E731
    attacks = {
        "jpeg_q50": (lambda im: _jpeg(im, 50), identity),
        "jpeg_q70": (lambda im: _jpeg(im, 70), identity),
        "jpeg_q90": (lambda im: _jpeg(im, 90), identity),
        "bright_+20%": (lambda im: _brightness(im, 1.2), identity),
        "bright_-20%": (lambda im: _brightness(im, 0.8), identity),
        "scale_0.5": scale_attack(0.5),
        "scale_0.75": scale_attack(0.75),
        "scale_1.25": scale_attack(1.25),
        "rot90": rot_attack(1),
        "rot180": rot_attack(2),
        "jpeg70+bright1.1": (lambda im: _brightness(_jpeg(im, 70), 1.1), identity),
        "jpeg60+scale0.75": (lambda im: _scale(_jpeg(im, 60), 0.75),
                             lambda im, size: _resize_to(im, size)),
        "jpeg80+rot90+bright0.9": (lambda im: _brightness(_rot90(_jpeg(im, 80), 1), 0.9),
                                   lambda im, size: _rot90(im, 3)),
    }
    if not quick:
        attacks.update({
            "jpeg_q60": (lambda im: _jpeg(im, 60), identity),
            "jpeg_q80": (lambda im: _jpeg(im, 80), identity),
            "bright_+10%": (lambda im: _brightness(im, 1.1), identity),
            "bright_-10%": (lambda im: _brightness(im, 0.9), identity),
            "scale_0.9": scale_attack(0.9),
            "scale_1.5": scale_attack(1.5),
            "rot270": rot_attack(3),
            "jpeg50+bright0.8+scale0.9": (lambda im: _scale(_brightness(_jpeg(im, 50), 0.8), 0.9),
                                          lambda im, size: _resize_to(im, size)),
        })
    return attacks


# ---------------------------------------------------------------------------
# 指标
# ---------------------------------------------------------------------------

def _luma(arr: np.ndarray) -> np.ndarray:
    return (0.299 * arr[..., 0] + 0.587 * arr[..., 1] + 0.114 * arr[..., 2]).astype(np.float64)


def ssim8(a: Image.Image, b: Image.Image) -> float:
    """8×8 非重叠窗口平均 SSIM（亮度）；尺寸不同时先把 b resize 回 a 的尺寸。"""
    if a.size != b.size:
        b = b.resize(a.size, Image.BILINEAR)
    la = _luma(np.asarray(a.convert("RGB"), dtype=np.float64))
    lb = _luma(np.asarray(b.convert("RGB"), dtype=np.float64))
    h, w = la.shape
    h8, w8 = h // 8 * 8, w // 8 * 8
    ba = la[:h8, :w8].reshape(h8 // 8, 8, w8 // 8, 8).transpose(0, 2, 1, 3).reshape(-1, 64)
    bb = lb[:h8, :w8].reshape(h8 // 8, 8, w8 // 8, 8).transpose(0, 2, 1, 3).reshape(-1, 64)
    ma, mb = ba.mean(axis=1), bb.mean(axis=1)
    va, vb = ba.var(axis=1), bb.var(axis=1)
    cov = ((ba - ma[:, None]) * (bb - mb[:, None])).mean(axis=1)
    c1, c2 = (0.01 * 255) ** 2, (0.03 * 255) ** 2
    s = ((2 * ma * mb + c1) * (2 * cov + c2)) / ((ma ** 2 + mb ** 2 + c1) * (va + vb + c2))
    return float(s.mean())


def psnr(a: Image.Image, b: Image.Image) -> float:
    aa = np.asarray(a.convert("RGB"), dtype=np.float64)
    bb = np.asarray(b.convert("RGB"), dtype=np.float64)
    mse = float(np.mean((aa - bb) ** 2))
    if mse <= 1e-12:
        return 99.0
    return float(10.0 * np.log10(255.0 ** 2 / mse))


def raw_ber(attacked: Image.Image, original_bits: np.ndarray,
            opts: BlindWatermarkOptions) -> tuple[float, float]:
    rgba = load_image(attacked)
    try:
        averages, weighted, _blocks = blind._extract_raw_averages(rgba, len(original_bits), opts)
    except Exception:  # noqa: BLE001  尺寸/容量非法（如大幅缩小）按全错计
        return 1.0, 1.0
    ber_plain = float(np.mean((averages > 0.5).astype(np.uint8) != original_bits))
    ber_weighted = float(np.mean((weighted > 0.5).astype(np.uint8) != original_bits))
    return ber_plain, ber_weighted


# ---------------------------------------------------------------------------
# 跨端像素一致性（可选）
# ---------------------------------------------------------------------------

def ios_pixel_check(workdir: Path) -> list[dict]:
    import importlib.util
    spec = importlib.util.spec_from_file_location("verify_ios_parity",
                                                  PYTHON_ROOT / "scripts" / "verify_ios_parity.py")
    parity = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(parity)
    harness = parity._compile_harness(workdir)
    payload_path = workdir / "payload.txt"
    payload_path.write_text(PAYLOAD, encoding="utf-8")
    results = []
    for w, h in ((600, 600), (1024, 768), (2000, 1500)):
        for algo, cmd in (("dct", "wgen"), ("blind", "bgen")):
            out = workdir / f"ios_{algo}_{w}x{h}.png"
            args = [str(harness), cmd, str(payload_path), str(out), str(w), str(h)]
            if cmd == "wgen":
                args += ["0", "0"]
            else:
                args += ["0"]
            parity._run(args)
            ios_px = np.asarray(Image.open(out).convert("RGBA"), dtype=np.uint8)
            if algo == "dct":
                py_img = watermark.create_carrier_image(PAYLOAD, w, h, WatermarkOptions())
            else:
                py_img = blind.create_carrier_image(PAYLOAD, w, h, BlindWatermarkOptions())
            py_px = np.asarray(py_img.convert("RGBA"), dtype=np.uint8)
            identical = bool(np.array_equal(ios_px, py_px))
            max_diff = int(np.abs(ios_px.astype(np.int16) - py_px.astype(np.int16)).max())
            results.append({
                "algorithm": algo, "size": f"{w}x{h}",
                "pixel_md5_equal": identical,
                "ios_pixel_md5": hashlib.md5(ios_px.tobytes()).hexdigest(),
                "python_pixel_md5": hashlib.md5(py_px.tobytes()).hexdigest(),
                "max_channel_diff": max_diff,
                "within_tolerance": identical if algo == "dct" else max_diff <= 16,
            })
            print(f"[ios-check] {algo} {w}x{h}: 逐字节一致={identical} 最大通道差={max_diff}", flush=True)
    return results


# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------

def main() -> None:
    parser = argparse.ArgumentParser(description="水印攻击矩阵评测")
    parser.add_argument("--json", help="结果 JSON 输出路径")
    parser.add_argument("--quick", action="store_true", help="仅 600x600 与核心攻击子集")
    parser.add_argument("--ios-check", action="store_true", help="追加固定种子载体双端像素一致性检查")
    parser.add_argument("--samples", help="逗号分隔样本名过滤（默认全部）")
    args = parser.parse_args()

    opts = BlindWatermarkOptions(visibility_optimized=True)  # 上传链路默认
    rng = np.random.default_rng(RAW_BITS_SEED)
    original_bits = rng.integers(0, 2, RAW_BIT_COUNT).astype(np.uint8)
    attacks = build_attacks(args.quick)
    sizes = [(600, 600)] if args.quick else [(600, 600), (1024, 768)]
    sample_filter = set(args.samples.split(",")) if args.samples else None

    report: dict = {"payload": PAYLOAD, "raw_bit_count": RAW_BIT_COUNT,
                    "options": "visibility_optimized=True", "samples": []}
    started = time.perf_counter()
    for w, h in sizes:
        for name, img in make_samples(w, h).items():
            if sample_filter and name not in sample_filter:
                continue
            carrier = blind.embed_image(img, PAYLOAD, opts)
            raw_carrier = blind.embed_bits(img, original_bits.tobytes(), opts)
            entry = {"name": name, "size": f"{w}x{h}",
                     "embed_psnr": round(psnr(img, carrier), 2),
                     "embed_ssim": round(ssim8(img, carrier), 4),
                     "attacks": []}
            for attack_name, (attack, align) in attacks.items():
                attacked = attack(carrier)
                result = watermark.extract(attacked, error_on_failure=False)
                frame_ok = result is not None and result.text == PAYLOAD
                aligned_raw = align(attack(raw_carrier), raw_carrier.size)
                ber_plain, ber_weighted = raw_ber(aligned_raw, original_bits, opts)
                row = {"attack": attack_name, "frame_ok": bool(frame_ok),
                       "ber_plain": round(ber_plain, 4), "ber_weighted": round(ber_weighted, 4),
                       "ssim": round(ssim8(carrier, attacked), 4)}
                entry["attacks"].append(row)
            ok_count = sum(1 for r in entry["attacks"] if r["frame_ok"])
            print(f"[{name} {w}x{h}] 嵌入 PSNR={entry['embed_psnr']} SSIM={entry['embed_ssim']} "
                  f"帧提取 {ok_count}/{len(entry['attacks'])}", flush=True)
            report["samples"].append(entry)

    # 大图旋转覆盖（>420 万像素固定帧旋转回退路径）
    if not args.quick and not sample_filter:
        w, h = 2400, 1800
        img = make_samples(w, h)["photo_like"]
        carrier = blind.embed_image(img, PAYLOAD, opts)
        entry = {"name": "photo_like_large", "size": f"{w}x{h}",
                 "embed_psnr": round(psnr(img, carrier), 2),
                 "embed_ssim": round(ssim8(img, carrier), 4), "attacks": []}
        for attack_name in ("rot90", "rot180", "rot270", "jpeg_q70", "jpeg70+bright1.1"):
            attacked = attacks[attack_name][0](carrier)
            result = watermark.extract(attacked, error_on_failure=False)
            entry["attacks"].append({"attack": attack_name,
                                     "frame_ok": bool(result is not None and result.text == PAYLOAD)})
        ok_count = sum(1 for r in entry["attacks"] if r["frame_ok"])
        print(f"[photo_like_large {w}x{h}] 帧提取 {ok_count}/{len(entry['attacks'])}", flush=True)
        report["samples"].append(entry)

    if args.ios_check:
        import tempfile
        with tempfile.TemporaryDirectory(prefix="qcore_attack_ios_") as td:
            report["ios_pixel_check"] = ios_pixel_check(Path(td))

    # 汇总
    summary: dict = {}
    for entry in report["samples"]:
        for row in entry["attacks"]:
            agg = summary.setdefault(row["attack"], {"total": 0, "ok": 0, "ber_sum": 0.0})
            agg["total"] += 1
            agg["ok"] += int(row["frame_ok"])
            agg["ber_sum"] += row.get("ber_weighted", 0.0)
    report["summary"] = {k: {"success_rate": round(v["ok"] / v["total"], 3),
                             "mean_ber_weighted": round(v["ber_sum"] / v["total"], 4),
                             "n": v["total"]} for k, v in summary.items()}
    report["elapsed_sec"] = round(time.perf_counter() - started, 1)
    print("\n=== 按攻击汇总 ===")
    for k, v in report["summary"].items():
        print(f"  {k:28s} 成功率={v['success_rate']:.3f} 平均加权BER={v['mean_ber_weighted']:.4f} (n={v['n']})")
    if args.json:
        Path(args.json).write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"[写入] {args.json}")


if __name__ == "__main__":
    main()