"""盲水印几何恢复工具（对应 QCBlindWatermarkRecovery.h）。

提供：已知/未知裁剪区域匹配与恢复、透视恢复、旋转恢复与自动搜索、截屏白/黑边自动检测恢复、
无原图自动裁剪恢复（直接提取 + 边框检测 + 常见缩放候选）。
"""

from __future__ import annotations

import math
import time
from dataclasses import dataclass
from typing import Optional, Sequence, Tuple

import numpy as np
from PIL import Image

from . import blind, watermark
from ._image import create_image, load_gray_float, load_image, resize_rgba_bilinear
from ._numeric import clamp_pixel_c
from .errors import (
    BlindWatermarkOptions,
    ERR_NOT_DETECTED,
    ERR_INVALID_ARGUMENT,
    ERR_NIL_IMAGE,
    ERR_IMAGE_TOO_SMALL,
    QCWatermarkError,
    RECOVERY_ERROR_DOMAIN,
    WatermarkResult,
)
from ._numeric import build_watermark_permutation

RECOVERY_MAX_SIDE = 16384
RECOVERY_MAX_PIXELS = 200000000


def _error(code: int, message: str) -> QCWatermarkError:
    return QCWatermarkError(code, message, RECOVERY_ERROR_DOMAIN)


@dataclass
class CropSearchOptions:
    min_scale: float = 0.5
    max_scale: float = 2.0
    search_count: int = 200


def default_crop_search_options() -> CropSearchOptions:
    return CropSearchOptions()


@dataclass
class CropMatch:
    crop_rect: Tuple[float, float, float, float]  # (x1, y1, x2, y2)
    original_size: Tuple[float, float]  # (width, height)
    score: float
    scale: float

    def json_dict(self) -> dict:
        return {
            "x1": self.crop_rect[0], "y1": self.crop_rect[1],
            "x2": self.crop_rect[2], "y2": self.crop_rect[3],
            "original_width": self.original_size[0],
            "original_height": self.original_size[1],
            "score": self.score, "scale": self.scale,
        }


@dataclass
class Quad:
    top_left: Tuple[float, float]
    top_right: Tuple[float, float]
    bottom_left: Tuple[float, float]
    bottom_right: Tuple[float, float]


def _check_image(rgba: np.ndarray) -> None:
    if rgba is None:
        raise _error(ERR_NIL_IMAGE, "恢复失败：输入图像为空。")
    h, w = rgba.shape[:2]
    if w == 0 or h == 0 or w > RECOVERY_MAX_SIDE or h > RECOVERY_MAX_SIDE or w * h > RECOVERY_MAX_PIXELS:
        raise _error(ERR_IMAGE_TOO_SMALL, "恢复失败：图像宽高需在 1..16384 且总像素不超过 200,000,000。")


def _check_output_size(width: int, height: int) -> None:
    if (width <= 0 or height <= 0 or width > RECOVERY_MAX_SIDE or height > RECOVERY_MAX_SIDE
            or width * height > RECOVERY_MAX_PIXELS):
        raise _error(ERR_INVALID_ARGUMENT, "恢复失败：输出宽高需在 1..16384 且总像素不超过 200,000,000。")


def _rgba_from(image) -> np.ndarray:
    if image is None:
        raise _error(ERR_NIL_IMAGE, "恢复失败：输入图像为空。")
    rgba = load_image(image)
    _check_image(rgba)
    return rgba


# ---------------------------------------------------------------------------
# 裁剪匹配（归一化互相关，FFT 加速粗扫 + 全分辨率局部细化）
# ---------------------------------------------------------------------------

def _prep_gray(rgba: np.ndarray, max_side: Optional[int] = None) -> np.ndarray:
    rgb = rgba[:, :, :3].astype(np.float64)
    gray = 0.299 * rgb[:, :, 0] + 0.587 * rgb[:, :, 1] + 0.114 * rgb[:, :, 2]
    if max_side is not None:
        h, w = gray.shape
        scale = min(1.0, float(max_side) / max(w, h))
        if scale < 1.0:
            nw = max(8, int(round(w * scale)))
            nh = max(8, int(round(h * scale)))
            img = Image.fromarray(gray.astype(np.float32), mode="F").resize((nw, nh), Image.Resampling.BILINEAR)
            gray = np.asarray(img, dtype=np.float64)
    return gray


def _ncc_map(image: np.ndarray, template: np.ndarray) -> np.ndarray:
    """归一化互相关（TM_CCOEFF_NORMED）响应图，形状 (H-th+1, W-tw+1)。"""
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
    # 用 FFT 计算 valid 相关
    fh = ih + th - 1
    fw = iw + tw - 1
    f_size = (1 << (fh - 1).bit_length(), 1 << (fw - 1).bit_length())
    f_img = np.fft.rfft2(image, s=f_size)
    f_tpl = np.fft.rfft2(t_zero[::-1, ::-1], s=f_size)
    corr_full = np.fft.irfft2(f_img * f_tpl, s=f_size)
    corr = corr_full[th - 1:th - 1 + (ih - th + 1), tw - 1:tw - 1 + (iw - tw + 1)]
    # 窗口和与平方和（积分图）
    integ = np.pad(image, ((1, 0), (1, 0)), mode="constant").cumsum(0).cumsum(1)
    integ2 = np.pad(image * image, ((1, 0), (1, 0)), mode="constant").cumsum(0).cumsum(1)

    def window_sum(ii: np.ndarray) -> np.ndarray:
        return ii[th:ih + 1, tw:iw + 1] - ii[:ih - th + 1, tw:iw + 1] - ii[th:ih + 1, :iw - tw + 1] + ii[:ih - th + 1, :iw - tw + 1]

    sums = window_sum(integ)
    sums2 = window_sum(integ2)
    var = np.maximum(sums2 - sums * sums / n, 0.0)
    numerator = corr
    denom = np.sqrt(var) * t_norm
    out = np.zeros_like(numerator)
    ok = denom > 1e-9
    out[ok] = numerator[ok] / denom[ok]
    return out


def _ncc_at_window(image_window: np.ndarray, template: np.ndarray) -> float:
    a = image_window - np.mean(image_window)
    b = template - np.mean(template)
    denom = float(np.sqrt(np.sum(a * a)) * np.sqrt(np.sum(b * b)))
    if denom < 1e-9:
        return -1.0
    return float(np.sum(a * b) / denom)


