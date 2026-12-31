"""P3 spike：可选多级 Haar DWT 盲水印档位（dwt_level=1/2/3）。

与 blind.py 的固定 1 级方案并存：
- 只有显式调用本模块并指定 level 时才生效，现有 blind/watermark 默认链路不变；
- level=1 复用同一套流水线作为 A/B 基线，level=2/3 将 cA 每多一级变为原来的 1/2 边长，
  等价于把 8×8 瓦片放大为 16×16 / 32×32（容量分别降为 1/4、1/16）；
- 仅实现固定帧（v1/v2/v3）嵌入/提取，暂不支持 downscale_robust 辅助拷贝；
- 不改变 default 位流语义，旧图仍由 blind.extract 读取。
"""

from __future__ import annotations

import math
from typing import Optional, Tuple

import numpy as np
from PIL import Image

from . import blind
from ._image import create_image, load_image
from ._numeric import clamp_pixel_c
from .errors import (
    ERR_CANCELLED,
    ERR_IMAGE_TOO_SMALL,
    ERR_INVALID_ARGUMENT,
    ERR_INVALID_PAYLOAD,
    ERR_NIL_IMAGE,
    BlindWatermarkOptions,
    BlindWatermarkResult,
)


def _error(code: int, message: str):
    return blind._error(code, message)


def _validate_level(level: int) -> int:
    if not isinstance(level, int) or level < 1 or level > 3:
        raise _error(ERR_INVALID_ARGUMENT, "多级 DWT 档位非法：level 仅支持 1、2、3。")
    return level


def _tile_size(level: int) -> int:
    return 8 * (1 << (level - 1))


def _rgba_to_yuv_planes(rgba: np.ndarray) -> np.ndarray:
    r = rgba[..., 0].astype(np.float64)
    g = rgba[..., 1].astype(np.float64)
    b = rgba[..., 2].astype(np.float64)
    y = 0.299 * r + 0.587 * g + 0.114 * b
    u = -0.168736 * r - 0.331264 * g + 0.5 * b + 128.0
    v = 0.5 * r - 0.418688 * g - 0.081312 * b + 128.0
    return np.stack([y, u, v], axis=0)


def _yuv_planes_to_rgba(planes: np.ndarray) -> np.ndarray:
    y = planes[0]
    u = planes[1] - 128.0
    v = planes[2] - 128.0
    r = y + 1.402 * v
    g = y - 0.344136 * u - 0.714136 * v
    b = y + 1.772 * u
    out = np.empty(planes.shape[1:] + (4,), dtype=np.uint8)
    out[..., 0] = clamp_pixel_c(r)
    out[..., 1] = clamp_pixel_c(g)
    out[..., 2] = clamp_pixel_c(b)
    out[..., 3] = 255
    return out


