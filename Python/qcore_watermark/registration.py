"""参考图驱动的自动几何配准与透视恢复（P1 可选能力，默认不参与现有提取链）。

思路（clean-room 实现，仅依赖 NumPy / Pillow，不引入 OpenCV）：
1. 把参考图与待恢复图归一化到工作分辨率；
2. 对参考图取高纹理分块瓦片，在待恢复图（按候选角度旋转）上做 FFT-NCC 分块匹配；
3. 由匹配峰值（含亚像素插值）得到对应点，RANSAC 鲁棒拟合 3×3 单应矩阵；
4. 用该单应矩阵把待恢复图逆透视重采样回参考图尺寸。

策略模式：``RegistrationStrategy`` 协议 + 注册表，后续可追加其他配准策略；
新能力通过 ``ReferenceRegistrationOptions.enabled``（默认 False）显式开启。
"""

from __future__ import annotations

import math
import time
from dataclasses import dataclass
from typing import Optional, Protocol, Sequence, Tuple

import numpy as np
from PIL import Image

from ._image import create_image, load_image
from .errors import (
    ERR_INVALID_ARGUMENT,
    ERR_NIL_IMAGE,
    QCWatermarkError,
    RECOVERY_ERROR_DOMAIN,
    WatermarkResult,
)


def _error(code: int, message: str) -> QCWatermarkError:
    return QCWatermarkError(code, message, RECOVERY_ERROR_DOMAIN)


@dataclass(frozen=True)
class ReferenceRegistrationOptions:
    """参考图配准开关与参数；``enabled`` 默认 False，需显式开启。"""

    enabled: bool = False
    max_side: int = 512
    tile: int = 96
    stride: int = 48
    max_tiles: int = 24
    tile_min_std: float = 6.0
    tile_ncc_threshold: float = 0.4
    ransac_threshold: float = 2.5
    ransac_iterations: int = 300
    min_inliers: int = 6
    time_budget: float = 6.0
    seed: int = 0
    # 全分辨率残差匹配精修（补偿粗配准/亚像素误差，对盲水印网格相位恢复很关键）
    refine: bool = True
    refine_tile: int = 64
    refine_stride: int = 48
    refine_margin: int = 12
    refine_max_tiles: int = 24
    refine_ncc_threshold: float = 0.5
    refine_iterations: int = 2
    angles: Tuple[float, ...] = (
        0.0, 5.0, -5.0, 10.0, -10.0, 15.0, -15.0, 20.0, -20.0, 30.0, -30.0,
        45.0, -45.0, 90.0, -90.0, 180.0,
    )


@dataclass
class RegistrationContext:
    """配准策略上下文。"""

    input_rgba: np.ndarray
    reference_rgba: np.ndarray
    options: ReferenceRegistrationOptions
    deadline: float


@dataclass(frozen=True)
class ReferenceRegistration:
    """配准结果：恢复到参考图尺寸的图像、单应矩阵与内点信息。"""

    image: Image.Image
    homography: np.ndarray
    inliers: int
    score: float


@dataclass(frozen=True)
class ReferenceRecoveryResult:
    """参考图配准后成功提取水印的结果。"""

    image: Image.Image
    registration: ReferenceRegistration
    result: WatermarkResult


class RegistrationStrategy(Protocol):
    """配准策略协议。"""

    name: str

    def estimate(self, ctx: RegistrationContext) -> Optional[ReferenceRegistration]:
        ...


# ---------------------------------------------------------------------------
# 基础图像与矩阵工具
# ---------------------------------------------------------------------------

def _gray(rgba: np.ndarray) -> np.ndarray:
    rgb = rgba[:, :, :3].astype(np.float64)
    return 0.299 * rgb[:, :, 0] + 0.587 * rgb[:, :, 1] + 0.114 * rgb[:, :, 2]


