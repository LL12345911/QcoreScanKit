"""数值工具：与 Objective-C 实现逐操作对齐的 DCT / SVD / 置换 / 像素工具。"""

from __future__ import annotations

import math
from typing import Tuple

import numpy as np

MASK64 = 0xFFFFFFFFFFFFFFFF


def mix64(x: int) -> int:
    """splitmix64（对应 QCBlindMix64）。"""
    x = (x + 0x9E3779B97F4A7C15) & MASK64
    x = ((x ^ (x >> 30)) * 0xBF58476D1CE4E5B9) & MASK64
    x = ((x ^ (x >> 27)) * 0x94D049BB133111EB) & MASK64
    return (x ^ (x >> 31)) & MASK64


def next_random(state: int) -> Tuple[int, int]:
    state = mix64((state + 0x9E3779B97F4A7C15) & MASK64)
    return state, state


def build_block_permutation(password_image: int, block_index: int) -> list[int]:
    perm = list(range(16))
    state = ((password_image & 0xFFFFFFFF) << 32) ^ ((block_index & 0xFFFFFFFF) * 0x9E3779B97F4A7C15 & MASK64) ^ 0x51B10C4D3E2A7F19
    state = mix64(state)
    for i in range(15, 0, -1):
        state, r = next_random(state)
        j = r % (i + 1)
        perm[i], perm[j] = perm[j], perm[i]
    return perm


def _mix64_array(x: np.ndarray) -> np.ndarray:
    """向量化 splitmix64（uint64），与 mix64 逐位一致。"""
    x = (x + np.uint64(0x9E3779B97F4A7C15)) & np.uint64(MASK64)
    x = ((x ^ (x >> np.uint64(30))) * np.uint64(0xBF58476D1CE4E5B9)) & np.uint64(MASK64)
    x = ((x ^ (x >> np.uint64(27))) * np.uint64(0x94D049BB133111EB)) & np.uint64(MASK64)
    return (x ^ (x >> np.uint64(31))) & np.uint64(MASK64)


def build_block_permutations(password_image: int, block_indices: np.ndarray) -> np.ndarray:
    """批量生成块内系数置换，返回 (N,16) int64；与 build_block_permutation 逐项一致。"""
    idx = np.asarray(block_indices, dtype=np.uint64).reshape(-1)
    n = int(idx.size)
    if n == 0:
        return np.empty((0, 16), dtype=np.int64)
    pwd = np.uint64(int(password_image) & 0xFFFFFFFF)
    state = ((pwd << np.uint64(32)) ^
             ((idx & np.uint64(0xFFFFFFFF)) * np.uint64(0x9E3779B97F4A7C15) & np.uint64(MASK64)) ^
             np.uint64(0x51B10C4D3E2A7F19))
    state = _mix64_array(state)
    perm = np.tile(np.arange(16, dtype=np.int64), (n, 1))
    rows = np.arange(n, dtype=np.int64)
    golden = np.uint64(0x9E3779B97F4A7C15)
    for i in range(15, 0, -1):
        state = _mix64_array((state + golden) & np.uint64(MASK64))
        j = (state % np.uint64(i + 1)).astype(np.int64)
        tmp = perm[:, i].copy()
        perm[:, i] = perm[rows, j]
        perm[rows, j] = tmp
    return perm


def build_watermark_permutation(password_watermark: int, frame_bits: int) -> np.ndarray:
    perm = np.arange(frame_bits, dtype=np.int64)
    state = ((password_watermark & 0xFFFFFFFF) << 32) ^ (frame_bits & 0xFFFFFFFF) ^ 0x2C7A5E13D9B4F081
    state = mix64(state)
    for i in range(frame_bits - 1, 0, -1):
        state, r = next_random(state)
        j = r % (i + 1)
        perm[i], perm[j] = perm[j], perm[i]
    return perm


def gcd_u32(a: int, b: int) -> int:
    while b:
        a, b = b, a % b
    return a


def prepare_bit_mapping(password_image: int, bit_count: int) -> Tuple[int, int]:
    count = bit_count
    offset = ((password_image & 0xFFFFFFFF) * 131) % count
    start = ((password_image & 0xFFFFFFFF) * 2 + 1) % count
    if start == 0:
        start = 1
    multiplier = 1
    for step in range(count):
        candidate = (start + step) % count
        if candidate == 0:
            continue
        if gcd_u32(candidate, count) == 1:
            multiplier = candidate
            break
    return multiplier, offset


def dct_basis_4() -> np.ndarray:
    basis = np.zeros((4, 4), dtype=np.float64)
    for u in range(4):
        alpha = 0.5 if u == 0 else math.sqrt(0.5)
        for x in range(4):
            basis[u, x] = alpha * math.cos(math.pi * (2.0 * x + 1.0) * u / 8.0)
    return basis


