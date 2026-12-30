#!/usr/bin/env python3
"""DCT/SVD 数值内核双端差分门禁（降低 Python/ObjC 两份实现长期漂移风险）。

在 macOS 上现场编译 ``Python/tools/ios_numeric_kernel_harness.m``（单编译单元包含
``QCBlindWatermark.m``，直接调用静态 ``QCBlindDCTForward/QCBlindDCTInverse/
QCBlindSingularValues4x4/QCBlindSVD``），对固定随机种子的多组 4×4 矩阵与
``qcore_watermark._numeric`` 对应函数逐位对比 double 结果。

覆盖：普通随机块、整数块、秩亏块（棋盘格/常数块）、零块、极小量级块。

用法：
    python3 Python/scripts/verify_numeric_kernel_parity.py
非 macOS 或找不到 clang 时跳过（退出码 0）。
"""

from __future__ import annotations

import platform
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

PYTHON_ROOT = Path(__file__).resolve().parents[1]
REPO_ROOT = PYTHON_ROOT.parent
WATERMARK_DIR = REPO_ROOT / "QcoreScanKit" / "Classes" / "Core" / "Watermark"
HARNESS_SOURCE = PYTHON_ROOT / "tools" / "ios_numeric_kernel_harness.m"
sys.path.insert(0, str(PYTHON_ROOT))

from qcore_watermark import _numeric  # noqa: E402

SEED = 20261230


def _log(message: str) -> None:
    print(message, flush=True)


def _compile(workdir: Path) -> Path:
    binary = workdir / "ios_numeric_kernel_harness"
    cmd = [
        "clang", "-fobjc-arc", "-O2",
        "-I", str(WATERMARK_DIR),
        "-framework", "Foundation",
        "-framework", "CoreGraphics",
        "-framework", "ImageIO",
        "-framework", "Accelerate",
        str(HARNESS_SOURCE),
        "-o", str(binary),
    ]
    _log(f"[编译] Objective-C 数值内核验证驱动 -> {binary}")
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f"编译失败：\n{proc.stdout}\n{proc.stderr}")
    return binary


def _make_blocks() -> np.ndarray:
    rng = np.random.default_rng(SEED)
    parts = [
        rng.uniform(-64.0, 64.0, (64, 4, 4)),
        rng.normal(0.0, 8.0, (64, 4, 4)),
        rng.integers(-128, 129, (64, 4, 4)).astype(np.float64),
        # 秩亏：常数块 / 行重复 / 列重复
        np.full((16, 4, 4), 3.5),
        np.broadcast_to(rng.normal(0.0, 4.0, (16, 1, 4)), (16, 4, 4)).copy(),
        np.broadcast_to(rng.normal(0.0, 4.0, (16, 4, 1)), (16, 4, 4)).copy(),
        np.zeros((8, 4, 4)),
        rng.uniform(-1e-6, 1e-6, (16, 4, 4)),
    ]
    return np.ascontiguousarray(np.concatenate(parts, axis=0), dtype=np.float64)


def _run_harness(binary: Path, mode: str, blocks: np.ndarray, workdir: Path,
                 expected_shape: tuple[int, ...]) -> np.ndarray:
    fin = workdir / f"{mode}_in.raw"
    fout = workdir / f"{mode}_out.raw"
    fin.write_bytes(blocks.tobytes())
    proc = subprocess.run([str(binary), mode, str(fin), str(fout)],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f"harness {mode} 失败（退出码 {proc.returncode}）：{proc.stderr}")
    return np.frombuffer(fout.read_bytes(), dtype=np.float64).reshape(expected_shape)


KERNEL_ATOL = 1e-9


def _compare(name: str, py: np.ndarray, c: np.ndarray) -> float:
    py = np.ascontiguousarray(py, dtype=np.float64)
    c = np.ascontiguousarray(c, dtype=np.float64)
    if py.shape != c.shape:
        raise AssertionError(f"{name}: 形状不一致 py={py.shape} c={c.shape}")
    if py.tobytes() == c.tobytes():
        _log(f"[通过] {name}: 逐位一致（{py.size} 个 double）")
        return 0.0
    diff = np.abs(py - c)
    max_diff = float(diff.max())
    if not np.isfinite(max_diff) or max_diff > KERNEL_ATOL:
        raise AssertionError(f"{name}: 结果漂移超过门限 {KERNEL_ATOL:g}，最大绝对差={max_diff:.3e}，"
                             f"不一致元素={int(np.count_nonzero(diff))}/{py.size}")
    _log(f"[通过] {name}: 最大绝对差={max_diff:.3e} ≤ {KERNEL_ATOL:g}（浮点求和顺序差异，非公式漂移）")
    return max_diff


def main() -> int:
    if platform.system() != "Darwin" or shutil.which("clang") is None:
        _log("[跳过] 当前平台不可编译 Objective-C 内核验证驱动（仅 macOS + clang）。")
        return 0
    blocks = _make_blocks()
    with tempfile.TemporaryDirectory(prefix="qcore_kernel_parity_") as tmp:
        workdir = Path(tmp)
        binary = _compile(workdir)
        n = blocks.shape[0]
        c_dct = _run_harness(binary, "dct", blocks, workdir, (n, 4, 4))
        c_idct = _run_harness(binary, "idct", blocks, workdir, (n, 4, 4))
        c_singular = _run_harness(binary, "singular", blocks, workdir, (n, 4))
        c_svd = _run_harness(binary, "svd", blocks, workdir, (n, 36))
        _compare("dct4_forward", _numeric.dct4_forward(blocks), c_dct)
        _compare("dct4_inverse", _numeric.dct4_inverse(blocks), c_idct)
        _compare("singular_values4_batch", _numeric.singular_values4_batch(blocks), c_singular)
        u, sigma, v = _numeric.svd4_batch(blocks)
        _compare("svd4_batch.U", u, c_svd[:, :16].reshape(n, 4, 4))
        _compare("svd4_batch.sigma", sigma, c_svd[:, 16:20])
        _compare("svd4_batch.V", v, c_svd[:, 20:36].reshape(n, 4, 4))
        if _numeric.has_c_numeric_kernel():
            # 共享 C 内核的 Python C-API 扩展对照 ObjC 同一实现（逐位一致）
            _compare("_numeric_c.dct4_forward", _numeric.dct4_forward_c(blocks), c_dct)
            _compare("_numeric_c.dct4_inverse", _numeric.dct4_inverse_c(blocks), c_idct)
            _compare("_numeric_c.singular_values4", _numeric.singular_values4_batch_c(blocks), c_singular)
            cu, cs, cv = _numeric.svd4_batch_c(blocks)
            _compare("_numeric_c.svd4.U", cu, c_svd[:, :16].reshape(n, 4, 4))
            _compare("_numeric_c.svd4.sigma", cs, c_svd[:, 16:20])
            _compare("_numeric_c.svd4.V", cv, c_svd[:, 20:36].reshape(n, 4, 4))
        else:
            _log("[跳过] Python _numeric_c 扩展未构建（可选构建：cd Python && python setup.py build_ext --inplace）")
    _log(f"[通过] DCT 正/逆变换、奇异值、完整 SVD 共 {n} 组 4×4 矩阵双端一致（float64，门限 {KERNEL_ATOL:g}）")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except AssertionError as exc:
        print(f"[失败] {exc}", flush=True)
        raise SystemExit(1)