def _resize_gray(gray: np.ndarray, width: int, height: int) -> np.ndarray:
    if gray.shape[1] == width and gray.shape[0] == height:
        return gray.copy()
    img = Image.fromarray(gray.astype(np.float32), mode="F")
    resized = img.resize((width, height), Image.Resampling.BILINEAR)
    return np.asarray(resized, dtype=np.float64)


def _ncc_map(image: np.ndarray, template: np.ndarray) -> np.ndarray:
    """归一化互相关（等价 TM_CCOEFF_NORMED）响应图，形状 (H-th+1, W-tw+1)。"""
    ih, iw = image.shape
    th, tw = template.shape
    if th > ih or tw > iw:
        return np.zeros((0, 0), dtype=np.float64)
    n = float(th * tw)
    t_mean = float(np.mean(template))
    t_zero = template - t_mean
    t_norm = float(np.sqrt(np.sum(t_zero * t_zero)))
    if t_norm < 1e-9:
        return np.zeros((ih - th + 1, iw - tw + 1), dtype=np.float64)
    fh = ih + th - 1
    fw = iw + tw - 1
    f_size = (1 << (fh - 1).bit_length(), 1 << (fw - 1).bit_length())
    f_img = np.fft.rfft2(image, s=f_size)
    f_tpl = np.fft.rfft2(t_zero[::-1, ::-1], s=f_size)
    corr_full = np.fft.irfft2(f_img * f_tpl, s=f_size)
    corr = corr_full[th - 1:th - 1 + (ih - th + 1), tw - 1:tw - 1 + (iw - tw + 1)]
    integ = np.pad(image, ((1, 0), (1, 0)), mode="constant").cumsum(0).cumsum(1)
    integ2 = np.pad(image * image, ((1, 0), (1, 0)), mode="constant").cumsum(0).cumsum(1)
    sums = (integ[th:ih + 1, tw:iw + 1] - integ[:ih - th + 1, tw:iw + 1]
            - integ[th:ih + 1, :iw - tw + 1] + integ[:ih - th + 1, :iw - tw + 1])
    sums2 = (integ2[th:ih + 1, tw:iw + 1] - integ2[:ih - th + 1, tw:iw + 1]
             - integ2[th:ih + 1, :iw - tw + 1] + integ2[:ih - th + 1, :iw - tw + 1])
    var = np.maximum(sums2 - sums * sums / n, 0.0)
    denom = np.sqrt(var) * t_norm
    out = np.zeros_like(corr)
    ok = denom > 1e-9
    out[ok] = corr[ok] / denom[ok]
    return out


def _sample_gray_clamped(gray: np.ndarray, sx: np.ndarray, sy: np.ndarray) -> np.ndarray:
    h, w = gray.shape
    sxc = np.clip(sx, 0.0, float(w - 1))
    syc = np.clip(sy, 0.0, float(h - 1))
    x0 = np.floor(sxc).astype(np.int64)
    y0 = np.floor(syc).astype(np.int64)
    x1 = np.minimum(x0 + 1, w - 1)
    y1 = np.minimum(y0 + 1, h - 1)
    wx = sxc - x0
    wy = syc - y0
    p00 = gray[y0, x0]
    p01 = gray[y0, x1]
    p10 = gray[y1, x0]
    p11 = gray[y1, x1]
    top = p00 * (1.0 - wx) + p01 * wx
    bottom = p10 * (1.0 - wx) + p11 * wx
    return top * (1.0 - wy) + bottom * wy