def dct_basis_8() -> np.ndarray:
    basis = np.zeros((8, 8), dtype=np.float64)
    for k in range(8):
        alpha = math.sqrt(1.0 / 8.0) if k == 0 else 0.5
        for n in range(8):
            basis[k, n] = alpha * math.cos((2.0 * n + 1.0) * k * math.pi / 16.0)
    return basis


DCT4 = dct_basis_4()
DCT8 = dct_basis_8()


def dct4_forward(block: np.ndarray) -> np.ndarray:
    """4×4 正交 DCT-II：C * block * C^T；支持批处理 (...,4,4)。"""
    return np.einsum("uy,...yx,vx->...uv", DCT4, block, DCT4, optimize=True)


def dct4_inverse(coef: np.ndarray) -> np.ndarray:
    """4×4 逆 DCT：C^T * coef * C。"""
    return np.einsum("uy,...uv,vx->...yx", DCT4, coef, DCT4, optimize=True)


def dct8_forward(block: np.ndarray) -> np.ndarray:
    return np.einsum("uy,...yx,vx->...uv", DCT8, block, DCT8, optimize=True)


def dct8_inverse(coef: np.ndarray) -> np.ndarray:
    return np.einsum("uy,...uv,vx->...yx", DCT8, coef, DCT8, optimize=True)


def _find_orthonormal_column(existing: np.ndarray, existing_count: int) -> np.ndarray | None:
    """单块 SVD 秩亏补全，与 Objective-C QCBlindFindOrthonormalColumn 完全一致。"""
    for axis in range(4):
        vec = np.zeros(4, dtype=np.float64)
        vec[axis] = 1.0
        for k in range(existing_count):
            proj = float(np.dot(existing[:, k], vec))
            vec -= proj * existing[:, k]
        norm = float(np.linalg.norm(vec))
        if norm > 0.25:
            return vec / norm
    return None


def svd4_batch(a: np.ndarray) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
    """批量 4×4 单边 Jacobi SVD，严格复刻 QCBlindSVD 的运算顺序。

    :param a: 形状 (N,4,4) 的 float64 矩阵。
    :return: (U, sigma, V)，满足 a = U @ diag(sigma) @ V^T，sigma 降序。
    """
    a = np.asarray(a, dtype=np.float64)
    squeeze = a.ndim == 2
    if squeeze:
        a = a[None, :, :]
    n = a.shape[0]
    b = a.copy()
    v = np.broadcast_to(np.eye(4, dtype=np.float64), (n, 4, 4)).copy()
    for _sweep in range(20):
        off = 0.0
        for p in range(4):
            for q in range(p + 1, 4):
                col_p = b[:, :, p]
                col_q = b[:, :, q]
                alpha = np.sum(col_p * col_p, axis=1)
                beta = np.sum(col_q * col_q, axis=1)
                gamma = np.sum(col_p * col_q, axis=1)
                denom = np.sqrt(alpha * beta)
                ratio = np.zeros(n, dtype=np.float64)
                valid_denom = denom > 1e-18
                ratio[valid_denom] = np.abs(gamma[valid_denom]) / denom[valid_denom]
                off += float(np.sum(ratio[valid_denom] ** 2))
                rot = valid_denom & (ratio > 1e-15)
                if not np.any(rot):
                    continue
                idx = np.nonzero(rot)[0]
                al = alpha[idx]
                be = beta[idx]
                ga = gamma[idx]
                zeta = (be - al) / (2.0 * ga)
                sign = np.where(zeta >= 0.0, 1.0, -1.0)
                t = sign / (np.abs(zeta) + np.sqrt(1.0 + zeta * zeta))
                c = 1.0 / np.sqrt(1.0 + t * t)
                s = c * t
                bp = b[idx, :, p].copy()
                bq = b[idx, :, q].copy()
                vp = v[idx, :, p].copy()
                vq = v[idx, :, q].copy()
                b[idx, :, p] = c[:, None] * bp - s[:, None] * bq
                b[idx, :, q] = s[:, None] * bp + c[:, None] * bq
                v[idx, :, p] = c[:, None] * vp - s[:, None] * vq
                v[idx, :, q] = s[:, None] * vp + c[:, None] * vq
        if off <= 1e-24:
            break

    norms = np.sqrt(np.sum(b * b, axis=1))  # (N,4)
    # 与 C 冒泡排序完全相同的降序排序：逐对比较使用 >（与 C 一致），
    # 避免 argsort 在 +0.0/-0.0 与相等奇异值上的次序差异导致 V 列顺序漂移。
    row_idx = np.arange(n)
    order = np.broadcast_to(np.arange(4, dtype=np.int64), (n, 4)).copy()
    for i in range(4):
        for j in range(i + 1, 4):
            swap = norms[row_idx, order[:, j]] > norms[row_idx, order[:, i]]
            if np.any(swap):
                oi = order[swap, i].copy()
                oj = order[swap, j].copy()
                order[swap, i] = oj
                order[swap, j] = oi
    out_sigma = np.take_along_axis(norms, order, axis=1)
    out_v = np.take_along_axis(v, order[:, None, :], axis=2)
    out_u = np.zeros((n, 4, 4), dtype=np.float64)
    for k in range(4):
        src = order[:, k]
        norm_k = norms[np.arange(n), src]
        valid = norm_k > 1e-10
        if np.any(valid):
            out_u[valid, :, k] = b[valid, :, src[valid]] / norm_k[valid, None]
        deficient = np.nonzero(~valid)[0]
        if len(deficient) > 0:
            # 秩亏行批量补标准正交向量：对所有秩亏行一次性按轴 0..3 做 Gram-Schmidt，
            # 取第一个范数 > 0.25 的轴；轴的试探顺序与 _find_orthonormal_column 一致，
            # 投影与归一化的运算顺序也相同，因此结果与逐行实现逐位一致。
            m = len(deficient)
            existing = out_u[deficient, :, :k]                      # (M,4,k)
            chosen = np.zeros((m, 4), dtype=np.float64)
            resolved = np.zeros(m, dtype=bool)
            for axis in range(4):
                vec = np.zeros((m, 4), dtype=np.float64)
                vec[:, axis] = 1.0
                for kk in range(k):
                    proj = np.sum(existing[:, :, kk] * vec, axis=1)
                    vec -= proj[:, None] * existing[:, :, kk][:, :, None][:, :, 0]
                norm = np.sqrt(np.sum(vec * vec, axis=1))
                pick = (~resolved) & (norm > 0.25)
                if np.any(pick):
                    chosen[pick] = vec[pick] / norm[pick, None]
                    resolved |= pick
            unresolved = ~resolved
            chosen[unresolved, k] = 1.0
            out_u[deficient, :, k] = chosen
    if squeeze:
        return out_u[0], out_sigma[0], out_v[0]
    return out_u, out_sigma, out_v