def estimate_crop_parameters(original_image, template_image,
                             opts: Optional[CropSearchOptions] = None) -> Optional[CropMatch]:
    """估计裁剪模板在原图中的位置与缩放倍数。"""
    if original_image is None or template_image is None:
        raise _error(ERR_NIL_IMAGE, "裁剪参数估计失败：输入图像为空。")
    options = opts if opts is not None else default_crop_search_options()
    if (not math.isfinite(options.min_scale) or not math.isfinite(options.max_scale)
            or options.min_scale <= 0.0 or options.max_scale < options.min_scale
            or options.search_count == 0):
        raise _error(ERR_INVALID_ARGUMENT, "裁剪参数估计失败：缩放范围或搜索档位非法。")
    original = _rgba_from(original_image)
    template = _rgba_from(template_image)
    oh, ow = original.shape[:2]
    th, tw = template.shape[:2]
    if tw < 8 or th < 8:
        raise _error(ERR_IMAGE_TOO_SMALL, "裁剪参数估计失败：模板图像过小。")
    max_scale = min(options.max_scale, ow / float(tw), oh / float(th))
    min_scale = options.min_scale
    if max_scale < min_scale:
        raise _error(ERR_INVALID_ARGUMENT, "裁剪参数估计失败：缩放范围与图像尺寸不匹配。")

    # 粗分辨率准备：模板工作宽度约 48px，原图工作宽度约 256px
    coarse_tpl_w = min(tw, 96)
    tpl_scale = coarse_tpl_w / float(tw)
    coarse_tw = max(8, int(round(tw * tpl_scale)))
    coarse_th = max(8, int(round(th * tpl_scale)))
    gray_tpl_small = _prep_gray(template, max(tw, th))
    img_small = Image.fromarray(gray_tpl_small.astype(np.float32), mode="F").resize(
        (coarse_tw, coarse_th), Image.Resampling.BILINEAR)
    tpl_coarse = np.asarray(img_small, dtype=np.float64)

    img_work_w = min(ow, 256)
    img_scale = img_work_w / float(ow)
    work_w = max(coarse_tw, int(round(ow * img_scale)))
    work_h = max(coarse_th, int(round(oh * img_scale)))
    gray_orig = _prep_gray(original, max(ow, oh))
    img_work = np.asarray(Image.fromarray(gray_orig.astype(np.float32), mode="F").resize(
        (work_w, work_h), Image.Resampling.BILINEAR), dtype=np.float64)

    count = max(8, min(int(options.search_count), 80))
    log_min, log_max = math.log(min_scale), math.log(max_scale)
    scales = [float(math.exp(log_min + (log_max - log_min) * i / (count - 1))) for i in range(count)]
    best = (-2.0, 0.0, 0, 0, coarse_tw, coarse_th)
    for s in scales:
        rw = int(round(tw * s * img_scale))
        rh = int(round(th * s * img_scale))
        if rw < 4 or rh < 4 or rw > work_w or rh > work_h:
            continue
        tpl_w = rw
        tpl_h = rh
        if tpl_h > work_h or tpl_w > work_w:
            continue
        tpl_resized = np.asarray(Image.fromarray(tpl_coarse.astype(np.float32), mode="F").resize(
            (tpl_w, tpl_h), Image.Resampling.BILINEAR), dtype=np.float64)
        response = _ncc_map(img_work, tpl_resized)
        if response.size == 0:
            continue
        idx = int(np.argmax(response))
        score = float(response.reshape(-1)[idx])
        if score > best[0]:
            yy, xx = divmod(idx, response.shape[1])
            # 将模板响应坐标换算为原图坐标
            x_orig = (xx + tpl_w * 0.5) / img_scale - (tw * s) * 0.5
            y_orig = (yy + tpl_h * 0.5) / img_scale - (th * s) * 0.5
            best = (score, s, x_orig, y_orig, tpl_w, tpl_h)

    if best[0] <= -1.5:
        raise _error(ERR_NOT_DETECTED, "裁剪参数估计失败：未找到有效匹配位置。")

    _, best_scale, best_x, best_y, _tw, _th = best
    # 全分辨率局部精化：先按 0.1% 缩放步长搜索缩放，再在局部窗口内定位最佳整数位置
    gray_orig_full = _prep_gray(original)
    gray_tpl_full = _prep_gray(template)
    search_radius = max(6, int(math.ceil(10.0 / max(img_scale, 1e-6))))
    best_score = -2.0
    refined_scale = best_scale
    refined_x = best_x
    refined_y = best_y
    for scale_factor in np.linspace(0.98, 1.02, 41):
        sc = best_scale * float(scale_factor)
        rw = int(round(tw * sc))
        rh = int(round(th * sc))
        if rw < 8 or rh < 8 or rw > ow or rh > oh:
            continue
        rx0 = max(0, int(round(best_x)) - search_radius)
        ry0 = max(0, int(round(best_y)) - search_radius)
        rx1 = min(ow, int(round(best_x)) + rw + search_radius)
        ry1 = min(oh, int(round(best_y)) + rh + search_radius)
        if rx1 - rx0 < rw or ry1 - ry0 < rh:
            continue
        local = gray_orig_full[ry0:ry1, rx0:rx1]
        tpl_resized = np.asarray(Image.fromarray(gray_tpl_full.astype(np.float32), mode="F").resize(
            (rw, rh), Image.Resampling.BILINEAR), dtype=np.float64)
        response = _ncc_map(local, tpl_resized)
        if response.size == 0:
            continue
        flat_idx = int(np.argmax(response))
        score = float(response.reshape(-1)[flat_idx])
        if score > best_score:
            yy, xx = divmod(flat_idx, response.shape[1])
            best_score = score
            refined_scale = sc
            refined_x = float(rx0 + xx)
            refined_y = float(ry0 + yy)
    # 像素级位置微调
    for dy in (-1.0, 0.0, 1.0):
        for dx in (-1.0, 0.0, 1.0):
            if dx == 0.0 and dy == 0.0:
                continue
            x = refined_x + dx
            y = refined_y + dy
            rw = int(round(tw * refined_scale))
            rh = int(round(th * refined_scale))
            x1 = int(round(x))
            y1 = int(round(y))
            x2 = int(round(x + tw * refined_scale))
            y2 = int(round(y + th * refined_scale))
            if x1 < 0 or y1 < 0 or x2 > ow or y2 > oh or x2 - x1 < 8 or y2 - y1 < 8:
                continue
            region = gray_orig_full[y1:y2, x1:x2]
            tpl_resized = np.asarray(Image.fromarray(gray_tpl_full.astype(np.float32), mode="F").resize(
                (x2 - x1, y2 - y1), Image.Resampling.BILINEAR), dtype=np.float64)
            score = _ncc_at_window(region, tpl_resized)
            if score > best_score:
                best_score = score
                refined_x = x
                refined_y = y
    if best_score <= -1.5:
        raise _error(ERR_NOT_DETECTED, "裁剪参数估计失败：未找到有效匹配位置。")
    rw = tw * refined_scale
    rh = th * refined_scale
    crop = (max(0.0, refined_x), max(0.0, refined_y),
            min(float(ow), refined_x + rw), min(float(oh), refined_y + rh))
    return CropMatch(crop_rect=crop, original_size=(float(ow), float(oh)),
                     score=float(best_score), scale=float(refined_scale))


def recover_crop(template_image, crop_rect: Tuple[float, float, float, float],
                 original_size: Tuple[float, float]) -> Image.Image:
    """按裁剪区域把模板缩放贴回原尺寸黑色画布。"""
    if template_image is None:
        raise _error(ERR_NIL_IMAGE, "裁剪恢复失败：模板图像为空。")
    template = _rgba_from(template_image)
    ow, oh = original_size
    _check_output_size(int(round(ow)), int(round(oh)))
    x1, y1, x2, y2 = crop_rect
    if not all(math.isfinite(v) for v in (x1, y1, x2, y2)):
        raise _error(ERR_INVALID_ARGUMENT, "裁剪恢复失败：裁剪矩形非法。")
    out_w = int(round(ow))
    out_h = int(round(oh))
    ix1 = int(math.floor(x1))
    iy1 = int(math.floor(y1))
    ix2 = int(math.ceil(x2))
    iy2 = int(math.ceil(y2))
    if x2 <= x1 or y2 <= y1 or ix2 <= ix1 or iy2 <= iy1:
        raise _error(ERR_INVALID_ARGUMENT, "裁剪恢复失败：裁剪矩形为空。")
    target_w = max(1, ix2 - ix1)
    target_h = max(1, iy2 - iy1)
    resized = resize_rgba_bilinear(template, target_w, target_h)
    canvas = np.zeros((out_h, out_w, 4), dtype=np.uint8)
    canvas[:, :, 3] = 255
    tx1 = max(0, ix1)
    ty1 = max(0, iy1)
    tx2 = min(out_w, ix2)
    ty2 = min(out_h, iy2)
    if tx2 <= tx1 or ty2 <= ty1:
        raise _error(ERR_INVALID_ARGUMENT, "裁剪恢复失败：裁剪矩形完全位于原图范围之外。")
    sx1 = tx1 - ix1
    sy1 = ty1 - iy1
    canvas[ty1:ty2, tx1:tx2, :3] = resized[sy1:sy1 + (ty2 - ty1), sx1:sx1 + (tx2 - tx1), :3]
    return create_image(canvas)


def _extract_recovered(rgba: np.ndarray) -> Optional[WatermarkResult]:
    try:
        result = watermark.extract(create_image(rgba), error_on_failure=False)
        if result is not None:
            return result
    except QCWatermarkError:
        pass
    try:
        core = watermark._extract_core_robust(rgba)
        if core is not None:
            return core
    except QCWatermarkError:
        pass
    return None