def _rotate_gray(gray: np.ndarray, angle_degrees: float) -> Tuple[np.ndarray, np.ndarray]:
    """绕中心旋转灰度图，返回 (旋转图, 旋转图坐标→输入坐标的 3×3 矩阵)。"""
    if abs(angle_degrees) < 1e-9:
        return gray.copy(), np.eye(3, dtype=np.float64)
    h, w = gray.shape
    radians = math.radians(angle_degrees)
    cos_v = math.cos(radians)
    sin_v = math.sin(radians)
    cx = w * 0.5
    cy = h * 0.5
    m_fwd = np.array([
        [cos_v, -sin_v, cx - cos_v * cx + sin_v * cy],
        [sin_v, cos_v, cy - sin_v * cx - cos_v * cy],
        [0.0, 0.0, 1.0],
    ], dtype=np.float64)
    m_inv = np.linalg.inv(m_fwd)
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)
    sx = m_inv[0, 0] * xx + m_inv[0, 1] * yy + m_inv[0, 2]
    sy = m_inv[1, 0] * xx + m_inv[1, 1] * yy + m_inv[1, 2]
    return _sample_gray_clamped(gray, sx, sy), m_inv


def _sample_rgba(src: np.ndarray, sx: np.ndarray, sy: np.ndarray) -> np.ndarray:
    """按浮点采样坐标双线性重采样 RGBA；越界区域填黑（alpha=255）。"""
    h, w = src.shape[:2]
    out = np.zeros(sx.shape + (4,), dtype=np.uint8)
    out[:, :, 3] = 255
    inside = (sx >= -0.5) & (sy >= -0.5) & (sx <= w - 0.5) & (sy <= h - 0.5)
    if not np.any(inside):
        return out
    sxc = np.clip(sx, 0.0, float(w - 1))
    syc = np.clip(sy, 0.0, float(h - 1))
    x0 = np.floor(sxc).astype(np.int64)
    y0 = np.floor(syc).astype(np.int64)
    x1 = np.minimum(x0 + 1, w - 1)
    y1 = np.minimum(y0 + 1, h - 1)
    wx = (sxc - x0)[:, :, None]
    wy = (syc - y0)[:, :, None]
    p00 = src[y0, x0, :3].astype(np.float64)
    p01 = src[y0, x1, :3].astype(np.float64)
    p10 = src[y1, x0, :3].astype(np.float64)
    p11 = src[y1, x1, :3].astype(np.float64)
    top = p00 * (1.0 - wx) + p01 * wx
    bottom = p10 * (1.0 - wx) + p11 * wx
    value = top * (1.0 - wy) + bottom * wy
    sampled = np.clip(np.floor(value + 0.5), 0, 255).astype(np.uint8)
    out[:, :, :3] = np.where(inside[:, :, None], sampled, 0)
    return out


def _warp_to_reference(rgba: np.ndarray, homography: np.ndarray,
                       reference_size: Tuple[int, int]) -> np.ndarray:
    """用 ``p_input = H * p_reference`` 将输入图逆单应重采样到参考图尺寸。"""
    out_w, out_h = reference_size
    yy, xx = np.mgrid[0:out_h, 0:out_w].astype(np.float64)
    denom = homography[2, 0] * xx + homography[2, 1] * yy + homography[2, 2]
    denom = np.where(np.abs(denom) < 1e-12, 1e-12, denom)
    sx = (homography[0, 0] * xx + homography[0, 1] * yy + homography[0, 2]) / denom
    sy = (homography[1, 0] * xx + homography[1, 1] * yy + homography[1, 2]) / denom
    return _sample_rgba(rgba, sx, sy)


def _warp_gray_to_reference(gray: np.ndarray, homography: np.ndarray,
                            reference_size: Tuple[int, int]) -> np.ndarray:
    """与 ``_warp_to_reference`` 同几何的灰度重采样（越界填 0）。"""
    out_w, out_h = reference_size
    yy, xx = np.mgrid[0:out_h, 0:out_w].astype(np.float64)
    denom = homography[2, 0] * xx + homography[2, 1] * yy + homography[2, 2]
    denom = np.where(np.abs(denom) < 1e-12, 1e-12, denom)
    sx = (homography[0, 0] * xx + homography[0, 1] * yy + homography[0, 2]) / denom
    sy = (homography[1, 0] * xx + homography[1, 1] * yy + homography[1, 2]) / denom
    h, w = gray.shape
    inside = (sx >= -0.5) & (sy >= -0.5) & (sx <= w - 0.5) & (sy <= h - 0.5)
    sampled = _sample_gray_clamped(gray, sx, sy)
    return np.where(inside, sampled, 0.0)