def singular_values4_batch(a: np.ndarray) -> np.ndarray:
    """只计算 4×4 矩阵按降序排列的 4 个奇异值，与 QCBlindSingularValues4x4 一致。"""
    arr = np.asarray(a, dtype=np.float64)
    squeeze = arr.ndim == 2
    if squeeze:
        arr = arr[None, :, :]
    n = arr.shape[0]
    # 将 4×4 矩阵拆为 16 个一维列向量，避免三维花式索引与 axis 归约开销；
    # 运算顺序、阈值与 QCBlindSingularValues4x4 完全一致。
    b = [[arr[:, r, c].copy() for c in range(4)] for r in range(4)]
    for _sweep in range(20):
        off = 0.0
        for p in range(4):
            for q in range(p + 1, 4):
                cp0, cp1, cp2, cp3 = b[0][p], b[1][p], b[2][p], b[3][p]
                cq0, cq1, cq2, cq3 = b[0][q], b[1][q], b[2][q], b[3][q]
                alpha = cp0 * cp0 + cp1 * cp1 + cp2 * cp2 + cp3 * cp3
                beta = cq0 * cq0 + cq1 * cq1 + cq2 * cq2 + cq3 * cq3
                gamma = cp0 * cq0 + cp1 * cq1 + cp2 * cq2 + cp3 * cq3
                denom = np.sqrt(alpha * beta)
                valid = denom > 1e-18
                abs_gamma = np.abs(gamma)
                ratio = np.where(valid, abs_gamma / np.where(valid, denom, 1.0), 0.0)
                off += float(np.sum(np.where(valid, ratio * ratio, 0.0)))
                rot = valid & (ratio > 1e-15)
                if not np.any(rot):
                    continue
                safe_gamma = np.where(rot, gamma, 1.0)
                zeta = np.where(rot, (beta - alpha) / (2.0 * safe_gamma), 0.0)
                sign = np.where(zeta >= 0.0, 1.0, -1.0)
                t = np.where(rot, sign / (np.abs(zeta) + np.sqrt(1.0 + zeta * zeta)), 0.0)
                c = 1.0 / np.sqrt(1.0 + t * t)
                s = c * t
                for r in range(4):
                    bp = b[r][p]
                    bq = b[r][q]
                    b[r][p] = c * bp - s * bq
                    b[r][q] = s * bp + c * bq
        if off <= 1e-24:
            break
    norms = np.stack([
        np.sqrt(b[0][c] * b[0][c] + b[1][c] * b[1][c] + b[2][c] * b[2][c] + b[3][c] * b[3][c])
        for c in range(4)
    ], axis=1)
    order = np.argsort(-norms, axis=1, kind="stable")
    result = np.take_along_axis(norms, order, axis=1)
    return result[0] if squeeze else result

