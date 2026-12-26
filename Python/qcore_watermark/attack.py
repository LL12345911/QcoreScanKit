"""盲水印攻击模拟工具（对应 QCBlindWatermarkAttack.h / blind_watermark att.py）。"""

from __future__ import annotations

import math
from typing import Optional, Tuple

import numpy as np
from PIL import Image

from ._image import create_image, load_image, resize_rgba_bilinear
from ._numeric import MASK64, clamp_pixel_c, mix64, next_random
from .errors import (
    ATTACK_ERROR_DOMAIN,
    ERR_IMAGE_READ,
    ERR_IMAGE_TOO_SMALL,
    ERR_IMAGE_WRITE,
    ERR_INVALID_ARGUMENT,
    ERR_NIL_IMAGE,
    QCWatermarkError,
)

ATTACK_MAX_SIDE = 16384
ATTACK_MAX_PIXELS = 200000000


def _error(code: int, message: str) -> QCWatermarkError:
    return QCWatermarkError(code, message, ATTACK_ERROR_DOMAIN)


def _copy_rgba(image) -> np.ndarray:
    if image is None:
        raise _error(ERR_NIL_IMAGE, "攻击模拟失败：输入图像为空。")
    rgba = load_image(image)
    h, w = rgba.shape[:2]
    if w == 0 or h == 0 or w > ATTACK_MAX_SIDE or h > ATTACK_MAX_SIDE or w * h > ATTACK_MAX_PIXELS:
        raise _error(ERR_IMAGE_TOO_SMALL, "攻击模拟失败：图像宽高需在 1..16384 且总像素不超过 200,000,000。")
    return rgba


def _normalized_rect_to_pixels(nx: float, ny: float, nw: float, nh: float,
                               width: int, height: int) -> Tuple[int, int, int, int]:
    if (not all(math.isfinite(v) for v in (nx, ny, nw, nh))
            or nx < 0.0 or ny < 0.0 or nw <= 0.0 or nh <= 0.0
            or nx + nw > 1.000001 or ny + nh > 1.000001):
        raise _error(ERR_INVALID_ARGUMENT, "攻击模拟失败：归一化区域需满足 x/y/width/height 均在 0..1 且不越界。")
    x1 = int(width * nx)
    y1 = int(height * ny)
    x2 = int(width * (nx + nw))
    y2 = int(height * (ny + nh))
    x1 = max(x1, 0)
    y1 = max(y1, 0)
    x2 = min(x2, width)
    y2 = min(y2, height)
    if x2 <= x1 or y2 <= y1:
        raise _error(ERR_INVALID_ARGUMENT, "攻击模拟失败：归一化区域转换后为空。")
    return x1, y1, x2, y2


def _crop_and_scale(src: np.ndarray, x1: int, y1: int, x2: int, y2: int, scale: float) -> Image.Image:
    crop = src[y1:y2, x1:x2].copy()
    crop_h, crop_w = crop.shape[:2]
    resolved_scale = scale if (math.isfinite(scale) and scale > 0.0) else 1.0
    if abs(resolved_scale - 1.0) < 1e-9:
        return create_image(crop)
    fw = crop_w * resolved_scale
    fh = crop_h * resolved_scale
    if not math.isfinite(fw) or not math.isfinite(fh) or fw > ATTACK_MAX_SIDE or fh > ATTACK_MAX_SIDE:
        raise _error(ERR_INVALID_ARGUMENT, "缩放攻击失败：输出尺寸需在 1..16384。")
    dst_w = max(1, int(math.floor(fw + 0.5)))
    dst_h = max(1, int(math.floor(fh + 0.5)))
    if dst_w * dst_h > ATTACK_MAX_PIXELS:
        raise _error(ERR_INVALID_ARGUMENT, "缩放攻击失败：输出像素数超出上限。")
    return create_image(resize_rgba_bilinear(crop, dst_w, dst_h))


def crop(image, normalized_rect: Tuple[float, float, float, float], scale: float = 1.0) -> Image.Image:
    """裁剪攻击 + 可选缩放；normalized_rect 为 (x, y, width, height) 归一化坐标。"""
    rgba = _copy_rgba(image)
    h, w = rgba.shape[:2]
    x1, y1, x2, y2 = _normalized_rect_to_pixels(*normalized_rect, w, h)
    return _crop_and_scale(rgba, x1, y1, x2, y2, scale)