# ---------------------------------------------------------------------------
# 单应矩阵 DLT + RANSAC
# ---------------------------------------------------------------------------

def _normalize_points(pts: np.ndarray) -> Tuple[np.ndarray, np.ndarray]:
    mean = pts.mean(axis=0)
    dist = np.mean(np.linalg.norm(pts - mean, axis=1))
    scale = math.sqrt(2.0) / max(float(dist), 1e-9)
    matrix = np.array([
        [scale, 0.0, -scale * mean[0]],
        [0.0, scale, -scale * mean[1]],
        [0.0, 0.0, 1.0],
    ], dtype=np.float64)
    norm = (pts - mean) * scale
    return norm, matrix


def _fit_homography(ref_pts: np.ndarray, in_pts: np.ndarray) -> Optional[np.ndarray]:
    """最小二乘 DLT 拟合 p_in = H * p_ref；点数不足或退化返回 None。"""
    if len(ref_pts) < 4 or len(in_pts) != len(ref_pts):
        return None
    rn, t_ref = _normalize_points(ref_pts)
    inn, t_in = _normalize_points(in_pts)
    rows = []
    for (x, y), (u, v) in zip(rn, inn):
        rows.append([-x, -y, -1.0, 0.0, 0.0, 0.0, u * x, u * y, u])
        rows.append([0.0, 0.0, 0.0, -x, -y, -1.0, v * x, v * y, v])
    a = np.asarray(rows, dtype=np.float64)
    try:
        _, _, vt = np.linalg.svd(a)
    except np.linalg.LinAlgError:
        return None
    h = vt[-1].reshape(3, 3)
    h_full = np.linalg.inv(t_in) @ h @ t_ref
    if not np.all(np.isfinite(h_full)):
        return None
    if abs(h_full[2, 2]) < 1e-12:
        return None
    return h_full / h_full[2, 2]


def _apply_homography(hmat: np.ndarray, pts: np.ndarray) -> np.ndarray:
    ones = np.ones((len(pts), 1), dtype=np.float64)
    proj = (hmat @ np.hstack([pts, ones]).T).T
    denom = np.where(np.abs(proj[:, 2]) < 1e-12, 1e-12, proj[:, 2])
    return proj[:, :2] / denom[:, None]


def _is_reasonable_homography(hmat: Optional[np.ndarray]) -> bool:
    if hmat is None or not np.all(np.isfinite(hmat)):
        return False
    det = float(np.linalg.det(hmat))
    if abs(det) < 1e-9:
        return False
    # 2×2 线性部分主尺度合理性（防止退化/极端放大）
    lin = hmat[:2, :2]
    try:
        singular = np.linalg.svd(lin, compute_uv=False)
    except np.linalg.LinAlgError:
        return False
    if singular[-1] < 1e-4 or singular[0] > 1e4:
        return False
    return True