def _prepare_planes(rgba: np.ndarray, level: int) -> Tuple[np.ndarray, int, int, int]:
    height, width = rgba.shape[:2]
    tile = _tile_size(level)
    padded_h = ((height + tile - 1) // tile) * tile
    padded_w = ((width + tile - 1) // tile) * tile
    padded = np.zeros((padded_h, padded_w, 4), dtype=np.uint8)
    padded[:height, :width, :] = rgba
    planes = _rgba_to_yuv_planes(padded)
    # 越界补齐像素不参与（与 blind.py 越界通道清零等价）
    planes[:, height:, :] = 0.0
    planes[:, :, width:] = 0.0
    return planes, padded_h, padded_w, tile


def _ca_forward(plane: np.ndarray, level: int) -> np.ndarray:
    """逐级 2×2 Haar 近似子带：cA = 0.5 * (a+b+c+d)，与 blind.py 的 cA 约定一致。"""
    current = plane.astype(np.float64)
    for _ in range(level):
        current = 0.5 * (current[0::2, 0::2] + current[0::2, 1::2]
                         + current[1::2, 0::2] + current[1::2, 1::2])
    return current


def _ca_to_blocks(ca: np.ndarray) -> np.ndarray:
    block_rows, block_cols = ca.shape[0] // 4, ca.shape[1] // 4
    return (ca.reshape(block_rows, 4, block_cols, 4)
            .transpose(0, 2, 1, 3).reshape(-1, 4, 4))


def _blocks_to_ca(delta_blocks: np.ndarray, ca_shape: Tuple[int, int]) -> np.ndarray:
    block_rows, block_cols = ca_shape[0] // 4, ca_shape[1] // 4
    return (delta_blocks.reshape(block_rows, block_cols, 4, 4)
            .transpose(0, 2, 1, 3).reshape(ca_shape))


def embed_image(image, payload: str, level: int = 2,
                opts: Optional[BlindWatermarkOptions] = None,
                cancel=None) -> Image.Image:
    """按指定 Haar DWT 级数嵌入固定帧水印；level=1 作为 A/B 基线。"""
    if image is None:
        raise _error(ERR_NIL_IMAGE, "多级 DWT 盲水印生成失败：输入图像为空。")
    if not isinstance(payload, str) or not payload:
        raise _error(ERR_INVALID_PAYLOAD, "多级 DWT 盲水印生成失败：载荷不能为空。")
    level = _validate_level(level)
    if cancel is not None and cancel():
        raise _error(ERR_CANCELLED, "任务已取消")
    resolved = blind._resolve_options(opts)
    if resolved.downscale_robust:
        raise _error(ERR_INVALID_ARGUMENT, "多级 DWT 档位暂不支持 downscale_robust 辅助拷贝。")
    rgba = load_image(image)
    height, width = rgba.shape[:2]
    frame, frame_bits = blind._build_frame(payload.encode("utf-8"), bool(resolved.frame_ecc))
    planes, padded_h, padded_w, tile = _prepare_planes(rgba, level)
    block_rows, block_cols = padded_h // tile, padded_w // tile
    total_blocks = block_rows * block_cols
    if total_blocks < frame_bits:
        raise _error(ERR_IMAGE_TOO_SMALL,
                     f"多级 DWT(level={level}) 容量不足：需要至少 {frame_bits} 个分块，当前 {total_blocks} 个。")
    block_indices = np.arange(total_blocks, dtype=np.int64)
    frame_bits_arr = blind._frame_to_bits(frame)
    wm_perm = blind.build_watermark_permutation(resolved.password_watermark, frame_bits)
    shuffled = (frame_bits_arr[wm_perm] & 1).astype(np.uint8)
    multiplier, offset = blind.prepare_bit_mapping(resolved.password_image, frame_bits)
    bit_idx = ((block_indices * multiplier + offset) % frame_bits).astype(np.int64)
    bits = shuffled[bit_idx]
    scales = np.ones(total_blocks, dtype=np.float64)
    channels = [0] if resolved.luma_only else [0, 1, 2]
    up = 1 << level
    pixel_scale = float(1 << (level - 1))
    for c in channels:
        if cancel is not None and cancel():
            raise _error(ERR_CANCELLED, "任务已取消")
        ca = _ca_forward(planes[c], level)
        blocks = np.ascontiguousarray(_ca_to_blocks(ca))
        delta_ca = blind._embed_blocks(blocks, block_indices, bits, resolved, scales)
        delta_grid = _blocks_to_ca(delta_ca, ca.shape)
        pixel_delta = (np.repeat(np.repeat(delta_grid, up, axis=0), up, axis=1)
                       / pixel_scale)
        planes[c] = planes[c] + pixel_delta
    out_rgba = _yuv_planes_to_rgba(planes)[:height, :width, :]
    return create_image(out_rgba)


def extract(image, level: int = 2,
            opts: Optional[BlindWatermarkOptions] = None) -> Optional[BlindWatermarkResult]:
    """提取指定 Haar DWT 级数嵌入的固定帧水印；未命中返回 None。"""
    if image is None:
        raise _error(ERR_NIL_IMAGE, "多级 DWT 盲水印提取失败：输入图像为空。")
    level = _validate_level(level)
    resolved = blind._resolve_options(opts)
    rgba = load_image(image)
    planes, padded_h, padded_w, tile = _prepare_planes(rgba, level)
    block_rows, block_cols = padded_h // tile, padded_w // tile
    total_blocks = block_rows * block_cols
    if total_blocks < blind.BLIND_LEGACY_FRAME_BITS:
        raise _error(ERR_IMAGE_TOO_SMALL,
                     f"多级 DWT(level={level}) 容量不足：需要至少 {blind.BLIND_LEGACY_FRAME_BITS} 个分块，当前 {total_blocks} 个。")
    block_indices = np.arange(total_blocks, dtype=np.int64)
    scales = np.ones(total_blocks, dtype=np.float64)
    channel_count = 1 if resolved.luma_only else 3
    channel_values: list[np.ndarray] = []
    for c in range(channel_count):
        ca = _ca_forward(planes[c], level)
        blocks = np.ascontiguousarray(_ca_to_blocks(ca))
        channel_values.append(blind._extract_block_values(blocks, block_indices, resolved, scales))
    for frame_bits in (blind.BLIND_LEGACY_FRAME_BITS, blind.BLIND_FRAME_BITS):
        if total_blocks < frame_bits:
            continue
        multiplier, offset = blind.prepare_bit_mapping(resolved.password_image, frame_bits)
        bit_idx = ((block_indices * multiplier + offset) % frame_bits).astype(np.int64)
        sums = np.zeros(frame_bits, dtype=np.float64)
        counts = np.zeros(frame_bits, dtype=np.uint32)
        for values in channel_values:
            np.add.at(sums, bit_idx, values)
            np.add.at(counts, bit_idx, 1)
        result = blind._decode_candidate(sums, counts, frame_bits, resolved, total_blocks)
        if result is not None:
            return result
    return None


def capacity_blocks(width: int, height: int, level: int) -> int:
    """指定尺寸与档位下的分块容量（边界按瓦片对齐补齐）。"""
    level = _validate_level(level)
    tile = _tile_size(level)
    padded_w = math.ceil(width / tile) * tile
    padded_h = math.ceil(height / tile) * tile
    return (padded_w // tile) * (padded_h // tile)