def crop_pixels(image, pixel_rect: Tuple[float, float, float, float], scale: float = 1.0) -> Image.Image:
    """按像素矩形 (x, y, width, height) 裁剪并可选缩放，原点左上角。"""
    rgba = _copy_rgba(image)
    h, w = rgba.shape[:2]
    rx, ry, rw, rh = pixel_rect
    if (not all(math.isfinite(v) for v in (rx, ry, rw, rh))
            or rx < 0.0 or ry < 0.0 or rw <= 0.0 or rh <= 0.0 or rx >= w or ry >= h):
        raise _error(ERR_INVALID_ARGUMENT, "裁剪攻击失败：像素矩形非法或超出图像范围。")
    x1 = int(rx)
    y1 = int(ry)
    x2 = min(w, int(rx + rw))
    y2 = min(h, int(ry + rh))
    if x2 <= x1 or y2 <= y1:
        raise _error(ERR_INVALID_ARGUMENT, "裁剪攻击失败：像素矩形为空。")
    return _crop_and_scale(rgba, x1, y1, x2, y2, scale)


def resize(image, width: int, height: int) -> Image.Image:
    rgba = _copy_rgba(image)
    if (width <= 0 or height <= 0 or width > ATTACK_MAX_SIDE or height > ATTACK_MAX_SIDE
            or width * height > ATTACK_MAX_PIXELS):
        raise _error(ERR_INVALID_ARGUMENT, "缩放攻击失败：输出宽高需在 1..16384 且总像素不超过 200,000,000。")
    if rgba.shape[1] == width and rgba.shape[0] == height:
        return create_image(rgba.copy())
    return create_image(resize_rgba_bilinear(rgba, width, height))


def bright(image, ratio: float) -> Image.Image:
    rgba = _copy_rgba(image)
    if not math.isfinite(ratio) or ratio <= 0.0:
        raise _error(ERR_INVALID_ARGUMENT, "亮度攻击失败：ratio 必须大于 0。")
    out = rgba.copy()
    out[:, :, :3] = clamp_pixel_c(rgba[:, :, :3].astype(np.float64) * ratio)
    out[:, :, 3] = 255
    return create_image(out)


def shelter(image, ratio: float, count: int, seed: int = 0) -> Image.Image:
    rgba = _copy_rgba(image)
    if not math.isfinite(ratio) or ratio <= 0.0 or ratio >= 1.0 or count <= 0:
        raise _error(ERR_INVALID_ARGUMENT, "遮挡攻击失败：ratio 需在 (0, 1)，count 必须大于 0。")
    h, w = rgba.shape[:2]
    state = mix64((int(seed) & MASK64) ^ 0x5348454C544552)
    for _ in range(count):
        state, r = next_random(state)
        ty = (r >> 11) * (1.0 / 9007199254740992.0) * (1.0 - ratio)
        y1 = int(ty * h)
        y2 = int((ty + ratio) * h)
        state, r = next_random(state)
        tx = (r >> 11) * (1.0 / 9007199254740992.0) * (1.0 - ratio)
        x1 = int(tx * w)
        x2 = int((tx + ratio) * w)
        y2 = min(y2, h)
        x2 = min(x2, w)
        rgba[y1:y2, x1:x2, :] = 255
    return create_image(rgba)


def salt_pepper(image, ratio: float, seed: int = 0) -> Image.Image:
    rgba = _copy_rgba(image)
    if not math.isfinite(ratio) or ratio < 0.0 or ratio > 1.0:
        raise _error(ERR_INVALID_ARGUMENT, "椒盐攻击失败：ratio 需在 0..1。")
    h, w = rgba.shape[:2]
    out = rgba.copy()
    state = mix64((int(seed) & MASK64) ^ 0x53414C5450455050)
    for y in range(h):
        for x in range(w):
            state, r = next_random(state)
            unit = (r >> 11) * (1.0 / 9007199254740992.0)
            if unit < ratio:
                out[y, x, :] = 255
    return create_image(out)


def _sample_bilinear(src: np.ndarray, sx: np.ndarray, sy: np.ndarray) -> np.ndarray:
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