def _ransac_homography(ref_pts: np.ndarray, in_pts: np.ndarray, options: ReferenceRegistrationOptions
                       ) -> Optional[Tuple[np.ndarray, np.ndarray, float]]:
    """RANSAC 拟合单应矩阵；返回 (H, 内点掩码, 评分)。"""
    count = len(ref_pts)
    if count < 4:
        return None
    rng = np.random.default_rng(options.seed)
    best_mask = None
    best_inliers = 0
    best_err = float("inf")
    iterations = max(1, int(options.ransac_iterations))
    indices = np.arange(count)
    threshold = max(float(options.ransac_threshold), 1e-3)
    for _ in range(iterations):
        sample = rng.choice(indices, size=4, replace=False)
        hmat = _fit_homography(ref_pts[sample], in_pts[sample])
        if not _is_reasonable_homography(hmat):
            continue
        projected = _apply_homography(hmat, ref_pts)
        errors = np.linalg.norm(projected - in_pts, axis=1)
        mask = errors <= threshold
        inliers = int(np.sum(mask))
        if inliers == 0:
            continue
        mean_err = float(np.mean(errors[mask]))
        if inliers > best_inliers or (inliers == best_inliers and mean_err < best_err):
            best_inliers = inliers
            best_err = mean_err
            best_mask = mask
    if best_mask is None or best_inliers < 4:
        return None
    hmat = _fit_homography(ref_pts[best_mask], in_pts[best_mask])
    if not _is_reasonable_homography(hmat):
        return None
    projected = _apply_homography(hmat, ref_pts)
    errors = np.linalg.norm(projected - in_pts, axis=1)
    mask = errors <= threshold
    inliers = int(np.sum(mask))
    if inliers < 4:
        return None
    # 内点集上再拟合一次，降低最小样本噪声影响
    refined = _fit_homography(ref_pts[mask], in_pts[mask])
    if _is_reasonable_homography(refined):
        hmat = refined
        projected = _apply_homography(hmat, ref_pts)
        errors = np.linalg.norm(projected - in_pts, axis=1)
        mask = errors <= threshold
        inliers = int(np.sum(mask))
    score = float(inliers) / float(count) if count else 0.0
    return hmat, mask, score


# ---------------------------------------------------------------------------
# 分块 NCC 匹配策略
# ---------------------------------------------------------------------------

def _select_tiles(gray: np.ndarray, options: ReferenceRegistrationOptions) -> Tuple[int, int, list[Tuple[int, int]]]:
    return _select_tiles_custom(gray, int(options.tile), int(options.stride),
                                float(options.tile_min_std), int(options.max_tiles))


def _select_tiles_custom(gray: np.ndarray, tile_size: int, stride_size: int,
                         min_std: float, max_tiles: int
                         ) -> Tuple[int, int, list[Tuple[int, int]]]:
    h, w = gray.shape
    tile = max(24, min(int(tile_size), h, w))
    stride = max(8, min(int(stride_size), tile))
    positions = []
    for y in range(0, h - tile + 1, stride):
        for x in range(0, w - tile + 1, stride):
            block = gray[y:y + tile, x:x + tile]
            if float(np.std(block)) < min_std:
                continue
            gy, gx = np.gradient(block)
            energy = float(np.mean(gx * gx + gy * gy))
            positions.append((energy, x, y))
    if not positions:
        return tile, tile, []
    positions.sort(key=lambda item: item[0], reverse=True)
    selected: list[Tuple[int, int]] = []
    min_dist = max(tile * 0.75, float(stride))
    for _energy, x, y in positions:
        if all(math.hypot(x - sx, y - sy) >= min_dist for sx, sy in selected):
            selected.append((x, y))
            if len(selected) >= max(4, int(max_tiles)):
                break
    return tile, tile, selected


def _subpixel_peak(response: np.ndarray, mx: int, my: int) -> Tuple[float, float]:
    """抛物线插值 NCC 峰值位置，返回亚像素偏移 (dx, dy)。"""
    def _offset(left: float, center: float, right: float) -> float:
        denom = left - 2.0 * center + right
        if abs(denom) < 1e-12:
            return 0.0
        return max(-0.5, min(0.5, 0.5 * (left - right) / denom))

    dx = 0.0
    dy = 0.0
    if 0 < mx < response.shape[1] - 1:
        dx = _offset(float(response[my, mx - 1]), float(response[my, mx]), float(response[my, mx + 1]))
    if 0 < my < response.shape[0] - 1:
        dy = _offset(float(response[my - 1, mx]), float(response[my, mx]), float(response[my + 1, mx]))
    return dx, dy