def _build_crop_block_mask(out_w: int, out_h: int,
                           crop_rect: Tuple[float, float, float, float]) -> Optional[np.ndarray]:
    """屏蔽跨裁剪边界的残缺 8×8 分块（只保留完全落在裁剪区域内的块）。"""
    block_cols = (out_w + (out_w & 1)) // 8
    block_rows = (out_h + (out_h & 1)) // 8
    ix1 = int(math.floor(crop_rect[0]))
    iy1 = int(math.floor(crop_rect[1]))
    ix2 = int(math.ceil(crop_rect[2]))
    iy2 = int(math.ceil(crop_rect[3]))
    bx1 = max(0, (ix1 + 7) // 8)
    bx2 = min(block_cols - 1, ix2 // 8 - 1)
    by1 = max(0, (iy1 + 7) // 8)
    by2 = min(block_rows - 1, iy2 // 8 - 1)
    if bx2 < bx1 or by2 < by1:
        return None
    mask = np.zeros((block_rows, block_cols), dtype=bool)
    mask[by1:by2 + 1, bx1:bx2 + 1] = True
    return mask


def _fused_crop_core_extract(template: np.ndarray,
                             crop_rect: Tuple[float, float, float, float],
                             original_size: Tuple[float, float]) -> Optional[WatermarkResult]:
    """按双线性/双三次/Lanczos3 生成候选恢复图，屏蔽边界残块后融合核心帧软投票并做 RS 解码。"""
    out_w = int(round(original_size[0]))
    out_h = int(round(original_size[1]))
    mask = _build_crop_block_mask(out_w, out_h, crop_rect)
    if mask is None:
        return None
    strong = watermark._make_extended_blind_options(watermark.EXTENDED_BLIND_STRENGTH)
    intensity_filters = (Image.Resampling.BILINEAR, Image.Resampling.BICUBIC, Image.Resampling.LANCZOS)
    fused = None
    count = 0
    block_count = 0
    for filter_id in intensity_filters:
        candidate = _recover_crop_with_filter(template, crop_rect, original_size, filter_id, 0.0, 0.0)
        if candidate is None:
            continue
        try:
            averages, weighted, blocks = blind._extract_raw_averages(candidate, watermark.CORE_ENCODED_BITS,
                                                                     strong, mask)
        except QCWatermarkError:
            continue
        fused = averages if fused is None else fused + averages
        count += 1
        block_count = blocks
    if fused is None or count == 0:
        return None
    fused = fused / float(count)
    result = watermark._decode_core_vote_values(fused.tolist(), block_count)
    return result


def _recover_crop_with_filter(template: np.ndarray, crop_rect: Tuple[float, float, float, float],
                              original_size: Tuple[float, float], filter_id,
                              subpixel_dx: float = 0.0, subpixel_dy: float = 0.0) -> Optional[np.ndarray]:
    """与 recover_crop 相同的贴回逻辑，但允许选择重采样核与亚像素偏移，返回 RGBA 数组。"""
    ow, oh = original_size
    out_w = int(round(ow))
    out_h = int(round(oh))
    x1, y1, x2, y2 = crop_rect
    ix1 = int(math.floor(x1))
    iy1 = int(math.floor(y1))
    ix2 = int(math.ceil(x2))
    iy2 = int(math.ceil(y2))
    target_w = max(1, ix2 - ix1)
    target_h = max(1, iy2 - iy1)
    if template is None or target_w <= 0 or target_h <= 0:
        return None
    pil = Image.fromarray(template, mode="RGBA")
    if abs(subpixel_dx) < 1e-9 and abs(subpixel_dy) < 1e-9:
        resized = np.asarray(pil.resize((target_w, target_h), filter_id), dtype=np.uint8)
    else:
        # PIL transform 以输出像素中心映射到输入坐标，附加亚像素偏移
        scale_x = template.shape[1] / float(target_w)
        scale_y = template.shape[0] / float(target_h)
        resized = np.asarray(pil.transform((target_w, target_h), Image.Transform.AFFINE,
                                           (scale_x, 0.0, subpixel_dx * scale_x,
                                            0.0, scale_y, subpixel_dy * scale_y),
                                           resample=filter_id), dtype=np.uint8)
    canvas = np.zeros((out_h, out_w, 4), dtype=np.uint8)
    canvas[:, :, 3] = 255
    tx1 = max(0, ix1)
    ty1 = max(0, iy1)
    tx2 = min(out_w, ix2)
    ty2 = min(out_h, iy2)
    if tx2 <= tx1 or ty2 <= ty1:
        return None
    sx1 = tx1 - ix1
    sy1 = ty1 - iy1
    canvas[ty1:ty2, tx1:tx2, :3] = resized[sy1:sy1 + (ty2 - ty1), sx1:sx1 + (tx2 - tx1), :3]
    return canvas


def extract_crop_template(template_image, crop_rect: Tuple[float, float, float, float],
                          original_size: Tuple[float, float]) -> WatermarkResult:
    """裁剪模板恢复并提取水印（对应 QCBlindWatermarkExtractCropTemplate）。"""
    if template_image is None:
        raise _error(ERR_NIL_IMAGE, "裁剪恢复提取失败：模板图像为空。")
    template = _rgba_from(template_image)
    out_w = int(round(original_size[0]))
    out_h = int(round(original_size[1]))
    _check_output_size(out_w, out_h)
    # 1) 多核融合 + 屏蔽边界残块的核心重复帧解码（主路径）
    result = _fused_crop_core_extract(template, crop_rect, original_size)
    if result is not None:
        return result
    # 2) 普通恢复图回退（兼容标准 DCT、旧版固定帧与扩展自由帧）
    recovered = recover_crop(template_image, crop_rect, original_size)
    rgba = load_image(recovered)
    result = _extract_recovered(rgba)
    if result is not None:
        return result
    # 3) 亚像素相位候选（±0.25/±0.5 像素）融合核心帧投票
    strong = watermark._make_extended_blind_options(watermark.EXTENDED_BLIND_STRENGTH)
    mask = _build_crop_block_mask(out_w, out_h, crop_rect)
    if mask is not None:
        fused = None
        count = 0
        block_count = 0
        for dx, dy in ((-0.25, 0.0), (0.25, 0.0), (0.0, -0.25), (0.0, 0.25),
                       (-0.25, -0.25), (0.25, 0.25)):
            candidate = _recover_crop_with_filter(template, crop_rect, original_size,
                                                  Image.Resampling.BICUBIC, dx, dy)
            if candidate is None:
                continue
            try:
                averages, _w, blocks = blind._extract_raw_averages(candidate, watermark.CORE_ENCODED_BITS,
                                                                   strong, mask)
            except QCWatermarkError:
                continue
            fused = averages if fused is None else fused + averages
            count += 1
            block_count = blocks
        if fused is not None and count > 0:
            result = watermark._decode_core_vote_values((fused / float(count)).tolist(), block_count)
            if result is not None:
                return result
    # 4) 平移 1px 的相位容错候选
    base = rgba.copy()
    h, w = base.shape[:2]
    for dx, dy in ((-1, 0), (1, 0), (0, -1), (0, 1), (-1, -1), (1, 1)):
        shifted = np.zeros_like(base)
        shifted[:, :, 3] = 255
        dst_y0 = max(0, dy)
        dst_x0 = max(0, dx)
        src_y0 = max(0, -dy)
        src_x0 = max(0, -dx)
        copy_h = h - abs(dy)
        copy_w = w - abs(dx)
        if copy_h > 0 and copy_w > 0:
            shifted[dst_y0:dst_y0 + copy_h, dst_x0:dst_x0 + copy_w] = \
                base[src_y0:src_y0 + copy_h, src_x0:src_x0 + copy_w]
            result = _extract_recovered(shifted)
            if result is not None:
                return result
    raise _error(ERR_NOT_DETECTED, "裁剪恢复提取失败：未在恢复图中检测到有效水印。")


# ---------------------------------------------------------------------------
# 透视恢复
# ---------------------------------------------------------------------------

def _solve_homography(src: Sequence[Tuple[float, float]], dst: Sequence[Tuple[float, float]]) -> np.ndarray:
    """求解把 dst 点映射到 src 点的 3×3 单应矩阵（输出像素 -> 输入像素）。"""
    a = np.zeros((8, 8), dtype=np.float64)
    b = np.zeros(8, dtype=np.float64)
    for i in range(4):
        x, y = dst[i]
        u, v = src[i]
        a[i * 2] = [x, y, 1, 0, 0, 0, -u * x, -u * y]
        b[i * 2] = u
        a[i * 2 + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y]
        b[i * 2 + 1] = v
    try:
        h = np.linalg.solve(a, b)
    except np.linalg.LinAlgError:
        raise _error(ERR_INVALID_ARGUMENT, "透视恢复失败：四角点退化，无法计算单应性矩阵。")
    return np.array([[h[0], h[1], h[2]], [h[3], h[4], h[5]], [h[6], h[7], 1.0]], dtype=np.float64)


def _sample_bilinear_gray(src: np.ndarray, sx: np.ndarray, sy: np.ndarray) -> np.ndarray:
    h, w = src.shape[:2]
    out = np.zeros(sx.shape + (4,), dtype=np.uint8)
    out[:, :, 3] = 255
    outside = (sx < -0.5) | (sy < -0.5) | (sx > w - 0.5) | (sy > h - 0.5)
    inside = ~outside
    if not np.any(inside):
        return out
    sx_in = np.clip(sx, 0.0, w - 1.0)
    sy_in = np.clip(sy, 0.0, h - 1.0)
    x0 = np.floor(sx_in).astype(np.int64)
    y0 = np.floor(sy_in).astype(np.int64)
    x1 = np.minimum(x0 + 1, w - 1)
    y1 = np.minimum(y0 + 1, h - 1)
    wx = sx_in - x0
    wy = sy_in - y0
    p00 = src[y0, x0, :3].astype(np.float64)
    p01 = src[y0, x1, :3].astype(np.float64)
    p10 = src[y1, x0, :3].astype(np.float64)
    p11 = src[y1, x1, :3].astype(np.float64)
    top = p00 * (1.0 - wx[:, :, None]) + p01 * wx[:, :, None]
    bottom = p10 * (1.0 - wx[:, :, None]) + p11 * wx[:, :, None]
    value = top * (1.0 - wy[:, :, None]) + bottom * wy[:, :, None]
    sampled = clamp_pixel_c(value)
    out[:, :, :3] = np.where(inside[:, :, None], sampled, 0)
    return out


def recover_perspective(image, corners: Quad | Sequence[Tuple[float, float]],
                        output_size: Tuple[int, int]) -> Image.Image:
    """按已知四角（原图左上/右上/左下/右下在输入图片中的位置）做逆单应性透视恢复。"""
    rgba = _rgba_from(image)
    out_w, out_h = int(round(output_size[0])), int(round(output_size[1]))
    _check_output_size(out_w, out_h)
    if isinstance(corners, Quad):
        pts = [corners.top_left, corners.top_right, corners.bottom_left, corners.bottom_right]
    else:
        pts = list(corners)
    if len(pts) != 4:
        raise _error(ERR_INVALID_ARGUMENT, "透视恢复失败：必须提供四个角点。")
    for x, y in pts:
        if not math.isfinite(x) or not math.isfinite(y):
            raise _error(ERR_INVALID_ARGUMENT, "透视恢复失败：角点坐标非法。")
    dst = [(0.0, 0.0), (float(out_w - 1), 0.0), (0.0, float(out_h - 1)), (float(out_w - 1), float(out_h - 1))]
    hmat = _solve_homography(pts, dst)
    yy, xx = np.mgrid[0:out_h, 0:out_w].astype(np.float64)
    denom = hmat[2, 0] * xx + hmat[2, 1] * yy + hmat[2, 2]
    denom = np.where(np.abs(denom) < 1e-12, 1e-12, denom)
    sx = (hmat[0, 0] * xx + hmat[0, 1] * yy + hmat[0, 2]) / denom
    sy = (hmat[1, 0] * xx + hmat[1, 1] * yy + hmat[1, 2]) / denom
    return create_image(_sample_bilinear_gray(rgba, sx, sy))


def recover_perspective_with_reference(image, reference, options=None, extractor=None):
    """参考图驱动的自动配准 + 透视恢复（P1，默认关闭；需 options.enabled=True）。"""
    from . import registration
    return registration.recover_perspective_with_reference(
        image, reference, options=options, extractor=extractor)


# ---------------------------------------------------------------------------
# 旋转恢复
# ---------------------------------------------------------------------------

def recover_rotation(image, angle_degrees: float, output_size: Tuple[int, int]) -> Image.Image:
    """逆时针校正 angle_degrees 度并重采样到 output_size。"""
    rgba = _rgba_from(image)
    out_w, out_h = int(round(output_size[0])), int(round(output_size[1]))
    _check_output_size(out_w, out_h)
    if not math.isfinite(angle_degrees):
        raise _error(ERR_INVALID_ARGUMENT, "旋转恢复失败：角度非法。")
    angle = math.fmod(angle_degrees, 360.0)
    if angle > 180.0:
        angle -= 360.0
    if angle < -180.0:
        angle += 360.0
    if abs(angle) < 1e-9:
        if rgba.shape[1] == out_w and rgba.shape[0] == out_h:
            return create_image(rgba.copy())
        return create_image(resize_rgba_bilinear(rgba, out_w, out_h))
    h, w = rgba.shape[:2]
    radians = angle * math.pi / 180.0
    cosine = math.cos(radians)
    sine = math.sin(radians)
    cx_in = w * 0.5
    cy_in = h * 0.5
    cx_out = out_w * 0.5
    cy_out = out_h * 0.5
    scale_x = w / float(out_w)
    scale_y = h / float(out_h)
    yy, xx = np.mgrid[0:out_h, 0:out_w].astype(np.float64)
    dx = (xx + 0.5 - cx_out) * scale_x
    dy = (yy + 0.5 - cy_out) * scale_y
    # 与 Objective-C QCBlindWatermarkRecoverRotation 完全一致：radians=-angle，
    # 采样矩阵为攻击矩阵的转置 sx=cos*dx+sin*dy，sy=-sin*dx+cos*dy。
    sx = cosine * dx + sine * dy + cx_in - 0.5
    sy = -sine * dx + cosine * dy + cy_in - 0.5
    return create_image(_sample_bilinear_gray(rgba, sx, sy))


def _try_core_once(rgba: np.ndarray) -> Tuple[Optional[WatermarkResult], float]:
    # 短载荷（≤58 字节）嵌入的是 256/512 固定帧而非核心帧，先按固定帧解码，
    # 否则自动旋转恢复对短载荷图片永远失败。
    fixed = watermark._extract_fixed_blind(rgba)
    if fixed is not None:
        return watermark._blind_result_to_watermark(fixed), fixed.confidence
    height, width = rgba.shape[:2]
    capacity_bits = watermark._extended_capacity_bits(width, height)
    if capacity_bits < watermark.CORE_ENCODED_BITS:
        return None, 0.0
    strong = watermark._make_extended_blind_options(watermark.EXTENDED_BLIND_STRENGTH)
    try:
        raw = blind._extract_raw_result(rgba, watermark.CORE_ENCODED_BITS, strong)
    except QCWatermarkError:
        return None, 0.0
    text = watermark._parse_core_candidates(raw)
    if text:
        result = WatermarkResult(text=text, confidence=raw.confidence, block_count=raw.block_count,
                                 algorithm=watermark.ALGO_BLIND,
                                 frame_bits=watermark.CORE_ENCODED_BITS, extended=True)
        return result, raw.confidence
    return None, raw.confidence


def recover_rotation_auto(image, output_size: Tuple[int, int]) -> Tuple[Image.Image, float]:
    """自动搜索旋转角度并恢复图片；返回 (恢复图, 角度)。未命中抛错。"""
    rgba = _rgba_from(image)
    out_w, out_h = int(round(output_size[0])), int(round(output_size[1]))
    _check_output_size(out_w, out_h)
    # 1) 0/90/180/270 快速通道（无损整像素旋转）
    for turns in range(4):
        candidate = watermark.rotate_quarter_rgba(rgba, turns)
        if candidate.shape[1] != out_w or candidate.shape[0] != out_h:
            candidate = resize_rgba_bilinear(candidate, out_w, out_h)
        result, _ = _try_core_once(candidate)
        if result is not None:
            angle = float((turns * 90 + 180) % 360 - 180)
            return create_image(candidate), angle
    # 2) 粗扫：±180° 内每 5°（与 Objective-C 版一致）
    coarse_scores = []
    for angle in [float(a) for a in range(-180, 181, 5) if a % 90 != 0]:
        recovered = recover_rotation(create_image(rgba), angle, (out_w, out_h))
        result, score = _try_core_once(load_image(recovered))
        if result is not None:
            return recovered, angle
        coarse_scores.append((score, angle))
    coarse_scores.sort(reverse=True)
    top_coarse = [angle for _score, angle in coarse_scores[:3]]
    # 3) 1° 细化（围绕得分最高的 3 个粗扫角度）
    refined_scores = []
    for center in top_coarse:
        for delta in range(-4, 5):
            angle = center + delta
            if angle <= -180 or angle > 180:
                continue
            recovered = recover_rotation(create_image(rgba), angle, (out_w, out_h))
            result, score = _try_core_once(load_image(recovered))
            if result is not None:
                return recovered, angle
            refined_scores.append((score, angle))
    refined_scores.sort(reverse=True)
    # 4) 0.25° 细化（围绕前两名）
    for _score, center in refined_scores[:2]:
        for delta in (-0.75, -0.5, -0.25, 0.25, 0.5, 0.75):
            angle = center + delta
            if angle <= -180 or angle > 180:
                continue
            recovered = recover_rotation(create_image(rgba), angle, (out_w, out_h))
            result, _score2 = _try_core_once(load_image(recovered))
            if result is not None:
                return recovered, angle

    raise _error(ERR_NOT_DETECTED, "自动旋转恢复失败：未搜索到有效核心帧水印。")


# ---------------------------------------------------------------------------
# 自动边框 / 透视检测
# ---------------------------------------------------------------------------

def _detect_content_quad(rgba: np.ndarray) -> Optional[Tuple[Tuple[float, float, float, float], Quad]]:
    """检测白/黑留白背景中的内容区域：返回 (bbox, quad)。"""
    h, w = rgba.shape[:2]
    rgb = rgba[:, :, :3].astype(np.float64)
    gray = 0.299 * rgb[:, :, 0] + 0.587 * rgb[:, :, 1] + 0.114 * rgb[:, :, 2]
    # 背景色由四角小区域中位数估计
    corners = np.concatenate([
        gray[:max(2, h // 40), :max(2, w // 40)].reshape(-1),
        gray[:max(2, h // 40), -max(2, w // 40):].reshape(-1),
        gray[-max(2, h // 40):, :max(2, w // 40)].reshape(-1),
        gray[-max(2, h // 40):, -max(2, w // 40):].reshape(-1),
    ])
    bg = float(np.median(corners))
    if bg < 235.0 and bg > 20.0:
        return None
    threshold = 18.0
    mask = np.abs(gray - bg) > threshold
    # 去除孤立噪点：按行/列统计超过 15% 的前景
    row_counts = np.sum(mask, axis=1)
    col_counts = np.sum(mask, axis=0)
    rows = np.nonzero(row_counts > max(2, w * 0.08))[0]
    cols = np.nonzero(col_counts > max(2, h * 0.08))[0]
    if rows.size == 0 or cols.size == 0:
        return None
    y1, y2 = int(rows[0]), int(rows[-1]) + 1
    x1, x2 = int(cols[0]), int(cols[-1]) + 1
    if (x2 - x1) < w * 0.2 or (y2 - y1) < h * 0.2:
        return None
    if x1 <= 1 and y1 <= 1 and x2 >= w - 1 and y2 >= h - 1:
        return None
    bbox = (float(x1), float(y1), float(x2), float(y2))
    # 估算四角：取内容边缘极值点
    ys, xs = np.nonzero(mask[y1:y2, x1:x2])
    if ys.size == 0:
        return None
    ys = ys + y1
    xs = xs + x1
    s = xs + ys
    d = xs - ys
    quad = Quad(
        top_left=(float(xs[np.argmin(s)]), float(ys[np.argmin(s)])),
        top_right=(float(xs[np.argmax(d)]), float(ys[np.argmax(d)])),
        bottom_left=(float(xs[np.argmin(d)]), float(ys[np.argmin(d)])),
        bottom_right=(float(xs[np.argmax(s)]), float(ys[np.argmax(s)])),
    )
    # 若四边形与 bbox 差异很小，按轴对齐处理
    if (abs(quad.top_left[0] - x1) < 3 and abs(quad.top_left[1] - y1) < 3
            and abs(quad.bottom_right[0] - x2) < 3 and abs(quad.bottom_right[1] - y2) < 3):
        quad = Quad((float(x1), float(y1)), (float(x2 - 1), float(y1)),
                    (float(x1), float(y2 - 1)), (float(x2 - 1), float(y2 - 1)))
    return bbox, quad


def recover_perspective_auto(image, output_size: Tuple[int, int]) -> Tuple[Image.Image, Quad]:
    """自动检测截屏留白或轻微透视边框并恢复图片。返回 (恢复图, 检测到的四角)。"""
    rgba = _rgba_from(image)
    out_w, out_h = int(round(output_size[0])), int(round(output_size[1]))
    _check_output_size(out_w, out_h)
    detection = _detect_content_quad(rgba)
    if detection is None:
        raise _error(ERR_NOT_DETECTED, "自动透视恢复失败：未检测到可分辨的内容边框。")
    bbox, quad = detection
    # 轴对齐优先：直接把内容区域缩放到目标尺寸
    axis_aligned = (abs(quad.top_left[1] - quad.top_right[1]) < 4
                    and abs(quad.bottom_left[1] - quad.bottom_right[1]) < 4
                    and abs(quad.top_left[0] - quad.bottom_left[0]) < 4
                    and abs(quad.top_right[0] - quad.bottom_right[0]) < 4)
    if axis_aligned:
        # 优先：内容仍在原画布坐标（截屏留白/白边遮挡），屏蔽边界残块直接解码
        if _try_masked_core(rgba, bbox) is not None:
            cleaned = _zero_boundary_blocks(rgba, bbox)
            if cleaned.shape[1] == out_w and cleaned.shape[0] == out_h:
                return create_image(cleaned), quad
            return create_image(resize_rgba_bilinear(cleaned, out_w, out_h)), quad
        x1, y1, x2, y2 = bbox
        content = rgba[int(y1):int(y2), int(x1):int(x2)]
        if content.shape[1] == out_w and content.shape[0] == out_h:
            recovered = create_image(content.copy())
        else:
            recovered = create_image(resize_rgba_bilinear(content, out_w, out_h))
        if _extract_recovered(load_image(recovered)) is not None:
            return recovered, quad
    recovered = recover_perspective(create_image(rgba), quad, (out_w, out_h))
    if _extract_recovered(load_image(recovered)) is not None:
        return recovered, quad
    # 轴对齐失败时再做一次回退（某些内容遮住边缘会导致检测 bbox 偏移）
    raise _error(ERR_NOT_DETECTED, "自动透视恢复失败：恢复后未检测到有效水印。")


# ---------------------------------------------------------------------------
# 无原图自动裁剪恢复
# ---------------------------------------------------------------------------

def _zero_boundary_blocks(rgba: np.ndarray, rect: Tuple[float, float, float, float]) -> np.ndarray:
    """把跨内容边界的残缺 8×8 分块置为纯黑，使常规提取自动跳过这些块。"""
    out = rgba.copy()
    h, w = out.shape[:2]
    block_cols = (w + (w & 1)) // 8
    block_rows = (h + (h & 1)) // 8
    ix1 = int(math.floor(rect[0]))
    iy1 = int(math.floor(rect[1]))
    ix2 = int(math.ceil(rect[2]))
    iy2 = int(math.ceil(rect[3]))
    bx1 = max(0, (ix1 + 7) // 8)
    bx2 = min(block_cols - 1, ix2 // 8 - 1)
    by1 = max(0, (iy1 + 7) // 8)
    by2 = min(block_rows - 1, iy2 // 8 - 1)
    for bi in range(block_rows):
        for bj in range(block_cols):
            if by1 <= bi <= by2 and bx1 <= bj <= bx2:
                continue
            y0 = bi * 8
            x0 = bj * 8
            out[y0:min(y0 + 8, h), x0:min(x0 + 8, w), :3] = 0
            out[y0:min(y0 + 8, h), x0:min(x0 + 8, w), 3] = 255
    return out


def _try_masked_core(rgba: np.ndarray, rect: Tuple[float, float, float, float]) -> Optional[WatermarkResult]:
    """在完整画布上屏蔽跨内容边界残块后提取核心重复帧。"""
    h, w = rgba.shape[:2]
    mask = _build_crop_block_mask(w, h, rect)
    if mask is None:
        return None
    strong = watermark._make_extended_blind_options(watermark.EXTENDED_BLIND_STRENGTH)
    try:
        raw = blind._extract_raw_result(rgba, watermark.CORE_ENCODED_BITS, strong, mask)
    except QCWatermarkError:
        return None
    text = watermark._parse_core_candidates(raw)
    if not text:
        return None
    return WatermarkResult(text=text, confidence=raw.confidence, block_count=raw.block_count,
                           algorithm=watermark.ALGO_BLIND,
                           frame_bits=watermark.CORE_ENCODED_BITS, extended=True)


def _try_scale_candidates(rgba: np.ndarray, timeout_deadline: Optional[float]) -> Optional[WatermarkResult]:
    """无原图裁剪缩放候选：常见 1.0..2.0 缩放比例与截屏边框恢复。"""
    h, w = rgba.shape[:2]
    # 1) 轴对齐内容边界直接提取
    detection = _detect_content_quad(rgba)
    if detection is not None:
        bbox, quad = detection
        # 画布坐标未变化的截屏留白：直接在原画布屏蔽边界残块后解码核心帧
        result = _try_masked_core(rgba, bbox)
        if result is not None:
            return result
        x1, y1, x2, y2 = [int(round(v)) for v in bbox]
        content = rgba[y1:y2, x1:x2]
        if content.size > 0:
            result = _extract_recovered(content.copy())
            if result is not None:
                return result
        # 非轴对齐透视：尝试用内容 bbox 尺寸作为近似输出尺寸
        try:
            recovered = recover_perspective(create_image(rgba), quad, (x2 - x1, y2 - y1))
            result = _extract_recovered(load_image(recovered))
            if result is not None:
                return result
        except QCWatermarkError:
            pass
    if timeout_deadline is not None and time.monotonic() > timeout_deadline:
        raise _error(7, "无原图自动裁剪恢复失败：操作超时。")
    # 2) 常用缩放恢复候选（裁剪后又被整体缩放）
    for scale in BORDER_SCALE_CANDIDATES:
        if timeout_deadline is not None and time.monotonic() > timeout_deadline:
            raise _error(7, "无原图自动裁剪恢复失败：操作超时。")
        nw = max(8, int(round(w / scale)))
        nh = max(8, int(round(h / scale)))
        if nw > RECOVERY_MAX_SIDE or nh > RECOVERY_MAX_SIDE or nw * nh > RECOVERY_MAX_PIXELS:
            continue
        if nw == w and nh == h:
            continue
        scaled = resize_rgba_bilinear(rgba, nw, nh)
        result = _extract_recovered(scaled)
        if result is not None:
            return result
    return None


# ---------------------------------------------------------------------------
# 无原图纯裁剪核心帧搜索（对齐 QCBlindCropAutoSearchExpansionAllTurns）
# ---------------------------------------------------------------------------

# 无原图裁剪后又被整体缩放的常见恢复档位（先内容边界，再按档位重采样试提取）。
BORDER_SCALE_CANDIDATES = (1.0, 0.9, 0.8, 0.7, 1.25, 1.5, 2.0)

CROP_AUTO_BIT_COUNT = 2040
CROP_AUTO_HEADER_BITS = 32
CROP_AUTO_CORE_HEADER = bytes((0x51, 0x57, 6, 0))
_CROP_AUTO_PERM = build_watermark_permutation(1, CROP_AUTO_BIT_COUNT).astype(np.int64)
_CROP_AUTO_INV_PERM = np.empty(CROP_AUTO_BIT_COUNT, dtype=np.int64)
_CROP_AUTO_INV_PERM[_CROP_AUTO_PERM] = np.arange(CROP_AUTO_BIT_COUNT, dtype=np.int64)
_CROP_AUTO_HEADER_BITS_ARR = np.unpackbits(np.frombuffer(CROP_AUTO_CORE_HEADER, dtype=np.uint8)).astype(np.uint8)


def _crop_auto_search_options() -> BlindWatermarkOptions:
    """构造 iOS 无原图纯裁剪搜索使用的核心帧盲水印选项。"""
    strength = watermark.EXTENDED_BLIND_STRENGTH
    opts = BlindWatermarkOptions()
    opts.d1 = strength * 1.5
    opts.d2 = strength * (5.0 / 6.0)
    opts.password_image = 1
    opts.password_watermark = 1
    opts.fast_mode = False
    opts.luma_only = True
    opts.adaptive_strength = False
    return opts


def _crop_auto_raise_timeout(rotation_aware: bool) -> None:
    scene = "无原图旋转裁剪恢复" if rotation_aware else "无原图裁剪恢复"
    raise _error(7, f"{scene}失败：超过指定超时时间。")


def _crop_auto_check_deadline(deadline: Optional[float], rotation_aware: bool) -> None:
    if deadline is not None and time.monotonic() > deadline:
        _crop_auto_raise_timeout(rotation_aware)


def _crop_auto_header_survivors(grid: blind.GridContext,
                                stride: int,
                                bases: np.ndarray,
                                map_r: np.ndarray,
                                map_c: np.ndarray,
                                deadline: Optional[float],
                                rotation_aware: bool) -> list[int]:
    """对单个 B0 候选起始块序号做 32 bit 头部预筛，返回通过软边距约束的 base 列表。"""
    survivors: list[int] = []
    if bases.size == 0:
        return survivors
    header = _CROP_AUTO_HEADER_BITS_ARR
    block_cols = grid.block_cols
    chunk_size = 2048
    for offset in range(0, int(bases.size), chunk_size):
        _crop_auto_check_deadline(deadline, rotation_aware)
        base = bases[offset:offset + chunk_size].astype(np.int64, copy=False)
        n = int(base.size)
        mismatch = np.zeros(n, dtype=np.int16)
        known = np.zeros(n, dtype=np.int16)
        margin = np.zeros(n, dtype=np.float64)
        active = np.arange(n, dtype=np.int64)
        for j in range(CROP_AUTO_HEADER_BITS):
            if active.size == 0:
                break
            if (j & 3) == 0:
                _crop_auto_check_deadline(deadline, rotation_aware)
            b = base[active]
            target = (int(_CROP_AUTO_INV_PERM[j]) - b) % CROP_AUTO_BIT_COUNT
            r = map_r[target]
            c = map_c[target]
            valid = r >= 0
            values = np.full(active.size, np.nan, dtype=np.float64)
            if np.any(valid):
                rr = r[valid]
                cc = c[valid]
                bb = b[valid]
                flat = rr * block_cols + cc
                virtual = bb + rr * stride + cc
                values[valid] = grid.evaluate_blocks(flat, virtual)
            value_known = ~np.isnan(values)
            bit = (values > 0.5).astype(np.int16)
            hbit = int(header[j])
            new_mismatch = mismatch[active] + (value_known & (bit != hbit)).astype(np.int16)
            new_known = known[active] + value_known.astype(np.int16)
            delta = np.where(hbit == 1, values - 0.5, 0.5 - values)
            new_margin = margin[active] + np.where(value_known, delta, 0.0)
            mismatch[active] = new_mismatch
            known[active] = new_known
            margin[active] = new_margin
            keep = new_mismatch <= 2
            if j == 7:
                keep &= new_mismatch <= 1
            active = active[keep]
        if active.size > 0:
            known_a = known[active]
            mismatch_a = mismatch[active]
            margin_a = margin[active]
            ok = ((known_a >= 24) & (mismatch_a <= 2) &
                  (margin_a > 1.5 * known_a.astype(np.float64) / float(CROP_AUTO_HEADER_BITS)))
            survivors.extend(int(v) for v in base[active[ok]])
    return survivors


def _crop_auto_decode_candidate(grid: blind.GridContext,
                                stride: int,
                                base: int,
                                row_start: int,
                                row_end: int,
                                col_start: int,
                                col_end: int) -> Optional[WatermarkResult]:
    """按候选 (B0, base) 聚合核心帧 2040 bit 软投票并尝试 RS 解码。"""
    rows = np.arange(row_start, row_end, dtype=np.int64)
    cols = np.arange(col_start, col_end, dtype=np.int64)
    if rows.size == 0 or cols.size == 0:
        return None
    rr = np.repeat(rows, cols.size)
    cc = np.tile(cols, rows.size)
    flat = rr * grid.block_cols + cc
    virtual = int(base) + rr * int(stride) + cc
    values = grid.evaluate_blocks(flat, virtual)
    ok = ~np.isnan(values)
    if not np.any(ok):
        return None
    q = virtual[ok] % CROP_AUTO_BIT_COUNT
    sums = np.bincount(q, weights=values[ok], minlength=CROP_AUTO_BIT_COUNT)
    counts = np.bincount(q, minlength=CROP_AUTO_BIT_COUNT)
    averages = np.where(counts > 0, sums / np.maximum(counts, 1), 0.5)
    ordered = averages[_CROP_AUTO_INV_PERM]
    return watermark._decode_core_vote_values(ordered, CROP_AUTO_BIT_COUNT)


def _crop_auto_search_phase(src: np.ndarray,
                            src_w: int,
                            src_h: int,
                            pad_x: int,
                            pad_y: int,
                            expansion: float,
                            grid_options: BlindWatermarkOptions,
                            deadline: Optional[float],
                            rotation_aware: bool) -> Optional[WatermarkResult]:
    """在指定 8×8 对齐相位与搜索倍率内枚举 B0、row0、col0 恢复纯裁剪核心帧。"""
    padded_w = ((src_w + pad_x + 7) // 8) * 8
    padded_h = ((src_h + pad_y + 7) // 8) * 8
    block_cols = padded_w // 8
    block_rows = padded_h // 8
    total_blocks = block_cols * block_rows
    if total_blocks < CROP_AUTO_BIT_COUNT + 1 or total_blocks > 100000:
        return None
    col_start = 0 if pad_x == 0 else 1
    col_end = min((pad_x + src_w) // 8, block_cols)
    row_start = 0 if pad_y == 0 else 1
    row_end = min((pad_y + src_h) // 8, block_rows)
    if col_end - col_start < 4 or row_end - row_start < 4:
        return None
    canvas = np.zeros((padded_h, padded_w, 4), dtype=np.uint8)
    canvas[:, :, 3] = 255
    canvas[pad_y:pad_y + src_h, pad_x:pad_x + src_w, :] = src
    try:
        grid = blind.GridContext(canvas, grid_options)
    except QCWatermarkError:
        return None
    if grid.block_cols != block_cols:
        return None
    min_b0 = (src_w + (src_w & 1)) // 8
    if min_b0 < 1:
        min_b0 = 1
    max_b0 = int(math.ceil(float(src_w) * expansion / 8.0))
    max_orig_rows = int(math.ceil(float(src_h) * expansion / 8.0))
    if max_b0 < min_b0:
        max_b0 = min_b0
    map_r = np.full(CROP_AUTO_BIT_COUNT, -1, dtype=np.int64)
    map_c = np.full(CROP_AUTO_BIT_COUNT, -1, dtype=np.int64)
    for stride in range(min_b0, max_b0 + 1):
        _crop_auto_check_deadline(deadline, rotation_aware)
        map_r.fill(-1)
        map_c.fill(-1)
        for r in range(row_start, row_end):
            for c in range(col_start, col_end):
                if not grid.block_is_valid(r, c):
                    continue
                q0 = (r * stride + c) % CROP_AUTO_BIT_COUNT
                if map_r[q0] < 0:
                    map_r[q0] = r
                    map_c[q0] = c
        # C 整数除法向零截断，这里显式 int(/8) 保持一致。
        col0_max = int((8 * stride + 1 - pad_x - src_w) / 8)
        if col0_max < 0:
            continue
        if col0_max > stride:
            col0_max = stride
        row0_max = int((8 * max_orig_rows + 1 - pad_y - src_h) / 8)
        if row0_max < 0:
            continue
        if row0_max > max_orig_rows:
            row0_max = max_orig_rows
        row0s = np.arange(row0_max + 1, dtype=np.int64)
        col0s = np.arange(col0_max + 1, dtype=np.int64)
        bases = (row0s[:, None] * stride + col0s[None, :]).reshape(-1)
        bases = np.unique(bases)
        survivors = _crop_auto_header_survivors(grid, stride, bases, map_r, map_c,
                                                deadline, rotation_aware)
        for base in survivors:
            _crop_auto_check_deadline(deadline, rotation_aware)
            result = _crop_auto_decode_candidate(grid, stride, base,
                                                 row_start, row_end, col_start, col_end)
            if result is not None:
                return result
    return None


def _crop_auto_search_expansion(src: np.ndarray,
                                expansion: float,
                                grid_options: BlindWatermarkOptions,
                                rotation_aware: bool,
                                deadline: Optional[float]) -> Optional[WatermarkResult]:
    """按倍率枚举 4 个旋转方向（可选）与 64 种 8×8 分块相位。"""
    src_h, src_w = src.shape[:2]
    turns_range = range(4) if rotation_aware else (0,)
    turned = {}
    for turns in turns_range:
        if turns == 0:
            turned[turns] = src
        else:
            candidate = watermark.rotate_quarter_rgba(src, turns)
            turned[turns] = candidate
    # 相位优先、方向轮转，与 iOS 的交错提交顺序一致。
    for idx in range(64):
        pad_y = idx // 8
        pad_x = idx % 8
        for turns in turns_range:
            _crop_auto_check_deadline(deadline, rotation_aware)
            candidate = turned[turns]
            ch, cw = candidate.shape[:2]
            result = _crop_auto_search_phase(candidate, cw, ch, pad_x, pad_y,
                                             expansion, grid_options, deadline,
                                             rotation_aware)
            if result is not None:
                return result
    return None


def _crop_auto_search_pure_crop(rgba: np.ndarray,
                                rotation_aware: bool,
                                deadline: Optional[float]) -> Optional[WatermarkResult]:
    """无边框纯裁剪核心重复帧自动恢复：1.5×~2.0× 范围（等价 iOS 两阶段扩展，合并为单次相位遍历）。"""
    src_h, src_w = rgba.shape[:2]
    if ((src_w + 7) // 8) * ((src_h + 7) // 8) <= CROP_AUTO_BIT_COUNT:
        return None
    options = _crop_auto_search_options()
    # iOS 先 1.5× 再 2.0× 遍历 64 相位；每相位的候选步长升序检查，合并 2.0× 范围
    # 与两阶段的结果集合完全一致，但避免搜索 2.0× 时重复遍历前 64 个相位。
    _crop_auto_check_deadline(deadline, rotation_aware)
    return _crop_auto_search_expansion(rgba, 2.0, options, rotation_aware, deadline)


def _try_border_auto_crop(rgba: np.ndarray, deadline: Optional[float],
                          rotation_aware: bool) -> Optional[WatermarkResult]:
    """步骤 2：白/黑留白、截屏边框或透视边框自动恢复。"""
    h, w = rgba.shape[:2]
    detection = _detect_content_quad(rgba)
    border_result = None
    if detection is not None:
        bbox, quad = detection
        axis_aligned = (abs(quad.top_left[1] - quad.top_right[1]) < 4
                        and abs(quad.bottom_left[1] - quad.bottom_right[1]) < 4
                        and abs(quad.top_left[0] - quad.bottom_left[0]) < 4
                        and abs(quad.top_right[0] - quad.bottom_right[0]) < 4)
        if axis_aligned:
            # 画布网格与截屏留白原图一致时，直接屏蔽边界残块解码，避免整图重采样。
            result = _try_masked_core(rgba, bbox)
            if result is not None:
                return result
            x1, y1, x2, y2 = [int(round(v)) for v in bbox]
            content = rgba[max(0, y1):min(h, y2), max(0, x1):min(w, x2)]
            if content.size > 0:
                result = _extract_recovered(content.copy())
                if result is not None:
                    return result
    _crop_auto_check_deadline(deadline, rotation_aware)
    # 与 iOS 一致：优先按输入画布尺寸调用自动透视恢复；恢复后仍可回退到内容尺寸。
    for size in ((w, h), None):
        try:
            if size is None:
                if detection is None:
                    break
                bbox, _quad = detection
                x1, y1, x2, y2 = [int(round(v)) for v in bbox]
                cw, ch = max(8, x2 - x1), max(8, y2 - y1)
                if (cw, ch) == (w, h):
                    break
                recovered = recover_perspective(create_image(rgba), detection[1], (cw, ch))
            else:
                recovered, _quad = recover_perspective_auto(create_image(rgba), size)
            result = _extract_recovered(load_image(recovered))
            if result is not None:
                return result
        except QCWatermarkError as exc:
            if exc.code == 7 and deadline is not None and time.monotonic() > deadline:
                _crop_auto_raise_timeout(rotation_aware)
    _crop_auto_check_deadline(deadline, rotation_aware)
    return None

def _extract_crop_auto_impl(rgba: np.ndarray,
                            timeout_seconds: Optional[float],
                            rotation_aware: bool) -> WatermarkResult:
    """无原图自动裁剪恢复主流程（与 iOS 顺序一致）。"""
    deadline = (time.monotonic() + float(timeout_seconds)
                if timeout_seconds is not None and timeout_seconds > 0 else None)
    _crop_auto_check_deadline(deadline, rotation_aware)
    # 1) 原图直接提取
    direct = _extract_recovered(rgba)
    if direct is not None:
        return direct
    _crop_auto_check_deadline(deadline, rotation_aware)
    # 2) 白/黑留白或透视边框
    border_result = _try_border_auto_crop(rgba, deadline, rotation_aware)
    if border_result is not None:
        return border_result
    _crop_auto_check_deadline(deadline, rotation_aware)
    # 3) 无边框纯裁剪：64 相位 × 1.5×/2.0×（rotation_aware 时再乘 4 方向）
    pure_result = _crop_auto_search_pure_crop(rgba, rotation_aware, deadline)
    if pure_result is not None:
        return pure_result
    _crop_auto_check_deadline(deadline, rotation_aware)
    # 4) 兼容扩展：裁剪后又缩放的小范围候选（不改变 iOS 原流程结果）
    try:
        scale_result = _try_scale_candidates(rgba, deadline)
    except QCWatermarkError as exc:
        if exc.code == 7:
            _crop_auto_raise_timeout(rotation_aware)
        scale_result = None
    if scale_result is not None:
        return scale_result
    _crop_auto_check_deadline(deadline, rotation_aware)
    scene = "无原图旋转裁剪恢复" if rotation_aware else "无原图裁剪恢复"
    if rotation_aware:
        raise _error(ERR_NOT_DETECTED,
                     f"{scene}失败：未检测到核心重复帧水印（当前自动搜索支持纯裁剪且原图宽高不超过裁剪图 2 倍，"
                     "并可容忍 90°/180°/270° 无损整图旋转；若裁剪后又缩放、原图更大或使用旧帧格式，"
                     "请提供原图调用 estimate_crop_parameters / recover_crop）。")
    raise _error(ERR_NOT_DETECTED,
                 f"{scene}失败：未检测到核心重复帧水印（当前自动搜索支持纯裁剪且原图宽高不超过裁剪图 2 倍；"
                 "若裁剪后又缩放、原图更大或使用旧帧格式，请提供原图调用 estimate_crop_parameters / recover_crop）。")


def extract_crop_auto(image) -> WatermarkResult:
    """无原图自动裁剪恢复：直接提取 → 自动检测留白/截图边框 → 纯裁剪核心帧搜索 → 缩放候选。"""
    rgba = _rgba_from(image)
    return _extract_crop_auto_impl(rgba, None, False)


def extract_crop_auto_with_timeout(image, timeout_seconds: float) -> WatermarkResult:
    """带超时的无原图自动裁剪恢复；超时抛出恢复错误码 7。"""
    rgba = _rgba_from(image)
    return _extract_crop_auto_impl(rgba, timeout_seconds, False)


def extract_crop_auto_rotation_aware(image) -> WatermarkResult:
    """容忍 0/90/180/270 无损整图旋转的无原图自动裁剪恢复。"""
    rgba = _rgba_from(image)
    return _extract_crop_auto_impl(rgba, None, True)


def extract_crop_auto_rotation_aware_with_timeout(image, timeout_seconds: float) -> WatermarkResult:
    """带超时且容忍 0/90/180/270 无损整图旋转的无原图自动裁剪恢复。"""
    rgba = _rgba_from(image)
    return _extract_crop_auto_impl(rgba, timeout_seconds, True)


# ---------------------------------------------------------------------------
# 无原图缩放 + 旋转联合搜索
# ---------------------------------------------------------------------------

GEO_DEFAULT_TIMEOUT_SECONDS = 10.0
#: 常见原图宽度（相机原片、常见压宽度），搜索时优先验证这些候选。
GEO_COMMON_WIDTHS = (4032, 4000, 3840, 3264, 3024, 3000, 2560, 2448, 2160, 2048, 1920, 1600,
                     1440, 1280, 1242, 1200, 1125, 1080, 1024, 960, 768, 750, 720, 640, 480)
#: 常见缩放比（攻击缩放与还原缩放两个方向都覆盖）。
_GEO_RATIOS = (4 / 3, 3 / 2, 2, 5 / 4, 5 / 2, 3, 4, 3 / 4, 2 / 3, 1 / 2, 2 / 5, 1 / 3, 1 / 4)
_GEO_SWEEP_STEP = 3          # 原宽度容差为 -1..+2 像素，步长 3 保证至少一个候选落在容差内
_GEO_MIN_SCORE = 0.30        # 横带 t 统计量低于此值视为噪声
_GEO_EARLY_EXIT_SCORE = 0.55  # 某方向最高分达到该值即提前进入全图精细验证
_GEO_VERIFY_FLOOR = 0.40       # 进入全图验证的最低横带得分（防止纯噪声候选占用验证时间）
_GEO_VERIFY_LIMIT = 6          # 每个方向进入全图验证的候选宽度上限（升序取最小的几个）
_GEO_MAX_PIXELS = 64000000


@dataclass
class GeometryEstimate:
    """几何攻击参数估计结果。"""
    width: int                 #: 还原后的原图宽度（像素）
    height: int                #: 还原后的原图高度（像素）
    rotation_degrees: float    #: 逆时针旋转角度（度，PIL rotate 约定），0 表示未旋转
    quarter_turns: int         #: 顺时针 90° 的整数倍旋转次数（0..3）
    score: float               #: 横带打分（t 统计量），越大越可信


def _geo_raise_timeout() -> None:
    raise _error(ERR_NOT_DETECTED, "无原图缩放旋转恢复失败：超过指定超时时间。")


def estimate_rotation_from_border(rgba: np.ndarray) -> Optional[float]:
    """从旋转留下的纯色填充角估算旋转角度。

    仅在四角均为同一纯色（黑/白）填充、且中心有内容时生效；角度范围 0.15°..20°。
    无填充角（截掉边角、透视拍摄等）时返回 None，此时联合搜索按未旋转处理。

    :param rgba: RGBA8 像素。
    :return: 逆时针旋转角度（度，与 PIL ``rotate`` 一致）；无法判定返回 None。
    """
    h, w = rgba.shape[:2]
    if h < 96 or w < 96:
        return None
    rgb = rgba[:, :, :3].astype(np.float64)
    gray = 0.299 * rgb[:, :, 0] + 0.587 * rgb[:, :, 1] + 0.114 * rgb[:, :, 2]
    # 背景色取四个极角 3×3 的中位数：小角度旋转时填充三角只有几像素，不能用大块角落判定
    corner_values = []
    for patch in (gray[:3, :3], gray[:3, -3:], gray[-3:, :3], gray[-3:, -3:]):
        corner_values.append(float(np.median(patch)))
    bg = float(np.median(corner_values))
    if not (bg >= 235.0 or bg <= 20.0) or max(corner_values) - min(corner_values) > 6.0:
        return None
    mask = np.abs(gray - bg) > 18.0

    def fit(line_coords: np.ndarray, line_positions: np.ndarray, limit: int) -> Optional[float]:
        ok = (line_positions > 0) & (line_positions < limit - 1)
        x, y = line_coords[ok], line_positions[ok]
        if x.size < 16:
            return None
        slope = 0.0
        for _ in range(2):  # 两轮最小二乘，剔除残差 > 2 像素的离群点
            slope, intercept = np.polyfit(x, y, 1)
            keep = np.abs(y - (slope * x + intercept)) <= 2.0
            if keep.sum() < 16 or keep.all():
                break
            x, y = x[keep], y[keep]
        return float(slope)

    cols = np.arange(w // 4, 3 * w // 4, dtype=np.float64)
    rows = np.arange(h // 4, 3 * h // 4, dtype=np.float64)
    # 上/下边界 y 随 x 的斜率为 -tan(θ)；左/右边界 x 随 y 的斜率为 +tan(θ)
    top = np.array([int(np.argmax(mask[:, x])) if mask[:, x].any() else -1 for x in cols.astype(int)])
    bottom = np.array([int(h - 1 - np.argmax(mask[::-1, x])) if mask[:, x].any() else -1 for x in cols.astype(int)])
    left = np.array([int(np.argmax(mask[y, :])) if mask[y, :].any() else -1 for y in rows.astype(int)])
    right = np.array([int(w - 1 - np.argmax(mask[y, ::-1])) if mask[y, :].any() else -1 for y in rows.astype(int)])
    angles = []
    for coords, positions, limit, sign in ((cols, top, h, -1.0), (cols, bottom, h, -1.0),
                                           (rows, left, w, 1.0), (rows, right, w, 1.0)):
        slope = fit(coords, positions.astype(np.float64), limit)
        if slope is not None:
            angles.append(sign * math.degrees(math.atan(slope)))
    # 至少三条边界可用且相互一致，排除把图像内容边缘误当填充边界的情况
    if len(angles) < 3 or max(angles) - min(angles) > 0.3:
        return None
    angle = float(sum(angles) / len(angles))
    if not 0.15 <= abs(angle) <= 20.0:
        return None
    return angle


def _geo_band_bounds(height: int) -> Tuple[int, int]:
    """打分横带取 3H/8..H/2（紧邻中心上方），对残余旋转误差最不敏感。"""
    r0 = (3 * height // 8) // 8
    return r0, max(r0 + 1, height // 16)


def _geo_t_score(sums: np.ndarray, counts: np.ndarray) -> float:
    votes = counts > 0
    if not np.any(votes):
        return 0.0
    return float(np.mean(np.abs(sums[votes] - 0.5 * counts[votes]) / np.sqrt(counts[votes])))


def _geo_score(rgba: np.ndarray) -> Tuple[float, str]:
    """对还原候选图的 256/512 固定帧打分，返回 (t 统计量, 'fixed')。

    注意：把候选图放大整数倍也会得到高分（评分网格仍切到水印图案的一部分），
    因此高分候选中**最小的宽度**才是真实原图宽度，调用方须按宽度升序验证。
    """
    h, w = rgba.shape[:2]
    r0, r1 = _geo_band_bounds(h)
    band = rgba[r0 * 8:r1 * 8]
    if band.shape[0] < 8:
        return 0.0, "fixed"
    best, frame = 0.0, "fixed"
    legacy = blind.default_options()
    values, indices, _ = blind._accumulate_frame_votes(band, legacy, blind.BLIND_LEGACY_FRAME_BITS,
                                                       index_row_offset=r0, raw_values=True)
    if values.shape[0] >= blind.BLIND_LEGACY_FRAME_BITS:
        flat_values = values.reshape(-1)
        flat_indices = np.repeat(indices, values.shape[1])
        for bits in (blind.BLIND_LEGACY_FRAME_BITS, blind.BLIND_FRAME_BITS):
            if values.shape[0] < bits:
                continue
            mult, off = blind.prepare_bit_mapping(legacy.password_watermark, bits)
            idx = (flat_indices * mult + off) % bits
            sums = np.zeros(bits)
            counts = np.zeros(bits)
            np.add.at(sums, idx, flat_values)
            np.add.at(counts, idx, 1)
            score = _geo_t_score(sums, counts)
            if score > best:
                best, frame = score, "fixed"
    # 扩展帧（载荷 > 58 字节）每比特仅 1 票，重采样后无法恢复，也不参与打分。
    return best, frame


def _geo_resample(rgba: np.ndarray, width: int, height: int) -> np.ndarray:
    """左上角锚定的双线性缩放，与常见缩放攻击的像素映射一致，可精确逆变换。"""
    if rgba.shape[1] == width and rgba.shape[0] == height:
        return rgba
    return np.asarray(create_image(rgba).resize((width, height), Image.BILINEAR))


def _geo_candidate(rgba: np.ndarray, rotation: float, turns: int, width: int, height: int) -> np.ndarray:
    """按 (90° 次数, 旋转角, 还原尺寸) 生成候选图：先整像素旋转，再撤销小角度旋转，最后缩放。

    搜索与最终还原都走这一条路径，保证解码时像素映射与打分时完全一致。
    """
    base = watermark.rotate_quarter_rgba(rgba, turns) if turns else rgba
    if rotation:
        base = np.asarray(create_image(base).rotate(-rotation, resample=Image.BILINEAR))
    return _geo_resample(base, width, height)


def _geo_decode(rgba: np.ndarray, frame: str) -> Optional[WatermarkResult]:
    """对候选图做全图解码：固定帧走 256/512 帧，扩展帧走强档仅亮度帧。"""
    if frame == "fixed":
        fixed = watermark._extract_fixed_blind(rgba)
        if fixed is not None:
            return watermark._blind_result_to_watermark(fixed)
    h, w = rgba.shape[:2]
    capacity_bits = watermark._extended_capacity_bits(w, h)
    if capacity_bits < watermark.EXTENDED_HEADER_BYTES * 8 + 8:
        return None
    strong = watermark._make_extended_blind_options(watermark.EXTENDED_BLIND_STRENGTH)
    try:
        raw = blind._extract_raw_result(rgba, capacity_bits, strong)
    except QCWatermarkError:
        return None
    parsed = watermark._parse_extended_candidates(raw, capacity_bits)
    if parsed is None:
        return None
    text, required_bits = parsed
    return WatermarkResult(text=text, confidence=raw.confidence, block_count=raw.block_count,
                           algorithm=watermark.ALGO_BLIND, frame_bits=required_bits, extended=True)


def _geo_width_candidates(width: int) -> Tuple[int, int, List[int], List[int]]:
    """生成还原宽度候选：(下限, 上限, 常见宽度/比例候选, 其余按步长扫描的候选)。"""
    lo, hi = max(64, width // 2), min(16384, width * 2)
    nice: List[int] = []

    def add(value: float) -> None:
        v = int(round(value))
        if lo <= v <= hi and v not in nice:
            nice.append(v)

    add(width)
    for ratio in _GEO_RATIOS:
        add(width * ratio)
        add(width / ratio)
    for common in GEO_COMMON_WIDTHS:
        add(common)
    nice_set = set(nice)
    sweep = [v for v in range(lo, hi + 1, _GEO_SWEEP_STEP) if v not in nice_set]
    return lo, hi, nice, sweep


def _geo_source_size(rgba: np.ndarray, turns: int) -> Tuple[int, int]:
    h, w = rgba.shape[:2]
    return (h, w) if turns % 2 else (w, h)


def estimate_geometry_auto(image, timeout_seconds: float = GEO_DEFAULT_TIMEOUT_SECONDS,
                           allow_upscale: bool = True) -> GeometryEstimate:
    """无原图估计缩放/旋转攻击参数（不做最终解码）。

    搜索分两级：先用中心横带对 (还原宽度, 90° 次数) 做快速打分，再对前几名做全图验证；
    旋转角优先从纯色填充角估计，没有填充角时按未旋转处理（无边框的小角度旋转不在支持范围内）。

    :param image: 输入图片（路径/PIL/ndarray）。
    :param timeout_seconds: 超时秒数；超时未命中抛出错误码 7。
    :param allow_upscale: 是否允许把图放大还原（压缩缩小后的图片需要）。
    :return: 几何参数估计；未命中抛出错误码 7。
    """
    deadline = time.monotonic() + float(timeout_seconds)
    rgba = _rgba_from(image)
    _check_image(rgba)
    rotation = estimate_rotation_from_border(rgba) or 0.0
    # 候选分两段（常见宽度/比例优先，其余按步长扫描），分段在外、90° 次数在内：
    # 四个方向的常见候选约 1 秒内即可覆盖，避免某个方向的全量扫描拖慢其他方向。
    plans = []
    for turns in range(4):
        src_w, src_h = _geo_source_size(rgba, turns)
        lo, hi, nice, sweep = _geo_width_candidates(src_w)
        if not allow_upscale:
            hi = min(hi, src_w)
        plans.append((turns, src_w, src_h, lo, hi, nice, sweep))
    for segment_index in (0, 1):
        for turns, src_w, src_h, lo, hi, nice, sweep in plans:
            ranked: List[Tuple[float, int]] = []
            for width in (nice if segment_index == 0 else sweep):
                if width < lo or width > hi:
                    continue
                if time.monotonic() > deadline - 0.5:
                    break
                height = int(round(src_h * width / src_w))
                if height < 64 or width * height > _GEO_MAX_PIXELS:
                    continue
                score, _frame = _geo_score(_geo_candidate(rgba, rotation, turns, width, height))
                if score >= _GEO_MIN_SCORE:
                    ranked.append((score, width))
            if ranked:
                best_score = max(ranked)[0]
                # 放大候选因双线性平滑噪声而得分偏高，真值（最小宽度）得分可能只有 best 的一半左右，
                # 因此验证门槛取相对值 0.5·best，并按宽度升序最多验证 _GEO_VERIFY_LIMIT 个候选。
                strong = [(score, width) for score, width in ranked if score >= max(_GEO_VERIFY_FLOOR, 0.5 * best_score)]
                if strong:
                    # 高分候选按宽度升序验证：放大整数倍的候选也会高分，最小宽度才是真实原图。
                    strong.sort(key=lambda item: item[1])
                    strong = strong[:_GEO_VERIFY_LIMIT]
                    hit = _geo_verify(rgba, rotation, turns, strong, src_w, src_h, deadline)
                    if hit is not None:
                        return hit
            if time.monotonic() > deadline:
                _geo_raise_timeout()
    _geo_raise_timeout()
    raise AssertionError("unreachable")


def _geo_verify(rgba: np.ndarray, rotation: float, turns: int, strong: List[Tuple[float, int]],
                src_w: int, src_h: int, deadline: float) -> Optional[GeometryEstimate]:
    """对高分候选做全图验证（宽度 ±1 像素；有旋转估计时再试 ±0.1°）。"""
    for score, width in strong[:_GEO_VERIFY_LIMIT]:
        for delta in (0, -1, 1):
            for dtheta in ((0.0, -0.1, 0.1) if rotation else (0.0,)):
                if time.monotonic() > deadline:
                    _geo_raise_timeout()
                w2 = width + delta
                h2 = int(round(src_h * w2 / src_w))
                if _geo_decode(_geo_candidate(rgba, rotation + dtheta, turns, w2, h2), "fixed") is not None:
                    return GeometryEstimate(width=w2, height=h2, rotation_degrees=rotation + dtheta,
                                            quarter_turns=turns, score=score)
    return None


def apply_geometry(image, estimate: GeometryEstimate):
    """按估计出的几何参数还原图片（与搜索时的候选构造完全一致）。"""
    rgba = _rgba_from(image)
    return create_image(_geo_candidate(rgba, estimate.rotation_degrees, estimate.quarter_turns,
                                       estimate.width, estimate.height))


def extract_geo_auto_with_timeout(image, timeout_seconds: float = GEO_DEFAULT_TIMEOUT_SECONDS,
                                  allow_upscale: bool = True) -> WatermarkResult:
    """无原图从缩放/旋转攻击后的图片提取水印（先估计几何参数，再按参数还原并解码）。

    :param image: 输入图片（路径/PIL/ndarray）。
    :param timeout_seconds: 超时秒数。
    :param allow_upscale: 是否允许把图放大还原。
    :return: 水印结果；未命中或超时抛出错误码 7。
    """
    estimate = estimate_geometry_auto(image, timeout_seconds, allow_upscale)
    candidate = np.asarray(apply_geometry(image, estimate))
    result = _geo_decode(candidate, "fixed") or _geo_decode(candidate, "extended")
    if result is None:
        raise _error(ERR_NOT_DETECTED, "无原图缩放旋转恢复失败：还原后未检测到有效水印。")
    return result