def rotate(image, angle_degrees: float) -> Image.Image:
    """绕中心旋转，输出同尺寸，超出填黑；正角度逆时针（与 OpenCV 一致）。"""
    rgba = _copy_rgba(image)
    if not math.isfinite(angle_degrees):
        raise _error(ERR_INVALID_ARGUMENT, "旋转攻击失败：旋转角度非法。")
    normalized = math.fmod(angle_degrees, 360.0)
    if normalized < 0.0:
        normalized += 360.0
    if normalized < 1e-9 or abs(normalized - 360.0) < 1e-9:
        return create_image(rgba.copy())
    h, w = rgba.shape[:2]
    radians = normalized * math.pi / 180.0
    cosine = math.cos(radians)
    sine = math.sin(radians)
    cx = w * 0.5
    cy = h * 0.5
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)
    dx = xx + 0.5 - cx
    dy = yy + 0.5 - cy
    sx = cosine * dx - sine * dy + cx - 0.5
    sy = sine * dx + cosine * dy + cy - 0.5
    return create_image(_sample_bilinear(rgba, sx, sy))


def cut_height(image, ratio: float) -> Image.Image:
    if not math.isfinite(ratio) or ratio <= 0.0 or ratio > 1.0:
        raise _error(ERR_INVALID_ARGUMENT, "纵向裁剪攻击失败：ratio 需在 (0, 1]。")
    rgba = _copy_rgba(image)
    h, w = rgba.shape[:2]
    keep = max(1, min(h, int(h * ratio)))
    return _crop_and_scale(rgba, 0, 0, w, keep, 1.0)


def cut_width(image, ratio: float) -> Image.Image:
    if not math.isfinite(ratio) or ratio <= 0.0 or ratio > 1.0:
        raise _error(ERR_INVALID_ARGUMENT, "横向裁剪攻击失败：ratio 需在 (0, 1]。")
    rgba = _copy_rgba(image)
    h, w = rgba.shape[:2]
    keep = max(1, min(w, int(w * ratio)))
    return _crop_and_scale(rgba, 0, 0, keep, h, 1.0)


def cut_screenshot(image, normalized_rect: Tuple[float, float, float, float],
                   resize_ratio: float = 0.6) -> Image.Image:
    rgba = _copy_rgba(image)
    h, w = rgba.shape[:2]
    x1, y1, x2, y2 = _normalized_rect_to_pixels(*normalized_rect, w, h)
    out = rgba.copy()
    mask = np.ones((h, w), dtype=bool)
    mask[y1:y2, x1:x2] = False
    out[mask] = 255
    ratio = resize_ratio if (math.isfinite(resize_ratio) and resize_ratio > 0.0) else 1.0
    if abs(ratio - 1.0) < 1e-9:
        return create_image(out)
    small_w = max(1, int(w * ratio))
    small_h = max(1, int(h * ratio))
    if small_w > ATTACK_MAX_SIDE or small_h > ATTACK_MAX_SIDE or small_w * small_h > ATTACK_MAX_PIXELS:
        raise _error(ERR_INVALID_ARGUMENT, "截屏攻击失败：缩放后尺寸非法。")
    small = resize_rgba_bilinear(out, small_w, small_h)
    restored = resize_rgba_bilinear(small, w, h)
    return create_image(restored)


def pad_to_size(image, width: int, height: int) -> Image.Image:
    if (width <= 0 or height <= 0 or width > ATTACK_MAX_SIDE or height > ATTACK_MAX_SIDE
            or width * height > ATTACK_MAX_PIXELS):
        raise _error(ERR_INVALID_ARGUMENT, "反裁剪攻击失败：目标宽高需在 1..16384 且总像素不超过 200,000,000。")
    rgba = _copy_rgba(image)
    h, w = rgba.shape[:2]
    if w > width or h > height:
        raise _error(ERR_INVALID_ARGUMENT, "反裁剪攻击失败：输入图像不能大于目标尺寸。")
    dst = np.full((height, width, 4), 255, dtype=np.uint8)
    dst[:h, :w] = rgba
    return create_image(dst)


def tile_to_size(image, width: int, height: int) -> Image.Image:
    if (width <= 0 or height <= 0 or width > ATTACK_MAX_SIDE or height > ATTACK_MAX_SIDE
            or width * height > ATTACK_MAX_PIXELS):
        raise _error(ERR_INVALID_ARGUMENT, "反裁剪攻击失败：目标宽高需在 1..16384 且总像素不超过 200,000,000。")
    rgba = _copy_rgba(image)
    h, w = rgba.shape[:2]
    if w > width or h > height:
        raise _error(ERR_INVALID_ARGUMENT, "反裁剪攻击失败：输入图像不能大于目标尺寸。")
    ys = np.arange(height) % h
    xs = np.arange(width) % w
    return create_image(rgba[ys[:, None], xs[None, :]].copy())