def _match_reference_tiles(ref_work: np.ndarray, tiles: Sequence[Tuple[int, int]],
                           tile_w: int, tile_h: int, input_work: np.ndarray,
                           options: ReferenceRegistrationOptions,
                           work_matrix: np.ndarray,
                           deadline: float) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
    """单角度下分块 NCC 匹配，返回 (ref_pts, in_pts, scores)。"""
    ref_pts: list[Tuple[float, float]] = []
    in_pts: list[Tuple[float, float]] = []
    scores: list[float] = []
    threshold = float(options.tile_ncc_threshold)
    for (tx, ty) in tiles:
        if options.time_budget > 0.0 and time.monotonic() > deadline:
            break
        template = ref_work[ty:ty + tile_h, tx:tx + tile_w]
        if template.shape != (tile_h, tile_w):
            continue
        response = _ncc_map(input_work, template)
        if response.size == 0:
            continue
        flat_index = int(np.argmax(response))
        my, mx = divmod(flat_index, response.shape[1])
        peak = float(response[my, mx])
        if peak < threshold:
            continue
        dx, dy = _subpixel_peak(response, mx, my)
        cx = (tile_w - 1) * 0.5
        cy = (tile_h - 1) * 0.5
        rx = tx + cx
        ry = ty + cy
        jx = mx + dx + cx
        jy = my + dy + cy
        # 旋转图坐标 → 原始工作输入坐标
        ix = work_matrix[0, 0] * jx + work_matrix[0, 1] * jy + work_matrix[0, 2]
        iy = work_matrix[1, 0] * jx + work_matrix[1, 1] * jy + work_matrix[1, 2]
        ref_pts.append((rx, ry))
        in_pts.append((ix, iy))
        scores.append(peak)
    return (np.asarray(ref_pts, dtype=np.float64), np.asarray(in_pts, dtype=np.float64),
            np.asarray(scores, dtype=np.float64))


def _refine_homography(ref_gray: np.ndarray, in_gray: np.ndarray, homography: np.ndarray,
                       options: ReferenceRegistrationOptions, deadline: float) -> np.ndarray:
    """全分辨率残差匹配精修：按当前 H 重采样输入图后，用局部小块 NCC 残差位移更新对应点。"""
    if not options.refine:
        return homography
    ref_h, ref_w = ref_gray.shape
    tile_w, tile_h, tiles = _select_tiles_custom(
        ref_gray, int(options.refine_tile), int(options.refine_stride),
        float(options.tile_min_std), int(options.refine_max_tiles))
    margin = max(2, int(options.refine_margin))
    if len(tiles) < 4:
        return homography
    current = np.asarray(homography, dtype=np.float64).copy()
    for _ in range(max(1, int(options.refine_iterations))):
        if options.time_budget > 0.0 and time.monotonic() > deadline:
            break
        warped = _warp_gray_to_reference(in_gray, current, (ref_w, ref_h))
        ref_pts: list[Tuple[float, float]] = []
        in_pts: list[Tuple[float, float]] = []
        for tx, ty in tiles:
            x0 = tx - margin
            y0 = ty - margin
            x1 = tx + tile_w + margin
            y1 = ty + tile_h + margin
            if x0 < 0 or y0 < 0 or x1 > ref_w or y1 > ref_h:
                continue
            ref_tile = ref_gray[ty:ty + tile_h, tx:tx + tile_w]
            search = warped[y0:y1, x0:x1]
            response = _ncc_map(search, ref_tile)
            if response.size == 0:
                continue
            flat_index = int(np.argmax(response))
            my, mx = divmod(flat_index, response.shape[1])
            peak = float(response[my, mx])
            if peak < float(options.refine_ncc_threshold):
                continue
            dx, dy = _subpixel_peak(response, mx, my)
            # 搜索区域中匹配到的瓦片相对参考位置的残差位移
            shift_x = mx + dx - margin
            shift_y = my + dy - margin
            rx = tx + (tile_w - 1) * 0.5
            ry = ty + (tile_h - 1) * 0.5
            wx = rx + shift_x
            wy = ry + shift_y
            denom = current[2, 0] * wx + current[2, 1] * wy + current[2, 2]
            if abs(denom) < 1e-12:
                continue
            ix = (current[0, 0] * wx + current[0, 1] * wy + current[0, 2]) / denom
            iy = (current[1, 0] * wx + current[1, 1] * wy + current[1, 2]) / denom
            ref_pts.append((rx, ry))
            in_pts.append((ix, iy))
        if len(ref_pts) < 4:
            break
        ransac = _ransac_homography(np.asarray(ref_pts, dtype=np.float64),
                                    np.asarray(in_pts, dtype=np.float64), options)
        if ransac is None:
            break
        refined = ransac[0]
        if not _is_reasonable_homography(refined):
            break
        current = refined
    return current