def quantize_sigma(sigma: float, d: float, bit: int) -> float:
    base = math.floor(sigma / d)
    return (base + 0.25 + 0.5 * float(bit & 1)) * d


def demodulate_sigma(sigma: np.ndarray, d: float) -> np.ndarray:
    q = sigma / d
    rem = q - np.floor(q)
    rem = np.where(rem < 0.0, rem + 1.0, rem)
    rem = np.where(rem >= 1.0, rem - 1.0, rem)
    return rem


def clamp_pixel_c(value: np.ndarray) -> np.ndarray:
    """对应 QCBlindClampPixel：value + (value>=0?0.5:-0.5)，截断到 0..255。"""
    v = np.asarray(value, dtype=np.float64)
    rounded = v + np.where(v >= 0.0, 0.5, -0.5)
    out = np.floor(rounded)
    out = np.where(~np.isfinite(v), 0.0, out)
    return np.clip(out, 0, 255).astype(np.uint8)


def clamp_pixel_lrint(value: np.ndarray) -> np.ndarray:
    """对应 QCWatermarkClampPixel：value<=0 ->0，>=255 ->255，其余 lrint（银行家舍入）。"""
    v = np.asarray(value, dtype=np.float64)
    out = np.rint(v)
    out = np.where(v <= 0.0, 0.0, out)
    out = np.where(v >= 255.0, 255.0, out)
    return np.clip(out, 0, 255).astype(np.uint8)

# ---------------------------------------------------------------------------
# 可选 Python C-API 桥接（同一份 QCBlindNumericCore.h 的共享 C 内核）
# ---------------------------------------------------------------------------

try:  # 扩展为可选构建；缺失时所有默认 NumPy 路径保持不变
    from . import _numeric_c as _C_NUMERIC  # type: ignore
except Exception:  # noqa: BLE001
    _C_NUMERIC = None


def has_c_numeric_kernel() -> bool:
    """是否已构建并加载共享 C 内核扩展 qcore_watermark._numeric_c。"""
    return _C_NUMERIC is not None


def _c_batch_in(value: np.ndarray) -> np.ndarray:
    return np.ascontiguousarray(value, dtype=np.float64)


def dct4_forward_c(blocks: np.ndarray) -> np.ndarray:
    """共享 C 内核的批量 4×4 正 DCT（返回 float64，形状同输入）。"""
    if _C_NUMERIC is None:
        raise RuntimeError("_numeric_c 扩展未构建")
    arr = _c_batch_in(blocks)
    n = arr.size // 16
    raw = _C_NUMERIC.dct4_forward(arr.tobytes())
    return np.frombuffer(raw, dtype=np.float64).reshape(n, 4, 4).copy()


def dct4_inverse_c(blocks: np.ndarray) -> np.ndarray:
    if _C_NUMERIC is None:
        raise RuntimeError("_numeric_c 扩展未构建")
    arr = _c_batch_in(blocks)
    n = arr.size // 16
    raw = _C_NUMERIC.dct4_inverse(arr.tobytes())
    return np.frombuffer(raw, dtype=np.float64).reshape(n, 4, 4).copy()


def singular_values4_batch_c(blocks: np.ndarray) -> np.ndarray:
    if _C_NUMERIC is None:
        raise RuntimeError("_numeric_c 扩展未构建")
    arr = _c_batch_in(blocks)
    n = arr.size // 16
    raw = _C_NUMERIC.singular_values4(arr.tobytes())
    return np.frombuffer(raw, dtype=np.float64).reshape(n, 4).copy()


def svd4_batch_c(blocks: np.ndarray) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
    if _C_NUMERIC is None:
        raise RuntimeError("_numeric_c 扩展未构建")
    arr = _c_batch_in(blocks)
    n = arr.size // 16
    u_raw, s_raw, v_raw = _C_NUMERIC.svd4(arr.tobytes())
    return (np.frombuffer(u_raw, dtype=np.float64).reshape(n, 4, 4).copy(),
            np.frombuffer(s_raw, dtype=np.float64).reshape(n, 4).copy(),
            np.frombuffer(v_raw, dtype=np.float64).reshape(n, 4, 4).copy())