class TileNccHomographyStrategy:
    """多角度分块 NCC + RANSAC 单应矩阵配准策略。"""

    name = "tile-ncc-homography"

    def estimate(self, ctx: RegistrationContext) -> Optional[ReferenceRegistration]:
        options = ctx.options
        ref_rgba = ctx.reference_rgba
        in_rgba = ctx.input_rgba
        ref_h, ref_w = ref_rgba.shape[:2]
        in_h, in_w = in_rgba.shape[:2]
        max_side = max(32, int(options.max_side))
        ref_scale = min(1.0, float(max_side) / float(max(ref_w, ref_h)))
        in_scale = min(1.0, float(max_side) / float(max(in_w, in_h)))
        ref_work_w = max(16, int(round(ref_w * ref_scale)))
        ref_work_h = max(16, int(round(ref_h * ref_scale)))
        in_work_w = max(16, int(round(in_w * in_scale)))
        in_work_h = max(16, int(round(in_h * in_scale)))
        ref_scale_x = ref_work_w / float(ref_w)
        ref_scale_y = ref_work_h / float(ref_h)
        in_scale_x = in_work_w / float(in_w)
        in_scale_y = in_work_h / float(in_h)
        ref_work = _resize_gray(_gray(ref_rgba), ref_work_w, ref_work_h)
        in_work = _resize_gray(_gray(in_rgba), in_work_w, in_work_h)
        tile_w, tile_h, tiles = _select_tiles(ref_work, options)
        if len(tiles) < 4:
            return None
        # 工作参考坐标 → 原图输入坐标比例矩阵：S_in^{-1} * H_work * S_ref
        scale_ref = np.diag([ref_scale_x, ref_scale_y, 1.0])
        scale_in_inv = np.diag([1.0 / in_scale_x, 1.0 / in_scale_y, 1.0])
        # 角度迭代：先 0°（无旋转主路径），无模型或弱模型再尝试其余角度
        angles = list(options.angles)
        best: Optional[Tuple[int, float, ReferenceRegistration, float]] = None
        for angle in angles:
            if options.time_budget > 0.0 and time.monotonic() > ctx.deadline:
                break
            rotated, work_matrix = _rotate_gray(in_work, float(angle))
            ref_pts, in_pts, scores = _match_reference_tiles(
                ref_work, tiles, tile_w, tile_h, rotated, options, work_matrix, ctx.deadline)
            if len(ref_pts) < 4:
                continue
            ransac = _ransac_homography(ref_pts, in_pts, options)
            if ransac is None:
                continue
            h_work, mask, ratio = ransac
            inliers = int(np.sum(mask))
            if inliers < max(4, int(options.min_inliers)):
                continue
            mean_score = float(np.mean(scores[mask])) if np.any(mask) else 0.0
            homography = scale_in_inv @ h_work @ scale_ref
            if not _is_reasonable_homography(homography):
                continue
            warped = _warp_to_reference(in_rgba, homography, (ref_w, ref_h))
            score = float(inliers) + float(mean_score) * 0.1
            candidate = ReferenceRegistration(
                image=create_image(warped),
                homography=homography,
                inliers=inliers,
                score=score,
            )
            if best is None or (inliers, mean_score) > (best[0], best[1]):
                best = (inliers, mean_score, candidate, ratio)
            if ratio >= 0.4 and inliers >= max(4, int(options.min_inliers)):
                break
        if best is None:
            return None
        if options.refine:
            refined_h = _refine_homography(_gray(ref_rgba), _gray(in_rgba),
                                           best[2].homography, options, ctx.deadline)
            if refined_h is not best[2].homography:
                warped = _warp_to_reference(in_rgba, refined_h, (ref_w, ref_h))
                return ReferenceRegistration(
                    image=create_image(warped),
                    homography=refined_h,
                    inliers=best[2].inliers,
                    score=best[2].score,
                )
        return best[2]


REGISTRATION_STRATEGIES: dict[str, RegistrationStrategy] = {
    TileNccHomographyStrategy.name: TileNccHomographyStrategy(),
}


def register_to_reference(image, reference,
                          options: Optional[ReferenceRegistrationOptions] = None
                          ) -> Optional[ReferenceRegistration]:
    """把输入图配准回参考图：返回恢复后的参考尺寸图像与单应矩阵；未命中返回 None。

    ``ReferenceRegistrationOptions.enabled`` 默认 False；仅显式开启时执行配准。
    """
    if image is None or reference is None:
        raise _error(ERR_NIL_IMAGE, "参考图配准失败：输入图像或参考图不能为空。")
    opts = options if options is not None else ReferenceRegistrationOptions()
    if not opts.enabled:
        return None
    if int(opts.max_side) < 32:
        raise _error(ERR_INVALID_ARGUMENT, "参考图配准失败：max_side 需不小于 32。")
    rgba_in = load_image(image)
    rgba_ref = load_image(reference)
    in_h, in_w = rgba_in.shape[:2]
    ref_h, ref_w = rgba_ref.shape[:2]
    if in_w < 16 or in_h < 16 or ref_w < 16 or ref_h < 16:
        raise _error(ERR_INVALID_ARGUMENT, "参考图配准失败：输入图与参考图尺寸需不小于 16×16。")
    deadline = time.monotonic() + float(opts.time_budget) if opts.time_budget > 0.0 else float("inf")
    ctx = RegistrationContext(input_rgba=rgba_in, reference_rgba=rgba_ref,
                              options=opts, deadline=deadline)
    strategy = REGISTRATION_STRATEGIES[TileNccHomographyStrategy.name]
    return strategy.estimate(ctx)


def _default_extractor(image: Image.Image) -> Optional[WatermarkResult]:
    from . import watermark
    try:
        return watermark.extract(image, error_on_failure=False)
    except QCWatermarkError:
        return None


def recover_perspective_with_reference(image, reference,
                                        options: Optional[ReferenceRegistrationOptions] = None,
                                        extractor=None
                                        ) -> Optional[ReferenceRecoveryResult]:
    """参考图自动配准 + 透视恢复 + 水印提取（P1 可选能力，默认关闭）。

    :param image: 待恢复图片（透视/斜拍/旋转缩放等形变）。
    :param reference: 参考原图（嵌入水印后的原图，用于配准）。
    :param options: 配准选项；``enabled`` 默认 False，需传 enabled=True 开启。
    :param extractor: 可选提取函数 ``(PIL.Image) -> Optional[WatermarkResult]``，默认使用
        ``watermark.extract(error_on_failure=False)``。
    :return: 成功返回 ``ReferenceRecoveryResult``；未命中配准或未提取到水印返回 None。
    """
    opts = options if options is not None else ReferenceRegistrationOptions()
    if not opts.enabled:
        return None
    registration = register_to_reference(image, reference, opts)
    if registration is None:
        return None
    extract = extractor if extractor is not None else _default_extractor
    try:
        result = extract(registration.image)
    except QCWatermarkError:
        return None
    if result is None:
        return None
    return ReferenceRecoveryResult(image=registration.image, registration=registration, result=result)
